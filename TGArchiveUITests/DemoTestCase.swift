import XCTest

/// The demo server the UI tests read (scripts/demo-server.sh). The logins are the public demo constants of the
/// server project's generator, and each can be overridden from the environment.
enum Demo {
    static var url: String? { env("TGARCHIVE_DEMO_URL") }
    static var masterUsername: String { env("TGARCHIVE_DEMO_USERNAME") ?? "admin" }
    static var masterPassword: String { env("TGARCHIVE_DEMO_PASSWORD") ?? "demo-admin-not-a-secret" }
    static let viewerUsername = "family"
    static var viewerPassword: String { env("TGARCHIVE_DEMO_VIEWER_PASSWORD") ?? "demo-viewer-not-a-secret" }
    static var shareToken: String { env("TGARCHIVE_DEMO_SHARE_TOKEN") ?? "demo-share-link-not-a-secret" }

    static func env(_ name: String) -> String? {
        let value = ProcessInfo.processInfo.environment[name] ?? ""
        return value.isEmpty ? nil : value
    }
}

/// A UI test against the live demo server. Each test starts signed out and ends signed out, so it never leaves
/// a server session behind (each user holds at most ten). Every test signs in once at most: sign-in and
/// share-link sign-in share a limit of 15 attempts per client IP in 5 minutes.
@MainActor
class DemoTestCase: XCTestCase {
    var app: XCUIApplication!
    var demoURL = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches the app signed out against the demo, and signs out again when the test ends, however it ends.
    /// Called first by every test; it skips the test when no demo server is set.
    func launchSignedOut() throws {
        guard let url = Demo.url else {
            throw XCTSkip("TGARCHIVE_DEMO_URL is not set; start the demo with scripts/demo-server.sh")
        }
        demoURL = url
        let app = XCUIApplication.english()
        self.app = app
        addTeardownBlock { @MainActor in
            // A fresh launch leaves whatever screen a failure stopped on, then the session is ended.
            app.launch()
            app.signOutIfSignedIn()
        }
        app.launch()
        app.signOutIfSignedIn()
    }

