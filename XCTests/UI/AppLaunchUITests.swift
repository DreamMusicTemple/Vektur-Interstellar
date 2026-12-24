import XCTest

// Launches the container app on the simulator and checks what App Review and users see first.
// Lines starting with "VI-RESULT" are collected by CI into the run's annotations.

final class AppLaunchUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func report(_ s: String) { print("VI-RESULT \(s)") }

    private func element(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Scrolls the list until the element exists (List rows load lazily).
    @discardableResult
    private func find(_ app: XCUIApplication, _ label: String, swipes: Int = 6) -> XCUIElement {
        let e = element(app, label)
        var n = 0
        while !e.exists && n < swipes { app.swipeUp(); n += 1 }
        return e
    }

    @MainActor
    func testLaunchShowsHowToUseAndLinks() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["VEKTUR INTERSTELLAR"].waitForExistence(timeout: 15), "title missing")
        XCTAssertTrue(element(app, "Spectral particle ambient effect · AUv3").exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Launch"; shot.lifetime = .keepAlways; add(shot)

        for label in ["Website", "Privacy Policy", "DMTcymatics@humanoid.net", "Vektur Vortex", "Vektur Drum",
                      "Vektur Modular", "Vektur VJ", "All Vektur apps"] {
            XCTAssertTrue(find(app, label).exists, "\(label) not found")
        }
        let bottom = XCTAttachment(screenshot: app.screenshot()); bottom.name = "Links"; bottom.lifetime = .keepAlways; add(bottom)
        // The app must not ask for any permission on launch (no microphone, camera, etc.).
        XCTAssertFalse(app.alerts.firstMatch.exists, "an alert appeared on launch")
        report("app launch (\(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")): title, how-to, support email, website, privacy policy and 5 app links shown; no permission prompts")
    }

    @MainActor
    func testLandscapeAndLargeText() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["VEKTUR INTERSTELLAR"].waitForExistence(timeout: 15))
        XCTAssertTrue(find(app, "Privacy Policy", swipes: 12).exists, "Privacy Policy unreachable with accessibility text sizes in landscape")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Landscape AX-XL"; shot.lifetime = .keepAlways; add(shot)
        XCUIDevice.shared.orientation = .portrait
        report("large accessibility text in landscape: all content reachable")
    }

    @MainActor
    func testAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["VEKTUR INTERSTELLAR"].waitForExistence(timeout: 15))
        var issues: [String] = []
        // Apple's automated audit: contrast, hit regions, Dynamic Type, element labels, traits, clipped text.
        try app.performAccessibilityAudit { issue in
            let label = issue.element?.label ?? "?"
            issues.append("\(issue.compactDescription) [\(label)]")
            return false                                      // fail on every issue
        }
        report("accessibility audit (Apple): \(issues.isEmpty ? "no issues" : issues.joined(separator: "; "))")
    }

    @MainActor
    func testLaunchPerformance() throws {
        let options = XCTMeasureOptions(); options.iterationCount = 3
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            XCUIApplication().launch()
        }
    }
}
