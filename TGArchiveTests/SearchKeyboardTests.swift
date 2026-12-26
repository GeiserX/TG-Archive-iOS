import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Search keyboard", .serialized)
struct SearchKeyboardTests {
    /// What a row of the Chats tab leads to.
    enum Way: CaseIterable {
        case chat, forum, archived, chatInArchived
        /// A forum, once the user has closed the keyboard.
        case withoutKeyboard

        /// An iPad opens a chat beside the list, without a push.
        static func pushes(isPad: Bool) -> [Way] {
            isPad ? [.forum, .archived, .withoutKeyboard] : allCases
        }

        var row: String {
            switch self {
            case .chat: "Hikers"
            case .forum, .withoutKeyboard: "Maker Space"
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

    /// Until the stack has `count` screens and its transition is over, which is when iOS gives a field its focus back, and
    /// the app has had its turn after that.
    private static func settle(_ navigation: UINavigationController, at count: Int, in screen: HostedScreen) async throws {
        let isSettled = await screen.wait { _ in
            navigation.viewControllers.count == count && navigation.transitionCoordinator == nil
                && navigation.topViewController?.viewIfLoaded?.window != nil
        }
        #expect(isSettled, "the stack does not come to rest with \(count) screens")
        await nextTurns()
    }

    /// What was put on the main queue has run, and what that put there too.
    private static func nextTurns() async {
        for _ in 0..<2 {
            await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } }
        }
    }

