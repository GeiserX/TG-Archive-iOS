import SwiftUI

/// Where an iPad's Chats or Search tab stands: what the sidebar stack shows (the list, Archived, a forum's
/// topics) and which chat the detail column shows. The rows keep pushing `Route` values; a push that ends in a
/// chat opens that chat beside the list instead of on top of it.
struct ChatNavigation: Equatable {
    /// The sidebar's stack, never ending in a chat.
    private(set) var sidebarPath: [Route] = []
    /// The chat in the detail column, or nil for the empty detail.
    private(set) var detail: Route?
    /// Counts the pushes that ended in a chat. Tapping the open chat's row again changes nothing else, and without
    /// a change SwiftUI does not read the path back, so the sidebar kept that push and showed the chat twice.
    private(set) var chatPushes = 0

    /// The sidebar stack asks for `path`. A path that ends in a chat moves that chat to the detail and keeps
    /// the rest in the sidebar; any other path only moves the sidebar, and the open chat stays.
    mutating func setSidebarPath(_ path: [Route]) {
        if let last = path.last, case .chat = last {
            detail = last
            chatPushes += 1
            sidebarPath = Array(path.dropLast())
        } else {
            sidebarPath = path
        }
    }

    /// Empties the detail column, for a chat that went away.
    mutating func closeDetail() {
        detail = nil
    }
}

extension EnvironmentValues {
    /// The chat open beside the list on an iPad, so its row shows as selected. Nil on an iPhone.
    @Entry var selectedChat: Route?
    /// Opens a chat beside the list without a push on the sidebar's stack. Nil on an iPhone, where a link pushes it.
    @Entry var openChat: (@MainActor (Route) -> Void)?
    /// Closes the chat in an iPad's detail column. Nil where the chat was pushed, and `dismiss` closes it.
    @Entry var closeChat: (@MainActor () -> Void)?
}

extension View {
    /// Marks the row for `route` when it is the chat open beside the list. Changes nothing on an iPhone.
    func selectedRow(_ route: Route) -> some View {
        modifier(SelectedRow(route: route))
    }
}

private struct SelectedRow: ViewModifier {
    let route: Route
    @Environment(\.selectedChat) private var selectedChat

    func body(content: Content) -> some View {
        if DeviceLayout.isPad {
            let selected = route.isSameScreen(as: selectedChat)
            content
                .listRowBackground(Color.accentColor.opacity(selected ? 0.18 : 0))
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content
        }
    }
}
