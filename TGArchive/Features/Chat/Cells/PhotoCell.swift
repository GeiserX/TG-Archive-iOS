import SwiftUI

/// A photo at its own shape, sharp at the cell's size, edge to edge in its bubble. Tapping opens it.
struct PhotoCell: View {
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
            let ratio = MediaFrame.aspectRatio(media)
            MediaBox(ratio: ratio, maxWidth: MediaFrame.maxWidth, maxHeight: maxHeight) {
                MediaTile(message: message, media: media, context: context,
                          box: MediaFrame.size(ratio: ratio, available: .infinity, maxWidth: MediaFrame.maxWidth,
                                               maxHeight: maxHeight))
            }
        }
    }
}

/// A photo or a video filling the box its parent gives it, as a button that opens it: the whole picture of a
/// message, or one tile of an album.
struct MediaTile: View {
    let message: Message
    let media: MessageMedia
    let context: ThreadContext
    /// The largest box the tile gets, which decides how many pixels to decode.
    let box: CGSize
    /// The tile's place in its album, for VoiceOver.
    var position: (index: Int, count: Int)?
    @Environment(\.openMedia) private var openMedia
    @Environment(\.displayScale) private var displayScale

    private var isVideo: Bool { media.type != .photo }
    private var isAnimation: Bool { media.type == .animation }

    var body: some View {
        Button {
            openMedia?(MediaTarget(ref: context.ref, messageID: message.id, media: media))
        } label: {
            Color.clear
                // A deleted message keeps its picture, dimmed; the words on it stay readable.
                // An edit can put another file under the same key; its URL then changes, and the old picture goes.
                .overlay { picture.id(media.url).opacity(message.isDeleted ? 0.62 : 1) }
                .overlay { if isVideo { playGlyph } }
                // At the top: the time and its marks take the bottom edge, all of it at the largest text sizes.
                .overlay(alignment: .topLeading) { badge }
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // No `accessibilityElement(children: .ignore)` here: it would take the button's trait and its action away.
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(position.map { Text("chat.album.position \($0.index) \($0.count)") } ?? Text(verbatim: ""))
        .accessibilityAddTraits(isVideo ? [] : .isImage)
    }

    @ViewBuilder
    private var picture: some View {
        let pixels = MediaFrame.pixelSize(media, filling: box, scale: displayScale)
        if isVideo {
            // The server makes a video's still when it has ffmpeg; there is nothing larger to ask for.
            RemoteImage(endpoint: .thumbnail(size: .large, ref: context.ref, key: media.key),
                        maxPixelSize: pixels) { image in
                image.resizable().scaledToFill()
            } placeholder: { _ in
                Rectangle().fill(Color(white: 0.15))
            }
        } else {
            PhotoImage(ref: context.ref, media: media, maxPixelSize: pixels)
        }
    }

    private var playGlyph: some View {
        Image(systemName: "play.fill")
            .font(.system(size: position == nil ? 20 : 15))
            .foregroundStyle(.white)
            .frame(width: position == nil ? 50 : 38, height: position == nil ? 50 : 38)
            .background(Color.pictureScrim, in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var badge: some View {
        let text = isAnimation ? String(localized: "preview.kind.animation")
            : isVideo ? MediaFrame.duration(media.duration) : nil
        if let text {
            PictureCapsule { Text(verbatim: text).font(.caption2.monospacedDigit()) }
                .padding(6)
                .accessibilityHidden(true)
        }
    }

    private var accessibilityText: Text {
        guard isVideo else { return Text("preview.kind.photo") }
        let kind = Text(LocalizedStringKey(isAnimation ? "preview.kind.animation" : "preview.kind.video"))
        guard !isAnimation, let duration = MediaFrame.duration(media.duration) else { return kind }
        return Text("\(kind), \(duration)")
    }
}
