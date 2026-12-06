import ImageIO
import XCTest
@testable import RadioType

final class IndicatorTests: XCTestCase {
    func testDisplayLevelMapsMinus50To0AndMinus10To1dBFS() {
        XCTAssertEqual(displayLevel(0), 0)
        XCTAssertEqual(displayLevel(1), 1)
        XCTAssertEqual(displayLevel(0.1), 0.75, accuracy: 0.001)
        XCTAssertEqual(displayLevel(0.00316), 0, accuracy: 0.01)
        XCTAssertEqual(displayLevel(-1), 0)
    }

    func testBarHeights() {
        XCTAssertEqual(barHeights(level: 0, phase: 1), [4, 4, 4, 4, 4])
        XCTAssertEqual(barHeights(level: .nan, phase: 1), [4, 4, 4, 4, 4])
        let loud = barHeights(level: 1, phase: 2)
        XCTAssertEqual(loud.count, 5)
        XCTAssertTrue(loud.allSatisfy { $0 >= 4 && $0 <= 18 })
        XCTAssertGreaterThan(Set(loud).count, 1)
    }

    /// Renders the open island in each state. With RT_RENDER=<dir> it also writes one PNG per state for review.
    @MainActor func testOpenIslandDrawsNothingInsideTheNotch() throws {
        let notchRect = CGRect(x: 226, y: 0, width: 188, height: 32)
        let states: [(String, Indicator.State)] = [
            ("starting", .starting), ("starting slowly", .startingSlowly), ("recording", .listening),
            ("hands-free", .handsFree),
            ("transcribing", .transcribing),
            ("blocked", .blocked(.secureInput)), ("loading", .blocked(.loadingModel)),
            ("update", .update(Version("1.3.0")!)),
        ]
        for (name, state) in states {
            let layers = IslandLayers()
            layers.root.frame = CGRect(x: 0, y: 0, width: 640, height: 32)
            layers.reset(notch: notchRect, real: true)
            layers.show(state, motion: false)
            if state.isRecording { layers.apply(level: 0.8, phase: 1) }
            let image = try XCTUnwrap(render(layers.root, scale: 2))

            let inside = pixels(image, in: notchRect.insetBy(dx: 2, dy: 2), scale: 2)
            XCTAssertTrue(inside.allSatisfy { $0.r < 8 && $0.g < 8 && $0.b < 8 && $0.a > 247 }, "\(name): drawn inside the notch")
            let farLeft = pixels(image, in: CGRect(x: 0, y: 0, width: 20, height: 32), scale: 2)
            XCTAssertTrue(farLeft.allSatisfy { $0.a == 0 }, "\(name): island wider than expected")
            let leftWing = pixels(image, in: CGRect(x: notchRect.minX - 130, y: 0, width: 130, height: 32), scale: 2)
            XCTAssertTrue(leftWing.contains { $0.r > 150 || $0.g > 150 || $0.b > 150 }, "\(name): left wing is empty")

            if let dir = ProcessInfo.processInfo.environment["RT_RENDER"] {
                try writePNG(image, to: "\(dir)/island-\(name).png")
            }
        }
    }

    /// Only messages and a slow microphone (after `slowStartDelay`) have a word; hands-free too under Reduce Motion,
    /// where its dot does not blink.
    @MainActor func testOnlyMessagesAndASlowStartHaveAWord() {
        for motion in [true, false] {
            XCTAssertEqual(Indicator.State.starting.label(motion: motion), "")
            XCTAssertEqual(Indicator.State.listening.label(motion: motion), "")
            XCTAssertEqual(Indicator.State.transcribing.label(motion: motion), "")
            XCTAssertEqual(Indicator.State.startingSlowly.label(motion: motion), "Starting microphone")
            XCTAssertEqual(Indicator.State.blocked(.noSpeech).label(motion: motion), "No speech")
        }
        XCTAssertEqual(Indicator.State.handsFree.label(motion: true), "")
        XCTAssertEqual(Indicator.State.handsFree.label(motion: false), "Hands-free")
        XCTAssertEqual(Indicator.slowStartDelay, 1)
    }

