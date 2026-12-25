import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// The way to the newest message is there by distance, not only while newer pages are missing.
@MainActor
@Suite("Jump to latest", .serialized)
struct JumpToLatestTests {
    private static let label = String(localized: "chat.jumpToLatest")

    private func open(_ count: Int) async throws -> (HostedScreen, UIScrollView, MockServer) {
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            guard request.query["before_id"] == nil else { return .json("[]") }
            return .json("[" + (1...count).reversed().map {
                #"{"id": \#($0), "date": "2026-02-01T10:\#(String(format: "%02d", $0)):00Z", "sender_id": 1, "text": "Message \#($0)."}"#
            }.joined(separator: ",") + "]")
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Long") }
            .environment(FakeArchive.store(vault: MemoryVault())))
        #expect(await screen.wait { $0.element { $0.hasPrefix("Message \(count).") } != nil })
        // The first placement.
        try await Task.sleep(for: .seconds(1.5))
        return (screen, try #require(screen.views(UIScrollView.self).first), server)
    }

    @Test("It shows more than a screen from the end, as an element of its own, and goes back without a new page")
    func byDistance() async throws {
        let (screen, scroll, server) = try await open(49)
        let end = scroll.contentOffset.y
        #expect(screen.element(Self.label) == nil, "it shows at the end")
        scroll.setContentOffset(CGPoint(x: 0, y: end - scroll.bounds.height * 0.5), animated: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(screen.element(Self.label) == nil, "it shows half a screen from the end")
        scroll.setContentOffset(CGPoint(x: 0, y: end - scroll.bounds.height * 1.3), animated: false)
        #expect(await screen.wait { $0.element(Self.label) != nil }, "it does not show")
        let asked = server.requests(to: "/api/chats/r/messages").count
        #expect(try #require(screen.element(Self.label)).accessibilityActivate())
        #expect(await screen.wait { $0.element(Self.label) == nil }, "it did not go to the end")
        #expect(await screen.wait { $0.element { $0.hasPrefix("Message 49.") } != nil })
        #expect(server.requests(to: "/api/chats/r/messages").count == asked)
    }

    @Test("A thread of one screen never has it")
    func shortThread() async throws {
        let (screen, _, _) = try await open(3)
        #expect(screen.element(Self.label) == nil)
    }
}
