import Vision
import XCTest

/// Opens every screen in a Debug build and keeps a screenshot of each one.
/// Set SCANMEIA_SAMPLES_DIR to the folder with the sample documents; without it the tour is skipped.
@MainActor
final class ScreenTourTests: XCTestCase {
    private struct Copy {
        let library, extract, copy, cancel, text, receipt: String
    }

    private let copies = [
        "es": Copy(library: "Elegir una foto", extract: "Escanear", copy: "Copiar", cancel: "Cancelar", text: "contrato", receipt: "ticket"),
        "en": Copy(library: "Choose a photo", extract: "Scan", copy: "Copy", cancel: "Cancel", text: "contrato_en", receipt: "ticket_en"),
        "fr": Copy(library: "Choisir une photo", extract: "Scanner", copy: "Copier", cancel: "Annuler", text: "carta_fr", receipt: "ticket_fr")
    ]
    private var environment: [String: String] { ProcessInfo.processInfo.environment }
    private var deviceName: String { environment["SCANMEIA_DEVICE_LABEL"] ?? "device" }

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testStates() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "error", "fallback", "consent"], language: "es")
    }

    /// XCUIDevice.appearance does not change the iOS 27 simulators, so the caller sets dark mode first:
    /// `xcrun simctl ui <device> appearance dark`.
    func testDarkMode() throws {
        try XCTSkipUnless(environment["SCANMEIA_DARK"] == "1", "The device is not in dark mode")
        try tour(["start", "crop", "waiting", "text", "table", "export", "error", "consent"], language: "es", suffix: "dark")
    }

    func testLargeText() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "error"], language: "es", suffix: "large",
                 extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    }

    func testEnglishAndFrench() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "consent"], language: "en")
        try tour(["start", "crop", "waiting", "text", "table", "export", "consent"], language: "fr")
    }

    /// Sends a real document to the test server from the app and checks the text on screen.
    func testRealScan() throws {
        let samples = try samplesDirectory()
        guard let url = environment["SCANMEIA_API_URL"], let token = environment["SCANMEIA_DEV_TOKEN"] else {
            throw XCTSkip("No test server")
        }
        let app = launch(language: "es", samples: samples, state: "crop",
                         extra: ["-SCAN_API_URL", url, "-SCAN_DEV_TOKEN", token])
        app.buttons["Escanear"].firstMatch.tap()
        let cancel = app.buttons["Cancelar"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        let scan = app.buttons["Escanear"].firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 5), "Cancel must return to the crop screen")
        scan.tap()

        let copy = app.buttons["Copiar"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 60), "The scan must finish")
        let title = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'CONTRATO DE ARRENDAMIENTO'")).firstMatch
        XCTAssertTrue(title.exists, "The scanned text must be on screen")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'La nube no está disponible'")).firstMatch.exists)
        keep("real-scan")
        copy.tap()
        XCTAssertTrue(app.buttons["Resultado copiado"].firstMatch.waitForExistence(timeout: 3))
    }

    /// Reads the real screen while scrolling: every amount of the receipt must be visible in full.
    func testTableAmounts() throws { try readAmounts(suffix: "table-amounts", extra: []) }

    func testTableAmountsLargeText() throws {
        try readAmounts(suffix: "table-amounts-large",
                        extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    }

    private func readAmounts(suffix: String, extra: [String]) throws {
        let app = launch(language: "es", samples: try samplesDirectory(), state: "table", extra: extra)
        XCTAssertTrue(app.buttons["Copiar"].firstMatch.waitForExistence(timeout: 20))
        var missing: Set = ["28.50", "57.00", "46.90", "32.00", "27.20", "189.00", "320.10"]
        for page in 0 ..< 8 where !missing.isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            keep("\(suffix)-\(page)")
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            missing = missing.filter { !text.contains($0) }
            // A short drag keeps an overlap, so no amount can hide between two pages.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.72))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.42)))
        }
        XCTAssertTrue(missing.isEmpty, "Not readable on screen: \(missing.sorted())")
        app.terminate()
    }

    /// The two screens the store shows in every language.
    func testStoreLanguages() throws {
        for language in ["en", "fr"] { try tour(["crop", "text"], language: language) }
    }

    /// The path a new customer follows, without debug shortcuts, so it also runs in a Release build.
    /// The photo library must contain the sample contract.
    func testLibraryToLocalResult() throws {
        let samples = try samplesDirectory()
        try XCTSkipIf(samples.isEmpty)
        let app = XCUIApplication()
        app.launchArguments = ["-app.language", "es"]
        app.launch()
        let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH[c] 'Foto' OR label BEGINSWITH[c] 'Photo'"))
        let copy = app.buttons["Copiar"].firstMatch
        for newestFirst in [true, false] {
            let library = app.buttons["Elegir una foto"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 15))
            library.tap()
            XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 20), "The photo library must open")
            let count = photos.count
            photos.element(boundBy: newestFirst ? 0 : count - 1).tap()
            let scan = app.buttons["Escanear"].firstMatch
            XCTAssertTrue(scan.waitForExistence(timeout: 15), "The chosen photo must reach the crop screen")
            keep("library-crop")
            scan.tap()
            let local = app.buttons["Continuar solo local"].firstMatch
            if local.waitForExistence(timeout: 5) {
                keep("library-consent")
                local.tap()
            }
            if copy.waitForExistence(timeout: 30),
               app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'ARRENDAMIENTO'")).firstMatch.exists { break }
            app.buttons["Nuevo escaneo"].firstMatch.tap()
            app.buttons.matching(NSPredicate(format: "label == 'Nuevo escaneo'")).allElementsBoundByIndex.last?.tap()
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'ARRENDAMIENTO'")).firstMatch.exists)
        keep("library-result")
        app.buttons["Exportar"].firstMatch.tap()
        let pdf = app.buttons["PDF"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 5))
        pdf.tap()
        // The system share sheet opens only when the app can produce the file.
        XCTAssertTrue(app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout: 20), "The share sheet must open")
        keep("library-share")
    }

    private func tour(_ states: [String], language: String, suffix: String = "light", extra: [String] = []) throws {
        let samples = try samplesDirectory()
        let copy = try XCTUnwrap(copies[language])
        for state in states {
            let app = launch(language: language, samples: samples, state: state, extra: extra)
            let expected: XCUIElement
            switch state {
            case "start": expected = app.buttons[copy.library].firstMatch
            case "crop": expected = app.buttons[copy.extract].firstMatch
            case "waiting": expected = app.buttons[copy.cancel].firstMatch
            case "text", "table", "fallback": expected = app.buttons[copy.copy].firstMatch
            case "export": expected = app.buttons["PDF"].firstMatch
            case "error": expected = app.staticTexts["No se detectó texto legible en esta imagen."].firstMatch
            default: expected = app.staticTexts.containing(NSPredicate(format: "label != ''")).firstMatch
            }
            XCTAssertTrue(expected.waitForExistence(timeout: 15), "\(state) \(language) \(suffix)")
            // Wait for the opening transition so the picture shows the final layout.
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            keep("\(state)-\(language)-\(suffix)")
            if state == "start" {
                XCTAssertEqual(try backgroundBrightness() < 0.3, suffix == "dark", "The screen must follow the \(suffix) setting")
            }
            let window = app.windows.firstMatch.frame
            for button in app.buttons.allElementsBoundByIndex where button.exists && button.isHittable {
                XCTAssertGreaterThanOrEqual(button.frame.minX, window.minX - 1, "\(state): \(button.label)")
                XCTAssertLessThanOrEqual(button.frame.maxX, window.maxX + 1, "\(state): \(button.label)")
            }
            app.terminate()
        }
    }

    private func samplesDirectory() throws -> String {
        guard let path = environment["SCANMEIA_SAMPLES_DIR"] else { throw XCTSkip("No sample documents") }
        return path
    }

    private func launch(language: String, samples: String, state: String, extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-app.language", language]
        if state != "consent" {
            arguments += ["-privacy.cloudConsent", "cloudAllowed", "-privacy.cloudConsent.version", "3"]
        }
        if state != "start" {
            let copy = copies[language]
            let document = (["table", "export"].contains(state) ? copy?.receipt : copy?.text) ?? "contrato"
            arguments += ["-SCAN_SAMPLE_IMAGE", "\(samples)/\(document).jpg"]
            if ["text", "table", "export", "fallback"].contains(state) {
                arguments += ["-SCAN_SAMPLE_RESULT", "\(samples)/resultado-\(document).json"]
            }
            if ["waiting", "export", "error", "fallback", "consent"].contains(state) {
                arguments += ["-SCAN_SAMPLE_STATE", state]
            }
        }
        app.launchArguments = arguments + extra
        app.launch()
        return app
    }

    /// Brightness of the empty strip at the left edge, halfway down the screen.
    private func backgroundBrightness() throws -> CGFloat {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 4, y: image.height / 2, width: 8, height: 8)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 765
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(deviceName)-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
