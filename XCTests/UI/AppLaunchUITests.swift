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

        let labels = ["Email support, DMTcymatics at humanoid dot net", "Website", "Privacy Policy", "Vektur Vortex", "Vektur Drum",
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
        // Every issue is collected (with the element it was found on) and reported, then the test fails if any.
        func audit(_ stage: String) throws {
            try app.performAccessibilityAudit { issue in
                let e = issue.element
                var what = [e?.label, e?.identifier].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
                if let e { what += String(format: " at y %.0f, %.0f×%.0f", e.frame.minY, e.frame.width, e.frame.height) }
                issues.append("\(stage): \(issue.compactDescription) on \"\(what)\" (\(issue.detailedDescription))")
                return true
            }
        }
        try audit("top")
        app.swipeUp(); try audit("after scrolling")
        app.swipeUp(); try audit("bottom")
        report("accessibility audit (Apple, \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")): \(issues.isEmpty ? "no issues" : issues.joined(separator: " | "))")
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
    }

    @MainActor
    func testLaunchTime() throws {
        // Launch to first content, three times (the median is reported). In the simulator this includes the UI-test
        // framework's own launch and idle detection, so it is a regression guard, not the time a user sees.
        var times: [Double] = []
        for _ in 0..<3 {
            let app = XCUIApplication()
            app.terminate()
            let t0 = Date()
            app.launch()
            XCTAssertTrue(app.staticTexts["VEKTUR INTERSTELLAR"].waitForExistence(timeout: 20))
            times.append(Date().timeIntervalSince(t0))
        }
        let median = times.sorted()[1]
        report(String(format: "launch to first content incl. UI-test overhead (\(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")): median %.2f s (%@)", median, times.map { String(format: "%.2f", $0) }.joined(separator: ", ")))
        XCTAssertLessThan(median, 30, "launch is far slower than expected")
    }
}
