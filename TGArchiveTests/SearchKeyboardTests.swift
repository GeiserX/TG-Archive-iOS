import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Search keyboard", .serialized)
struct SearchKeyboardTests {
    private static func stack(_ controller: UIViewController?) -> UINavigationController? {
        controller.flatMap { ($0 as? UINavigationController) ?? $0.children.lazy.compactMap(stack).first }
    }

    @Test("Opening a hit closes the keyboard for good; the word and the results stay")
    func openingAHit() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/search/messages":
                .json(#"""
                    {"has_more": false, "indexed": true, "results": [{"id": 1, "date": "2026-02-01T10:00:00Z", "text": "the oak table",
                     "chat": {"ref": "g", "type": "group", "title": "Hikers"}}]}
                    """#)
            // The chat has to open: an alert over it would keep the keyboard away by itself.
            case "/api/chats/g/messages":
                .json(request.query["after_id"] == nil ? #"[{"id": 1, "date": "2026-02-01T10:00:00Z", "text": "Opened here"}]"# : "[]")
            case "/api/chats/g": .json(#"{"ref": "g", "type": "group", "title": "Hikers"}"#)
            default: .init(status: 404)
            }
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(SearchView(session: session).environment(FakeArchive.store(vault: MemoryVault())))
        #expect(await screen.wait { $0.views(UISearchTextField.self).first != nil })
        let field = try #require(screen.views(UISearchTextField.self).first)
        #expect(field.becomeFirstResponder())
        field.insertText("oak")
        #expect(await screen.wait { $0.element { $0.contains("Hikers") } != nil })
        #expect(field.isFirstResponder)

        #expect(try #require(screen.element { $0.contains("Hikers") }).accessibilityActivate())
        #expect(await screen.wait { $0.element { $0.contains("Opened here") } != nil }, "the chat did not open")
        if DeviceLayout.isPad {
            // The chat opens beside the results, which stay. iOS can give the field its focus back a moment later.
            try await Task.sleep(for: .seconds(2))
            #expect(!field.isFirstResponder, "the keyboard stays over the chat")
            #expect(field.text == "oak")
            #expect(screen.element { $0.contains("Hikers") } != nil)
            return
        }
        let navigation = try #require(Self.stack(screen.window.rootViewController))
        #expect(await screen.wait { _ in navigation.viewControllers.count == 2 })
        try await Task.sleep(for: .milliseconds(700))
        navigation.popViewController(animated: true)
        try await Task.sleep(for: .seconds(1.2))
        #expect(navigation.viewControllers.count == 1)
        let shown = try #require(screen.views(UISearchTextField.self).first)
        #expect(!shown.isFirstResponder, "the keyboard came back")
        #expect(shown.text == "oak")
        #expect(screen.element { $0.contains("Hikers") } != nil)
    }
}
