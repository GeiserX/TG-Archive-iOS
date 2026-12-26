import Foundation
import SwiftUI
import Synchronization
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

    /// The old login is still in the Keychain, so the demo asks its server to end it, and the server takes its time.
    @Test("Cancel on Other Server calls off the demo too: it opens nothing, and takes no newer login with it")
    func cancelledDemo() async throws {
        let gate = MockServer.Gate(), isSlow = Mutex(false)
        let archive = FakeArchive.handler()
        let server = MockServer { request in
            if request.path == "/api/auth/check", request.cookie == "viewer_auth=c" { return Self.check }
            var answer = archive(request)
            if request.path == "/api/logout", isSlow.withLock({ let was = $0; $0 = false; return was }) { answer.gate = gate }
            return answer
        }
        let (vault, defaults) = moody(server, isInstalled: true)
        let store = await launch(vault, defaults)
        vault.refuses.withLock { $0.delete = true }
        await store.signOut()
        vault.refuses.withLock { $0.delete = false }
        #expect(vault.slot.stored != nil)
        isSlow.withLock { $0 = true }

        let cancelled = Counter(), opened = Counter()
        let screen = try HostedScreen(ConnectView(onCancel: { cancelled.count += 1 }, onConnected: { opened.count += 1 })
            .environment(store))
        let demo = String(localized: "connect.demo"), cancel = String(localized: "common.cancel")
        #expect(await screen.wait { $0.element(demo) != nil && $0.element(cancel) != nil })
        #expect(try #require(screen.element(demo)).accessibilityActivate())
        #expect(await screen.wait { _ in server.requests(to: "/api/logout").count == 2 })
        #expect(await screen.wait { $0.element(demo)?.accessibilityTraits.contains(.notEnabled) == true }, "a second tap opens it twice")
        #expect(try #require(screen.element(cancel)).accessibilityActivate())
        #expect(await screen.wait { _ in cancelled.count == 1 })

        let signIn = Task { try await store.signIn(username: "admin", password: "x") }
        for _ in 0..<100 where !store.phase.isReady { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.requests(to: "/api/login").isEmpty, "it signed in before the old session was over")
        gate.open()
        try await signIn.value
        try await Task.sleep(for: .milliseconds(300))
        guard case let .ready(session) = store.phase else { Issue.record("no session: \(store.phase)"); return }
        #expect(!session.isDemo && opened.count == 0)
        #expect(vault.slot.stored == session.stored)
        #expect(!session.client.hasEnded)
        #expect(await launch(vault, defaults).phase.isReady)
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

    /// A Keychain that refuses for a time.
    private final class MoodyVault: SessionVault {
        let slot: MemoryVault
        let refuses = Mutex((load: false, delete: false))
        /// Runs before and after a save has written.
        let onSave = Mutex<(@Sendable (_ isWritten: Bool) -> Void)?>(nil)
        init(_ session: StoredSession) { slot = MemoryVault(session) }
        struct Refused: Error {}
        func load() throws -> StoredSession? { if refuses.withLock({ $0.load }) { throw Refused() }; return try slot.load() }
        func save(_ session: StoredSession) throws {
            let onSave = onSave.withLock { $0 }
            onSave?(false)
            try slot.save(session)
            onSave?(true)
        }
        func delete() throws { if refuses.withLock({ $0.delete }) { throw Refused() }; try slot.delete() }
    }

    private func launch(_ vault: MoodyVault, _ defaults: UserDefaults) async -> SessionStore {
        let store = SessionStore(vault: vault, defaults: defaults, configuration: MockServer.configuration(),
                                 cache: MockServer.cache(), files: FakeArchive.files())
        await store.restore()
        return store
    }

    private func moody(_ server: MockServer, isInstalled: Bool) -> (MoodyVault, UserDefaults) {
        let defaults = UserDefaults(suiteName: "tgarchive.tests.\(UUID().uuidString)")!
        if isInstalled { defaults.set(true, forKey: "installMarker") }
        return (MoodyVault(StoredSession(server: server.address, cookie: "c", cookieExpires: nil, username: "family",
                                         role: .viewer, noDownload: false)), defaults)
    }

    @Test("A login that the Keychain did not delete at the end of its session never comes back", arguments: [true, false])
    func undeleted(signsOut: Bool) async throws {
        let archive = FakeArchive.handler()
        let server = MockServer { $0.path == "/api/logout" || $0.cookie == "viewer_auth=\(FakeArchive.cookie)" || $0.cookie == nil
            ? archive($0) : Self.check }
        let (vault, defaults) = moody(server, isInstalled: true)
        let first = await launch(vault, defaults)
        guard case .ready = first.phase else { Issue.record("no session"); return }
        vault.refuses.withLock { $0.delete = true }
        if signsOut { await first.signOut() } else { await first.sessionEnded() }
        #expect(vault.slot.stored != nil)
        let asked = server.requests.count

        // Still refused, and then not any more.
        #expect(await launch(vault, defaults).phase == .connect)
        #expect(vault.slot.stored != nil)
        vault.refuses.withLock { $0.delete = false }
        #expect(await launch(vault, defaults).phase == .connect)
        #expect(vault.slot.stored == nil)
        #expect(server.requests.count == asked, "the old login was used again")

        // A new login is not taken for the old one.
        let next = await launch(vault, defaults)
        try await next.connect(server.address.baseURL.absoluteString)
        try await next.signIn(username: "admin", password: "x")
        guard case .ready = await launch(vault, defaults).phase else { Issue.record("the new login is lost"); return }
    }

    @Test("A login of a previous install never comes back when the Keychain refuses at the first start", arguments: [true, false])
    func reinstalled(refusesToLoad: Bool) async throws {
        let server = MockServer { $0.path == "/api/logout" ? .json(#"{"success": true}"#) : Self.check }
        let (vault, defaults) = moody(server, isInstalled: false)
        vault.refuses.withLock { $0 = (refusesToLoad, !refusesToLoad) }
        for _ in 0..<2 { #expect(await launch(vault, defaults).phase == .connect) }
        #expect(vault.slot.stored != nil, "it is gone, and the server was not told")
        vault.refuses.withLock { $0 = (false, false) }
        #expect(await launch(vault, defaults).phase == .connect)
        #expect(vault.slot.stored == nil)
        #expect(server.requests(to: "/api/logout").last?.cookie == "viewer_auth=c")
        #expect(server.requests(to: "/api/auth/check").isEmpty)
    }

    /// The app is closed around the write of a new login, while the Keychain still has an old one that it did not delete.
    @Test("An app closed around the write of a login brings back the new one if it is there, and never the old one",
          arguments: [true, false], [true, false])
    func closedDuringASave(isWritten: Bool, isInstalled: Bool) async throws {
        let archive = FakeArchive.handler()
        let server = MockServer { $0.path == "/api/auth/check" && $0.cookie == "viewer_auth=c" ? Self.check : archive($0) }
        let (vault, defaults) = moody(server, isInstalled: isInstalled)
        vault.refuses.withLock { $0.delete = true }
        let store = await launch(vault, defaults)
        if isInstalled { await store.signOut() } else { try await store.connect(server.address.baseURL.absoluteString) }

        // What the next launch finds: the Keychain and the settings as they were at that moment.
        let left = Mutex<(login: StoredSession?, settings: [String: any Sendable])>((nil, [:]))
        nonisolated(unsafe) let settings = defaults
        vault.onSave.withLock { onSave in
            onSave = { [slot = vault.slot] in
                guard $0 == isWritten else { return }
                let kept = ["currentLogin", "installMarker", "cleanupPending"].reduce(into: [String: any Sendable]()) {
                    if let text = settings.object(forKey: $1) as? String { $0[$1] = text }
                    else if let flag = settings.object(forKey: $1) as? Bool { $0[$1] = flag }
                }
                left.withLock { $0 = (slot.stored, kept) }
            }
        }
        try await store.signIn(username: "admin", password: "x")
        let asked = server.requests(to: "/api/logout").count
        let (login, kept) = left.withLock { $0 }
        #expect(login?.cookie == (isWritten ? FakeArchive.cookie : "c"))

        let (closed, next) = (MoodyVault(try #require(login)), UserDefaults(suiteName: "tgarchive.tests.\(UUID().uuidString)")!)
        for (key, value) in kept { next.set(value, forKey: key) }
        let phase = await launch(closed, next).phase
        #expect(phase.isReady == isWritten)
        #expect(closed.slot.stored == (isWritten ? login : nil))
        if isWritten { #expect(server.requests(to: "/api/logout").count == asked, "it signed the new login out") }
    }

    @Test("A sign-out waits for the wipe of the files, and the screen does not")
    func wipeOffTheMainActor() async throws {
        let store = try await signedIn(MockServer { $0.path == "/api/logout" ? .json(#"{"success": true}"#) : Self.check })
        let file = try leaveAFile(in: store.files)
        let isHeld = Mutex(false)
        // A finished download holds the lock for a while as it takes its place.
        let holder = Task.detached { [files = store.files] in
            files.hold {
                isHeld.withLock { $0 = true }
                usleep(2_000_000)
            }
        }
        while !isHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
        let isOver = Counter()
        let leaving = Task {
            await store.signOut()
            isOver.count += 1
        }
        let clock = ContinuousClock()
        var last = clock.now, longest = Duration.zero
        let end = last + .milliseconds(700)
        while last < end {
            try await Task.sleep(for: .milliseconds(10))
            longest = max(longest, clock.now - last)
            last = clock.now
        }
        #expect(longest < .seconds(1), "the main actor stood still for \(longest)")
        #expect(isOver.count == 0 && FileManager.default.fileExists(atPath: file), "it did not wait for the wipe")
        await holder.value
        await leaving.value
        #expect(!FileManager.default.fileExists(atPath: file))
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

    @Test("Another server and the demo start without the files of a login that the Keychain did not let the app read",
          arguments: [true, false])
    func unreadableThenReplaced(byTheDemo: Bool) async throws {
        let server = MockServer { _ in Self.check }
        let (vault, defaults) = moody(server, isInstalled: true)
        defaults.set(try #require(vault.slot.stored).id, forKey: "currentLogin")
        vault.refuses.withLock { $0 = (true, true) }
        let cache = MockServer.cache()
        let store = SessionStore(vault: vault, defaults: defaults, configuration: MockServer.configuration(), cache: cache,
                                 files: FakeArchive.files())
        let file = try leaveAFile(in: store.files)
        let old = URLRequest(url: server.address.baseURL.appending(path: "media/r/1"))
        let answer = HTTPURLResponse(url: old.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: answer, data: Data([1])), for: old)
        await store.restore()
        #expect(FileManager.default.fileExists(atPath: file) && cache.cachedResponse(for: old) != nil, "the launch wiped them")

        if byTheDemo { try await store.startDemo() } else { try await store.connect(MockServer { _ in Self.check }.address.baseURL.absoluteString) }
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(cache.cachedResponse(for: old) == nil)

        // The login is still in the Keychain, and does not come back once that can be read.
        #expect(vault.slot.stored != nil)
        vault.refuses.withLock { $0 = (false, false) }
        #expect(await launch(vault, defaults).phase == .connect)
        #expect(vault.slot.stored == nil)
        #expect(server.requests.isEmpty, "the old login was used again")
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

private extension SessionStore.Phase {
    var isReady: Bool { if case .ready = self { true } else { false } }
}
