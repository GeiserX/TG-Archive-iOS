import SwiftUI

/// The app's own icon, for the screens that say its name.
struct AppMark: View {
    var size: CGFloat = 76

    var body: some View {
        Image("AppMark")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            // The icon is nearly black, so in the dark an edge separates it from the background.
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(.quaternary)
            }
            .accessibilityHidden(true)
    }
}
