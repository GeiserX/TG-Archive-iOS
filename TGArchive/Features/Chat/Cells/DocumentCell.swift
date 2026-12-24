import SwiftUI

/// A pressed cell dims; a disabled one does not, since it still says which file is missing and why.
struct CellButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A file: an icon, its name and its size. Tapping downloads it into `tmp/Media` and opens it in Quick Look,
/// which also shares it.
struct DocumentCell: View {
    let message: Message
    let media: MessageMedia
    let context: ThreadContext
    /// The time and the marks, on the cell's last line. Nil when the message's text carries them.
    let footer: MessageFooter?
    @Environment(SessionStore.self) private var store: SessionStore?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 44
    @State private var download: Task<Void, Never>?
    @State private var failure: MediaFailure?
    @Environment(\.previewFile) private var previewFile

    private var reason: MediaUnavailable? {
        MediaUnavailable.reason(for: media, noDownload: context.noDownload)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Group {
                    if download != nil {
                        ProgressView().tint(.onAccent)
                    } else {
                        Image(systemName: DocumentName.symbol(for: media))
                    }
                }
                .font(.title3)
                .foregroundStyle(Color.onAccent)
                .frame(width: iconSize, height: iconSize)
                .background(reason == nil ? Color.accentColor : Color.bubbleMeta,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: DocumentName.title(of: media))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    if hasNote { size }
                    CellLastLine(footer: footer) {
                        if hasNote { note } else { size }
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CellButtonStyle())
        .disabled(reason != nil || download != nil)
        .frame(maxWidth: MediaFrame.cardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        // The cancelled task clears `download` itself when it ends, so a new download never starts beside it.
        .onDisappear { download?.cancel() }
    }

    /// A line under the size: why the file is not fetched, or that it did not load.
    private var hasNote: Bool { reason != nil || failure != nil }

    private var size: some View {
        let bytes = media.fileSize.flatMap { $0 > 0 ? Int64($0) : nil }
        return Text(verbatim: bytes?.formatted(.byteCount(style: .file)) ?? "")
            .font(.caption)
            .foregroundStyle(Color.bubbleMeta)
    }

    @ViewBuilder
    private var note: some View {
        if let reason {
            MediaUnavailableLine(reason: reason)
        } else if let failure {
            Label(Self.failureKey(failure), systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(Color.bubbleMeta)
        }
    }

    /// Downloads the file through the session's loader, which reports a 401 to the session store.
    private func open() {
        guard download == nil, let store, case let .ready(session) = store.phase else { return }
        let loader = MediaLoader.current(for: session, in: store)
        failure = nil
        download = Task {
            do {
                let url = try await loader.file(ref: context.ref, media: media)
                if !Task.isCancelled { previewFile?(url) }
            } catch {
                let mapped = error as? MediaFailure ?? .failed(APIError.from(transport: error))
                if !mapped.isCancellation, !Task.isCancelled { failure = mapped }
            }
            download = nil
        }
    }

    static func failureKey(_ failure: MediaFailure) -> LocalizedStringKey {
        switch failure {
        case .downloadsOff: "media.downloadsOff"
        case .missing, .undecodable: "chat.file.missing"
        case .sessionEnded, .heldBack, .failed: "media.failed"
        }
    }
}

/// A file's one name: a cell shows it, and the file is saved and shared under it.
enum DocumentName {
    /// The archived name, else what kind of file it is.
    static func title(of media: MessageMedia) -> String {
        display(media.fileName) ?? MediaKindLabel(kind: media.type.rawValue)?.title
            ?? String(localized: "preview.kind.document")
    }

    /// The name without the numeric prefix the archive adds to keep names unique (`1543569123_plan.png`), as a file
    /// can carry it.
    static func display(_ fileName: String?) -> String? {
        FileStore.safeName(fileName?.nonBlank.map(withoutPrefix))
    }

    private static func withoutPrefix(_ name: String) -> String {
        if let underscore = name.firstIndex(of: "_"), underscore > name.startIndex,
           name[..<underscore].allSatisfy(\.isNumber), name.index(after: underscore) < name.endIndex {
            return String(name[name.index(after: underscore)...])
        }
        return name
    }

    static func symbol(for media: MessageMedia) -> String {
        let mime = media.mimeType?.lowercased() ?? ""
        if mime.hasPrefix("image/") { return "photo" }
        if mime.hasPrefix("video/") { return "film" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime == "application/pdf" { return "doc.richtext" }
        if mime.contains("zip") || mime.contains("compressed") { return "doc.zipper" }
        return "doc.fill"
    }
}
