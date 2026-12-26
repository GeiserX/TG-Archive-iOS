import Foundation
import ImageIO
import Synchronization
import UIKit

/// Why an image or a file did not load. Each case has its own tile, so none of them is shown as an error.
enum MediaFailure: Error, Equatable, Sendable {
    /// 403: downloads are off for this login. The session stays.
    case downloadsOff
    /// 404: no such file or thumbnail (a video without server-side ffmpeg, an animated sticker), or a chat
    /// this login no longer sees.
    case missing
    /// 401: the session ended on the server. `SessionStore.sessionEnded(_:)` has been told.
    case sessionEnded
    /// The bytes are not an image ImageIO can decode.
    case undecodable
    /// Too large for a cell, or not worth the data in Low Data Mode, and no preview to show. The viewer loads it.
    case heldBack
    /// Anything else: offline, a server error, a cancelled load.
    case failed(APIError)

    init(_ error: APIError) {
        switch error {
        case .forbidden: self = .downloadsOff
        case .notFound, .server(status: 410, _): self = .missing
        case .unauthorized: self = .sessionEnded
        default: self = .failed(error)
        }
    }

    /// The server asked to wait.
    var isPause: Bool { if case let .failed(error) = self { error.retryAt != nil } else { false } }

    var isCancellation: Bool { self == .failed(.transport(.cancelled)) }

    /// The server did not refuse the picture: it did not get to answer, or the app did not want the data now. One that is
    /// already shown can stay.
    var isPassing: Bool {
        switch self {
        case .failed, .heldBack: true
        case .downloadsOff, .missing, .sessionEnded, .undecodable: false
        }
    }
}

