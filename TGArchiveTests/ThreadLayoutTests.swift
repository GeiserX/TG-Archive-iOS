import CoreGraphics
import Testing
@testable import TGArchive

@MainActor
struct ThreadLayoutTests {
    @Test func resizeKeepsTheMessageWhenInitialPlacementFinishesDuringTheResize() async {
        let layout = ThreadLayout()
        layout.measure(CGSize(width: 480, height: 760), keeping: nil)
        layout.measure(CGSize(width: 480, height: 600), keeping: nil)

        var placed: [Int] = []
        await layout.settle(keeping: 42) { placed.append($0) }

        #expect(placed == [42])
        #expect(layout.keptID == nil)
    }

    @Test func fractionalResizeFinishesInterruptedPlacement() async {
        let layout = ThreadLayout()
        layout.measure(CGSize(width: 480, height: 760), keeping: nil)
        layout.measure(CGSize(width: 760, height: 480), keeping: 42)

        let interrupted = Task {
            await layout.settle { id in
                #expect(id == 42)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await interrupted.value
        #expect(layout.scrollViewID == 1)
        #expect(layout.keptID == 42)

        layout.measure(CGSize(width: 760, height: 480), keeping: 99)
        #expect(layout.keptID == 42)

        layout.measure(CGSize(width: 760.5, height: 480), keeping: 99)
        var placed: [Int] = []
        await layout.settle { placed.append($0) }
        #expect(placed == [42])
        #expect(layout.keptID == nil)
        #expect(layout.scrollViewID == 1)

        layout.measure(CGSize(width: 480, height: 760), keeping: 99)
        #expect(layout.keptID == 99)
    }

    @Test func resizeBackToTheLaidOutSizeDiscardsTheTargetBeforeARebuild() async {
        let layout = ThreadLayout()
        let portrait = CGSize(width: 480, height: 760)
        layout.measure(portrait, keeping: nil)
        layout.measure(CGSize(width: 760, height: 480), keeping: 42)

        let interrupted = Task { await layout.settle { _ in } }
        interrupted.cancel()
        await interrupted.value
        layout.measure(portrait, keeping: 99)

        var placed: [Int] = []
        await layout.settle { placed.append($0) }
        #expect(placed.isEmpty)
        #expect(layout.scrollViewID == 0)
        #expect(layout.keptID == nil)
    }
}
