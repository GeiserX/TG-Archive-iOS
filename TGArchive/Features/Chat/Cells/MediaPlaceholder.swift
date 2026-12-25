import SwiftUI

/// Where a cell's media lives, and the login's download rule. Cells build every media URL from it.
struct ThreadContext: Equatable, Sendable {
    let ref: String
    /// Downloads are off for this login: no file or thumbnail is ever asked for.
    let noDownload: Bool
}

/// What a tap on a media cell opens: the file of one message in one chat.
struct MediaTarget: Hashable, Sendable, Identifiable {
    let ref: String
    let messageID: Int
    let media: MessageMedia

    var id: String { "\(ref)/\(media.key)" }
}

/// The tile for media the app does not ask the server for: downloads off, skipped by the archive, not
/// downloaded yet, or a kind this version does not draw. The bubble clips it, as it clips a picture.
struct MediaPlaceholder: View {
    let symbol: String
    let title: String
    var height: CGFloat = 120

    init(_ reason: MediaUnavailable, height: CGFloat = 120) {
        symbol = reason.symbol
        title = String(localized: reason.titleKey)
        self.height = height
    }

    init(unsupported kind: MediaType) {
        let label = MediaKindLabel(kind: kind.rawValue)
        symbol = label?.symbol ?? "questionmark.square"
        title = [label?.title, String(localized: "preview.kind.unsupported")].compactMap(\.self)
            .uniqued().joined(separator: " · ")
        height = 72
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.caption)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.bubbleMeta)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: height)
        .background(.quaternary.opacity(0.6))
        .accessibilityElement(children: .combine)
    }
}

/// One line with a glyph for a file that is not fetched, under a voice note or a document.
struct MediaUnavailableLine: View {
    let reason: MediaUnavailable

    var body: some View {
        Label {
            Text(String(localized: reason.titleKey))
        } icon: {
            Image(systemName: reason.symbol)
        }
        .font(.caption)
        .foregroundStyle(Color.bubbleMeta)
    }
}

extension Sequence where Element: Hashable {
    fileprivate func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
