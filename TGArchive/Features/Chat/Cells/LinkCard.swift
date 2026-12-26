import SwiftUI

/// The page a message links to, in the words the archive holds. Text only: the page's site learns nothing of
/// the reader before a tap, which opens the address the way a link in the text does.
struct LinkCard: View {
    let preview: LinkPreview
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let identifier = "chat.linkCard"

    var body: some View {
        if let url = preview.url {
            Button {
                openURL(url)
            } label: {
                card
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: spoken))
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isLink)
            .accessibilityIdentifier(Self.identifier)
        } else {
            card
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken))
                .accessibilityIdentifier(Self.identifier)
        }
    }

    private var card: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                if let site = preview.site {
                    Text(verbatim: site)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.insetAccent)
                        .lineLimit(limit(1))
                }
                if let title = preview.title {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(limit(2))
                }
                if let description = preview.description {
                    Text(verbatim: description)
                        .font(.subheadline)
                        .lineLimit(limit(4))
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
        }
        .padding(.trailing, 10)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.accentColor.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }

    /// At accessibility sizes a line holds a word or two, so a limit would cut most of the text.
    private func limit(_ lines: Int) -> Int? { dynamicTypeSize.isAccessibilitySize ? nil : lines }

    private var spoken: String {
        [String(localized: "chat.linkPreview"), preview.site, preview.title, preview.description]
            .compactMap(\.self).joined(separator: ". ")
    }
}
