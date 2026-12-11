import XCTest

/// The focused sign-in field stays above the keyboard while an iPhone turns. The keyboard covered the password or
/// Share Link field after some turns to landscape, so each test turns many times and counts. The iPad form has its
/// own layout, which SplitLayoutTests covers, so CI runs these on the iPhone pass only.
final class SignInRotationTests: DemoTestCase {
    /// Turns to landscape this many times with the keyboard up, alternating the two landscape sides, and returns
    /// to portrait after each one.
    private let turns = 12

    /// A turn and its check that take longer than this mean the simulator stalled. The system keyboard drops an app
    /// that does not answer within 5 s. On a CI runner, normal turns took 3 to 10 s with the test's own 2.5 s wait,
    /// and the check of a field that lost focus adds its 3 s settle window. The stalled turn took 23 s.
    private let stalledTurn: TimeInterval = 20

    private static let focusLost = "the field lost the keyboard focus"

    override func setUpWithError() throws {
        try super.setUpWithError()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }

    func testPasswordFieldStaysAboveTheKeyboardWhenTurning() throws {
        try launchSignedOut()
        openSignIn()
        app.segmentedControls.buttons["Account"].tap()
        replaceText(in: app.textFields["signin.username"], with: Demo.viewerUsername)
        let password = app.secureTextFields["signin.password"]
        replaceText(in: password, with: "not-the-demo-password")
        checkStaysVisible(password)
        checkHandScrollStays(password)
    }

    func testShareLinkFieldStaysAboveTheKeyboardWhenTurning() throws {
        try launchSignedOut()
        openSignIn()
        app.segmentedControls.buttons["Share link"].tap()
        let token = element("signin.token")
        replaceText(in: token, with: "synthetic-token")
        checkStaysVisible(token)
    }

    /// A long Share Link token pasted in landscape wraps to four lines, and the field grows downwards. The form
    /// must bring the whole grown field above the keyboard, with no turn to trigger it.
    func testPastedLongShareLinkStaysAboveTheKeyboard() throws {
        let token = try openShareLinkInLandscape()
        let oneLine = token.frame.height
        pasteLongToken(into: token)
        // The grown field partly behind the keyboard reported only part of its height (61 of 86 pt on an iPhone
        // 17), so the test compares it with its full four-line height, read in portrait, where it fits.
        let pasted = coverage(of: token)
        let shown = token.frame
        XCTAssertNil(pasted, "the field was hidden after the paste")
        rotate(to: .portrait)
        XCTAssertNil(coverage(of: token), "the field was hidden in portrait")
        let full = token.frame.height
        XCTAssertGreaterThan(full, oneLine * 3, "the pasted token did not wrap to four lines")
        XCTAssertEqual(shown.height, full, accuracy: 1,
                       "after the paste only \(shown) of the \(full) pt field showed above the keyboard")
    }

