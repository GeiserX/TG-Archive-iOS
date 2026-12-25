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
    /// Keeps the search keyboard closed when the stack comes back to this list.
    func closesKeyboardOnReturn() -> some View {
        background { KeyboardCloser() }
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

/// Closes the keyboard at the end of the transition that brings its screen. UIKit's search controller notes at a push that
/// its field has the focus, and gives it back in the completion of the transition that returns. Closing the keyboard at the
/// push does not help: the field can let go only after UIKit has looked. Nothing is kept for later, so a tap after the
/// transition is always the user's.
///
/// A screen can also come back without a transition: a pop that is not animated, a tab. Then the keyboard closes on the
/// next turn of the main queue, before any later touch.
///
/// Only a screen that comes back closes it. One that is new has no focus to give back, and a part of a screen that is made
/// while a person types can find a transition under way: the search field's own, as it takes the focus.
private struct KeyboardCloser: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var hasAppeared = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            defer { hasAppeared = true }
            guard hasAppeared else { return }
            guard let transitionCoordinator else { return closeKeyboard() }
            transitionCoordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard !context.isCancelled else { return }
                // UIKit's own completion runs in the same turn and can come after this one.
                self?.closeKeyboard()
            }
        }

        private func closeKeyboard() {
            DispatchQueue.main.async { [weak self] in self?.navigationController?.view.endEditing(true) }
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
