import SwiftUI

/// The inside of a bubble: a column of parts, as wide as its widest one, so short messages get short bubbles.
/// A part marked `.bleedsInBubble()` (a picture, a map) reaches the bubble's edges and sets its width: the text
/// under it wraps to the picture. Every other part keeps the bubble's margins.
struct BubbleLayout: Layout {
    struct Bleeds: LayoutValueKey {
        static let defaultValue = false
    }

    struct Trails: LayoutValueKey {
        static let defaultValue = false
    }

    var margin = CGSize(width: 12, height: 8)
    var spacing: CGFloat = 6
    var maxWidth: CGFloat = 520

    private struct Column {
        var width: CGFloat = 0
        var height: CGFloat = 0
        /// Per part: its frame, or nil for an empty one, which takes no room and no spacing.
        var frames: [CGRect?] = []
    }

    private func column(_ subviews: Subviews, proposal: ProposedViewSize) -> Column {
        let available = min(proposal.width ?? maxWidth, maxWidth)
        var sizes = Array(repeating: CGSize.zero, count: subviews.count)
        var width = available
        for index in subviews.indices where subviews[index][Bleeds.self] {
            sizes[index] = subviews[index].sizeThatFits(ProposedViewSize(width: available, height: nil))
            width = min(available, sizes[index].width)
        }
        let bled = subviews.contains { $0[Bleeds.self] }
        for index in subviews.indices where !subviews[index][Bleeds.self] {
            sizes[index] = subviews[index].sizeThatFits(ProposedViewSize(width: width - margin.width * 2, height: nil))
        }
        if !bled { width = (sizes.map(\.width).max() ?? 0) + margin.width * 2 }

        var column = Column(width: width)
        var previousBleeds: Bool?
        for index in subviews.indices {
            guard sizes[index].height > 0 else {
                column.frames.append(nil)
                continue
            }
            let bleeds = subviews[index][Bleeds.self]
            switch previousBleeds {
            case nil: column.height += bleeds ? 0 : margin.height
            case false? where !bleeds: column.height += spacing
            default: column.height += margin.height
            }
            column.frames.append(CGRect(x: bleeds ? 0 : margin.width, y: column.height,
                                        width: bleeds ? width : width - margin.width * 2, height: sizes[index].height))
            column.height += sizes[index].height
            previousBleeds = bleeds
        }
        if previousBleeds == false { column.height += margin.height }
        return column
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let column = column(subviews, proposal: proposal)
        return CGSize(width: column.width, height: column.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The bubble's own width, not the proposal: they differ by the rounding that would wrap a line again.
        let column = column(subviews, proposal: proposal)
        for (subview, frame) in zip(subviews, column.frames) {
            guard let frame else { continue }
            let trails = subview[Trails.self]
            subview.place(at: CGPoint(x: bounds.minX + (trails ? frame.maxX : frame.minX), y: bounds.minY + frame.minY),
                          anchor: trails ? .topTrailing : .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

extension View {
    /// Lets this part of a bubble reach the bubble's edges.
    func bleedsInBubble() -> some View { layoutValue(key: BubbleLayout.Bleeds.self, value: true) }

    /// Puts this part at the bubble's trailing edge.
    func trailsInBubble() -> some View { layoutValue(key: BubbleLayout.Trails.self, value: true) }
}

/// A line of content with the time at its end: on the content's last line when it fits there, else on a line of
/// its own under it, always at the trailing edge.
///
/// Two or three parts: the content, an optional probe, and the footer last. The probe is the same text with the
/// footer's own characters after it, never drawn. When it is as high as the text, the footer fits on the last
/// line. Without a probe the content is one line and the footer goes beside it when both fit.
struct TrailingFooterLayout: Layout {
    var gap: CGFloat = 8
    /// Puts the footer under the text even when it would fit: a right-to-left last line ends where it would go.
    var alwaysBelow = false
    /// Takes the whole width it is offered, so the footer reaches the trailing edge of a cell.
    var fills = false

    private struct Plan {
        var content: CGSize
        var footer: CGSize
        var size: CGSize
    }

    private func plan(_ subviews: Subviews, proposal: ProposedViewSize) -> Plan {
        guard let first = subviews.first, let last = subviews.last else {
            return Plan(content: .zero, footer: .zero, size: .zero)
        }
        let offer = ProposedViewSize(width: proposal.width, height: nil)
        let content = first.sizeThatFits(offer)
        let available = proposal.width ?? .infinity
        // At the largest text sizes the marks can be wider than the bubble; they wrap then.
        var footer = last.sizeThatFits(.unspecified)
        if footer.width > available { footer = last.sizeThatFits(offer) }
        if !alwaysBelow {
            if subviews.count > 2 {
                let probe = subviews[1].sizeThatFits(offer)
                if probe.height <= content.height + 0.5 {
                    let width = min(available, max(content.width, probe.width))
                    return Plan(content: content, footer: footer, size: CGSize(width: width, height: content.height))
                }
            } else if content.width + gap + footer.width <= available {
                return Plan(content: content, footer: footer,
                            size: CGSize(width: content.width + gap + footer.width, height: max(content.height, footer.height)))
            }
        }
        return Plan(content: content, footer: footer,
                    size: CGSize(width: min(available, max(content.width, footer.width)), height: content.height + 2 + footer.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = plan(subviews, proposal: proposal).size
        // `BubbleLayout` measures with no height and places with one. The bubble's width is known by then: a picture,
        // a name or the reactions can make it wider than the text, and the time still goes to its trailing edge.
        guard fills || proposal.height != nil, let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: max(width, size.width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first, let last = subviews.last else { return }
        let plan = plan(subviews, proposal: ProposedViewSize(width: bounds.width, height: nil))
        first.place(at: bounds.origin, proposal: ProposedViewSize(width: plan.content.width, height: plan.content.height))
        if subviews.count > 2 {
            subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
        last.place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing, proposal: ProposedViewSize(plan.footer))
    }
}

/// A message's text with its time at the end of the last line, or under it when the line is full. Without a
/// `footer` the time goes under a later part.
struct BubbleText: View {
    let text: AttributedString
    let footer: MessageFooter?

    var body: some View {
        if let footer {
            withTime(footer)
        } else {
            words
        }
    }

    private var words: some View {
        Text(text)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .font(.body)
    }

    private func withTime(_ footer: MessageFooter) -> some View {
        TrailingFooterLayout(alwaysBelow: Self.endsRightToLeft(String(text.characters))) {
            words
            // A no-break space keeps the time in one piece with the gap before it.
            Text("\(Text(Self.lastWordsJoined(text)))\(Text(verbatim: "\u{00A0}\u{00A0}"))\(footer.line())")
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .accessibilityHidden(true)
            footer
        }
        .font(.body)
    }

    /// The text with a no-break space before its last word. The system never leaves one word alone on a last line: it
    /// moves the word before it down too. The probe's last line holds the time as well, so it would not do that, and
    /// the time landed on the text.
    static func lastWordsJoined(_ text: AttributedString) -> AttributedString {
        var joined = text
        if let space = joined.characters.lastIndex(where: \.isWhitespace), joined.characters[space] == " " {
            joined.characters.replaceSubrange(space...space, with: "\u{00A0}")
        }
        return joined
    }

    /// True when the last strong character of the text is Hebrew or Arabic: its last line then ends on the left.
    static func endsRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars.reversed() {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            default: if scalar.properties.isAlphabetic { return false }
            }
        }
        return false
    }
}

/// The outline of a bubble: round, with small corners on the sender's side where the next or the previous
/// message of the same run touches it.
struct BubbleShape {
    static let radius: CGFloat = 18
    static let joined: CGFloat = 6

    let isOutgoing: Bool
    let startsRun: Bool
    let endsRun: Bool

    var shape: UnevenRoundedRectangle {
        let top = startsRun ? Self.radius : Self.joined
        let bottom = endsRun ? Self.radius : Self.joined
        return UnevenRoundedRectangle(topLeadingRadius: isOutgoing ? Self.radius : top,
                                      bottomLeadingRadius: isOutgoing ? Self.radius : bottom,
                                      bottomTrailingRadius: isOutgoing ? bottom : Self.radius,
                                      topTrailingRadius: isOutgoing ? top : Self.radius, style: .continuous)
    }
}
