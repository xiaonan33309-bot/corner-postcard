import XCTest
import UIKit

#if STREETROAM_LANGUAGE_SCREENS
/// Walks the main screens in every app language and prints a preview of each into the test log, so a review
/// can check that no label wraps onto a second line. Runs only when ios.yml is dispatched with language_screens.
final class LanguageScreensUITests: XCTestCase {
    private static let languages: [(String, String)] = [
        ("fr", "fr_FR"), ("de", "de_DE"), ("es", "es_ES"), ("es-419", "es_MX"), ("it", "it_IT"),
        ("pt-BR", "pt_BR"), ("pt-PT", "pt_PT"), ("en", "en_US"), ("ja", "ja_JP"), ("ko", "ko_KR"), ("zh-Hant", "zh_TW"),
    ]

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
        #if !targetEnvironment(simulator)
        throw XCTSkip("The sample street replaces the camera only in the iPhone simulator.")
        #endif
    }

    @MainActor
    func testMainScreensInEveryLanguage() throws {
        for (language, locale) in Self.languages {
            XCTContext.runActivity(named: language) { _ in walk(language: language, locale: locale) }
        }
    }

    @MainActor
    func testModelOfferInEveryLanguage() throws {
        for (language, locale) in Self.languages {
            let app = XCUIApplication()
            app.launchArguments = ["-corner-postcard-ui-tests", "-model-offer", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
            app.launch()
            if app.buttons["welcome-start"].waitForExistence(timeout: 10) {
                app.buttons["nickname-dice"].tap()
                app.buttons["welcome-start"].tap()
            }
            XCTAssertTrue(app.buttons["model-update-now"].waitForExistence(timeout: 10), language)
            sleep(1)
            preview(app, "\(language)-model-offer")
            app.terminate()

            app.launchArguments[1] = "-model-installing"
            app.launch()
            if app.buttons["welcome-start"].waitForExistence(timeout: 10) {
                app.buttons["nickname-dice"].tap()
                app.buttons["welcome-start"].tap()
            }
            let banner = app.descendants(matching: .any)["model-update-banner"]
            if banner.waitForExistence(timeout: 5) {
                usleep(700_000)
                preview(app, "\(language)-model-installed")
                _ = banner.waitForNonExistence(timeout: 8)
            }
            app.buttons["mine"].tap()
            let settings = app.buttons["settings"]
            guard settings.waitForExistence(timeout: 8) else { XCTFail("\(language): no settings"); continue }
            for _ in 0..<6 where !settings.isHittable { app.swipeUp() }
            settings.tap()
            guard app.buttons["models"].waitForExistence(timeout: 5) else { XCTFail("\(language): no models row"); continue }
            sleep(1)
            preview(app, "\(language)-model-installing-row")
            app.buttons["models"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["model-install-progress"].waitForExistence(timeout: 5), language)
            sleep(1)
            preview(app, "\(language)-model-installing")
            app.terminate()
        }
    }

    @MainActor
    private func walk(language: String, locale: String) {
        let app = XCUIApplication()
        // A model update under way: its notice over the map, its progress under 设置与帮助.
        app.launchArguments = ["-corner-postcard-ui-tests", "-model-updating", "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()
        defer { app.terminate() }
        let start = app.buttons["welcome-start"]
        if start.waitForExistence(timeout: 10) {
            app.buttons["nickname-dice"].tap()
            sleep(1)
            preview(app, "\(language)-welcome")
            start.tap()
            if app.descendants(matching: .any)["model-update-banner"].waitForExistence(timeout: 5) {
                usleep(700_000)
                preview(app, "\(language)-model-banner")
                _ = app.descendants(matching: .any)["model-update-banner"].waitForNonExistence(timeout: 8)
            }
        }
        let open = app.buttons["open-camera"]
        guard open.waitForExistence(timeout: 10) else { return XCTFail("\(language): no home screen") }
        sleep(2)
        preview(app, "\(language)-home")
        let nearby = app.buttons["nearby-card"].firstMatch
        if nearby.waitForExistence(timeout: 5) {
            nearby.tap()
            if app.buttons["popup-close"].waitForExistence(timeout: 5) {
                sleep(1)
                preview(app, "\(language)-popup")
                app.buttons["popup-more"].tap()
                if app.buttons["report-send"].waitForExistence(timeout: 5) {
                    sleep(1)
                    preview(app, "\(language)-report")
                    app.buttons["block-only"].tap()
                    sleep(1)
                }
                sleep(1)
                let close = app.buttons["popup-close"]
                if close.waitForExistence(timeout: 3), close.isHittable { close.tap() }
                sleep(1)
            }
        }
        if nearby.waitForExistence(timeout: 5) {
            nearby.tap()
            let navigate = app.buttons["popup-navigate"].firstMatch
            if navigate.waitForExistence(timeout: 5) {
                navigate.tap()
                sleep(8)
                preview(app, "\(language)-route")
                app.buttons["route-close"].tap()
                sleep(1)
            }
        }
        if app.buttons["mine"].waitForExistence(timeout: 5) { app.buttons["mine"].tap() }
        if app.buttons["mine-close"].waitForExistence(timeout: 8) {
            sleep(1)
            preview(app, "\(language)-mine")
            for _ in 0..<6 where !app.buttons["settings"].isHittable { app.swipeUp() }
            app.buttons["settings"].tap()
            _ = app.buttons["settings-close"].waitForExistence(timeout: 5)
            sleep(1)
            preview(app, "\(language)-settings")
            app.buttons["models"].tap()
            if app.buttons["models-close"].waitForExistence(timeout: 5) {
                sleep(1)
                preview(app, "\(language)-models")
                app.buttons["models-close"].tap()
                _ = app.buttons["models-close"].waitForNonExistence(timeout: 5)
            }
            app.buttons["settings-close"].tap()
            if app.buttons["mine-close"].waitForExistence(timeout: 5) { app.buttons["mine-close"].tap() }
        }
        app.buttons["album-open"].tap()
        if app.buttons["album-close"].waitForExistence(timeout: 5) {
            sleep(1)
            preview(app, "\(language)-first-run")
            app.buttons["album-close"].tap()
        }
        open.tap()
        let shutter = app.buttons["shutter"]
        guard shutter.waitForExistence(timeout: 10) else { return XCTFail("\(language): no camera") }
        _ = app.descendants(matching: .any)["coach-step"].waitForExistence(timeout: 12)
        preview(app, "\(language)-camera-adjusting")
        _ = app.descendants(matching: .any)["coach-ready"].waitForExistence(timeout: 20)
        preview(app, "\(language)-camera-ready")
        let exposure = app.buttons["param-exposure"]
        if exposure.exists {
            exposure.tap()
            if app.descendants(matching: .any)["param-detail"].waitForExistence(timeout: 5) { preview(app, "\(language)-camera-param") }
            exposure.tap()
        }
        let chip = app.buttons["ai-compose"]
        if chip.exists {
            chip.tap()
            sleep(1)
            preview(app, "\(language)-camera-ai-off")
            chip.tap()
        }
        shutter.tap()
        let compose = app.buttons["compose"]
        guard compose.waitForExistence(timeout: 90) else { return XCTFail("\(language): no postcard screen") }
        allowLocationIfAsked()
        sleep(1)
        preview(app, "\(language)-postcard")
        app.buttons["front-pill"].tap()
        if app.buttons["front-done"].waitForExistence(timeout: 5) {
            sleep(1)
            preview(app, "\(language)-fronts")
            app.buttons["focus-menu"].tap()
            if app.buttons["focus-adjust"].waitForExistence(timeout: 5) {
                app.buttons["focus-adjust"].tap()
                if app.buttons["focus-done"].waitForExistence(timeout: 5) {
                    sleep(1)
                    preview(app, "\(language)-adjust")
                    app.buttons["focus-done"].tap()
                    sleep(1)
                }
            }
        }
        let first = app.descendants(matching: .any)["layout-scenic"]
        for id in ["layout-scenic", "layout-margin", "layout-instant"] {
            let card = app.descendants(matching: .any)[id]
            guard card.exists, card.isHittable else { break }
            card.swipeLeft()
            sleep(1)
            preview(app, "\(language)-postcard-\(id)")
        }
        _ = first
        app.buttons["save-menu"].tap()
        if app.buttons["save-art"].waitForExistence(timeout: 5) {
            preview(app, "\(language)-save-menu")
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
            _ = app.buttons["save-art"].waitForNonExistence(timeout: 5)
        }
        compose.tap()
        if app.descendants(matching: .any).matching(identifier: "message").firstMatch.waitForExistence(timeout: 5) {
            sleep(1)
            preview(app, "\(language)-compose")
            app.buttons["compose-done"].tap()
        }
        let retake = app.buttons["retake"]
        guard retake.waitForExistence(timeout: 5) else { return }
        retake.tap()
        if app.buttons["prompt-publish"].waitForExistence(timeout: 5) {
            sleep(1)
            preview(app, "\(language)-publish-prompt")
            app.buttons["prompt-rules"].tap()
            if app.buttons["rules-close"].waitForExistence(timeout: 5) {
                sleep(1)
                preview(app, "\(language)-rules")
                app.buttons["rules-close"].tap()
                _ = app.buttons["rules-close"].waitForNonExistence(timeout: 5)
                sleep(1)
            }
            app.buttons["prompt-publish"].tap()
            if app.staticTexts["upload-percent"].waitForExistence(timeout: 5) {
                preview(app, "\(language)-uploading")
                usleep(1_300_000)
                preview(app, "\(language)-uploading-later")
            }
        }
        guard shutter.waitForExistence(timeout: 40) else {
            preview(app, "\(language)-not-put-up")
            return XCTFail("\(language): not put up")
        }
        preview(app, "\(language)-camera-shelf")
        app.buttons["album"].tap()
        let card = app.buttons["card-1"]
        guard card.waitForExistence(timeout: 5) else { return }
        sleep(1)
        preview(app, "\(language)-album")
        card.tap()
        if app.buttons["viewer-share"].waitForExistence(timeout: 5) {
            sleep(1)
            preview(app, "\(language)-viewer")
            app.buttons["publish-map"].tap()
            if app.buttons["prompt-skip"].waitForExistence(timeout: 5) {
                sleep(1)
                preview(app, "\(language)-publish-update")
                app.buttons["prompt-skip"].tap()
                sleep(1)
            }
            app.buttons["viewer-delete"].tap()
            sleep(2)
            preview(app, "\(language)-delete-published")
            // Out of the question (its 取消 has the language's own word), then the map with the person's own pin, and 我的.
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            sleep(1)
            if app.buttons["viewer-close"].isHittable { app.buttons["viewer-close"].tap() }
            if app.buttons["album-close"].waitForExistence(timeout: 5) { app.buttons["album-close"].tap() }
            if app.buttons["camera-close"].waitForExistence(timeout: 2) { app.buttons["camera-close"].tap() }
            guard app.buttons["mine"].waitForExistence(timeout: 5) else { return XCTFail("\(language): not back on the map") }
            sleep(2)
            preview(app, "\(language)-map-own")
            let pin = app.descendants(matching: .any).matching(identifier: "own-pin").firstMatch
            if pin.exists {
                pin.tap()
                if app.buttons["viewer-share"].waitForExistence(timeout: 5) {
                    sleep(1)
                    preview(app, "\(language)-map-viewer")
                    app.buttons["viewer-close"].tap()
                    sleep(1)
                }
            }
            app.buttons["mine"].tap()
            let all = app.buttons["published-all"]
            for _ in 0..<6 where !(all.exists && all.isHittable) { app.swipeUp() }
            sleep(1)
            preview(app, "\(language)-mine-published")
            all.tap()
            if app.buttons["published-select"].waitForExistence(timeout: 5) {
                app.buttons["published-select"].tap()
                app.buttons["published-card"].firstMatch.tap()
                sleep(1)
                preview(app, "\(language)-published-select")
                app.buttons["published-select"].tap()
                sleep(1)
                app.buttons["published-card"].firstMatch.tap()
                _ = app.buttons["published-withdraw"].firstMatch.waitForExistence(timeout: 5)
                sleep(1)
                preview(app, "\(language)-published-popup")
            }
        }
    }

    /// The first photo asks for the location; answer the system alert so it does not cover the screens.
    @MainActor
    private func allowLocationIfAsked() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 3) {
            let buttons = alert.buttons
            (buttons.count > 1 ? buttons.element(boundBy: 1) : buttons.firstMatch).tap()
        }
    }

    /// Prints a 600-pixel-wide JPEG of the screen as base64 lines (SHOT-BEGIN / SHOT-DATA / SHOT-END).
    @MainActor
    private func preview(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot().image
        let width: CGFloat = 600
        let size = CGSize(width: width, height: (shot.size.height * width / shot.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in shot.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = small.jpegData(compressionQuality: 0.75) else { return }
        #if STREETROAM_PRINT_SCREENS
        let text = jpeg.base64EncodedString()
        print("SHOT-BEGIN \(name).jpg")
        var index = text.startIndex
        while index < text.endIndex {
            let end = text.index(index, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
            print("SHOT-DATA " + text[index ..< end])
            index = end
        }
        print("SHOT-END \(name).jpg")
        #endif
    }
}
#endif
