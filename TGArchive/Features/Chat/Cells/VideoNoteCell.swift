import SwiftUI

/// A round video message: a circle with the thumbnail when there is one, a play glyph and the duration, and
/// its transcript under it when the archive has one. Tapping opens it.
struct VideoNoteCell: View {
    let message: Message
    let media: MessageMedia
    let context: ThreadContext
    @Environment(\.openMedia) private var openMedia
    @Environment(\.displayScale) private var displayScale

    private let diameter: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason = MediaUnavailable.reason(for: media, noDownload: context.noDownload) {
                MediaPlaceholder(reason, height: 80)
                    .frame(width: diameter)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                Button {
                    openMedia?(MediaTarget(ref: context.ref, messageID: message.id, media: media))
                } label: {
                    circle
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("preview.kind.videoNote"))
            }
            TranscriptView(media: media)
                // The note has no bubble of its own, so its words bring the bubble's colour.
                .background(message.isOutgoing ? Color.outgoingBubble : Color.incomingBubble,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: MediaFrame.cardWidth, alignment: .leading)
        }
    }

    private var circle: some View {
        RemoteImage(endpoint: .thumbnail(size: .large, ref: context.ref, key: media.key),
                    maxPixelSize: Int((diameter * displayScale).rounded(.up))) { image in
            image.resizable().scaledToFill()
        } placeholder: { _ in
            Rectangle().fill(Color(white: 0.15))
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay {
            Image(systemName: "play.fill")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 50, height: 50)
                .background(Color.pictureScrim, in: Circle())
        }
        .overlay(alignment: .bottom) {
            if let duration = MediaFrame.duration(media.duration) {
                PictureCapsule { Text(verbatim: duration).font(.caption2.monospacedDigit()) }
                    .padding(.bottom, 12)
            }
        }
        .contentShape(Circle())
    }
}
