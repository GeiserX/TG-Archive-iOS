import SwiftUI

/// An image from the archive server, in place of `AsyncImage`, which cannot send the session cookie.
///
/// It loads in `.task(id:)`, so a cell scrolled away cancels its download, and it asks the session's
/// `MediaLoader`, which revalidates with the server on every load. The placeholder gets the failure, nil
/// while loading, so a cell can show the downloads-off or missing tile. A picture that was shown stays when the server
/// is slow or fails; one that the server refuses goes, an avatar in every view that shows it (`ShownAvatars`).
struct RemoteImage<Content: View, Placeholder: View>: View {
    let endpoint: Endpoint
    /// The long side, in pixels, to decode to.
    let maxPixelSize: Int
    /// The most bytes a file in a thread may take. With it, Low Data Mode loads nothing.
    var limit: Int?
    private let content: (Image) -> Content
    private let placeholder: (MediaFailure?) -> Placeholder

    @Environment(SessionStore.self) private var store: SessionStore?
    @State private var loaded: (endpoint: Endpoint, image: UIImage, refusals: Int)?
    @State private var failure: MediaFailure?

    init(endpoint: Endpoint, maxPixelSize: Int = 1200, limit: Int? = nil,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping (MediaFailure?) -> Placeholder) {
        self.endpoint = endpoint
        self.limit = limit
        self.maxPixelSize = maxPixelSize
        self.content = content
        self.placeholder = placeholder
    }

    init(endpoint: Endpoint, maxPixelSize: Int = 1200,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.init(endpoint: endpoint, maxPixelSize: maxPixelSize, content: content) { _ in placeholder() }
    }

    var body: some View {
        let turns = loader?.avatars.turns(of: endpoint) ?? .init()
        let current = loaded.flatMap { $0.endpoint == endpoint && $0.refusals == turns.refusals ? $0.image : nil }
        let image = current ?? loader?.shownAvatar(endpoint)
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder(failure)
            }
        }
        .reportsPicture(isDrawn: image != nil)
        .task(id: Load(id: endpoint, maxPixelSize: maxPixelSize, returns: turns.returns)) {
            failure = nil
            guard let loader else { return }
            // From before the request: a refusal that comes meanwhile also covers this picture.
            let refusals = loader.avatars.turns(of: endpoint).refusals
            do {
                let image = try await loader.image(for: endpoint, maxPixelSize: maxPixelSize, limit: limit)
                // Cancelled for a replaced file, it can still end after the new one's load.
                guard !Task.isCancelled else { return }
                loaded = (endpoint, image, refusals)
            } catch {
                let mapped = error as? MediaFailure ?? .failed(APIError.from(transport: error))
                guard !mapped.isCancellation, !Task.isCancelled else { return }
                if !mapped.isPassing { loaded = nil }
                failure = mapped
            }
        }
    }

    private var loader: MediaLoader? {
        guard let store, case let .ready(session) = store.phase else { return nil }
        return MediaLoader.current(for: session, in: store)
    }
}

/// What a view loads. A tile that grows, when an older page adds photos to its album, needs more pixels and loads
/// again; the picture it has stays until then.
private struct Load<ID: Equatable>: Equatable {
    let id: ID
    let maxPixelSize: Int
    /// An avatar that the server gives again loads again everywhere.
    var returns = 0
}

/// Whether a picture's place holds words instead (`MediaStatusTile`), so the time goes under it, not on them.
struct ShowsStatusWords: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// A photo in a thread: its thumbnail at once, then the original at the cell's own pixel size
/// (`MediaLoader.photo`). A cell scrolled away cancels both.
struct PhotoImage: View {
    let ref: String
    let media: MessageMedia
    /// The long side the filled cell needs, in pixels.
    let maxPixelSize: Int

    @Environment(SessionStore.self) private var store: SessionStore?
    @State private var loaded: (key: String, image: UIImage)?
    @State private var failure: MediaFailure?
    /// The thumbnail and, where the cell needs it, the original.
    @State private var isComplete = false

    /// With the version: an edit can put another file under the same key, and the old picture must go.
    private var id: String { "\(ref)/\(media.key)/\(media.version ?? "")" }

    var body: some View {
        Group {
            if let loaded, loaded.key == id {
                Image(uiImage: loaded.image).resizable().scaledToFill()
            } else {
                MediaStatusTile(failure: failure)
                    .preference(key: ShowsStatusWords.self, value: failure != nil)
            }
        }
        .reportsPicture(isDrawn: loaded?.key == id && isComplete)
        .task(id: Load(id: id, maxPixelSize: maxPixelSize)) {
            failure = nil
            isComplete = false
            guard let store, case let .ready(session) = store.phase else { return }
            do {
                try await MediaLoader.current(for: session, in: store)
                    .photo(ref: ref, key: media.key, version: media.version, maxPixelSize: maxPixelSize,
                           originalPixelSize: MediaFrame.longSide(media), originalBytes: media.fileSize) { image in
                        // A row that comes back on screen loads again; its thumbnail must not replace the sharper picture.
                        let sharper = loaded.map { $0.key == id && $0.image.longSide > image.longSide } ?? false
                        if !Task.isCancelled, !sharper { loaded = (id, image) }
                    }
                isComplete = !Task.isCancelled
            } catch {
                let mapped = error as? MediaFailure ?? .failed(APIError.from(transport: error))
                guard !mapped.isCancellation, !Task.isCancelled else { return }
                loaded = nil
                failure = mapped
            }
        }
    }
}

/// The tile for an image that did not load: downloads off for this login, no file, or no connection.
struct MediaStatusTile: View {
    let failure: MediaFailure?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let failure {
                VStack(spacing: 6) {
                    Image(systemName: symbol(for: failure))
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text(label(for: failure))
                        .font(.caption)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .padding(8)
            } else {
                ProgressView()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(for failure: MediaFailure) -> String {
        switch failure {
        case .downloadsOff: "arrow.down.circle.dotted"
        case .missing, .undecodable: "photo"
        case .heldBack: "arrow.down.circle"
        case .sessionEnded, .failed: "exclamationmark.triangle"
        }
    }

    private func label(for failure: MediaFailure) -> LocalizedStringKey {
        switch failure {
        case .downloadsOff: "media.downloadsOff"
        case .missing, .undecodable: "media.missing"
        case .heldBack: "media.heldBack"
        case .sessionEnded, .failed: "media.failed"
        }
    }
}
