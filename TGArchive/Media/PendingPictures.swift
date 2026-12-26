import SwiftUI

extension View {
    /// Tells the UI tests that a picture is drawn, or still missing, whatever the reason. Accessibility cannot: a photo
    /// has the same label either way, and an avatar has none. Debug builds only.
    func reportsPicture(isDrawn: Bool) -> some View {
        #if DEBUG
        modifier(PictureReport(isDrawn: isDrawn))
        #else
        self
        #endif
    }
}

#if DEBUG
private struct PictureReport: ViewModifier {
    let isDrawn: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        // A view of its own: the picture and its placeholder come and go in the content.
        content.background {
            Color.clear
                .onAppear { PendingPictures.set(id, isPending: !isDrawn) }
                .onChange(of: isDrawn) { PendingPictures.set(id, isPending: !isDrawn) }
                .onDisappear { PendingPictures.set(id, isPending: false) }
        }
    }
}

/// The pictures on the screen that are not drawn yet. Their number is in the identifier of the app's window, which
/// XCTest reads and nobody sees or hears.
@MainActor
private enum PendingPictures {
    private static var ids: Set<UUID> = []

    static func set(_ id: UUID, isPending: Bool) {
        if isPending { ids.insert(id) } else { ids.remove(id) }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.windows.first?.accessibilityIdentifier = "pictures.pending.\(ids.count)"
    }
}
#endif
