import SwiftUI

/// The photos and videos of an album as one grid (`AlbumGrid`). Each tile opens its own file.
struct AlbumCell: View {
    let row: ThreadRow
    let context: ThreadContext

    private var members: [(message: Message, media: MessageMedia)] {
        row.messages.compactMap { message in message.albumMedia.map { (message, $0) } }
    }

    var body: some View {
        let members = members
        let ratios = members.map { MediaFrame.aspectRatio($0.media) }
        // The tiles at the grid's full width, for the pixels each one decodes.
        let boxes = AlbumGrid(ratios: ratios, width: MediaFrame.maxWidth).tiles
        AlbumLayout(ratios: ratios, maxWidth: MediaFrame.maxWidth) {
            ForEach(Array(members.enumerated()), id: \.element.message.id) { index, member in
                MediaTile(message: member.message, media: member.media, context: context, box: boxes[index].size,
                          position: (index + 1, members.count))
                    .id(AlbumTileID(messageID: member.message.id))
                    // The first message's id is the bubble's own.
                    .accessibilityIdentifier(index == 0 ? "" : "message.\(member.message.id)")
            }
        }
    }
}

private struct AlbumLayout: Layout {
    let ratios: [CGFloat]
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        AlbumGrid(ratios: ratios, width: min(proposal.width ?? maxWidth, maxWidth)).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, tile) in zip(subviews, AlbumGrid(ratios: ratios, width: bounds.width).tiles) {
            subview.place(at: CGPoint(x: bounds.minX + tile.minX, y: bounds.minY + tile.minY),
                          proposal: ProposedViewSize(tile.size))
        }
    }
}
