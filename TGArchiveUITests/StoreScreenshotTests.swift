import XCTest

/// The App Store screenshots, from the demo's invented archive only, in portrait. They need a 6.9-inch iPhone
/// (1320 x 2868 pixels) or a 13-inch iPad (2064 x 2752 pixels). With `TGARCHIVE_SCREENSHOT_DIR` set the PNGs are
/// written there and another screen size fails; without it the test skips on other screens and keeps the shots
/// as attachments in the result bundle.
final class StoreScreenshotTests: DemoTestCase {
    static let phoneSize = CGSize(width: 1320, height: 2868)
    static let padSize = CGSize(width: 2064, height: 2752)

    private var directory: URL?
    private var index = 0

    func testStoreScreenshots() throws {
        XCUIDevice.shared.orientation = .portrait
        try launchSignedOut()
        let size = Self.pixelSize(XCUIScreen.main.screenshot())
        let (storeSize, device) = isPad ? (Self.padSize, "a 13-inch iPad (2064 x 2752 px)")
            : (Self.phoneSize, "a 6.9-inch iPhone (1320 x 2868 px)")
        directory = Demo.env("TGARCHIVE_SCREENSHOT_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) }
        if size != storeSize {
            if directory != nil {
                XCTFail("store screenshots need \(device), this one is \(size)")
            }
            throw XCTSkip("store screenshots need \(device), this one is \(size)")
        }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        signIn(username: Demo.masterUsername, password: Demo.masterPassword)
        if isPad {
            try padScreenshots()
        } else {
            try phoneScreenshots()
        }
    }

    /// The iPhone set: the chat list, a thread, a photo, a location card, search results.
    private func phoneScreenshots() throws {
        // The chat list, with its avatars loaded.
        XCTAssertTrue(elements(prefixed: "chat.row.").firstMatch.waitForExistence(timeout: 20))
        settle()
        shoot("chats")

        // A thread with a poll, a voice note and its transcript. The nearest photo is two stickers further on,
        // below the screen, so it gets its own shot in the viewer.
        openChat(titled: "Weekend Hikers")
        let poll = elements(containing: "Where should we go next Sunday?").firstMatch
        XCTAssertTrue(scrollThread(downUntil: poll), "no poll in Weekend Hikers")
        settle()
        shoot("thread")
        let photos = app.buttons.matching(NSPredicate(format: "label == 'Photo'"))
        for _ in 0..<4 where firstHittable(photos) == nil {
            app.scrollViews.firstMatch.swipeUp()
        }
        let photo = try XCTUnwrap(firstHittable(photos), "no photo after the poll")

        // The photo, full screen.
        photo.tap()
        XCTAssertTrue(element("media.viewer.photo").waitForExistence(timeout: 20))
        settle()
        shoot("photo")
        element("media.viewer.done").tap()
        goBack()

        // A venue card in a private chat.
        openChat(titled: "Juniper")
        let venue = elements(containing: "Elm Street Bakery").firstMatch
        XCTAssertTrue(scrollThread(downUntil: venue), "no venue in Juniper")
        // Bring the card to the upper third, so the location and live location under it show too. Hold at the end
        // of the drag so the thread does not fling on.
        let screen = app.frame
        let shift = min(max((venue.frame.minY - screen.minY) / screen.height - 0.22, -0.4), 0.4)
        if abs(shift) > 0.05 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + shift / 2))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 - shift / 2))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        XCTAssertTrue(venue.isHittable, "the venue card left the screen")
        settle()
        shoot("location")
        goBack()

        // Search results across every chat.
        tab(1).tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("trail\n")
        XCTAssertTrue(elements(prefixed: "search.row.").firstMatch.waitForExistence(timeout: 20))
        settle()
        shoot("search")
    }

    /// The iPad set, each with the list beside what it opened: a thread with photos, a photo, a chat with
    /// location cards, search results with a hit open, a forum's topics with a topic open.
    private func padScreenshots() throws {
        XCTAssertTrue(elements(prefixed: "chat.row.").firstMatch.waitForExistence(timeout: 20))
        openChat(titled: "Weekend Hikers")
        settle()
        shoot("chats")

        // The newest photo in the thread, full screen.
        let photos = app.buttons.matching(NSPredicate(format: "label == 'Photo'"))
        for _ in 0..<6 where firstHittable(photos) == nil {
            app.scrollViews.firstMatch.swipeDown()
        }
        try XCTUnwrap(firstHittable(photos), "no photo in Weekend Hikers").tap()
        XCTAssertTrue(element("media.viewer.photo").waitForExistence(timeout: 20))
        settle()
        shoot("photo")
        element("media.viewer.done").tap()

        // A private chat with a venue, a location and a live location.
        openChat(titled: "Juniper")
        let venue = elements(containing: "Elm Street Bakery").firstMatch
        XCTAssertTrue(scrollThread(downUntil: venue), "no venue in Juniper")
        settle()
        shoot("location")

        // Search results, with a hit open at its message.
        tab(1).tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("trail\n")
        let hit = elements(prefixed: "search.row.").firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 20))
        hit.tap()
        XCTAssertTrue(elements(prefixed: "message.").firstMatch.waitForExistence(timeout: 20))
        settle()
        shoot("search")

        // A forum's topics, with one topic open.
        tab(0).tap()
        let forum = elements(prefixed: "chat.row.").matching(NSPredicate(format: "label CONTAINS 'Maker Space'"))
            .firstMatch
        XCTAssertTrue(forum.waitForExistence(timeout: 10), "no Maker Space forum")
        forum.tap()
        let topic = elements(prefixed: "topic.row.").firstMatch
        XCTAssertTrue(topic.waitForExistence(timeout: 20), "Maker Space shows no topic")
        topic.tap()
        XCTAssertTrue(elements(prefixed: "message.").firstMatch.waitForExistence(timeout: 20))
        settle()
        shoot("topics")
    }

    /// Lets thumbnails and avatars arrive and animations end.
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    private func shoot(_ name: String) {
        index += 1
        let fileName = String(format: "%02d-%@", index, name)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = fileName
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory else { return }
        let url = directory.appendingPathComponent("\(fileName).png")
        XCTAssertNoThrow(try screenshot.pngRepresentation.write(to: url), "could not write \(url.path)")
    }

    static func pixelSize(_ screenshot: XCUIScreenshot) -> CGSize {
        let image = screenshot.image
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }
}