    /// A second long paste, after a turn to portrait and back, could size the field's row for the whole unwrapped
    /// token. Centring that tall row put the field behind the navigation bar.
    func testSecondLongShareLinkPasteAfterTurnsStaysClear() throws {
        let token = try openShareLinkInLandscape()
        pasteLongToken(into: token)
        XCTAssertNil(turn(to: .portrait, named: "The turn after the first paste", token, file: #filePath, line: #line),
                     "the field was hidden in portrait")
        let full = token.frame.height
        replaceText(in: token, with: "synthetic-token")
        XCTAssertNil(turn(to: .landscapeRight, named: "The turn before the second paste", token,
                          file: #filePath, line: #line), "the field was hidden before the second paste")
        pasteLongToken(into: token)
        if let problem = coverage(of: token) {
            XCTFail("the field was hidden after the second paste: \(problem)")
        }
        XCTAssertEqual(token.frame.height, full, accuracy: 1,
                       "after the second paste only \(token.frame) of the \(full) pt field showed")
    }

    /// Opens the Share Link form with a short token in the focused field, turned to landscape.
    private func openShareLinkInLandscape() throws -> XCUIElement {
        try launchSignedOut()
        openSignIn()
        app.segmentedControls.buttons["Share link"].tap()
        let token = element("signin.token")
        replaceText(in: token, with: "synthetic-token")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        XCTAssertNil(turn(to: .landscapeLeft, named: "The turn before the paste", token,
                          file: #filePath, line: #line), "the field was hidden before the paste")
        return token
    }

    /// Pastes a token long enough for four lines, where the field stops growing, on the widest iPhone in landscape.
    private func pasteLongToken(into token: XCUIElement) {
        UIPasteboard.general.string = String(repeating: "-and-a-much-longer-synthetic-share-link-token", count: 12)
        token.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "no Paste in the edit menu")
        paste.tap()
    }

    /// Turns the device again and again and fails unless the field is fully visible, and stays visible, after
    /// every turn.
    private func checkStaysVisible(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard", file: file, line: line)
        var covered: [String] = []
        for turn in 1...turns {
            let side: UIDeviceOrientation = turn.isMultiple(of: 2) ? .landscapeRight : .landscapeLeft
            for orientation in [side, .portrait] {
                if let problem = self.turn(to: orientation, named: "Turn \(turn) \(name(of: orientation))", field,
                                           file: file, line: line) {
                    covered.append("turn \(turn) \(name(of: orientation)): \(problem)")
                }
            }
        }
        XCTAssertTrue(covered.isEmpty, "the focused field was hidden after \(covered.count) of \(turns * 2) turns:\n"
                      + covered.joined(separator: "\n"), file: file, line: line)
    }

    /// With the keyboard up in landscape, drags the form by hand and fails if the form moves the field back on
    /// its own: the form centres the field only when its own size or keyboard space changes.
    private func checkHandScrollStays(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(turn(to: .landscapeLeft, named: "The turn before the drag", field, file: file, line: line),
                     "the field was hidden before the drag", file: file, line: line)
        let before = field.frame
        let top = app.navigationBars.firstMatch.frame.maxY, bottom = app.keyboards.firstMatch.frame.minY
        let origin = app.collectionViews.firstMatch.coordinate(withNormalizedOffset: .zero)
        // Drag slowly in the row's leading padding, just left of the text: a drag that starts on a text field
        // moves its cursor instead, and in landscape the screen-edge margin does not scroll the form. The form
        // may sit at either end of its scroll range, so drag one way and, if it does not move, the other.
        var dragged = before
        let middle = (top + bottom) / 2
        for distance in [40.0, -40.0] {
            let start = origin.withOffset(CGVector(dx: before.minX - 8, dy: middle - distance / 2))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            dragged = field.frame
            if abs(dragged.minY - before.minY) > 10 { break }
        }
        XCTAssertGreaterThan(abs(dragged.minY - before.minY), 10, "the drag did not move the form, or the form moved straight back",
                             file: file, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(field.frame.minY, dragged.minY, accuracy: 2,
                       "the form moved the field from \(dragged) to \(field.frame) after a drag by hand",
                       file: file, line: line)
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the drag closed the keyboard", file: file, line: line)
    }

    /// Turns the device and returns why the field is hidden afterwards, or nil when it is fully visible. One case
    /// gets a second check: the field lost focus, and the turn and its check took longer than `stalledTurn`. A CI
    /// runner once stalled a turn for 23 s, and the system keyboard then dropped the app's keyboard session. The
    /// stall can also fall in the check right after the turn, so the timer runs until the check ends. The test notes
    /// the stall, taps the field and checks it again. Only a lost focus gets the tap: a field that keeps the focus but
    /// sits behind the keyboard or the navigation bar fails at once.
    private func turn(to orientation: UIDeviceOrientation, named label: String, _ field: XCUIElement,
                      file: StaticString, line: UInt) -> String? {
        let start = Date()
        rotate(to: orientation, file: file, line: line)
        let problem = coverage(of: field)
        let seconds = Date().timeIntervalSince(start)
        guard problem == Self.focusLost, seconds > stalledTurn else { return problem }
        let note = "\(label) stalled for \(Int(seconds)) s and the field lost focus; tapping it again"
        XCTContext.runActivity(named: note) { _ in field.tap() }
        return coverage(of: field)
    }

    private func name(of orientation: UIDeviceOrientation) -> String {
        switch orientation {
        case .landscapeLeft: "landscape left"
        case .landscapeRight: "landscape right"
        default: "portrait"
        }
    }

    /// Nil when the field becomes fully visible within a short settle window and then stays fully visible for a
    /// second. A field that shows for a moment and then slips back behind the keyboard counts as hidden.
    private func coverage(of field: XCUIElement) -> String? {
        let settle = Date().addingTimeInterval(3)
        var problem = occlusion(of: field)
        while problem != nil && Date() < settle {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            problem = occlusion(of: field)
        }
        if let problem { return problem }
        let hold = Date().addingTimeInterval(1)
        while Date() < hold {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            if let problem = occlusion(of: field) { return "visible, then hidden again: \(problem)" }
        }
        return nil
    }

    /// Nil when the field keeps the keyboard focus and sits whole between the navigation bar and the keyboard.
    private func occlusion(of field: XCUIElement) -> String? {
        let keyboard = app.keyboards.firstMatch
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars.firstMatch
        let frame = field.frame
        if !(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false) {
            return Self.focusLost
        } else if !keyboard.exists {
            return "the keyboard closed"
        } else if frame.isEmpty || !window.contains(frame) {
            return "the field at \(frame) is outside the window \(window)"
        } else if frame.maxY > keyboard.frame.minY + 1 {
            return "the field at \(frame) is behind the keyboard at \(keyboard.frame)"
        } else if bar.exists && frame.minY < bar.frame.maxY - 1 {
            return "the field at \(frame) is behind the navigation bar at \(bar.frame)"
        }
        return nil
    }
}
