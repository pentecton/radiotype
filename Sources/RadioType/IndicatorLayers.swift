import AppKit

/// Smoothed linear peak to a 0...1 display level on a dB scale: −50 dBFS → 0, −10 dBFS → 1.
func displayLevel(_ peak: Float) -> Float {
    guard peak > 0 else { return 0 }
    return min(max((20 * log10(peak) + 50) / 40, 0), 1)
}

/// Heights of the five voice bars, 4...18 pt. `phase` (seconds × 9) makes neighbouring bars move differently.
func barHeights(level: Float, phase: Double) -> [CGFloat] {
    let l = level.isNaN ? 0 : CGFloat(min(max(level, 0), 1))
    return (0..<5).map { i in
        let wobble = 0.6 + 0.4 * sin(phase * (1 + 0.31 * Double(i)) + 1.9 * Double(i))
        return 4 + 14 * l * CGFloat(wobble)
    }
}

/// The status island's Core Animation layers: a black outline that grows out of the notch, a glyph and label in the
/// left wing, five voice bars in the right one. Nothing is drawn inside the notch. Coordinates are the panel's, y up.
/// Kept apart from the window so the look can be rendered offscreen and checked in tests.
@MainActor final class IslandLayers {
    let root = CALayer()

    private let shape = CAShapeLayer()
    private let content = CALayer()   // everything but the outline; fades in once the outline has started to open
    private let clip = CAShapeLayer()  // the content's mask: the outline's path, so nothing shows outside the black
    private let dot = CALayer()
    private let spinner = CAShapeLayer()
    private let warn = CALayer()
    private let mark = CATextLayer()
    private let label = CATextLayer()
    private let bars = (0..<5).map { _ in CALayer() }
    private let arrow = CALayer()          // the update reminder's glyph: the symbol arrow.down.circle.fill, green
    private let button = CALayer()         // the update reminder's white "Download" pill, in the right wing
    private let buttonText = CATextLayer()

    private var notch = CGRect.zero   // in root coordinates
    private var real = true
    private var wing = IslandMetrics.minWing
    private var isOpen = false

    private let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let buttonFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private let red = IslandLayers.darkVariant(.systemRed)
    private let blue = IslandLayers.darkVariant(.systemBlue)
    private let orange = IslandLayers.darkVariant(.systemOrange)
    private let green = IslandLayers.darkVariant(.systemGreen)
    private let grey = CGColor(gray: 1, alpha: 0.7)

    init() {
        shape.fillColor = .black

        dot.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        dot.cornerRadius = 4.5
        dot.backgroundColor = red
        dot.shadowColor = red
        dot.shadowOffset = .zero
        dot.shadowRadius = 3
        dot.shadowOpacity = 0.9

        spinner.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        spinner.path = CGPath(ellipseIn: spinner.bounds.insetBy(dx: 1, dy: 1), transform: nil)
        spinner.fillColor = nil
        spinner.lineWidth = 2
        spinner.lineCap = .round
        spinner.strokeEnd = 0.75

        warn.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        warn.cornerRadius = 6.5
        warn.backgroundColor = orange
        mark.frame = CGRect(x: 0, y: 0, width: 13, height: 13)
        mark.string = "!"
        mark.font = NSFont.systemFont(ofSize: 10, weight: .heavy)
        mark.fontSize = 10
        mark.foregroundColor = .black
        mark.alignmentMode = .center
        warn.addSublayer(mark)

        label.font = font
        label.fontSize = font.pointSize
        label.foregroundColor = .white
        label.alignmentMode = .left
        label.anchorPoint = CGPoint(x: 0, y: 0.5)   // its left edge moves with the glyph; see layout(labelWidth:)

        arrow.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)   // black arrow on a green circle, drawn at 2x
        let colours = NSImage.SymbolConfiguration(paletteColors: [.black, NSColor(cgColor: green) ?? .systemGreen])
        var pixels = CGRect(x: 0, y: 0, width: 26, height: 26)
        arrow.contents = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(colours)?.cgImage(forProposedRect: &pixels, context: nil, hints: nil)

        button.backgroundColor = .white
        button.cornerRadius = IslandLayers.buttonHeight / 2
        button.anchorPoint = CGPoint(x: 1, y: 0.5)   // its right edge stays where the bars end
        buttonText.font = buttonFont
        buttonText.fontSize = buttonFont.pointSize
        buttonText.foregroundColor = .black
        buttonText.alignmentMode = .center
        button.addSublayer(buttonText)

        for layer in [mark, label, buttonText] { layer.contentsScale = 2 }
        bars.forEach { $0.cornerRadius = 1.5 }

