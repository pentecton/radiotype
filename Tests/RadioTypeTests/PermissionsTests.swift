import XCTest
@testable import RadioType

final class PermissionsTests: XCTestCase {
    func testMenuTitles() {
        XCTAssertEqual(menuTitle(.needsAccessibility, model: .missing, download: .idle, control: "Accessibility"),
                       "Accessibility is off")
        XCTAssertEqual(menuTitle(.needsAccessibility, model: .missing, download: .idle,
                                 control: "Device Control and Data Access"),
                       "Device Control and Data Access is off")
        XCTAssertEqual(menuTitle(.needsMicrophone, model: .missing, download: .idle), "Microphone is off")
        XCTAssertEqual(menuTitle(.loadingModel, model: .loading, download: .idle), "Loading model…")
        XCTAssertEqual(menuTitle(.noModel, model: .missing, download: .failed), "Model download failed")
        XCTAssertEqual(menuTitle(nil, model: .ready, download: .idle),
                       "Ready. Hold \(Settings.triggerKey.title) to dictate")
    }

    /// The first press asks macOS, whose dialog opens the pane; later presses open the pane, in case macOS does
    /// not show its dialog. Never both at once: the dialog would stay behind the pane.
    func testControlButtonAsksFirstThenOpensSettings() {
        XCTAssertEqual(ControlStep(asked: false), .ask)
        XCTAssertEqual(ControlStep(asked: false).button, "Allow…")
        XCTAssertEqual(ControlStep(asked: true), .openSettings)
        XCTAssertEqual(ControlStep(asked: true).button, "Open Settings…")
    }

