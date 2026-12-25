import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// Retry shows only where the same try can work, and shows that it tries.
@MainActor
@Suite("Retry")
struct RetryTests {
    private static let label = String(localized: "banner.retry")

    @Test("Only a failure that can pass has a Retry")
    func canRetry() {
        let passing: [APIError] = [.transport(.notConnectedToInternet), .transport(.timedOut), .transport(.cannotConnectToHost),
                                   .server(status: 502, detail: nil), .serverUnavailable(detail: nil), .decoding("x")]
        let lasting: [APIError] = [.unauthorized, .forbidden(detail: nil), .notFound, .rateLimited, .badRequest(detail: nil),
                                   .server(status: 405, detail: nil), .notAnArchiveServer,
                                   .serverUnavailable(detail: "Viewer authentication is not configured"),
                                   .transport(.serverCertificateUntrusted),
                                   .transport(.appTransportSecurityRequiresSecureConnection)]
        for error in passing { #expect(error.canRetry && SessionError.api(error).canRetry, "\(error)") }
        for error in lasting { #expect(!error.canRetry && !SessionError.api(error).canRetry, "\(error)") }
        #expect(SessionError.nothingOverHTTPS.canRetry)
        for error in [SessionError.invalidAddress, .setupRequired, .proxyAuthUnsupported, .wrongCredentials, .invalidLink] {
            #expect(!error.canRetry, "\(error)")
        }
    }

    @Test("The banner and the row of a list offer it only then", arguments: [true, false])
    func offered(passes: Bool) async throws {
        let error = passes ? APIError.server(status: 502, detail: nil) : .badRequest(detail: nil)
        let banner = try HostedScreen(Color.clear.errorBanner(error, retry: {}))
        let row = try HostedScreen(List { ErrorRow(error: error) {} })
        for screen in [banner, row] {
            #expect(await screen.wait { $0.element { $0.contains(error.message) } != nil })
            #expect((screen.element(Self.label) != nil) == passes)
        }
    }

    @Test("A try that fails at once still shows, and Retry comes back after it")
    func showsTheTry() async throws {
        let tries = Counter()
        let screen = try HostedScreen(RetryButton { tries.count += 1 })
        #expect(await screen.wait { $0.element(Self.label) != nil })
        let isTrying = { screen.element(Self.label)?.accessibilityTraits.contains(.notEnabled) == true }
        #expect(!isTrying())
        let start = ContinuousClock.now
        #expect(try #require(screen.element(Self.label)).accessibilityActivate())
        #expect(await screen.wait { _ in isTrying() })
        #expect(await screen.wait { _ in !isTrying() })
        #expect(ContinuousClock.now - start >= .milliseconds(600))
        #expect(tries.count == 1)
    }

    @Test("The error stays while a retry is on its way, and goes with the answer")
    func errorStays() async throws {
        let server = MockServer { _ in .init(failure: .cannotConnectToHost) }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let list = ChatListModel(client: client), search = SearchModel(client: client)
        let thread = ChatThreadModel(client: client, ref: "r")
        await list.open(.init())
        await search.search("word", debounce: .zero)
        await thread.open()
        server.respond { request in
            switch request.path {
            case "/api/chats": Self.slow(#"{"chats": [], "has_more": false}"#)
            case "/api/search/messages": Self.slow(#"{"results": [], "has_more": false, "indexed": true}"#)
            case "/api/chats/r/messages": Self.slow("[]")
            default: .init(status: 404)
            }
        }
        let models: [(name: String, error: () -> APIError?, isLoading: () -> Bool, retry: () async -> Void)] = [
            ("list", { list.error }, { list.isLoading }, { await list.retry() }),
            ("search", { search.error }, { search.isLoading }, { await search.retry() }),
            ("thread", { thread.error }, { thread.loading != nil }, { await thread.retry() }),
        ]
        for model in models {
            #expect(model.error() != nil)
            let retry = Task { await model.retry() }
            for _ in 0..<100 where !model.isLoading() { try await Task.sleep(for: .milliseconds(1)) }
            #expect(model.isLoading() && model.error() != nil, "\(model.name)")
            await retry.value
            #expect(model.error() == nil, "\(model.name)")
        }
    }

    @Test("A failed page above goes back to its spinner, long enough to be seen")
    func olderPage() async throws {
        let server = MockServer { request in
            request.query["before_id"] != nil || request.query["before_date"] != nil ? .init(failure: .cannotConnectToHost)
                : .json("[" + (1...50).reversed().map { #"{"id": \#($0), "date": "2026-02-01T10:00:00Z", "text": "m"}"# }.joined(separator: ",") + "]")
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let thread = ChatThreadModel(client: client, ref: "r")
        await thread.open()
        await thread.loadOlder()
        #expect(thread.olderFailed)
        thread.forgetError()
        #expect(thread.error == nil)
        let start = ContinuousClock.now
        await thread.loadOlder()
        #expect(thread.olderFailed && ContinuousClock.now - start >= .milliseconds(600))
    }

    private nonisolated static func slow(_ json: String) -> MockServer.Response {
        .init(headers: ["Content-Type": "application/json"], body: Data(json.utf8), delay: 0.3)
    }

    @MainActor
    private final class Counter { var count = 0 }
}