    /// Opens the archive bundled in the app with "Try the Demo". It needs no demo server.
    func startDemo(file: StaticString = #filePath, line: UInt = #line) {
        let app = XCUIApplication.english()
        self.app = app
        app.launch()
        app.signOutIfSignedIn()
        if element("signin.changeServer").waitForExistence(timeout: 2) {
            element("signin.changeServer").tap()
        }
        XCTAssertTrue(element("connect.address").waitForExistence(timeout: 10), "no connect screen",
                      file: file, line: line)
        // On a short screen the button is below the fold, where the form has not made its row yet.
        let demo = app.buttons["connect.demo"]
        for _ in 0..<4 where !(demo.exists && demo.isHittable) {
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(demo.waitForExistence(timeout: 5), "no Try the Demo button", file: file, line: line)
        demo.tap()
        XCTAssertTrue(element("demo.banner").waitForExistence(timeout: 10), "the demo is not labelled",
                      file: file, line: line)
    }

    // MARK: Elements

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    func elements(prefixed prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    func elements(containing text: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
    }

    /// True on an iPad, where a chat opens beside the list and the tabs sit at the top.
    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The Chats (0), Search (1) or Settings (2) tab.
    func tab(_ index: Int) -> XCUIElement { app.tabButton(index) }

    /// Waits until one of the elements exists and returns it.
    @discardableResult
    func waitForAny(_ candidates: [XCUIElement], timeout: TimeInterval = 20,
                    file: StaticString = #filePath, line: UInt = #line) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let found = candidates.first(where: { $0.exists }) { return found }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        XCTFail("none of \(candidates.map(\.description)) appeared within \(Int(timeout)) s", file: file, line: line)
        return nil
    }

    /// The ids of the elements whose identifier starts with `prefix`, in screen order, without repeats. All from one
    /// look at the app: a list lets go of rows off screen, and asking for each one in turn fails for one that left.
    func identifiers(prefixed prefix: String) throws -> [String] {
        func all(in element: any XCUIElementSnapshot) -> [String] {
            [element.identifier] + element.children.flatMap(all)
        }
        var seen = Set<String>()
        return all(in: try app.snapshot()).filter { $0.hasPrefix(prefix) && seen.insert($0).inserted }
    }

    // MARK: Session

    /// Connects to the demo server and opens its sign-in screen.
    func openSignIn(file: StaticString = #filePath, line: UInt = #line) {
        waitForAny([element("connect.address"), element("signin.submit")], file: file, line: line)
        if element("signin.changeServer").exists {
            element("signin.changeServer").tap()
        }
        let address = app.textFields["connect.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10), file: file, line: line)
        replaceText(in: address, with: demoURL)
        app.buttons["connect.continue"].tap()
        XCTAssertTrue(element("signin.submit").waitForExistence(timeout: 20), "the demo server did not answer",
                      file: file, line: line)
        let url = URL(string: demoURL)
        // Without the port when it is the scheme's own, as the app shows it.
        let port = url?.port.flatMap { $0 == (url?.scheme == "https" ? 443 : 80) ? nil : String($0) }
        let shown = [url?.host(), port].compactMap(\.self).joined(separator: ":")
        XCTAssertEqual(element("signin.server").label, shown, file: file, line: line)
    }

    /// Signs in with a username and password and fails unless the archive opens.
    func signIn(username: String, password: String, file: StaticString = #filePath, line: UInt = #line) {
        openSignIn(file: file, line: line)
        app.segmentedControls.buttons["Account"].tap()
        replaceText(in: app.textFields["signin.username"], with: username)
        replaceText(in: app.secureTextFields["signin.password"], with: password)
        submitSignIn(file: file, line: line)
    }

    /// Signs in with a share link and fails unless the archive opens.
    func signIn(token: String, file: StaticString = #filePath, line: UInt = #line) {
        openSignIn(file: file, line: line)
        app.segmentedControls.buttons["Share link"].tap()
        let field = app.textViews["signin.token"].exists ? app.textViews["signin.token"] : app.textFields["signin.token"]
        replaceText(in: field, with: token)
        submitSignIn(file: file, line: line)
    }

    private func submitSignIn(file: StaticString, line: UInt) {
        let submit = app.buttons["signin.submit"]
        XCTAssertTrue(submit.isEnabled, "the sign-in button is disabled", file: file, line: line)
        submit.tap()
        let banner = element("banner.message")
        waitForAny([tab(2), banner], file: file, line: line)
        XCTAssertTrue(tab(2).exists, "not signed in: \(banner.exists ? banner.label : "no tabs")",
                      file: file, line: line)
    }

    // MARK: Input and scrolling

    /// Clears a text field and types `text` into it.
    func replaceText(in field: XCUIElement, with text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no field \(field)", file: file, line: line)
        // Tap after the last character, so the deletes below clear everything. A tap made while the screen is
        // still settling can be lost, so tap until the field has the keyboard focus.
        for _ in 0..<5 where !hasFocus(field) {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            _ = field.waitForExistence(timeout: 0.5)
        }
        XCTAssertTrue(hasFocus(field), "\(field) never took the keyboard focus", file: file, line: line)
        let current = field.value as? String ?? ""
        if !current.isEmpty && current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

    func hasFocus(_ field: XCUIElement) -> Bool {
        field.value(forKey: "hasKeyboardFocus") as? Bool ?? false
    }

    /// The frames of the navigation bars and the tabs.
    private var bars: [CGRect] {
        let tabBar = app.tabBars.firstMatch
        let tabs = tabBar.exists ? [tabBar.frame] : (0..<3).map { tab($0) }.filter(\.exists).map(\.frame)
        return tabs + app.navigationBars.allElementsBoundByIndex.map(\.frame)
    }

    /// All of the element is on screen, under the bars at the top and over those at the bottom. `isHittable` alone is also
    /// true for a row that rests behind the navigation bar, or above it, and the tap then misses the row.
    func isClearOfTheBars(_ target: XCUIElement) -> Bool {
        guard target.exists else { return false }
        let frame = target.frame
        let window = app.windows.firstMatch.frame
        // On an iPad the bar of the other column does not count.
        let beside = bars.filter { !$0.isEmpty && $0.minX < frame.maxX && $0.maxX > frame.minX }
        return !frame.isEmpty && window.contains(frame) && target.isHittable
            && beside.allSatisfy { $0.midY < window.midY ? frame.minY >= $0.maxY : frame.maxY <= $0.minY }
    }

    /// Swipes down (towards older messages) until `target` is there, then drags it clear of the bars. A swipe stops
    /// somewhere else each time, so the last part is a drag that holds at its end and moves the thread no further.
    func scrollThreadClear(downTo target: XCUIElement, attempts: Int = 12) -> Bool {
        for _ in 0..<attempts {
            if isClearOfTheBars(target) { return true }
            let window = app.windows.firstMatch.frame
            guard target.exists, target.frame.intersects(window) else {
                app.scrollViews.firstMatch.swipeDown()
                continue
            }
            dragThread(down: (window.midY - target.frame.midY) / window.height)
        }
        return isClearOfTheBars(target)
    }

    /// Drags the thread down by a share of the screen's height, up with a negative one, 0.4 at most. It holds at the end,
    /// so the thread does not fling on.
    func dragThread(down share: CGFloat) {
        let way = min(max(share, -0.4), 0.4)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 - way / 2))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + way / 2))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
    }

