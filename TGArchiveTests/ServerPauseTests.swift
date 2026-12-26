import Foundation
import SwiftUI
import Synchronization
import Testing
@testable import TGArchive

/// A server, or a proxy before it, that asks the app to slow down: what it says, and that the app waits.
@MainActor
@Suite("Server pause")
struct ServerPauseTests {
    private func client(_ server: MockServer) -> APIClient {
        APIClient(server: server.address, cookie: "c", configuration: MockServer.configuration(), cache: MockServer.cache())
    }

    @Test("Only a login route's 429 is about sign-in attempts", arguments: [Endpoint.login, .tokenLogin, .logout])
    func tooMany(endpoint: Endpoint) async {
        let server = MockServer { _ in .init(status: 429) }
        await #expect(throws: endpoint.isSignIn ? APIError.rateLimited : .tooManyRequests) {
            let _: (value: LoginResponse, setCookie: HTTPCookie?) = try await client(server).post(endpoint, body: [String: String]())
        }
    }

    private nonisolated static func page(_ request: MockServer.Recorded, of ids: ClosedRange<Int>) -> MockServer.Response {
        guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
        var page = Array(ids.reversed())
        if let after = request.query["after_id"].flatMap({ Int($0) }) {
            page = page.filter { $0 > after }.suffix(50)
        } else if let before = request.query["before_id"].flatMap({ Int($0) }) {
            page = page.filter { $0 < before }
        }
        return .json("[" + page.prefix(50).map { #"{"id": \#($0), "date": "\#(minute($0))"}"# }.joined(separator: ",") + "]")
    }

    private nonisolated static func minute(_ id: Int) -> String { String(format: "2026-10-01T%02d:%02d:00Z", id / 60, id % 60) }

    @Test("A page that got a 408 or a 429 has a Retry, which asks at the same place, and the chat goes on both ways",
          arguments: [408, 429], [ChatThreadModel.Direction.older, .newer])
    func page(status: Int, direction: ChatThreadModel.Direction) async throws {
        let server = MockServer { Self.page($0, of: 1...150) }
        let model = ChatThreadModel(client: client(server), ref: "r", anchor: 100)
        await model.open()
        server.respond { _ in .init(status: status) }
        if direction == .older { await model.loadOlder() } else { await model.loadNewer() }
        #expect(model.error?.canRetry == true)
        let asked = try #require(server.requests.last?.query)

        server.respond { Self.page($0, of: 1...150) }
        await model.retry()
        #expect(model.error == nil)
        #expect(server.requests.last?.query == asked)
        await model.loadOlder()
        await model.loadNewer()
        #expect(model.window.messages.map(\.id) == Array(1...150))
    }

    @Test("Retry-After is a number of seconds, or a date by the server's own clock", arguments: [
        ("120", nil, 120.0), (" 7 ", nil, 7), ("0", nil, nil), ("-5", nil, nil), ("soon", nil, nil), ("", nil, nil),
        ("99999999999999999999999", nil, RetryAfter.longest),
        ("Wed, 21 Oct 2015 07:28:30 GMT", "Wed, 21 Oct 2015 07:28:00 GMT", 30),
        ("Wednesday, 21-Oct-15 07:28:30 GMT", "Wed, 21 Oct 2015 07:28:00 GMT", 30),
        ("Wed Oct 21 07:28:30 2015", "Wed, 21 Oct 2015 07:28:00 GMT", 30),
        ("Wed, 21 Oct 2015 07:27:00 GMT", "Wed, 21 Oct 2015 07:28:00 GMT", nil),
        ("Wed, 21 Oct 2015 07:28:30 GMT", nil, 10),
    ] as [(String, String?, Double?)])
    func header(_ value: String, _ date: String?, _ expected: Double?) throws {
        var headers = ["Retry-After": value]
        headers["Date"] = date
        let response = try #require(HTTPURLResponse(url: URL(string: "https://a.invalid")!, statusCode: 429,
                                                    httpVersion: "HTTP/1.1", headerFields: headers))
        // 07:28:20, for a server that sends no date.
        let wait = RetryAfter.wait(in: response, now: Date(timeIntervalSince1970: 1_445_412_500))
        #expect(wait == expected.map { .seconds($0) })
    }

    private static func apiError(_ error: any Error) -> APIError? {
        if case let .failed(error)? = error as? MediaFailure { error } else { nil }
    }

    /// Everything that asks again by itself: a screen that comes back, a row that shows, a picture.
    enum Asker: CaseIterable, CustomTestStringConvertible {
        case chats, search, topics, thread, picture, file
        var testDescription: String { "\(self)" }
    }

    @Test("Nothing asks again before the server's time is over, and then it does", arguments: Asker.allCases)
    func waits(_ asker: Asker) async throws {
        let server = MockServer { _ in .init(status: 503, headers: ["Retry-After": "2"]) }
        let client = client(server)
        let chats = ChatListModel(client: client, archived: true), search = SearchModel(client: client)
        let topics = TopicListModel(client: client, ref: "r"), thread = ChatThreadModel(client: client, ref: "r")
        let files = FakeArchive.files()
        let loader = MediaLoader(client: client, files: files) { _ in }
        let media = try #require(try ThreadFixture.decode(#"""
            {"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_document", "type": "document", "url": "/media/r/1_document"}}
            """#).media)
        let ask: () async -> APIError? = {
            switch asker {
            case .chats: await chats.open(.init()); return chats.error
            case .search: await search.search("word", debounce: .zero); return search.error
            case .topics: await topics.open(); return topics.error
            case .thread: await thread.open(); return thread.error
            case .picture:
                do { _ = try await loader.image(for: .avatar(ref: "r"), maxPixelSize: 10) } catch { return Self.apiError(error) }
                return nil
            case .file:
                do { _ = try await loader.file(ref: "r", media: media) } catch { return Self.apiError(error) }
                return nil
            }
        }
        let count = { server.requests.count { !($0.path == "/api/chats/r") } }
        let start = ContinuousClock.now
        let until = try #require(await ask()?.retryAt, "the wait is lost")
        #expect(until - start > .seconds(1.5) && until - .now <= .seconds(2))
        #expect(await ask()?.retryAt == until)
        #expect(count() == 1, "it asked again")
        try await Task.sleep(until: until + .milliseconds(20))
        _ = await ask()
        #expect(count() == 2, "it never asks again")
    }

    @Test("Retry counts down in its own space, and works once the time is over")
    func countdown() async throws {
        func size(_ until: ContinuousClock.Instant?) -> CGSize {
            UIHostingController(rootView: ErrorBanner(message: "Message", until: until, retry: {})).sizeThatFits(in: CGSize(width: 400, height: 800))
        }
        #expect(size(nil) == size(.now + .seconds(4000)))

        let tries = Counter()
        let error = APIError.held(.tooManyRequests, until: .now + .seconds(5))
        let label = String(localized: "banner.retry")
        let screen = try HostedScreen(Color.clear.errorBanner(error, retry: { tries.count += 1 }))
        #expect(await screen.wait { $0.element(label) != nil })
        let button = { screen.element(label) }
        #expect(button()?.accessibilityTraits.contains(.notEnabled) == true)
        func picture() -> Data? {
            var isDrawn = false
            let image = UIGraphicsImageRenderer(bounds: screen.window.bounds).image { _ in
                isDrawn = screen.window.drawHierarchy(in: screen.window.bounds, afterScreenUpdates: true)
            }
            return isDrawn ? image.pngData() : nil
        }
        var said: [String] = [], drawn: Set<Data> = [], next = ContinuousClock.now
        #expect(await screen.wait { _ in
            if let value = button()?.accessibilityValue, !value.isEmpty, value != said.last { said.append(value) }
            // From the second value on: the banner has come to rest, and only the digits still change.
            if said.count >= 2, button()?.accessibilityTraits.contains(.notEnabled) == true, .now >= next {
                if let picture = picture() { drawn.insert(picture) }
                next = .now + .milliseconds(200)
            }
            return button()?.accessibilityTraits.contains(.notEnabled) == false
        })
        #expect(said.count >= 2 && said.allSatisfy { $0.contains { $0.isNumber } }, "it says \(said)")
        #expect(drawn.count >= 2, "the digits on the screen stand still")
        #expect(ContinuousClock.now >= error.retryAt!)
        #expect((button()?.accessibilityValue ?? "").isEmpty)
        #expect(button()?.accessibilityActivate() == true)
        #expect(await screen.wait { _ in tries.count == 1 })
    }

    /// With two looks at the clock per step the end could pass between them, and the button stayed off.
    @Test("Retry works again when the time runs out in the middle of a step")
    func endOfTheCountdown() async throws {
        let until = ContinuousClock.now + .milliseconds(300)
        let looks = Counter()
        let label = String(localized: "banner.retry")
        let screen = try HostedScreen(RetryButton(until: until, clock: {
            looks.count += 1
            return looks.count == 1 ? until - .milliseconds(1) : until
        }, action: {}))
        #expect(await screen.wait { $0.element(label) != nil && looks.count > 0 })
        try await Task.sleep(until: until + .seconds(1))
        #expect(screen.element(label)?.accessibilityTraits.contains(.notEnabled) == false)
        #expect((screen.element(label)?.accessibilityValue ?? "").isEmpty)
    }

    @Test("A shorter pause that comes later does not replace a longer one")
    func longestPause() async throws {
        let gates = ["a": MockServer.Gate(), "b": MockServer.Gate()]
        let server = MockServer { request in
            let isLong = request.path.contains("/a/")
            var answer = MockServer.Response(status: 503, headers: ["Retry-After": isLong ? "60" : "1"])
            answer.gate = gates[isLong ? "a" : "b"]
            return answer
        }
        let client = client(server)
        let long = Endpoint.media(ref: "a", key: "1", version: nil), short = Endpoint.media(ref: "b", key: "1", version: nil)
        let first = Task { try? await client.data(for: long) }, second = Task { try? await client.data(for: short) }
        // Both are on their way before either answer sets a pause.
        for _ in 0..<2000 where server.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(server.requests.count == 2)
        gates["a"]?.open()
        _ = await first.value
        let until = try #require(client.hold(on: long)?.retryAt)
        #expect(until - .now > .seconds(50))
        gates["b"]?.open()
        _ = await second.value
        #expect(client.hold(on: long)?.retryAt == until)
    }

    @Test("Pauses that are over leave the memory")
    func expired() async throws {
        var holds = Holds<String>()
        _ = holds.add(.held(.tooManyRequests, until: .now + .milliseconds(20)), for: "a")
        #expect(holds.errors.count == 1)
        try await Task.sleep(for: .milliseconds(50))
        _ = holds.add(.held(.tooManyRequests, until: .now + .seconds(60)), for: "b")
        #expect(Array(holds.errors.keys) == ["b"])
    }

    /// What sends the login check: the look at an address, the start with a session, the end of a sign-in.
    enum Check: CaseIterable { case address, launch, signIn }

    @Test("A pause of the login check counts for everything that sends it, however the address is written, and sends no login",
          arguments: Check.allCases)
    func check(_ asker: Check) async throws {
        let isBusy = Mutex(asker != .signIn)
        let archive = FakeArchive.handler()
        let server = MockServer { request in
            if request.path == "/api/login" { isBusy.withLock { $0 = true } }
            return request.path == "/api/auth/check" && isBusy.withLock({ $0 })
                ? .init(status: 503, headers: ["Retry-After": "60"]) : archive(request)
        }
        let stored = StoredSession(server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)
        let store = FakeArchive.store(vault: MemoryVault(asker == .launch ? stored : nil))
        let address = server.address.baseURL.absoluteString
        switch asker {
        case .address:
            // The sign-in page of the server is open, and its address is asked for again.
            isBusy.withLock { $0 = false }
            try await store.connect(address)
            isBusy.withLock { $0 = true }
            await #expect(throws: SessionError.self) { try await store.connect(address) }
        case .launch:
            await store.restore()
            #expect(store.connectionProblem?.retryAt != nil)
        case .signIn:
            try await store.connect(address)
            await #expect(throws: SessionError.self) { try await store.signIn(username: "admin", password: "x") }
        }
        let checks = server.requests(to: "/api/auth/check").count, logins = server.requests(to: "/api/login").count
        for text in [address, address.uppercased() + ":443"] {
            await #expect(throws: SessionError.self) { try await store.connect(text) }
        }
        await #expect(throws: SessionError.self) { try await store.signIn(username: "admin", password: "x") }
        #expect(server.requests(to: "/api/auth/check").count == checks, "it asked during the pause")
        #expect(server.requests(to: "/api/login").count == logins, "it spent a login that it could not check")
        if case .ready = store.phase { #expect(asker == .launch) }
    }

    private nonisolated static let pause = MockServer.Response(status: 503, headers: ["Retry-After": "60"])

    /// The launch check of the old session is under way when the user signs out and in again.
    @Test("A sign-in that waited for the old session looks at the pauses again before it sends the login")
    func queuedSignIn() async throws {
        let check = MockServer.Gate(), logout = MockServer.Gate()
        let archive = FakeArchive.handler()
        let server = MockServer { request in
            var answer = request.path == "/api/auth/check" ? Self.pause : archive(request)
            answer.gate = ["/api/auth/check": check, "/api/logout": logout][request.path]
            return answer
        }
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        let launch = Task { await store.restore() }
        try await waitFor { server.requests(to: "/api/auth/check").count == 1 }
        let leaving = Task { await store.signOut() }
        try await waitFor { server.requests(to: "/api/logout").count == 1 }
        let signIn = Task { try await store.signIn(username: "admin", password: "x") }
        try await waitFor { store.isSigningIn }
        check.open()
        await launch.value
        #expect(store.connectionProblem?.retryAt != nil)
        logout.open()
        await leaving.value
        await #expect(throws: SessionError.self) { try await signIn.value }
        #expect(server.requests(to: "/api/login").isEmpty)
        #expect(server.requests(to: "/api/auth/check").count == 1)
        #expect(!store.isSigningIn)
    }

    @Test("A pause of the login check that comes while the login is sent holds the check back, and the new session is given up")
    func pauseDuringTheLogin() async throws {
        let login = MockServer.Gate(), isBusy = Mutex(false)
        let archive = FakeArchive.handler()
        let server = MockServer { request in
            if request.path == "/api/auth/check", isBusy.withLock({ $0 }) { return Self.pause }
            var answer = archive(request)
            if request.path == "/api/login" { answer.gate = login }
            return answer
        }
        let vault = MemoryVault()
        let store = FakeArchive.store(vault: vault)
        let address = server.address.baseURL.absoluteString
        try await store.connect(address)
        let signIn = Task { try await store.signIn(username: "admin", password: "x") }
        try await waitFor { server.requests(to: "/api/login").count == 1 }
        isBusy.withLock { $0 = true }
        await #expect(throws: SessionError.self) { try await store.connect(address) }
        let checks = server.requests(to: "/api/auth/check").count
        login.open()
        await #expect(throws: SessionError.self) { try await signIn.value }
        #expect(server.requests(to: "/api/auth/check").count == checks, "it asked during the pause")
        #expect(server.requests(to: "/api/logout").last?.cookie == "viewer_auth=\(FakeArchive.cookie)")
        #expect(vault.stored == nil)
    }

    @Test("Continue, Return, paste and a new form wait for the server that asked, and another server stays free")
    func connect() async throws {
        let busy = MockServer { _ in .init(status: 503, headers: ["Retry-After": "2"]) }
        let free = MockServer { _ in .json(#"{"authenticated": false, "auth_required": true}"#) }
        let store = FakeArchive.store(vault: MemoryVault())
        let address = busy.address.baseURL.absoluteString
        let model = ConnectModel(address: address)
        await model.connect(using: store)
        let until = try #require(model.error?.retryAt)
        await model.connect(using: store)
        #expect(model.error?.retryAt == until)
        await model.paste([address], using: store)
        #expect(model.error?.retryAt == until)
        let again = ConnectModel(address: address)
        await again.connect(using: store)
        #expect(again.error?.retryAt == until)
        #expect(busy.requests.count == 1)

        let other = ConnectModel(address: free.address.baseURL.absoluteString)
        #expect(await other.connect(using: store))
        try await Task.sleep(until: until + .milliseconds(20))
        await model.connect(using: store)
        #expect(busy.requests.count == 2, "it never asks again")
    }

    @Test("A pause for the sign-in on one server outlasts one on another")
    func signInPerServer() async throws {
        let answer: MockServer.Handler = { request in
            request.path == "/api/login" ? .init(status: 429, headers: ["Retry-After": "60"])
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let first = MockServer(handler: answer), second = MockServer(handler: answer)
        let store = FakeArchive.store(vault: MemoryVault())
        for server in [first, second, first] {
            try await store.connect(server.address.baseURL.absoluteString)
            await #expect(throws: SessionError.self) { try await store.signIn(username: "admin", password: "x") }
        }
        #expect(first.requests(to: "/api/login").count == 1 && second.requests(to: "/api/login").count == 1)
    }

    @Test("A voice note and a video do not start while the server asked to wait")
    func playback() async throws {
        let server = MockServer { $0.path.contains("/media/") ? .init(status: 503, headers: ["Retry-After": "60"])
            : .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#) }
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        await store.restore()
        guard case let .ready(session) = store.phase else { Issue.record("no session"); return }
        let endpoint = Endpoint.media(ref: "r", key: "1_video", version: nil)
        _ = try? await session.client.data(for: endpoint)
        #expect(session.client.hold(on: endpoint) != nil)

        let playback = AudioPlayback()
        playback.toggle(endpoint, client: session.client, knownDuration: 3)
        #expect(playback.state == .failed, "it went on to AVFoundation")

        let media = try #require(try ThreadFixture.decode(#"""
            {"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_video", "type": "video", "url": "/media/r/1_video"}}
            """#).media)
        let screen = try HostedScreen(MediaViewer(target: MediaTarget(ref: "r", messageID: 1, media: media), canShare: false)
            .environment(store))
        let retry = { screen.element(String(localized: "banner.retry")) }
        #expect(await screen.wait { _ in retry() != nil })
        #expect(retry()?.accessibilityTraits.contains(.notEnabled) == true)
        #expect(screen.element(String(localized: "media.failed")) != nil)
    }

    @Test("After too many sign-ins the button is off for as long as the server says, and nothing is sent meanwhile")
    func signIn() async throws {
        let server = MockServer { request in
            request.path == "/api/login" ? .init(status: 429, headers: ["Retry-After": "2"])
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let store = FakeArchive.store(vault: MemoryVault())
        try await store.connect(server.address.baseURL.absoluteString)
        let model = SignInModel(prefilledToken: nil, username: "admin")
        model.password = "x"
        await model.submit(using: store)
        let until = try #require(model.error?.retryAt)
        #expect(model.isLockedOut && model.error?.canRetry == true)
        // The sign-in screen can come back as a new one, with a model that knows nothing.
        let again = SignInModel(prefilledToken: nil, username: "admin")
        again.password = "x"
        await again.submit(using: store)
        #expect(again.isLockedOut && again.error?.retryAt == until)
        #expect(server.requests(to: "/api/login").count == 1)

        try await Task.sleep(until: until + .milliseconds(200))
        #expect(!model.isLockedOut && model.canSubmit, "it waits longer than the server asked")
        await model.submit(using: store, retrying: true)
        #expect(server.requests(to: "/api/login").count == 2)
    }

    @Test("Offline, a guessed https is not what is wrong; and only the server itself speaks of its database")
    func honestWords() async {
        let server = MockServer(host: "nas-\(UUID().uuidString.lowercased())") { _ in .transportFailure(.notConnectedToInternet) }
        let model = ConnectModel(address: server.address.host)
        await model.connect(using: FakeArchive.store(vault: MemoryVault()))
        #expect(model.error == .api(.transport(.notConnectedToInternet)))

        let database = String(localized: "api.error.serverUnavailable")
        #expect(APIError.serverUnavailable(detail: "Database temporarily unavailable").message == database)
        #expect(APIError.serverUnavailable(detail: nil).message == String(localized: "api.error.server \(503)"))
    }
}
