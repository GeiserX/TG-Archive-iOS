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
    private nonisolated static func message(_ id: Int) -> String {
        let start = #"{"id": \#(id), "date": "2026-02-01T\#(String(format: "%02d:%02d", id / 60, id % 60)):00Z", "sender_id": \#(id / 3 % 3 + 1), "#
        let isInAlbum = (188...193).contains(id)
        if isInAlbum || id % 9 == 0 || id == 199 {
            // An album has its words from no message, and is lower than the screen, so a message with words is always in view.
            return start + (isInAlbum ? #""raw_data": {"grouped_id": "7"}, "# : #""text": "Message \#(id).", "#) + #""media": {"id": "\#(id)_photo", "type": "photo", "#
                + #""url": "/media/r/\#(id)_photo", "width": 600, "height": \#(400 + id % 5 * 200)}}"#
        }
        let lines = [1, 1, 2, 14, 1, 3, 30, 1, 1, 5][id % 10]
        return start + #""text": "\#((["Message \(id)."] + (1..<lines).map { _ in "More" }).joined(separator: "\\n"))"}"#
    }

    private nonisolated static func page(_ query: [String: String], of count: Int) -> String {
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
        /// The target's frame, or nil while other messages show without it.
        private(set) var frames: [CGRect?] = []
        private(set) var text = ""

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
        /// follow the screen a moment later, so the test wakes the main thread again and again.
        private func look() {
            guard let scroll = screen.views(UIScrollView.self).first else { return }
            let now = CGPoint(x: scroll.contentSize.height, y: scroll.contentOffset.y)
            if now == last, let searched, ContinuousClock.now - searched < .milliseconds(50) { return }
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
            frames.append(frame)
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
                return .init(headers: ["Content-Type": "application/json"], body: Data(Self.page(request.query, of: opening.count).utf8), delay: 0.2)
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
        case .chat: #expect(view.maxY - frame.maxY < 40, "the newest message ends at \(frame.maxY) of \(view.maxY)")
        case .hit: #expect(abs(frame.midY - view.midY) < 40, "the hit is at \(frame.midY), not in the middle of \(view)")
        case .short: #expect(view.contains(frame))
        }
        let older = server.requests(to: "/api/chats/r/messages").filter { $0.query["before_id"] != nil }.count
        #expect(older == (opening == .hit ? 1 : 0), "opening asked for a page above that nobody scrolled to")

        // The watch can see a move.
        let offset = scroll.contentOffset
        scroll.setContentOffset(CGPoint(x: 0, y: offset.y - 30), animated: false)
        for _ in 0..<10 where sight.isStill { try await Task.sleep(for: .milliseconds(30)) }
        #expect(!sight.isStill, "the watch missed a move; \(sight.text)")
        sight.stop()
    }
}
