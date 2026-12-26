import SwiftUI
import UIKit

/// The few colours the system does not give: a thread's background and bubbles, the small text on them, and
/// the hues that tell people apart. Every pair of text and ground here keeps 4.5:1 or more in both appearances
/// (`ArchiveColorTests`). Everything else uses the system's colours and materials and the one accent.
enum ArchiveColor {
    /// Behind a thread: the system background in the dark, a soft tint in the light so white bubbles stand out.
    static let thread = dynamic(light: 0xE9F0EF, dark: 0x000000)
    static let incoming = dynamic(light: 0xFFFFFF, dark: 0x1C2226)
    static let outgoing = dynamic(light: 0xD9F2ED, dark: 0x0D4540)
    /// The time, the marks and a caption's second line on a bubble. The system's secondary label is too pale on
    /// white (3.4:1).
    static let meta = dynamic(light: 0x54646A, dark: 0xA9B7BD)
    /// The accent for words on an accent-tinted box in a bubble, where the plain one is too pale (4.1:1 on ours).
    static let insetAccent = dynamic(light: 0x0B5F59, dark: 0x2DD4BF)
    /// The small text on such a box. In the dark `meta` is too dim on ours (4.3:1).
    static let insetMeta = dynamic(light: 0x54646A, dark: 0xB4C1C6)
    /// A glyph or a label on the accent colour, which is pale in the dark.
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x04302C)
    /// The capsule under the time on a picture; white text on it stays readable over a white picture.
    static let scrim = UIColor.black.withAlphaComponent(0.6)

    /// One hue per person or chat: `fill` under white initials, `name` for the name over a group message.
    struct Hue {
        let fill: UIColor
        let name: UIColor

        init(fill: UInt32, darkName: UInt32) {
            self.fill = ArchiveColor.dynamic(light: fill, dark: fill)
            name = ArchiveColor.dynamic(light: fill, dark: darkName)
        }
    }

    /// Never the messenger's blue.
    static let hues: [Hue] = [
        Hue(fill: 0xB83A3A, darkName: 0xFF9A94),
        Hue(fill: 0xA8500F, darkName: 0xFFB074),
        Hue(fill: 0x2F7A3E, darkName: 0x86D993),
        Hue(fill: 0x0F766E, darkName: 0x5FDCCB),
        Hue(fill: 0x4F55B8, darkName: 0xAEB4FF),
        Hue(fill: 0x8443A8, darkName: 0xDBA6F5),
        Hue(fill: 0xB0356F, darkName: 0xFF9CC6),
        Hue(fill: 0x7A5A3C, darkName: 0xDCBB97),
    ]

    static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) }
    }
}

extension UIColor {
    fileprivate convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    static let threadBackground = Color(uiColor: ArchiveColor.thread)
    static let incomingBubble = Color(uiColor: ArchiveColor.incoming)
    static let outgoingBubble = Color(uiColor: ArchiveColor.outgoing)
    static let bubbleMeta = Color(uiColor: ArchiveColor.meta)
    static let insetAccent = Color(uiColor: ArchiveColor.insetAccent)
    static let insetMeta = Color(uiColor: ArchiveColor.insetMeta)
    static let onAccent = Color(uiColor: ArchiveColor.onAccent)
    static let pictureScrim = Color(uiColor: ArchiveColor.scrim)
}
