import XCTest

/// "Try the demo" on the connect screen opens the archive bundled in the app, with no server: this test runs
/// with or without the demo server.
final class DemoModeTests: DemoTestCase {
    func testThreadFitsItsPaneAfterReturningToPortrait() throws {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        startDemo()
        openChat(titled: "Juniper")

        rotate(to: .landscapeLeft)
        rotate(to: .portrait)

        let window = app.windows.firstMatch.frame
        let sidebarRow = elements(prefixed: "chat.row.")
            .matching(NSPredicate(format: "label CONTAINS 'Juniper'")).firstMatch
        let leftEdge = isPad ? sidebarRow.frame.maxX : window.minX
        let messages = elements(prefixed: "message.")
        XCTAssertTrue(messages.firstMatch.exists, "the thread is blank after returning to portrait")
        let thread = app.scrollViews.containing(.any, identifier: messages.firstMatch.identifier).firstMatch
        XCTAssertTrue(thread.exists, "no thread scroll view")
        let viewport = thread.frame.intersection(window)
        let visibleMessages = messages.allElementsBoundByIndex.filter {
            let frame = $0.frame
            return !frame.isEmpty && frame.minY < viewport.maxY && frame.maxY > viewport.minY
        }
        XCTAssertFalse(visibleMessages.isEmpty, "no message intersects the thread vertically")
        for message in visibleMessages {
            let frame = message.frame
            XCTAssertGreaterThanOrEqual(frame.minX, leftEdge - 3,
                                        "\(message.identifier) at \(frame) crosses the pane's left edge at \(leftEdge)")
            XCTAssertLessThanOrEqual(frame.maxX, window.maxX + 3,
                                     "\(message.identifier) at \(frame) crosses the window's right edge at \(window.maxX)")
        }
    }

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

    /// The address field and Continue both stay above the keyboard: on an iPad on its side, and on an iPhone with larger
    /// text, since at the usual size the tallest one has room for them anyway. After an error, clearing the field gives it
    /// the cursor and takes the error away.
    func testContinueStaysAboveTheKeyboard() throws {
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication.english()
        self.app = app
        if !isPad { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"] }
        app.launch()
        app.signOutIfSignedIn()
        if element("signin.changeServer").waitForExistence(timeout: 2) { element("signin.changeServer").tap() }
        if isPad { rotate(to: .landscapeLeft) }
        let address = app.textFields["connect.address"], proceed = app.buttons["connect.continue"]
        XCTAssertTrue(address.waitForExistence(timeout: 10), "no connect screen")
        address.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "no keyboard")
        address.typeText("http://")
        func bothShow() -> Bool {
            address.exists && proceed.exists && address.isHittable && proceed.isHittable
                && proceed.frame.maxY <= keyboard.frame.minY + 1
        }
        let deadline = Date().addingTimeInterval(5)
        while !bothShow(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        XCTAssertTrue(bothShow(), "the field at \(address.frame), Continue at \(proceed.frame), the keyboard at \(keyboard.frame)")

        // No server's name, so nothing is asked.
        address.typeText("\n")
        XCTAssertTrue(element("banner.message").waitForExistence(timeout: 10), "no error for half an address")
        XCTAssertFalse(hasFocus(address), "the field kept the cursor, so clearing it proves nothing")
        element("connect.address.clear").tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5) && hasFocus(address), "clearing the field left no cursor in it")
        XCTAssertTrue(element("banner.message").waitForNonExistence(timeout: 5), "the old error stays")
    }
}
