import XCTest

/// What surrounds an open chat: its header, and the tabs, which leave a pushed chat the whole screen on an
/// iPhone and stay on an iPad. On the bundled demo, so it needs no server.
final class ChatScreenTests: DemoTestCase {
    func testTheTabsLeaveAChatAndComeBackWithTheListWhereItWas() throws {
        startDemo()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(elements(prefixed: "chat.row.").firstMatch.waitForExistence(timeout: 10))
        list.swipeUp(velocity: .slow)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let row = try XCTUnwrap(elements(prefixed: "chat.row.").matching(NSPredicate(format: "label CONTAINS 'Harbor Town'"))
            .allElementsBoundByIndex.first { $0.isHittable }, "Harbor Town is not on screen")
        let before = row.frame
        row.tap()
        XCTAssertTrue(elements(prefixed: "message.").firstMatch.waitForExistence(timeout: 10))
        if isPad {
            XCTAssertTrue(tab(1).isHittable, "the tabs left the iPad")
            return
        }
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.tab(1).exists || !self.tab(1).isHittable },
                                             object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "the tabs cover the chat")

        // Not `goBack()`: it waits for the first row, which this scrolled list has above the screen.
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Back did not return to the list")
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: tab(1))
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 5), .completed, "the tabs did not come back")
        XCTAssertEqual(row.frame.minY, before.minY, accuracy: 2, "the list moved while the chat was open")

        // Another tab and back: the list still stands where it was.
        tab(1).tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        tab(0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.frame.minY, before.minY, accuracy: 2, "the list moved while another tab was open")
    }

    func testATapAnywhereOnAVoiceRowPlaysIt() throws {
        startDemo()
        openChat(titled: "Weekend Hikers")
        // A chat row beside it on an iPad can say it too, after the chat's name.
        let voice = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Voice message'")).firstMatch
        XCTAssertTrue(scrollThreadClear(downTo: voice), "no voice message clear of the bars")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let atRest = voice.screenshot().pngRepresentation
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(voice.screenshot().pngRepresentation, atRest, "the row changes by itself, so a change proves nothing")
        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertNotEqual(voice.screenshot().pngRepresentation, atRest, "a tap beside the round button does nothing")
    }

    func testTheHeaderNamesTheChatAndItsSize() throws {
        startDemo()
        openChat(titled: "Weekend Hikers")
        let header = element("chat.header")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the chat has no header")
        let counted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Weekend Hikers' AND label MATCHES '.*[0-9]+ members.*'"), object: header)
        XCTAssertEqual(XCTWaiter().wait(for: [counted], timeout: 10), .completed, "the header says \(header.label)")
        XCTAssertTrue(app.navigationBars["Weekend Hikers"].exists, "the bar lost its title")
    }

    /// What scrolls under the header is hidden, not blurred: beside the title the bar has one colour.
    func testNoWordsShowThroughTheHeader() throws {
        startDemo()
        openChat(titled: "Weekend Hikers")
        let header = element("chat.header")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the chat has no header")
        for swipe in 0..<5 {
            let bar = app.navigationBars["Weekend Hikers"].frame
            // After the title the bar is empty.
            let start = header.frame.maxX + 12
            let beside = CGRect(x: start, y: bar.minY + 4, width: bar.maxX - 8 - start, height: bar.height - 8)
            XCTAssertGreaterThan(beside.width, 20, "no room beside the title at \(header.frame)")
            XCTAssertLessThanOrEqual(try spread(of: beside), 6, "something shows through at \(beside) after \(swipe) swipes")
            app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        }
    }

    /// The largest difference in one colour channel, from 0 to 255, inside a part of the screen.
    private func spread(of area: CGRect) throws -> Int {
        let image = XCUIScreen.main.screenshot().image
        let scale = image.scale
        let cut = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: area.minX * scale, y: area.minY * scale,
                                                                   width: area.width * scale, height: area.height * scale)))
        var bytes = [UInt8](repeating: 0, count: cut.width * cut.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: cut.width, height: cut.height, bitsPerComponent: 8,
                                              bytesPerRow: cut.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        return (0..<3).map { channel in
            let values = stride(from: channel, to: bytes.count, by: 4).map { Int(bytes[$0]) }
            return values.max()! - values.min()!
        }.max()!
    }
}
