import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Search keyboard", .serialized)
struct SearchKeyboardTests {
    /// What a row of the Chats tab leads to on an iPhone.
    enum Way: CaseIterable {
        case chat, forum, archived, chatInArchived
        /// A chat, once the user has closed the keyboard.
        case withoutKeyboard

        var row: String {
            switch self {
            case .chat, .withoutKeyboard: "Hikers"
            case .forum: "Maker Space"
            case .archived: String(localized: "chats.archived \(2)")
            case .chatInArchived: "Baker Street"
            }
        }

        /// The row of Archived shows only in a list without a word typed.
        var word: String { self == .archived ? "" : "ker" }
        /// A row of the same list that the word leaves out.
        var other: String { self == .chatInArchived ? "Old Band" : "Book Club" }
    }

    private static func stack(_ controller: UIViewController?) -> UINavigationController? {
        controller.flatMap { ($0 as? UINavigationController) ?? $0.children.lazy.compactMap(stack).first }
    }

    /// Until the stack has `count` screens and its transition is over, which is when iOS gives a field its focus back, and a
    /// moment more for what that brings.
    private static func settle(_ navigation: UINavigationController, at count: Int, in screen: HostedScreen) async throws {
        let isSettled = await screen.wait { _ in
            navigation.viewControllers.count == count && navigation.transitionCoordinator == nil
                && navigation.topViewController?.viewIfLoaded?.window != nil
        }
        #expect(isSettled, "the stack does not come to rest with \(count) screens")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The Chats tab's server: three chats and a forum's topics, two archived chats, and the search by title.
    nonisolated private static func chats(_ request: MockServer.Recorded) -> MockServer.Response {
        switch request.path {
        case "/api/chats":
            let isArchived = request.query["archived"] == "true"
            let all = isArchived ? [("b", "Baker Street", false), ("o", "Old Band", false)]
                : [("g", "Hikers", false), ("m", "Maker Space", true), ("c", "Book Club", false)]
            let word = request.query["search"] ?? ""
            let rows = all.filter { word.isEmpty || $0.1.contains(word) }
                .map { #"{"ref": "\#($0.0)", "type": "group", "title": "\#($0.1)", "is_forum": \#($0.2)}"# }
            return .json(#"{"has_more": false, "chats": [\#(rows.joined(separator: ","))]}"#)
        case "/api/archived/count": return .json(#"{"count": 2}"#)
        case "/api/folders": return .json(#"{"folders": []}"#)
        case let path where path.hasSuffix("/topics"): return .json(#"{"topics": []}"#)
        case let path where path.hasSuffix("/messages"): return .json("[]")
        case let path where path.hasPrefix("/api/chats/"): return .json(#"{"ref": "g", "type": "group", "title": "Hikers"}"#)
        default: return .init(status: 404)
        }
    }

    @Test("The keyboard stays while the user types in the Chats tab, and does not come back with the list",
          .enabled("An iPad has the chat beside the list") { await !DeviceLayout.isPad }, arguments: Way.allCases)
    func backToTheChats(_ way: Way) async throws {
        let server = MockServer { Self.chats($0) }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(ChatListView(session: session).environment(FakeArchive.store(vault: MemoryVault())))
        func row(_ title: String) -> NSObject? { screen.element { $0.contains(title) } }
        func field() -> UISearchTextField? {
            Self.stack(screen.window.rootViewController)?.topViewController?.navigationItem.searchController?.searchBar.searchTextField
        }
        #expect(await screen.wait { _ in row(Way.archived.row) != nil && row("Hikers") != nil })
        let navigation = try #require(Self.stack(screen.window.rootViewController))
        if way == .chatInArchived {
            #expect(try #require(row(Way.archived.row)).accessibilityActivate())
            #expect(await screen.wait { _ in row(way.row) != nil })
            try await Self.settle(navigation, at: 2, in: screen)
        }
        let depth = navigation.viewControllers.count

        let typed = try #require(field(), "the list has no search field")
        #expect(typed.becomeFirstResponder())
        if !way.word.isEmpty {
            typed.insertText(way.word)
            let isFiltered = await screen.wait { _ in row(way.other) == nil && row(way.row) != nil }
            // Whether SwiftUI heard of the word, or only the list kept the row.
            let asked = server.requests(to: "/api/chats").map { $0.query["search"] ?? "" }
            #expect(isFiltered, "the list is not filtered. Words the server was asked for: \(asked)")
        }
        // Longer than the pause before a search, so a keyboard that goes away while someone types shows here.
        try await Task.sleep(for: .milliseconds(500))
        var focus = ["before the tap: \(typed.isFirstResponder)"]
        #expect(typed.isFirstResponder, "the keyboard closed before anything opened")

        if way == .withoutKeyboard {
            #expect(typed.resignFirstResponder())
            #expect(await screen.wait { _ in !typed.isFirstResponder })
        }
        #expect(try #require(row(way.row)).accessibilityActivate())
        try await Self.settle(navigation, at: depth + 1, in: screen)
        focus.append("on the screen it opened: \(typed.isFirstResponder)")
        navigation.popViewController(animated: true)
        try await Self.settle(navigation, at: depth, in: screen)
        let shown = try #require(field(), "the list came back without its search field")
        focus.append("after going back: \(shown.isFirstResponder), in \(shown === typed ? "the same" : "a new") field")
        #expect(!shown.isFirstResponder, "the keyboard came back over the list. Focus in the search field, \(focus.joined(separator: ", "))")
        #expect(shown.text ?? "" == way.word, "the search lost its word")
        #expect(row(way.row) != nil, "the row is gone")
        #expect((row(way.other) == nil) == !way.word.isEmpty, "the list lost its filter")

        // A tap of the user's own still opens the keyboard.
        #expect(shown.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        #expect(shown.isFirstResponder, "the field no longer takes the focus")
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
        try await Self.settle(navigation, at: 2, in: screen)
        navigation.popViewController(animated: true)
        try await Self.settle(navigation, at: 1, in: screen)
        let shown = try #require(screen.views(UISearchTextField.self).first)
        #expect(!shown.isFirstResponder, "the keyboard came back")
        #expect(shown.text == "oak")
        #expect(screen.element { $0.contains("Hikers") } != nil)
    }
}
