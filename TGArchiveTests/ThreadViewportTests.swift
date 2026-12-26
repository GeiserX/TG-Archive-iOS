import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
struct ThreadViewportTests {
    @Test func resizeKeepsTheSameScrollViewportUntilItRebuilds() async throws {
        let store = SessionStore()
        try await store.startDemo()
        guard case let .ready(session) = store.phase else {
            Issue.record("the demo did not open")
            return
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        defer { window.isHidden = true }

        let host = UIHostingController(rootView: ChatView(session: session, ref: "C9uWzfb7MCkzaP28_9kOKA",
                                                         title: "Weekend Hikers").environment(store))
        controller.addChild(host)
        controller.view.addSubview(host.view)
        host.didMove(toParent: controller)
        let portrait = CGSize(width: 320, height: 540)
        let landscape = CGSize(width: 540, height: 320)
        host.view.frame.size = portrait
        window.isHidden = false

        let initial = try await waitForScrollView(in: host.view, size: portrait)

        // Lay out the new pane synchronously, before ThreadLayout's debounce can rebuild the scroll view.
        host.view.frame.size = landscape
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(initial.bounds.size == portrait, "the existing scroll view resized during the pane's layout pass")

        let replacement = try await waitForScrollView(in: host.view, size: landscape)
        #expect(replacement !== initial, "the settled size must get a new scroll view")
    }

    @Test("A reader in the middle of a tall newest message stays there on a turn, at a search hit too", arguments: [nil, 20])
    func resizeInsideATallNewestMessage(_ anchor: Int?) async throws {
        let lines = (1...120).map { "Line \($0)" }.joined(separator: "\\n")
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            guard request.query["before_id"] == nil, request.query["after_id"] == nil else { return .json("[]") }
            return .json("[" + (1...20).reversed().map {
                #"{"id": \#($0), "date": "2026-02-01T10:\#($0 + 10):00Z", "sender_id": 1, "text": "\#($0 == 20 ? lines : "Short")"}"#
            }.joined(separator: ",") + "]")
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(ChatView(session: session, ref: "r", title: "Tall", anchor: anchor)
            .environment(FakeArchive.store(vault: MemoryVault())))
        let window = screen.window
        /// How far the middle of the message is from the middle of the thread.
        func offset() -> CGFloat? {
            guard let message = screen.element({ $0.contains("Line 60") }), let scroll = screen.views(UIScrollView.self).first
            else { return nil }
            return message.accessibilityFrame.midY - scroll.convert(scroll.bounds, to: nil).midY
        }
        // Hidden until the first placement is over.
        #expect(await screen.wait { _ in offset() != nil }, "the message does not show")
        let scroll = try #require(screen.views(UIScrollView.self).first)
        #expect(scroll.contentSize.height > 2 * scroll.bounds.height, "the message is not tall")
        #expect(await screen.wait { _ in
            guard let offset = offset(), abs(offset) > 1 else { return true }
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + offset), animated: false)
            return false
        }, "the test did not reach the middle")
        // SwiftUI reports the rows on the screen a moment later.
        try await Task.sleep(for: .milliseconds(300))

        window.frame.size = CGSize(width: window.frame.height, height: window.frame.width)
        window.layoutIfNeeded()
        #expect(await screen.wait { $0.views(UIScrollView.self).first.map { $0 !== scroll } ?? false }, "no new scroll view")
        // The placement scrolls more than once.
        try await Task.sleep(for: .seconds(2))
        #expect(abs(offset() ?? .infinity) < 40, "the reader lost the place")
    }

    private func waitForScrollView(in view: UIView, size: CGSize) async throws -> UIScrollView {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        repeat {
            if let scroll = scrollView(in: view), scroll.bounds.size == size { return scroll }
            try await Task.sleep(for: .milliseconds(10))
        } while clock.now < deadline
        return try #require(scrollView(in: view).flatMap { $0.bounds.size == size ? $0 : nil },
                            "no thread scroll view reached size \(size)")
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}

@MainActor
@Suite("Older page pin")
struct OlderPagePinTests {
    private func row(_ message: Int, top: CGFloat = 80, height: CGFloat = 100) -> OlderPagePin.Row {
        .init(message: message, top: top, height: height, viewHeight: 700)
    }

