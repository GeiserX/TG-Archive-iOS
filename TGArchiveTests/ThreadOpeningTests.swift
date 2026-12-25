import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// A thread shows its messages where it opens from the first moment that it shows any. Until then it shows that it loads.
@MainActor
@Suite("Opening a thread", .serialized)
struct ThreadOpeningTests {
    enum Opening: CaseIterable, Sendable {
        case chat, hit, short

        var count: Int { self == .short ? 3 : 200 }
        /// The message that must stand in its place: the newest one, or the hit.
        var target: Int { self == .hit ? 107 : count }
    }

    /// Rows from one line to thirty, photos and an album, so that a guess of their heights is far off.
    /// `date` is minutes and seconds of the day, for one that its id does not tell.
    private nonisolated static func message(_ id: Int, date: (minute: Int, second: Int)? = nil) -> String {
        let (minute, second) = date ?? (id, 0)
        let time = String(format: "%02d:%02d:%02d", minute / 60, minute % 60, second)
        let start = #"{"id": \#(id), "date": "2026-02-01T\#(time)Z", "sender_id": \#(id / 3 % 3 + 1), "#
        let isInAlbum = (188...193).contains(id)
        if isInAlbum || id % 9 == 0 || id == 199 {
            // An album has its words from no message, and is lower than the screen, so a message with words is always in view.
            return start + (isInAlbum ? #""raw_data": {"grouped_id": "7"}, "# : #""text": "Message \#(id).", "#) + #""media": {"id": "\#(id)_photo", "type": "photo", "#
                + #""url": "/media/r/\#(id)_photo", "width": 600, "height": \#(400 + id % 5 * 200)}}"#
        }
        let lines = [1, 1, 2, 14, 1, 3, 30, 1, 1, 5][id % 10]
        return start + #""text": "\#((["Message \(id)."] + (1..<lines).map { _ in "More" }).joined(separator: "\\n"))"}"#
    }

    private nonisolated static func page(_ query: [String: String], of count: Int,
                                         message: (Int) -> String = { message($0) }) -> String {
        let ids = if let after = query["after_id"].flatMap({ Int($0) }) {
            (1...count).filter { $0 > after }.prefix(50)
        } else {
            (1...count).filter { $0 < query["before_id"].flatMap { Int($0) } ?? .max }.suffix(50)
        }
        return "[\(ids.reversed().map(message).joined(separator: ","))]"
    }

    /// Where the target is each time the main thread has handed the screen its changes, once any message shows.
    @MainActor
    private final class Sight {
        private let screen: HostedScreen
        private let label: String
        private let start = ContinuousClock.now
        private var observer: CFRunLoopObserver?
        private var last: CGPoint?
        private var searched: ContinuousClock.Instant?
        private var again = 0
        /// The last frame is sure: the thread has not moved since, and the elements have followed.
        var isSettled: Bool { again == 3 }
        /// The target's frame, or nil while other messages show without it.
        private(set) var frames: [CGRect?] = []
        private(set) var text = ""
        private(set) var firstSeen: ContinuousClock.Instant?

        init(_ screen: HostedScreen, target: Int) {
            self.screen = screen
            label = "Message \(target)."
            // After the observer of order 2,000,000 in which the system commits a turn's changes.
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

        /// A search of the elements costs, so it is for a thread that moved, and else for every 50 ms. The elements can
        /// follow the screen a moment later, so the test wakes the main thread again and again, and three later looks at
        /// a thread that has not moved are the better ones.
        private func look() {
            guard let scroll = screen.views(UIScrollView.self).first else { return }
            let now = CGPoint(x: scroll.contentSize.height, y: scroll.contentOffset.y)
            // The first messages can show without a move, so until then it always looks.
            let isSame = now == last && !frames.isEmpty
            if isSame, let searched, isSettled || ContinuousClock.now - searched < .milliseconds(50) { return }
            again = isSame ? again + 1 : 0
            last = now
            searched = .now
            let shown = screen.elements.filter {
                $0.accessibilityLabel?.hasPrefix("Message ") == true && $0.accessibilityFrame.intersects(screen.window.bounds)
            }
            guard !shown.isEmpty || !frames.isEmpty else { return }
            let frame = shown.first { $0.accessibilityLabel?.hasPrefix(label) == true }?.accessibilityFrame
            if frames.last != frame {
                let names = shown.compactMap { $0.accessibilityLabel?.prefix { $0 != "." } }.map(String.init)
                text += "\(Int((ContinuousClock.now - start) / .milliseconds(1))) ms \(frame.map { "\(Int($0.minY))...\(Int($0.maxY))" } ?? "no target, but \(Set(names).sorted())"), "
            }
            if frames.isEmpty { firstSeen = .now }
            if isSame { frames[frames.count - 1] = frame } else { frames.append(frame) }
        }

        /// The first sight had the target, and it never moved.
        var isStill: Bool {
            guard let first = frames.first, let first else { return false }
            return frames.allSatisfy { $0.map { abs($0.maxY - first.maxY) <= 2 } ?? false }
        }
    }

    @Test("The first messages that show are the right ones, in their place", arguments: Opening.allCases)
    func firstSight(_ opening: Opening) async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/chats/r/messages":
                // The page after the hit comes at once: a slow machine must not run into the limit of the wait for it.
                return .init(headers: ["Content-Type": "application/json"], body: Data(Self.page(request.query, of: opening.count).utf8),
                             delay: request.query["after_id"] == nil ? 0.2 : 0)
            case let path where path.hasSuffix("_photo"): return .init(failure: .timedOut, delay: 0)
            default: return .init(status: 404)
            }
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack {
            ChatView(session: session, ref: "r", title: "Long", anchor: opening == .hit ? opening.target : nil)
        }.environment(FakeArchive.store(vault: MemoryVault())))
        let sight = Sight(screen, target: opening.target)
        #expect(await screen.wait { _ in !sight.frames.isEmpty }, "no message shows")
        // Past everything that used to move the thread after it opened.
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(30)) }
        #expect(sight.isStill, "\(sight.text)")

        let scroll = try #require(screen.views(UIScrollView.self).first)
        let view = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: nil)
        let frame = try #require(sight.frames.last ?? nil, "the target does not show; \(sight.text)")
        switch opening {
        case .chat: #expect(abs(view.maxY - frame.maxY) < 40, "the newest message ends at \(frame.maxY) of \(view.maxY)")
        case .hit: #expect(abs(frame.midY - view.midY) < 40, "the hit is at \(frame.midY), not in the middle of \(view)")
        case .short: #expect(view.contains(frame))
        }
        let insets = scroll.adjustedContentInset
        let end = max(-insets.top, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
        #expect((-insets.top - 1...end + 1).contains(scroll.contentOffset.y), "\(scroll.contentOffset.y) is past the thread's top or end, \(end)")
        let older = server.requests(to: "/api/chats/r/messages").filter { $0.query["before_id"] != nil }.count
        #expect(older == (opening == .hit ? 1 : 0), "opening asked for a page above that nobody scrolled to")

        // The watch can see a move.
        let offset = scroll.contentOffset
        scroll.setContentOffset(CGPoint(x: 0, y: offset.y - 30), animated: false)
        for _ in 0..<200 where sight.isStill { try await Task.sleep(for: .milliseconds(30)) }
        #expect(!sight.isStill, "the watch missed a move; \(sight.text)")
        sight.stop()
    }

    /// A pane that keeps changing its size never lets the thread come to rest.
    @Test("A thread that finds no rest opens two seconds after its first page")
    func openingLimit() async throws {
        let gate = MockServer.Gate()
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "application/json"], body: Data(Self.page(request.query, of: 200).utf8), gate: gate)
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Long") }
            .environment(FakeArchive.store(vault: MemoryVault())))
        let size = screen.window.frame.size
        // The thread is laid out at the full size first.
        #expect(await screen.wait { ($0.views(UIScrollView.self).first?.bounds.height ?? 0) > size.height / 2 })
        let start = ContinuousClock.now
        gate.open()
        let sight = Sight(screen, target: 200)
        // Never a size again that the thread was laid out at, and never one for as long as a new layout takes.
        // The first points only take from the safe area at the bottom.
        for turn in 1...200 where sight.firstSeen == nil {
            screen.window.frame.size.height = size.height - 60 - CGFloat(turn * 2)
            try await Task.sleep(for: .milliseconds(50))
        }
        sight.stop()
        let opened = try #require(sight.firstSeen, "the thread waits for a rest that never comes") - start
        #expect(opened > .seconds(1.9), "the thread came to rest, so this says nothing about the limit")
        #expect(opened < .seconds(5), "the thread opened after \(opened)")
    }

    /// What the page after the hit brings.
    enum Late: CaseIterable, Sendable {
        /// Messages that all belong under the hit, or every other one far above it, or all of them above it, or none. The
        /// last is the second for a reader who has scrolled up.
        case under, around, above, nothing, scrolled

        func isAbove(_ id: Int) -> Bool {
            switch self {
            case .under, .nothing: false
            case .around, .scrolled: id % 2 == 1
            case .above: true
            }
        }
    }

    /// The hit is 111, and the page after it has 112 to 150. The server holds it back until the hit shows.
    @Test("A hit shows without the page after it, and stays where it is seen when that comes", arguments: Late.allCases)
    func lateFollowingPage(_ late: Late) async throws {
        let hit = 111
        let gate = MockServer.Gate()
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else {
                return request.path.hasSuffix("_photo") ? .init(failure: .timedOut, delay: 0) : .init(status: 404)
            }
            let body = Self.page(request.query, of: late == .nothing ? hit : 150) { id in
                Self.message(id, date: id > hit && late.isAbove(id) ? (minute: 100, second: id - hit) : nil)
            }
            return .init(headers: ["Content-Type": "application/json"], body: Data(body.utf8), gate: request.query["after_id"] == nil ? nil : gate)
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Long", anchor: hit) }
            .environment(FakeArchive.store(vault: MemoryVault())))
        var sight = Sight(screen, target: hit)
        #expect(await screen.wait { _ in sight.firstSeen != nil }, "no message shows without the page after the hit")
        #expect(server.requests.contains { $0.query["after_id"] == "\(hit)" }, "nothing asks for the page after the hit")

        let scroll = try #require(screen.views(UIScrollView.self).first)
        let view = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: nil)
        let first = try #require(sight.frames.first ?? nil, "the first messages were others; \(sight.text)")
        // The spinner is under it.
        #expect((0..<80).contains(view.maxY - first.maxY), "the hit is at \(first), not at the bottom of \(view)")
        if late == .scrolled {
            sight.stop()
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 900), animated: false)
            try await Task.sleep(for: .milliseconds(300))
            let read = screen.elements.first {
                $0.accessibilityLabel?.hasPrefix("Message ") == true && view.contains($0.accessibilityFrame)
            }?.accessibilityLabel?.dropFirst("Message ".count).prefix { $0 != "." }
            let target = try #require(read.flatMap { Int($0) }, "no whole message is in view")
            #expect((101..<hit).contains(target), "\(target) is not between the new messages and the hit")
            sight = Sight(screen, target: target)
            #expect(await screen.wait { _ in sight.firstSeen != nil })
        }
        // The way to the newest message is there as long as messages can be missing under the hit.
        let label = String(localized: "chat.jumpToLatest")
        #expect(await screen.wait { $0.element(label) != nil })
        #expect(await screen.wait { _ in sight.isSettled })
        let height = scroll.contentSize.height
        gate.open()
        switch late {
        case .nothing: #expect(await screen.wait { $0.element(label) == nil }, "the empty page did not come")
        default: #expect(await screen.wait { _ in scroll.contentSize.height > height + 300 }, "the page after the hit did not come")
        }
        // Past every correction of the place.
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(30)) }
        switch late {
        case .under, .nothing: #expect(sight.isStill, "\(sight.text)")
        case .around, .above, .scrolled:
            // With rows of such different heights above it, the lazy stack can miss the place for one frame.
            let (before, after) = (try #require(sight.frames.first ?? nil), try #require(sight.frames.last ?? nil, "\(sight.text)"))
            #expect(abs(after.maxY - before.maxY) <= 2, "\(sight.text)")
        }
        sight.stop()

        guard late != .nothing, late != .above else { return }
        let frame = { (id: Int) in screen.element { $0.hasPrefix("Message \(id).") }?.accessibilityFrame }
        for _ in 0..<40 where frame(hit + 1).map(view.intersects) != true {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 100), animated: false)
            try await Task.sleep(for: .milliseconds(100))
        }
        let above = try #require(frame(hit)), next = try #require(frame(hit + 1), "the page is not under the hit")
        #expect((0..<40).contains(next.minY - above.maxY), "112 is at \(next), the hit at \(above)")
    }
}
