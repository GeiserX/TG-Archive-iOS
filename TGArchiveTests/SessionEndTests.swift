import Foundation
import SwiftUI
import Testing
@testable import TGArchive

/// What a session leaves behind, here and on the server, and what the app says about it.
@MainActor
@Suite("Session end")
struct SessionEndTests {
    private func signedIn(_ server: MockServer, vault: MemoryVault = MemoryVault()) async throws -> SessionStore {
        try vault.save(StoredSession(server: server.address, cookie: "c", cookieExpires: nil, username: "family",
                                     role: .viewer, noDownload: false))
        let store = FakeArchive.store(vault: vault)
        await store.restore()
        guard case .ready = store.phase else { throw SessionError.noServer }
        return store
    }

    private nonisolated static let check = MockServer.Response.json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)

    private func leaveAFile(in files: FileStore) throws -> String {
        let file = files.root.appending(path: "r/1_document/file.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        return file.path(percentEncoded: false)
    }

    // MARK: - Other Server, cancelled

    @Test("Cancel on Other Server calls off its request: a late answer changes no server and ends no session")
    func cancelledProbe() async throws {
        let gate = MockServer.Gate()
        let home = MockServer(handler: FakeArchive.handler())
        let other = MockServer { _ in
            var answer = MockServer.Response.json(#"{"authenticated": false, "auth_required": true}"#)
            answer.gate = gate
            return answer
        }
        let vault = MemoryVault()
        let store = FakeArchive.store(vault: vault)
        try await store.connect(home.address.baseURL.absoluteString)
        let cancelled = Counter()
        let screen = try HostedScreen(ConnectView(initialAddress: other.address.baseURL.absoluteString,
                                                  onCancel: { cancelled.count += 1 }).environment(store))
        let go = String(localized: "connect.continue"), cancel = String(localized: "common.cancel")
        #expect(await screen.wait { $0.element(go) != nil && $0.element(cancel) != nil })
        #expect(try #require(screen.element(go)).accessibilityActivate())
        #expect(await screen.wait { _ in other.requests.count == 1 })
        #expect(try #require(screen.element(cancel)).accessibilityActivate())
        #expect(await screen.wait { _ in cancelled.count == 1 })

        try await store.signIn(username: "admin", password: "x")
        let phase = store.phase
        gate.open()
        try await Task.sleep(for: .milliseconds(500))
        #expect(store.phase == phase)
        #expect(vault.stored?.server == home.address)
        #expect(store.lastServer == home.address.baseURL.absoluteString)
        #expect(home.requests(to: "/api/logout").isEmpty)
    }

    // MARK: - What the server said to the sign-out

    @Test("Only success, or a 401, confirms a sign-out; the login goes from the device whatever the answer", arguments: [
        (MockServer.Response.json(#"{"success": true}"#), true), (.json(#"{"detail": "Not authenticated"}"#, status: 401), true),
        (.json(#"{"success": false}"#), false), (.json("{}"), false), (.json("<html></html>"), false),
        (.json(#"{"detail": "Forbidden"}"#, status: 403), false), (.init(status: 502), false), (.init(status: 429), false),
        (.transportFailure(.timedOut), false),
    ])
    func confirmed(_ answer: MockServer.Response, _ isConfirmed: Bool) async throws {
        let server = MockServer { $0.path == "/api/logout" ? answer : Self.check }
        let vault = MemoryVault()
        let store = try await signedIn(server, vault: vault)
        await store.signOut()
        #expect(store.signOutUnconfirmedAt == (isConfirmed ? nil : server.address))
        #expect(vault.stored == nil)
    }

    @Test("The sign-in page of that server says that the session may still be active, another server's says nothing")
    func notice() async throws {
        let server = MockServer { $0.path == "/api/logout" ? .init(status: 502) : Self.check }
        let store = try await signedIn(server)
        await store.signOut()
        let notice = String(localized: "signin.notice.localSignOut")
        func page(_ address: ServerAddress) throws -> HostedScreen {
            try HostedScreen(SignInView(server: address, prefilledToken: nil, reason: nil, username: nil, onChangeServer: {})
                .environment(store))
        }
        let own = try page(server.address)
        #expect(await own.wait { $0.element { $0.contains(notice) } != nil })
        let address = MockServer().address
        let other = try page(address)
        #expect(await other.wait { $0.element { $0.contains(address.hostAndPort) } != nil })
        #expect(other.element { $0.contains(notice) } == nil)
    }

    @Test("The warning about a session that may still be active goes with the next sign-in there, and as a new sign-out starts")
    func warningEnds() async throws {
        let gate = MockServer.Gate()
        let signIn = FakeArchive.handler()
        let server = MockServer { $0.path == "/api/logout" ? .init(status: 502) : signIn($0) }
        let store = FakeArchive.store(vault: MemoryVault())
        try await store.connect(server.address.baseURL.absoluteString)
        try await store.signIn(username: "admin", password: "x")
        await store.signOut()
        #expect(store.signOutUnconfirmedAt == server.address)
        try await store.signIn(username: "admin", password: "x")
        #expect(store.signOutUnconfirmedAt == nil, "the sign-in left it")

        // One from another server is on record as this sign-out starts.
        let other = MockServer { $0.path == "/api/logout" ? .init(status: 502) : signIn($0) }
        await store.signOut()
        #expect(store.signOutUnconfirmedAt == server.address)
        try await store.connect(other.address.baseURL.absoluteString)
        try await store.signIn(username: "admin", password: "x")
        #expect(store.signOutUnconfirmedAt == server.address, "a sign-in elsewhere says nothing about it")
        other.respond { _ in
            var answer = MockServer.Response.json(#"{"success": true}"#)
            answer.gate = gate
            return answer
        }
        let leaving = Task { await store.signOut() }
        for _ in 0..<2000 where other.requests(to: "/api/logout").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.signOutUnconfirmedAt == nil, "the old warning shows while the server is asked")
        gate.open()
        await leaving.value
        #expect(store.signOutUnconfirmedAt == nil)
    }

    // MARK: - Files

    /// No picture was ever shown, so no loader takes part.
    @Test("A sign-out and a session that the server ended take the downloaded files with them", arguments: [true, false])
    func filesGo(signsOut: Bool) async throws {
        let store = try await signedIn(MockServer { $0.path == "/api/logout" ? .json(#"{"success": true}"#) : Self.check })
        let file = try leaveAFile(in: store.files)
        if signsOut { await store.signOut() } else { await store.sessionEnded() }
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    @Test("A launch without a session, or with an expired one, takes away what the last login left", arguments: [true, false])
    func filesGoAtLaunch(isExpired: Bool) async throws {
        let server = MockServer(), cache = MockServer.cache()
        let vault = MemoryVault(isExpired ? StoredSession(server: server.address, cookie: "c", cookieExpires: .distantPast,
                                                          username: "family", role: .viewer, noDownload: false) : nil)
        let store = FakeArchive.store(vault: vault, cache: cache)
        let file = try leaveAFile(in: store.files)
        let url = server.address.baseURL.appending(path: "media/r/1")
        let answer = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: answer, data: Data([1])), for: URLRequest(url: url))
        #expect(cache.cachedResponse(for: URLRequest(url: url)) != nil)
        await store.restore()
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(cache.cachedResponse(for: URLRequest(url: url)) == nil)
    }

    /// A Keychain that cannot be read now.
    private struct LockedVault: SessionVault {
        func load() throws -> StoredSession? { throw KeychainError() }
        func save(_ session: StoredSession) throws {}
        func delete() throws { Issue.record("it deleted the session") }
        struct KeychainError: Error {}
    }

    @Test("A launch that cannot read the Keychain wipes nothing: the session can still be there")
    func unreadableVault() async throws {
        let cache = MockServer.cache()
        let store = FakeArchive.store(vault: LockedVault(), cache: cache)
        let file = try leaveAFile(in: store.files)
        let url = MockServer().address.baseURL.appending(path: "media/r/1")
        let answer = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: answer, data: Data([1])), for: URLRequest(url: url))
        await store.restore()
        #expect(store.phase == .connect)
        #expect(FileManager.default.fileExists(atPath: file))
        #expect(cache.cachedResponse(for: URLRequest(url: url)) != nil)
        store.files.wipe()
    }

    @Test("A launch with a session keeps its files")
    func filesStay() async throws {
        let server = MockServer { _ in Self.check }
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        let file = try leaveAFile(in: store.files)
        await store.restore()
        #expect(FileManager.default.fileExists(atPath: file))
        store.files.wipe()
    }
}