    /// The Chats tab's server: three chats and a forum's topics, two archived chats, and the search by title.
    nonisolated private static func chats(_ request: MockServer.Recorded) -> MockServer.Response {
        switch request.path {
        case "/api/chats":
            let isArchived = request.query["archived"] == "true"
            let all = isArchived ? [("b", "Baker Street", false), ("o", "Old Band", true)]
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

    private func chatsTab(_ server: MockServer) throws -> HostedScreen {
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        return try HostedScreen(ChatListView(session: session).environment(FakeArchive.store(vault: MemoryVault())))
    }

    @Test("The keyboard stays while the user types in the Chats tab, and does not come back with the list",
          arguments: await Way.pushes(isPad: DeviceLayout.isPad))
    func backToTheChats(_ way: Way) async throws {
        let server = MockServer { Self.chats($0) }
        let screen = try chatsTab(server)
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
        #expect(!typed.isFirstResponder, "the keyboard stays over the screen it opened. Focus in the search field, \(focus.joined(separator: ", "))")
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

    /// The Chats list under Archived hears of the field there too, and must not take its keyboard for its own.
    @Test("A search in Archived, or a return over two screens, does not cost the next tap in the Chats tab's field",
          arguments: [false, true])
    func tapAfterArchived(atOnce: Bool) async throws {
        let screen = try chatsTab(MockServer { Self.chats($0) })
        func row(_ title: String) -> NSObject? { screen.element { $0.contains(title) } }
        #expect(await screen.wait { _ in row(Way.archived.row) != nil && row("Hikers") != nil })
        let navigation = try #require(Self.stack(screen.window.rootViewController))
        let field = { navigation.topViewController?.navigationItem.searchController?.searchBar.searchTextField }

        let first = try #require(field())
        #expect(first.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        // As a user who closes the keyboard first. With the return over two screens it is still open at the push.
        if !atOnce { #expect(first.resignFirstResponder()) }
        #expect(try #require(row(Way.archived.row)).accessibilityActivate())
        #expect(await screen.wait { _ in row("Baker Street") != nil })
        try await Self.settle(navigation, at: 2, in: screen)
        #expect(!first.isFirstResponder, "the keyboard stays over Archived")
        let second = try #require(field())
        #expect(second.becomeFirstResponder())
        // A forum opens in the sidebar of an iPad too.
        second.insertText("Ban")
        #expect(await screen.wait { _ in row("Baker Street") == nil && row("Old Band") != nil })
        #expect(try #require(row("Old Band")).accessibilityActivate())
        try await Self.settle(navigation, at: 3, in: screen)
        #expect(!second.isFirstResponder, "the keyboard stays over the forum")
        if atOnce {
            navigation.popToRootViewController(animated: true)
        } else {
            navigation.popViewController(animated: true)
            try await Self.settle(navigation, at: 2, in: screen)
            #expect(field()?.isFirstResponder == false, "the keyboard came back over Archived")
            navigation.popViewController(animated: true)
        }
        try await Self.settle(navigation, at: 1, in: screen)
        let shown = try #require(field())
        #expect(!shown.isFirstResponder, "the keyboard came back over the list")
        #expect(shown.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        #expect(shown.isFirstResponder, "the field refused the user's tap")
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
            // A tap of the user's own still opens the keyboard.
            #expect(field.becomeFirstResponder())
            try await Task.sleep(for: .milliseconds(500))
            #expect(field.isFirstResponder, "the field no longer takes the focus")
            return
        }
        let navigation = try #require(Self.stack(screen.window.rootViewController))
        try await Self.settle(navigation, at: 2, in: screen)
        #expect(!field.isFirstResponder, "the keyboard stays over the chat")
        navigation.popViewController(animated: true)
        try await Self.settle(navigation, at: 1, in: screen)
        let shown = try #require(screen.views(UISearchTextField.self).first)
        #expect(!shown.isFirstResponder, "the keyboard came back")
        #expect(shown.text == "oak")
        #expect(screen.element { $0.contains("Hikers") } != nil)

        // A tap of the user's own still opens the keyboard.
        #expect(shown.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        #expect(shown.isFirstResponder, "the field no longer takes the focus")
    }

    @MainActor @Observable
    fileprivate final class Path { var screens: [Int] = [] }

    fileprivate struct SearchableList: View {
        @Bindable var path: Path
        @State private var word = ""

        var body: some View {
            NavigationStack(path: $path.screens) {
                List { Text(verbatim: "Row") }
                    .searchable(text: $word, placement: .navigationBarDrawer(displayMode: .always))
                    .closesKeyboardOnReturn()
                    .navigationDestination(for: Int.self) { _ in Text(verbatim: "Pushed") }
            }
        }
    }

    @Test("A return without an animation closes the keyboard too, and the next tap opens it")
    func returnWithoutAnimation() async throws {
        let path = Path()
        let screen = try HostedScreen(SearchableList(path: path))
        screen.window.makeKeyAndVisible()
        #expect(await screen.wait { Self.stack($0.window.rootViewController) != nil && $0.element("Row") != nil })
        let navigation = try #require(Self.stack(screen.window.rootViewController))
        func field() -> UITextField? { navigation.topViewController?.navigationItem.searchController?.searchBar.searchTextField }
        #expect(await screen.wait { _ in field()?.window != nil })
        let returning = field()
        #expect(returning?.becomeFirstResponder() == true)
        try await Task.sleep(for: .milliseconds(500))
        path.screens = [1]
        try await Self.settle(navigation, at: 2, in: screen)
        let focus = Counter()
        let token = NotificationCenter.default.addObserver(
            forName: UITextField.textDidBeginEditingNotification, object: try #require(returning), queue: .main) { _ in
                MainActor.assumeIsolated { focus.count += 1 }
            }
        defer { NotificationCenter.default.removeObserver(token) }
        var atOnce = Transaction()
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { path.screens = [] }
        // iOS gives the field its focus back some time after the list has appeared.
        var hadTransition = false
        #expect(await screen.wait { _ in
            if navigation.transitionCoordinator != nil { hadTransition = true }
            return focus.count > 0
        }, "iOS no longer gives this field the focus back")
        #expect(!hadTransition, "the return had an animation")
        #expect(field() === returning)
        #expect(await screen.wait { _ in field()?.isFirstResponder == false }, "the keyboard came back over the list")
        #expect(try #require(field()).becomeFirstResponder())
        await Self.nextTurns()
        #expect(field()?.isFirstResponder == true, "the field refused the user's tap")
    }

    @MainActor @Observable
    fileprivate final class Tabs {
        var selection = 0
        var isRemade = false
    }

    fileprivate struct TwoTabs: View {
        @Bindable var tabs: Tabs
        @State private var word = ""

        var body: some View {
            TabView(selection: $tabs.selection) {
                Tab("One", systemImage: "1.circle", value: 0) {
                    NavigationStack {
                        List { Text(verbatim: "Row") }
                            .searchable(text: $word, placement: .navigationBarDrawer(displayMode: .always))
                            .closesKeyboardOnReturn()
                            // A part of the screen that is made while the person types.
                            .overlay { if tabs.isRemade { Color.clear.closesKeyboardOnReturn() } }
                    }
                }
                Tab("Two", systemImage: "2.circle", value: 1) { Text(verbatim: "Other tab") }
            }
        }
    }

    @Test("Coming back to a tab closes nothing that a person opens there, nor does a part of the screen made while they type")
    func typingStays() async throws {
        let tabs = Tabs()
        let screen = try HostedScreen(TwoTabs(tabs: tabs))
        #expect(await screen.wait { $0.views(UISearchTextField.self).first != nil })
        let field = try #require(screen.views(UISearchTextField.self).first)
        #expect(field.becomeFirstResponder())
        tabs.isRemade = true
        try await Task.sleep(for: .milliseconds(500))
        #expect(field.isFirstResponder, "a new part of the screen closed the keyboard")

        for _ in 0..<3 {
            tabs.selection = 1
            #expect(await screen.wait { _ in field.window == nil })
            tabs.selection = 0
            #expect(await screen.wait { _ in field.window != nil })
            // At the first turn in which a tap could land.
            await withCheckedContinuation { turn in DispatchQueue.main.async { turn.resume() } }
            #expect(field.becomeFirstResponder())
            field.insertText("a")
            try await Task.sleep(for: .milliseconds(500))
            #expect(field.isFirstResponder, "the return to the tab closed the keyboard while the person typed")
        }
        #expect(field.text == "aaa")
    }
}
