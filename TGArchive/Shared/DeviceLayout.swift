import SwiftUI
import UIKit

/// The iPad layout rules (docs/DESIGN.md section 3.8).
@MainActor
enum DeviceLayout {
    /// True on an iPad. It reads the device, never the size class: a large iPhone in landscape has a regular
    /// width and keeps the iPhone layout, and the value never changes while the app runs, so rotating or
    /// resizing a window never swaps one view tree for another.
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
}

/// How wide content may grow on an iPad before it gets margins.
enum ReadableWidth {
    /// Forms: connect, sign in, settings, about.
    static let form: CGFloat = 640
    /// A thread's column of bubbles.
    static let thread: CGFloat = 760

    /// The free side of a thread, at least: the jump button stands there and covers no words.
    static let threadSide: CGFloat = 48

    /// What a thread beside the chat list keeps free on each side on an iPad, as far as the bubbles keep a phone's width.
    static func threadMargin(container: CGFloat) -> CGFloat {
        min(threadSide, Swift.max(0, (container - 384) / 2))
    }

    /// The margin on each side that keeps content of at most `max` points centred in `container`.
    static func inset(container: CGFloat, max: CGFloat) -> CGFloat {
        Swift.max(0, (container - max) / 2)
    }
}

extension View {
    /// On an iPad, gives a scrolling list or thread a solid top edge under its bars. The tabs float over the top
    /// of the window there, and a soft edge let rows show through behind the tabs and the title.
    func padScrollEdge() -> some View {
        modifier(PadScrollEdge())
    }

    /// On an iPad, keeps a scrolling form at most `maxWidth` points wide, centred, while its background and
    /// scroll indicator still reach the window's edges. Does nothing on an iPhone.
    func readableContentWidth(_ maxWidth: CGFloat = ReadableWidth.form) -> some View {
        modifier(ReadableContentWidth(maxWidth: maxWidth))
    }
}

private struct ReadableContentWidth: ViewModifier {
    let maxWidth: CGFloat
    @State private var inset: CGFloat = 0

    func body(content: Content) -> some View {
        if DeviceLayout.isPad {
            content
                // Below the cap the system's own margins stay; above it the margin centres the content.
                .contentMargins(.horizontal, inset > 20 ? inset : nil, for: .scrollContent)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    inset = ReadableWidth.inset(container: width, max: maxWidth)
                }
        } else {
            content
        }
    }
}

private struct PadScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if DeviceLayout.isPad, #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}
