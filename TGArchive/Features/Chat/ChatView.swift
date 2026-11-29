import QuickLook
import SwiftUI

/// A thread: newest at the bottom, day headers, older pages as you scroll up. Opened at an anchor (a search
/// hit) it starts there, pages newer messages as you scroll down, and offers a way to the newest.
struct ChatView: View {
    let session: Session
    let title: String?
    @Environment(SessionStore.self) private var store: SessionStore?
    @Environment(ChatAvailability.self) private var availability: ChatAvailability?
    @Environment(\.dismiss) private var dismiss
    /// Set on an iPad, where the chat sits beside the list and `dismiss` would not close it.
    @Environment(\.closeChat) private var closeChat
    @State private var model: ChatThreadModel
    /// The thread shows where it should: at the bottom, or at the anchor. Newer pages wait for it.
    @State private var settled = false
    /// The messages last seen on screen, so a change of width can bring them back.
    @State private var visibleIDs: [Int] = []
    /// The messages on screen right now, empty while the lazy stack draws none.
    @State private var onScreen: [Int] = []
    /// The thread's width. A resized iPad window rewraps every row, and the old offset can point past them.
    @State private var width: CGFloat = 0
    /// The message to bring back once a change of width settles.
    @State private var keptID: Int?
    /// The width the scroll view last started from.
    @State private var layoutWidth: CGFloat = 0
    /// The messages at least nine tenths on screen, so a placed message is known to be in view, not half under
    /// an edge.
    @State private var fullyOnScreen: [Int] = []
    /// The photo or video open in the viewer, and the file open in Quick Look. The thread holds them, outside
    /// the scroll view it swaps on a change of width, so turning the device never closes them.
    @State private var viewing: MediaTarget?
    @State private var previewURL: URL?
    /// Scrolls the thread. One-off requests, never a bound `ScrollPosition`: a position keeps its target and
    /// SwiftUI keeps moving the offset to it, and with rows whose estimated heights change near the top that
    /// never settled at some widths (the app hung while scrolling up). A position also ignores a second scroll
    /// to the message it already names.
    @State private var scroller: ScrollViewProxy?

    init(session: Session, ref: String, title: String?, topicID: Int? = nil, anchor: Int? = nil) {
        self.session = session
        self.title = title
        _model = State(initialValue: ChatThreadModel(client: session.client, ref: ref, topicID: topicID,
                                                     anchor: anchor))
    }

    private var context: ThreadContext {
        ThreadContext(ref: model.ref, noDownload: session.stored.noDownload)
    }