    /// Swipes down (towards older messages) until `target` is on screen.
    @discardableResult
    func scrollThread(downUntil target: XCUIElement, attempts: Int = 20) -> Bool {
        var left = attempts
        while !(target.exists && target.isHittable) && left > 0 {
            app.scrollViews.firstMatch.swipeDown()
            left -= 1
        }
        return target.exists && target.isHittable
    }

    /// Scrolls an open thread up until the oldest message stays first: no older page comes any more. Returns the
    /// identifier of that first message, so a caller can check it is the chat's oldest and not the oldest of a
    /// page that never asked for the one before it.
    @discardableResult
    func scrollThreadToTop(file: StaticString = #filePath, line: UInt = #line) -> String? {
        let messages = elements(prefixed: "message.")
        XCTAssertTrue(messages.firstMatch.waitForExistence(timeout: 20), "the thread shows no message",
                      file: file, line: line)
        var top = messages.firstMatch.identifier
        var unchanged = 0
        for _ in 0..<60 {
            app.scrollViews.firstMatch.swipeDown(velocity: .fast)
            let now = messages.firstMatch.identifier
            unchanged = now == top ? unchanged + 1 : 0
            top = now
            if unchanged == 2 {
                XCTAssertFalse(element("banner.message").exists,
                               "an older page failed: \(element("banner.message").label)", file: file, line: line)
                return top
            }
        }
        XCTFail("the thread never reached its first message", file: file, line: line)
        return nil
    }

    /// Opens the chat whose row shows `title`.
    func openChat(titled title: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = elements(prefixed: "chat.row.").matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no chat \(title)", file: file, line: line)
        row.tap()
        XCTAssertTrue(elements(prefixed: "message.").firstMatch.waitForExistence(timeout: 20),
                      "\(title) shows no message", file: file, line: line)
    }

    /// Leaves an open chat for the list, and fails unless the list comes back. On an iPad the chat sits beside the
    /// list, so there is nothing to leave.
    func goBack(file: StaticString = #filePath, line: UInt = #line) {
        guard !isPad else { return }
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        // A banner over the navigation bar once took the Back tap and the chat stayed open.
        let rows = elements(prefixed: "chat.row.")
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: rows.firstMatch)
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 10), .completed, "Back did not return to the chat list",
                       file: file, line: line)
    }

    /// Turns the device and lets the layout settle. It fails unless the app's window turned too: a
    /// simulator can stop turning its screen, and a test that turned nothing would pass without checking anything.
    func rotate(to orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        guard orientation.isPortrait || orientation.isLandscape else { return }
        let deadline = Date().addingTimeInterval(5)
        var window = app.windows.firstMatch.frame
        while (window.width > window.height) != orientation.isLandscape && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            window = app.windows.firstMatch.frame
        }
        XCTAssertEqual(window.width > window.height, orientation.isLandscape,
                       "the app's window \(window.size) did not turn to \(orientation.rawValue)", file: file, line: line)
    }

    /// Finds a photo fully inside the thread viewport and clear of the bars. Waits for it to stop moving so
    /// the tap lands at the checked point when the thread places its first page.
    func photoClearOfTheTabs(file: StaticString = #filePath, line: UInt = #line) throws -> XCUICoordinate {
        let window = app.windows.firstMatch
        let thread = app.scrollViews.containing(NSPredicate(format: "identifier BEGINSWITH 'message.'")).firstMatch
        let photos = thread.buttons.matching(NSPredicate(format: "label == 'Photo'"))
        func clearFrame() -> CGRect? {
            let viewport = thread.frame.intersection(window.frame)
            let bars = self.bars
            for photo in photos.allElementsBoundByIndex {
                let frame = photo.frame
                if !frame.isEmpty, viewport.contains(frame), !bars.contains(where: { $0.intersects(frame) }),
                   photo.isHittable {
                    return frame
                }
            }
            return nil
        }
        var settledFrame: CGRect?
        for attempt in 0...8 {
            let before = clearFrame()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            let after = clearFrame()
            if let before, before == after {
                settledFrame = before
                break
            }
            if before == nil, after == nil, attempt < 8 { thread.swipeDown() }
        }
        let frame = try XCTUnwrap(settledFrame, "no settled photo clear of the bars", file: file, line: line)
        let origin = window.frame.origin
        return window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.midY - origin.y))
    }

    /// The first element of `query` that is on screen.
    func firstHittable(_ query: XCUIElementQuery) -> XCUIElement? {
        // XCTest can fail the test on a question about an element far off the screen.
        query.allElementsBoundByIndex.first { $0.exists && app.frame.intersects($0.frame) && $0.isHittable }
    }
}

