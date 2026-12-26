import Foundation
import os

/// Original files downloaded for Quick Look, under `tmp/Media/<ref>/<key>/<file name>`, with the name the chat
/// shows. The key is one message's own, so two files of one name never share a folder. Derived data: the sign-out
/// wipe deletes all of it.
struct FileStore: Sendable {
    static let shared = FileStore(root: URL.temporaryDirectory.appending(path: "Media", directoryHint: .isDirectory))

    let root: URL
    /// Held while a file is put in its place and during a wipe. Copies of one store share it.
    private let lock = OSAllocatedUnfairLock()

    init(root: URL) { self.root = root }

    /// Where a file lands. Every part is reduced to a plain file name, so nothing a server sends can point
    /// outside `root`.
    func destination(ref: String, key: String, fileName: String?, fallback: String? = nil) -> URL {
        let name = DocumentName.display(fileName) ?? Self.safeName(fallback) ?? Self.safeName(key) ?? "file"
        return root
            .appending(path: Self.safeName(ref) ?? "chat", directoryHint: .isDirectory)
            .appending(path: Self.safeName(key) ?? "media", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .notDirectory)
    }

    /// Downloads `/media/{ref}/{key}` with the session cookie. The request goes through the session's HTTP
    /// cache, which revalidates any stored copy, so the server checks access on every open.
    func download(ref: String, key: String, version: String? = nil, fileName: String?,
                  fallback: String? = nil, client: APIClient) async throws(MediaFailure) -> URL {
        let endpoint = Endpoint.media(ref: ref, key: key, version: version)
        if let hold = client.hold(on: endpoint) { throw .failed(hold) }
        let request = client.request(for: endpoint)
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await client.urlSession.download(for: request)
        } catch {
            throw .failed(APIError.from(transport: error))
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse else { throw .failed(.transport(.badServerResponse)) }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? Data(contentsOf: temporary)) ?? Data()
            throw MediaFailure(client.error(for: http, body: body, from: endpoint))
        }
        let target = destination(ref: ref, key: key, fileName: fileName, fallback: fallback)
        try place(temporary, at: target, from: client)
        return target
    }

    /// Moves a finished download to its place, unless its session is over. A sign-out ends the client before it wipes, and
    /// the wipe waits for this move or comes before it, so nothing of the old session lands after the wipe.
    func place(_ temporary: URL, at target: URL, from client: APIClient) throws(MediaFailure) {
        let failure: MediaFailure? = hold {
            if client.hasEnded { return .failed(.transport(.cancelled)) }
            do {
                let manager = FileManager.default
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if manager.fileExists(atPath: target.path(percentEncoded: false)) {
                    try manager.removeItem(at: target)
                }
                try manager.moveItem(at: temporary, to: target)
                return nil
            } catch {
                return .failed(.transport(.cannotWriteToFile))
            }
        }
        if let failure { throw failure }
    }

    /// Deletes every downloaded file.
    func wipe() {
        hold { _ = try? FileManager.default.removeItem(at: root) }
    }

    /// Nothing is put in its place and nothing is wiped meanwhile.
    func hold<Result: Sendable>(_ work: @Sendable () -> Result) -> Result { lock.withLock(work) }

    /// The same, off the main actor: many files take a while.
    @concurrent func clear() async { wipe() }

    /// The last path component without separators, or nil when nothing is left. Dots and spaces at the start go
    /// together: a name like ` ..` would otherwise end up as the folder above, which a download replaces. A long name
    /// is cut to what the disk takes, and keeps its extension.
    static func safeName(_ text: String?) -> String? {
        guard let text else { return nil }
        let last = text.split(separator: "/").last.map(String.init) ?? ""
        let cleaned = last.replacingOccurrences(of: ":", with: "_")
            .filter { !$0.isNewline && $0 != "\0" && $0 != "\\" }
            .drop { $0 == "." || $0.isWhitespace }
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : shortened(cleaned)
    }

    /// A name on disk holds 255 bytes; an accented letter or an emoji takes several.
    private static let longestName = 240

    private static func shortened(_ name: String) -> String? {
        guard name.utf8.count > longestName else { return name }
        let dot = name.lastIndex(of: ".")
        let ending = dot.map { name[$0...] }.flatMap { $0.utf8.count <= 32 ? $0 : nil } ?? ""
        var stem = name.dropLast(ending.count)
        while stem.utf8.count + ending.utf8.count > longestName { stem.removeLast() }
        return stem.isEmpty ? nil : String(stem) + ending
    }
}
