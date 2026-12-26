import SwiftUI

/// One row of the thread, with the day header above it when it opens a day. A service row is a centred capsule;
/// any other message, or an album, is a bubble, ours on the right in the accent's tint, theirs on the left.
/// Messages of one run sit close; a new run gets more air.
struct MessageRow: View {
    let row: ThreadRow
    let context: ThreadContext
    /// In a group: the sender's name and avatar go on the first message of a run.
    let showsSenders: Bool
    /// The thread's forum topic, whose root every message points at without quoting it.
    let topicID: Int?
    /// The message a search opened the thread at.
    let anchor: Int?
    /// What our own messages leave free at their end.
    var endRoom: CGFloat = 0

    static let runSpacing: CGFloat = 8
    static let joinedSpacing: CGFloat = 2

    var body: some View {
        VStack(spacing: 0) {
            if row.startsDay {
                DayHeader(date: row.first.date)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
            if row.first.isService {
                ServiceCapsule(message: row.first)
            } else {
                bubbleRow
            }
        }
        .padding(.top, row.startsDay ? 0 : row.startsRun ? Self.runSpacing : Self.joinedSpacing)
    }

    private var hasAvatarColumn: Bool { showsSenders && !row.first.isOutgoing }

    private var bubbleRow: some View {
        HStack(alignment: .top, spacing: 6) {
            if row.first.isOutgoing { Spacer(minLength: 40) }
            if hasAvatarColumn {
                if row.startsRun {
                    SenderAvatar(message: row.first, ref: context.ref)
                } else {
                    SenderAvatar.spacer
                }
            }
            MessageBubble(row: row, context: context, showsSender: hasAvatarColumn && row.startsRun,
                          topicID: topicID, anchor: anchor)
            if !row.first.isOutgoing { Spacer(minLength: 40) }
        }
        .padding(.trailing, row.first.isOutgoing ? max(0, endRoom) : 0)
    }
}

/// The bubble: sender, forward line, reply quote, media, text with the time, link card, and the reactions. A
/// picture runs edge to edge, with the time on it when it has no text. A sticker or a round video with nothing
/// around it goes without a bubble.
struct MessageBubble: View {
    let row: ThreadRow
    let context: ThreadContext
    let showsSender: Bool
    let topicID: Int?
    let anchor: Int?
    /// A photo of this row did not load, which only its tile knows.
    @State private var hasStatusWords = false

    private var message: Message { row.first }
    private var content: MessageContent { MessageContent(message) }
    private var reply: ReplyQuote? { ReplyQuote(message, topicID: topicID) }
    private var forwardedFrom: String? { message.rawData?.forwardFromName?.nonBlank }
    private var text: String? { row.captioned.text?.nonBlank == nil ? nil : row.captioned.text }
    private var preview: LinkPreview? { LinkPreview(message) }
    private var footer: MessageFooter { MessageFooter(row.messages) }
    private var isAnchor: Bool { anchor.map(row.contains) ?? false }

    private var isBare: Bool {
        guard text == nil, reply == nil, forwardedFrom == nil, !showsSender else { return false }
        switch content {
        case .sticker, .videoNote: return true
        default: return false
        }
    }

    /// Where the time goes when there is no text to carry it.
    private enum FooterPlace { case picture, cell, line }

    private var footerPlace: FooterPlace {
        switch content {
        // The tile of a file that is not there, or did not load, holds words, which the time would cover.
        case let .photo(media), let .video(media):
            MediaUnavailable.reason(for: media, noDownload: context.noDownload) == nil && !hasStatusWords ? .picture : .line
        case .unsupported: .line
        case .voice, .audio, .document, .contact, .poll, .location: .cell
        case .none, .videoNote, .sticker: .line
        }
    }

    var body: some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            if isBare {
                cell(footer: nil)
                footer
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(message.isOutgoing ? Color.outgoingBubble : Color.incomingBubble, in: Capsule())
                reactions
            } else {
                bubble
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.\(row.id)")
    }

