import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import TGArchive

/// What a thread draws, read back from the screen's own pixels.
@MainActor
@Suite("Thread pictures", .serialized)
struct ThreadPictureTests {
    @Test("The time and the length of a deleted video keep their full white")
    func deletedLabels() async throws {
        let message = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "sender_id": 1, "is_deleted": 1, "#
            + #""media": {"id": "1_video", "type": "video", "url": "/media/1", "width": 1200, "height": 800, "duration": 21}}"#)
        let row = try #require(MessageWindow(newest: [message], full: false).rows().first)
        let bubble = MessageBubble(row: row, context: ThreadContext(ref: "r", noDownload: false), showsSender: false,
                                   topicID: nil, anchor: nil)
        let frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        let window = try window(UIHostingController(rootView: bubble.frame(width: 300, height: 200).ignoresSafeArea()),
                                size: frame.size)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        let picture = try Pixels(window)
        // The dark tile, dimmed or not, is far from white, so the brightest pixels are the labels' own.
        #expect(picture.brightest(in: CGRect(x: 4, y: 4, width: 50, height: 26)) > 0.95, "the length is dimmed")
        #expect(picture.brightest(in: CGRect(x: 180, y: 172, width: 116, height: 26)) > 0.95, "the time is dimmed")
    }

    @Test("A search hit low in a tall album opens with its photo in full view")
    func hitInATallAlbum() async throws {
        let size = CGSize(width: 375, height: 560)
        let (window, _) = try await openAlbum(at: 29, size: size)
        defer { window.isHidden = true }
        // Portrait photos: a whole tile is taller than wide.
        var box = CGRect.null
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(200))
            box = try Pixels(window).bounds { $0.r > 0.8 && $0.g < 0.2 && $0.b > 0.8 }
            if box.height > box.width * 1.5 { break }
        }
        #expect(box.height > box.width * 1.5, "the photo shows only \(box)")
        #expect(box.minY > 0 && box.maxY < size.height, "the photo is cut at \(box)")
    }

    @Test("A search hit on the caption of a tall album opens with the words in view, under its photos")
    func hitOnACaption() async throws {
        let size = CGSize(width: 375, height: 560)
        let (window, _) = try await openAlbum(at: 21, caption: "🟥🟥🟥", size: size)
        defer { window.isHidden = true }
        var words = CGRect.null
        let look = { words = try Pixels(window).bounds { $0.r > 0.6 && $0.g < 0.35 && $0.b < 0.35 } }
        for _ in 0..<100 where !(words.height > 10) {
            try await Task.sleep(for: .milliseconds(200))
            try look()
        }
        // The words must stay.
        try await Task.sleep(for: .seconds(2))
        try look()
        #expect(words.width > 40 && words.height > 10, "the caption shows only \(words)")
        #expect(words.minY > size.height / 2 && words.maxY < size.height - 60, "the caption is at \(words)")
        let photos = try Pixels(window).bounds { $0.g > 0.8 && $0.r < 0.2 && $0.b < 0.2 }
        #expect(photos.height > 200, "the photos show only \(photos)")
    }

    @Test("The time goes under a photo that did not load, alone or in an album, and stays on one that did",
          arguments: [1, 2], [true, false])
    func timeUnderAMissingPhoto(count: Int, isMissing: Bool) async throws {
        let server = MockServer { request in
            if request.path == "/api/auth/check" {
                return .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            }
            return isMissing && request.path.hasSuffix("/1_photo") ? .init(status: 404)
                : .init(status: 200, body: Self.photo(.green))
        }
        let (store, _) = try await session(server)
        let messages = try (1...count).map { id in
            try ThreadFixture.decode(#"{"id": \#(id), "date": "2026-02-01T10:00:00Z", "sender_id": 1, "raw_data": {"grouped_id": "7"}, "#
                + #""media": {"id": "\#(id)_photo", "type": "photo", "url": "/media/r/\#(id)_photo", "width": 600, "height": 400}}"#)
        }
        let row = try #require(MessageWindow(newest: messages.reversed(), full: false).rows().first)
        #expect(row.messages.count == count)
        let bubble = MessageBubble(row: row, context: ThreadContext(ref: "r", noDownload: false), showsSender: false,
                                   topicID: nil, anchor: nil)
        let host = UIHostingController(rootView: bubble.environment(store))
        let window = try window(host, size: CGSize(width: 300, height: 500))
        defer { window.isHidden = true }
        let height = { host.sizeThatFits(in: CGSize(width: 300, height: 500)).height }
        let picture = height()
        if isMissing {
            for _ in 0..<50 where height() < picture + 10 { try await Task.sleep(for: .milliseconds(100)) }
            #expect(height() > picture + 10, "the time is still on the words")
        } else {
            for _ in 0..<50 where server.requests.count < 1 + count { try await Task.sleep(for: .milliseconds(100)) }
            try await Task.sleep(for: .milliseconds(500))
            #expect(height() == picture)
        }
    }

    @Test("A photo an edit replaced shows the new picture, though its key stays")
    func replacedPhoto() async throws {
        let isReplaced = Mutex(false)
        let server = MockServer { request in
            request.path == "/api/auth/check"
                ? .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
                : .init(status: 200, body: Self.photo(isReplaced.withLock { $0 } ? .magenta : .green))
        }
        let (store, _) = try await session(server)
        func tile(_ url: String) throws -> some View {
            let message = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_photo", "#
                + #""type": "photo", "url": "\#(url)", "width": 600, "height": 1000}}"#)
            return MediaTile(message: message, media: try #require(message.media),
                             context: ThreadContext(ref: "r", noDownload: false), box: CGSize(width: 120, height: 200))
                .frame(width: 120, height: 200).ignoresSafeArea().environment(store)
        }
        let host = UIHostingController(rootView: try tile("/media/r/1_photo"))
        let window = try window(host, size: CGSize(width: 120, height: 200))
        defer { window.isHidden = true }
        func shows(_ matches: ((r: Double, g: Double, b: Double)) -> Bool) async throws -> Bool {
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(100))
                if try Pixels(window).bounds(where: matches).height > 150 { return true }
            }
            return false
        }
        #expect(try await shows { $0.g > 0.8 && $0.r < 0.2 })
        isReplaced.withLock { $0 = true }
        host.rootView = try tile("/media/r/1_photo?v=2")
        #expect(try await shows { $0.r > 0.8 && $0.g < 0.2 }, "the old picture stayed")
    }

    @Test("The viewer asks for the replaced file too, while the old one still loads")
    func replacedInTheViewer() async throws {
        let server = MockServer { request in
            if request.path == "/api/auth/check" {
                return .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            }
            return request.query["v"] == "2" ? .init(status: 200, body: Self.photo(.magenta))
                : .init(status: 200, body: Self.photo(.green), delay: 20)
        }
        let (store, session) = try await session(server)
        let loader = MediaLoader.current(for: session, in: store)
        let old = [Endpoint.media(ref: "r", key: "1_photo"), .thumbnail(size: .large, ref: "r", key: "1_photo")]
            .map { endpoint in
                Task { try await loader.image(for: endpoint, maxPixelSize: endpoint == .media(ref: "r", key: "1_photo") ? 4096 : 400) }
            }
        defer { for load in old { load.cancel() } }
        for _ in 0..<500 where server.requests.count(where: { $0.path.hasPrefix("/media/") }) < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let media = try #require(try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_photo", "#
            + #""type": "photo", "url": "/media/r/1_photo?v=2", "width": 600, "height": 1000}}"#).media)
        let viewer = MediaViewer(target: MediaTarget(ref: "r", messageID: 1, media: media), canShare: true).environment(store)
        let window = try window(UIHostingController(rootView: viewer), size: CGSize(width: 375, height: 700))
        defer { window.isHidden = true }
        var shown = CGRect.null
        for _ in 0..<50 where shown.height < 200 {
            try await Task.sleep(for: .milliseconds(100))
            shown = try Pixels(window).bounds { $0.r > 0.8 && $0.g < 0.2 && $0.b > 0.8 }
        }
        #expect(shown.height > 200, "the replaced photo shows only \(shown)")
        #expect(Set(server.requests.filter { $0.query["v"] == "2" }.map(\.path))
            == ["/media/r/1_photo", "/media/thumb/400/r/1_photo"])
    }

    @Test("An older page moves nothing on the screen, and brings no other page with it",
          arguments: [0, 1.5], [false, true])
    func olderPageKeepsThePlace(delay: TimeInterval, splitsAnAlbum: Bool) async throws {
        // Page by page 151 to 200, then 101 to 150. The first page can start with the last photos of an album.
        let thread = try await LongThread(self, delay: delay, album: splitsAnAlbum ? 146...153 : nil)
        defer { thread.window.isHidden = true }
        let (before, after) = try await thread.pullUp()
        #expect(thread.asked == 1, "one pull asked for \(thread.asked) pages")
        #expect(before.height > 10 && after.height > 10, "the reader lost their message")
        #expect(abs(after.midY - before.midY) <= 1, "the message moved from \(before) to \(after)")
        #expect(try await thread.findsAnOlderMessage(), "no older message is above")
    }

    @Test("An older page moves nothing when the first message is taller than the screen")
    func olderPageAboveATallMessage() async throws {
        // It has a mark every screen or so. The page above takes its day header.
        let thread = try await LongThread(self, delay: 1.5, marked: 151, lines: 90)
        defer { thread.window.isHidden = true }
        let (before, after) = try await thread.pullUp(inSteps: true)
        #expect(thread.asked == 1, "the page above was asked for \(thread.asked) times")
        #expect(before.height > 10 && after.height > 10, "the reader lost their message")
        #expect(abs(after.midY - before.midY) <= 1, "the message moved from \(before) to \(after)")
        #expect(try await thread.findsAnOlderMessage(), "no older message is above")
    }

    @Test("Retry after an older page failed keeps the place like any older page")
    func retryKeepsThePlace() async throws {
        let answer = MockServer.Gate()
        let thread = try await LongThread(self, delay: 0, failures: 1, answer: answer)
        defer { thread.window.isHidden = true }
        _ = try await thread.pullUp()
        #expect(thread.asked == 1)
        let retry = String(localized: "banner.retry")
        try thread.tap(retry)
        // The banner is gone before the answer comes.
        for _ in 0..<200 where thread.element(retry) != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(thread.element(retry) == nil, "the banner stays")
        try await Task.sleep(for: .milliseconds(500))
        let height = thread.scroll.contentSize.height
        let before = try thread.mark()
        answer.open()
        for _ in 0..<200 where thread.scroll.contentSize.height < height + 500 { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1))
        let after = try thread.mark()
        #expect(before.height > 10 && after.height > 10, "the reader lost their message")
        #expect(abs(after.midY - before.midY) <= 1, "the message moved from \(before) to \(after)")
        #expect(try await thread.findsAnOlderMessage(), "no older message is above")
    }

    @Test("An empty last page moves nothing: the line that says the chat starts here takes the spinner's place",
          arguments: [UIContentSizeCategory.large, .accessibilityLarge])
    func emptyLastPageKeepsThePlace(textSize: UIContentSizeCategory) async throws {
        let thread = try await LongThread(self, delay: 1.5, oldest: 151, marked: 152, textSize: textSize)
        defer { thread.window.isHidden = true }
        let (before, after) = try await thread.pullUp(inSteps: true)
        #expect(thread.asked == 1)
        #expect(before.height > 10 && after.height > 10, "the reader lost their message")
        #expect(abs(after.midY - before.midY) <= 1, "the message moved from \(before) to \(after)")
        #expect(thread.element(String(localized: "chat.start")) != nil, "nothing says that the chat starts here")
    }

    /// A thread of 200 one-line messages on a screen of its own, one of them marked red and one older one blue.
    @MainActor
    private final class LongThread {
        let window: UIWindow
        private let server: MockServer
        private let host: UIViewController
        private let store: SessionStore
        private let gate = Gate()
        private var early = 0

        private final class Gate: Sendable {
            let isOpen = Mutex(false)
            let failures = Mutex(0)
        }

        init(_ suite: ThreadPictureTests, delay: TimeInterval, failures: Int = 0, answer: MockServer.Gate? = nil, album: ClosedRange<Int>? = nil,
             oldest: Int = 1, marked: Int = 155, lines: Int = 1, textSize: UIContentSizeCategory = .large) async throws {
            // SwiftUI makes the elements `element` looks for only while an assistive app or a UI test asks.
            if let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
               let enable = dlsym(library, "_AXSSetAutomationEnabled") {
                unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
            }
            let gate = gate
            gate.failures.withLock { $0 = failures }
            server = MockServer { request in
                switch request.path {
                case "/api/auth/check":
                    return .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
                case "/api/chats/r/messages":
                    let before = request.query["before_id"].flatMap { Int($0) } ?? 201
                    let isOpen = gate.isOpen.withLock { $0 }
                    if before < 201, isOpen, gate.failures.withLock({ left in left -= 1; return left >= 0 }) {
                        return .json(#"{"detail": "Database not available"}"#, status: 503)
                    }
                    let page = (max(oldest, before - 50)..<before).reversed().map { id in
                        let line = id == marked
                            ? (0..<lines).map { $0 % 30 == 0 ? "🟥🟥🟥" : "Line" }.joined(separator: "\\n")
                            : id == 144 ? "🟦🟦🟦" : String(repeating: "Message \(id) ", count: 1 + id % 7)
                        let media = album?.contains(id) == true
                            ? #", "raw_data": {"grouped_id": "77"}, "media": {"id": "\#(id)_photo", "type": "photo", "url": "/media/r/\#(id)_photo", "width": 600, "height": 400}"#
                            : #", "text": "\#(line)""#
                        return #"{"id": \#(id), "date": "2026-02-01T1\#(id / 60):\#(String(format: "%02d", id % 60)):00Z", "sender_id": 1\#(media)}"#
                    }
                    return .init(status: 200, headers: ["Content-Type": "application/json"],
                                 body: Data("[\(page.joined(separator: ","))]".utf8),
                                 delay: before == 201 ? 0 : isOpen ? delay : 60, gate: before < 201 && isOpen ? answer : nil)
                case let path where path.hasSuffix("_photo"):
                    return .init(status: 200, body: ThreadPictureTests.photo(.green))
                default:
                    return .json(#"{"detail": "Not found"}"#, status: 404)
                }
            }
            let (store, session) = try await suite.session(server)
            self.store = store
            host = UIHostingController(rootView: ChatView(session: session, ref: "r", title: "Long").environment(store))
            window = try suite.window(host, size: CGSize(width: 375, height: 700))
            window.traitOverrides.preferredContentSizeCategory = textSize
            for _ in 0..<200 where !shows("Message 200 ") { try await Task.sleep(for: .milliseconds(100)) }
            try await Task.sleep(for: .seconds(1))
            // While it opens, a thread can ask for the page above for a moment and give it up.
            early = requests
            gate.isOpen.withLock { $0 = true }
        }

        private var requests: Int {
            server.requests(to: "/api/chats/r/messages").count { $0.query["before_id"] != nil }
        }

        /// How many pages above it asked for since it opened.
        var asked: Int { requests - early }

        /// The thread gets a new scroll view with every change of size.
        var scroll: UIScrollView { ThreadPictureTests.scrollView(in: host.view)! }

        func mark() throws -> CGRect { try Pixels(window).bounds { $0.r > 0.6 && $0.g < 0.35 && $0.b < 0.35 } }

        /// Where a scroll up comes to rest. The offset only falls on the way; a page above makes it jump.
        @MainActor
        private final class Rest {
            private(set) var offset: CGFloat
            private(set) var isOver = false
            private var watch: NSKeyValueObservation?

            init(_ scroll: UIScrollView) {
                offset = scroll.contentOffset.y
                watch = scroll.observe(\.contentOffset) { [weak self] scroll, _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.isOver else { return }
                        if scroll.contentOffset.y > self.offset + 300 { self.isOver = true } else { self.offset = scroll.contentOffset.y }
                    }
                }
            }
        }

        private func olderMark() throws -> CGRect { try Pixels(window).bounds { $0.r < 0.45 && $0.g < 0.75 && $0.b > 0.8 } }

        /// Scrolls to the top in motion all the way, as a finger leaves a thread, and waits for the page above. Where
        /// the marked message is when the scroll comes to rest, and where it is once the page is in: a page that is
        /// there at once leaves no time to look between the two.
        /// With `inSteps` it jumps instead: near a tall row the stack corrects its guess at every touch of the top, and a
        /// scroll in motion takes many tries to get there.
        func pullUp(inSteps: Bool = false) async throws -> (before: CGRect, after: CGRect) {
            let scroll = scroll
            let top = -scroll.adjustedContentInset.top
            // Step by step from where it is: the stack corrects its guess of the rows above on the way, and the offset with it.
            for _ in 0..<(inSteps ? 300 : 120) where asked == 0 || scroll.contentOffset.y > top + 1 {
                let target = max(top, scroll.contentOffset.y - 400)
                scroll.setContentOffset(CGPoint(x: 0, y: target), animated: !inSteps)
                try await Task.sleep(for: .milliseconds(inSteps ? 40 : 100))
            }
            let rest = Rest(scroll)
            var before = CGRect.null
            var resting = rest.offset
            let end = ContinuousClock.now + .seconds(4)
            while !rest.isOver, ContinuousClock.now < end {
                let offset = scroll.contentOffset.y
                let seen = try mark()
                // An empty page adds the start line and moves the thread by points at most, so nothing jumps.
                if element(String(localized: "chat.start")) != nil { break }
                resting = rest.offset
                if !rest.isOver, seen.height > 10, seen.minY > 1, seen.maxY < 699 { before = seen.offsetBy(dx: 0, dy: offset) }
                try await Task.sleep(for: .milliseconds(5))
            }
            before = before.offsetBy(dx: 0, dy: -(rest.isOver ? rest.offset : resting))
            try await Task.sleep(for: .seconds(1))
            return (before, try mark())
        }

        /// Whether a message of the page above is there, a little above what the screen shows.
        func findsAnOlderMessage() async throws -> Bool {
            guard try olderMark().height < 10 else { return false }
            for _ in 0..<60 {
                scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, scroll.contentOffset.y - 100)), animated: false)
                try await Task.sleep(for: .milliseconds(50))
                if try olderMark().height > 10 { return true }
            }
            return false
        }

        func tap(_ label: String) throws {
            let found = try #require(element(label), "no \(label)")
            #expect(found.accessibilityActivate())
        }

        /// Found by its words, as VoiceOver finds it.
        func element(_ label: String) -> NSObject? { element { $0 == label } }

        private func shows(_ start: String) -> Bool { element { $0.hasPrefix(start) } != nil }

        private func element(_ matches: @escaping (String) -> Bool) -> NSObject? {
            func find(in object: NSObject, depth: Int) -> NSObject? {
                if object.accessibilityLabel.map(matches) == true { return object }
                guard depth < 60 else { return nil }
                var children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
                if let view = object as? UIView { children += view.subviews }
                return children.lazy.compactMap { find(in: $0, depth: depth + 1) }.first
            }
            return find(in: window, depth: 0)
        }
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// Opens a thread at a message of its album of ten portrait photos, messages 21 to 30. The photo of the hit is
    /// magenta and the others are green.
    private func openAlbum(at hit: Int, caption: String? = nil, size: CGSize) async throws -> (UIWindow, SessionStore) {
        let server = MockServer { request in
            switch request.path {
            case "/api/auth/check":
                return .json(#"{"authenticated": true, "auth_required": true, "role": "viewer"}"#)
            case "/api/chats/r/messages":
                let before = request.query["before_id"].flatMap { Int($0) } ?? 51
                let after = request.query["after_id"].flatMap { Int($0) } ?? 0
                let page = (1...50).filter { $0 < before && $0 > after }.reversed()
                    .map { Self.message($0, caption: $0 == hit ? caption : nil) }
                return .json("[" + page.joined(separator: ",") + "]")
            case let path where path.hasSuffix("_photo"):
                return .init(status: 200, body: Self.photo(path.hasSuffix("/\(hit)_photo") ? .magenta : .green))
            default:
                return .json(#"{"detail": "Not found"}"#, status: 404)
            }
        }
        let (store, session) = try await session(server)
        let view = ChatView(session: session, ref: "r", title: "Album", anchor: hit).environment(store)
        return (try window(UIHostingController(rootView: view), size: size), store)
    }

    private func session(_ server: MockServer) async throws -> (SessionStore, Session) {
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        await store.restore()
        guard case let .ready(session) = store.phase else { throw MediaFailure.sessionEnded }
        return (store, session)
    }

    private nonisolated static func message(_ id: Int, caption: String?) -> String {
        let text = (21...30).contains(id) ? caption : "Message \(id)"
        let media = (21...30).contains(id)
            ? #", "raw_data": {"grouped_id": "77"}, "media": {"id": "\#(id)_photo", "type": "photo", "url": "/media/r/\#(id)_photo", "downloaded": true, "width": 600, "height": 1000}"#
            : ""
        return #"{"id": \#(id), "date": "2026-02-01T10:\#(String(format: "%02d", id)):00Z", "sender_id": 1\#(media)\#(text.map { #", "text": "\#($0)""# } ?? "")}"#
    }

    private nonisolated static func photo(_ color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 60, height: 100), format: format).pngData {
            color.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 60, height: 100))
        }
    }

    private func window(_ controller: UIViewController, size: CGSize) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        window.isHidden = false
        return window
    }

    /// A window's pixels, one per point.
    private struct Pixels {
        let width: Int
        let height: Int
        private var bytes: [UInt8]

        init(_ window: UIWindow) throws {
            width = Int(window.bounds.width)
            height = Int(window.bounds.height)
            bytes = Array(repeating: 0, count: width * height * 4)
            let (width, height) = (width, height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let cgImage = try #require(image.cgImage)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                // The nearest pixel, never a mix of a thin stroke and its ground.
                context.interpolationQuality = .none
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        private func color(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double) {
            let index = (y * width + x) * 4
            return (Double(bytes[index]) / 255, Double(bytes[index + 1]) / 255, Double(bytes[index + 2]) / 255)
        }

        func brightest(in rect: CGRect) -> Double {
            var best = 0.0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let pixel = color(x, y)
                    best = max(best, min(pixel.r, pixel.g, pixel.b))
                }
            }
            return best
        }

        func bounds(where matches: ((r: Double, g: Double, b: Double)) -> Bool) -> CGRect {
            var box = CGRect.null
            for y in 0..<height {
                for x in 0..<width where matches(color(x, y)) {
                    box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return box
        }
    }
}
