import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// A search hit stays where the thread opened it, whatever pages come in later. A forum can be archived topic by
/// topic, so the page of newer ids brings messages that belong above the hit.
@MainActor
@Suite("Place of a search hit", .serialized)
struct HitPlaceTests {
    enum Neighbour: CaseIterable, Sendable { case plain, tall, album }

    /// A forum archived topic by topic, so its ids are no time order. Three topics run at the same time, ten minutes from
    /// message to message and three minutes from topic to topic, each with higher ids than the one before; the hit is in
    /// the second. The fourth has the highest ids and the oldest messages.
    private struct Forum: Sendable {
        /// How many messages the first topic has. The other three have 40, 40 and 20.
        let first: Int
        /// How many of the hit's own topic come before it.
        let place: Int
        /// How many messages the thread opens with under the hit, all of the first topic. With few, the space for the
        /// page of newer ids shows from the start, so that page is asked for.
        var under = 2
        var neighbour = Neighbour.plain

        var hit: Int { first + 1 + place }
        /// The third topic's message right under the hit. It comes with the page of newer ids.
        var late: Int { hit + 40 }
        var newest: Int { first + 80 }
        private var ids: ClosedRange<Int> { 1...first + 100 }

        private func minutes(_ id: Int) -> Int {
            if id > first + 80 { return (id - first - 81) * 5 }
            if id > first { return 480 + (id - first - 1) % 40 * 10 + (id - first - 1) / 40 * 3 + 3 }
            // The first topic's message above the hit is tall, or an album with the one before it.
            return 480 + (isBeside(id) ? place : place + under - (first - id)) * 10
        }

        private func isBeside(_ id: Int) -> Bool {
            let above = first - under
            return switch neighbour {
            case .plain: false
            case .tall: id == above
            case .album: id == above || id == above - 1
            }
        }

        private func message(_ id: Int) -> String {
            let time = String(format: "%02d:%02d", minutes(id) / 60, minutes(id) % 60)
            let start = #"{"id": \#(id), "date": "2026-02-01T\#(time):00Z", "sender_id": \#(id <= first ? 1 : 2 + (id - first - 1) / 40), "#
            if isBeside(id), neighbour == .album {
                return start + #""raw_data": {"grouped_id": "7"}, "media": {"id": "\#(id)_photo", "type": "photo", "#
                    + #""url": "/media/r/\#(id)_photo", "width": 600, "height": 1000}}"#
            }
            let text = isBeside(id) ? (1...25).map { "Line \($0)" }.joined(separator: "\\n") : "Message \(id)."
            return start + #""text": "\#(text)"}"#
        }

        /// The server's rules: ids above one by id, ids below one by id, else by date. Newest first, 50 at most.
        func page(_ query: [String: String]) -> String {
            let byDate = ids.sorted { (minutes($0), $0) > (minutes($1), $1) }
            let page: [Int]
            if let after = query["after_id"].flatMap({ Int($0) }) {
                page = ids.filter { $0 > after }.prefix(50).reversed()
            } else if let before = query["before_id"].flatMap({ Int($0) }) {
                page = query["before_date"] == nil ? ids.filter { $0 < before }.suffix(50).reversed()
                    : Array(byDate.filter { (minutes($0), $0) < (minutes(before), before) }.prefix(50))
            } else {
                page = Array(byDate.prefix(50))
            }
            return "[\(page.map(message).joined(separator: ","))]"
        }
    }

    /// What was measured when, in milliseconds, for the text of a failure. Only changes.
    @MainActor
    private final class Trace: @MainActor CustomStringConvertible {
        private let start = ContinuousClock.now
        private var last = ""
        private var lines: [String] = []

        func note(_ frame: CGRect?) {
            note(frame.map { "y \(Int($0.minY))...\(Int($0.maxY))" } ?? "not drawn")
        }

        func note(_ text: String) {
            guard text != last else { return }
            last = text
            lines.append("\(Int((ContinuousClock.now - start) / .milliseconds(1))) ms \(text)")
        }

        var description: String { lines.joined(separator: ", ") }
    }

