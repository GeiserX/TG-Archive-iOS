import XCTest

/// The focused sign-in field stays above the keyboard while the device turns. On an iPhone the keyboard covered
/// the password or Share Link field after some turns to landscape, so each test turns many times and counts.
final class SignInRotationTests: DemoTestCase {
    /// Turns to landscape and back this many times with the keyboard up.
    private let turns = 18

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
    }

    func testShareLinkFieldStaysAboveTheKeyboardWhenTurning() throws {
        try launchSignedOut()
        openSignIn()
        app.segmentedControls.buttons["Share link"].tap()
        let token = element("signin.token")
        replaceText(in: token, with: "synthetic-token")
        checkStaysVisible(token)
    }

    /// Turns the device again and again and fails unless the field is fully visible after every turn.
    private func checkStaysVisible(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard", file: file, line: line)
        var covered: [String] = []
        for turn in 1...turns {
            for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
                rotate(to: orientation, file: file, line: line)
                if let problem = coverage(of: field) {
                    covered.append("turn \(turn) \(orientation.isLandscape ? "landscape" : "portrait"): \(problem)")
                }
            }
        }
        XCTAssertTrue(covered.isEmpty, "the focused field was hidden after \(covered.count) of \(turns * 2) turns:\n"
                      + covered.joined(separator: "\n"), file: file, line: line)
    }

    /// Nil when the field keeps the keyboard focus and sits whole between the navigation bar and the keyboard.
    /// The layout gets a short while to settle first; only a field still hidden then counts.
    private func coverage(of field: XCUIElement) -> String? {
        var problem: String?
        let deadline = Date().addingTimeInterval(3)
        repeat {
            problem = nil
            let keyboard = app.keyboards.firstMatch
            let window = app.windows.firstMatch.frame
            let bar = app.navigationBars.firstMatch
            let frame = field.frame
            if !(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false) {
                problem = "the field lost the keyboard focus"
            } else if !keyboard.exists {
                problem = "the keyboard closed"
            } else if frame.isEmpty || !window.contains(frame) {
                problem = "the field at \(frame) is outside the window \(window)"
            } else if frame.maxY > keyboard.frame.minY + 1 {
                problem = "the field at \(frame) is behind the keyboard at \(keyboard.frame)"
            } else if bar.exists && frame.minY < bar.frame.maxY - 1 {
                problem = "the field at \(frame) is behind the navigation bar at \(bar.frame)"
            }
            if problem == nil { return nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return problem
    }
}
