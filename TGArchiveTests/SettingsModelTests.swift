import SwiftUI
import Testing
@testable import TGArchive

@MainActor
@Suite("Settings")
struct SettingsModelTests {
    private let vault = MemoryVault()
    private let cache = MockServer.cache()

    /// A store signed in to `server` through the sign-in flow.
    private func signedIn(_ server: MockServer, token: Bool = false) async throws -> (SessionStore, Session) {
        let store = FakeArchive.store(vault: vault, cache: cache)
        try await store.connect(server.address.baseURL.absoluteString)
        if token {
            try await store.signIn(token: "demo-share-link-not-a-secret")
        } else {
            try await store.signIn(username: "admin", password: "pw")
        }
        guard case let .ready(session) = store.phase else { throw CancellationError() }
        return (store, session)
    }

    private func stored(role: StoredSession.Role, username: String?) -> StoredSession {
        StoredSession(server: ServerAddress.parse("archive.example.com")!.address, cookie: "c", cookieExpires: nil,
                      username: username, role: role, noDownload: false)
    }

    @Test("Who is signed in: owner and viewer show their name, a share link its label, an open server neither")
    func signedInAs() {
        let owner = stored(role: .master, username: "admin")
        #expect(SettingsModel.accountName(for: owner) == "admin")
        #expect(SettingsModel.roleLabel(for: owner) == String(localized: "settings.role.master"))

        let viewer = stored(role: .viewer, username: "family")
        #expect(SettingsModel.accountName(for: viewer) == "family")
        #expect(SettingsModel.roleLabel(for: viewer) == String(localized: "settings.role.viewer"))

        let link = stored(role: .token, username: "token:Hike photos")
        #expect(SettingsModel.accountName(for: link) == nil)
        #expect(SettingsModel.roleLabel(for: link).contains("Hike photos"))
        #expect(!SettingsModel.roleLabel(for: link).contains("token:"))

        let unnamed = stored(role: .token, username: "token:")
        #expect(SettingsModel.roleLabel(for: unnamed) == String(localized: "settings.role.token"))

        let open = stored(role: .anonymous, username: nil)
        #expect(SettingsModel.accountName(for: open) == nil)
        #expect(SettingsModel.roleLabel(for: open) == String(localized: "settings.role.anonymous"))

        let labels = [owner, viewer, unnamed, open].map(SettingsModel.roleLabel(for:))
        #expect(Set(labels).count == labels.count)
    }

    @Test("The archive figures load from /api/stats and show when the server allows it")
    func statsShown() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let (store, session) = try await signedIn(server)
        let model = SettingsModel()

        await model.load(session, store: store)

