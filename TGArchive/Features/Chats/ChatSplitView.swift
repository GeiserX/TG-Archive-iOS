import SwiftUI

/// The iPad shape of the Chats and Search tabs: the list in a sidebar, the open chat beside it. The sidebar
/// keeps its own stack (Archived, a forum's topics); a row that leads to a chat opens it in the detail column.
/// In a narrow window the split view folds into one stack by itself and keeps what is open.
struct ChatSplitView<Sidebar: View>: View {
    let session: Session
    @Binding var navigation: ChatNavigation
    let empty: SplitEmptyDetail
    @ViewBuilder let sidebar: () -> Sidebar

    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.sidebar

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
            NavigationStack(path: sidebarPath) {
                sidebar()
                    .chatRoutes(session: session)
            }
            // The default sidebar of an iPad mini in portrait cut chat names after about ten letters.
            .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 420)
        } detail: {
            NavigationStack {
                detail
            }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.selectedChat, navigation.detail)
        .environment(\.openChat) { route in
            sidebarPath.wrappedValue = navigation.sidebarPath + [route]
        }
        .environment(\.closeChat) {
            navigation.closeDetail()
            compactColumn = .sidebar
        }
    }

    /// The sidebar stack's path, with a push that ends in a chat sent to the detail column.
    private var sidebarPath: Binding<[Route]> {
        Binding {
            navigation.sidebarPath
        } set: { path in
            navigation.setSidebarPath(path)
            if let last = path.last, Self.isChat(last) {
                compactColumn = .detail
            }
        }
    }

    private static func isChat(_ route: Route) -> Bool {
        if case .chat = route { true } else { false }
    }

    @ViewBuilder
    private var detail: some View {
        if let route = navigation.detail, case let .chat(ref, title, topicID, anchor) = route {
            // A new chat gets a new view: ChatView makes its model once, in init.
            ChatView(session: session, ref: ref, title: title, topicID: topicID, anchor: anchor)
                .id(route)
        } else {
            ContentUnavailableView {
                Label(empty.title, systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text(empty.message)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(empty.identifier)
        }
    }
}

/// What the detail column says before a chat is open, per tab.
enum SplitEmptyDetail {
    case chats, search

    var title: LocalizedStringKey {
        switch self {
        case .chats: "split.chats.empty.title"
        case .search: "split.search.empty.title"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .chats: "split.chats.empty.message"
        case .search: "split.search.empty.message"
        }
    }

    var identifier: String {
        switch self {
        case .chats: "chats.detail.empty"
        case .search: "search.detail.empty"
        }
    }
}
