import UIKit
import Vision
import XCTest

// No UI state here. These checks can also run against previously recorded frames.
enum ScreenTourPanel {
    static func matches(label: String, width: Int, height: Int, screenCount: Int) -> Bool {
        let words = label.lowercased().split { !$0.isLetter }
        if words.contains("abierto") {
            // XCTest on the iOS 27.1 Duo exposes an interior raster of
            // 2006 x 2852 with EXIF 6. These are diagnostic frames only.
            return (width == 2853 && height == 2007) || (width == 2852 && height == 2006)
        }
        if words.contains("cerrado") { return width == 1398 && height == 2034 }
        if words.contains("iphone") { return width == 1320 && height == 2868 }
        // Standalone runs without a device label are only unambiguous on one display.
        return screenCount == 1 && label == "device"
    }

    static func hasContent(_ pixels: [UInt8]) -> Bool {
        guard let low = pixels.min(), let high = pixels.max() else { return false }
        return Int(high) - Int(low) >= 16
    }

    struct Progress {
        private var previous: [UInt8]?
        private var unchanged = 0

        init() {}

        mutating func accepts(_ pixels: [UInt8]) -> Bool {
            unchanged = previous == pixels ? unchanged + 1 : 0
            previous = pixels
            return unchanged < 2
        }
    }
}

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
        continueAfterFailure = false
    }

    func testStates() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "error", "fallback", "consent"], language: "es")
        // The previous release's permission must not authorize a different set of providers.
        let app = launch(language: "es", samples: try samplesDirectory(), state: "crop",
                         extra: ["-privacy.cloudConsent", "cloudAllowed", "-privacy.cloudConsent.version", "2",
                                 "-SCAN_API_URL", "http://127.0.0.1:1/api/extract"])
        let scan = app.buttons["Escanear"].firstMatch
        XCTAssertTrue(scan.waitForExistence(timeout: 15))
        scan.tap()
        try checkConsent(in: app, language: "es")
        app.buttons["Ahora no"].firstMatch.tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        app.terminate()
    }

    /// The caller sets dark mode before launching this test. Verify the rendered pixels too.
    func testDarkMode() throws {
        try XCTSkipUnless(environment["SCANMEIA_DARK"] == "1", "The device is not in dark mode")
        try tour(["start", "crop", "waiting", "text", "table", "export", "error", "consent"], language: "es", suffix: "dark")
    }

    func testLargeText() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "error"], language: "es", suffix: "large",
                 extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    }

    func testRetryLargeTextLocalOnly() throws {
        let app = launch(language: "es", samples: try samplesDirectory(), state: "error",
                         extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL",
                                 "-privacy.cloudConsent", "localOnly", "-privacy.cloudConsent.version", "3",
                                 "-SCAN_API_URL", "http://127.0.0.1:1/api/extract"])
        defer { app.terminate() }
        let error = app.staticTexts["No se detectó texto legible en esta imagen."].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 15))
        let retry = app.buttons["Volver a intentar"].firstMatch
        let list = app.scrollViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        for page in 0...6 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            try capture("retry-large-\(page)")
            if retry.exists && retry.isHittable { break }
            guard page < 6 else { return XCTFail("Retry was unreachable after six scrolls") }
            // Drag in the padding so the cropper does not consume the gesture.
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.74))
            start.press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.38)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        guard app.buttons["Solo local"].firstMatch.exists, retry.exists, retry.isHittable else {
            return XCTFail("Retry requires a reachable button and local-only processing")
        }
        retry.tap()
        XCTAssertTrue(app.buttons["Copiar"].firstMatch.waitForExistence(timeout: 45))
        XCTAssertFalse(error.exists)
        try capture("retry-large-result")
    }

    func testEnglishAndFrench() throws {
        try tour(["start", "crop", "waiting", "text", "table", "export", "consent"], language: "en")
        try tour(["start", "crop", "waiting", "text", "table", "export", "consent"], language: "fr")
    }

    /// Sends a real document to the test server from the app and checks the text on screen.
    func testRealScan() throws {
        let samples = try samplesDirectory()
        guard let url = environment["SCANMEIA_API_URL"], !url.isEmpty,
              let token = environment["SCANMEIA_DEV_TOKEN"], !token.isEmpty else {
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
        let title = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'CONTRATO DE ARRENDAMIENTO'")).firstMatch
        XCTAssertTrue(title.exists, "The scanned text must be on screen")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'La nube no está disponible'")).firstMatch.exists)
        try capture("real-scan")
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
        defer { app.terminate() }
        var progress = ScreenTourPanel.Progress()
        // Repeated values must both be visible on one page. Never count the same pixel twice
        // on overlapping screenshots or mistake the subtotal for the total.
        var missing = ["28.50": 1, "57.00": 1, "46.90": 2, "32.00": 1, "27.20": 1,
                       "189.00": 2, "TOTAL MXN 320.10": 1, "500.00": 1, "179.90": 1]
        for page in 0 ..< 16 where !missing.isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            let shot = try capture("\(suffix)-\(page)")
            let screen = try orientedImage(shot)
            let width = app.windows.firstMatch.frame.width
            // Exclude the receipt thumbnail and notes in the two-column reader.
            let left = width >= 720 && extra.isEmpty ? CGFloat(screen.width) * 276 / width : 0
            let area = CGRect(x: left, y: 0, width: CGFloat(screen.width) - left, height: CGFloat(screen.height))
            let image = try XCTUnwrap(screen.cropping(to: area))
            guard progress.accepts(try centerPixels(image)) else {
                return XCTFail("\(deviceName) \(suffix): table unchanged after two drags on page \(page). Missing \(missing.keys.sorted())")
            }
            let request = VNRecognizeTextRequest()
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0
            try VNImageRequestHandler(cgImage: image).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            for (value, count) in Array(missing) {
                let pattern = #"(?<![\p{L}\d.])"# + NSRegularExpression.escapedPattern(for: value) + #"(?![\d.])"#
                let re = try NSRegularExpression(pattern: pattern)
                if re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) >= count {
                    missing.removeValue(forKey: value)
                }
            }
            if missing.isEmpty || page == 15 { break }
            // A short drag keeps an overlap, so no amount can hide between two pages.
            if deviceName.lowercased().contains("abierto") {
                let surface = app.scrollViews.firstMatch
                let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.79))
                start.press(forDuration: 0.1, thenDragTo: surface.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.32)),
                            withVelocity: .slow, thenHoldForDuration: 0.15)
            } else {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.72))
                start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.42)),
                            withVelocity: .slow, thenHoldForDuration: 0.15)
            }
        }
        XCTAssertTrue(missing.isEmpty, "Not readable on screen: \(missing.keys.sorted())")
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
        app.launchArguments = ["-app.language", "es", "-privacy.cloudConsent", "localOnly",
                               "-privacy.cloudConsent.version", "3"]
        app.launch()
        let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH[c] 'Foto' OR label BEGINSWITH[c] 'Photo'"))
        let copy = app.buttons["Copiar"].firstMatch
        for newestFirst in [true, false] {
            let library = app.buttons["Elegir una foto"].firstMatch
            XCTAssertTrue(library.waitForExistence(timeout: 15))
            library.tap()
            XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 20), "The photo library must open")
            let count = photos.count
            XCTAssertGreaterThan(count, 0)
            photos.element(boundBy: newestFirst ? 0 : count - 1).tap()
            let scan = app.buttons["Escanear"].firstMatch
            XCTAssertTrue(scan.waitForExistence(timeout: 15), "The chosen photo must reach the crop screen")
            try capture("library-crop")
            XCTAssertTrue(app.buttons["Solo local"].firstMatch.exists, "Never send a library photo to the cloud")
            scan.tap()
            if copy.waitForExistence(timeout: 30),
               app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'ARRENDAMIENTO'")).firstMatch.exists { break }
            app.buttons["Nuevo escaneo"].firstMatch.tap()
            app.buttons.matching(NSPredicate(format: "label == 'Nuevo escaneo'")).allElementsBoundByIndex.last?.tap()
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'ARRENDAMIENTO'")).firstMatch.exists)
        try capture("library-result")
        app.buttons["Exportar"].firstMatch.tap()
        let pdf = app.buttons["PDF"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 5))
        pdf.tap()
        // A share sheet alone is not proof that the destination received a usable file.
        XCTAssertTrue(app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout: 20), "The share sheet must open")
        try capture("library-share")
    }

    private func checkConsent(in app: XCUIApplication, language: String) throws {
        let titles = ["es": "Procesamiento en la nube y tus datos", "en": "Cloud processing and your data",
                      "fr": "Traitement cloud et vos données"]
        let title = try XCTUnwrap(titles[language])
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 10))
        let recipients = NSPredicate(format: "label CONTAINS 'Vercel' AND label CONTAINS 'OpenAI' AND label CONTAINS 'Anthropic'")
        XCTAssertTrue(app.staticTexts.matching(recipients).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Apple'")).firstMatch.exists)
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
            case "consent":
                try checkConsent(in: app, language: language)
                expected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Vercel'")).firstMatch
            default: XCTFail("Unexpected state: \(state)"); return
            }
            XCTAssertTrue(expected.waitForExistence(timeout: 15), "\(state) \(language) \(suffix)")
            // Wait for the opening transition so the picture shows the final layout.
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            let shot = try capture("\(state)-\(language)-\(suffix)")
            if !["export", "consent"].contains(state) {
                XCTAssertEqual(try backgroundBrightness(shot) < 0.3, suffix == "dark", "The screen must follow the \(suffix) setting")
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
        if state != "consent" && !extra.contains("-privacy.cloudConsent") {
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

    // Ignore clock, radio icons, scroll indicators and most of the bottom action bar.
    private func centerPixels(_ image: CGImage) throws -> [UInt8] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let region = try XCTUnwrap(image.cropping(to: bounds.insetBy(dx: width * 0.1, dy: height * 0.1)))
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side)
        try pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: side, height: side,
                                                  bitsPerComponent: 8, bytesPerRow: side,
                                                  space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.interpolationQuality = .medium
            context.draw(region, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
        }
        return pixels
    }

    private func orientedImage(_ shot: XCUIScreenshot) throws -> CGImage {
        let source = shot.image
        let raster = try XCTUnwrap(source.cgImage)
        if source.imageOrientation == .up { return raster }
        // Preserve the original attachment. Rotate the in-memory analysis
        // copy using the stored orientation at the original pixel scale.
        let format = UIGraphicsImageRendererFormat()
        format.scale = source.scale
        let rendered = UIGraphicsImageRenderer(size: source.size, format: format).image { _ in
            source.draw(at: .zero)
        }
        return try XCTUnwrap(rendered.cgImage)
    }

    private struct CaptureFailure: Error, CustomStringConvertible {
        let description: String
    }

    @discardableResult
    private func capture(_ name: String, expected: String? = nil) throws -> XCUIScreenshot {
        let label = expected ?? deviceName
        let screens = XCUIScreen.screens
        var rejected: [(shot: XCUIScreenshot, reason: String)] = []
        for screen in screens {
            let shot = screen.screenshot()
            guard let image = shot.image.cgImage else {
                rejected.append((shot, "missing image"))
                continue
            }
            let display = try orientedImage(shot)
            let size = "\(image.width)x\(image.height) orientation \(shot.image.imageOrientation.rawValue), displayed \(display.width)x\(display.height)"
            print("PANEL \(label) \(size)")
            guard ScreenTourPanel.matches(label: label, width: display.width, height: display.height,
                                          screenCount: screens.count) else {
                rejected.append((shot, "\(size) unexpected dimensions"))
                continue
            }
            guard ScreenTourPanel.hasContent(try centerPixels(display)) else {
                rejected.append((shot, "\(size) blank or low-contrast center"))
                continue
            }
            keep(name, screenshot: shot)
            return shot
        }
        for (index, item) in rejected.enumerated() {
            keep("\(name)-rejected-\(index)", screenshot: item.shot)
        }
        let reasons = rejected.map { $0.reason }.joined(separator: ", ")
        throw CaptureFailure(description: "\(name): no usable panel for \(label) among \(screens.count) screens. \(reasons)")
    }

    /// Brightness of the empty strip at the left edge, halfway down the screen.
    private func backgroundBrightness(_ shot: XCUIScreenshot) throws -> CGFloat {
        let image = try orientedImage(shot)
        let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 4, y: image.height / 2, width: 8, height: 8)))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 765
    }

    private func keep(_ name: String, screenshot: XCUIScreenshot) {
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = "\(deviceName)-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

// Validate the individual cells of a normal-size iPhone grid after a real local scan.
extension ScreenTourTests {
    func testLocalPhotoRows() throws {
        try XCTSkipUnless(deviceName.lowercased().contains("iphone"), "Normal-size iPhone grid only")
        let root = try samplesDirectory()
        for key in ["ticket", "ticket_fr"] {
            let app = XCUIApplication()
            app.launchArguments = ["-app.language","es","-privacy.cloudConsent","localOnly",
                 "-privacy.cloudConsent.version","3","-SCAN_API_URL","http://127.0.0.1:1/api/extract",
                 "-SCAN_SAMPLE_IMAGE",root + "/" + key + ".jpg"]
            app.launch()
            defer { app.terminate() }
            func press(_ label: String) throws {
                let b = app.buttons[label].firstMatch
                guard b.waitForExistence(timeout: 8), b.isHittable else {
                    try capture("missing-\(label)")
                    throw NSError(domain: "Inactive button \(label)", code: 2)
                }
                b.tap()
            }
            guard app.buttons["Solo local"].firstMatch.waitForExistence(timeout: 15) else {
                return XCTFail("Local-only mode unavailable")
            }
            try press("Escanear")
            XCTAssertTrue(app.buttons["Copiar"].firstMatch.waitForExistence(timeout: 35))
            RunLoop.current.run(until: Date().addingTimeInterval(0.65))
            let language = key == "ticket" ? "es" : "fr"
            try capture("proof-\(language)-reader")
            let expectedRows = key == "ticket" ? [
                ["Leche entera 1 L", "2", "28.50", "57.00"],
                ["Pan de caja integral", "1", "46.90", "46.90"],
                ["Jitomate saladet kg", "0.850", "32.00", "27.20"],
                ["Café molido 454 g", "1", "189.00", "189.00"]
            ] : [
                ["Lait entier 1 L", "2", "1,25", "2,50"],
                ["Pain complet", "1", "2,90", "2,90"],
                ["Tomates kg", "0,850", "2,00", "1,70"],
                ["Café moulu", "1", "5,90", "5,90"]
            ]
            let cells = app.staticTexts.allElementsBoundByIndex.map { ($0.label, $0.frame) }
            for expected in expectedRows {
                let first = try XCTUnwrap(cells.first { $0.0 == expected[0] })
                let row = cells.filter { abs($0.1.midY - first.1.midY) < 4 && !$0.0.isEmpty }
                    .sorted { $0.1.minX < $1.1.minX }
                print("ROW \(key) \(row.map { $0.0 }) \(row.map { $0.1.minX })")
                XCTAssertEqual(row.map { $0.0 },expected)
                XCTAssertEqual(row.count, 4)
                // Selectable text reports a frame 16 pt wider on each side than the drawn glyphs.
                for (left, right) in zip(row, row.dropFirst()) {
                    XCTAssertLessThanOrEqual(left.1.maxX - 16, right.1.minX + 16 + 1)
                }
            }
        }
    }
}
