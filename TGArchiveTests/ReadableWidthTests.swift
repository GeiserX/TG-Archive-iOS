import CoreGraphics
import Testing
@testable import TGArchive

/// The margins that keep a form or a thread to a readable width on an iPad.
@Suite("Readable width")
struct ReadableWidthTests {
    @Test("No margin when the container is no wider than the cap")
    func noMarginBelowCap() {
        for container: CGFloat in [320, 600, 640] {
            #expect(ReadableWidth.inset(container: container, max: ReadableWidth.form) == 0)
        }
    }

    @Test("A thread beside the list keeps a margin while its bubbles keep a phone's width", arguments: [
        (320 as CGFloat, 0 as CGFloat), (384, 0), (404, 10), (494, 48), (684, 48), (870, 48),
    ])
    func threadMargin(_ container: CGFloat, _ margin: CGFloat) {
        #expect(ReadableWidth.threadMargin(container: container) == margin)
    }

    @Test("Above the cap the margins centre content exactly as wide as the cap")
    func centredAboveCap() {
        // An 11-inch iPad in portrait is 820 points wide; a 13-inch one in landscape is 1376.
        for container: CGFloat in [820, 1180, 1376] {
            let inset = ReadableWidth.inset(container: container, max: ReadableWidth.form)
            #expect(container - 2 * inset == ReadableWidth.form)
        }
        #expect(ReadableWidth.inset(container: 820, max: ReadableWidth.form) == 90)
    }
}
