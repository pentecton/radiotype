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

    /// Recording and transcribing show no word: the dot and bars, or the spinner and wave, say it. Hands-free keeps
    /// its word, so the user knows that the next key press stops it. A microphone that starts shows no word either,
    /// as it usually hears within a tenth of a second; only a slow one (after `slowStartDelay`) says why the wait.
    func testOnlyRecordingAndTranscribingAreWithoutAWord() {
        XCTAssertEqual(Indicator.State.starting.label, "")
        XCTAssertEqual(Indicator.slowStartDelay, 1)
        XCTAssertEqual(Indicator.State.listening.label, "")
        XCTAssertEqual(Indicator.State.transcribing.label, "")
        XCTAssertEqual(Indicator.State.handsFree.label, "Hands-free")
        XCTAssertEqual(Indicator.State.startingSlowly.label, "Starting microphone")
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

    // MARK: - Helpers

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
