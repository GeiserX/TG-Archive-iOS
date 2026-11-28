import XCTest

/// The iPad layout (docs/DESIGN.md section 3.8), on the archive bundled in the app, so it needs no demo server.
/// iPad only: CI and scripts/mini-test.sh run it on an iPad simulator and leave it out on an iPhone. An
/// iPhone-only build runs on an iPad in a phone-sized window, and every test here fails there.
final class SplitLayoutTests: DemoTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }

    /// The list stays on screen and the chat opens beside it, never on top of it.
    func testChatOpensBesideTheList() throws {
        startDemo()
        XCTAssertTrue(element("chats.detail.empty").waitForExistence(timeout: 10), "no empty detail beside the list")

        openChat(titled: "Weekend Hikers")
        XCTAssertFalse(element("chats.detail.empty").exists)
        let row = chatRow("Juniper")
        XCTAssertTrue(row.isHittable, "the list left the screen when the chat opened")
        let message = try XCTUnwrap(firstHittable(elements(prefixed: "message.")), "no message on screen")
        XCTAssertLessThanOrEqual(row.frame.maxX, message.frame.minX, "the chat is not beside the list")
    }

    /// Turning the iPad keeps the open chat and its messages on screen.
    func testRotationKeepsTheOpenChat() throws {
        startDemo()
        openChat(titled: "Juniper")
        XCTAssertTrue(app.navigationBars["Juniper Vale"].exists, "the chat has no title")

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.navigationBars["Juniper Vale"].exists, "another chat shows after turning the iPad")
            XCTAssertNotNil(firstHittable(elements(prefixed: "message.")), "the thread is blank after turning the iPad")
            XCTAssertTrue(chatRow("Weekend Hikers").isHittable, "the list left the screen after turning the iPad")
        }
    }

    /// A search hit opens beside the results, at its message, and stays there when the window changes width.
    func testSearchHitOpensBesideTheResults() throws {
        startDemo()
        tab(1).tap()
        XCTAssertTrue(element("search.detail.empty").waitForExistence(timeout: 10), "no empty detail beside search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("trailhead\n")
        let hit = elements(prefixed: "search.row.").firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "the demo search found nothing")
        // search.row.<chat ref>.<message id>; a ref never holds a dot.
        let messageID = try XCTUnwrap(hit.identifier.split(separator: ".").last)
        hit.tap()

        let anchor = element("message.\(messageID)")
        XCTAssertTrue(anchor.waitForExistence(timeout: 10), "the hit did not open")
        XCTAssertTrue(anchor.isHittable, "message \(messageID) is not on screen")
        XCTAssertTrue(hit.isHittable, "the results left the screen when the hit opened")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(becomesHittable(anchor), "message \(messageID) left the screen after turning the iPad")
        }
    }

    /// Forms keep a readable width on a wide screen instead of running edge to edge.
    func testFormsKeepAReadableWidth() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        self.app = app
        app.launch()
        app.signOutIfSignedIn()
        if element("signin.changeServer").waitForExistence(timeout: 2) {
            element("signin.changeServer").tap()
        }
        let address = app.textFields["connect.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            rotate(to: orientation)
            XCTAssertGreaterThan(app.frame.width, 700, "the app does not fill the iPad's screen")
            XCTAssertLessThanOrEqual(address.frame.width, 680, "the address field runs \(address.frame.width) pt wide")
        }
        rotate(to: .portrait)

        startDemo()
        tab(2).tap()
        let clearCache = app.buttons["settings.clearCache"]
        XCTAssertTrue(clearCache.waitForExistence(timeout: 10))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            rotate(to: orientation)
            XCTAssertLessThanOrEqual(clearCache.frame.width, 680, "a Settings row runs \(clearCache.frame.width) pt wide")
        }
    }

    private func chatRow(_ title: String) -> XCUIElement {
        elements(prefixed: "chat.row.").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    /// Turns the iPad and lets the layout settle.
    /// The thread places its message again once the rows rewrap, so give it a moment to come back.
    private func becomesHittable(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        return XCTWaiter().wait(for: [hittable], timeout: timeout) == .completed
    }

    private func rotate(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
    }
}
