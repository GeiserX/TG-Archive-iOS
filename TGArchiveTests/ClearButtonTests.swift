import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Clear button")
struct ClearButtonTests {
    @Test("It takes a tap in 44 by 44 points, and no more than 28 of the field's row")
    func size() async throws {
        let button = ClearButton(text: .constant("x"))
        let taken = UIHostingController(rootView: button).sizeThatFits(in: CGSize(width: 300, height: 300))
        #expect(taken.width <= 28 && taken.height <= 28, "it takes \(taken)")
        let screen = try HostedScreen(button)
        let label = String(localized: "field.clear")
        #expect(await screen.wait { $0.element(label) != nil })
        let area = try #require(screen.element(label)).accessibilityFrame
        #expect(area.width >= 44 && area.height >= 44, "the touch area is \(area)")
    }

    @Test("It empties the field and gives it the cursor")
    func clears() async throws {
        var text = "x", focused = 0
        let screen = try HostedScreen(ClearButton(text: Binding { text } set: { text = $0 }) { focused += 1 })
        let label = String(localized: "field.clear")
        #expect(await screen.wait { $0.element(label) != nil })
        #expect(try #require(screen.element(label)).accessibilityActivate())
        #expect(text.isEmpty && focused == 1)
    }
}
