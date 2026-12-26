import Foundation
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import TGArchive

/// A PNG of the given size in pixels.
func pngData(width: Int, height: Int) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    return renderer.pngData { context in
        UIColor.orange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}

/// Counts the clients the loader reports as ended.
final class EndedClients: Sendable {
    private let clients = Mutex<[ObjectIdentifier]>([])
    var count: Int { clients.withLock { $0.count } }
    func record(_ client: APIClient) { clients.withLock { $0.append(ObjectIdentifier(client)) } }
    func contains(_ client: APIClient) -> Bool { clients.withLock { $0.contains(ObjectIdentifier(client)) } }
}

@Suite("Media loader")
struct MediaLoaderTests {
    private let server = MockServer()
    private let ended = EndedClients()

    private func loader(cookie: String? = "media-session") -> MediaLoader {
        let client = APIClient(server: server.address, cookie: cookie, configuration: MockServer.configuration(),
                               cache: MockServer.cache())
        let ended = ended
        return MediaLoader(client: client, files: FileStore(root: Self.scratch())) { ended.record($0) }
    }

    private static func scratch() -> URL {
        URL.temporaryDirectory.appending(path: "tgarchive-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static let png = pngData(width: 800, height: 400)

    @Test("An avatar loads with the session cookie and decodes to the asked size")
    func loads() async throws {
        server.respond { _ in .init(status: 200, headers: ["Content-Type": "image/png", "ETag": "\"a1\""], body: Self.png) }
        let loader = loader()
        let image = try await loader.image(for: .avatar(ref: "chat-ref"), maxPixelSize: 200)
        #expect(max(image.size.width, image.size.height) * image.scale <= 200)
        #expect(image.size.width * image.scale == 200)
        let request = try #require(server.requests.first)
        #expect(request.path == "/media/avatar/chat-ref")
        #expect(request.cookie == "viewer_auth=media-session")
    }

    /// Loads the photo `1_photo` for an 800 pixel cell and returns the long sides shown, in order.
    private func shownSides(from loader: MediaLoader? = nil, original: Int? = 1200, bytes: Int? = nil) async throws -> [Int] {
        let shown = Shown()
        try await (loader ?? self.loader()).photo(ref: "r", key: "1_photo", maxPixelSize: 800, originalPixelSize: original,
                                 originalBytes: bytes) {
            shown.sides.append($0.longSide)
        }
        return await shown.sides
    }

    @MainActor private final class Shown {
        var sides: [Int] = []
        nonisolated init() {}
    }

    private static let thumbnail = pngData(width: 320, height: 160)
    private static let original = pngData(width: 1200, height: 600)

    @Test("A photo shows its thumbnail, then the original at the size of its cell")
    func photoSharpens() async throws {
        server.respond { .init(status: 200, body: $0.path.contains("/thumb") ? Self.thumbnail : Self.original) }
        #expect(try await shownSides() == [320, 800])
        #expect(server.requests.count == 2)
        #expect(server.requests.allSatisfy { $0.cookie == "viewer_auth=media-session" })
    }

    @Test("A photo no larger than its thumbnail asks for nothing more")
    func smallPhoto() async throws {
        server.respond { _ in .init(status: 200, body: Self.thumbnail) }
        #expect(try await shownSides(original: 320) == [320])
        #expect(server.requests.count == 1)
    }

    @Test("When the original does not load the thumbnail stays; without a thumbnail the original still shows")
    func photoFallbacks() async throws {
        server.respond { .init(status: $0.path.contains("/thumb") ? 200 : 500, body: Self.thumbnail) }
        #expect(try await shownSides() == [320])
        server.respond { $0.path.contains("/thumb") ? .init(status: 404) : .init(status: 200, body: Self.original) }
        #expect(try await shownSides() == [800])
    }

    @Test("A refused thumbnail ends the load: the original is never asked for")
    func photoRefused() async {
        server.respond { _ in .init(status: 403) }
        await #expect(throws: MediaFailure.downloadsOff) { try await shownSides() }
        #expect(server.requests.count == 1)
    }

    @Test("Without a thumbnail, a refused original shows the refusal, not a missing file")
    func originalRefused() async {
        server.respond { .init(status: $0.path.contains("/thumb") ? 404 : 403) }
        await #expect(throws: MediaFailure.downloadsOff) { try await shownSides() }
    }

    @Test("A photo too large for a cell stays on its thumbnail")
    func largeOriginal() async throws {
        server.respond { .init(status: 200, body: $0.path.contains("/thumb") ? Self.thumbnail : Self.original) }
        #expect(try await shownSides(bytes: MediaLoader.largestOriginal + 1) == [320])
        #expect(server.requests.count == 1)
        #expect(try await shownSides(bytes: MediaLoader.largestOriginal) == [320, 800])
    }

    @Test("A panorama decodes to the bound, not to its whole width")
    func panorama() async throws {
        let media = try #require(try ThreadFixture.decode(
            #"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_photo", "type": "photo", "width": 4000, "height": 400}}"#).media)
        let box = MediaFrame.size(ratio: MediaFrame.aspectRatio(media), available: .infinity, maxWidth: 300, maxHeight: 420)
        let pixels = MediaFrame.pixelSize(media, filling: box, scale: 3)
        let file = pngData(width: 4000, height: 400)
        server.respond { .init(status: 200, body: $0.path.contains("/thumb") ? Self.thumbnail : file) }
        let shown = Shown()
        try await loader().photo(ref: "r", key: "1_photo", maxPixelSize: pixels,
                                 originalPixelSize: MediaFrame.longSide(media)) { shown.sides.append($0.longSide) }
        #expect(await shown.sides == [320, 2400])
    }

    @Test("A photo without a thumbnail keeps the limit too: a known size over it is never asked for")
    func largeWithoutThumbnail() async {
        server.respond { $0.path.contains("/thumb") ? .init(status: 404) : .init(status: 200, body: Self.original) }
        await #expect(throws: MediaFailure.heldBack) { try await shownSides(bytes: MediaLoader.largestOriginal + 1) }
        #expect(server.requests.count == 1)
    }

    @Test("A file larger than the archive says, or of a size it does not know, stops at the limit",
          arguments: [nil, 1000])
    func wrongSize(bytes: Int?) async throws {
        // A picture first, so a transfer nobody stops ends in a photo on screen. Twenty seconds in all.
        let megabyte = Self.original + Data(count: 1024 * 1024 - Self.original.count)
        server.respond { $0.path.contains("/thumb") ? .init(status: 200, body: Self.thumbnail)
            : .init(status: 200, body: megabyte, repeats: 200) }
        // Kept to the end: a loader that goes away cancels its transfers, whatever the limit does.
        let loader = loader()
        defer { withExtendedLifetime(loader) {} }
        #expect(try await shownSides(from: loader, bytes: bytes) == [320])
        #expect(server.bodiesSent > 9)
        try await Task.sleep(for: .milliseconds(500))
        let sent = server.bodiesSent
        #expect(sent < 200)
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.bodiesSent == sent, "the transfer went on after the limit")
    }

    @Test("A size the server announces over the limit stops the transfer before the file")
    func announcedSize() async {
        server.respond { $0.path.contains("/thumb") ? .init(status: 404)
            : .init(status: 200, headers: ["Content-Length": "\(MediaLoader.largestOriginal + 1)"], body: Self.original) }
        await #expect(throws: MediaFailure.heldBack) { try await shownSides() }
    }

    @Test("A picture that someone opened has no limit")
    func noLimit() async throws {
        let file = Self.original + Data(count: MediaLoader.largestOriginal)
        server.respond { _ in .init(status: 200, body: file) }
        #expect(try await loader().image(for: .media(ref: "r", key: "1_photo"), maxPixelSize: 4096).longSide > 0)
    }

    @Test("An error whose body is announced over the limit, or breaks off, is still that error", arguments: [401, 503],
          [(true, MediaLoader.largestOriginal), (false, MediaLoader.largestOriginal), (true, nil)])
    func announcedError(status: Int, load: (breaks: Bool, limit: Int?)) async {
        let breaks = load.breaks
        server.respond { _ in
            var answer = MockServer.Response(status: status, headers: ["Retry-After": "60"], body: Data(count: breaks ? 10 : 100_000))
            if !breaks { answer.headers["Content-Length"] = "\(MediaLoader.largestOriginal + 1)" }
            // Without a type the system holds a short answer back to guess one, and the break would hide the headers.
            answer.headers["Content-Type"] = "application/json"
            answer.breaks = breaks
            return answer
        }
        let loader = loader()
        do throws(MediaFailure) {
            _ = try await loader.image(for: .media(ref: "r", key: "1_photo"), maxPixelSize: 800, limit: load.limit)
            Issue.record("no error")
        } catch {
            if status == 401 {
                #expect(error == .sessionEnded)
            } else if case let .failed(error) = error {
                #expect(error.retryAt != nil, "the pause is lost")
            } else {
                Issue.record("it says \(error)")
            }
        }
    }

    @Test("In Low Data Mode a thread loads no original on its own; opening the photo still does")
    func lowDataMode() async throws {
        server.respond { .init(status: 200, body: $0.path.contains("/thumb") ? Self.thumbnail : Self.original) }
        let loader = loader()
        try await loader.photo(ref: "r", key: "1_photo", maxPixelSize: 800, originalPixelSize: 1200) { _ in }
        _ = try await loader.image(for: .media(ref: "r", key: "1_photo"), maxPixelSize: 4096)
        #expect(server.requests.map(\.runsInLowDataMode) == [true, false, true])

        // What the system answers then. Without a thumbnail the tile offers the photo; nothing is broken.
        server.respond { $0.path.contains("/thumb") ? .init(status: 200, body: Self.thumbnail)
            : .init(failure: .notConnectedToInternet, isLowDataMode: true) }
        #expect(try await shownSides() == [320])
        server.respond { $0.path.contains("/thumb") ? .init(status: 404)
            : .init(failure: .notConnectedToInternet, isLowDataMode: true) }
        await #expect(throws: MediaFailure.heldBack) { try await shownSides() }
    }

    /// Asks for photos without a thumbnail, one task each.
    private func load(_ ids: ClosedRange<Int>, from loader: MediaLoader, into shown: Shown) -> [Task<Void, any Error>] {
        ids.map { id in
            Task {
                try await loader.photo(ref: "r", key: "\(id)_photo", maxPixelSize: 800, originalPixelSize: 1200) {
                    shown.sides.append($0.longSide)
                }
            }
        }
    }

    private var originals: [String] { server.requests.map(\.path).filter { !$0.contains("/thumb") } }

    /// Waits up to five seconds.
    private func wait(until done: () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("Originals load a few at a time, and a photo that went away gives up its place, waiting or loading",
          .timeLimit(.minutes(1)))
    func originalsAreBounded() async throws {
        server.respond { $0.path.contains("/thumb") ? .init(status: 404)
            : .init(status: 200, body: Self.original, delay: 2) }
        let loader = loader()
        let first = Shown()
        let loads = load(1...6, from: loader, into: first)
        try await wait { originals.count >= 3 && server.requests.count >= 9 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(originals.count == 3)
        let begun = originals
        let started = { (id: Int) in begun.contains("/media/r/\(id)_photo") }
        let gone = (1...6).filter { !started($0) }.prefix(2) + (1...6).filter(started).prefix(1)
        for id in gone { loads[id - 1].cancel() }
        for id in 1...6 {
            let result = await loads[id - 1].result
            if gone.contains(id) {
                #expect(throws: MediaFailure.failed(.transport(.cancelled)), "\(id)") { try result.get() }
            } else {
                #expect(throws: Never.self, "\(id)") { try result.get() }
            }
        }
        #expect(originals.count == 4)
        #expect(await first.sides == [800, 800, 800])

        // Every place is free again: three more start before any of them ends.
        let second = Shown()
        let more = load(7...9, from: loader, into: second)
        try await wait { let ended = await !second.sides.isEmpty; return ended || originals.count >= 7 }
        #expect(await second.sides.isEmpty)
        #expect(originals.count == 7)
        for load in more { try await load.value }
    }

    @Test("A purge under load stops every photo, and those that waited for a turn never start",
          .timeLimit(.minutes(1)))
    func purgeUnderLoad() async throws {
        server.respond { $0.path.contains("/thumb") ? .init(status: 404)
            : .init(status: 200, body: Self.original, delay: 0.5) }
        let loader = loader()
        let shown = Shown()
        let loads = load(1...8, from: loader, into: shown)
        try await wait { originals.count >= 3 && server.requests.count >= 11 }
        try await Task.sleep(for: .milliseconds(100))
        await loader.purge()
        try await Task.sleep(for: .seconds(1.5))
        #expect(originals.count == 3)
        for load in loads {
            let result = await load.result
            #expect(throws: MediaFailure.failed(.transport(.cancelled))) { try result.get() }
        }
        #expect(await shown.sides.isEmpty)

        // Clearing the cache keeps the session, so the next photo loads. After a sign-out nothing does.
        for load in load(9...11, from: loader, into: shown) { try await load.value }
        #expect(await shown.sides == [800, 800, 800])
        let asked = server.requests.count
        await loader.end()
        for load in load(12...13, from: loader, into: shown) { _ = await load.result }
        await #expect(throws: MediaFailure.failed(.transport(.cancelled))) {
            try await loader.file(ref: "r", media: try ThreadFixture.decode(
                #"{"id": 14, "date": "2026-02-01T10:00:00Z", "media": {"id": "14_document", "type": "document"}}"#).media!)
        }
        #expect(server.requests.count == asked)
    }

    @Test("A photo an edit replaced never joins the load of the old file, thumbnail or original")
    func replacedWhileLoading() async throws {
        // The old file answers late; the new one, half as large, at once.
        let new = pngData(width: 600, height: 300)
        server.respond { request in
            let isThumbnail = request.path.contains("/thumb")
            return request.query["v"] == "2" ? .init(status: 200, body: isThumbnail ? pngData(width: 200, height: 100) : new)
                : .init(status: 200, body: isThumbnail ? Self.thumbnail : Self.original, delay: isThumbnail ? 0.2 : 2)
        }
        let loader = loader()
        let old = Shown(), replaced = Shown()
        let waiting = Task {
            try await loader.photo(ref: "r", key: "1_photo", maxPixelSize: 800, originalPixelSize: 1200) {
                old.sides.append($0.longSide)
            }
        }
        // The old original is on its way, and a view still waits for it.
        try await wait { originals.count == 1 }
        try await loader.photo(ref: "r", key: "1_photo", version: "2", maxPixelSize: 800, originalPixelSize: 600) {
            replaced.sides.append($0.longSide)
        }
        #expect(await replaced.sides == [200, 600])
        #expect(await old.sides == [320])
        try await waiting.value
        #expect(await old.sides == [320, 800])
    }

    @Test("A load the last view just gave up takes no other")
    func abandonedLoad() async throws {
        let (flight, first) = Flight.start(Task {
            try await Task.sleep(for: .seconds(30))
            return UIImage()
        })
        let second = try #require(flight.join())
        first.leave()
        first.leave()
        #expect(!flight.task.isCancelled && !flight.isOver, "one view left twice and took the other's load away")
        second.leave()
        #expect(flight.task.isCancelled)
        #expect(flight.join() == nil, "a view joined a cancelled load and would wait for a picture that never comes")
    }

    @Test("A view cancelled just after the load ended still leaves it")
    func cancelledAfterTheLoad() async {
        let (flight, place) = Flight.start(Task { UIImage() })
        await Task {
            _ = await place.result(beforeLeaving: { withUnsafeCurrentTask { $0?.cancel() } })
            #expect(Task.isCancelled)
        }.value
        #expect(flight.isOver, "the finished load stays, and every later view gets its old result")
        #expect(flight.join() == nil)
    }

    @Test("A picture that was decoding when the cache was purged does not fill it again")
    func purgeWhileDecoding() async throws {
        server.respond { _ in .init(status: 200, headers: ["ETag": "\"big\""], body: Self.large) }
        // Purges from before the decode to after it. Whenever it comes, the picture is not in the cache afterwards.
        for delay in stride(from: 10, through: 150, by: 10) {
            let loader = loader()
            let load = Task { try await loader.image(for: .media(ref: "r", key: "1_photo"), maxPixelSize: 4096) }
            try await Task.sleep(for: .milliseconds(delay))
            await loader.purge()
            guard case let .success(image) = await load.result else { continue }
            let again = try await loader.image(for: .media(ref: "r", key: "1_photo"), maxPixelSize: 4096)
            #expect(again !== image, "the picture came from the cache after a purge at \(delay) ms")
        }
    }

    private static let large = pngData(width: 6000, height: 6000)

    @Test("Every load asks the server again, so its access checks run each time")
    func revalidatesEveryLoad() async throws {
        server.respond { _ in .init(status: 200, headers: ["ETag": "\"same\""], body: Self.png) }
        let loader = loader()
        let first = try await loader.image(for: .thumbnail(size: .large, ref: "r", key: "1_photo"), maxPixelSize: 400)
        let second = try await loader.image(for: .thumbnail(size: .large, ref: "r", key: "1_photo"), maxPixelSize: 400)
        #expect(server.requests.count == 2)
        // Same ETag: the decoded image is reused, only the decode is spared.
        #expect(first === second)
    }

    @Test("Loads of one image in flight together share one request")
    func sharesInFlight() async throws {
        server.respond { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return .init(status: 200, body: Self.png)
        }
        let loader = loader()
        async let a = loader.image(for: .avatar(ref: "shared"), maxPixelSize: 100)
        async let b = loader.image(for: .avatar(ref: "shared"), maxPixelSize: 100)
        async let c = loader.image(for: .avatar(ref: "shared"), maxPixelSize: 100)
        let images = try await [a, b, c]
        #expect(images.count == 3)
        #expect(server.requests.count == 1)
    }

    @Test("403 is the downloads-off tile, 404 the missing tile, and neither ends the session")
    func forbiddenAndMissing() async {
        let loader = loader()
        server.respond { _ in .json(#"{"detail": "Downloads disabled for this account"}"#, status: 403) }
        await #expect(throws: MediaFailure.downloadsOff) {
            try await loader.image(for: .thumbnail(size: .large, ref: "r", key: "2_photo"), maxPixelSize: 400)
        }
        server.respond { _ in .json(#"{"detail": "Not found"}"#, status: 404) }
        await #expect(throws: MediaFailure.missing) {
            try await loader.image(for: .thumbnail(size: .large, ref: "r", key: "3_video"), maxPixelSize: 400)
        }
        #expect(ended.count == 0)
    }

    @Test("A 401 tells the session store, with the client that got it")
    func unauthorized() async {
        server.respond { _ in .json(#"{"detail": "Not authenticated"}"#, status: 401) }
        let loader = loader()
        await #expect(throws: MediaFailure.sessionEnded) {
            try await loader.image(for: .avatar(ref: "gone"), maxPixelSize: 100)
        }
        #expect(ended.count == 1)
        #expect(ended.contains(loader.client))
    }

    @Test("Bytes that are not an image fail as undecodable")
    func undecodable() async {
        server.respond { _ in .init(status: 200, body: Data("not an image".utf8)) }
        await #expect(throws: MediaFailure.undecodable) {
            try await loader().image(for: .avatar(ref: "bad"), maxPixelSize: 100)
        }
    }

    @Test("A load nobody waits for any more is cancelled")
    func cancellation() async {
        server.respond { _ in
            Thread.sleep(forTimeInterval: 0.5)
            return .init(status: 200, body: Self.png)
        }
        let loader = loader()
        let task = Task { try await loader.image(for: .avatar(ref: "slow"), maxPixelSize: 100) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        #expect(throws: MediaFailure.failed(.transport(.cancelled))) { try result.get() }
        // A new load after the cancelled one starts its own request.
        server.respond { _ in .init(status: 200, body: Self.png) }
        _ = try? await loader.image(for: .avatar(ref: "slow"), maxPixelSize: 100)
        #expect(server.requests.count == 2)
    }

    @Test("A document lands under its ref and key with a safe name; 403 and wipe behave")
    func files() async throws {
        let root = Self.scratch()
        let store = FileStore(root: root)
        let client = APIClient(server: server.address, cookie: "files", configuration: MockServer.configuration(),
                               cache: MockServer.cache())
        server.respond { _ in .init(status: 200, headers: ["Content-Type": "application/pdf"], body: Data("%PDF".utf8)) }
        let url = try await store.download(ref: "ref", key: "12_document", fileName: "../../notes.pdf", client: client)
        #expect(url == root.appending(path: "ref/12_document/notes.pdf"))
        #expect(try Data(contentsOf: url) == Data("%PDF".utf8))
        #expect(server.requests.first?.path == "/media/ref/12_document")

        // The chat's name for the file, without the archive's number. Another message's file of that name is another file.
        server.respond { .init(status: 200, body: Data($0.path.utf8)) }
        let first = try await store.download(ref: "ref", key: "14_document", fileName: "1543569123_plan.png", client: client)
        let second = try await store.download(ref: "ref", key: "15_document", fileName: "1543569999_plan.png", client: client)
        #expect([first, second].map(\.lastPathComponent) == ["plan.png", "plan.png"])
        #expect(try String(contentsOf: first, encoding: .utf8) == "/media/ref/14_document")
        #expect(try String(contentsOf: second, encoding: .utf8) == "/media/ref/15_document")
        // Downloading again replaces the file.
        _ = try await store.download(ref: "ref", key: "12_document", fileName: "../../notes.pdf", client: client)

        server.respond { _ in .json(#"{"detail": "Downloads disabled for this account"}"#, status: 403) }
        await #expect(throws: MediaFailure.downloadsOff) {
            try await store.download(ref: "ref", key: "13_document", fileName: nil, client: client)
        }
        store.wipe()
        #expect(!FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
    }

    @Test("A download that finishes after the sign-out puts no file in its place, and replaces none of the next session")
    @MainActor func lateDownload() async throws {
        let old = APIClient(server: server.address, cookie: "old", configuration: MockServer.configuration(), cache: MockServer.cache())
        let new = APIClient(server: server.address, cookie: "new", configuration: MockServer.configuration(), cache: MockServer.cache())
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "old", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        server.respond { _ in .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#) }
        await store.restore()
        guard case let .ready(session) = store.phase else { Issue.record("no session"); return }
        func finished(_ text: String) throws -> URL {
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try Data(text.utf8).write(to: file)
            return file
        }
        let target = store.files.destination(ref: "r", key: "1_document", fileName: "plan.pdf")
        // The bytes are here, and the move into place comes only after the server ended the session.
        let late = try finished("old")
        await store.sessionEnded(session.client)
        #expect(throws: MediaFailure.failed(.transport(.cancelled))) { try store.files.place(late, at: target, from: session.client) }
        #expect(!FileManager.default.fileExists(atPath: target.path(percentEncoded: false)))

        try store.files.place(finished("new"), at: target, from: new)
        old.end()
        #expect(throws: MediaFailure.self) { try store.files.place(late, at: target, from: old) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "new")
        store.files.wipe()
        try FileManager.default.removeItem(at: late)
    }

    @Test("A file name of dots, spaces or slashes lands in its own folder and deletes no other file",
          arguments: ["..", ".", " ..", ". .", " . . ", "   ", "/", "//", "../", "a/ ..", "1543569123_ ..", "1543569123_..",
                      "\u{00A0}..", "\\.."])
    func namesOfDots(name: String) async throws {
        let root = Self.scratch()
        let store = FileStore(root: root)
        defer { store.wipe() }
        let client = APIClient(server: server.address, cookie: "files", configuration: MockServer.configuration(),
                               cache: MockServer.cache())
        server.respond { .init(status: 200, body: Data($0.path.utf8)) }
        let other = try await store.download(ref: "ref", key: "1_document", fileName: "plan.png", client: client)
        let file = try await store.download(ref: "ref", key: "2_document", fileName: name, client: client)
        #expect(FileManager.default.fileExists(atPath: other.path(percentEncoded: false)), "the other file is gone")
        #expect(try String(contentsOf: file, encoding: .utf8) == "/media/ref/2_document")
        #expect(file.standardizedFileURL.deletingLastPathComponent().lastPathComponent == "2_document")
    }

    /// The letter `count` times.
    private static func many(_ letter: String, _ count: Int) -> String { String(repeating: letter, count: count) }

    private static let names: [(archived: String, shown: String)] = [
        ("1543569123_plan.png", "plan.png"), ("reports/2026/plan: b.pdf", "plan_ b.pdf"), ("  ", "File"), (" ..", "File"),
        ("\(many("é", 300)).pdf", "\(many("é", 118)).pdf"), (many("a", 300), many("a", 240)),
        ("a.\(many("b", 300))", "a.\(many("b", 238))"),
        // One letter with more marks than a name holds: nothing is left of it.
        ("a\(many("\u{301}", 300)).pdf", "File"),
    ]

    @Test("A file is saved under the name its cell shows", arguments: names)
    func oneName(archived: String, shown: String) async throws {
        let root = Self.scratch()
        let client = APIClient(server: server.address, cookie: "files", configuration: MockServer.configuration(),
                               cache: MockServer.cache())
        let loader = MediaLoader(client: client, files: FileStore(root: root)) { _ in }
        defer { loader.files.wipe() }
        server.respond { _ in .init(status: 200, body: Data("%PDF".utf8)) }
        let json = try JSONSerialization.data(withJSONObject: ["id": "1_document", "type": "document", "file_name": archived])
        let media = try ArchiveDecoder.decode(MessageMedia.self, from: json)
        #expect(DocumentName.title(of: media) == shown)
        #expect(try await loader.file(ref: "ref", media: media).lastPathComponent == shown)
    }

    @Test("File names from the server cannot leave the folder")
    func safeNames() {
        #expect(FileStore.safeName("../../etc/passwd") == "passwd")
        #expect(FileStore.safeName("..") == nil)
        #expect(FileStore.safeName(".hidden") == "hidden")
        #expect(FileStore.safeName("a:b.txt") == "a_b.txt")
        #expect(FileStore.safeName("") == nil)
        let root = URL(filePath: "/tmp/Media/")
        let url = FileStore(root: root).destination(ref: "../x", key: "1_document", fileName: nil)
        #expect(url.path(percentEncoded: false) == "/tmp/Media/x/1_document/1_document")
    }
}

/// Serialized: the app keeps one loader for the signed-in session, and a sign-out in one test ends the other's loads.
@MainActor
@Suite("Media wipe", .serialized)
struct MediaWipeTests {
    @Test("A photo whose tile grows loads again at the new size")
    func photoGrows() async throws {
        let server = MockServer { request in
            if request.path == "/api/auth/check" {
                return .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            }
            let thumbnail = request.path.contains("/thumb")
            return .init(status: 200, body: pngData(width: thumbnail ? 320 : 1200, height: thumbnail ? 160 : 600))
        }
        let vault = MemoryVault(StoredSession(server: server.address, cookie: "c", cookieExpires: nil,
                                              username: "family", role: .viewer, noDownload: false))
        let suite = "tgarchive.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "installMarker")
        let store = SessionStore(vault: vault, defaults: defaults, configuration: MockServer.configuration(),
                                 cache: MockServer.cache(), files: FakeArchive.files())
        await store.restore()
        let media = try #require(try ThreadFixture.decode(
            #"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_photo", "type": "photo", "width": 1200, "height": 600}}"#).media)
        func photo(_ pixels: Int) -> some View {
            PhotoImage(ref: "r", media: media, maxPixelSize: pixels).environment(store)
        }
        func requested(_ path: String) async throws -> Bool {
            for _ in 0..<500 {
                if server.requests.contains(where: { $0.path == path }) { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: photo(100))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        // The thumbnail is enough for a small tile.
        #expect(try await requested("/media/thumb/400/r/1_photo"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!server.requests.contains { $0.path == "/media/r/1_photo" })

        host.rootView = photo(800)
        #expect(try await requested("/media/r/1_photo"), "the larger tile kept the small picture")
    }

    @Test("A video still whose tile grows loads again at the new size")
    func stillGrows() async throws {
        let (server, store, _) = try await signedIn(photo: 0, logout: 0)
        server.respond { _ in .init(status: 200, body: pngData(width: 320, height: 160)) }
        let asked = server.requests.count
        func still(_ pixels: Int) -> some View {
            RemoteImage(endpoint: .thumbnail(size: .large, ref: "r", key: "1_video"), maxPixelSize: pixels) { image in
                image
            } placeholder: { Color.clear }.environment(store)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: still(100))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<500 where server.requests.count < asked + 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests.count == asked + 1)
        host.rootView = still(300)
        for _ in 0..<300 where server.requests.count < asked + 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.requests.count == asked + 2, "the larger tile kept the small picture")
    }

    /// A store signed in to a server whose photos have no thumbnail and take `photo` seconds, and whose sign-out
    /// takes `logout`.
    private func signedIn(photo: TimeInterval, logout: TimeInterval) async throws -> (MockServer, SessionStore, MediaLoader) {
        let picture = pngData(width: 1200, height: 600)
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/check": .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            case "/api/logout": .init(status: 200, headers: ["Content-Type": "application/json"],
                                      body: Data(#"{"success": true}"#.utf8), delay: logout)
            case let path where path.contains("/thumb"): .init(status: 404)
            default: .init(status: 200, body: picture, delay: photo)
            }
        }
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        await store.restore()
        guard case let .ready(session) = store.phase else { throw MediaFailure.sessionEnded }
        return (server, store, MediaLoader.current(for: session, in: store))
    }

    private func load(_ count: Int, from loader: MediaLoader) -> [Task<Void, any Error>] {
        (1...count).map { id in
            Task { try await loader.photo(ref: "r", key: "\(id)_photo", maxPixelSize: 800, originalPixelSize: 1200) { _ in } }
        }
    }

    private func originals(of server: MockServer) -> Int {
        server.requests.count { $0.path.hasPrefix("/media/r/") }
    }

    private func waitForThree(_ server: MockServer, asked: Int) async throws {
        for _ in 0..<1000 where originals(of: server) < 3 || server.requests.count(where: { $0.path.contains("/thumb") }) < asked {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(originals(of: server) == 3)
    }

    @Test("Leaving a session stops its photos at once, not when a slow server has answered the sign-out",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func signOutUnderLoad(opensTheDemo: Bool) async throws {
        let (server, store, loader) = try await signedIn(photo: 0.6, logout: 2)
        let loads = load(8, from: loader)
        try await waitForThree(server, asked: 8)
        // Another sign-in releases the old session on a path of its own.
        if opensTheDemo { try await store.startDemo() } else { await store.signOut() }
        #expect(server.requests(to: "/api/logout").count == 1)
        #expect(originals(of: server) == 3, "a waiting photo started during the sign-out")
        for load in loads {
            let result = await load.result
            #expect(throws: MediaFailure.failed(.transport(.cancelled))) { try result.get() }
        }
    }

    @Test("A sign-out ends the loader of its own store only", .timeLimit(.minutes(1)))
    func ownLoader() async throws {
        let (_, first, ended) = try await signedIn(photo: 0, logout: 0)
        let (server, second, kept) = try await signedIn(photo: 0.1, logout: 0)
        await first.signOut()
        for load in load(2, from: kept) { try await load.value }
        #expect(originals(of: server) == 2)
        for load in load(1, from: ended) { await #expect(throws: MediaFailure.self) { try await load.value } }
        await second.signOut()
    }

    @Test("One loader per session; sign-out drops it and deletes the downloaded files")
    func wipe() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/check": .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            default: .json(#"{"success": true}"#)
            }
        }
        let vault = MemoryVault(StoredSession(server: server.address, cookie: "c", cookieExpires: nil,
                                              username: "family", role: .viewer, noDownload: false))
        let suite = "tgarchive.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "installMarker")
        let store = SessionStore(vault: vault, defaults: defaults, configuration: MockServer.configuration(),
                                 cache: MockServer.cache(), files: FakeArchive.files())
        await store.restore()
        guard case let .ready(session) = store.phase else {
            Issue.record("expected a ready session, got \(store.phase)")
            return
        }
        let loader = MediaLoader.current(for: session, in: store)
        #expect(MediaLoader.current(for: session, in: store) === loader)

        let marker = store.files.root.appending(path: "ref/1_document/file.txt")
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: marker)

        await store.signOut()
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        await store.restore()
        #expect(store.phase == .connect)
    }
}

/// Against the demo server: the HTTP cache revalidates media with the server, and after sign-out nothing
/// cached is shown.
@Suite("Live media", .serialized, .enabled(if: LiveServer.baseURL != nil, "TGARCHIVE_DEMO_URL is not set"))
struct LiveMediaTests {
    /// The status of every network transaction of one request, as the system saw it.
    final class Metrics: NSObject, URLSessionTaskDelegate, Sendable {
        private let statuses = Mutex<[Int]>([])
        var networkStatuses: [Int] { statuses.withLock { $0 } }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let codes = metrics.transactionMetrics
                .filter { $0.resourceFetchType == .networkLoad }
                .compactMap { ($0.response as? HTTPURLResponse)?.statusCode }
            statuses.withLock { $0 += codes }
        }
    }

    @MainActor
    @Test("An avatar is revalidated with a 304, and after sign-out the old cookie gets 401, not the cached copy")
    func revalidationAndSignOut() async throws {
        let baseURL = try #require(LiveServer.baseURL)
        let vault = MemoryVault()
        let suite = "tgarchive.live.media.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "installMarker")
        let cache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0, directory: nil)
        let store = SessionStore(vault: vault, defaults: defaults, configuration: .ephemeral, cache: cache)

        // One sign-in for the whole test: sign-ins share a limit of 15 per client IP in 5 minutes.
        try await store.connect(baseURL)
        try await store.signIn(username: LiveServer.username, password: LiveServer.password)
        guard case let .ready(session) = store.phase else {
            Issue.record("not signed in: \(store.phase)")
            return
        }
        let client = session.client
        let chats: ChatsPage = try await client.get(.chats())
        let chat = try #require(chats.chats.first { $0.avatarURL != nil })
        let request = client.request(for: .avatar(ref: chat.ref))

        let first = Metrics()
        let (firstData, firstResponse) = try await client.urlSession.data(for: request, delegate: first)
        #expect((firstResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(first.networkStatuses == [200])
        #expect(cache.cachedResponse(for: request) != nil)

        let second = Metrics()
        let (secondData, secondResponse) = try await client.urlSession.data(for: request, delegate: second)
        #expect((secondResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(secondData == firstData)
        // The cached copy was not reused on its own: the server was asked and answered 304.
        #expect(second.networkStatuses == [304])

        let loader = MediaLoader.current(for: session, in: store)
        let image = try await loader.image(for: .avatar(ref: chat.ref), maxPixelSize: 160)
        #expect(image.size.width > 0)

        await store.signOut()
        #expect(cache.cachedResponse(for: request) == nil)

        // A client still holding the old cookie and the same cache gets 401, never the copy it kept.
        let stale = APIClient(server: session.stored.server, cookie: session.stored.cookie,
                              configuration: .ephemeral, cache: cache)
        let staleEnded = EndedClients()
        let staleLoader = MediaLoader(client: stale, files: FileStore(root: URL.temporaryDirectory
            .appending(path: "tgarchive-live-\(UUID().uuidString)"))) { staleEnded.record($0) }
        await #expect(throws: MediaFailure.sessionEnded) {
            try await staleLoader.image(for: .avatar(ref: chat.ref), maxPixelSize: 160)
        }
        #expect(staleEnded.count == 1)
    }
}