    @Test("It holds the best row drawn now, and none as high as the view while another can do it")
    func choice() {
        let pin = OlderPagePin()
        pin.measure(1, at: row(1), layout: 0)
        pin.measure(2, at: row(2, height: 700.4), layout: 0)
        pin.hold([2, 1])
        #expect(pin.held?.message == 1, "a row as high as the view cannot go back to where it was")
        pin.measure(2, at: row(2), layout: 0)
        pin.hold([2, 1])
        #expect(pin.held?.message == 2)
        pin.measure(2, at: nil, layout: 0)
        pin.hold([2, 1])
        #expect(pin.held?.message == 1, "the row held is no longer drawn")
    }

    @Test("A row is back once its bottom is where it was, and one that is gone is not")
    func isBack() {
        let pin = OlderPagePin()
        #expect(!pin.isBack(row(1)))
        pin.measure(1, at: row(1, top: 120, height: 60), layout: 0)
        #expect(pin.isBack(row(1)))
        pin.measure(1, at: row(1, top: 120), layout: 0)
        #expect(!pin.isBack(row(1)))
    }

    @Test("A search hit holds the place while it is on screen, not when it is only still drawn")
    func hit() {
        let pin = OlderPagePin()
        pin.measure(1, at: row(1, top: 20), layout: 0)
        pin.measure(2, at: row(2, top: 300), layout: 0)
        pin.hold([2], hit: 1)
        #expect(pin.held?.message == 1)
        pin.measure(1, at: row(1, top: -140), layout: 0)
        pin.hold([2], hit: 1)
        #expect(pin.held?.message == 2, "a hit off the screen holds the place")
        pin.hold([2])
        #expect(pin.held?.message == 2)
    }

    @Test("At its end a thread takes no row further up, and at its top none further down")
    func limit() {
        let pin = OlderPagePin()
        pin.look = .init(isAtTop: true, isAtEnd: true)
        #expect(pin.limit(for: 1, at: 0.5) == nil, "a row that is not drawn")
        // Its middle is at 130, 350 and 570 of 700. In the second case it is in its place already.
        for (top, atTop, atEnd) in [(CGFloat(80), UnitPoint?.some(.top), UnitPoint?.none), (300, nil, nil), (520, nil, .bottom)] {
            pin.measure(1, at: row(1, top: top), layout: 0)
            pin.look = .init()
            #expect(pin.limit(for: 1, at: 0.5) == nil, "between its top and its end, with the row at \(top)")
            pin.look = .init(isAtTop: true)
            #expect(pin.limit(for: 1, at: 0.5) == atTop, "at its top, with the row at \(top)")
            pin.look = .init(isAtEnd: true)
            #expect(pin.limit(for: 1, at: 0.5) == atEnd, "at its end, with the row at \(top)")
        }
        // A part of an album can be anywhere in the row, so all of the row has to be past the place.
        pin.measure(1, at: row(1, top: 320), layout: 0)
        #expect(pin.limit(for: 1, at: 0.5) == .bottom)
        #expect(pin.limit(for: 1, at: 0.5, anyPart: true) == nil)
        pin.measure(1, at: row(1, top: 360), layout: 0)
        #expect(pin.limit(for: 1, at: 0.5, anyPart: true) == .bottom)
    }

    @Test("A row is on screen while some of it is in view")
    func isOnScreen() {
        let pin = OlderPagePin()
        #expect(!pin.isOnScreen(1))
        for (top, isSeen) in [(-100.0, false), (-99, true), (699, true), (700, false)] {
            pin.measure(1, at: row(1, top: top), layout: 0)
            #expect(pin.isOnScreen(1) == isSeen, "at \(top)")
        }
    }

    @Test("A new scroll view starts with no row, and the old one is not heard")
    func layouts() {
        let pin = OlderPagePin()
        pin.measure(1, at: row(1), layout: 0)
        pin.measure(2, at: row(2), layout: 1)
        pin.measure(1, at: row(1), layout: 0)
        pin.measure(2, at: nil, layout: 0)
        pin.hold([1, 2])
        #expect(pin.held?.message == 2)
    }

    @Test("A thread that moves without a scroll phase, as after a tap on the status bar, is not at rest")
    func motionWithoutAPhase() async throws {
        let pin = OlderPagePin()
        #expect(pin.isResting)
        pin.moved()
        #expect(!pin.isStill)
        try await Task.sleep(for: .milliseconds(150))
        #expect(pin.isStill)
        pin.isResting = false
        #expect(!pin.isStill)
    }

    @Test("The anchor puts the row's bottom back, whatever its new height")
    func anchor() {
        let row = row(1, top: 80, height: 100)
        for height in [60.0, 100, 900] {
            let top = row.anchor(height: height).y * (700 - height)
            #expect(abs(top + height - 180) < 0.001)
        }
    }
}
