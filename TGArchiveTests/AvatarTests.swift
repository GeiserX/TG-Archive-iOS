import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// A chat's picture that was shown once does not turn back into letters because the server is slow or fails.
@MainActor
@Suite("Avatars")
struct AvatarTests {
    private static let avatar = Endpoint.avatar(ref: "r")
    private nonisolated static let png = MockServer.Response(headers: ["Content-Type": "image/png", "ETag": "\"1\""],
                                                             body: pngData(width: 200, height: 200))

    private func screen(_ store: SessionStore, _ endpoint: Endpoint = avatar, pixels: Int = 100) throws -> HostedScreen {
        try HostedScreen(RemoteImage(endpoint: endpoint, maxPixelSize: pixels) { _ in Text(verbatim: "picture") }
            placeholder: { Text(verbatim: $0 == nil ? "letters" : "letters, failed") }.environment(store))
    }

    private func signedIn(_ server: MockServer) async throws -> (SessionStore, MediaLoader) {
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        await store.restore()
        guard case let .ready(session) = store.phase else { throw MediaFailure.sessionEnded }
        return (store, MediaLoader.current(for: session, in: store))
    }

    @Test("It stays when the server fails or is slow, at any size",
          arguments: [MockServer.Response(status: 502), .init(failure: .notConnectedToInternet), .init(status: 200, delay: 30)])
    func stays(_ answer: MockServer.Response) async throws {
        let server = MockServer { _ in Self.png }
        let (store, _) = try await signedIn(server)
        let first = try screen(store)
        #expect(await first.wait { $0.element("picture") != nil })

        server.respond { _ in answer }
        let asked = server.requests(to: "/media/avatar/r").count
        let again = try screen(store, pixels: 60)
        #expect(await again.wait { _ in server.requests(to: "/media/avatar/r").count > asked })
        try await Task.sleep(for: .milliseconds(300))
        #expect(again.element("picture") != nil)
        #expect(again.element { $0.hasPrefix("letters") } == nil)
    }

    @Test("It goes when the server refuses it", arguments: [403, 404, 410])
    func refused(status: Int) async throws {
        let server = MockServer { _ in Self.png }
        let (store, loader) = try await signedIn(server)
        #expect(await (try screen(store)).wait { $0.element("picture") != nil })
        server.respond { _ in .init(status: status) }
        #expect(await (try screen(store)).wait { $0.element("letters, failed") != nil })
        #expect(loader.shownAvatar(Self.avatar) == nil)
    }

    @Test("The larger size is kept, other pictures are not, and a purge forgets it")
    func kept() async throws {
        let server = MockServer { _ in Self.png }
        let (_, loader) = try await signedIn(server)
        let thumbnail = Endpoint.thumbnail(size: .large, ref: "r", key: "1_photo", version: nil)
        _ = try await loader.image(for: Self.avatar, maxPixelSize: 100)
        _ = try await loader.image(for: Self.avatar, maxPixelSize: 40)
        _ = try await loader.image(for: thumbnail, maxPixelSize: 100)
        #expect(loader.shownAvatar(Self.avatar)?.longSide == 100)
        #expect(loader.shownAvatar(.senderAvatar(ref: "r", messageID: 1)) == nil)
        #expect(loader.shownAvatar(thumbnail) == nil)
        await loader.purge()
        #expect(loader.shownAvatar(Self.avatar) == nil)
    }
}
