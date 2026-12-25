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
                                   .server(status: 502, detail: nil), .server(status: 408, detail: nil), .serverUnavailable(detail: nil),
                                   .tooManyRequests, .held(.rateLimited, until: .now), .decoding("x")]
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

    @Test("Over a thread the banner moves nothing, coming or going, and VoiceOver reads it before the messages", arguments: [true, false])
    func overAThread(atTheTop: Bool) async throws {
        let shown = Shown()
        let screen = try HostedScreen(Thread(shown: shown))
        #expect(await screen.wait { $0.element { $0.hasPrefix("Row") } != nil })
        let scroll = try #require(screen.views(UIScrollView.self).first)
        let inset = scroll.adjustedContentInset
        scroll.setContentOffset(CGPoint(x: 0, y: atTheTop ? -inset.top : 1000), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        let start = scroll.contentOffset
        shown.error = .transport(.timedOut)
        #expect(await screen.wait { $0.element(Self.label) != nil })
        try await Task.sleep(for: .milliseconds(500))
        #expect(scroll.contentOffset == start && scroll.adjustedContentInset == inset, "the banner that came moved the thread")
        let retry = try #require(screen.element(Self.label))
        let bar = try #require(screen.views(UINavigationBar.self).first)
        #expect(retry.accessibilityFrame.minY >= bar.convert(bar.bounds, to: nil).maxY, "the banner is under the navigation bar")
        let labels = screen.elements.compactMap(\.accessibilityLabel).filter { $0 == Self.label || $0.hasPrefix("Row") }
        #expect(labels.first == Self.label, "VoiceOver reads \(labels.prefix(3))")
        #expect(retry.accessibilityActivate())
        #expect(await screen.wait { _ in shown.tries == 1 })
        shown.error = nil
        #expect(await screen.wait { $0.element(Self.label) == nil })
        try await Task.sleep(for: .milliseconds(500))
        #expect(scroll.contentOffset == start && scroll.adjustedContentInset == inset, "the banner that left moved the thread")
    }

    @Test("The space at the top of a thread holds every banner that offers Retry", arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge])
    func roomForTheBanner(size: DynamicTypeSize) {
        func height(_ view: some View, width: CGFloat) -> CGFloat {
            UIHostingController(rootView: view.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: 5000)).height
        }
        let errors: [APIError] = [.transport(.notConnectedToInternet), .transport(.timedOut), .server(status: 502, detail: nil),
                                  .serverUnavailable(detail: nil), .tooManyRequests, .decoding("x")]
        for width in [CGFloat(320), 375, 402, 440] {
            // The thread keeps 8 points free on each side.
            let room = height(ErrorBannerRoom(), width: width - 16)
            for error in errors {
                let banner = height(ErrorBanner(message: error.message, retry: {}), width: width)
                #expect(banner <= room, "\(error) needs \(banner) of \(room) at \(width)")
            }
        }
    }

    @Test("At the largest text size a banner higher than the thread scrolls, so Retry stays in reach")
    func lowThread() async throws {
        let shown = Shown()
        shown.error = .server(status: 502, detail: nil)
        let screen = try HostedScreen(Thread(shown: shown).dynamicTypeSize(.accessibility5).frame(height: 250))
        #expect(await screen.wait { $0.element(Self.label) != nil })
        #expect(await screen.wait { $0.views(UIScrollView.self).count == 2 }, "the banner does not scroll")
        let banner = try #require(screen.views(UIScrollView.self).last)
        #expect(banner.contentSize.height > banner.bounds.height)
    }

    @MainActor @Observable
    final class Shown {
        var error: APIError?
        var tries = 0
    }

    private struct Thread: View {
        let shown: Shown

        var body: some View {
            NavigationStack {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<100, id: \.self) { Text(verbatim: "Row \($0)").frame(maxWidth: .infinity, minHeight: 40) }
                    }
                }
                .errorBannerOverThread(shown.error) { shown.tries += 1 }
                .navigationTitle(Text(verbatim: "Thread"))
                .navigationBarTitleDisplayMode(.inline)
            }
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
