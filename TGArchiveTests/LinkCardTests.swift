import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// The card of the page a message links to.
@MainActor
@Suite("Link card")
struct LinkCardTests {
    private static let page = #"{"url": "https://example.org/hours", "site_name": "Harbor", "title": "Longer hours", "description": "Open until 6pm."}"#

    private static func message(_ page: String = page, newest: String? = nil, extra: String = "",
                                raw: String = "") throws -> Message {
        let snapshots = newest.map { #", "snapshots": {"preview": {"payload": \#($0), "source": "edit"}}"# } ?? ""
        return try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:01:00Z", "sender_id": 1, "text": "News", "#
            + #""raw_data": {"webpage": \#(page)\#(raw)}\#(snapshots)\#(extra)}"#)
    }

    @Test("The newest snapshot wins over the first capture")
    func newestSnapshot() throws {
        let demo = try #require(LinkPreview(try ThreadFixture.message(3001, in: "messages-harbor-town-weekly")))
        #expect(demo.site == "Harbor Town" && demo.title == "Longer weekend hours at the town library")
        #expect(demo.description?.contains("until 7pm at weekends") == true, "\(demo.description ?? "")")
        #expect(demo.url?.absoluteString == "https://example.org/library-hours")
        // Whole: a part the page no longer has does not come back from the first capture.
        let newest = try #require(LinkPreview(try Self.message(newest: #"{"title": "New hours"}"#)))
        #expect(newest.title == "New hours" && newest.site == nil && newest.description == nil && newest.url == nil)
        // One that cannot be read leaves the first.
        #expect(LinkPreview(try Self.message(newest: #"{"title": 7}"#))?.title == "Longer hours")
    }

    @Test("A preview without a title and a description has no card", arguments: [
        "{}", "null", #"{"url": "https://example.org", "site_name": "Harbor"}"#,
        #"{"url": "https://example.org", "title": " ", "description": "\n"}"#,
    ])
    func empty(page: String) throws {
        #expect(LinkPreview(try Self.message(page)) == nil)
    }

    @Test("Any other media keeps its cell and has no card")
    func otherMedia() throws {
        for type in ["photo", "document", "video", "poll", "dice"] {
            let media = #", "media": {"id": "1_\#(type)", "type": "\#(type)", "url": "/media/r/1_\#(type)"}"#
            #expect(LinkPreview(try Self.message(extra: media)) == nil, "\(type)")
        }
        #expect(LinkPreview(try Self.message(raw: #", "geo": {"lat": 1.0, "long": 2.0}"#)) == nil)
        // The preview's own media row is no other media.
        let own = #", "media": {"id": "1_webpage", "type": "webpage", "url": "/media/r/1_webpage"}"#
        #expect(LinkPreview(try Self.message(extra: own)) != nil)
    }

    @Test("A tap opens the address, and the card is one spoken element")
    func opens() async throws {
        let shown = try await Shown(try Self.message())
        let card = try #require(shown.card)
        #expect(card.accessibilityLabel == String(localized: "chat.linkPreview") + ". Harbor. Longer hours. Open until 6pm.")
        #expect(card.accessibilityTraits.contains(.link))
        #expect(shown.labels.filter { $0.contains("Longer hours") }.count == 1)
        #expect(shown.opened.urls.isEmpty)
        #expect(card.accessibilityActivate())
        #expect(shown.opened.urls.map(\.absoluteString) == ["https://example.org/hours"])
    }

    @Test("An address the text would not link does nothing", arguments: [
        "tg://resolve?domain=x", "javascript:alert(1)", "file:///etc/hosts", "https://", "",
    ])
    func refused(address: String) async throws {
        let shown = try await Shown(try Self.message(#"{"url": "\#(address)", "title": "Longer hours"}"#))
        let card = try #require(shown.card, "the words still show")
        #expect(card.accessibilityTraits.isDisjoint(with: [.link, .button]))
        _ = card.accessibilityActivate()
        #expect(shown.opened.urls.isEmpty)
    }

    @Test("The card stands under the text with the time under it, once", arguments: [
        DynamicTypeSize.large, .accessibility5,
    ])
    func place(size: DynamicTypeSize) async throws {
        let long = String(repeating: "word ", count: 200)
        let shown = try await Shown(try Self.message(#"{"url": "https://example.org", "site_name": "\#(long)", "title": "\#(long)", "description": "\#(long)"}"#),
                                    size: size)
        let card = try #require(shown.card).accessibilityFrame
        let text = try #require(shown.element { $0 == "News" }).accessibilityFrame
        let time = MessageFooter([try Self.message()]).accessibilityText
        #expect(shown.labels.filter { $0 == time }.count == 1)
        #expect(card.minY >= text.maxY)
        #expect(try #require(shown.element { $0 == time }).accessibilityFrame.minY >= card.maxY)
        #expect(card.width <= Shown.width)
        // One, two and four lines with their leading and padding. A fifth line of the description is over the limit.
        let line = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))).lineHeight
        #expect(card.height > line * 7 && card.height < line * 9, "\(card.height) for lines of \(line)")
    }

    @Test("A card of one short line is still tall enough to tap")
    func tapHeight() async throws {
        let shown = try await Shown(try Self.message(#"{"url": "https://example.org", "title": "Hi"}"#))
        #expect(try #require(shown.card).accessibilityFrame.height >= 44)
    }

    @MainActor
    private final class Opened {
        var urls: [URL] = []
    }

    /// A message's row in a window, with the addresses it asked to open.
    @MainActor
    private final class Shown {
        static let width: CGFloat = 340
        let opened = Opened()
        private let window: UIWindow

        init(_ message: Message, size: DynamicTypeSize = .large) async throws {
            // SwiftUI makes the elements only while an assistive app or a UI test asks.
            if let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
               let enable = dlsym(library, "_AXSSetAutomationEnabled") {
                unsafeBitCast(enable, to: (@convention(c) (Int32) -> Void).self)(1)
            }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let row = try #require(MessageWindow(newest: [message], full: false).rows().first)
            let opened = opened
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: ScrollView {
                MessageRow(row: row, context: ThreadContext(ref: "r", noDownload: false), showsSenders: false,
                           topicID: nil, anchor: nil)
                    .frame(width: Self.width)
            }
            .dynamicTypeSize(size)
            .environment(\.openURL, OpenURLAction { opened.urls.append($0); return .handled }))
            window.isHidden = false
            for _ in 0..<300 where element({ $0 == "News" }) == nil { try await Task.sleep(for: .milliseconds(10)) }
        }

        isolated deinit { window.isHidden = true }

        var card: NSObject? { element { $0.hasPrefix(String(localized: "chat.linkPreview")) } }
        var labels: [String] { elements.compactMap(\.accessibilityLabel) }
        func element(_ matches: (String) -> Bool) -> NSObject? { elements.first { $0.accessibilityLabel.map(matches) ?? false } }

        private var elements: [NSObject] {
            func all(in object: NSObject, depth: Int) -> [NSObject] {
                guard depth < 60 else { return [] }
                var children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
                if let view = object as? UIView { children += view.subviews }
                return [object] + children.flatMap { all(in: $0, depth: depth + 1) }
            }
            // A view can list an element that is also reached through its subviews.
            var seen: Set<ObjectIdentifier> = []
            return all(in: window, depth: 0).filter { seen.insert(ObjectIdentifier($0)).inserted }
        }
    }
}