    /// Where a thread's hit is on the screen, from now until `stop`. It looks each time the main thread has handed the
    /// screen its changes, and searches the elements only when the thread's own numbers are others than the last time, so
    /// a thread at rest costs nothing.
    @MainActor
    private final class Watch: @MainActor CustomStringConvertible {
        private struct Numbers: Equatable {
            let thread: ObjectIdentifier
            let offset, shown, height, view, inset: CGFloat
        }
        private struct Look {
            let at: Int
            let numbers: Numbers
            /// The hit's bottom on the screen. Nil when it is not drawn.
            var bottom: CGFloat?
        }

        private let bottom: CGFloat
        private let hit: () -> CGRect?
        private let threads: () -> UIScrollView?
        private let start = ContinuousClock.now
        private var observer: CFRunLoopObserver?
        private var looks: [Look] = []
        private var again = 0
        private(set) weak var scroll: UIScrollView?

        init(_ screen: HostedScreen, bottom: CGFloat, hit: @escaping () -> CGRect?) {
            self.bottom = bottom
            self.hit = hit
            threads = { screen.views(UIScrollView.self).first }
            scroll = threads()
            // The system commits a turn's changes in an observer of order 2,000,000. This one comes after it.
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
            observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.look() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        isolated deinit { stop() }

        func stop() {
            if let observer { CFRunLoopObserverInvalidate(observer) }
            observer = nil
        }

        private func isOff(_ look: Look) -> Bool { look.bottom.map { abs($0 - bottom) > 2 } ?? true }

        private func look() {
            if scroll?.window == nil { scroll = threads() }
            guard let scroll else { return }
            // While the system animates the thread, what shows is not yet what is set.
            let isAnimated = scroll.layer.animationKeys()?.isEmpty == false
            let shown = isAnimated ? scroll.layer.presentation()?.bounds.minY ?? scroll.contentOffset.y : scroll.contentOffset.y
            let numbers = Numbers(thread: ObjectIdentifier(scroll), offset: scroll.contentOffset.y, shown: shown,
                                  height: scroll.contentSize.height, view: scroll.bounds.height,
                                  inset: scroll.adjustedContentInset.top)
            let isSame = looks.last?.numbers == numbers
            // The elements can follow the screen a moment later. While the thread's numbers stay, so does the screen, and
            // a later look at the same screen is the better one.
            guard !isSame || again < 3 && looks.last.map(isOff) == true else { return }
            again = isSame ? again + 1 : 0
            let look = Look(at: Int((ContinuousClock.now - start) / .milliseconds(1)), numbers: numbers,
                            bottom: hit().map { $0.maxY + scroll.contentOffset.y - shown })
            if isSame { looks[looks.count - 1].bottom = look.bottom } else { looks.append(look) }
        }

        var count: Int { looks.count }
        /// The looks that found the hit more than two points from its place, or not at all.
        var off: Int { looks.count(where: isOff) }

        var description: String {
            "place \(Int(bottom)): " + looks.map { look in
                "\(look.at) ms \(look.bottom.map { "\(Int($0))" } ?? "not drawn") at \(Int(look.numbers.shown)) of \(Int(look.numbers.height))"
            }.joined(separator: ", ")
        }
    }

    /// The tabs around a thread, and which of them shows.
    @MainActor @Observable
    final class Tabs { var shown = 0 }

    private struct Tabbed<Chat: View>: View {
        @Bindable var tabs: Tabs
        let chat: Chat

        var body: some View {
            TabView(selection: $tabs.shown) {
                Tab("Chat", systemImage: "circle", value: 0) { chat }
                Tab("Other", systemImage: "square", value: 1) { Text(verbatim: "Elsewhere") }
            }
        }
    }