extension XCUIApplication {
    /// The app in English, not launched yet.
    static func english() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.keepLogOutOfTheTest()
        return app
    }

    /// xcodebuild copies the app's log to stderr. XCTest looks for elements on the app's main thread and logs there, so on
    /// a busy Mac the app stood still for seconds while it wrote.
    func keepLogOutOfTheTest() {
        launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
    }

    /// The Chats (0), Search (1) or Settings (2) tab. An iPhone shows them in a tab bar, found by position, since
    /// a launch without the English arguments may be in Spanish. An iPad shows them at the top, where they are
    /// not a tab bar but plain buttons, found by their English or Spanish name.
    func tabButton(_ index: Int) -> XCUIElement {
        let tabBar = tabBars.firstMatch
        if tabBar.exists { return tabBar.buttons.element(boundBy: index) }
        let names = [["Chats"], ["Search", "Buscar"], ["Settings", "Ajustes"]][index]
        return buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch
    }

    /// Ends the session when the app opened signed in, and returns whether it did. The app is then on the
    /// sign-in screen; a fresh launch shows the connect screen.
    @discardableResult
    func signOutIfSignedIn(file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let settingsTab = tabButton(2)
        let deadline = Date().addingTimeInterval(20)
        let screens = [settingsTab, descendants(matching: .any)["connect.address"].firstMatch,
                       descendants(matching: .any)["signin.submit"].firstMatch]
        while !screens.contains(where: { $0.exists }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(screens.contains(where: { $0.exists }), "the app shows no known screen", file: file, line: line)
        guard settingsTab.exists else { return false }
        settingsTab.tap()
        let signOut = descendants(matching: .any)["settings.signOut"].firstMatch
        XCTAssertTrue(signOut.waitForExistence(timeout: 10), file: file, line: line)
        for _ in 0..<8 where !signOut.isHittable {
            collectionViews.firstMatch.swipeUp()
        }
        // The floating tab bar can cover the middle of the row: tap its leading end.
        signOut.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)).tap()
        let confirm = buttons.matching(identifier: "settings.signOut.confirm").firstMatch
        guard confirm.waitForExistence(timeout: 10) else {
            XCTFail("no sign-out confirmation", file: file, line: line)
            return false
        }
        // An iPad asks in a popover that points at the Sign Out row, never in one over the tabs.
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertFalse(confirm.frame.intersects(settingsTab.frame), "the sign-out question covers the tabs",
                           file: file, line: line)
            XCTAssertLessThan(abs(confirm.frame.midY - signOut.frame.midY), 300,
                              "the sign-out question at \(confirm.frame) is far from its row at \(signOut.frame)",
                              file: file, line: line)
        }
        confirm.tap()
        XCTAssertTrue(descendants(matching: .any)["signin.submit"].firstMatch.waitForExistence(timeout: 20),
                      "sign-out did not finish", file: file, line: line)
        return true
    }
}