/// Loads and decodes the images of one session: avatars, thumbnails and sticker files.
///
/// Every load asks the server. The answers carry `Cache-Control: private, no-cache` and an `ETag`, so the
/// session's `URLCache` revalidates the stored copy with `If-None-Match` and the server runs its login and
/// chat checks each time; a `304` reuses the stored bytes. The decoded image is kept in memory under the
/// URL, the size and the `ETag`, which only spares the decode. Requests for the same image while one is in
/// flight share it, and a load nobody waits for any more is cancelled.
actor MediaLoader {
    typealias SessionEnded = @Sendable @MainActor (APIClient) async -> Void

    nonisolated let client: APIClient
    nonisolated let files: FileStore
    private let sessionEnded: SessionEnded
    private let images = NSCache<NSString, UIImage>()
    nonisolated let avatars = ShownAvatars()
    /// Counts the loads, so an avatar's answers can be put in the order of their requests.
    private var starts = 0
    private var inFlight: [String: Flight] = [:]
    /// Originals run a few at a time, so a thread full of photos cannot fill the memory with their files.
    static let originalsAtOnce = 3
    /// A cell never downloads a larger file; the viewer does. Telegram's own limit for a photo is the same.
    static let largestOriginal = 10 * 1024 * 1024
    private var originalsRunning = 0
    private var originalsWaiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []
    /// Counts the purges: a photo that was loading before one asks for nothing after it.
    private var purges = 0
    /// Set by the sign-out wipe. A view can still hold this loader then, and gets nothing more from it.
    private var ended = false

    init(client: APIClient, files: FileStore = .shared, sessionEnded: @escaping SessionEnded) {
        self.client = client
        self.files = files
        self.sessionEnded = sessionEnded
        images.countLimit = 300
        // Photos decode to the size of their cell, a few megabytes each.
        images.totalCostLimit = 160 * 1024 * 1024
    }

    /// The avatar at this route as it was last shown, at once. The caller still asks the server.
    @MainActor func shownAvatar(_ endpoint: Endpoint) -> UIImage? { avatars.image(at: endpoint) }

    /// The image at a media route, decoded to at most `maxPixelSize` pixels on its long side. With a `limit` the app
    /// loads the file on its own, not because someone opened it: the transfer stops at that many bytes, and does not
    /// run in Low Data Mode.
    func image(for endpoint: Endpoint, maxPixelSize: Int, limit: Int? = nil) async throws(MediaFailure) -> UIImage {
        if ended { throw .failed(.transport(.cancelled)) }
        var request = client.request(for: endpoint)
        if limit != nil { request.allowsConstrainedNetworkAccess = false }
        // A limited load is never shared with one that has no limit.
        let key = "\(request.url?.absoluteString ?? "")#\(maxPixelSize)\(limit == nil ? "" : "#limited")"
        let flight: Flight
        let place: Flight.Place
        if let existing = inFlight[key], let joined = existing.join() {
            (flight, place) = (existing, joined)
        } else {
            starts += 1
            let start = starts
            // Isolated to this actor; the fetch and the decode hop off it.
            let task = Task<UIImage, any Error> { [request] in
                do {
                    let (data, etag) = try await Self.fetch(request, for: endpoint, client: self.client, limit: limit)
                    let cacheKey = etag.map { "\(key)#\($0)" as NSString }
                    let image: UIImage
                    if let cacheKey, let decoded = self.images.object(forKey: cacheKey) {
                        image = decoded
                    } else {
                        image = try await Self.decode(data, maxPixelSize: maxPixelSize)
                        // A purge during the decode emptied the cache; it stays empty.
                        try Task.checkCancellation()
                        if let cacheKey { self.images.setObject(image, forKey: cacheKey, cost: image.decodedBytes) }
                    }
                    if endpoint.isAvatar,
                       let refusal = await self.avatars.loaded(image, etag: etag, at: endpoint, start: start) { throw refusal }
                    return image
                } catch {
                    let failure = Self.mapped(error)
                    if endpoint.isAvatar, !failure.isPassing {
                        await self.avatars.refused(failure, at: endpoint, start: start)
                    }
                    throw error
                }
            }
            (flight, place) = Flight.start(task)
            inFlight[key] = flight
        }
        let result = await place.result()
        if inFlight[key] === flight, flight.isOver { inFlight[key] = nil }
        switch result {
        case let .success(image):
            return image
        case let .failure(error):
            throw await failure(from: error)
        }
    }

    /// Shows a photo's thumbnail as soon as it is there, then the original decoded to `maxPixelSize`. The server's
    /// thumbnail stops at 320 pixels, too few for a cell on a phone's screen.
    ///
    /// The original is asked for only when the thumbnail is smaller than the cell and than the photo itself
    /// (`originalPixelSize`, its long side, when the archive knows it), and never once the server refused the
    /// thumbnail. A file over `largestOriginal` is not asked for when the archive knows its size (`originalBytes`),
    /// and stops there when the size is unknown or wrong. When the original does not load, the thumbnail stays and
    /// nothing fails.
    func photo(ref: String, key: String, version: String? = nil, maxPixelSize: Int, originalPixelSize: Int?,
               originalBytes: Int? = nil, show: @MainActor (UIImage) -> Void) async throws(MediaFailure) {
        let started = purges
        var thumbnail: UIImage?
        do {
            let image = try await image(for: .thumbnail(size: .large, ref: ref, key: key, version: version),
                                        maxPixelSize: maxPixelSize)
            thumbnail = image
            await show(image)
        } catch .missing, .undecodable {
            // The original can still be there: an older server answers 404 for a preview it cannot make. If the 404
            // means that this login lost the chat, the server checks that again and refuses the original too.
        }
        let wanted = min(maxPixelSize, originalPixelSize ?? .max)
        if let thumbnail, thumbnail.longSide >= wanted { return }
        if let originalBytes, originalBytes > Self.largestOriginal {
            if thumbnail == nil { throw .heldBack }
            return
        }
        guard purges == started, await startOriginal() else { throw .failed(.transport(.cancelled)) }
        defer { finishOriginal() }
        // The turn can come just before a purge, or before the cell goes away.
        guard purges == started, !Task.isCancelled else { throw .failed(.transport(.cancelled)) }
        do {
            await show(try await image(for: .media(ref: ref, key: key, version: version), maxPixelSize: maxPixelSize,
                                       limit: Self.largestOriginal))
        } catch {
            if thumbnail == nil { throw error }
        }
    }

    /// Waits for a turn to load an original. False when the cell went away first.
    private func startOriginal() async -> Bool {
        if Task.isCancelled { return false }
        if originalsRunning < Self.originalsAtOnce {
            originalsRunning += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { originalsWaiting.append((id, $0)) }
        } onCancel: {
            Task { await self.stopWaiting(id) }
        }
    }

    private func stopWaiting(_ id: UUID) {
        guard let index = originalsWaiting.firstIndex(where: { $0.id == id }) else { return }
        originalsWaiting.remove(at: index).turn.resume(returning: false)
    }

    /// Hands the turn to the next photo.
    private func finishOriginal() {
        if originalsWaiting.isEmpty {
            originalsRunning -= 1
        } else {
            originalsWaiting.removeFirst().turn.resume(returning: true)
        }
    }

    /// Downloads an original file for Quick Look, into `tmp/Media/<ref>/<key>/<file name>`.
    func file(ref: String, media: MessageMedia) async throws(MediaFailure) -> URL {
        if ended { throw .failed(.transport(.cancelled)) }
        do {
            return try await files.download(ref: ref, key: media.key, version: media.version, fileName: media.fileName,
                                            fallback: DocumentName.title(of: media), client: client)
        } catch {
            throw await failure(from: error)
        }
    }

    /// Drops every decoded image and cancels every load, the originals still waiting for a turn too. Avatars that the
    /// server refused are asked for again.
    func purge() async {
        purges += 1
        for waiting in originalsWaiting { waiting.turn.resume(returning: false) }
        originalsWaiting = []
        for flight in inFlight.values { flight.task.cancel() }
        inFlight = [:]
        images.removeAllObjects()
        await avatars.clear(through: starts)
    }

    /// Purges, and loads nothing more. The first thing a sign-out does.
    func end() async {
        ended = true
        await purge()
    }

    /// Maps a load error, and tells the session store once a 401 arrives.
    private func failure(from error: any Error) async -> MediaFailure {
        let mapped = Self.mapped(error)
        if mapped == .sessionEnded { await sessionEnded(client) }
        return mapped
    }

    private static func mapped(_ error: any Error) -> MediaFailure {
        switch error {
        case let error as MediaFailure: error
        case let error as APIError: MediaFailure(error)
        case is CancellationError: .failed(.transport(.cancelled))
        default: .failed(APIError.from(transport: error))
        }
    }

    /// The bytes of a media route and the `ETag` they were served with, through the session's HTTP cache.
    @concurrent
    private static func fetch(_ request: URLRequest, for endpoint: Endpoint, client: APIClient,
                              limit: Int?) async throws -> (Data, String?) {
        try Task.checkCancellation()
        if let hold = client.hold(on: endpoint) { throw hold }
        let session = client.urlSession
        let data: Data
        let response: URLResponse
        do {
            (data, response) = if let limit { try await limitedData(for: request, session: session, limit: limit) }
                else { try await session.data(for: request) }
        } catch let failure as MediaFailure {
            throw failure
        } catch {
            if (error as? URLError)?.networkUnavailableReason == .constrained { throw MediaFailure.heldBack }
            throw APIError.from(transport: error)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.transport(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw client.error(for: http, body: data, from: endpoint)
        }
        return (data, http.value(forHTTPHeaderField: "ETag"))
    }

    /// The most of an error's body that is read, which is enough for its detail.
    private static let largestError = 64 * 1024

    /// The bytes of a request, stopped as soon as they pass `limit`. The archive's size can be missing or wrong. An error
    /// stays the server's answer, however long its body says it is.
    private static func limitedData(for request: URLRequest, session: URLSession,
                                    limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        // Ends the transfer when this throws; does nothing once all the bytes are here.
        defer { bytes.task.cancel() }
        let isError = (response as? HTTPURLResponse).map { !(200..<300).contains($0.statusCode) } ?? false
        guard isError || response.expectedContentLength <= Int64(limit) else { throw MediaFailure.heldBack }
        var data: [UInt8] = []
        if !isError { data.reserveCapacity(max(0, Int(response.expectedContentLength))) }
        do {
            for try await byte in bytes {
                data.append(byte)
                if isError, data.count >= largestError { break }
                if data.count > limit { throw MediaFailure.heldBack }
            }
        } catch where isError && !Task.isCancelled {
            // The status and the headers came, and they are what counts.
        }
        return (Data(data), response)
    }

    /// Decodes straight to the size the screen needs, off the main actor.
    @concurrent
    static func decode(_ data: Data, maxPixelSize: Int) async throws -> UIImage {
        try Task.checkCancellation()
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            throw MediaFailure.undecodable
        }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw MediaFailure.undecodable
        }
        return UIImage(cgImage: image)
    }
}

