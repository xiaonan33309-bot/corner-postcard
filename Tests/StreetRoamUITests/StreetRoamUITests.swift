import XCTest
import UIKit

/// The simulator has no camera, so the shutter draws the bundled sample street.
final class StreetRoamUITests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        #if !targetEnvironment(simulator)
        throw XCTSkip("The sample street replaces the camera only in the iPhone simulator.")
        #endif
    }

    /// What was on screen when a test failed, in the log.
    override func record(_ issue: XCTIssue) {
        MainActor.assumeIsolated {
            logPreview(XCUIScreen.main.screenshot().image, named: "failed-\(UUID().uuidString.prefix(6)).png")
        }
        super.record(issue)
    }

    @MainActor
    private func launch(_ extra: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = extra + ["-corner-postcard-ui-tests", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    /// Keeps a 1206-pixel-wide screenshot in the test report; ci/streetroam-store-media.py collects it by name.
    @MainActor
    private func keepScreenshot(_ app: XCUIApplication, named name: String) {
        let shot = app.screenshot().image
        let width: CGFloat = 1206
        let size = CGSize(width: width, height: (shot.size.height * width / shot.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            shot.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let png = resized.pngData() else { return }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        logPreview(shot, named: name)
    }

    /// A small copy of the screen in the test log, so a review can see the screens without downloading the
    /// test report.
    private func logPreview(_ shot: UIImage, named name: String) {
        let width: CGFloat = 390
        let size = CGSize(width: width, height: (shot.size.height * width / shot.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in shot.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = small.jpegData(compressionQuality: 0.7) else { return }
        #if STREETROAM_PRINT_SCREENS
        let text = jpeg.base64EncodedString()
        print("SHOT-BEGIN \(name)")
        var index = text.startIndex
        while index < text.endIndex {
            let end = text.index(index, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
            print("SHOT-DATA " + text[index ..< end])
            index = end
        }
        print("SHOT-END \(name)")
        #endif
    }

    /// The first launch asks for a nickname once: the dice picks one and the traveller card is issued.
    @MainActor
    private func passWelcome(_ app: XCUIApplication) {
        let start = app.buttons["welcome-start"]
        guard start.waitForExistence(timeout: 10) else { return }
        app.buttons["nickname-dice"].tap()
        start.tap()
    }

    /// The first photo asks for the location; answer the system alert so it does not cover the screens.
    @MainActor
    private func answerLocationAlert() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.waitForExistence(timeout: 3) else { return }
        let buttons = alert.buttons
        (buttons.count > 1 ? buttons.element(boundBy: 1) : buttons.firstMatch).tap()
    }

    /// The first save asks for access to add photos; allowing is the last button.
    @MainActor
    private func allowAddingPhotos() {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        guard alert.waitForExistence(timeout: 5) else { return }
        alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
    }

    /// The buttons of a new postcard rise into place. A tap aims at where a button was when the test looked, so on a
    /// slow simulator it misses one that is still moving.
    @MainActor
    private func waitUntilStill(_ element: XCUIElement) {
        var last = CGRect.null
        for _ in 0 ..< 60 {
            let now = element.frame
            if now == last { return }
            last = now
            usleep(200_000)
        }
        XCTFail("\(element) never stopped moving")
    }

    /// Opens the camera from the map, where the app starts once the traveller card is issued.
    @MainActor
    private func openCamera(_ app: XCUIApplication) {
        passWelcome(app)
        let open = app.buttons["open-camera"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
    }

    /// First launch: the traveller card with its number, then the map with 世界 / 我拍的 and the bottom bar.
    @MainActor
    func testWelcomeIssuesTravellerCardThenOpensTheMap() throws {
        let app = launch()
        let number = app.staticTexts["traveller-number"]
        XCTAssertTrue(app.buttons["welcome-start"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["welcome-start"].isEnabled, "a nickname comes first")
        app.buttons["nickname-dice"].tap()
        XCTAssertTrue(app.buttons["welcome-start"].isEnabled)
        sleep(1)
        keepScreenshot(app, named: "welcome-ui.png")
        if number.exists { XCTAssertTrue(number.label.hasPrefix("SC·"), number.label) }
        app.buttons["welcome-start"].tap()

        // The map: the 世界 tab with the samples around, the range chip and the bottom bar.
        XCTAssertTrue(app.buttons["open-camera"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["open-camera"].label, "拍照")
        XCTAssertTrue(app.buttons["tab-world"].isSelected)
        XCTAssertTrue(app.buttons["album-open"].exists)
        XCTAssertTrue(app.buttons["mine"].exists)
        XCTAssertFalse(app.buttons["shutter"].exists, "the camera opens only after 拍照")
        sleep(3)
        keepScreenshot(app, named: "map-world-ui.png")
        let nearby = app.buttons["nearby-card"].firstMatch
        if nearby.waitForExistence(timeout: 10) {
            nearby.tap()
            XCTAssertTrue(app.buttons["popup-close"].waitForExistence(timeout: 5))
            sleep(2)
            keepScreenshot(app, named: "map-popup-ui.png")
            XCTAssertFalse(app.buttons["popup-camera"].exists)
            // A tap shows the postcard full screen; it closes again.
            app.descendants(matching: .any).matching(identifier: "popup-picture").firstMatch.tap()
            XCTAssertTrue(app.buttons["picture-close"].waitForExistence(timeout: 5))
            app.buttons["picture-close"].tap()
            XCTAssertTrue(app.buttons["picture-close"].waitForNonExistence(timeout: 5))
            app.buttons["popup-more"].tap()
            XCTAssertTrue(app.buttons["report-send"].waitForExistence(timeout: 5))
            keepScreenshot(app, named: "map-report-ui.png")
            // Blocking the sample traveller takes their postcard out of the popup at once.
            app.buttons["block-only"].tap()
            sleep(1)
            if app.buttons["popup-close"].exists, app.buttons["popup-close"].isHittable { app.buttons["popup-close"].tap() }
            XCTAssertTrue(app.buttons["open-camera"].waitForExistence(timeout: 5))
        }
        app.buttons["tab-mine"].tap()
        XCTAssertTrue(app.buttons["tab-mine"].isSelected)
        app.buttons["tab-world"].tap()

        // 我的: the number stays with the card.
        app.buttons["mine"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "mine-ui.png")
        XCTAssertEqual(app.buttons["mine-close"].label, "地图", "the way out says where it goes")
        // There is no renaming anywhere.
        XCTAssertFalse(app.buttons["rename"].exists)
        XCTAssertFalse(app.buttons["traveller-name"].exists)
        // Everything seldom needed is on a second page.
        let settings = app.buttons["settings"]
        for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
        sleep(1)
        XCTAssertTrue(app.buttons["mine-close"].isHittable, "the way out stays in sight while scrolling")
        keepScreenshot(app, named: "mine-lower-ui.png")
        settings.tap()
        XCTAssertTrue(app.buttons["settings-close"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["rename"].exists)
        for id in ["share-card", "help", "rules", "privacy", "contact"] { XCTAssertTrue(app.buttons[id].exists, id) }
        sleep(1)
        keepScreenshot(app, named: "settings-ui.png")
        // The downloaded models: a sheet with its own way out.
        let models = app.buttons["models"]
        for _ in 0..<6 where !models.isHittable { app.swipeUp() }
        models.tap()
        XCTAssertTrue(app.buttons["models-close"].waitForExistence(timeout: 5))
        keepScreenshot(app, named: "models-ui.png")
        app.buttons["models-close"].tap()
        XCTAssertTrue(app.buttons["models-close"].waitForNonExistence(timeout: 5))
        // Licences (the Stability AI notice for the one-step drawer) open from the bottom and close again.
        let licenses = app.buttons["licenses"]
        for _ in 0..<6 where !licenses.isHittable { app.swipeUp() }
        licenses.tap()
        XCTAssertTrue(app.buttons["Stability AI Community License"].waitForExistence(timeout: 5))
        app.buttons["Stability AI Community License"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "STABILITY AI COMMUNITY LICENSE")).firstMatch.waitForExistence(timeout: 5))
        // Back to the list (the close button lives on the list), then close the sheet.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["licenses-close"].waitForExistence(timeout: 5))
        app.buttons["licenses-close"].tap()
        XCTAssertTrue(app.buttons["licenses-close"].waitForNonExistence(timeout: 5))
        app.buttons["settings-close"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        // 我的 closes with its button, back to a map that still answers taps.
        app.buttons["mine-close"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForNonExistence(timeout: 5), "我的 must close")
        XCTAssertTrue(app.buttons["mine"].isHittable)
        // ...and with the usual swipe down.
        app.buttons["mine"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        // Drag the sheet down from its grabber, as a finger would.
        let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.075))
        top.press(forDuration: 0.1, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(app.buttons["mine-close"].waitForNonExistence(timeout: 5), "我的 must close on swipe down")
        XCTAssertTrue(app.buttons["album-open"].isHittable)

        // The empty album shows the sample postcards.
        app.buttons["album-open"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sample-SampleAvenue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["first-import"].exists)
        sleep(1)
        keepScreenshot(app, named: "first-run-ui.png")
        app.descendants(matching: .any)["sample-SampleAvenue"].swipeLeft()
        XCTAssertTrue(app.descendants(matching: .any)["sample-SampleHarbor"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCameraScreenShowsLabelledControls() throws {
        let app = launch()
        openCamera(app)
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["shutter"].label, "拍照")
        XCTAssertTrue(app.buttons["import"].exists)
        XCTAssertTrue(app.buttons["album"].exists)
        let chip = app.buttons["ai-compose"]
        if chip.exists, chip.value as? String == "已打开" { chip.tap() }
        XCTAssertFalse(app.descendants(matching: .any)["postcard-guide"].exists, "nothing is drawn on the viewfinder")
        keepScreenshot(app, named: "camera-ai-off-ui.png")
        if chip.exists { chip.tap() }
        keepScreenshot(app, named: "home-entrances-ui.png")
        // The camera has its own way back to the map.
        app.buttons["camera-close"].tap()
        XCTAssertTrue(app.buttons["open-camera"].waitForExistence(timeout: 5), "the camera must lead back to the map")
        XCTAssertTrue(app.buttons["open-camera"].isHittable)
    }

    @MainActor
    func testShootChooseLayoutWriteAndComeBack() throws {
        let app = launch()
        openCamera(app)
        let shutter = app.buttons["shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        shutter.tap()
        sleep(2)
        keepScreenshot(app, named: "develop-ui.png")

        let compose = app.buttons["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 90), "The postcard screen should open after drawing")
        answerLocationAlert()
        // Nothing covers the new postcard; the map is offered on the way out.
        sleep(1)
        XCTAssertFalse(app.buttons["prompt-publish"].exists, "the result is seen first")
        app.buttons["save-menu"].tap()
        XCTAssertTrue(app.buttons["save-postcard"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["save-art"].exists)
        XCTAssertTrue(app.buttons["save-original"].exists, "A camera shot keeps its original photo")
        keepScreenshot(app, named: "save-menu-ui.png")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
        XCTAssertTrue(app.buttons["save-art"].waitForNonExistence(timeout: 5))
        // The photo library takes each of the four. The "saved" line is up for two seconds, which a slow simulator can
        // miss, but a refused save always leaves an alert that stays.
        for id in ["save-original", "save-toned", "save-art", "save-postcard"] {
            app.buttons["save-menu"].tap()
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5))
            app.buttons[id].tap()
            if id == "save-original" { allowAddingPhotos() }
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: app.buttons["save-menu"])
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed, "\(id) never finished")
            XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 3), "\(id) was refused")
        }
        XCTAssertTrue(app.buttons["discard"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["postcard-caption"].exists, "time and place are recorded by themselves")
        XCTAssertEqual(app.buttons["publish-map"].label, "分享到地图")
        // The six fronts and the picture's position are one tap away.
        XCTAssertFalse(app.buttons["front-ticket"].exists)
        app.buttons["front-pill"].tap()
        XCTAssertTrue(app.buttons["front-ticket"].waitForExistence(timeout: 5))
        app.buttons["front-ticket"].tap()
        XCTAssertTrue(app.buttons["front-ticket"].isSelected)
        sleep(1)
        keepScreenshot(app, named: "fronts-ui.png")
        app.buttons["front-scenic"].tap()
        app.buttons["focus-menu"].tap()
        XCTAssertTrue(app.buttons["focus-adjust"].waitForExistence(timeout: 5))
        app.buttons["focus-adjust"].tap()
        XCTAssertTrue(app.buttons["focus-done"].waitForExistence(timeout: 5), "moved by hand on the card")
        sleep(1)
        keepScreenshot(app, named: "adjust-ui.png")
        app.buttons["focus-done"].tap()
        XCTAssertTrue(app.buttons["compose"].waitForExistence(timeout: 5))

        let first = app.descendants(matching: .any)["layout-scenic"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.swipeLeft()
        XCTAssertTrue(app.descendants(matching: .any)["layout-margin"].waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "postcard-ui.png")

        // Tapping the chosen card opens it full screen; pinch and double-tap zoom it, and the picture alone can be shown.
        app.descendants(matching: .any)["layout-margin"].tap()
        XCTAssertTrue(app.buttons["zoom-close"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["明信片"].waitForExistence(timeout: 10))
        app.images["明信片"].pinch(withScale: 2.5, velocity: 2)
        sleep(1)
        keepScreenshot(app, named: "zoom-postcard-ui.png")
        app.buttons["zoom-picture"].tap()
        XCTAssertTrue(app.images["画面"].waitForExistence(timeout: 5))
        app.images["画面"].doubleTap()
        sleep(1)
        keepScreenshot(app, named: "zoom-picture-ui.png")
        app.buttons["zoom-close"].tap()
        XCTAssertTrue(compose.waitForExistence(timeout: 5))

        compose.tap()
        let message = app.descendants(matching: .any).matching(identifier: "message").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        // The message model wrote a default message from the photo; the user can replace it.
        let written = message.value as? String ?? ""
        XCTAssertGreaterThanOrEqual(written.count, 20, "The default message should be prefilled: \(written)")
        keepScreenshot(app, named: "compose-default-message-ui.png")
        XCTAssertTrue(app.buttons["share"].isHittable)
        message.tap()
        message.typeText("Hello")
        XCTAssertTrue(app.staticTexts["\(written.count + 5)/60"].waitForExistence(timeout: 3), "The user can add to it")
        XCTAssertTrue(app.switches["分享时邮戳里带下载码"].exists)
        keepScreenshot(app, named: "compose-ui.png")
        app.buttons["compose-done"].tap()

        // Leaving a new postcard offers it to the Corner Map once: the preview, how exact the place is, the rules.
        app.buttons["retake"].tap()
        XCTAssertTrue(app.buttons["prompt-publish"].waitForExistence(timeout: 5), "the map is offered on the way out")
        sleep(1)
        keepScreenshot(app, named: "publish-prompt-ui.png")
        app.buttons["prompt-rules"].tap()
        XCTAssertTrue(app.buttons["rules-close"].waitForExistence(timeout: 5))
        keepScreenshot(app, named: "rules-ui.png")
        app.buttons["rules-close"].tap()
        XCTAssertTrue(app.buttons["rules-close"].waitForNonExistence(timeout: 5))
        app.buttons["prompt-precision-city"].tap()
        app.buttons["prompt-precision-block"].tap()
        app.buttons["prompt-publish"].tap()
        // The way up is shown with its percentage, and can be called off.
        XCTAssertTrue(app.staticTexts["upload-percent"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["upload-cancel"].exists)
        app.buttons["upload-cancel"].tap()
        XCTAssertTrue(app.buttons["prompt-publish"].waitForExistence(timeout: 20), "back to the question")
        XCTAssertFalse(app.staticTexts["prompt-problem"].exists)
        app.buttons["prompt-publish"].tap()
        XCTAssertTrue(app.staticTexts["正在上传明信片"].waitForExistence(timeout: 20))
        keepScreenshot(app, named: "uploading-ui.png")
        XCTAssertTrue(shutter.waitForExistence(timeout: 40), "put up, then on to the camera")
        // Beside the shutter, 打卡册 is a pile of the latest postcards and says how many it holds.
        XCTAssertTrue(app.buttons["album"].label.contains("1"), app.buttons["album"].label)
        keepScreenshot(app, named: "camera-shelf-ui.png")
        app.buttons["album"].tap()

        // The album: one card in this month, opened in the viewer, deleted and put back.
        let stats = app.staticTexts["album-stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        XCTAssertTrue(stats.label.hasPrefix("1 张"), stats.label)
        let card = app.buttons["card-1"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "album-playback-ui.png")
        app.buttons["mode-pictures"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        app.buttons["mode-places"].tap()
        // The shot has a place now; it is named when the simulator can reach the geocoder, unnamed otherwise.
        let place = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["place-unnamed", "place-row"])).firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        app.buttons["mode-postcards"].tap()

        card.tap()
        XCTAssertTrue(app.buttons["viewer-share"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["viewer-position"].exists, "nothing to count with one card")
        // A tap opens the card full screen, where it can be zoomed.
        app.descendants(matching: .any).matching(identifier: "viewer-card").firstMatch.tap()
        XCTAssertTrue(app.buttons["zoom-close"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["明信片"].waitForExistence(timeout: 10))
        app.buttons["zoom-close"].tap()
        XCTAssertTrue(app.buttons["viewer-share"].waitForExistence(timeout: 5))
        app.buttons["front-pill"].tap()
        XCTAssertTrue(app.buttons["front-ticket"].waitForExistence(timeout: 5))
        app.buttons["front-ticket"].tap()
        XCTAssertTrue(app.buttons["front-ticket"].isSelected)
        app.buttons["front-done"].tap()
        XCTAssertTrue(app.buttons["front-done"].waitForNonExistence(timeout: 5))
        // Sharing opens the words with one clear button for each thing.
        app.buttons["viewer-share"].tap()
        XCTAssertTrue(app.buttons["share"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["share"].isHittable)
        // The place is corrected here too, with the words.
        let field = app.textFields["place-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // Tap at the right end so the cursor sits after any text already there.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // The shot has a place, so the field may already hold the street name the geocoder found.
        let existing = (field.value as? String) ?? ""
        if !existing.isEmpty, existing != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        field.typeText("国王大道")
        app.buttons["compose-done"].tap()
        XCTAssertTrue(app.buttons["share"].waitForNonExistence(timeout: 5))
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "国王大道"),
                                                object: app.descendants(matching: .any)["postcard-caption"])
        XCTAssertEqual(XCTWaiter().wait(for: [renamed], timeout: 5), .completed)
        sleep(1)
        keepScreenshot(app, named: "album-viewer-ui.png")

        // The words on the card changed after it was put up: the map button says so, and brings it up to date.
        let mapButton = app.buttons["publish-map"]
        XCTAssertEqual(mapButton.label, "更新地图")
        mapButton.tap()
        XCTAssertTrue(app.buttons["prompt-skip"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["prompt-withdraw"].exists, "taking it off the map is in 我的")
        sleep(1)
        keepScreenshot(app, named: "publish-update-ui.png")
        app.buttons["prompt-publish"].tap()
        XCTAssertTrue(app.staticTexts["upload-percent"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["upload-percent"].waitForNonExistence(timeout: 40))
        XCTAssertEqual(mapButton.label, "在地图上")

        // Deleting a card that is public asks about the copy on the map first.
        app.buttons["viewer-delete"].tap()
        XCTAssertTrue(app.buttons["删除，并从地图撤回"].waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "delete-published-ui.png")
        app.buttons["删除，并从地图撤回"].firstMatch.tap()
        let undo = app.buttons["undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("国王大道"), card.label)

        // Back on the map, the world view shows the person's own postcard too.
        // Undo brings the card back in the album; the viewer may already have closed.
        if app.buttons["viewer-close"].exists { app.buttons["viewer-close"].tap() }
        let albumClose = app.buttons["album-close"].firstMatch
        XCTAssertTrue(albumClose.waitForExistence(timeout: 5))
        albumClose.tap()
        let tabWorld = app.buttons["tab-world"]
        if !tabWorld.waitForExistence(timeout: 3), app.buttons["back-home"].exists { app.buttons["back-home"].tap() }
        XCTAssertTrue(tabWorld.waitForExistence(timeout: 10))
        XCTAssertTrue(tabWorld.isSelected)
        let pin = app.descendants(matching: .any).matching(identifier: "own-pin").firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "the world map must show the person's own postcard")
        XCTAssertTrue(app.descendants(matching: .any)["pin-key"].exists, "the marks on the pins are explained")
        sleep(1)
        keepScreenshot(app, named: "map-world-own-ui.png")
        // From the map a card is looked at and shared, nothing else.
        pin.tap()
        XCTAssertTrue(app.buttons["viewer-share"].waitForExistence(timeout: 5))
        for id in ["viewer-delete", "publish-map", "front-pill", "save-menu"] {
            XCTAssertFalse(app.buttons[id].exists, id)
        }
        sleep(1)
        keepScreenshot(app, named: "map-viewer-ui.png")
        // Pulling the card down puts it away.
        let shownCard = app.descendants(matching: .any).matching(identifier: "viewer-card").firstMatch
        let middle = shownCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 260)))
        XCTAssertTrue(app.buttons["viewer-share"].waitForNonExistence(timeout: 5), "pulled down, the card closes")
    }

    /// AI 构图 is on by default and frames the picture by itself, with no press at all; the chip turns it off.
    @MainActor
    func testAICompositionGuidesWithoutAButtonPress() throws {
        let app = launch()
        openCamera(app)
        let chip = app.buttons["ai-compose"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        if chip.value as? String == "已关闭" { chip.tap() }
        XCTAssertEqual(chip.value as? String, "已打开")
        // On by default: it reads the sample street and adjusts step by step in the panel under the picture,
        // or says it is framed.
        let instruction = app.descendants(matching: .any)["coach-framing"]
        let ready = app.descendants(matching: .any)["coach-ready"]
        let step = app.descendants(matching: .any)["coach-step"]
        XCTAssertTrue(step.waitForExistence(timeout: 12) || instruction.exists || ready.exists)
        // The adjustment plays step by step; keep a few moments of it.
        if step.exists {
            for moment in 1 ... 5 {
                keepScreenshot(app, named: "ai-step-\(moment).png")
                usleep(800_000)
            }
        }
        sleep(1)
        keepScreenshot(app, named: "ai-coach-ui.png")
        if ready.waitForExistence(timeout: 20) {
            keepScreenshot(app, named: "ai-coach-ready-ui.png")
        }
        // The chip turns it off: no guidance left on screen, and it stays off.
        chip.tap()
        XCTAssertEqual(chip.value as? String, "已关闭")
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: instruction),
                                             XCTNSPredicateExpectation(predicate: gone, object: ready)], timeout: 5), .completed)
        chip.tap()
        XCTAssertEqual(chip.value as? String, "已打开")
        // The settings under the picture: a tap on exposure opens its dial.
        let exposure = app.buttons["param-exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 5))
        exposure.tap()
        XCTAssertTrue(app.descendants(matching: .any)["param-detail"].waitForExistence(timeout: 5))
        keepScreenshot(app, named: "camera-params-ui.png")
    }

    /// Without the network the map says so and offers to try again; the rest of the app works.
    @MainActor
    func testOfflineMapSaysSoAndTheAppStillOpens() throws {
        let app = launch("-map-offline")
        passWelcome(app)
        let chip = app.buttons["range-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let says = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "重试"), object: chip)
        XCTAssertEqual(XCTWaiter().wait(for: [says], timeout: 10), .completed)
        keepScreenshot(app, named: "map-offline-ui.png")
        chip.tap()
        XCTAssertTrue(app.buttons["open-camera"].isHittable)
    }

    /// A drawing that fails keeps the photo: draw it again, save it, or let it go.
    @MainActor
    func testAFailedDrawingCanBeTriedAgain() throws {
        let app = launch("-fail-first-drawing")
        openCamera(app)
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 10))
        app.buttons["shutter"].tap()
        let retry = app.buttons["develop-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 20))
        answerLocationAlert()
        XCTAssertTrue(app.buttons["develop-save-photo"].exists)
        XCTAssertTrue(app.buttons["develop-drop"].exists)
        sleep(1)
        keepScreenshot(app, named: "develop-failed-ui.png")
        retry.tap()
        XCTAssertTrue(app.buttons["compose"].waitForExistence(timeout: 90), "the second try becomes a postcard")
        // 这次不放 leaves it on the phone and goes on to the map; the card there can still be put up later.
        app.buttons["back-home"].tap()
        XCTAssertTrue(app.buttons["prompt-skip"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["prompt-skip"].tap()
        XCTAssertTrue(app.buttons["open-camera"].waitForExistence(timeout: 10))
        app.buttons["album-open"].tap()
        XCTAssertTrue(app.buttons["card-1"].waitForExistence(timeout: 10))
        app.buttons["card-1"].tap()
        XCTAssertTrue(app.buttons["publish-map"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["publish-map"].label, "分享到地图")
        // Deleting asks, and can be undone.
        app.buttons["viewer-delete"].tap()
        XCTAssertTrue(app.buttons["delete-confirm"].waitForExistence(timeout: 5), "deleting asks first")
        app.buttons["delete-confirm"].firstMatch.tap()
        XCTAssertTrue(app.buttons["undo"].firstMatch.waitForExistence(timeout: 5))
    }

    /// 收藏 on the map, then found again in 我的.
    @MainActor
    func testKeptPostcardsAreInMine() throws {
        let app = launch()
        passWelcome(app)
        let nearby = app.buttons["nearby-card"].firstMatch
        XCTAssertTrue(nearby.waitForExistence(timeout: 15))
        nearby.tap()
        XCTAssertTrue(app.buttons["popup-keep"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["popup-keep"].firstMatch.tap()
        app.buttons["popup-close"].tap()
        XCTAssertTrue(app.buttons["mine"].waitForExistence(timeout: 5))
        app.buttons["mine"].tap()
        let kept = app.buttons["kept-card"].firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5))
        for _ in 0..<4 where !kept.isHittable { app.swipeUp() }
        sleep(1)
        keepScreenshot(app, named: "mine-kept-ui.png")
        kept.tap()
        XCTAssertTrue(app.buttons["popup-close"].waitForExistence(timeout: 5))
    }

    /// Two postcards: swiping goes from one to the other, in the 打卡册 and from the map, and 我的 shows what can be done
    /// with the one that is public.
    @MainActor
    func testSwipingBetweenPostcardsAndTheButtonsInMine() throws {
        let app = launch()
        openCamera(app)
        for round in 1 ... 2 {
            XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 40))
            app.buttons["shutter"].tap()
            XCTAssertTrue(app.buttons["compose"].waitForExistence(timeout: 90))
            if round == 1 { answerLocationAlert() }
            waitUntilStill(app.buttons["retake"])
            app.buttons["retake"].tap()
            XCTAssertTrue(app.buttons["prompt-publish"].waitForExistence(timeout: 5), app.debugDescription)
            app.buttons[round == 1 ? "prompt-publish" : "prompt-skip"].tap()
        }
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 40))
        app.buttons["camera-close"].tap()

        func swipeAndCheck() {
            let position = app.staticTexts["viewer-position"]
            XCTAssertTrue(position.waitForExistence(timeout: 5))
            let before = position.label
            // On the card in the middle: the neighbours off screen carry the same identifier.
            let window = app.windows.firstMatch
            func at(_ x: Double) -> XCUICoordinate { window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.42)) }
            let forward = before.hasPrefix("1")
            at(forward ? 0.85 : 0.25).press(forDuration: 0.05, thenDragTo: at(forward ? 0.15 : 0.95))
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", before), object: position)
            XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 5), .completed, "a swipe goes to the next card")
        }
        // One pin for the street: one card public, one only here.
        let pin = app.descendants(matching: .any).matching(identifier: "own-pin").firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 15))
        sleep(1)
        keepScreenshot(app, named: "map-pins-ui.png")
        pin.tap()
        swipeAndCheck()
        app.buttons["viewer-close"].tap()
        XCTAssertTrue(app.buttons["album-open"].waitForExistence(timeout: 5))
        app.buttons["album-open"].tap()
        XCTAssertTrue(app.buttons["card-1"].waitForExistence(timeout: 10))
        app.buttons["select"].tap()
        XCTAssertTrue(app.buttons["batch-delete"].waitForExistence(timeout: 5))
        app.buttons["card-1"].tap()
        sleep(1)
        keepScreenshot(app, named: "album-select-ui.png")
        app.buttons["取消"].firstMatch.tap()
        app.buttons["card-1"].tap()
        swipeAndCheck()
        sleep(1)
        keepScreenshot(app, named: "album-viewer-two-ui.png")
        app.buttons["viewer-close"].tap()
        XCTAssertTrue(app.buttons["album-close"].waitForExistence(timeout: 5))
        app.buttons["album-close"].tap()

        app.buttons["mine"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        let published = app.buttons["published-card"].firstMatch
        for _ in 0..<6 where !(published.exists && published.isHittable) { app.swipeUp() }
        sleep(1)
        keepScreenshot(app, named: "mine-published-ui.png")
        published.tap()
        let withdraw = app.buttons["published-withdraw"].firstMatch
        XCTAssertTrue(withdraw.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["popup-share"].firstMatch.exists)
        XCTAssertFalse(app.buttons["published-update"].exists, "it has not been changed")
        sleep(1)
        keepScreenshot(app, named: "published-popup-ui.png")
        withdraw.tap()
        XCTAssertTrue(app.buttons["withdraw-confirm"].waitForExistence(timeout: 5), "taking it off asks first")
        app.buttons["withdraw-confirm"].firstMatch.tap()
        XCTAssertTrue(app.buttons["popup-close"].waitForNonExistence(timeout: 20), "nothing left to look at")
        XCTAssertTrue(published.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["published-all"].exists)
    }

    /// A long list of postcards on the map: a short row in 我的, a page of all of them, and several taken off together.
    @MainActor
    func testManyPublishedPostcards() throws {
        let app = launch("-map-test-published", "120")
        passWelcome(app)
        XCTAssertTrue(app.buttons["mine"].waitForExistence(timeout: 15))
        app.buttons["mine"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        // The settings stay close however many there are.
        let all = app.buttons["published-all"], settings = app.buttons["settings"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        for _ in 0..<2 where !settings.isHittable { app.swipeUp() }
        XCTAssertTrue(settings.isHittable, "two swipes reach the end of the page")
        sleep(1)
        keepScreenshot(app, named: "mine-many-ui.png")
        XCTAssertTrue(all.isHittable)
        all.tap()
        let count = app.staticTexts["published-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label, "120 张")
        sleep(1)
        keepScreenshot(app, named: "published-page-ui.png")
        // One opens among the others, and closes back to the page.
        app.buttons["published-card"].firstMatch.tap()
        let position = app.staticTexts["popup-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertEqual(position.label, "1/120")
        app.buttons["popup-close"].tap()
        XCTAssertTrue(position.waitForNonExistence(timeout: 5))
        // Two chosen, asked about, gone.
        app.buttons["published-select"].tap()
        let withdraw = app.buttons["published-withdraw-chosen"]
        XCTAssertTrue(withdraw.waitForExistence(timeout: 5))
        XCTAssertFalse(withdraw.isEnabled, "nothing chosen yet")
        app.buttons.matching(identifier: "published-card").element(boundBy: 0).tap()
        app.buttons.matching(identifier: "published-card").element(boundBy: 1).tap()
        XCTAssertTrue(withdraw.isEnabled)
        sleep(1)
        keepScreenshot(app, named: "published-select-ui.png")
        withdraw.tap()
        XCTAssertTrue(app.buttons["withdraw-confirm"].waitForExistence(timeout: 5), "taking them off asks first")
        app.buttons["withdraw-confirm"].firstMatch.tap()
        let fewer = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "118 张"), object: count)
        XCTAssertEqual(XCTWaiter().wait(for: [fewer], timeout: 10), .completed)
        XCTAssertTrue(withdraw.waitForNonExistence(timeout: 5), "choosing is over")
        // Scrolling down brings the next pages, to the very last postcard (more than a year back).
        let first = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date(timeIntervalSinceNow: -119 * 4 * 86_400))
        let oldest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(first.year!)年\(first.month!)月")).firstMatch
        XCTAssertFalse(oldest.exists)
        for _ in 0..<40 where !(oldest.exists && oldest.isHittable) { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(oldest.exists, "every postcard can be reached")
        keepScreenshot(app, named: "published-page-end-ui.png")
        // Back to 我的, where it was.
        app.buttons["published-close"].tap()
        XCTAssertTrue(app.buttons["mine-close"].waitForExistence(timeout: 5))
        XCTAssertTrue(settings.isHittable)
    }

    /// Check-ins on both sides of the Pacific: 我拍的 opens on them, not on the empty middle around Africa.
    @MainActor
    func testOwnMapShowsCardsOnBothSidesOfThePacific() throws {
        for (own, pins) in [("35.68,139.76;34.69,135.50;37.79,-122.41", 2), ("35.68,139.76;21.31,-157.86", 2)] {
            let app = launch("-map-test-place", "37.79,-122.41", "-map-test-own", own)
            passWelcome(app)
            XCTAssertTrue(app.buttons["tab-mine"].waitForExistence(timeout: 15))
            sleep(3)
            app.buttons["tab-mine"].tap()
            sleep(4)
            let window = app.windows.firstMatch.frame
            func shown(in part: CGRect) -> Int {
                app.descendants(matching: .any).matching(identifier: "own-pin").allElementsBoundByIndex
                    .filter { part.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.count
            }
            XCTAssertGreaterThanOrEqual(shown(in: window), pins, own)
            keepScreenshot(app, named: "map-mine-pacific-ui.png")
            // Every place is one tap away, the last one first.
            let areas = app.buttons.matching(identifier: "own-area")
            XCTAssertEqual(areas.count, own.split(separator: ";").count)
            if own.contains("37.79") {
                let middle = window.insetBy(dx: window.width / 4, dy: window.height / 4)
                areas.element(boundBy: 0).tap()
                sleep(4)
                XCTAssertGreaterThanOrEqual(shown(in: middle), 1, "the card in San Francisco")
                areas.element(boundBy: 1).tap()
                sleep(4)
                XCTAssertGreaterThanOrEqual(shown(in: middle), 1, "the card in Osaka")
                keepScreenshot(app, named: "map-mine-area-ui.png")
                // The locate button goes to the card where the person is.
                app.buttons["locate"].tap()
                sleep(4)
                let pins = app.descendants(matching: .any).matching(identifier: "own-pin").allElementsBoundByIndex.map(\.frame)
                let dimension = app.descendants(matching: .any).matching(identifier: "map-dimension").firstMatch.value as? String
                XCTAssertGreaterThanOrEqual(shown(in: middle), 1, "the card where the person is; pins \(pins), \(dimension ?? "-")")
            }
            app.terminate()
        }
    }

    /// Close to the streets the map stands in 3D by itself, further away it lies flat; no button for it.
    @MainActor
    func testTheMapStandsIn3DCloseUpAndLiesFlatFurtherAway() throws {
        for (name, place) in [("tokyo", "35.6586,139.7454"), ("shanghai", "31.2397,121.4998"), ("london", "51.5007,-0.1246")] {
            let app = launch("-map-test-place", place)
            passWelcome(app)
            let dimension = app.descendants(matching: .any).matching(identifier: "map-dimension").firstMatch
            XCTAssertTrue(dimension.waitForExistence(timeout: 15))
            XCTAssertTrue(app.maps.firstMatch.waitForExistence(timeout: 5))
            sleep(4)
            XCTAssertEqual(dimension.value as? String, "2D", "a few kilometres across is flat")
            // Not on the map itself: to zoom out, the fingers start at its edges, which lie under the bars.
            func zoom(_ scale: CGFloat) {
                // Unhurried: a simulator busy drawing a 3D city loses fingers that come and go within 0.2 seconds.
                dimension.pinch(withScale: scale, velocity: scale > 1 ? 1.5 : -0.6)
                sleep(2)
            }
            for _ in 0 ..< 8 where dimension.value as? String != "3D" { zoom(2.5) }
            XCTAssertEqual(dimension.value as? String, "3D", "close to the streets it stands up")
            sleep(4)
            keepScreenshot(app, named: "map-3d-\(name)-far-ui.png")
            zoom(2.5)
            sleep(6)
            XCTAssertEqual(dimension.value as? String, "3D")
            keepScreenshot(app, named: "map-3d-\(name)-near-ui.png")
            // Pinching in from the edges moves the map less than pinching out does: allow more of them.
            for _ in 0 ..< 16 where dimension.value as? String != "2D" { zoom(0.4) }
            XCTAssertEqual(dimension.value as? String, "2D", "further away it lies flat again")
            sleep(2)
            keepScreenshot(app, named: "map-3d-\(name)-flat-ui.png")
            app.terminate()
        }
    }

    /// The second tap on locate turns the map with the phone, the compass puts north back up, and 导航 on a postcard
    /// draws the way to it.
    @MainActor
    func testTheMapTurnsWithThePhoneAndShowsTheWayToAPostcard() throws {
        let app = launch("-map-test-place", "51.5007,-0.1246", "-map-test-heading", "60")
        passWelcome(app)
        let locate = app.buttons["locate"], compass = app.buttons["compass"]
        XCTAssertTrue(locate.waitForExistence(timeout: 15))
        sleep(4)
        XCTAssertFalse(compass.exists, "north is up until the person turns the map")
        locate.tap()
        sleep(3)
        XCTAssertFalse(compass.exists)
        locate.tap()
        XCTAssertTrue(compass.waitForExistence(timeout: 5), "the second tap turns the map")
        sleep(5)
        keepScreenshot(app, named: "map-following-ui.png")
        compass.tap()
        XCTAssertTrue(compass.waitForNonExistence(timeout: 5))
        sleep(2)
        keepScreenshot(app, named: "map-north-ui.png")

        // On this street there is no postcard; the closest is a few streets away.
        let nearby = app.buttons["nearby-card"].firstMatch
        for _ in 0 ..< 4 where !nearby.exists {
            app.descendants(matching: .any).matching(identifier: "map-dimension").firstMatch.pinch(withScale: 0.4, velocity: -3)
            sleep(3)
        }
        XCTAssertTrue(nearby.waitForExistence(timeout: 10))
        nearby.tap()
        XCTAssertTrue(app.buttons["popup-navigate"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "map-popup-navigate-ui.png")
        app.buttons["popup-navigate"].firstMatch.tap()
        XCTAssertTrue(app.buttons["route-apple-maps"].waitForExistence(timeout: 5))
        // The way comes over the network; without an answer the card says so and still opens Apple Maps.
        let summary = app.staticTexts["route-summary"]
        let answered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "正在找路线"), object: summary)
        XCTAssertEqual(XCTWaiter().wait(for: [answered], timeout: 30), .completed)
        print("ROUTE " + summary.label)
        sleep(6)
        keepScreenshot(app, named: "map-route-ui.png")
        app.buttons["route-close"].tap()
        XCTAssertTrue(app.buttons["route-apple-maps"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab-world"].isHittable)
    }

    /// Deleting the traveller card asks first, then starts over at the welcome page.
    @MainActor
    func testDeletingTheTravellerCardStartsOver() throws {
        let app = launch()
        passWelcome(app)
        app.buttons["mine"].tap()
        let settings = app.buttons["settings"]
        for _ in 0..<8 where !(settings.exists && settings.isHittable) { app.swipeUp() }
        settings.tap()
        let delete = app.buttons["delete-card"]
        for _ in 0..<8 where !(delete.exists && delete.isHittable) { app.swipeUp() }
        sleep(1)
        delete.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "删除旅人证", "delete-card")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "deleting asks first")
        confirm.tap()
        XCTAssertTrue(app.buttons["welcome-start"].waitForExistence(timeout: 10))
    }

    /// A model update asks once on the map; under way it shows its progress small on the map, and in the settings.
    @MainActor
    func testAModelUpdateStaysOutOfTheWay() throws {
        var app = launch("-model-offer")
        passWelcome(app)
        XCTAssertTrue(app.buttons["model-update-now"].waitForExistence(timeout: 10))
        sleep(1)
        keepScreenshot(app, named: "model-offer-ui.png")
        app.buttons["model-update-later"].tap()
        XCTAssertTrue(app.buttons["model-update-now"].waitForNonExistence(timeout: 5))
        app.terminate()

        app = launch("-model-updating")
        passWelcome(app)
        let banner = app.descendants(matching: .any)["model-update-banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        usleep(700_000)
        keepScreenshot(app, named: "model-banner-ui.png")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "the notice goes by itself")
        XCTAssertFalse(app.buttons["model-update-pause"].exists, "no progress card over the map")
        let chip = app.buttons["model-progress"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the map says that the update is running")
        XCTAssertTrue(chip.label.contains("42"), chip.label)
        keepScreenshot(app, named: "model-progress-map-ui.png")
        chip.tap()
        XCTAssertTrue(app.buttons["model-update-pause"].waitForExistence(timeout: 5))
        app.buttons["models-close"].tap()
        XCTAssertTrue(app.buttons["model-update-pause"].waitForNonExistence(timeout: 5))
        app.buttons["mine"].tap()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
        settings.tap()
        let models = app.buttons["models"]
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        XCTAssertTrue(models.label.contains("42"), models.label)
        sleep(1)
        keepScreenshot(app, named: "model-progress-ui.png")
        models.tap()
        XCTAssertTrue(app.buttons["model-update-pause"].waitForExistence(timeout: 5))
        keepScreenshot(app, named: "model-progress-sheet-ui.png")
        app.terminate()

        app = launch("-model-installing")
        passWelcome(app)
        app.buttons["mine"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
        settings.tap()
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        XCTAssertTrue(models.label.contains("3/4"), models.label)
        models.tap()
        XCTAssertTrue(app.descendants(matching: .any)["model-install-progress"].waitForExistence(timeout: 5))
        sleep(1)
        keepScreenshot(app, named: "model-installing-ui.png")
    }

    /// Swiping from the left edge goes back, as on every other iPhone screen.
    @MainActor
    func testSwipingFromTheLeftEdgeGoesBack() throws {
        let app = launch()
        openCamera(app)
        XCTAssertTrue(app.buttons["shutter"].waitForExistence(timeout: 10))
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.45))
        edge.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)))
        XCTAssertTrue(app.buttons["shutter"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mine"].waitForExistence(timeout: 5))
    }
}
