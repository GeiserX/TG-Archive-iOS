import XCTest
import Vision

/// The iPad layout (docs/DESIGN.md section 3.8), on the archive bundled in the app, so it needs no demo server.
/// iPad only: CI and scripts/mini-test.sh run it on an iPad simulator and leave it out on an iPhone. An
/// iPhone-only build runs on an iPad in a phone-sized window, and every test here fails there.
final class SplitLayoutTests: DemoTestCase {
    /// Whether the search field had the keyboard, at each step of the last row opened.
    private var focusTrace: [String] = []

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

    /// Accessibility labels contain the full title even when the visible text truncates.
    func testSidebarShowsTheFullHarborTownTitle() throws {
        try launchSignedOut()
        signIn(username: Demo.masterUsername, password: Demo.masterPassword)
        let row = chatRow("Harbor Town Weekly")
        for _ in 0..<6 where !(row.exists && row.isHittable) {
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(row.isHittable)

        let window = app.windows.firstMatch.frame
        let screen = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let scale = CGFloat(screen.width) / window.width
        let bounds = row.frame.intersection(window).offsetBy(dx: -window.minX, dy: -window.minY)
        let pixels = bounds.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let image = try XCTUnwrap(screen.cropping(to: pixels))
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        XCTAssertTrue(text.contains("Harbor Town") && text.contains("Weekly"), "visible row text: \(text)")
    }

    /// Turning the iPad keeps the open chat and its messages on screen.
    func testRotationKeepsTheOpenChat() throws {
        startDemo()
        openChat(titled: "Juniper")
        XCTAssertTrue(app.navigationBars["Juniper Vale"].exists, "the chat has no title")

        XCTAssertTrue(chatRow("Juniper").isSelected, "the open chat's row is not marked as selected")
        XCTAssertFalse(chatRow("Weekend Hikers").isSelected, "a chat that is not open is marked as selected")

        // What the reader looks at: the message across the middle of the thread.
        let middle = app.frame.midY
        let read = try XCTUnwrap(elements(prefixed: "message.").allElementsBoundByIndex
            .first { $0.frame.minY <= middle && $0.frame.maxY >= middle }?.identifier, "no message in the middle of the thread")

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(app.navigationBars["Juniper Vale"].exists, "another chat shows after turning the iPad")
            XCTAssertNotNil(firstHittable(elements(prefixed: "message.")), "the thread is blank after turning the iPad")
            XCTAssertTrue(app.frame.contains(CGPoint(x: element(read).frame.midX, y: element(read).frame.midY)),
                          "the thread lost its place after turning the iPad")
            XCTAssertTrue(chatRow("Weekend Hikers").isHittable, "the list left the screen after turning the iPad")
            XCTAssertTrue(chatRow("Juniper").isSelected, "the open chat's row lost its selection after turning the iPad")
        }
    }

