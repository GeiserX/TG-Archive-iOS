import XCTest

/// "Try the demo" on the connect screen opens the archive bundled in the app, with no server: this test runs
/// with or without the demo server.
final class DemoModeTests: DemoTestCase {
    func testDemoOpensReadsSearchesAndExits() throws {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        startDemo()
        // Exit Demo is a full-size tap target, not a line of footnote text.
        let exit = element("demo.exit")
        XCTAssertGreaterThanOrEqual(exit.frame.height, 44, "Exit Demo is \(exit.frame.height) pt tall")
        XCTAssertGreaterThanOrEqual(exit.frame.width, 44, "Exit Demo is \(exit.frame.width) pt wide")

        // A thread, and one of its bundled photos in the viewer.
        openChat(titled: "Weekend Hikers")
        try photoClearOfTheTabs().tap()
        XCTAssertTrue(element("media.viewer.photo").waitForExistence(timeout: 10), "the demo photo did not open")
        // Turning the device rebuilds the thread's rows; the viewer stays open through it.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(element("media.viewer.photo").exists, "the photo viewer closed when the device turned")
        }
        element("media.viewer.done").tap()
        goBack()

        // Search across the demo, and open a hit in its chat.
        tab(1).tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("trail\n")
        let hit = elements(prefixed: "search.row.").firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "the demo search found nothing")
        hit.tap()
        XCTAssertTrue(elements(prefixed: "message.").firstMatch.waitForExistence(timeout: 10), "the hit did not open")

        // Out again, to the connect screen; a relaunch does not bring the demo back.
        element("demo.exit").tap()
        XCTAssertTrue(element("connect.address").waitForExistence(timeout: 10), "Exit Demo did not return to connect")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("connect.address").waitForExistence(timeout: 10), "the demo came back after a relaunch")
        XCTAssertFalse(element("demo.banner").exists)
    }
}
