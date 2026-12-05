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

    private var notch = CGRect.zero   // in root coordinates
    private var real = true
    private var wing = IslandMetrics.minWing
    private var isOpen = false

    private let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let red = IslandLayers.darkVariant(.systemRed)
    private let blue = IslandLayers.darkVariant(.systemBlue)
    private let orange = IslandLayers.darkVariant(.systemOrange)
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

        for layer in [mark, label] { layer.contentsScale = 2 }
        bars.forEach { $0.cornerRadius = 1.5 }

        [dot, spinner, warn, label].forEach(content.addSublayer)
        bars.forEach(content.addSublayer)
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
        }
    }

    /// Opens to `state`, or moves to it when already open. `motion` is false under Reduce Motion.
    func show(_ state: Indicator.State, motion: Bool) {
        guard state != .hidden else { return }
        let text = state.label

        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let opening = !isOpen
        stopMotion()

        quietly {
            let busy = state == .transcribing || state == .starting || state == .blocked(.loadingModel)
            dot.isHidden = !state.isRecording
            dot.transform = CATransform3DIdentity
            spinner.isHidden = !busy
            spinner.strokeColor = state == .transcribing ? blue : grey
            warn.isHidden = !state.isBlocked || busy
            bars.forEach {
                $0.isHidden = state.isBlocked || state == .starting
                $0.backgroundColor = state == .transcribing ? blue : red
            }
            if label.string as? String != text {
                if !opening && motion {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = 0.2
                    label.add(fade, forKey: "fade")
                }
                label.string = text
            }
        }

        wing = wingWidth(labelWidth: width, notchWidth: notch.width)
        layout(labelWidth: width, animated: !opening && motion)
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

    /// Listening only: bar heights and the dot's pulse. Call inside a CATransaction to set how quickly they follow.
    func apply(level: Float, phase: Double) {
        setBars(barHeights(level: level, phase: phase))
        let s = 1 + 0.35 * CGFloat(level.isNaN ? 0 : min(max(level, 0), 1))
        dot.transform = CATransform3DMakeScale(s, s, 1)
    }

    /// Fades the content, then draws the outline back into the notch. `completion` runs when that has finished.
    func fold(motion: Bool, completion: @escaping () -> Void) {
        isOpen = false
        let from = shape.presentation()?.path ?? shape.path
        let to = closedPath()
        guard motion else {
            quietly {
                content.removeAllAnimations()
                content.opacity = 0
                setOutline(to, animation: nil)
            }
            return completion()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = content.presentation()?.opacity ?? content.opacity
        fade.toValue = 0
        fade.duration = 0.08
        content.add(fade, forKey: "fade")
        content.opacity = 0

        let close = CABasicAnimation(keyPath: "path")
        close.fromValue = from
        close.toValue = to
        close.beginTime = CACurrentMediaTime() + 0.05
        close.duration = 0.2
        close.fillMode = .backwards
        close.timingFunction = CAMediaTimingFunction(name: .easeIn)
        setOutline(to, animation: close)
        CATransaction.commit()
    }

    func stopMotion() {
        spinner.removeAnimation(forKey: "spin")
        bars.forEach { $0.removeAnimation(forKey: "wave") }
    }

    // MARK: - Private

    private func closedPath() -> CGPath {
        // A real notch hides the closed outline: 1 pt inside its sides and bottom.
        let inset: CGFloat = real ? 1 : 0
        return islandPath(width: notch.width - 2 * inset, height: notch.height - inset, radius: real ? 8 : 10,
                          shoulder: 0, centerX: notch.midX, top: notch.maxY)
    }

    private func openPath() -> CGPath {
        islandPath(width: 2 * wing + notch.width, height: notch.height, radius: IslandMetrics.radius,
                   shoulder: IslandMetrics.shoulder, centerX: notch.midX, top: notch.maxY)
    }

    private func morph(to path: CGPath, spring: Bool) {
        let from = shape.presentation()?.path ?? shape.path
        guard spring, let from else { return quietly { setOutline(path, animation: nil) } }

        let animation = CASpringAnimation(perceptualDuration: 0.3, bounce: 0.15)
        animation.keyPath = "path"
        animation.fromValue = from
        animation.toValue = path
        animation.duration = animation.settlingDuration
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
    private func layout(labelWidth: CGFloat, animated: Bool) {
        let m = IslandMetrics.self
        let mid = notch.midY
        let glyphX = notch.minX - wing + m.wingInset + m.glyph / 2
        let textHeight = ceil(font.ascender - font.descender)
        let barsRight = notch.maxX + wing - m.wingInset

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.35)
        for glyph in [dot, spinner, warn] { glyph.position = CGPoint(x: glyphX, y: mid) }
        // Resized at once (an animated size would stretch the text), then moved with the wing.
        quietly { label.bounds = CGRect(x: 0, y: 0, width: labelWidth + 2, height: textHeight) }
        label.position = CGPoint(x: glyphX + m.glyph / 2 + m.gap + (labelWidth + 2) / 2, y: mid)
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(x: barsRight - m.bars + 1.5 + CGFloat(i) * 5.5, y: mid)
        }
        CATransaction.commit()
    }

    private func setBars(_ heights: [CGFloat]) {
        for (bar, h) in zip(bars, heights) { bar.bounds = CGRect(x: 0, y: 0, width: 3, height: h) }
    }

    /// The spinner always turns (slower under Reduce Motion); the transcribing wave runs only with motion.
    private func startMotion(_ state: Indicator.State, motion: Bool) {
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

    /// The island is black whatever the appearance, so system colours use their dark variants.
    private static func darkVariant(_ color: NSColor) -> CGColor {
        var out = color.cgColor
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }
}
