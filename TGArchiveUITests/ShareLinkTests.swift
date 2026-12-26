import XCTest

/// The demo's share link: one chat, downloads off.
final class ShareLinkTests: DemoTestCase {
    func testShareLinkReadsItsChatWithDownloadsOff() throws {
        try launchSignedOut()
        signIn(token: Demo.shareToken)

        let rows = elements(prefixed: "chat.row.")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        let chats = try identifiers(prefixed: "chat.row.")
        XCTAssertEqual(chats.count, 1, "the demo's share link opens one chat: \(chats)")
        XCTAssertTrue(rows.firstMatch.label.contains("Weekend Hikers"), rows.firstMatch.label)

        openChat(titled: "Weekend Hikers")
        // Any tile on screen: the first one in the thread can sit above the screen, and an iPad's taller thread
        // holds more of them.
        let tiles = elements(containing: "Downloads are off for this login")
        for _ in 0..<20 where firstHittable(tiles) == nil {
            app.scrollViews.firstMatch.swipeDown()
        }
        XCTAssertNotNil(firstHittable(tiles), "no downloads-off tile in Weekend Hikers")
        // The thread holds photos, and none of them is offered: no thumbnail is ever asked for.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == 'Photo'")).firstMatch.exists)
        goBack()

        tab(2).tap()
        XCTAssertTrue(element("settings.noDownload").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings.signedInAs").label.contains("Hike photos"),
                      element("settings.signedInAs").label)
    }
}
