import XCTest

final class OfflineJourney: XCTestCase {
    @MainActor func testTwoEpisodesSurviveOfflineRelaunchAndResume() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        if app.buttons["Explore the demo"].waitForExistence(timeout: 5) { app.buttons["Explore the demo"].tap() }
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        home.tap()
        let series = app.buttons.matching(NSPredicate(format: "label == %@", "Open Film Sessions")).firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 15), app.debugDescription)
        series.tap()
        let season = app.buttons["Download season"]
        for _ in 0..<5 where !season.isHittable { app.swipeUp() }
        XCTAssertTrue(season.isHittable)
        season.tap()
        app.tabBars.buttons["Downloads"].tap()
        let first = app.buttons["offline-tv:91001:1:1"]
        let second = app.buttons["offline-tv:91001:1:2"]
        XCTAssertTrue(first.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout: 90), app.debugDescription)
        app.terminate()
        app.launchEnvironment["FRAME_DEMO_NETWORK"] = "offline"
        app.launch()
        app.tabBars.buttons["Downloads"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        XCTAssertTrue(second.exists)
        first.tap()
        let slider = app.sliders["scrubber"]
        XCTAssertTrue(slider.waitForExistence(timeout: 12))
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        pause.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let options = app.buttons["Playback options"]
        XCTAssertTrue(options.waitForExistence(timeout:8))
        let landscapeSettled = NSPredicate { _,_ in
            let bounds=app.frame, close=app.buttons["Close player"].frame, timeline=slider.frame
            return bounds.width > bounds.height && !close.isEmpty && bounds.contains(close) &&
                bounds.contains(timeline) && timeline.width > bounds.width * 0.65 &&
                close.midY < bounds.midY && timeline.midY > bounds.midY && options.isHittable
        }
        expectation(for:landscapeSettled,evaluatedWith:nil)
        waitForExpectations(timeout:12)
        capture(app,"Frame-Player")
        options.tap()
        XCTAssertTrue(app.navigationBars["Playback options"].waitForExistence(timeout:8))
        app.buttons["Done"].tap()
        XCUIDevice.shared.orientation = .portrait
        slider.adjust(toNormalizedSliderPosition: 0.5)
        let elapsed = app.staticTexts["elapsed"]
        let progressed = NSPredicate { _,_ in self.seconds(elapsed.label) > 10 }
        expectation(for: progressed, evaluatedWith: nil)
        waitForExpectations(timeout: 12)
        let saved = seconds(elapsed.label)
        app.buttons["Close player"].tap()
        first.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        XCTAssertEqual(seconds(elapsed.label), saved, accuracy: 3)
        app.buttons["Close player"].tap()
        app.terminate()
        app.launchEnvironment["FRAME_DEMO_NETWORK"] = "online"
        app.launch()
        home.tap()
        let resume = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Details for Open Film Sessions")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 15))
        resume.tap()
        let play = app.buttons["detail-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        XCTAssertFalse(pause.exists)
        XCTAssertTrue(play.label.contains("S1 E1"), play.label)
        capture(app, "Frame-Details")
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        XCTAssertEqual(seconds(elapsed.label), saved, accuracy: 5)
        app.buttons["Close player"].tap()
        app.tabBars.buttons["Downloads"].tap()
        XCTAssertTrue(second.exists)
        app.terminate()
        app.launchEnvironment["FRAME_DEMO_NETWORK"] = "offline"
        app.launch()
        app.tabBars.buttons["Downloads"].tap()
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        second.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 15))
        let playingSecond = NSPredicate { _,_ in self.seconds(elapsed.label) >= 1 }
        expectation(for: playingSecond, evaluatedWith: nil)
        waitForExpectations(timeout: 12)
    }
    @MainActor func testWideTitleAndProfileNavigation() {
        continueAfterFailure = false
        let app=XCUIApplication()
        app.launchEnvironment["FRAME_LAYOUT_TITLE"]="The Lord of the Rings: The Rings of Power"
        app.launch()
        if app.buttons["Explore the demo"].waitForExistence(timeout:3) {app.buttons["Explore the demo"].tap()}
        app.tabBars.buttons["Home"].tap()
        let hero=app.buttons["featured-title"]
        XCTAssertTrue(hero.waitForExistence(timeout:15))
        XCTAssertGreaterThanOrEqual(hero.frame.minX,app.frame.minX)
        XCTAssertLessThanOrEqual(hero.frame.maxX,app.frame.maxX)
        XCTAssertTrue(hero.label.contains("The Rings of Power"))
        capture(app,"Frame-Home")
        app.buttons["Profile and settings"].tap()
        XCTAssertTrue(app.buttons["Playback & downloads"].waitForExistence(timeout:8))
        capture(app,"Frame-Profile")
        app.buttons["Playback & downloads"].tap()
        XCTAssertTrue(app.switches["Play next episode automatically"].exists)
    }
    @MainActor private func capture(_ app:XCUIApplication,_ name:String) {
        let attachment=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        attachment.name=name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    private func seconds(_ label: String) -> Double {
        label.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }
}