extension UIImage {
    /// The long side in pixels.
    var longSide: Int { Int((max(size.width, size.height) * scale).rounded()) }

    /// What the decoded bitmap takes in memory.
    fileprivate var decodedBytes: Int { cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }
}

/// One shared load and how many views wait for it. Joining and leaving share one lock: a view never joins a load
/// that the last one waiting has just given up.
final class Flight: Sendable {
    let task: Task<UIImage, any Error>
    private let state = Mutex((waiters: 1, isOver: false))

    private init(task: Task<UIImage, any Error>) { self.task = task }

    /// Starts with one view waiting, the one that made it.
    static func start(_ task: Task<UIImage, any Error>) -> (Flight, Place) {
        let flight = Flight(task: task)
        return (flight, Place(flight))
    }

    /// Nil once nobody waited any more: the load is cancelled or done, and the caller starts its own.
    func join() -> Place? {
        let joined = state.withLock {
            if !$0.isOver { $0.waiters += 1 }
            return !$0.isOver
        }
        return joined ? Place(self) : nil
    }

    /// The last waiter to leave before the load ends cancels it.
    private func leave() {
        let isLast = state.withLock {
            $0.waiters -= 1
            if $0.waiters == 0 { $0.isOver = true }
            return $0.isOver
        }
        if isLast { task.cancel() }
    }

