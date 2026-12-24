import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Bubble text")
struct BubbleTextTests {
    /// Per width, the points between the end of the text's last line and the time, where the two share a line.
    private final class Seen {
        var gaps: [CGFloat: CGFloat] = [:]
        var laidOut: Set<CGFloat> = []
    }

    @Test("The time never touches the text, at any width and text size",
          arguments: [DynamicTypeSize.large, .accessibility3])
    func timeKeepsClear(size: DynamicTypeSize) async throws {
        let plain = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:01:00Z", "sender_id": 1}"#)
        // Every mark at once: wider than the bubble at a large size, so the time itself wraps.
        let marked = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:01:00Z", "sender_id": 1, "#
            + #""is_deleted": 1, "is_pinned": 1, "edit_date": "2026-02-01T10:02:00Z"}"#)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let widths = Array(stride(from: CGFloat(200), through: 360, by: 4))
        window.isHidden = false
        defer { window.isHidden = true }
        let texts = ["Gear list for the cabin", "Parking at the north lot is free before nine, after that it's the paid lot"]
        for (text, message) in texts.flatMap({ [($0, plain), ($0, marked)] }) {
            let seen = Seen()
            window.rootViewController = UIHostingController(rootView: ScrollView {
                VStack(alignment: .leading) {
                    ForEach(widths, id: \.self) { width in
                        BubbleText(text: AttributedString(text), footer: MessageFooter([message]))
                            .frame(maxWidth: width, alignment: .leading)
                            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                                GeometryReader { proxy in
                                    let _ = Self.record(layouts, in: proxy, width: width, to: seen)
                                    Color.clear
                                }
                            }
                    }
                }
            }.dynamicTypeSize(size))
            for _ in 0..<300 where seen.laidOut.count < widths.count { try await Task.sleep(for: .milliseconds(10)) }
            #expect(seen.laidOut.count == widths.count, "not every width was laid out")
            if message.id == plain.id, !message.isDeleted {
                #expect(!seen.gaps.isEmpty, "the time never shared a line with the text, so nothing was checked")
            }
            for (width, gap) in seen.gaps.sorted(by: { $0.key < $1.key }) {
                #expect(gap >= 4, "\(gap) pt between the text and the time at \(width) pt: \(text)")
            }
        }
    }

    /// The first layout is the text and the last one the time.
    private static func record(_ layouts: Text.LayoutKey.Value, in proxy: GeometryProxy, width: CGFloat, to seen: Seen) {
        guard layouts.count >= 2, let text = layouts.first, let time = layouts.last else { return }
        func lines(_ layout: Text.LayoutKey.AnchoredLayout) -> [CGRect] {
            layout.layout.map { $0.typographicBounds.rect.offsetBy(dx: proxy[layout.origin].x, dy: proxy[layout.origin].y) }
        }
        let shared = lines(text).flatMap { line in
            lines(time).filter { $0.midY < line.maxY && $0.midY > line.minY }.map { $0.minX - line.maxX }
        }
        seen.laidOut.insert(width)
        seen.gaps[width] = shared.min()
    }
}