    var body: some View {
        ScrollViewReader { proxy in
            thread
                // Bottom only for the first offset. A bottom anchor for size changes makes the lazy stack loop
                // near the top, where rows of other heights keep changing its estimated size; an older page is
                // pinned to the message that was on top instead (`loadOlder`).
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .padScrollEdge()
                .onScrollTargetVisibilityChange(idType: Int.self) { ids in
                    onScreen = ids
                    if !ids.isEmpty { visibleIDs = ids }
                }
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.9) { ids in
                    fullyOnScreen = ids
                }
                .onAppear { scroller = proxy }
        }
        .environment(\.openMedia) { viewing = $0 }
        .environment(\.previewFile) { previewURL = $0 }
        .mediaViewer($viewing, canShare: !session.stored.noDownload)
        .quickLookPreview($previewURL)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            // Before the first page is placed there is nothing to keep, and the task below would never clear it.
            if settled && width > 0 && abs(newWidth - width) > 1 && keptID == nil {
                // The hit the thread opened at while it is on screen, otherwise the message in the middle.
                if let anchor = model.anchor, visibleIDs.isEmpty || visibleIDs.contains(anchor) {
                    keptID = anchor
                } else if !visibleIDs.isEmpty {
                    keptID = visibleIDs[visibleIDs.count / 2]
                }
            }
            width = newWidth
        }
        .task(id: width) {
            // Wait for the rows to finish rewrapping, then show the same messages again.
            guard settled, let kept = keptID else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            layoutWidth = width
            await place(kept)
            if Task.isCancelled { return }
            keptID = nil
        }
        .overlay { emptyState }
        .overlay(alignment: .bottomTrailing) { jumpButton }
        .errorBanner(model.error, retry: { Task { await model.retry() } })
        .navigationTitle(Text(verbatim: navigationTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.chat?.showsDeletedAccountMarker == true {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(verbatim: navigationTitle)
                            .font(.headline)
                            .lineLimit(1)
                        DeletedAccountMarker()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .task {
            model.sessionEnded = { [weak store] client in await store?.sessionEnded(client) }
            guard !model.loaded else { return }
            await model.open()
            // The first offset is set while the list is still empty, so place the first page explicitly.
            if let anchor = model.anchor, model.window.messages.contains(where: { $0.id == anchor }) {
                // The first page ends at the hit. With nothing under it the hit could only rest at the bottom
                // edge, under the Jump to Latest button, so the page after it comes first.
                await model.loadNewer()
                await place(anchor)
            } else {
                await pinNewest()
            }
            if Task.isCancelled { return }
            settled = model.loaded
        }
        .onChange(of: model.isUnavailable) { _, gone in
            if gone { availability?.chatWentAway() }
        }
        .alert(Text("chat.unavailable"), isPresented: .constant(model.isUnavailable)) {
            Button("chat.unavailable.ok") {
                if let closeChat { closeChat() } else { dismiss() }
            }
        }
    }

    /// The scroll view with the messages. A new one once a change of width settles: an old one keeps the lazy
    /// stack's stale estimate of the rows it has not drawn, and can rest on an empty stretch past the last row.
    private var thread: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if model.window.hasOlder {
                    pageSpinner
                        .task(id: model.window.messages.first?.id) { await loadOlder() }
                }
                ForEach(rows, id: \.message.id) { row in
                    MessageRow(message: row.message, context: context, showsDay: row.startsDay,
                               startsRun: row.startsRun, showsSenders: model.showsSenders, topicID: model.topicID,
                               isAnchor: row.message.id == model.anchor)
                }
                if model.window.hasNewer && settled {
                    pageSpinner
                        .task(id: model.window.messages.last?.id) { await loadNewer() }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .scrollTargetLayout()
            // On an iPad the bubbles keep to a centred column, so the two sides of a chat stay near each other.
            .frame(maxWidth: DeviceLayout.isPad ? ReadableWidth.thread : nil)
            .frame(maxWidth: .infinity)
        }
        .id(layoutWidth)
    }

    private var navigationTitle: String {
        title ?? model.chat?.displayTitle ?? ""
    }

    private struct Row {
        let message: Message
        let startsDay: Bool
        let startsRun: Bool
    }

    private var rows: [Row] {
        let window = model.window
        return window.messages.indices.map { index in
            Row(message: window.messages[index], startsDay: window.startsDay(at: index),
                startsRun: window.startsRun(at: index))
        }
    }

    private var pageSpinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }

    /// Centres a message. The lazy stack scrolls by its estimate of the rows it has not drawn and corrects the
    /// estimate as it draws them, so one scroll can leave the message at an edge or past it. Every pass scrolls
    /// with the rows the one before drew; after the first few, a message nine tenths on screen is placed.
    private func place(_ id: Int) async {
        for pass in 0..<8 {
            scroller?.scrollTo(id, anchor: .center)
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            if pass >= 3 && fullyOnScreen.contains(id) { return }
        }
    }

    /// Scrolls to the newest message. A new page's rows are not drawn yet, and a scroll to a row not drawn yet
    /// can do nothing, so it scrolls until the message shows, then once more for the rows measured on the way.
    private func pinNewest() async {
        guard let last = model.window.messages.last?.id else { return }
        for pass in 0..<8 {
            scroller?.scrollTo(last, anchor: .bottom)
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            if pass >= 1 && onScreen.contains(last) { return }
        }
    }

    /// Loads the page above and keeps the message that was on top where it was.
    private func loadOlder() async {
        // A new scroll view (after a change of width) asks while the old one's request still winds down; wait
        // for it, or the spinner would stay with no request behind it.
        while model.loading != nil {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        let top = model.window.messages.first?.id
        await model.loadOlder()
        if let top, model.window.messages.first?.id != top {
            // Once now, and once after the new rows are drawn above it.
            scroller?.scrollTo(top, anchor: .top)
            try? await Task.sleep(for: .milliseconds(100))
            scroller?.scrollTo(top, anchor: .top)
        }
    }

    /// Loads the page below, after any request a replaced scroll view left running.
    private func loadNewer() async {
        while model.loading != nil {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        await model.loadNewer()
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.loaded && model.error == nil && !model.isUnavailable {
            ProgressView()
        } else if model.loaded && model.window.messages.isEmpty {
            ContentUnavailableView("chat.empty", systemImage: "text.bubble")
        }
    }

    @ViewBuilder
    private var jumpButton: some View {
        if model.window.hasNewer && model.loaded {
            Button {
                Task {
                    await model.jumpToLatest()
                    await pinNewest()
                }
            } label: {
                Label("chat.jumpToLatest", systemImage: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding()
            .accessibilityIdentifier("chat.jumpToLatest")
        }
    }
}

/// Tells the chat list that a thread found its chat gone (a 404), so the list asks the server again.
@MainActor @Observable
final class ChatAvailability {
    /// Bumped each time a thread finds its chat gone.
    private(set) var generation = 0

    func chatWentAway() { generation += 1 }
}
