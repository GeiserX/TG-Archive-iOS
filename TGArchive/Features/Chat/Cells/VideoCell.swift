import SwiftUI

/// A video or a GIF, edge to edge in its bubble: the still when the server made one (it needs ffmpeg), else a
/// dark tile, with a play glyph and the duration. Tapping opens it.
struct VideoCell: View {
    let message: Message
    let media: MessageMedia
    let context: ThreadContext
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        if let reason = MediaUnavailable.reason(for: media, noDownload: context.noDownload) {
            MediaPlaceholder(reason)
                .frame(maxWidth: MediaFrame.cardWidth)
        } else {
            let maxHeight = MediaFrame.maxHeight(verticalSizeClass)
            let ratio = MediaFrame.aspectRatio(media, fallback: 16.0 / 9.0)
            MediaBox(ratio: ratio, maxWidth: MediaFrame.maxWidth, maxHeight: maxHeight) {
                MediaTile(message: message, media: media, context: context,
                          box: MediaFrame.size(ratio: ratio, available: .infinity, maxWidth: MediaFrame.maxWidth,
                                               maxHeight: maxHeight))
            }
        }
    }
}
