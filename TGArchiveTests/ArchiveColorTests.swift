import Testing
import UIKit
@testable import TGArchive

@Suite("Colours")
struct ArchiveColorTests {
    /// WCAG contrast of two opaque colours in one appearance.
    private static func contrast(_ a: UIColor, _ b: UIColor, _ style: UIUserInterfaceStyle) -> CGFloat {
        let (x, y) = (luminance(rgb(a, style)), luminance(rgb(b, style)))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func rgb(_ color: UIColor, _ style: UIUserInterfaceStyle) -> [CGFloat] {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b]
    }

    private static func luminance(_ rgb: [CGFloat]) -> CGFloat {
        let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private static let styles: [UIUserInterfaceStyle] = [.light, .dark]

    @Test("Text, the time and links read at 4.5:1 or more on every ground of a thread", arguments: styles)
    func text(style: UIUserInterfaceStyle) throws {
        let accent = try #require(UIColor(named: "AccentColor"))
        for ground in [ArchiveColor.incoming, ArchiveColor.outgoing] {
            for text in [UIColor.label, ArchiveColor.meta, accent] {
                #expect(Self.contrast(text, ground, style) >= 4.5, "\(text) on \(ground)")
            }
        }
        // A link card and a reply quote tint their ground with a tenth of the accent.
        for ground in [ArchiveColor.incoming, ArchiveColor.outgoing] {
            let mixed = zip(Self.rgb(ground, style), Self.rgb(accent, style)).map { $0 * 0.9 + $1 * 0.1 }
            let tinted = UIColor(red: mixed[0], green: mixed[1], blue: mixed[2], alpha: 1)
            for text in [UIColor.label, ArchiveColor.insetAccent, ArchiveColor.insetMeta] {
                #expect(Self.contrast(text, tinted, style) >= 4.5, "\(text) on a tinted \(ground)")
            }
        }
        // The day headers sit on the thread itself.
        #expect(Self.contrast(ArchiveColor.meta, ArchiveColor.thread, style) >= 4.5)
        #expect(Self.contrast(ArchiveColor.onAccent, accent, style) >= 4.5)
    }

    @Test("Names and initials read at 4.5:1 or more, whatever the hue", arguments: styles)
    func hues(style: UIUserInterfaceStyle) {
        for hue in ArchiveColor.hues {
            #expect(Self.contrast(.white, hue.fill, style) >= 4.5)
            #expect(Self.contrast(hue.name, ArchiveColor.incoming, style) >= 4.5)
        }
    }

    @Test("The time on a picture reads at 4.5:1 or more, even over pure white")
    func scrim() {
        var (white, alpha): (CGFloat, CGFloat) = (0, 0)
        ArchiveColor.scrim.getWhite(&white, alpha: &alpha)
        let ground = UIColor(white: white * alpha + (1 - alpha), alpha: 1)
        #expect(Self.contrast(.white, ground, .light) >= 4.5)
    }

    @Test("Bubbles stand out from the thread and from each other", arguments: styles)
    func grounds(style: UIUserInterfaceStyle) {
        let grounds = [ArchiveColor.thread, ArchiveColor.incoming, ArchiveColor.outgoing].map { Self.rgb($0, style) }
        #expect(Set(grounds).count == 3)
    }
}