    /// The thread, opened at the forum's hit, alone or in the first of two tabs. `late` answers for the page of newer ids
    /// and the pages by date.
    private func open(_ forum: Forum, in tabs: Tabs? = nil,
                      late: @escaping @Sendable (Data) -> MockServer.Response) throws -> (HostedScreen, MockServer) {
        let server = MockServer { request in
            switch request.path {
            case "/api/chats/r/messages":
                let body = Data(forum.page(request.query).utf8)
                return request.query["after_id"] == nil && request.query["before_date"] == nil
                    ? .init(headers: ["Content-Type": "application/json"], body: body) : late(body)
            case "/api/chats/r": return .json(#"{"ref": "r", "type": "group", "title": "Maker Space", "is_forum": 1}"#)
            default: return .init(status: 404)
            }
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let chat = NavigationStack { ChatView(session: session, ref: "r", title: "Maker Space", anchor: forum.hit) }
        let screen = try HostedScreen(Group { if let tabs { Tabbed(tabs: tabs, chat: chat) } else { chat } }
            .environment(FakeArchive.store(vault: MemoryVault())))
        return (screen, server)
    }

    private nonisolated static func slow(_ body: Data, _ delay: TimeInterval) -> MockServer.Response {
        .init(headers: ["Content-Type": "application/json"], body: body, delay: delay)
    }

    private func frame(_ id: Int, in screen: HostedScreen) -> CGRect? {
        screen.element { $0.hasPrefix("Message \(id).") }?.accessibilityFrame
    }

    private func isInView(_ id: Int, in screen: HostedScreen) -> Bool {
        frame(id, in: screen).map(screen.window.bounds.contains) ?? false
    }

    /// Above the first forum's hit there are only three messages, so the page above is asked for too.
    @Test("Late pages above, below and around it move nothing", arguments: [4, 40], Neighbour.allCases)
    func stays(first: Int, beside neighbour: Neighbour) async throws {
        let forum = Forum(first: first, place: first == 4 ? 1 : 19, neighbour: neighbour)
        let (screen, server) = try open(forum) { Self.slow($0, 1.5) }
        #expect(await screen.wait { frame(forum.hit, in: $0) != nil })
        let trace = Trace()
        // The first placement takes 2 s at most. The page of newer ids is asked for after it.
        for _ in 0..<16 {
            trace.note(frame(forum.hit, in: screen))
            try await Task.sleep(for: .milliseconds(100))
        }
        let before = try #require(frame(forum.hit, in: screen), "the thread did not open at the hit")
        #expect(screen.window.bounds.contains(before), "hit: \(trace)")

        for _ in 0..<300 where frame(forum.late, in: screen) == nil && frame(forum.hit, in: screen) != nil {
            trace.note(frame(forum.hit, in: screen))
            try await Task.sleep(for: .milliseconds(20))
        }
        // The pages after that one.
        for _ in 0..<40 {
            trace.note(frame(forum.hit, in: screen))
            try await Task.sleep(for: .milliseconds(100))
        }
        let asked = server.requests.compactMap { request in
            request.query["after_id"].map { "after \($0)" } ?? (request.query["before_date"] == nil ? nil : "older")
        }
        let after = try #require(frame(forum.hit, in: screen), "the hit left the screen; hit: \(trace); asked: \(asked)")
        #expect(asked.first == "after \(forum.hit)", "asked: \(asked)")
        #expect(frame(forum.late, in: screen) != nil, "the late page is not in; asked: \(asked)")
        #expect(abs(after.maxY - before.maxY) <= 2, "the hit moved from \(before) to \(after); hit: \(trace); asked: \(asked)")
    }

    /// With nothing under the hit the page after it is asked for before the thread is placed, and fails before that too.
    @Test("A late page that comes only with Retry does not push it away either", arguments: [2, 0])
    func retry(under: Int) async throws {
        let forum = Forum(first: 40, place: 19, under: under)
        let (screen, server) = try open(forum) { _ in .init(failure: .timedOut) }
        let label = String(localized: "banner.retry")
        for _ in 0..<3 where screen.element(label) == nil { await screen.wait { $0.element(label) != nil } }
        // The other tap comes as soon as there is a Retry.
        if under > 0 { try await Task.sleep(for: .seconds(2.5)) }
        let before = try #require(frame(forum.hit, in: screen), "Retry shows before the hit does")
        #expect(screen.window.bounds.contains(before))
        #expect(frame(forum.late, in: screen) == nil)

        server.respond { request in
            request.path == "/api/chats/r/messages" ? Self.slow(Data(forum.page(request.query).utf8), 0.3) : .init(status: 404)
        }
        let scroll = try #require(screen.views(UIScrollView.self).first)
        let height = scroll.contentSize.height
        let watch = Watch(screen, bottom: before.maxY) { frame(forum.hit, in: screen) }
        #expect(try #require(screen.element(label)).accessibilityActivate())
        for _ in 0..<300 where (watch.scroll?.contentSize.height ?? 0) < height + 300 { try await Task.sleep(for: .milliseconds(20)) }
        // Past every correction of the place.
        try await Task.sleep(for: .seconds(3))
        #expect(watch.count > 1, "the page did not come")
        #expect(watch.off == 0, "the hit left its place; \(watch)")
        #expect(screen.views(UIScrollView.self).first === scroll, "the banner brought a new scroll view")
        let after = try #require(frame(forum.hit, in: screen), "the hit left the screen; \(watch)")
        #expect(abs(after.maxY - before.maxY) <= 2, "the hit moved from \(before) to \(after); \(watch)")
        if under > 0 { #expect(frame(forum.late, in: screen) != nil) }
        #expect(screen.element(label) == nil)

        // The watch can see a move: one of 30 points, for a moment.
        let (seen, offset) = (watch.off, scroll.contentOffset)
        scroll.setContentOffset(CGPoint(x: 0, y: offset.y - 30), animated: false)
        try await Task.sleep(for: .milliseconds(100))
        scroll.setContentOffset(offset, animated: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(watch.off > seen, "the watch missed a move; \(watch)")
        watch.stop()
    }

    /// The stack may have let go of the hit by then. `OlderPagePinTests.hit` has the case where it still draws it.
    @Test("Once the hit is scrolled away, the message in the middle of the screen stays")
    func scrolledAway() async throws {
        let forum = Forum(first: 40, place: 19, under: 25)
        let (screen, _) = try open(forum) { Self.slow($0, 1.5) }
        #expect(await screen.wait { frame(forum.hit, in: $0) != nil })
        try await Task.sleep(for: .seconds(1.4))
        let scroll = try #require(screen.views(UIScrollView.self).first)
        // The end moves while the rows on the way are drawn.
        for _ in 0..<6 {
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!isInView(forum.hit, in: screen), "the hit is still on screen")
        let shown = (1...forum.first).compactMap { id in frame(id, in: screen).map { (id: id, frame: $0) } }
            .filter { screen.window.bounds.contains($0.frame) }.sorted { $0.frame.minY < $1.frame.minY }
        try #require(shown.count > 6)

        // The second topic's next messages go between the ones on screen.
        let new = forum.hit + 1...forum.first + 40
        for _ in 0..<300 where !new.contains(where: { frame($0, in: screen) != nil }) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(1))
        #expect(new.contains { frame($0, in: screen) != nil }, "the late page is not in")
        // The bars cover some of the window, so the thread's middle row can be a neighbour of the window's.
        let middle = shown[(shown.count / 2 - 2)...(shown.count / 2 + 2)]
        let moves = middle.map { row in frame(row.id, in: screen).map { abs($0.maxY - row.frame.maxY) } ?? .infinity }
        #expect(moves.contains { $0 <= 2 }, "the rows in the middle moved by \(moves)")
    }

    /// Message 161 was imported late with an old date. It comes with the page of newer ids and stays the first message,
    /// while the pages above go in under it.
    @Test("An imported message that stays on top does not end the pages above")
    func pagesUnderAnImportedMessage() async throws {
        let history = try MixedHistory(minutes: Dictionary(uniqueKeysWithValues: (1...161).map { ($0, $0 == 161 ? 5 : $0 * 10) }))
        let dates = history.messages.reduce(into: [Int: String]()) { $0[$1.id] = $1.date.ISO8601Format() }
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            let before = request.query["before_id"].flatMap { Int($0) } ?? 0
            let cursor: MessageCursor = if let after = request.query["after_id"].flatMap({ Int($0) }) {
                .after(id: after)
            } else if let date = request.query["before_date"].flatMap({ try? Date($0, strategy: .iso8601) }) {
                .before(date: date, id: before)
            } else {
                .beforeID(before)
            }
            let page = history.page(cursor, size: 50).map { #"{"id": \#($0.id), "date": "\#(dates[$0.id]!)", "text": "Message \#($0.id)."}"# }
            return .json("[\(page.joined(separator: ","))]")
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Import", anchor: 160) }
            .environment(FakeArchive.store(vault: MemoryVault())))
        #expect(await screen.wait { frame(160, in: $0) != nil })
        try await Task.sleep(for: .seconds(2))
        let start = String(localized: "chat.start")
        for _ in 0..<60 where screen.element(start) == nil {
            let scroll = try #require(screen.views(UIScrollView.self).first)
            let top = -scroll.adjustedContentInset.top
            if scroll.contentOffset.y > top + 1 { scroll.setContentOffset(CGPoint(x: 0, y: top), animated: false) }
            try await Task.sleep(for: .milliseconds(200))
        }
        // A spinner that leaves the screen gives its request up and asks again, so a page can be there twice.
        let asked = server.requests.compactMap { $0.query["before_date"] == nil ? nil : $0.query["before_id"] }
        #expect(Set(asked) == ["111", "61", "11"], "the pages above: \(asked)")
        #expect(screen.element(start) != nil, "the thread never came to its start")
    }

    @Test("Jump to latest wins over a page on its way, and that page does not pull the thread back")
    func jumpDuringALoad() async throws {
        let forum = Forum(first: 40, place: 19)
        let (screen, server) = try open(forum) { Self.slow($0, 5) }
        let label = String(localized: "chat.jumpToLatest")
        for _ in 0..<300 where !server.requests.contains(where: { $0.query["after_id"] != nil }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(server.requests.contains { $0.query["after_id"] != nil }, "no page is on its way")
        #expect(frame(forum.newest, in: screen) == nil)
        #expect(try #require(screen.element(label)).accessibilityActivate())
        #expect(await screen.wait { isInView(forum.newest, in: $0) }, "the tap did not lead to the newest message")
        #expect(await screen.wait { $0.element(label) == nil })
        // Past the answer to the page that was on its way.
        try await Task.sleep(for: .seconds(5))
        #expect(isInView(forum.newest, in: screen), "the thread left the newest message")
        #expect(screen.element(label) == nil)
    }

    @Test("Leaving the chat calls off a jump on its way, and the way to the newest message is there again after it")
    func leavingDuringAJump() async throws {
        let forum = Forum(first: 40, place: 19)
        let tabs = Tabs()
        let (screen, server) = try open(forum, in: tabs) { Self.slow($0, 60) }
        let label = String(localized: "chat.jumpToLatest")
        #expect(await screen.wait { frame(forum.hit, in: $0) != nil && $0.element(label) != nil })
        try await Task.sleep(for: .seconds(1.6))
        let isNewest = { @Sendable (request: MockServer.Recorded) in
            request.path == "/api/chats/r/messages" && request.query["after_id"] == nil && request.query["before_id"] == nil
        }
        let answer = { @Sendable (delay: TimeInterval) -> MockServer.Handler in
            { isNewest($0) ? Self.slow(Data(forum.page($0.query).utf8), delay) : Self.slow(Data("[]".utf8), 60) }
        }
        server.respond(answer(1.5))
        #expect(try #require(screen.element(label)).accessibilityActivate())
        #expect(await screen.wait { _ in server.requests.contains(where: isNewest) }, "the jump asked for nothing")
        tabs.shown = 1
        #expect(await screen.wait { $0.element("Elsewhere") != nil })
        // Past the answer.
        try await Task.sleep(for: .seconds(2.5))
        tabs.shown = 0
        #expect(await screen.wait { $0.element(label) != nil }, "the jump went on without the chat, or left no way to repeat it")
        try await Task.sleep(for: .seconds(1))
        #expect(frame(forum.newest, in: screen) == nil)

        server.respond(answer(0))
        #expect(try #require(screen.element(label)).accessibilityActivate())
        #expect(await screen.wait { isInView(forum.newest, in: $0) }, "the second tap did nothing")
        // A first jump that went on without the chat would have loaded the page, and the second tap asked for nothing.
        #expect(server.requests.count(where: isNewest) == 2)
    }
}
