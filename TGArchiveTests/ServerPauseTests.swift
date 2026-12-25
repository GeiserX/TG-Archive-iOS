import Foundation
import SwiftUI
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
        let error = APIError.held(.tooManyRequests, until: .now + .seconds(3))
        let label = String(localized: "banner.retry")
        let screen = try HostedScreen(Color.clear.errorBanner(error, retry: { tries.count += 1 }))
        #expect(await screen.wait { $0.element(label) != nil })
        let button = { screen.element(label) }
        #expect(button()?.accessibilityTraits.contains(.notEnabled) == true)
        let first = try #require(button()?.accessibilityValue)
        #expect(first.contains { $0.isNumber }, "it says \(first)")
        #expect(await screen.wait { _ in button()?.accessibilityValue != first }, "the time stands still")
        #expect(await screen.wait { _ in button()?.accessibilityTraits.contains(.notEnabled) == false })
        #expect(ContinuousClock.now >= error.retryAt!)
        #expect((button()?.accessibilityValue ?? "").isEmpty)
        #expect(button()?.accessibilityActivate() == true)
        #expect(await screen.wait { _ in tries.count == 1 })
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