    var isOver: Bool { state.withLock { $0.isOver } }

    /// One view's wait. It leaves exactly once: a cancellation can come before the load ends, after it, or never.
    final class Place: Sendable {
        private let flight: Flight
        private let hasLeft = Mutex(false)

        fileprivate init(_ flight: Flight) { self.flight = flight }

        /// The load's result, or its cancellation when this view was the last to give up. `beforeLeaving` lets a
        /// test act between the end of the load and the leaving.
        func result(beforeLeaving: () -> Void = {}) async -> Result<UIImage, any Error> {
            let result = await withTaskCancellationHandler {
                await flight.task.result
            } onCancel: {
                leave()
            }
            beforeLeaving()
            leave()
            return result
        }

        func leave() {
            let isFirst = hasLeft.withLock { left in
                defer { left = true }
                return !left
            }
            if isFirst { flight.leave() }
        }
    }
}

extension MediaLoader {
    /// The loader of a store's signed-in session, made on first use. It ends with the session, before the server is
    /// told, and its wipe joins the store's local wipe, so sign-out and a session the server ended drop every decoded
    /// image and downloaded file.
    @MainActor
    static func current(for session: Session, in store: SessionStore) -> MediaLoader {
        Registry.loader(for: session, in: store)
    }

    @MainActor
    private enum Registry {
        /// Weak references, not identifiers: a new store can take the address of one that is gone.
        final class Entry {
            weak var store: SessionStore?
            var loader: MediaLoader?
            init(store: SessionStore) { self.store = store }
        }

        static var entries: [Entry] = []

        static func loader(for session: Session, in store: SessionStore) -> MediaLoader {
            let entry = entries.first { $0.store === store } ?? wire(store)
            if let loader = entry.loader, loader.client === session.client { return loader }
            let made = MediaLoader(client: session.client, files: store.files) { [weak store] client in
                await store?.sessionEnded(client)
            }
            entry.loader = made
            return made
        }

        private static func wire(_ store: SessionStore) -> Entry {
            let entry = Entry(store: store)
            entries.removeAll { $0.store == nil }
            entries.append(entry)
            store.addStopStep { await entry.loader?.end() }
            store.addWipeStep { entry.loader = nil }
            return entry
        }
    }
}
