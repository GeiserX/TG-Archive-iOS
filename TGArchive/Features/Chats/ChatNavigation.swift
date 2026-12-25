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

extension Binding<[Route]> {
    /// Closes the keyboard before the stack grows. UIKit notes at the push which field has the focus and gives it back
    /// with the screen, so the keyboard would come back over the list. Setting the focus to false once the path has
    /// changed is too late for that. It is for the iPad's sidebar; on an iPhone it does not help (`closesKeyboard`).
    @MainActor
    var closingKeyboard: Binding<[Route]> {
        Binding {
            wrappedValue
        } set: { path in
            if path.count > wrappedValue.count {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            wrappedValue = path
        }
    }
}

extension View {
    /// Keeps the search keyboard closed when an iPhone's stack opens a screen over this list, and when it comes back.
    /// `opened` is how many screens the stack holds.
    func closesKeyboard(_ isTyping: FocusState<Bool>.Binding, opened: Int) -> some View {
        modifier(ClosesKeyboard(isTyping: isTyping, opened: opened))
    }

    /// Marks the row for `route` when it is the chat open beside the list. Changes nothing on an iPhone.
    func selectedRow(_ route: Route) -> some View {
        modifier(SelectedRow(route: route))
    }
}

/// A row that leads to `route`, in a list with a search field. Where a chat opens beside the list it is a button that
/// closes the keyboard and opens the chat. A link would push the chat on the sidebar's stack, which takes it back at
/// once, and iOS gives the search field its focus back when its screen returns. Any other row is a link.
struct ChatRowLink<Label: View>: View {
    let route: Route
    /// The focus of the list's search field.
    let isTyping: FocusState<Bool>.Binding
    @ViewBuilder let label: () -> Label
    @Environment(\.openChat) private var openChat

    var body: some View {
        if let openChat, route.isChat {
            Button {
                isTyping.wrappedValue = false
                openChat(route)
            } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: route, label: label)
        }
    }
}

/// A field that has the focus at the push gets it back with the screen: iOS makes a new field for the way back and gives it
/// the focus once the list is in place, half a second after the stack has changed. So the focus goes when it comes.
private struct ClosesKeyboard: ViewModifier {
    let isTyping: FocusState<Bool>.Binding
    let opened: Int
    /// The field had the focus at a push and has not got it back yet. A focus that comes without this is the user's.
    @State private var getsFocusBack = false
    /// A text field has the focus. `isTyping` stays true when the user closes the keyboard.
    @State private var isEditing = false

    func body(content: Content) -> some View {
        if DeviceLayout.isPad {
            content
        } else {
            content
                .onChange(of: opened) { before, now in
                    guard now > before, isTyping.wrappedValue, isEditing else { return }
                    getsFocusBack = true
                    isTyping.wrappedValue = false
                }
                .onChange(of: isTyping.wrappedValue) { _, hasFocus in
                    guard hasFocus, getsFocusBack else { return }
                    getsFocusBack = false
                    isTyping.wrappedValue = false
                }
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in
                    isEditing = true
                }
                .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in
                    isEditing = false
                }
        }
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