    /// The update reminder names the app and the version on the left (the island does not show the app's name
    /// elsewhere) and has a white "Download" button in the right wing, in place of the voice bars, so that the user
    /// sees that it can be clicked.
    @MainActor func testTheUpdateReminderHasADownloadButton() throws {
        let update = Indicator.State.update(Version("1.3.0")!)
        for motion in [true, false] { XCTAssertEqual(update.label(motion: motion), "RadioType 1.3.0") }
        XCTAssertEqual(update.trailing, "Download")
        XCTAssertEqual(Indicator.State.transcribing.trailing, "")
        XCTAssertEqual(Indicator.State.blocked(.noSpeech).trailing, "")

        let notchRect = CGRect(x: 226, y: 0, width: 188, height: 32)
        let layers = IslandLayers()
        layers.root.frame = CGRect(x: 0, y: 0, width: 640, height: 32)
        layers.reset(notch: notchRect, real: true)
        layers.show(update, motion: false)
        let image = try XCTUnwrap(render(layers.root, scale: 2))
        let rightWing = pixels(image, in: CGRect(x: notchRect.maxX, y: 0, width: 140, height: 32), scale: 2)
        let white = rightWing.filter { $0.r > 240 && $0.g > 240 && $0.b > 240 }.count
        XCTAssertGreaterThan(white, 2_000, "no white button in the right wing")   // a pill of about 70 x 20 pt
        XCTAssertFalse(rightWing.contains { $0.r > 150 && $0.g < 120 }, "red voice bars beside the button")
        let leftWing = pixels(image, in: CGRect(x: notchRect.minX - 140, y: 0, width: 140, height: 32), scale: 2)
        XCTAssertTrue(leftWing.contains { $0.g > 150 && $0.r < 120 && $0.b < 160 }, "no green arrow")
        let beyond = pixels(image, in: CGRect(x: 0, y: 0, width: 60, height: 32), scale: 2)
        XCTAssertTrue(beyond.allSatisfy { $0.a == 0 }, "wider than the reminder needs")
    }

    /// Messages fold by themselves: a blocked reason after 1.5 s, the update reminder after 10 s (once a day, and it
    /// can be clicked).
    func testMessagesFoldThemselves() {
        XCTAssertEqual(Indicator.State.blocked(.noSpeech).holdTime, 1.5)
        XCTAssertEqual(Indicator.State.update(Version("1.3.0")!).holdTime, 10)
        for state in [Indicator.State.hidden, .starting, .startingSlowly, .listening, .handsFree, .transcribing] {
            XCTAssertNil(state.holdTime, "\(state)")
        }
    }

    /// Without a word, each wing is 51 pt wide (beside a 188 pt notch, the island is 290 pt), not 130 pt.
    @MainActor func testRecordingAndTranscribingIslandsAreCompact() throws {
        let notchRect = CGRect(x: 226, y: 0, width: 188, height: 32)
        for state in [Indicator.State.starting, .listening, .transcribing] {
            let layers = IslandLayers()
            layers.root.frame = CGRect(x: 0, y: 0, width: 640, height: 32)
            layers.reset(notch: notchRect, real: true)
            layers.show(state, motion: false)
            let image = try XCTUnwrap(render(layers.root, scale: 2))

            let outside = IslandMetrics.minWing + IslandMetrics.shoulder + 1
            for x in [notchRect.minX - outside - 20, notchRect.maxX + outside] {
                let beyond = pixels(image, in: CGRect(x: x, y: 0, width: 20, height: 32), scale: 2)
                XCTAssertTrue(beyond.allSatisfy { $0.a == 0 }, "\(state): wider than its wings")
            }
            let wing = pixels(image, in: CGRect(x: notchRect.minX - 40, y: 0, width: 40, height: 32), scale: 2)
            XCTAssertTrue(wing.contains { $0.a > 247 && $0.r < 8 && $0.g < 8 && $0.b < 8 }, "\(state): no black wing")
        }
    }

