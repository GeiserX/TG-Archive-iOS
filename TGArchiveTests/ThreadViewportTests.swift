import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
struct ThreadViewportTests {
    @Test func resizeKeepsTheSameScrollViewportUntilItRebuilds() async throws {
        let store = SessionStore()
        await store.startDemo()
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
