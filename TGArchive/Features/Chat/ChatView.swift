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
    /// The messages last seen on screen, so a change of size can bring them back.
    @State private var visibleIDs: [Int] = []
    /// The messages on screen right now, empty while the lazy stack draws none.
    @State private var onScreen: [Int] = []
    @State private var layout = ThreadLayout()
    @State private var pin = OlderPagePin()
    /// The user has scrolled the thread. Until then a thread opened at a search hit keeps the hit through
    /// rotations, even when the rows seen mid-turn leave it out.
    @State private var userScrolled = false
    /// The photo or video open in the viewer, and the file open in Quick Look. The thread holds them, outside
    /// the scroll view it swaps on a change of size, so turning the device never closes them.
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
        let initialPlacementID = model.loaded ? layout.scrollViewID : nil
        ScrollViewReader { proxy in
            thread
                // Bottom only for the first offset. A bottom anchor for size changes makes the lazy stack loop
                // near the top, where rows of other heights keep changing its estimated size; `keepPlace` holds the
                // thread still when an older page comes in.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .padScrollEdge()
                .onScrollTargetVisibilityChange(idType: Int.self) { ids in
                    onScreen = ids
                    if !ids.isEmpty { visibleIDs = ids }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { userScrolled = true }
                    pin.isResting = phase == .idle
                }
                .onAppear { scroller = proxy }
                .frame(width: layout.laidOutSize?.width, height: layout.laidOutSize?.height)
                // The frozen inner frame must fit inside the size the containing pane proposes.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .environment(\.openMedia) { viewing = $0 }
        .environment(\.previewFile) { previewURL = $0 }
        .mediaViewer($viewing, canShare: !session.stored.noDownload)
        .quickLookPreview($previewURL)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            layout.measure(newSize, keeping: resizeTarget)
        }
        .task(id: layout.size) {
            await layout.settle(keeping: resizeTarget, place: place)
        }
        .background { Color.threadBackground.ignoresSafeArea() }
        .overlay { emptyState }
        .overlay(alignment: .bottomTrailing) { jumpButton }
        .errorBanner(model.error, retry: { Task { await model.retry() } })
        .navigationTitle(Text(verbatim: navigationTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                ChatHeader(title: navigationTitle, chat: model.chat, ref: model.ref,
                           isTopic: model.topicID != nil)
            }
        }
        // A pushed chat takes the whole screen. On an iPad the tabs sit at the top, beside nothing they cover.
        .toolbar(DeviceLayout.isPad ? .automatic : .hidden, for: .tabBar)
        .task {
            model.sessionEnded = { [weak store] client in await store?.sessionEnded(client) }
            if !model.loaded { await model.open() }
        }
        .task(id: initialPlacementID) {
            // If the keyboard changes the pane size as the detail opens, the replacement scroll view
            // needs its own initial placement. The task also restarts when a thread reappears.
            guard !settled, let initialPlacementID, !Task.isCancelled else { return }
            // The first offset is set while the list is still empty, so place the first page explicitly.
            if let anchor = model.anchor, model.window.messages.contains(where: { $0.id == anchor }) {
                // The first page ends at the hit. With nothing under it the hit could only rest at the bottom
                // edge, under the Jump to Latest button, so the page after it comes first.
                if model.window.messages.last?.id == anchor { await loadNewer() }
                if Task.isCancelled { return }
                await place(anchor)
            } else {
                await pinNewest()
            }
            guard !Task.isCancelled, layout.scrollViewID == initialPlacementID else { return }
            settled = true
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

    /// The scroll view with the messages. A new one once a change of size settles: an old one keeps the lazy
    /// stack's stale estimate of the rows it has not drawn, and can rest on an empty stretch past the last row.
    private var thread: some View {
        let rows = model.window.rows(noDownload: context.noDownload)
        // Not the first row: a page above it can take its day header, or give its album more photos.
        let pinnedID = rows.dropFirst().first?.id ?? rows.first?.id
        return ScrollView {
            LazyVStack(spacing: 0) {
                if model.window.hasOlder {
                    pageSpinner
                        .task(id: model.window.messages.first?.id) { await loadOlder() }
                } else if !rows.isEmpty {
                    startLine
                }
                ForEach(rows) { row in
                    MessageRow(row: row, context: context, showsSenders: model.showsSenders, topicID: model.topicID,
                               anchor: model.anchor)
                        .onGeometryChange(for: OlderPagePin.Row?.self) { geometry in
                            row.id == pinnedID ? OlderPagePin.Row(id: row.id, in: geometry) : nil
                        } action: { place in
                            if let place { pin.row = place }
                        }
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
        .id(layout.scrollViewID)
        .onChange(of: model.window.messages.first?.id) { keepPlace() }
        // The scroll view that was in motion is gone.
        .onChange(of: layout.scrollViewID) { pin.isResting = true }
    }

    private var resizeTarget: Int? {
        // Before the first page is placed there is nothing to keep. Keep a search hit until the user scrolls
        // away from it, then keep the middle visible message.
        guard settled else { return nil }
        if let anchor = model.anchor, let row = rowID(of: anchor),
           !userScrolled || visibleIDs.isEmpty || visibleIDs.contains(row) {
            return anchor
        }
        return visibleIDs.isEmpty ? nil : visibleIDs[visibleIDs.count / 2]
    }

    private var navigationTitle: String {
        title ?? model.chat?.displayTitle ?? ""
    }

    /// The row that shows a message: its own, or its album's. A page loaded above can give an album an earlier
    /// first message, so every scroll asks again.
    private func rowID(of messageID: Int) -> Int? {
        model.window.rowID(of: messageID, noDownload: context.noDownload)
    }

    /// Nothing older: the chat, or the topic, starts here.
    private var startLine: some View {
        Text(LocalizedStringKey(model.topicID == nil ? "chat.start" : "chat.start.topic"))
            .font(.footnote)
            .foregroundStyle(Color.bubbleMeta)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .accessibilityIdentifier("chat.start")
    }

    private var pageSpinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }

    /// Centres a message. The lazy stack scrolls by its estimate of the rows it has not drawn and corrects the
    /// estimate as it draws them, so one scroll can leave the message at an edge or past it. Every pass scrolls
    /// with the rows the one before drew. All passes run: a message already on screen can still sit low. A part of
    /// an album exists only once its row is drawn, so the first pass goes to the row. A caption goes below the
    /// middle, so its photos show above it.
    private func place(_ id: Int) async {
        for pass in 0..<8 {
            if pass > 0, let part = model.window.albumPart(of: id, noDownload: context.noDownload) {
                scroller?.scrollTo(part, anchor: part == .caption(id) ? UnitPoint(x: 0.5, y: 0.75) : .center)
            } else {
                scroller?.scrollTo(rowID(of: id) ?? id, anchor: .center)
            }
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
    }

    /// Scrolls to the newest message. A new page's rows are not drawn yet, and a scroll to a row not drawn yet
    /// can do nothing, so it scrolls until the message shows, then once more for the rows measured on the way.
    private func pinNewest() async {
        guard let last = model.window.messages.last.flatMap({ rowID(of: $0.id) }) else { return }
        for pass in 0..<8 {
            scroller?.scrollTo(last, anchor: .bottom)
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            if pass >= 1 && onScreen.contains(last) { return }
        }
    }

    /// Loads the page above. `keepPlace` puts the thread back where it was once the page is in.
    private func loadOlder() async {
        // A new scroll view (after a change of size) asks while the old one's request still winds down; wait
        // for it, or the spinner would stay with no request behind it. The spinner can also show for a moment
        // while the last page finds its place, and must not ask for another.
        while model.loading != nil || pin.held != nil {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        let first = model.window.messages.first?.id
        await model.loadOlder {
            // A scroll in motion ignores `scrollTo`, so the page waits for it to rest.
            while !pin.isResting && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            if !Task.isCancelled { pin.held = pin.row }
        }
        // A page with nothing new moves nothing.
        if model.window.messages.first?.id == first { pin.held = nil }
    }

    /// Puts the row the pin holds back where it was, in the same update that adds the page, so the thread never
    /// shows the page's own top. The rows drawn on the way correct the lazy stack's estimates, so it scrolls again
    /// for them. Not in the spinner's task: the page takes the spinner off the screen, which cancels it.
    private func keepPlace() {
        guard let row = pin.held else { return }
        scroller?.scrollTo(row.id, anchor: row.anchor)
        Task {
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(30))
                guard pin.isResting else { break }
                scroller?.scrollTo(row.id, anchor: row.anchor)
            }
            pin.held = nil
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

/// What puts the thread back where it was when a page comes in above it.
@MainActor
final class OlderPagePin {
    /// A row near the top of the thread, and the anchor that scrolls it to where it is now.
    struct Row: Equatable, Sendable {
        let id: Int
        let anchor: UnitPoint

        init(id: Int, in geometry: GeometryProxy) {
            self.id = id
            let view = geometry.bounds(of: .scrollView(axis: .vertical)) ?? .zero
            let free = view.height - geometry.size.height
            // `scrollTo` puts the row's `y` share of its height at the same share of the view's height.
            anchor = UnitPoint(x: 0.5, y: abs(free) < 1 ? 0 : -view.minY / free)
        }
    }

    /// No finger on the thread, and no scroll running on.
    var isResting = true
    var row: Row?
    /// The row to put back, from just before a page is added until it is in place.
    var held: Row?
}

/// Freezes the scroll view at its last layout size while the pane changes size. Resizing the lazy stack
/// during rotation can freeze the app as its prefetching starts one layout pass after another.
@MainActor @Observable
final class ThreadLayout {
    private(set) var size: CGSize = .zero
    private(set) var laidOutSize: CGSize?
    private(set) var scrollViewID = 0
    private(set) var keptID: Int?
    @ObservationIgnored private var needsPlacement = false

    func measure(_ newSize: CGSize, keeping target: @autoclosure () -> Int?) {
        if laidOutSize == nil { laidOutSize = newSize }
        // The same tolerance as `settle`: a size within a point of the laid-out one keeps the scroll view, so it
        // must not place a message saved before the resize. A placement a rebuild started still finishes.
        if let laidOutSize, !newSize.differs(from: laidOutSize), !needsPlacement {
            keptID = nil
        } else if size != .zero, newSize.differs(from: size), keptID == nil {
            keptID = target()
        }
        size = newSize
    }

    func settle(keeping target: @autoclosure () -> Int? = nil, place: (Int) async -> Void) async {
        guard let laidOutSize, !Task.isCancelled else { return }
        if size.differs(from: laidOutSize) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, size.differs(from: laidOutSize) else { return }
            // Initial placement may have finished while this size was settling.
            if keptID == nil { keptID = target() }
            self.laidOutSize = size
            scrollViewID += 1
            needsPlacement = keptID != nil
        }
        // A fractional resize can cancel placement without requiring another scroll view.
        guard let keptID else { return }
        await place(keptID)
        if !Task.isCancelled {
            self.keptID = nil
            needsPlacement = false
        }
    }
}

private extension CGSize {
    /// More than a point apart in either direction.
    func differs(from other: CGSize) -> Bool {
        abs(width - other.width) > 1 || abs(height - other.height) > 1
    }
}
