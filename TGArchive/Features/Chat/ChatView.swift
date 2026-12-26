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
    @Environment(\.knownChats) private var knownChats
    /// Set on an iPad, where the chat sits beside the list and `dismiss` would not close it.
    @Environment(\.closeChat) private var closeChat
    @State private var model: ChatThreadModel
    /// The thread stands where it should: at the bottom, or at the anchor. Until then the reader sees the loading state,
    /// and every other page waits.
    @State private var settled = false
    /// Counts the scrolls of the first placement. Each count makes SwiftUI lay the thread out again and report it.
    @State private var placement = 0
    /// When the reader sees the thread at the latest, from the moment its first page is in.
    @State private var opensBy: OpeningLimit?
    /// The page after a search hit, from its request until its answer. The thread can open before it comes.
    @State private var following: Task<Void, Never>?
    /// The messages last seen on screen, so a change of size can bring them back.
    @State private var visibleIDs: [Int] = []
    /// The messages on screen right now, empty while the lazy stack draws none.
    @State private var onScreen: [Int] = []
    @State private var layout = ThreadLayout()
    @State private var pin = OlderPagePin()
    /// The way to the newest message, from the tap until the thread is there. Nothing else scrolls the thread meanwhile.
    @State private var jump: Task<Void, Never>?
    /// The thread cannot scroll up any further.
    @State private var isAtTop = false
    /// The newest message is more than a screen below.
    @State private var isFarFromEnd = false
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
                // A tap on the status bar scrolls without a phase, so the offset tells too.
                .onScrollGeometryChange(for: OlderPagePin.Look.self) { [placement] geometry in
                    OlderPagePin.Look(placement: placement, geometry)
                } action: { old, new in
                    pin.look = new
                    if new.offset != old.offset { pin.moved() }
                }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y <= 1 - $0.contentInsets.top } action: { _, isAtTop in
                    self.isAtTop = isAtTop
                }
                .onScrollGeometryChange(for: Bool.self) {
                    $0.contentSize.height - $0.visibleRect.maxY > $0.containerSize.height
                } action: { _, isFar in
                    isFarFromEnd = isFar
                }
                // The size of the gap, so that the first page reports it even when it stays a gap.
                .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.bounds.height - $0.contentSize.height) } action: { _, gap in
                    pin.isThreadShort = gap > 0
                }
                .task(id: OlderAsk(edge: olderEdge, isHeldBack: model.error != nil, isAtTop: isAtTop && settled)) { await loadOlderAtTop() }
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
        .errorBannerOverThread(shownError, notice: settled && model.missedAnchor ? String(localized: "chat.hit.gone") : nil,
                               closeNotice: { model.forgetMissedAnchor() }, retry: retry)
        .navigationTitle(Text(verbatim: navigationTitle))
        .navigationBarTitleDisplayMode(.inline)
        // Solid: words that went under the system's glass showed as a blurred ghost behind the title.
        .toolbarBackground(Color.threadBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                ChatHeader(title: navigationTitle, chat: chat, ref: model.ref,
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
            let opensBy = opensBy ?? OpeningLimit(time: .now + Self.opensWithin, placement: placement + 16)
            self.opensBy = opensBy
            // The first offset goes by the heights that the lazy stack guesses, so place the first page explicitly.
            if let anchor = model.anchor, model.window.messages.contains(where: { $0.id == anchor }) {
                // The first page ends at the hit. With nothing under it the hit could only rest at the bottom
                // edge, under the Jump to Latest button, so the page after it comes first, if it comes soon.
                if model.window.messages.last?.id == anchor { await waitForFollowing(until: opensBy.time - Self.placesWithin) }
                if Task.isCancelled { return }
                await placeUnseen(anchor, at: share(of: anchor), until: opensBy) { scroll(to: anchor, pass: $0) }
            } else if let newest = model.window.messages.last?.id {
                await placeUnseen(newest, at: 1, until: opensBy) { _ in scroller?.scrollTo(rowID(of: newest) ?? newest, anchor: .bottom) }
            }
            guard !Task.isCancelled, layout.scrollViewID == initialPlacementID else { return }
            settled = true
        }
        // A chat left behind, or covered by another tab, goes nowhere. The way to the newest message is there again when
        // the chat comes back.
        .onDisappear {
            jump?.cancel()
            jump = nil
            following?.cancel()
            following = nil
            // Coming back to a thread that has not opened starts the time again.
            opensBy = nil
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
        let measured = Set(topRows(rows) + [pin.held?.message].compactMap(\.self))
        // Around a search hit a page can put messages anywhere, so any row on screen may have to hold the place. The first
        // placement goes by its row.
        let measuresAll = !settled || model.anchor != nil && (model.window.hasOlder || model.window.hasNewer)
        let layoutID = layout.scrollViewID
        return ScrollView {
            LazyVStack(spacing: 0) {
                if model.window.hasOlder {
                    topEdge { pageSpinner }
                        .task(id: OlderAsk(edge: olderEdge, isHeldBack: model.error != nil)) { await loadOlder() }
                } else if !rows.isEmpty {
                    topEdge { startLine }
                }
                ForEach(rows) { row in
                    MessageRow(row: row, context: context, showsSenders: model.showsSenders, topicID: model.topicID,
                               anchor: model.anchor, endRoom: ReadableWidth.threadSide - 8 - sideMargin)
                        .onGeometryChange(for: OlderPagePin.Row?.self) { geometry in
                            let place = OlderPagePin.Row(message: row.last.id, in: geometry)
                            return measuresAll || place.isTall || measured.contains(row.last.id) ? place : nil
                        } action: { place in
                            pin.measure(row.last.id, at: place, layout: layoutID)
                        }
                        // The lazy stack let go of it, so where it was says nothing any more.
                        .onDisappear { pin.measure(row.last.id, at: nil, layout: layoutID) }
                }
                // There from the start: coming in only once the thread shows, it could move a hit that stands on it.
                if model.window.hasNewer {
                    pageSpinner
                        // By the highest id, which every page raises. The last message can stay the last.
                        .task(id: SettledCursor(cursor: model.window.newerCursor, settled: settled)) {
                            if settled { await loadNewer() }
                        }
                } else if model.anchor != nil {
                    // The room of the spinner stays. Without it a hit at the bottom edge would move down by its height.
                    Color.clear.frame(height: Self.edgeHeight)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .scrollTargetLayout()
            // On an iPad the bubbles keep to a centred column, so the two sides of a chat stay near each other.
            .frame(maxWidth: DeviceLayout.isPad ? ReadableWidth.thread : nil)
            .padding(.horizontal, sideMargin)
            .frame(maxWidth: .infinity)
            .id(ThreadContentID())
        }
        // Also a new one with the first page: the first offset of an empty one is its top, far from where a thread opens.
        .id(ScrollViewIdentity(layout: layout.scrollViewID, isLoaded: model.loaded))
        .opacity(settled ? 1 : 0)
        .allowsHitTesting(settled)
        .accessibilityHidden(!settled)
        .onChange(of: Extent(edge: olderEdge, count: model.window.messages.count)) { keepPlace() }
        // The scroll view that was in motion is gone.
        .onChange(of: layout.scrollViewID) { pin.isResting = true }
    }

    /// The iPad's margin beside the bubbles. An iPhone has none, so there our own messages end before the jump button.
    private var sideMargin: CGFloat {
        DeviceLayout.isPad ? ReadableWidth.threadMargin(container: layout.laidOutSize?.width ?? 0) : 0
    }

    /// In place of a message for a thread that rests at its newest one, where a chat opens: it stays there. In the middle
    /// of a tall newest message, the message itself is kept as any other.
    private static let newest = Int.max
    private var restsAtNewest: Bool { !model.window.hasNewer && pin.look.isAtNewest }

    private var resizeTarget: Int? {
        // Before the first page is placed there is nothing to keep. Keep a search hit until the user scrolls
        // away from it, then keep the middle visible message.
        guard settled else { return nil }
        let tall = pin.tallMessageInTheMiddle
        if let anchor = model.anchor, let row = rowID(of: anchor),
           !userScrolled || tall == nil && (visibleIDs.isEmpty || visibleIDs.contains(row)) {
            return anchor == model.window.messages.last?.id && restsAtNewest ? Self.newest : anchor
        }
        // The visible rows can still be those of the lazy stack's first guess then, and SwiftUI reports no others before a
        // scroll.
        if restsAtNewest { return Self.newest }
        if let tall { return tall }
        return visibleIDs.isEmpty ? nil : visibleIDs[visibleIDs.count / 2]
    }

    /// The error in the banner. One that comes while the first page is being placed waits for that, so that Retry always
    /// has a place to keep.
    private var shownError: APIError? { settled || !model.loaded ? model.error : nil }

    private var chat: Chat? { model.chat ?? knownChats?[model.ref] }

    private var navigationTitle: String {
        title ?? chat?.displayTitle ?? ""
    }

    /// The row that shows a message: its own, or its album's. A page loaded above can give an album an earlier
    /// first message, so every scroll asks again.
    private func rowID(of messageID: Int) -> Int? {
        model.window.rowID(of: messageID, noDownload: context.noDownload)
    }

    /// How far the pages above have come, and whether more can come. Not by the first message: an imported one can stay
    /// the first while pages go in under it.
    private var olderEdge: OlderEdge {
        OlderEdge(cursor: model.window.olderCursor, hasOlder: model.window.hasOlder)
    }

    /// The rows that can hold the thread's place while a page comes in, best first, each by its last message: for a page
    /// above the top rows, and for one that can go anywhere the rows on screen, from the middle out.
    private func pinCandidates(forPageAbove: Bool) -> [Int] {
        let rows = model.window.rows(noDownload: context.noDownload)
        let shown = rows.filter { onScreen.contains($0.id) }.map(\.last.id)
        let fromTheMiddle = shown.indices.sorted { abs($0 - shown.count / 2) < abs($1 - shown.count / 2) }.map { shown[$0] }
        return forPageAbove ? topRows(rows) + fromTheMiddle : fromTheMiddle + topRows(rows)
    }

    /// The row of the search hit, by its last message, until the user scrolls.
    private var hitRow: Int? {
        guard !userScrolled, let anchor = model.anchor else { return nil }
        return model.window.rows(noDownload: context.noDownload).first { $0.contains(anchor) }?.last.id
    }

    /// The first two rows under the place where a page above goes in. The second comes first: a page above the first one
    /// can take its day header, or give its album more photos.
    private func topRows(_ rows: [ThreadRow]) -> [Int] {
        guard let oldest = model.window.oldest else { return [] }
        return rows.drop { !$0.contains(oldest.id) }.prefix(2).reversed().map(\.last.id)
    }

    /// What stands above the first message, with room for the error banner.
    private func topEdge(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            ErrorBannerRoom()
            content()
        }
    }

    /// Nothing older: the chat, or the topic, starts here. As high as the spinner it replaces, unless its text
    /// needs more.
    private var startLine: some View {
        Text(LocalizedStringKey(model.topicID == nil ? "chat.start" : "chat.start.topic"))
            .font(.footnote)
            .foregroundStyle(Color.bubbleMeta)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: Self.edgeHeight)
            .accessibilityIdentifier("chat.start")
    }

    private var pageSpinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: Self.edgeHeight)
    }

    private static let edgeHeight: CGFloat = 44

    /// Centres a message. The lazy stack scrolls by its estimate of the rows it has not drawn and corrects the
    /// estimate as it draws them, so one scroll can leave the message at an edge or past it. Every pass scrolls
    /// with the rows the one before drew. All passes run: a message already on screen can still sit low. A part of
    /// an album exists only once its row is drawn, so the first pass goes to the row. A caption goes below the
    /// middle, so its photos show above it.
    private func place(_ id: Int) async {
        for pass in 0..<8 where jump == nil {
            // The middle is out of the newest message's reach, and asking for it can leave a gap under it.
            if id == Self.newest {
                if let last = model.window.messages.last?.id { scroller?.scrollTo(rowID(of: last) ?? last, anchor: .bottom) }
            } else {
                scroll(to: id, pass: pass)
            }
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
        }
    }

    private func scroll(to id: Int, pass: Int) {
        if pass > 0, let part = model.window.albumPart(of: id, noDownload: context.noDownload) {
            scroller?.scrollTo(part, anchor: UnitPoint(x: 0.5, y: share(of: id)))
        } else {
            scroller?.scrollTo(rowID(of: id) ?? id, anchor: .center)
        }
    }

    /// How far down the screen a message goes.
    private func share(of id: Int) -> CGFloat {
        model.window.albumPart(of: id, noDownload: context.noDownload) == .caption(id) ? 0.75 : 0.5
    }

    /// The longest that the loading state stays once the first page is in, and how much of that is for the placement. A
    /// search hit can wait the rest of it for the page after it.
    private static let opensWithin = Duration.seconds(2)
    private static let placesWithin = Duration.seconds(1)

    /// Asks for the page after a search hit, and waits for it until `end`. The request goes on after that, and its page
    /// comes in under a hit that stays where the reader sees it.
    private func waitForFollowing(until end: ContinuousClock.Instant) async {
        if following == nil {
            following = Task {
                await loadNewer()
                // One called off has left its place to the next.
                if !Task.isCancelled { following = nil }
            }
        }
        while following != nil, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// The first placement, before the reader sees the thread. It scrolls until the row shows and rests, mostly within half
    /// a second. If that never comes it stops at the limit of this opening, but not before the third scroll of a new scroll
    /// view or with a new page. A thread that nobody sees is laid out again only for a new `placement`. SwiftUI leaves out
    /// some of the reports, and a scroll can take effect some reports late. So the row rests once new reports have it at the
    /// same place for a tenth of a second, and a report that does not come says nothing.
    ///
    /// A thread at its end cannot take a row further up, nor one at its top further down. SwiftUI answers such a scroll by
    /// going past that end by the height of the bar there, and the next page then moved the hit back. So the scroll goes to
    /// the end itself. Without any, the thread would keep to its bottom, as its first offset does.
    private func placeUnseen(_ message: Int, at share: CGFloat, until limit: OpeningLimit, scroll: (Int) -> Void) async {
        var count = model.window.messages.count
        var last: (place: OlderPagePin.Row, since: ContinuousClock.Instant)?
        // A report from before this placement can be about a thread without its messages, and one from before a new page about
        // an end that is none any more. So before the first scroll, and the first after a page, it only asks for a new one.
        var (pass, still, heard) = (-1, 0, placement)
        var start = placement
        while pass < 3 || placement < limit.placement || ContinuousClock.now < limit.time {
            let row = model.window.rows(noDownload: context.noDownload).first { $0.contains(message) }?.last.id
            let isAlbum = model.window.albumPart(of: message, noDownload: context.noDownload) != nil
            placement += 1
            if let row, pin.look.placement > start, let limit = pin.limit(for: row, at: share, anyPart: isAlbum) {
                scroller?.scrollTo(ThreadContentID(), anchor: limit)
            } else if pass >= 0 {
                scroll(pass)
            }
            pass += 1
            let answer = ContinuousClock.now + .milliseconds(30)
            while pin.look.placement != placement, ContinuousClock.now < answer {
                try? await Task.sleep(for: .milliseconds(5))
                if Task.isCancelled { return }
            }
            guard model.window.messages.count == count else {
                count = model.window.messages.count
                last = nil
                (pass, start) = (-1, placement)
                continue
            }
            guard pin.look.placement > heard, let place = row.flatMap(pin.row) else { continue }
            heard = pin.look.placement
            guard let last, place.isWhere(last.place) else {
                last = (place, .now)
                still = 0
                continue
            }
            still += 1
            if still > 2, ContinuousClock.now - last.since > .milliseconds(100), place.isOnScreen, !layout.isChanging { return }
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

    /// Repeats the load that failed. A page above comes only through its spinner, which keeps the thread's place and
    /// asks again once the error is gone: at once when it is on screen, else when the user scrolls up to it.
    private func retry() async {
        if model.olderFailed {
            model.forgetError()
        } else if model.jumpFailed {
            jumpToLatest()
            await jump?.value
        } else {
            let failed = model.failed
            await loadNewer { ready in
                // A jump that failed during the wait has an error, and a Retry, of its own.
                guard model.failed == failed else { return }
                await model.retry(when: ready)
            }
        }
    }

    /// Goes to the newest message, whatever is on its way: a page of the thread it leaves is called off, and one above
    /// the newest messages waits. When the newest page does not come, the thread stays where it is, under the error.
    private func jumpToLatest() {
        jump?.cancel()
        pin.held = nil
        jump = Task {
            if model.window.hasNewer { await model.jumpToLatest() }
            if !Task.isCancelled, !model.window.hasNewer {
                // The way back to a search hit ends here: a turn of the device keeps the end.
                userScrolled = true
                model.forgetMissedAnchor()
                await pinNewest()
            }
            // A second tap has put its own here.
            if !Task.isCancelled { jump = nil }
        }
    }

    /// Loads the page above. `keepPlace` puts the thread back where it was once the page is in.
    private func loadOlder() async {
        // A new scroll view (after a change of size) asks while the old one's request still winds down; wait
        // for it, or the spinner would stay with no request behind it. The spinner can also show for a moment
        // while the last page finds its place, and must not ask for another.
        while model.loading != nil || pin.held != nil || !settled || newerGoesFirst {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        let edge = olderEdge
        await model.loadOlder { await holdPlace(forPageAbove: true) }
        // A page with nothing new moves nothing.
        if olderEdge == edge { pin.held = nil }
    }

    /// A search hit that opens a thread shorter than the screen has too little under it: with a page above, the thread
    /// could not scroll far enough to leave the hit where it is. The page of newer ids fills the space under it first.
    private var newerGoesFirst: Bool {
        model.window.hasNewer && model.error == nil && pin.isThreadShort
    }

    /// A scroll in motion ignores `scrollTo`, so the page waits for it to rest, and for a jump to end.
    private func holdPlace(forPageAbove: Bool) async {
        while !pin.isStill || jump != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
        if !Task.isCancelled { pin.hold(pinCandidates(forPageAbove: forPageAbove), hit: hitRow) }
    }

    /// Above a message much taller than the others the lazy stack can place the spinner out of reach, where it is
    /// never drawn and never asks. So the top asks too, when nothing else has by then.
    private func loadOlderAtTop() async {
        guard isAtTop, settled else { return }
        while following != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, model.loading == nil, pin.held == nil else { return }
        await loadOlder()
    }

    /// Puts the row the pin holds back where it was, in the same update that adds the page, so the thread never
    /// shows the page's own top. The rows drawn on the way correct the lazy stack's estimates, so it scrolls again
    /// for them. Not in the spinner's task: the page takes the spinner off the screen, which cancels it.
    private func keepPlace() {
        guard let row = pin.held else { return }
        putBack(row)
        Task {
            for pass in 0..<10 {
                try? await Task.sleep(for: .milliseconds(30))
                // A jump lets go of the row, and then this must not scroll back to it.
                guard pin.held == row, pin.isResting, pass < 3 || !pin.isBack(row) else { break }
                putBack(row)
            }
            if pin.held == row { pin.held = nil }
        }
    }

    /// Its bottom goes back to where it was: a first row changes above that, when it loses its day header or its
    /// album grows.
    private func putBack(_ row: OlderPagePin.Row) {
        guard let id = rowID(of: row.message) else { return }
        var atOnce = Transaction(animation: nil)
        atOnce.disablesAnimations = true
        withTransaction(atOnce) {
            scroller?.scrollTo(id, anchor: row.anchor(height: pin.height(of: row.message) ?? row.height))
        }
    }

    /// Loads the page below, after any request a replaced scroll view left running. Some of it can belong above what is
    /// on screen (`MessageWindow.takesAmong`), and then the thread keeps its place as for a page above.
    private func loadNewer() async {
        await loadNewer { await model.loadNewer(when: $0) }
    }

    /// The same for a first try and for Retry, which load through different doors of the model.
    private func loadNewer(through load: (@escaping @MainActor () async -> Void) async -> Void) async {
        while model.loading != nil || pin.held != nil {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        let count = model.window.messages.count
        // Before the first placement nothing has a place to keep.
        await load { if settled { await holdPlace(forPageAbove: false) } }
        if model.window.messages.count == count { pin.held = nil }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.loaded && model.window.messages.isEmpty {
            ContentUnavailableView("chat.empty", systemImage: "text.bubble")
        } else if model.loaded ? !settled : model.error == nil && !model.isUnavailable {
            ProgressView()
        }
    }

    /// While newer messages are not loaded, and wherever the newest is more than a screen away. It stands
    /// at the side that the bubbles leave free.
    @ViewBuilder
    private var jumpButton: some View {
        if settled && (model.window.hasNewer || isFarFromEnd) {
            Button {
                jumpToLatest()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Color.incomingBubble, in: Circle())
                    .overlay { Circle().strokeBorder(Color.bubbleMeta.opacity(0.4)) }
                    // The 44 points that a finger needs.
                    .padding(2)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 2)
            .padding(.bottom, 14)
            .accessibilityLabel(Text("chat.jumpToLatest"))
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

/// The top of a thread: a change of it is a page that came in above, or the end of them.
private struct OlderEdge: Equatable {
    let cursor: MessageCursor?
    let hasOlder: Bool
}

/// What the spinner below asks for, once the thread stands where it opens.
private struct SettledCursor: Equatable {
    let cursor: MessageCursor?
    let settled: Bool
}

/// How long one opening of a thread can take, new scroll views and new pages included: until the time, and until the count
/// of its scrolls on a device that needs longer for them.
private struct OpeningLimit {
    let time: ContinuousClock.Instant
    let placement: Int
}

/// Everything the thread scrolls, as the target for its top and its end.
private struct ThreadContentID: Hashable {}

private struct ScrollViewIdentity: Hashable {
    let layout: Int
    let isLoaded: Bool
}

/// Changes with every page that adds messages, wherever they go.
private struct Extent: Equatable {
    let edge: OlderEdge
    let count: Int
}

/// When the spinner above, or the top itself, asks: at each new top, and again once an error that held it back is gone.
private struct OlderAsk: Equatable {
    let edge: OlderEdge
    let isHeldBack: Bool
    var isAtTop = false
}

/// What puts the thread back where it was when a page comes in above it.
@MainActor
final class OlderPagePin {
    /// Where a row near the top of the thread is on the screen. It goes by its last message, which a page above
    /// never changes; an album's first one can.
    struct Row: Equatable, Sendable {
        let message: Int
        let top: CGFloat
        let height: CGFloat
        let viewHeight: CGFloat

        /// `scrollTo` puts the row's `y` share of its height at the same share of the view's height. A row as high
        /// as the view leaves that share nothing to move.
        func anchor(height: CGFloat) -> UnitPoint {
            let free = viewHeight - height
            return UnitPoint(x: 0.5, y: abs(free) < 1 ? 0 : (top + self.height - height) / free)
        }

        /// More than twice as high as the view. Half of it is never in view, so SwiftUI does not report it as visible.
        var isTall: Bool { height > 2 * viewHeight }

        /// Some of it is in view.
        var isOnScreen: Bool { top < viewHeight && top + height > 0 }

        /// At the same place on the screen, to the point.
        func isWhere(_ other: Row) -> Bool {
            abs(top - other.top) < 1 && abs(height - other.height) < 1 && abs(viewHeight - other.viewHeight) < 1
        }

        /// How much the anchor has to work with. With little, a rounded height moves the row by points.
        fileprivate var free: CGFloat { abs(viewHeight - height) }
    }

    /// No finger on the thread, and no scroll running on.
    var isResting = true
    /// The whole thread fits on the screen, with space left.
    var isThreadShort = false
    /// Where the thread stood when SwiftUI last reported it, and after which scroll of the first placement that was.
    struct Look: Equatable, Sendable {
        var placement = 0
        var offset: CGFloat = 0
        /// It can scroll no further up, or down, or is past that already. A thread shorter than the screen can do neither.
        var isAtTop = false
        var isAtEnd = false
        /// The last message rests at the bottom, with or without the thread's padding of 8 points under it.
        var isAtNewest = false
    }

    var look = Look()
    private var lastMove = ContinuousClock.now

    func moved() { lastMove = .now }

    /// At rest, and the offset has not changed for some frames.
    var isStill: Bool { isResting && ContinuousClock.now - lastMove > .milliseconds(100) }

    /// The row to put back, from just before a page is added until it is in place.
    var held: Row?
    /// The rows drawn now, by their last message, in one scroll view.
    private var rows: [Int: Row] = [:]
    private var layout = 0

    /// Notes where a row is, or that it is gone. A new scroll view starts with nothing, and an old one that still
    /// reports is not heard.
    func measure(_ message: Int, at row: Row?, layout: Int) {
        guard layout >= self.layout else { return }
        if layout > self.layout {
            self.layout = layout
            rows = [:]
        }
        rows[message] = row
    }

    func row(_ message: Int) -> Row? { rows[message] }

    func height(of message: Int) -> CGFloat? { rows[message]?.height }

    /// Where the thread has to stay, because no scroll brings the row nearer to that share of the view's height: at its end
    /// when the row is too low there, at its top when it is too high. When any part of the row can be meant, all of it has
    /// to be.
    func limit(for message: Int, at share: CGFloat, anyPart: Bool = false) -> UnitPoint? {
        guard let row = rows[message] else { return nil }
        let way = row.top + share * (row.height - row.viewHeight)
        let highest = anyPart ? row.top - share * row.viewHeight : way
        let lowest = anyPart ? row.top + row.height - share * row.viewHeight : way
        if look.isAtTop, lowest < -1 { return .top }
        return look.isAtEnd && highest > 1 ? .bottom : nil
    }

    /// The tall message across the middle of the view.
    var tallMessageInTheMiddle: Int? {
        rows.values.first { $0.isTall && $0.top < $0.viewHeight / 2 && $0.top + $0.height > $0.viewHeight / 2 }?.message
    }

    /// Some of the row is in view.
    func isOnScreen(_ message: Int) -> Bool {
        rows[message]?.isOnScreen ?? false
    }

    /// The row's bottom is where it was.
    func isBack(_ row: Row) -> Bool {
        rows[row.message].map { abs($0.top + $0.height - row.top - row.height) < 1 } ?? false
    }

    /// Holds the first of the candidates that is drawn and is not nearly as high as the view. A search hit comes before
    /// them while it is on screen. The stack can still draw it after it left, and then it says nothing about what is seen.
    func hold(_ candidates: [Int], hit: Int? = nil) {
        let first = hit.flatMap { isOnScreen($0) ? [$0] : nil } ?? []
        let drawn = (first + candidates).compactMap { rows[$0] }
        held = drawn.first { $0.free >= 20 } ?? drawn.max { $0.free < $1.free }
    }
}

private extension OlderPagePin.Look {
    init(placement: Int, _ geometry: ScrollGeometry) {
        let top = -geometry.contentInsets.top
        let end = max(top, top + geometry.contentSize.height - geometry.containerSize.height)
        self.init(placement: placement, offset: geometry.contentOffset.y,
                  isAtTop: geometry.contentOffset.y < top + 1, isAtEnd: geometry.contentOffset.y > end - 1,
                  isAtNewest: geometry.contentOffset.y > end - 9)
    }
}

private extension OlderPagePin.Row {
    init(message: Int, in geometry: GeometryProxy) {
        let view = geometry.bounds(of: .scrollView(axis: .vertical)) ?? .zero
        self.init(message: message, top: -view.minY, height: geometry.size.height, viewHeight: view.height)
    }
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

    /// The pane has another size than the scroll view, which a new one follows.
    var isChanging: Bool { laidOutSize.map { size.differs(from: $0) } ?? false }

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
