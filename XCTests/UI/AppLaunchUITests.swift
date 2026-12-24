import XCTest

// Launches the container app on the simulator and checks what App Review and users see first.
// Lines starting with "VI-RESULT" are collected by CI into the run's annotations.

final class AppLaunchUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func report(_ s: String) { print("VI-RESULT \(s)") }

    private func element(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Walks down the list in short drags without momentum (a swipe can fling past rows, and List rows
    /// exist only while on screen), noting which labels appear. Returns the labels found.
    private func scan(_ app: XCUIApplication, for labels: [String], maxDrags: Int = 20) -> Set<String> {
        var found = Set<String>()
        let area = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.windows.firstMatch
        for _ in 0...maxDrags {
            for l in labels where !found.contains(l) && element(app, l).exists { found.insert(l) }
            if found.count == labels.count { break }
            let from = area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            let to = area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        return found
    }

    @MainActor
    func testLaunchShowsHowToUseAndLinks() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["VEKTUR INTERSTELLAR"].waitForExistence(timeout: 15), "title missing")
        XCTAssertTrue(element(app, "Spectral particle ambient effect · AUv3").exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Launch"; shot.lifetime = .keepAlways; add(shot)

        let labels = ["DMTcymatics@humanoid.net", "Website", "Privacy Policy", "Vektur Vortex", "Vektur Drum",
                      "Vektur Modular", "Vektur VJ", "All Vektur apps"]
        let found = scan(app, for: labels)
        XCTAssertEqual(found, Set(labels), "not found: \(Set(labels).subtracting(found).sorted())")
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
        XCTAssertEqual(scan(app, for: ["Privacy Policy", "All Vektur apps"], maxDrags: 40).count, 2,
                       "links unreachable with accessibility text sizes in landscape")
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