        let stats = try #require(model.visibleStats)
        #expect(stats.chats == 16)
        #expect(stats.messages == 409)
        #expect(stats.mediaFiles == 46)
        #expect(stats.lastBackupTime != nil)
        #expect(server.requests(to: "/api/stats").first?.cookie == "viewer_auth=\(FakeArchive.cookie)")
    }

    @Test("The archive figures stay hidden when the server's owner turned them off")
    func statsHidden() async throws {
        let server = MockServer(handler: FakeArchive.handler(
            stats: .json(#"{"chats": 3, "messages": 40, "show_stats": false}"#)))
        let (store, session) = try await signedIn(server)
        let model = SettingsModel()

        await model.load(session, store: store)

        #expect(model.stats?.chats == 3)
        #expect(model.visibleStats == nil)
    }

    @Test("A 401 on the figures ends the session; an offline server is a banner and keeps it")
    func statsErrors() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let (store, session) = try await signedIn(server)
        let model = SettingsModel()

        server.respond { _ in .transportFailure(.notConnectedToInternet) }
        await model.load(session, store: store)
        #expect(model.error == .transport(.notConnectedToInternet))
        #expect(store.phase == .ready(session))

        server.respond { _ in .json(#"{"detail": "Not authenticated"}"#, status: 401) }
        await model.load(session, store: store)
        #expect(store.phase == .signIn(server.address, prefilledToken: nil, reason: .ended))
        #expect(vault.stored == nil)
    }

    @Test("Sign out tells the server with the cookie, then wipes the session and returns to sign-in")
    func signOut() async throws {
        let server = MockServer(handler: FakeArchive.handler(signedIn: "auth-check-token"))
        let (store, _) = try await signedIn(server, token: true)
        #expect(vault.stored != nil)
        let model = SettingsModel()

        await model.signOut(using: store)

        let logout = try #require(server.requests(to: "/api/logout").last)
        #expect(logout.cookie == "viewer_auth=\(FakeArchive.cookie)")
        #expect(vault.stored == nil)
        #expect(store.phase == .signIn(server.address, prefilledToken: nil, reason: nil))
        #expect(store.signOutUnconfirmedAt == nil)
        #expect(!model.isSigningOut)
    }

    @Test("The server address and the username stay after a sign-out, as its question says")
    func staysToFillIn() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let (store, _) = try await signedIn(server)
        await SettingsModel().signOut(using: store)
        #expect(vault.stored == nil)
        #expect(store.lastServer == server.address.baseURL.absoluteString)
        #expect(store.lastUsername == "admin")
    }

    @Test("The server's row shows a port that is not the usual one", arguments: [
        ("https://archive.example.com:8443", "archive.example.com:8443"), ("https://archive.example.com:443", "archive.example.com"),
    ])
    func port(_ address: String, _ shown: String) async throws {
        let server = try #require(ServerAddress.parse(address)).address
        let client = APIClient(server: server, cookie: nil, configuration: MockServer.configuration(), cache: cache)
        let session = Session(stored: StoredSession(server: server, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(SettingsView(session: session).environment(FakeArchive.store(vault: vault)))
        let label = String(localized: "settings.server")
        #expect(await screen.wait { $0.element { $0.hasPrefix(label) } != nil })
        let row = try #require(screen.element { $0.hasPrefix(label) })
        #expect([row.accessibilityLabel, row.accessibilityValue].contains { $0?.hasSuffix(shown) == true }
            || screen.element(shown) != nil)
    }

    @Test("Disconnect from an open server calls nothing and returns to connect")
    func disconnect() async throws {
        let server = MockServer { _ in .json(#"{"authenticated": false, "auth_required": false}"#) }
        let store = FakeArchive.store(vault: vault, cache: cache)
        try await store.connect(server.address.baseURL.absoluteString)
        let before = server.requests.count
        let model = SettingsModel()

        await model.signOut(using: store)

        #expect(server.requests.count == before)
        #expect(store.phase == .connect)
        #expect(vault.stored == nil)
    }

    @Test("Clear cache empties the HTTP cache and the downloaded files, and keeps the session")
    func clearCache() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let (store, session) = try await signedIn(server)
        let url = Endpoint.thumbnail(size: .large, ref: "c1", key: "1_photo").url(base: server.address.baseURL)
        let request = URLRequest(url: url)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data([1, 2, 3])), for: request)
        #expect(cache.cachedResponse(for: request) != nil)
        let model = SettingsModel()

        let file = store.files.root.appending(path: "c1/1_document/notes.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)

        await model.clearCache(session, store: store)

        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        #expect(cache.cachedResponse(for: request) == nil)
        #expect(model.cacheCleared)
        #expect(store.phase == .ready(session))
        #expect(vault.stored != nil)
    }

    @Test("The archive figures come in under Sign Out, and move no row")
    func lateFigures() async throws {
        let gate = MockServer.Gate()
        let archive = FakeArchive.handler()
        let server = MockServer { request in
            var response = archive(request)
            if request.path == "/api/stats" { response.gate = gate }
            return response
        }
        let (store, session) = try await signedIn(server)
        let screen = try HostedScreen(SettingsView(session: session).environment(store))
        let signOut = String(localized: "settings.signOut"), figure = String(localized: "settings.stats.messages")
        #expect(await screen.wait { $0.element(signOut) != nil && !server.requests(to: "/api/stats").isEmpty })
        let before = try #require(screen.element(signOut)).accessibilityFrame
        #expect(screen.element { $0.hasPrefix(figure) } == nil)
        gate.open()
        #expect(await screen.wait {
            guard let row = $0.element({ $0.hasPrefix(figure) }), let button = $0.element(signOut) else { return false }
            return row.accessibilityFrame.minY >= button.accessibilityFrame.maxY
        }, "the figures are not under Sign Out")
        let after = try #require(screen.element(signOut)).accessibilityFrame
        #expect(after == before, "Sign Out went from \(before) to \(after)")
    }

    @Test("Clear Cache promises a new download only where one can come")
    func clearCacheFooter() throws {
        func footer(noDownload: Bool) -> String {
            let stored = StoredSession(server: ServerAddress.parse("archive.example.com")!.address, cookie: "c", cookieExpires: nil,
                                       username: "family", role: .viewer, noDownload: noDownload)
            let client = APIClient(server: stored.server, cookie: nil, configuration: MockServer.configuration(), cache: cache)
            return SettingsModel.clearCacheFooter(for: Session(stored: stored, client: client))
        }
        #expect(footer(noDownload: false) == String(localized: "settings.clearCache.footer"))
        #expect(footer(noDownload: true) == String(localized: "settings.clearCache.footer.kept"))
        let demo = StoredSession(server: DemoArchive.address, cookie: nil, cookieExpires: nil, username: nil, role: .anonymous,
                                 noDownload: false)
        #expect(SettingsModel.clearCacheFooter(for: Session(stored: demo, client: DemoArchive.client()))
            == String(localized: "settings.clearCache.footer.kept"))
    }
}
