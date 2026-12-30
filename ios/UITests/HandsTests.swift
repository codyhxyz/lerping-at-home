import XCTest

/// The app driven the way a person does. Set TEST_RUNNER_SHOTS to a folder to
/// keep a picture of each step.
final class HandsTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ look: String) {
        app.launchArguments = ["-lastLook", look]
        app.launch()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 10))
    }

    @discardableResult
    private func shot(_ name: String) -> Data {
        let png = app.screenshot().pngRepresentation
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] {
            let kind = UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone"
            try? png.write(to: URL(filePath: folder).appending(path: "\(kind)-\(name).png"))
        }
        return png
    }

    private func drag(from: CGVector, to: CGVector) {
        app.coordinate(withNormalizedOffset: from).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: to))
    }

    /// Brings the bar back if it has gone.
    private func bar() {
        if !app.buttons["Library"].exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 3))
    }

    func testTurnAndZoom() {
        launch("splat-owl")
        app.buttons["Pause"].tap()
        let before = shot("owl-1")
        drag(from: CGVector(dx: 0.25, dy: 0.5), to: CGVector(dx: 0.7, dy: 0.5))
        sleep(4)
        let turned = shot("owl-2-turned")
        XCTAssertNotEqual(before, turned)
        app.pinch(withScale: 2, velocity: 2)
        XCTAssertNotEqual(turned, shot("owl-3-nearer"))
    }

    func testTuning() {
        launch("water")
        app.buttons["Tune"].tap()
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Reset"].isEnabled)
        shot("tune-1")
        app.buttons["Surprise me"].tap()
        XCTAssertTrue(app.buttons["Reset"].isEnabled)
        sleep(1)
        shot("tune-2-surprise")
        app.buttons["Reset"].tap()
        XCTAssertFalse(app.buttons["Reset"].isEnabled)
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.9)
        XCTAssertTrue(app.buttons["Reset"].isEnabled)
    }

    func testLibrary() {
        launch("water")
        app.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Scenes"].waitForExistence(timeout: 3))
        sleep(1)
        shot("library-1")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("Mandelbulb")
        let card = app.buttons["Mandelbulb"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        shot("library-2-search")
        card.tap()
        bar()
        XCTAssertTrue(app.staticTexts["Mandelbulb"].waitForExistence(timeout: 10))
        sleep(2)
        shot("library-3-opened")
    }

    func testCredits() {
        launch("water")
        app.buttons["Library"].tap()
        app.buttons["Credits"].tap()
        XCTAssertTrue(app.links["Creative Commons BY-SA 4.0"].waitForExistence(timeout: 3))
        shot("credits-1")
        for (row, phrase) in [("Screensavers, captures and code", "Powered by Paper Shaders"),
                              ("GNU AGPL 3.0", "AFFERO GENERAL PUBLIC LICENSE"),
                              ("Apache 2.0", "Apache License"),
                              ("Creative Commons BY 4.0", "Attribution 4.0 International")] {
            app.buttons[row].tap()
            let page = app.textViews.firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 3))
            XCTAssertTrue((page.value as! String).contains(phrase), row)
            shot("credits-\(row.prefix(6))")
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testStepAndShuffle() {
        launch("water")
        app.buttons["Next"].tap()
        XCTAssertTrue(app.staticTexts["Water"].waitForNonExistence(timeout: 10))
        bar()
        app.buttons["Shuffle"].tap()
        XCTAssertTrue(app.buttons["Shuffle"].isSelected)
        sleep(2)
        shot("shuffle")
    }

    func testVideo() {
        launch("mesh-gradient")
        app.buttons["Share video"].tap()
        XCTAssertTrue(app.buttons["Cancel video"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 90))
        shot("video")
    }
}