    /// The word, glyph and bars are clipped to the black outline at every moment: the clip has the outline's path and
    /// runs the same animation. Without the clip, a quick double-tap (which opens on "Starting microphone", the widest
    /// word) showed white text on the menu bar before the outline had grown under it. `render(in:)` ignores masks and
    /// animations, so this test compares the clip with the outline instead of pixels.
    @MainActor func testContentIsClippedToTheOutlineWhileItMoves() throws {
        let layers = IslandLayers()
        layers.root.frame = CGRect(x: 0, y: 0, width: 640, height: 32)
        layers.reset(notch: CGRect(x: 226, y: 0, width: 188, height: 32), real: true)
        let outline = try XCTUnwrap(layers.root.sublayers?.first as? CAShapeLayer)
        let content = try XCTUnwrap(layers.root.sublayers?.last)
        let clip = try XCTUnwrap(content.mask as? CAShapeLayer, "the content is not clipped to the outline")

        func assertFollows(_ step: String) {
            XCTAssertEqual(clip.frame, outline.frame, step)
            XCTAssertEqual(clip.path, outline.path, step)
            let a = outline.animation(forKey: "morph") as? CABasicAnimation
            let b = clip.animation(forKey: "morph") as? CABasicAnimation
            XCTAssertEqual(a == nil, b == nil, "\(step): only one of them moves")
            guard let a, let b else { return }
            XCTAssertEqual(type(of: a) == type(of: b), true, step)
            XCTAssertEqual(a.keyPath, b.keyPath, step)
            XCTAssertEqual(a.fromValue.map { $0 as! CGPath }, b.fromValue.map { $0 as! CGPath }, step)
            XCTAssertEqual(a.toValue.map { $0 as! CGPath }, b.toValue.map { $0 as! CGPath }, step)
            XCTAssertEqual(a.beginTime, b.beginTime, step)
            XCTAssertEqual(a.duration, b.duration, step)
            XCTAssertEqual(a.timingFunction, b.timingFunction, step)
            if let a = a as? CASpringAnimation, let b = b as? CASpringAnimation {
                XCTAssertEqual([a.mass, a.stiffness, a.damping, a.initialVelocity],
                               [b.mass, b.stiffness, b.damping, b.initialVelocity], step)
            }
        }

        assertFollows("closed")
        layers.show(.startingSlowly, motion: true)           // a slow microphone opens on the widest word
        assertFollows("opening")
        layers.show(.handsFree, motion: true)                // the microphone hears: the island narrows
        assertFollows("narrowing")
        layers.fold(motion: true) {}
        assertFollows("folding")
        layers.show(.listening, motion: true)                // a key press while it folds
        assertFollows("reopening")
        layers.show(.blocked(.secureInput), motion: false)   // Reduce Motion
        assertFollows("without motion")
        layers.fold(motion: false) {}
        assertFollows("folded without motion")
    }

    /// The glyph and the word move together, so the word keeps its distance from the glyph. Its anchor is its left
    /// edge: with a centred anchor, the red dot slid over the "H" of "Hands-free".
    @MainActor func testWordKeepsItsDistanceFromTheGlyph() throws {
        let (layers, _, content) = island()
        let dot = try XCTUnwrap(content.sublayers?.first)
        let word = try XCTUnwrap(content.sublayers?.compactMap { $0 as? CATextLayer }.first)
        for state in [Indicator.State.starting, .startingSlowly, .blocked(.secureInput), .startingSlowly] {
            layers.show(state, motion: true)
            let left = word.position.x - word.anchorPoint.x * word.bounds.width
            XCTAssertEqual(left, dot.position.x + IslandMetrics.glyph / 2 + IslandMetrics.gap, "\(state)")
        }
    }

    /// Without a word, the word's layer hides: the last word ("Hands-free") showed beside the spinner of a double-tap.
    @MainActor func testNoWordHidesTheWordLayer() throws {
        let (layers, _, content) = island()
        let word = try XCTUnwrap(content.sublayers?.compactMap { $0 as? CATextLayer }.first)
        layers.show(.startingSlowly, motion: true)
        XCTAssertFalse(word.isHidden)
        for state in [Indicator.State.starting, .listening, .handsFree, .transcribing] {
            layers.show(state, motion: true)
            XCTAssertTrue(word.isHidden, "\(state): the last word still shows")
        }
    }