        [dot, spinner, warn, label].forEach(content.addSublayer)
        bars.forEach(content.addSublayer)
        [arrow, button].forEach(content.addSublayer)
        content.mask = clip
        root.addSublayer(shape)
        root.addSublayer(content)
    }

    /// Starts again, closed, around `notch` (root coordinates). `real` is false for the stand-in on a plain screen.
    func reset(notch: CGRect, real: Bool) {
        quietly {
            self.notch = notch
            self.real = real
            isOpen = false
            shape.frame = root.bounds
            content.frame = root.bounds
            clip.frame = content.bounds
            content.removeAllAnimations()
            setOutline(closedPath(), animation: nil)
            content.opacity = 0
            root.removeAnimation(forKey: "shown")
            root.opacity = 0
        }
    }

    /// Opens to `state`, or moves to it when already open. `motion` is false under Reduce Motion.
    func show(_ state: Indicator.State, motion: Bool) {
        guard state != .hidden else { return }
        let text = state.label(motion: motion)
        let trailing = state.trailing

        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let trailingWidth = trailing.isEmpty ? 0
            : ceil((trailing as NSString).size(withAttributes: [.font: buttonFont]).width) + 2 * IslandLayers.buttonPadding
        let opening = !isOpen
        stopMotion()
        fadeRoot(to: 1, duration: motion ? 0.12 : 0.2)

        quietly {
            let busy = state == .transcribing || state.isStarting || state == .blocked(.loadingModel)
            let fade = !opening && motion   // while it opens, the whole content fades in
            set(dot, hidden: !state.isRecording, fade: fade)
            dot.transform = CATransform3DIdentity
            set(spinner, hidden: !busy, fade: fade)
            spinner.strokeColor = state == .transcribing ? blue : grey
            set(warn, hidden: !state.isBlocked || busy, fade: fade)
            set(arrow, hidden: !state.isUpdate, fade: fade)
            bars.forEach {
                set($0, hidden: state.isBlocked || state.isStarting || state.isUpdate, fade: fade)
                $0.backgroundColor = state == .transcribing ? blue : red
            }
            label.isHidden = text.isEmpty   // or the last word shows beside the spinner of a double-tap
            if label.string as? String != text {
                if !opening && motion {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = 0.2
                    label.add(fade, forKey: "fade")
                }
                label.string = text
            }
            set(button, hidden: trailing.isEmpty, fade: fade)
            buttonText.string = trailing
        }

        wing = wingWidth(labelWidth: width, notchWidth: notch.width, trailingWidth: trailingWidth)
        layout(labelWidth: width, trailingWidth: trailingWidth, animated: !opening && motion)
        if state.isRecording { quietly { apply(level: motion ? 0 : 0.5, phase: 0) } }
        if state == .transcribing { quietly { setBars(motion ? [3, 3, 3, 3, 3] : [6, 6, 6, 6, 6]) } }
        morph(to: openPath(), spring: motion)

        if opening {
            isOpen = true
            let shown = content.presentation()?.opacity ?? 0   // above 0 when reopened mid-fold
            quietly { content.opacity = 1 }
            if motion {
                let fadeIn = CABasicAnimation(keyPath: "opacity")
                fadeIn.fromValue = shown
                fadeIn.toValue = 1
                fadeIn.beginTime = CACurrentMediaTime() + (shown > 0 ? 0 : 0.05)   // "Recording" shows almost at once
                fadeIn.duration = 0.12
                fadeIn.fillMode = .backwards
                content.add(fadeIn, forKey: "fade")
            }
        }
        startMotion(state, motion: motion)
    }

    /// Recording only: bar heights, and during a hold the dot's pulse (in hands-free it blinks instead). Call
    /// inside a CATransaction to set how quickly they follow.
    func apply(level: Float, phase: Double) {
        setBars(barHeights(level: level, phase: phase))
        guard dot.animation(forKey: "blink") == nil else { return }
        let s = 1 + 0.35 * CGFloat(level.isNaN ? 0 : min(max(level, 0), 1))
        dot.transform = CATransform3DMakeScale(s, s, 1)
    }

    /// Fades the content, draws the outline back into the notch, then fades the island out. Under Reduce Motion it
    /// only fades the island out; the next `reset` closes it. `completion` runs when that has finished.
    func fold(motion: Bool, completion: @escaping () -> Void) {
        isOpen = false
        let from = shape.presentation()?.path ?? shape.path
        let to = closedPath()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        guard motion else {
            fadeRoot(to: 0, duration: 0.2)
            return CATransaction.commit()
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = content.presentation()?.opacity ?? content.opacity
        fade.toValue = 0
        fade.duration = 0.08
        content.add(fade, forKey: "fade")
        content.opacity = 0

        // Ends at rest: on a screen without a notch the closed outline stays in view until the panel has faded.
        let close = CABasicAnimation(keyPath: "path")
        close.fromValue = from
        close.toValue = to
        close.beginTime = CACurrentMediaTime() + 0.05
        close.duration = 0.24
        close.fillMode = .backwards
        close.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        setOutline(to, animation: close)
        fadeRoot(to: 0, duration: 0.08, at: close.beginTime + close.duration)
        CATransaction.commit()
    }

    /// The island fades in and out on its own root layer, in the same render pass as the rest. The panel's alpha
    /// stays 1: an animated window alpha runs in WindowServer, on another clock, and made the word flicker for a
    /// moment on screen (never in a screen recording, which changes how WindowServer draws).
    private func fadeRoot(to opacity: Float, duration: TimeInterval, at begin: CFTimeInterval? = nil) {
        guard root.opacity != opacity else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = root.presentation()?.opacity ?? root.opacity
        fade.toValue = opacity
        fade.duration = duration
        if let begin {
            fade.beginTime = begin
            fade.fillMode = .backwards
        }
        quietly {
            root.opacity = opacity
            root.add(fade, forKey: "shown")
        }
    }

    /// The open island's rectangle in root coordinates, without the shoulders: what the update reminder's
    /// click target covers.
    var openRect: CGRect {
        CGRect(x: notch.minX - wing, y: notch.minY, width: 2 * wing + notch.width, height: notch.height)
    }

    func stopMotion() {
        spinner.removeAnimation(forKey: "spin")
        bars.forEach { $0.removeAnimation(forKey: "wave") }
        dot.removeAnimation(forKey: "blink")
        for layer in [shape, dot] + bars { layer.removeAnimation(forKey: "remind") }
    }

    /// Hands-free, after a long quiet (see `QuietReminder`): the black fills red for a moment, and the red dot and
    /// bars turn white on it. A change of colour, not a movement, so also under Reduce Motion.
    func remind() {
        func pulse(_ keyPath: String, from: CGColor, to: CGColor) -> CAKeyframeAnimation {
            let pulse = CAKeyframeAnimation(keyPath: keyPath)
            pulse.values = [from, to, to, from]
            pulse.keyTimes = [0, 0.2, 0.45, 1]
            pulse.duration = 0.8
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return pulse
        }
        shape.add(pulse("fillColor", from: .black, to: red), forKey: "remind")
        for layer in [dot] + bars { layer.add(pulse("backgroundColor", from: red, to: .white), forKey: "remind") }
    }

    // MARK: - Private

    private func closedPath() -> CGPath {
        // A real notch hides the closed outline: 1 pt inside its sides and bottom. A screen without a notch has
        // nothing to hide it, so there the island closes into the top edge of the screen: no height, nothing drawn.
        guard real else {
            return islandPath(width: notch.width, height: 0, radius: 0, shoulder: 0, centerX: notch.midX, top: notch.maxY)
        }
        return islandPath(width: notch.width - 2, height: notch.height - 1, radius: 8, shoulder: 0,
                          centerX: notch.midX, top: notch.maxY)
    }

    private func openPath() -> CGPath {
        islandPath(width: 2 * wing + notch.width, height: notch.height, radius: IslandMetrics.radius,
                   shoulder: IslandMetrics.shoulder, centerX: notch.midX, top: notch.maxY)
    }

    /// The one spring for everything that moves when the island opens or changes its width: the outline, its clip,
    /// and the glyph, word and bars. With the same curve from the same moment, the content keeps its distance from
    /// the outline's edges.
    private func spring(_ keyPath: String) -> CASpringAnimation {
        let animation = CASpringAnimation(perceptualDuration: 0.3, bounce: 0.15)
        animation.keyPath = keyPath
        animation.duration = animation.settlingDuration
        return animation
    }

    private func morph(to path: CGPath, spring: Bool) {
        let from = shape.presentation()?.path ?? shape.path
        guard spring, let from else { return quietly { setOutline(path, animation: nil) } }
        // Already at this outline or on its way to it (the microphone hears while the island opens): a new spring
        // from where it is now would start from rest, and the island would grow in two pushes.
        if shape.path == path { return }

        let animation = self.spring("path")
        animation.fromValue = from
        animation.toValue = path
        quietly { setOutline(path, animation: animation) }
    }

    /// The black outline and the clip of the content always get the same path and the same animation, so the word,
    /// glyph and bars never show outside the black while it opens, narrows or folds. Call with actions disabled.
    private func setOutline(_ path: CGPath, animation: CAAnimation?) {
        for layer in [shape, clip] {
            if let animation { layer.add(animation, forKey: "morph") } else { layer.removeAnimation(forKey: "morph") }
            layer.path = path
        }
    }

    /// Glyph and label from the left wing's outer edge; bars against the right wing's outer edge.
    private func layout(labelWidth: CGFloat, trailingWidth: CGFloat, animated: Bool) {
        let m = IslandMetrics.self
        let mid = notch.midY
        let glyphX = notch.minX - wing + m.wingInset + m.glyph / 2
        let textHeight = ceil(font.ascender - font.descender)
        let barsRight = notch.maxX + wing - m.wingInset

        quietly {
            for glyph in [dot, spinner, warn, arrow] { move(glyph, to: CGPoint(x: glyphX, y: mid), spring: animated) }
            // Resized at once (an animated size would stretch the text), then moved with the wing. The position is
            // the left edge, so the word keeps its distance from the glyph while both move.
            label.bounds = CGRect(x: 0, y: 0, width: labelWidth + 2, height: textHeight)
            move(label, to: CGPoint(x: glyphX + m.glyph / 2 + m.gap, y: mid), spring: animated)
            let textHeight = ceil(buttonFont.ascender - buttonFont.descender)
            button.bounds = CGRect(x: 0, y: 0, width: trailingWidth, height: IslandLayers.buttonHeight)
            buttonText.frame = CGRect(x: 0, y: (IslandLayers.buttonHeight - textHeight) / 2, width: trailingWidth,
                                      height: textHeight)
            move(button, to: CGPoint(x: barsRight, y: mid), spring: animated)
            for (i, bar) in bars.enumerated() {
                move(bar, to: CGPoint(x: barsRight - m.bars + 1.5 + CGFloat(i) * 5.5, y: mid), spring: animated)
            }
        }
    }

    /// Moves a glyph, the word or a bar with the outline's spring (see `spring`), from where it shows now.
    private func move(_ layer: CALayer, to point: CGPoint, spring animated: Bool) {
        let from = layer.presentation()?.position ?? layer.position
        layer.position = point
        guard animated, from != point else { return layer.removeAnimation(forKey: "move") }

        let animation = spring("position")
        animation.fromValue = from
        animation.toValue = point
        layer.add(animation, forKey: "move")
    }

    /// Shows or hides a glyph or a bar. With `fade`, one that newly shows fades in (the red dot and the bars when
    /// the microphone hears); what it replaces goes at once.
    private func set(_ layer: CALayer, hidden: Bool, fade: Bool) {
        guard layer.isHidden != hidden else { return }
        layer.isHidden = hidden
        layer.removeAnimation(forKey: "appear")
        guard !hidden, fade else { return }

        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0 as Float
        appear.toValue = 1 as Float
        appear.duration = 0.15
        layer.add(appear, forKey: "appear")
    }

    /// Hands-free: the red dot fades from 1 to 0.25 and back once a second, evenly, like the light of a video
    /// recorder (well under 3 flashes a second). It starts once the dot has faded in.
    private func blink() {
        quietly { dot.transform = CATransform3DIdentity }
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1 as Float
        blink.toValue = 0.25 as Float
        blink.duration = 0.5
        blink.autoreverses = true
        blink.repeatCount = .infinity
        blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        blink.beginTime = CACurrentMediaTime() + (dot.animation(forKey: "appear")?.duration ?? 0)
        dot.add(blink, forKey: "blink")
    }

    private func setBars(_ heights: [CGFloat]) {
        for (bar, h) in zip(bars, heights) { bar.bounds = CGRect(x: 0, y: 0, width: 3, height: h) }
    }

    /// The spinner always turns (slower under Reduce Motion); the transcribing wave and the hands-free blink run
    /// only with motion.
    private func startMotion(_ state: Indicator.State, motion: Bool) {
        if state == .handsFree, motion { blink() }
        if !spinner.isHidden {
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * CGFloat.pi   // clockwise, y up
            spin.duration = motion ? 0.8 : 2.4
            spin.repeatCount = .infinity
            spinner.add(spin, forKey: "spin")
        }
        guard state == .transcribing, motion else { return }

        let now = CACurrentMediaTime()
        for (i, bar) in bars.enumerated() {
            let wave = CABasicAnimation(keyPath: "bounds.size.height")
            wave.fromValue = 3
            wave.toValue = 9
            wave.duration = 0.5
            wave.beginTime = now + 0.1 * Double(i)
            wave.autoreverses = true
            wave.repeatCount = .infinity
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            bar.add(wave, forKey: "wave")
        }
    }

    private func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private static let buttonHeight: CGFloat = 20
    private static let buttonPadding: CGFloat = 9   // each side of the button's word

    /// The island is black whatever the appearance, so system colours use their dark variants.
    private static func darkVariant(_ color: NSColor) -> CGColor {
        var out = color.cgColor
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }
}
