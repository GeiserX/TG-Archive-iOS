import XCTest

/// The demo banner takes its own row above the screens. It never covers a navigation bar, its title, its
/// search field or the Back button, and a plain tap on Back reaches Back, not the banner.
final class DemoBannerLayoutTests: DemoTestCase {
    func testDemoBannerLeavesTheNavigationBarsClear() throws {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        startDemo()

        // The chat list with its large title and its search field.
        XCTAssertTrue(elements(prefixed: "chat.row.").firstMatch.waitForExistence(timeout: 20), "no chat list")
        assertBannerClear(on: "the chat list")
        let listSearch = app.searchFields.firstMatch
        XCTAssertTrue(listSearch.waitForExistence(timeout: 10), "the chat list has no search field")
        // Searching reshapes the iPhone navigation bar. The iPad sidebar keeps its field in place, and with no
        // Cancel there the keyboard stays up and can swallow the next row tap, so the iPad skips this step.
        if !isPad {
            listSearch.tap()
            assertBannerClear(on: "the chat list while searching")
            for name in ["Cancel", "Close"] where app.buttons[name].exists {
                app.buttons[name].firstMatch.tap()
                break
            }
        }

        // A chat pushed over the list, with its title and Back, upright and turned.
        openChat(titled: "Weekend Hikers")
        assertBannerClear(on: "a chat", needsBack: !isPad)
        rotate(to: .landscapeLeft)
        assertBannerClear(on: "a chat in landscape", needsBack: !isPad)
        rotate(to: .portrait)
        assertBannerClear(on: "a chat back in portrait", needsBack: !isPad)

        // A plain tap on Back, not an edge swipe, returns to the list.
        goBack()
        assertBannerClear(on: "the chat list after Back")

        tab(1).tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "no search field")
        assertBannerClear(on: "the Search tab")
        tab(2).tap()
        XCTAssertTrue(element("settings.server").waitForExistence(timeout: 10), "no Settings screen")
        assertBannerClear(on: "Settings")
    }

    /// At the largest text size the banner stays a strip: the title and the chats keep the rest of a small screen.
    func testDemoBannerStaysSmallAtTheLargestTextSize() throws {
        XCUIDevice.shared.orientation = .portrait
        // The connect screen at this size is too tall for the shared helper, so this test opens the demo itself:
        // a first launch ends any session, the second one runs at the largest text size.
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.signOutIfSignedIn()
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        if element("signin.changeServer").waitForExistence(timeout: 2) {
            element("signin.changeServer").tap()
        }
        let demo = app.buttons["connect.demo"]
        for _ in 0..<12 where !(demo.exists && demo.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(demo.isHittable, "no Try the Demo button at the largest text size")
        demo.tap()
        XCTAssertTrue(element("demo.banner").waitForExistence(timeout: 10), "the demo is not labelled")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let window = app.windows.firstMatch.frame
        let banner = bannerTextFrames().reduce(CGRect.null) { $0.union($1) }
        XCTAssertLessThanOrEqual(banner.height, window.height * 0.2,
                                 "at the largest text size the demo banner at \(banner) takes over the window \(window)")
        XCTAssertTrue(elements(prefixed: "chat.row.").firstMatch.waitForExistence(timeout: 20), "no chat list")
        assertBannerClear(on: "the chat list at the largest text size")
    }

    /// Every element the banner's sentence is made of. VoiceOver reads it as one, but a regression that splits
    /// it again must still be measured whole, not by its icon alone.
    private func bannerTextFrames() -> [CGRect] {
        app.descendants(matching: .any).matching(identifier: "demo.banner").allElementsBoundByIndex
            .filter(\.exists).map(\.frame)
    }

    /// Fails when the banner's text or its Exit button overlaps a navigation bar on screen, or the title, the
    /// buttons and the search field inside it.
    private func assertBannerClear(on screen: String, needsBack: Bool = false,
                                   file: StaticString = #filePath, line: UInt = #line) {
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = screen
        shot.lifetime = .keepAlways
        add(shot)
        let window = app.windows.firstMatch.frame
        // Settings has an Exit Demo row of its own; the banner's button is the topmost one.
        let exit = app.descendants(matching: .any).matching(identifier: "demo.exit").allElementsBoundByIndex
            .filter(\.exists).map(\.frame).min { $0.minY < $1.minY }
        let label = bannerTextFrames()
        XCTAssertTrue(!label.isEmpty && exit != nil, "the demo banner is gone on \(screen)", file: file, line: line)
        let banner = label + (exit.map { [$0] } ?? [])

        var targets: [(String, CGRect)] = []
        let bars = app.navigationBars.allElementsBoundByIndex.filter { $0.exists && overlaps($0.frame, window) }
        XCTAssertFalse(bars.isEmpty, "no navigation bar on \(screen)", file: file, line: line)
        for bar in bars {
            targets.append(("navigation bar \(bar.identifier)", bar.frame))
            for button in bar.buttons.allElementsBoundByIndex where button.exists {
                targets.append(("button \"\(button.label)\"", button.frame))
            }
            for text in bar.staticTexts.allElementsBoundByIndex where text.exists {
                targets.append(("title \"\(text.label)\"", text.frame))
            }
        }
        for field in app.searchFields.allElementsBoundByIndex where field.exists {
            targets.append(("search field", field.frame))
        }
        // On an iPad the tabs sit at the top, right under the banner.
        for index in 0..<3 where tab(index).exists {
            targets.append(("tab \"\(tab(index).label)\"", tab(index).frame))
        }
        if needsBack {
            let back = app.navigationBars.firstMatch.buttons.element(boundBy: 0)
            XCTAssertTrue(back.exists && back.isHittable, "no Back button on \(screen)", file: file, line: line)
        }
        for (name, frame) in targets where overlaps(frame, window) {
            for part in banner {
                XCTAssertFalse(overlaps(part, frame),
                               "on \(screen) the demo banner at \(part) covers the \(name) at \(frame)",
                               file: file, line: line)
            }
        }
    }

    /// True when the two frames share an area, not just an edge.
    private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.width > 0.5 && shared.height > 0.5
    }
}