    /// A hold and a double-tap open the same way, on the grey spinner. When the microphone hears, the outline and the
    /// glyphs stay, and the opening spring goes on (a new one would start from rest: a second push).
    @MainActor func testARecordingKeepsTheWidthItOpenedAt() throws {
        for state in [Indicator.State.listening, .handsFree] {
            let (layers, outline, content) = island()
            let glyphs = try XCTUnwrap(content.sublayers)
            layers.show(.starting, motion: true)
            let (path, places) = (outline.path, glyphs.map(\.position))
            let opening = outline.animation(forKey: "morph")
            layers.show(state, motion: true)
            XCTAssertEqual(outline.path, path, "\(state)")
            XCTAssertEqual(glyphs.map(\.position), places, "\(state)")
            XCTAssertTrue(outline.animation(forKey: "morph") === opening, "\(state): the opening spring starts again")
        }
    }

    /// When the open island changes its width, the content gets the outline's spring, from the same moment, so it
    /// keeps its distance from the edges. Reduce Motion: no movement.
    @MainActor func testContentMovesWithTheOutline() throws {
        let (layers, outline, content) = island()
        let glyphs = try XCTUnwrap(content.sublayers)
        layers.show(.transcribing, motion: true)
        layers.show(.blocked(.noSpeech), motion: true)   // the island widens for the message
        let morph = try XCTUnwrap(outline.animation(forKey: "morph") as? CASpringAnimation)
        for glyph in glyphs {
            let move = try XCTUnwrap(glyph.animation(forKey: "move") as? CASpringAnimation)
            XCTAssertEqual([move.stiffness, move.damping, move.duration, move.beginTime],
                           [morph.stiffness, morph.damping, morph.duration, morph.beginTime])
        }
        layers.show(.listening, motion: false)
        XCTAssertTrue(glyphs.allSatisfy { $0.animation(forKey: "move") == nil }, "Reduce Motion: the content moves")
    }

    /// In hands-free the red dot blinks and does not grow with the voice. Not in other states, nor under Reduce Motion.
    @MainActor func testTheRedDotBlinksInHandsFree() throws {
        let (layers, _, content) = island()
        let dot = try XCTUnwrap(content.sublayers?.first)
        layers.show(.handsFree, motion: true)
        XCTAssertNotNil(dot.animation(forKey: "blink"))
        layers.apply(level: 1, phase: 0)
        XCTAssertTrue(CATransform3DIsIdentity(dot.transform), "the blinking dot grows with the voice")
        layers.show(.listening, motion: true)
        XCTAssertNil(dot.animation(forKey: "blink"))
        layers.apply(level: 1, phase: 0)
        XCTAssertFalse(CATransform3DIsIdentity(dot.transform), "during a hold the dot does not follow the voice")
        layers.show(.handsFree, motion: false)
        XCTAssertNil(dot.animation(forKey: "blink"), "Reduce Motion: the dot blinks")
    }

    /// Hands-free pulses red after 10 s without a voice, and again every 10 s while it stays quiet. A voice starts
    /// the count again.
    @MainActor func testHandsFreePulsesRedAfterAQuiet() throws {
        let (quiet, voice): (Float, Float) = (0.001, 0.1)   // -60 and -20 dBFS
        var reminder = QuietReminder(since: 0)
        XCTAssertEqual([0, 5, 9.9].map { reminder.hear(quiet, at: $0) }, [false, false, false])
        XCTAssertTrue(reminder.hear(quiet, at: 10))
        XCTAssertFalse(reminder.hear(quiet, at: 19.9))
        XCTAssertTrue(reminder.hear(quiet, at: 20))
        XCTAssertFalse(reminder.hear(voice, at: 31))
        XCTAssertFalse(reminder.hear(quiet, at: 40.9))
        XCTAssertTrue(reminder.hear(quiet, at: 41))

        let (layers, outline, _) = island()
        layers.show(.handsFree, motion: true)
        layers.remind()
        let pulse = try XCTUnwrap(outline.animation(forKey: "remind") as? CAKeyframeAnimation)
        XCTAssertEqual(pulse.keyPath, "fillColor")
        layers.show(.transcribing, motion: true)
        XCTAssertNil(outline.animation(forKey: "remind"), "the pulse goes on after hands-free")
    }

