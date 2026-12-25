import SwiftUI

/// The signed-in shell: Chats, Search and Settings. A new session gets a new shell, so no screen keeps
/// anything from the one before.
struct MainTabView: View {
    let session: Session

    @Environment(SessionStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var knownChats = KnownChats()

    var body: some View {
        // The banners sit above the tabs, never in an inset over them: the tabs' navigation bars do not move
        // below a safe-area inset, so a banner there covered the Back button and took its taps.
        VStack(spacing: 0) {
            if session.isDemo { demoBanner }
            if let problem = store.connectionProblem, !problem.isCancellation {
                // The stack offers it half the height at most, so the tabs keep the rest.
                ScrollsWhenTall { ErrorBanner(message: problem.message, dismiss: { store.dismissConnectionProblem() }) }
                    .padding(.leading, Self.windowControlsInset)
                    .padding(.bottom, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            TabView {
                Tab("tab.chats", systemImage: "bubble.left.and.bubble.right") {
                    ChatListView(session: session)
                }
                Tab("tab.search", systemImage: "magnifyingglass") {
                    SearchView(session: session)
                }
                Tab("tab.settings", systemImage: "gearshape") {
                    SettingsView(session: session)
                }
            }
        }
        .animation(reduceMotion ? nil : .default, value: store.connectionProblem)
        .environment(\.knownChats, knownChats)
    }

    /// An iPad window draws its controls in its top-leading corner, over whatever is there. The banners start
    /// after them.
    private static let windowControlsInset: CGFloat = DeviceLayout.isPad ? 68 : 0

    /// Says on every screen that this is the bundled demo, not someone's archive, with the way out.
    private var demoBanner: some View {
        HStack(spacing: 8) {
            Label { Text("demo.banner") } icon: { Image(systemName: "sparkles") }
                // One element for VoiceOver and the tests: the sentence, not the decorative icon on its own.
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("demo.banner")
            Spacer(minLength: 8)
            Button {
                Task { @MainActor in await store.signOut() }
            } label: {
                Text("demo.exit").bold()
                    // A 44 pt target, the smallest the Human Interface Guidelines allow; the banner is that tall.
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("demo.exit")
        }
        .font(.footnote)
        // The banner sits on every screen. Past the first accessibility text size it grows no more, so on a small
        // phone it never pushes the title and the chats off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 16)
        .padding(.leading, Self.windowControlsInset)
        .frame(maxWidth: .infinity)
        .background(.tint.opacity(0.15))
    }
}