    /// A second chat replaces the first in the detail column, messages and all.
    func testOpeningAnotherChatReplacesTheDetail() throws {
        startDemo()
        openChat(titled: "Juniper")
        let juniper = Set(try identifiers(prefixed: "message."))
        XCTAssertFalse(juniper.isEmpty)

        openChat(titled: "Weekend Hikers")
        XCTAssertTrue(app.navigationBars["Weekend Hikers"].waitForExistence(timeout: 10), "the detail kept its title")
        // The demo's chats have message ids of their own, so a message of both would be the old chat's.
        let deadline = Date().addingTimeInterval(10)
        var shown = Set(try identifiers(prefixed: "message."))
        while (shown.isEmpty || !shown.isDisjoint(with: juniper)) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            shown = Set(try identifiers(prefixed: "message."))
        }
        XCTAssertFalse(shown.isEmpty, "Weekend Hikers shows no message")
        XCTAssertTrue(shown.isDisjoint(with: juniper), "the detail still shows Juniper's messages")
        XCTAssertTrue(chatRow("Weekend Hikers").isSelected, "the new chat's row is not marked as selected")
        XCTAssertFalse(chatRow("Juniper").isSelected, "the old chat's row is still marked as selected")
    }

    /// Tapping the open chat's row again leaves the list where it is. The sidebar once kept that push for itself
    /// and showed the chat twice, side by side.
    func testTappingTheOpenChatAgainKeepsTheList() throws {
        startDemo()
        openChat(titled: "Weekend Hikers")
        for tap in 1...2 {
            chatRow("Weekend Hikers").tap()
            // A push takes a moment, and the list is still there while it runs.
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            XCTAssertTrue(chatRow("Juniper").isHittable, "the chat covered the list after tap \(tap)")
            XCTAssertEqual(app.navigationBars.matching(identifier: "Weekend Hikers").count, 1, "the chat shows twice")
        }
        openChat(titled: "Juniper")
        XCTAssertTrue(app.navigationBars["Juniper Vale"].waitForExistence(timeout: 10), "another chat did not open")
    }

    /// A photo stays open in the viewer while the iPad turns. The thread swaps its scroll view when its width
    /// changes, so the viewer must not belong to a row.
    func testPhotoViewerStaysOpenWhenTheIPadTurns() throws {
        startDemo()
        openChat(titled: "Weekend Hikers")
        try photoClearOfTheTabs().tap()
        let viewer = element("media.viewer.photo")
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the photo did not open")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portraitUpsideDown, .landscapeRight, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(viewer.exists, "the photo viewer closed when the iPad turned to \(orientation.rawValue)")
        }
        element("media.viewer.done").tap()
        XCTAssertTrue(chatRow("Weekend Hikers").waitForExistence(timeout: 10))
    }

    /// A search hit opens beside the results, at its message, and stays there when the window changes width. The
    /// keyboard closes for it, and the search stays as it was: the field opens it again, and another hit closes it.
    func testSearchHitOpensBesideTheResults() throws {
        // Without Return, which closes the keyboard by itself.
        let (hit, first) = try openSearchHit(typing: "trailhead")
        XCTAssertTrue(becomesCentred(first),
                      "\(first.identifier) is not in the middle of the thread: \(placement(of: first))")
        assertKeyboardClosed(after: hit)
        XCTAssertTrue(hit.isHittable, "the results left the screen when the hit opened")
        let field = app.searchFields.firstMatch
        XCTAssertEqual(field.value as? String, "trailhead", "the search lost its word")

        field.tap()
        XCTAssertTrue(hasFocus(field), "a tap in the search field does not open the keyboard any more")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard on the screen to close")
        // The next hit in the same chat: a new thread at another message.
        let chat = hit.identifier.split(separator: ".").dropLast().joined(separator: ".")
        let second = elements(prefixed: chat + ".").element(boundBy: 1)
        let secondMessage = try open(second)
        XCTAssertTrue(becomesCentred(secondMessage),
                      "\(secondMessage.identifier) is not in the middle of the thread: \(placement(of: secondMessage))")
        assertKeyboardClosed(after: second)
        XCTAssertTrue(second.isSelected, "the open hit's row is not marked as selected")
        XCTAssertFalse(hit.isSelected, "the first hit's row is still marked as selected")

        let anchor = try open(hit)
        XCTAssertTrue(becomesCentred(anchor),
                      "\(anchor.identifier) is not in the middle on its second visit: \(placement(of: anchor))")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation)
            XCTAssertTrue(becomesCentred(anchor),
                          "\(anchor.identifier) is not in the middle after turning the iPad: \(placement(of: anchor))")
        }
    }

    /// A chat opened from the filtered list closes the keyboard, the first time and when it is open already. The word and
    /// the filtered list stay. A forum opens in the sidebar, and the keyboard does not come back with the list after it.
    func testChatFromTheFilteredListClosesTheKeyboard() throws {
        startDemo()
        let rows = elements(prefixed: "chat.row.")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(rows.count, 1)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // Without Return, which closes the keyboard by itself.
        // Weekend Hikers and the forum Maker Space.
        field.typeText("ke")
        let filtered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: rows)
        XCTAssertEqual(XCTWaiter().wait(for: [filtered], timeout: 15), .completed, "the list is not filtered")

        let row = chatRow("Weekend Hikers")
        let message = elements(prefixed: "message.").firstMatch
        for visit in ["the first time", "when it is open already"] {
            XCTAssertTrue(hasFocus(field), "the search field has no keyboard to close, \(visit)")
            tap(row, toShow: message)
            XCTAssertTrue(app.navigationBars["Weekend Hikers"].waitForExistence(timeout: 10), "the chat did not open")
            assertKeyboardClosed(after: row)
            XCTAssertTrue(row.isHittable, "the chat covers the list, \(visit)")
            XCTAssertTrue(row.isSelected, "the open chat's row is not marked as selected, \(visit)")
            XCTAssertEqual(rows.count, 2, "the list lost its filter, \(visit)")
            XCTAssertEqual(row.elementType, .button, "VoiceOver does not read the row as a button, \(visit)")
            XCTAssertEqual(field.value as? String, "ke", "the search lost its word, \(visit)")
            field.tap()
        }
        XCTAssertTrue(hasFocus(field), "a tap in the search field does not open the keyboard any more")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard on the screen to close")

        tap(chatRow("Maker Space"), toShow: elements(prefixed: "topic.row.").firstMatch)
        assertNoKeyboard(over: "the forum")
        try goBackInTheSidebar(from: "Maker Space")
        assertKeyboardStaysClosed()
        XCTAssertEqual(rows.count, 2, "the list lost its filter after the forum")
        XCTAssertEqual(field.value as? String, "ke", "the search lost its word after the forum")
        field.tap()
        XCTAssertTrue(hasFocus(field), "a tap in the search field does not open the keyboard after the forum")

        // Return closes the keyboard, so nothing gives it back, and the next tap in the field is the user's.
        field.typeText("\n")
        XCTAssertFalse(searchGetsFocus(), "Return did not close the keyboard")
        tap(chatRow("Maker Space"), toShow: elements(prefixed: "topic.row.").firstMatch)
        assertNoKeyboard(over: "the forum")
        try goBackInTheSidebar(from: "Maker Space")
        assertKeyboardStaysClosed()
        field.tap()
        XCTAssertTrue(hasFocus(field), "a tap in the search field does not open a keyboard that the user had closed")
    }

    /// Turning the iPad again and again with a thread open never freezes the app. A lazy stack that rewrapped its
    /// rows inside the rotation's layout pass once looped there for good, on a slow simulator.
    func testTurningAThreadAgainAndAgainKeepsTheAppResponsive() throws {
        let (_, anchor) = try openSearchHit()
        for turn in 0..<8 {
            rotate(to: turn.isMultiple(of: 2) ? .landscapeLeft : .portrait)
            XCTAssertTrue(app.navigationBars["Weekend Hikers"].exists, "the thread is gone after turn \(turn + 1)")
        }
        XCTAssertTrue(becomesCentred(anchor),
                      "\(anchor.identifier) is not in the middle after 8 turns: \(placement(of: anchor))")
    }

    /// Forms keep a readable width on a wide screen instead of running edge to edge.
    func testFormsKeepAReadableWidth() throws {
        let app = XCUIApplication.english()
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
            let title = element("settings.title")
            XCTAssertTrue(title.exists, "Settings has no title")
            XCTAssertLessThan(abs(title.frame.minX - clearCache.frame.minX), 24, "the title is not in line with the cards")
        }
    }

    func testSignInStaysAboveTheLandscapeKeyboard() throws {
        try launchSignedOut()
        openSignIn()
        rotate(to: .landscapeLeft)

        let username = app.textFields["signin.username"]
        let password = app.secureTextFields["signin.password"]
        for _ in 0..<4 where !(username.exists && username.isHittable) {
            app.collectionViews.firstMatch.swipeUp()
        }
        replaceText(in: username, with: Demo.viewerUsername)
        username.typeText("\n")
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        password.typeText("not-the-demo-password")

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let submit = app.buttons["signin.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY + 1,
                                 "Sign In at \(submit.frame) is behind the keyboard at \(keyboard.frame)")
        XCTAssertTrue(submit.isHittable, "Sign In is unreachable while entering a password")
        submit.tap()
        XCTAssertTrue(element("banner.message").waitForExistence(timeout: 10), "Sign In did not submit")
    }

    /// The username field is tapped where the form opens, with no scroll by hand: that is where Sign In covered half
    /// of it and hid the password.
    func testAccountFieldsStayWholeAboveTheLandscapeKeyboard() throws {
        try launchSignedOut()
        openSignIn()
        rotate(to: .landscapeLeft)

        let username = app.textFields["signin.username"]
        let password = app.secureTextFields["signin.password"]
        username.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        assertWhole([username, password], while: "the username has the keyboard")

        username.typeText("\n")
        assertWhole([password], while: "the password has the keyboard")
        password.typeText("not-the-demo-password")
        assertWhole([password], while: "a password is typed")
    }

    /// Fails unless every field settles whole between the navigation bar and Sign In, with Sign In above the keyboard.
    private func assertWhole(_ fields: [XCUIElement], while state: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let submit = app.buttons["signin.submit"]
        func problem() -> String? {
            let top = app.navigationBars.firstMatch.frame.maxY, keyboard = app.keyboards.firstMatch
            guard keyboard.exists, submit.exists else { return "no keyboard or no Sign In" }
            guard submit.frame.maxY <= keyboard.frame.minY + 1 else {
                return "Sign In at \(submit.frame) is behind the keyboard at \(keyboard.frame)"
            }
            for field in fields {
                guard field.exists else { return "\(field) is not on screen" }
                let frame = field.frame
                if frame.isEmpty || frame.minY < top || frame.maxY > submit.frame.minY {
                    return "\(field) at \(frame) is not whole between \(top) and Sign In at \(submit.frame)"
                }
            }
            return nil
        }
        let deadline = Date().addingTimeInterval(5)
        var found = problem()
        while found != nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            found = problem()
        }
        XCTAssertNil(found, "while \(state)", file: file, line: line)
    }

    func testShareLinkFieldAndSignInStayVisibleWhenTurningWithTheKeyboardOpen() throws {
        try launchSignedOut()
        openSignIn()
        app.segmentedControls.buttons["Share link"].tap()
        let token = element("signin.token")
        XCTAssertTrue(token.isHittable)
        token.tap()
        token.typeText("synthetic-token")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))

        rotate(to: .landscapeLeft)

        let keyboard = app.keyboards.firstMatch
        let submit = app.buttons["signin.submit"]
        XCTAssertTrue(keyboard.exists, "the keyboard closed during the turn")
        XCTAssertTrue(token.isHittable,
                      "the token field at \(token.frame) is unreachable with Sign In at \(submit.frame) and keyboard at \(keyboard.frame)")
        XCTAssertTrue(submit.isHittable, "Sign In is unreachable")
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY + 1,
                                 "Sign In at \(submit.frame) is behind the keyboard at \(keyboard.frame)")
        XCTAssertLessThanOrEqual(token.frame.maxY, submit.frame.minY,
                                 "the token field at \(token.frame) is behind Sign In at \(submit.frame)")
        XCTAssertGreaterThanOrEqual(token.frame.minY, app.navigationBars.firstMatch.frame.maxY,
                                    "the token field is behind the navigation bar")

        app.typeText("-continued")
        XCTAssertEqual(token.value as? String, "synthetic-token-continued")
    }

    /// Searches the demo for "trailhead" and opens the first hit beside the results. Returns the hit's row and its
    /// message in the thread.
    private func openSearchHit(typing text: String = "trailhead\n") throws -> (hit: XCUIElement, message: XCUIElement) {
        startDemo()
        tab(1).tap()
        XCTAssertTrue(element("search.detail.empty").waitForExistence(timeout: 10), "no empty detail beside search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        let hit = elements(prefixed: "search.row.").firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 10), "the demo search found nothing")
        // Return closes the keyboard by itself.
        if !text.hasSuffix("\n") { XCTAssertTrue(hasFocus(field), "the search field has no keyboard to close") }
        return (hit, try open(hit))
    }

    /// Taps a hit and returns its message in the thread.
    private func open(_ hit: XCUIElement) throws -> XCUIElement {
        // search.row.<chat ref>.<message id>; a ref never holds a dot.
        let messageID = try XCTUnwrap(hit.identifier.split(separator: ".").last)
        let message = element("message.\(messageID)")
        tap(hit, toShow: message)
        return message
    }

    /// False also where no search field shows, as beside a forum's topics.
    private var searchHasFocus: Bool {
        let field = app.searchFields.firstMatch
        return field.exists && hasFocus(field)
    }

    /// Taps a row and waits for what it opens: a message, or a forum's topic. Notes whether the search field has the
    /// keyboard on the way.
    private func tap(_ row: XCUIElement, toShow opened: XCUIElement, line: UInt = #line) {
        focusTrace = ["before the tap: \(searchHasFocus)"]
        row.tap()
        focusTrace.append("after it: \(searchHasFocus)")
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "the row opened nothing", line: line)
        focusTrace.append("on what it opened: \(searchHasFocus)")
    }

    /// Checks that the field has let go of the keyboard. The trace says which way it failed: false before a last
    /// true means that iOS gave the focus back. True all along means that nothing closed it, or that the focus was back
    /// before the first look. A row that is not selected means that the app did not take the tap as a chat that opened.
    private func assertKeyboardClosed(after row: XCUIElement, line: UInt = #line) {
        let isOpen = searchGetsFocus()
        XCTAssertTrue(app.searchFields.firstMatch.exists, "the search field is gone", line: line)
        XCTAssertFalse(isOpen, "the keyboard is open over the chat. Focus in the search field, "
            + (focusTrace + ["at the check: \(isOpen)", "row selected: \(row.isSelected)"]).joined(separator: ", "),
            line: line)
    }

    /// Whether the field has the keyboard now or gets it in the next 1.5 seconds: iOS can give the focus back late.
    private func searchGetsFocus() -> Bool {
        let deadline = Date().addingTimeInterval(1.5)
        repeat {
            if searchHasFocus { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return searchHasFocus
    }

    /// The keyboard itself: the search field is not on every screen. It goes, and does not come back in the next 1.5 seconds.
    private func assertNoKeyboard(over screen: String, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "the keyboard is open over \(screen)", line: line)
        XCTAssertFalse(keyboard.waitForExistence(timeout: 1.5), "the keyboard came back over \(screen)", line: line)
    }

    private func goBackInTheSidebar(from title: String, line: UInt = #line) throws {
        // The bar can hold the sidebar's button too; Back is the first from the left.
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "\(title) did not open in the sidebar", line: line)
        try XCTUnwrap(bar.buttons.allElementsBoundByIndex.min { $0.frame.minX < $1.frame.minX }, "no Back button", line: line).tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10), "Back did not leave \(title)", line: line)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "Back did not return to the list", line: line)
    }

    /// Checks that the keyboard does not come back over the list.
    private func assertKeyboardStaysClosed(line: UInt = #line) {
        let isBack = searchGetsFocus()
        XCTAssertFalse(isBack, "the keyboard came back over the list. Focus in the search field, "
            + (focusTrace + ["after going back: \(isBack)"]).joined(separator: ", "), line: line)
    }

    private func chatRow(_ title: String) -> XCUIElement {
        elements(prefixed: "chat.row.").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    /// The thread places its message again once the rows rewrap, so give it a moment. Centred means fully on
    /// screen with its middle in the middle half of the thread, clear of the edges and the Jump to Latest button, and
    /// at rest there: in the same place at two looks in a row.
    private func becomesCentred(_ message: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var last: CGRect?
        repeat {
            let frame = message.exists ? centredFrame(of: message) : nil
            // Asked last, and only of a message at rest in the middle: `isHittable` fails the test by itself, instead of
            // answering false, for an element whose frame leaves nothing to tap, as while the thread still places it.
            if let frame, frame == last, message.isHittable { return true }
            last = frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return false
    }

    private func centredFrame(of message: XCUIElement) -> CGRect? {
        let thread = threadFrame(of: message)
        let frame = message.frame
        let isCentred = !frame.isEmpty && frame.minY >= thread.minY && frame.maxY <= thread.maxY
            && frame.midY >= thread.minY + thread.height / 4 && frame.midY <= thread.maxY - thread.height / 4
        return isCentred ? frame : nil
    }

    private func threadFrame(of message: XCUIElement) -> CGRect {
        app.scrollViews.containing(.any, identifier: message.identifier).firstMatch.frame
    }

    private func placement(of message: XCUIElement) -> String {
        message.exists ? "message \(message.frame), thread \(threadFrame(of: message))" : "message gone"
    }
}