    /// The name System Settings gives the permission that lets the app see the trigger key and type: it changed
    /// in macOS 27.0 and again in 27.3.
    func testControlPermissionNamePerMacOSVersion() {
        func name(_ major: Int, _ minor: Int) -> String {
            controlPermissionName(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        XCTAssertEqual(name(15, 0), "Accessibility")
        XCTAssertEqual(name(26, 7), "Accessibility")
        XCTAssertEqual(name(27, 0), "Device Control and Data Access")
        XCTAssertEqual(name(27, 2), "Device Control and Data Access")
        XCTAssertEqual(name(27, 3), "System & App Protection Override")
        XCTAssertEqual(name(28, 0), "System & App Protection Override")
    }

    /// The island's label must fit its wing beside the widest notch (about 200 pt), or the text is cut off.
    func testEveryIslandLabelFitsTheWing() {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let m = IslandMetrics.self
        let room = (m.panelWidth - 2 * m.shoulder - 200) / 2 - m.wingInset - m.glyph - m.gap - m.notchGap
        let reasons: [BlockReason] = [.loadingModel, .noModel, .modelFailedCheck, .modelLoadFailed, .needsMicrophone,
                                      .needsAccessibility, .secureInput, .noMicrophone, .microphoneError,
                                      .transcriptionFailed, .typingFailed, .noSpeech, .timeLimit]
        let states: [Indicator.State] = [.starting, .startingSlowly, .listening, .handsFree, .transcribing] + reasons.map { .blocked($0) }
        for state in states {
            let label = state.label(motion: false)   // the widest: hands-free keeps its word under Reduce Motion
            let width = ceil((label as NSString).size(withAttributes: [.font: font]).width)
            XCTAssertLessThanOrEqual(width, room, label)
        }
        // The same on every macOS: the permission's own name is too long for the island.
        XCTAssertEqual(BlockReason.needsAccessibility.label, "Allow in Settings")
    }

    /// Green when ready, grey while busy, orange when the user is needed. A misspelt SF Symbol draws nothing.
    func testMenuStatusSymbols() {
        XCTAssertEqual(menuStatusSymbol(nil, download: .idle).color, .systemGreen)
        XCTAssertEqual(menuStatusSymbol(.loadingModel, download: .idle).color, .secondaryLabelColor)
        XCTAssertEqual(menuStatusSymbol(.noModel, download: .downloading(received: 1, total: 2)).color, .secondaryLabelColor)
        for block: BlockReason in [.needsAccessibility, .needsMicrophone, .noModel, .modelFailedCheck, .modelLoadFailed] {
            XCTAssertEqual(menuStatusSymbol(block, download: .idle).color, .systemOrange, "\(block)")
            XCTAssertTrue(menuNeedsSetup(block), "\(block)")
        }
        XCTAssertFalse(menuNeedsSetup(nil))
        XCTAssertFalse(menuNeedsSetup(.loadingModel))
        for (block, download) in [(nil, .idle), (.loadingModel, .idle), (.noModel, .idle),
                                  (.noModel, .downloading(received: 1, total: 2))] as [(BlockReason?, DownloadState)] {
            let name = menuStatusSymbol(block, download: download).name
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    /// The Speech Model menu: name, summary and size, as the setup window shows them.
    func testModelChoiceTitles() {
        XCTAssertEqual(modelChoiceTitle(Settings.parakeet), "Parakeet (faster, 25 European languages, 668 MB)")
        XCTAssertEqual(modelChoiceTitle(Settings.whisper), "Whisper (slower, 99 languages, 574 MB)")
    }

    /// Parakeet detects the language itself, so the menu says so instead of offering a choice it would ignore.
    func testSpokenLanguageTitle() {
        XCTAssertEqual(spokenLanguageTitle(engine: .parakeet), "Spoken Language: Detected by the model")
        XCTAssertEqual(spokenLanguageTitle(engine: .whisper), "Spoken Language")
    }

    func testModelStatusText() {
        XCTAssertEqual(modelStatusText(.missing, .downloading(received: 312_000_000, total: 574_041_195)), "Downloading model… 312 of 574 MB")
        XCTAssertEqual(modelStatusText(.verifying(0.29), .idle), "Verifying model… 29 %")   // 28.999…
        XCTAssertEqual(modelStatusText(.loading, .idle), "Loading model…")
        XCTAssertEqual(modelStatusText(.ready, .idle), "Model ready")
        XCTAssertEqual(modelStatusText(.invalid, .idle), "Model file failed verification")
        XCTAssertEqual(modelStatusText(.loadFailed, .idle), "Model could not be loaded")   // not a bad file
        XCTAssertEqual(modelStatusText(.missing, .failed), "Model download failed")
        XCTAssertEqual(modelStatusText(.invalid, .failed), "Model download failed")   // replacing a bad file
        XCTAssertEqual(modelStatusText(.missing, .idle), "Model not installed")
    }

    /// The same waveform in every state, tinted by macOS (white on a dark menu bar, black on a light one).
    func testMenuBarIconIsATemplateWaveform() throws {
        let image = menuBarIcon()
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, CGSize(width: 18, height: 18))
        XCTAssertEqual(image.accessibilityDescription, "RadioType")

        let pixels = try render(image)
        for x in [3.0, 6, 9, 12, 15] { XCTAssertGreaterThan(pixels(x, 9).a, 200, "bar at \(x)") }
        for x in [4.5, 7.5, 10.5, 13.5] { XCTAssertEqual(pixels(x, 9).a, 0, "gap at \(x)") }
        XCTAssertGreaterThan(pixels(9, 3).a, 200)   // the middle bar is 14 pt tall
        XCTAssertEqual(pixels(3, 3).a, 0)           // the outer ones are 6 pt
    }

    /// A newer version adds a dot at the top right. The icon stays a template, and the bars do not move.
    func testMenuBarIconDot() throws {
        let plain = try render(menuBarIcon()), dotted = try render(menuBarIcon(dot: true))
        XCTAssertTrue(menuBarIcon(dot: true).isTemplate)
        XCTAssertEqual(menuBarIcon(dot: true).size, CGSize(width: 18, height: 18))
        XCTAssertEqual(plain(15.5, 15.5).a, 0)
        XCTAssertGreaterThan(dotted(15.5, 15.5).a, 200)
        XCTAssertGreaterThan(dotted(14, 15.5).a, 200)    // 5 pt wide: from 13 to 18
        XCTAssertEqual(dotted(12, 15.5).a, 0)
        XCTAssertEqual(dotted(15, 12.5).a, 0)            // a gap between the dot and the bar under it
        for x in [3.0, 6, 9, 12, 15] { XCTAssertEqual(dotted(x, 9).a, plain(x, 9).a, "bar at \(x)") }
    }

    /// The dot for a newer version is blue, Apple's colour for "new" (the unread dot of Mail and Messages), not
    /// one of the privacy dots (orange microphone, green camera, purple screen). With Differentiate Without Color
    /// or Increase Contrast it is the plain dot of the template icon, white or black like the bars.
    func testUpdateDotIsBlueUnlessTheUserTurnedColourDown() {
        XCTAssertEqual(menuBarDot(newer: false, differentiateWithoutColor: false, increaseContrast: false), .none)
        XCTAssertEqual(menuBarDot(newer: false, differentiateWithoutColor: true, increaseContrast: true), .none)
        XCTAssertEqual(menuBarDot(newer: true, differentiateWithoutColor: false, increaseContrast: false), .blue)
        XCTAssertEqual(menuBarDot(newer: true, differentiateWithoutColor: true, increaseContrast: false), .plain)
        XCTAssertEqual(menuBarDot(newer: true, differentiateWithoutColor: false, increaseContrast: true), .plain)
    }

    /// The blue dot covers the spot of the template dot: 5 pt at the top right of the 18 pt icon, which the
    /// status item's button centres. Its view may be flipped.
    func testBlueDotSitsWhereTheTemplateDotWas() {
        let button = CGRect(x: 0, y: 0, width: 24, height: 22)   // icon at x 3...21, y 2...20
        XCTAssertEqual(menuBarDotFrame(in: button, flipped: false), CGRect(x: 16, y: 15, width: 5, height: 5))
        XCTAssertEqual(menuBarDotFrame(in: button, flipped: true), CGRect(x: 16, y: 2, width: 5, height: 5))
    }

    /// Draws `image` at 4× and returns a lookup of RGBA by point (y up).
    private func render(_ image: NSImage) throws -> (CGFloat, CGFloat) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let scale: CGFloat = 4, w = Int(image.size.width * scale), h = Int(image.size.height * scale)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        return { x, y in
            withExtendedLifetime(ctx) {   // `data` belongs to the context
                let px = min(Int(x * scale), w - 1), py = min(Int(y * scale), h - 1)
                let i = (h - 1 - py) * w * 4 + px * 4   // bitmap memory starts at the top row
                return (data[i], data[i + 1], data[i + 2], data[i + 3])
            }
        }
    }

    func testDictationEndsBlockedOnAnyFailure() {
        XCTAssertEqual(indicatorState(after: .typed), .hidden)
        XCTAssertEqual(indicatorState(after: .nothingToType), .hidden)
        XCTAssertEqual(indicatorState(after: .blockedSecureInput), .blocked(.secureInput))
        XCTAssertEqual(indicatorState(after: .failed), .blocked(.typingFailed))
        // nil: whisper.cpp failed, so nothing was typed and typing is not what went wrong
        XCTAssertEqual(indicatorState(after: nil), .blocked(.transcriptionFailed))
    }

    /// After each part: type it and go on. A part without speech ends the dictation untyped (a forgotten
    /// microphone). The 12th part, about 60 minutes in, is typed and ends it.
    func testWhatFollowsAPart() {
        XCTAssertEqual(action(afterPart: 1, hasSpeech: true), .typeAndContinue)
        XCTAssertEqual(action(afterPart: 11, hasSpeech: true), .typeAndContinue)
        XCTAssertEqual(action(afterPart: 12, hasSpeech: true), .typeAndEnd(.timeLimit))
        XCTAssertEqual(action(afterPart: 3, hasSpeech: false), .end(.noSpeech))
        XCTAssertEqual(action(afterPart: 12, hasSpeech: false), .end(.noSpeech))
        XCTAssertEqual(BlockReason.noSpeech.label, "No speech")
        XCTAssertEqual(BlockReason.timeLimit.label, "Time limit reached")
    }

    /// The first unmet need wins: Accessibility, then Microphone, then the model, then a password field.
    func testBlockReasonOrder() {
        func reason(_ accessibility: Bool, _ microphone: Bool, _ model: ModelState, secure: Bool = false) -> BlockReason? {
            blockReason(accessibility: accessibility, microphone: microphone, model: model, secureInput: secure)
        }
        XCTAssertNil(reason(true, true, .ready))
        XCTAssertEqual(reason(true, true, .ready, secure: true), .secureInput)
        XCTAssertEqual(reason(false, false, .missing, secure: true), .needsAccessibility)
        XCTAssertEqual(reason(true, false, .missing), .needsMicrophone)
        XCTAssertEqual(reason(true, true, .verifying(0.4)), .loadingModel)
        XCTAssertEqual(reason(true, true, .loading), .loadingModel)
        XCTAssertEqual(reason(true, true, .missing), .noModel)
        XCTAssertEqual(reason(true, true, .invalid, secure: true), .modelFailedCheck)
        XCTAssertEqual(reason(true, true, .loadFailed), .modelLoadFailed)
    }
}
