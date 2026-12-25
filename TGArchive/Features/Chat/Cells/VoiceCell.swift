import SwiftUI

/// A voice note or an audio file: a play button, the time over a progress bar, and the newest finished
/// transcript under it as text that folds open. It plays in place; when the device cannot play the file the
/// cell says so, and the transcript stays.
struct VoiceCell: View {
    let message: Message
    let media: MessageMedia
    let context: ThreadContext
    /// The time and the marks, on the cell's last line. Nil when the message's text carries them.
    let footer: MessageFooter?
    @Environment(SessionStore.self) private var store: SessionStore?
    @ScaledMetric(relativeTo: .body) private var buttonSize: CGFloat = 40
    @State private var playback = AudioPlayback()

    private var reason: MediaUnavailable? {
        MediaUnavailable.reason(for: media, noDownload: context.noDownload)
    }

    /// A note or a transcript under the player; the footer then goes under that.
    private var hasLinesBelow: Bool {
        reason != nil || playbackProblem != nil || TranscriptView.text(of: media) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: toggle) {
                    Group {
                        if playback.state == .loading {
                            ProgressView().tint(.onAccent)
                        } else {
                            Image(systemName: playback.state == .playing ? "pause.fill" : "play.fill")
                        }
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.onAccent)
                    .frame(width: buttonSize, height: buttonSize)
                    .background(reason == nil ? Color.accentColor : Color.bubbleMeta, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(reason != nil)
                .accessibilityLabel(Text(LocalizedStringKey(playback.isActive ? "chat.pause" : "chat.play")))
                VStack(alignment: .leading, spacing: 4) {
                    if media.type == .audio {
                        Text(verbatim: AudioTitle.make(media))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    ProgressView(value: playback.progress)
                        .tint(.accentColor)
                        .accessibilityHidden(true)
                    CellLastLine(footer: hasLinesBelow ? nil : footer) { length }
                }
            }
            // The whole row plays, as it says it does. The button keeps its own tap, and what is under the row its own.
            .contentShape(Rectangle())
            .onTapGesture { if reason == nil { toggle() } }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
            if let reason {
                MediaUnavailableLine(reason: reason)
            } else if let problem = playbackProblem {
                Label(problem, systemImage: "speaker.slash")
                    .font(.caption)
                    .foregroundStyle(Color.bubbleMeta)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TranscriptView(media: media)
            if hasLinesBelow, let footer {
                footer.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: MediaFrame.cardWidth, alignment: .leading)
        .onDisappear { playback.stop() }
    }

    private var length: some View {
        HStack(spacing: 6) {
            Image(systemName: media.type == .voice ? "mic.fill" : "music.note")
                .accessibilityHidden(true)
            if let time = playback.time(archived: media.duration) {
                Text(verbatim: time).monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(Color.bubbleMeta)
    }

    private func toggle() {
        guard let store, case let .ready(session) = store.phase else { return }
        playback.toggle(media.original(in: context.ref), client: session.client,
                        knownDuration: media.duration) { await store.sessionEnded(session.client) }
    }

    /// Why nothing plays: a device without a decoder for the file, or a file that did not load.
    private var playbackProblem: LocalizedStringKey? {
        switch playback.state {
        case .unsupported:
            media.type == .voice
                ? (TranscriptView.text(of: media) == nil ? "chat.voice.unsupported" : "chat.voice.unsupported.transcript")
                : "chat.audio.unsupported"
        case .failed: "media.failed"
        default: nil
        }
    }

    private var accessibilityText: Text {
        let kind = Text(LocalizedStringKey(media.type == .voice ? "preview.kind.voice" : "preview.kind.audio"))
        let name = media.type == .audio ? AudioTitle.make(media) : nil
        // What a tap does, at the end: the kind and the name tell the rows apart.
        let action = reason == nil ? String(localized: playback.isActive ? "chat.pause" : "chat.play") : nil
        let details = [name, playback.length(archived: media.duration), hasLinesBelow ? nil : footer?.accessibilityText, action]
        return details.compactMap(\.self).reduce(kind) { Text("\($0), \($1)") }
    }
}

/// An audio file's name without the archive's numeric prefix.
enum AudioTitle {
    static func make(_ media: MessageMedia) -> String {
        DocumentName.title(of: media)
    }
}

/// The newest finished transcript of a voice note or a round video, three lines folded, the rest on a tap.
struct TranscriptView: View {
    let media: MessageMedia
    var ground = Color.accentColor.opacity(0.1)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    /// About three lines in a cell; a shorter transcript shows whole at every text size, without the toggle.
    static let foldedLength = 120

    /// The newest `done` transcript with text; the server lists them newest first.
    static func text(of media: MessageMedia) -> String? {
        media.transcripts?.first { $0.status == "done" && $0.text?.nonBlank != nil }?.text?.nonBlank
    }

    var body: some View {
        if let text = Self.text(of: media) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: text)
                    .font(.callout)
                    .lineLimit(expanded || text.count <= Self.foldedLength ? nil : 3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if text.count > Self.foldedLength {
                    Button(LocalizedStringKey(expanded ? "chat.transcript.less" : "chat.transcript.more")) {
                        withAnimation(reduceMotion ? nil : .default) { expanded.toggle() }
                    }
                    .foregroundStyle(Color.insetAccent)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("chat.transcript"))
        }
    }
}
