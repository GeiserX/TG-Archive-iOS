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