    /// A screen without a notch has nothing to hide a closed outline (it showed as a black block, then vanished), so
    /// there the island closes into the top edge and opens out of it. A real notch keeps its height, 1 pt inside.
    @MainActor func testWithoutANotchTheIslandClosesIntoTheTopEdge() throws {
        let (layers, outline, _) = island(real: false)
        func assertClosedIntoTheEdge(_ step: String) throws {
            let box = try XCTUnwrap(outline.path).boundingBoxOfPath
            XCTAssertEqual(box.height, 0, step)
            XCTAssertEqual(box.maxY, 32, step)
        }
        try assertClosedIntoTheEdge("before it opens")
        layers.show(.listening, motion: true)
        let open = try XCTUnwrap(outline.animation(forKey: "morph") as? CASpringAnimation)
        XCTAssertEqual(try XCTUnwrap(open.fromValue.map { $0 as! CGPath }).boundingBoxOfPath.height, 0)
        layers.fold(motion: true) {}
        try assertClosedIntoTheEdge("folded")
        layers.reset(notch: CGRect(x: 226, y: 0, width: 188, height: 32), real: true)
        XCTAssertEqual(try XCTUnwrap(outline.path).boundingBoxOfPath.height, 31)
    }

    /// The island fades in and out on its own root layer, after the outline has closed. The panel's alpha used to
    /// fade instead: that runs in WindowServer, on another clock, and the word flickered on screen.
    @MainActor func testTheIslandFadesInItsOwnLayer() throws {
        let (layers, outline, _) = island()
        XCTAssertEqual(layers.root.opacity, 0)
        layers.show(.listening, motion: true)
        XCTAssertEqual(layers.root.opacity, 1)
        XCTAssertNotNil(layers.root.animation(forKey: "shown"))
        layers.fold(motion: true) {}
        XCTAssertEqual(layers.root.opacity, 0)
        let fadeOut = try XCTUnwrap(layers.root.animation(forKey: "shown"))
        let close = try XCTUnwrap(outline.animation(forKey: "morph"))
        XCTAssertEqual(fadeOut.beginTime, close.beginTime + close.duration, accuracy: 0.001, "fades before it has closed")
    }

    // MARK: - Helpers

    /// A closed island around a MacBook notch (188 x 32 pt) in a 640 pt panel: the layers, the outline, the content.
    @MainActor private func island(real: Bool = true) -> (IslandLayers, CAShapeLayer, CALayer) {
        let layers = IslandLayers()
        layers.root.frame = CGRect(x: 0, y: 0, width: 640, height: 32)
        layers.reset(notch: CGRect(x: 226, y: 0, width: 188, height: 32), real: real)
        return (layers, layers.root.sublayers![0] as! CAShapeLayer, layers.root.sublayers![1])
    }

    private struct Pixel { let r, g, b, a: UInt8 }

    private func render(_ layer: CALayer, scale: CGFloat) -> CGImage? {
        let w = Int(layer.bounds.width * scale), h = Int(layer.bounds.height * scale)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        return ctx.makeImage()
    }

    /// RGBA of every pixel in `rect`, given in points with y up (the image's first row is its top).
    private func pixels(_ image: CGImage, in rect: CGRect, scale: CGFloat) -> [Pixel] {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return [] }
        let row = image.bytesPerRow
        var out: [Pixel] = []
        for py in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            let y = image.height - 1 - py
            for px in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let i = y * row + px * 4
                out.append(Pixel(r: bytes[i], g: bytes[i + 1], b: bytes[i + 2], a: bytes[i + 3]))
            }
        }
        return out
    }

    private func writePNG(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path) as CFURL
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