    private var bubble: some View {
        let shape = BubbleShape(isOutgoing: message.isOutgoing, startsRun: row.startsRun, endsRun: row.endsRun).shape
        let preview = preview
        return BubbleLayout {
            if showsSender, let name = message.senderTitle {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AvatarView.nameColor(for: SenderAvatar.seed(of: message)))
                        .lineLimit(1)
                        .layoutPriority(1)
                    if message.showsSenderDeletedMarker {
                        DeletedAccountMarker()
                    }
                }
            }
            if let forwardedFrom {
                Label {
                    Text("chat.forwardedFrom \(forwardedFrom)")
                } icon: {
                    Image(systemName: "arrowshape.turn.up.right.fill")
                }
                .font(.caption.italic())
                .foregroundStyle(Color.bubbleMeta)
            }
            if let reply {
                ReplyQuoteView(quote: reply)
            }
            media
            if let text {
                BubbleText(text: EntityText.attributed(text, entities: row.captioned.rawData?.entities),
                           footer: preview == nil ? footer : nil)
                    .id(AlbumPartID.caption(row.captioned.id))
            }
            if let preview {
                LinkCard(preview: preview)
            }
            if preview != nil || text == nil && footerPlace == .line {
                footer.trailsInBubble()
            }
            reactions
        }
        .background(message.isOutgoing ? Color.outgoingBubble : Color.incomingBubble)
        .clipShape(shape)
        .overlay {
            if isAnchor {
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }

    @ViewBuilder
    private var media: some View {
        switch content {
        case .none:
            EmptyView()
        case .photo, .video, .unsupported:
            Group {
                if row.isAlbum {
                    AlbumCell(row: row, context: context)
                } else {
                    cell(footer: nil)
                }
            }
            .onPreferenceChange(ShowsStatusWords.self) { [$hasStatusWords] in $hasStatusWords.wrappedValue = $0 }
            .overlay(alignment: .bottomTrailing) {
                if text == nil, footerPlace == .picture {
                    PictureCapsule { footer.onPicture() }
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .bleedsInBubble()
        case .location:
            cell(footer: text == nil ? footer : nil).bleedsInBubble()
        default:
            cell(footer: text == nil ? footer : nil)
        }
    }

    /// The cell of the message's kind. `footer` goes on the cell's own last line when it has room there.
    @ViewBuilder
    private func cell(footer: MessageFooter?) -> some View {
        switch content {
        case .none:
            EmptyView()
        case let .photo(media):
            PhotoCell(message: message, media: media, context: context)
        case let .video(media):
            VideoCell(message: message, media: media, context: context)
        case let .videoNote(media):
            VideoNoteCell(message: message, media: media, context: context)
        case let .voice(media), let .audio(media):
            VoiceCell(message: message, media: media, context: context, footer: footer)
        case let .document(media):
            DocumentCell(message: message, media: media, context: context, footer: footer)
        case let .sticker(sticker):
            StickerCell(content: sticker, context: context)
        case let .location(location):
            LocationCell(content: location, context: context, footer: footer)
        case let .contact(contact):
            ContactCell(contact: contact, footer: footer)
        case let .poll(poll):
            PollCell(poll: poll, footer: footer)
        case let .unsupported(kind):
            MediaPlaceholder(unsupported: kind)
                .frame(maxWidth: MediaFrame.cardWidth)
        }
    }

    @ViewBuilder
    private var reactions: some View {
        let summary = ReactionSummary(reactions: row.reacted.reactions, removed: row.reacted.removedReactions)
        if !summary.isEmpty {
            ReactionChips(summary: summary)
        }
    }
}

/// The marks of a message or an album (deleted in Telegram, pinned, edited) and its time, as one line of small
/// text.
struct MessageFooter: View {
    let date: Date
    let isDeleted: Bool
    let isPinned: Bool
    let isEdited: Bool
    private var style = Color.bubbleMeta

    init(_ messages: [Message]) {
        date = messages[0].date
        isDeleted = messages[0].isDeleted
        isPinned = messages.contains(where: \.isPinned)
        isEdited = messages.contains(where: \.isEdited)
    }

    /// White, for the capsule on a picture.
    func onPicture() -> MessageFooter {
        var copy = self
        copy.style = .white
        return copy
    }

    var body: some View {
        line(breaking: true)
            .foregroundStyle(style)
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(Text(verbatim: accessibilityText))
    }

    private var time: String { date.formatted(.dateTime.hour().minute()) }

    /// The line as one `Text`, which `BubbleText` also measures at the end of the message. No-break spaces keep
    /// it in one piece there; `breaking` lets a line wider than the bubble wrap between its words.
    func line(breaking: Bool = false) -> Text {
        let space = breaking ? " " : "\u{00A0}"
        func words(_ text: String, leading: Bool = true, trailing: Bool = true) -> Text {
            let joined = text.replacing(" ", with: space)
            return Text(verbatim: (leading ? space : "") + joined + (trailing && !text.isEmpty ? space : ""))
        }
        var line = Text(verbatim: "")
        if isDeleted { line = Text("\(line)\(Image(systemName: "trash"))\(words(String(localized: "chat.deleted")))") }
        if isPinned { line = Text("\(line)\(Image(systemName: "pin.fill"))\(words(""))") }
        if isEdited { line = Text("\(line)\(words(String(localized: "chat.edited"), leading: false))") }
        return Text("\(line)\(words(time, leading: false, trailing: false))").font(.caption2)
    }

    var accessibilityText: String {
        var parts: [String] = []
        if isDeleted { parts.append(String(localized: "chat.deleted")) }
        if isPinned { parts.append(String(localized: "chat.pinned")) }
        if isEdited { parts.append(String(localized: "chat.edited")) }
        return (parts + [time]).joined(separator: ", ")
    }
}

/// The last line of a cell that is not a picture, with the time at its end.
struct CellLastLine<Content: View>: View {
    let footer: MessageFooter?
    @ViewBuilder let content: Content

    var body: some View {
        if let footer {
            TrailingFooterLayout(fills: true) {
                content
                footer
            }
        } else {
            content
        }
    }
}

/// The quote of the message a reply answers.
struct ReplyQuoteView: View {
    let quote: ReplyQuote

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let sender = quote.sender {
                    Text(verbatim: sender)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.insetAccent)
                }
                Text(verbatim: quote.text)
                    .font(.caption)
                    .foregroundStyle(Color.insetMeta)
                    .lineLimit(2)
            }
        }
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.accentColor.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("chat.replyTo \(quote.sender ?? "") \(quote.text)"))
    }
}

