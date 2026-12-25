import SwiftUI

/// The size of a photo, a video or a map in a thread. It comes from the file's own shape before the file
/// loads, so a row never jumps.
enum MediaFrame {
    /// The widest a picture gets: most of a phone's width, more on an iPad.
    @MainActor static var maxWidth: CGFloat { DeviceLayout.isPad ? 380 : 300 }
    /// The tallest a picture gets, and in a landscape phone, where a taller one would never fit the screen.
    static let maxHeight: CGFloat = 420
    static func maxHeight(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat { sizeClass == .compact ? 230 : maxHeight }
    /// The narrowest, so the time, the marks and a caption have room under a tall photo.
    static let minWidth: CGFloat = 220
    /// The width of the cells that are not pictures: voice notes, documents, polls, contacts.
    static let cardWidth: CGFloat = 260

    static func aspectRatio(_ media: MessageMedia, fallback: CGFloat = 4.0 / 3.0) -> CGFloat {
        guard let width = media.width, let height = media.height, width > 0, height > 0 else { return fallback }
        return min(max(CGFloat(width) / CGFloat(height), 0.5), 2.2)
    }

    /// The box for a picture of the given shape, no wider than `available` and `maxWidth`. A tall one gets
    /// narrower first and is cropped only once it reaches `minWidth`.
    static func size(ratio: CGFloat, available: CGFloat, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let widest = min(available, maxWidth)
        let width = min(widest, max(maxHeight * ratio, minWidth))
        return CGSize(width: width, height: min(width / ratio, maxHeight))
    }

    /// The long side, in pixels, a file needs to fill `box` without looking soft. Bounded, because a panorama
    /// cut to a normal shape would ask for its whole length.
    static func pixelSize(_ media: MessageMedia, filling box: CGSize, scale: CGFloat) -> Int {
        var long = max(box.width, box.height)
        if let width = media.width, let height = media.height, width > 0, height > 0 {
            let fill = max(box.width / CGFloat(width), box.height / CGFloat(height))
            long = CGFloat(max(width, height)) * fill
        }
        // Bounded before it becomes an Int: an absurd size from a server would not fit in one.
        return Int(min((long * scale).rounded(.up), 2400))
    }

    /// The file's own long side in pixels, or nil unless the archive knows both sides: one alone can be the short one.
    static func longSide(_ media: MessageMedia) -> Int? {
        guard let width = media.width, let height = media.height, width > 0, height > 0 else { return nil }
        return max(width, height)
    }

    /// `m:ss`, or `h:mm:ss` from an hour. Nil from a thousand hours, which no file has: an absurd number from a server
    /// would not fit in an Int.
    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds >= 0, seconds < 3_600_000 else { return nil }
        let total = Int(seconds.rounded())
        let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// Gives its content the box `MediaFrame.size` picks for the width the bubble has left.
struct MediaBox: Layout {
    let ratio: CGFloat
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MediaFrame.size(ratio: ratio, available: proposal.width ?? maxWidth, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Small white text on a picture: the time, a video's length.
struct PictureCapsule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.pictureScrim, in: Capsule())
    }
}