/// One chip per live reaction, then the reactions taken back folded into one muted chip.
struct ReactionChips: View {
    let summary: ReactionSummary

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(summary.chips) { chip in
                HStack(spacing: 3) {
                    if let emoji = chip.emoji {
                        Text(verbatim: emoji)
                    } else {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("chat.reaction.custom"))
                    }
                    Text(chip.count, format: .number)
                        .monospacedDigit()
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .accessibilityElement(children: .combine)
            }
            if summary.takenBack > 0 {
                Text("chat.reactions.takenBack \(summary.takenBack)")
                    .font(.caption)
                    .foregroundStyle(Color.bubbleMeta)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    // A capsule on one line. On more, a capsule's ends would cut into them.
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.quaternary))
            }
        }
    }
}

/// A centred grey capsule for a chat event: the sentence the archive stored, else one worded from the
/// action with the server's table, else the glyph alone.
struct ServiceCapsule: View {
    let message: Message

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: ServiceText.symbol)
                .accessibilityHidden(message.serviceSentence != nil)
                .accessibilityLabel(Text("chat.service"))
            if let sentence = message.serviceSentence {
                Text(verbatim: sentence)
                    .multilineTextAlignment(.center)
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.bubbleMeta)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        // A long sentence wraps; a capsule's ends would cut into its lines.
        .background(Color.incomingBubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message.\(message.id)")
    }
}

/// The day a run of messages was sent: Today, Yesterday, else the date.
struct DayHeader: View {
    let date: Date

    static func title(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "chat.day.today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "date.yesterday")
        }
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).day().month(.wide)
        return calendar.component(.year, from: date) == calendar.component(.year, from: now)
            ? date.formatted(style)
            : date.formatted(style.year())
    }

    var body: some View {
        Text(verbatim: Self.title(for: date))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.bubbleMeta)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A small round avatar beside the first message of a sender's run in a group.
struct SenderAvatar: View {
    let message: Message
    let ref: String
    @Environment(\.displayScale) private var displayScale

    static let size: CGFloat = 32

    static var spacer: some View {
        Color.clear.frame(width: size, height: 1)
    }

    static func seed(of message: Message) -> String {
        message.senderID.map(String.init) ?? message.senderDisplayName ?? ""
    }

    var body: some View {
        Group {
            if message.senderAvatarURL != nil {
                RemoteImage(endpoint: .senderAvatar(ref: ref, messageID: message.id),
                            maxPixelSize: Int((Self.size * displayScale).rounded(.up))) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    initials
                }
            } else {
                initials
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var initials: some View {
        Circle()
            .fill(AvatarView.color(for: Self.seed(of: message)))
            .overlay {
                Text(verbatim: AvatarView.initials(of: message.senderDisplayName ?? ""))
                    .font(.system(size: Self.size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
            }
    }
}

/// Lays chips out in rows, wrapping to the next row when one does not fit. One wider than a whole row wraps its words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = size(of: subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func size(of chip: LayoutSubview, width: CGFloat) -> CGSize {
        let size = chip.sizeThatFits(.unspecified)
        return size.width > width ? chip.sizeThatFits(ProposedViewSize(width: width, height: nil)) : size
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = size(of: subviews[index], width: width)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
