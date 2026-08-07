import AppKit
import Foundation

/// The custom view installed into `statusItem.button` — not a regenerated
/// `NSImage` per frame. Draws the vessel via clip-and-fill: build the
/// bezier path, clip to it (respecting its winding rule), fill the wave
/// region beneath the waterline, draw the meniscus, then stroke the vessel
/// outline on top, then the "xN" multiplier text to the right.
///
/// Battery discipline: animates at 20 fps only while the level is settling
/// toward a new target or the popover is open; otherwise a static render —
/// still water is the correct resting state.
@MainActor
final class WaterlineIconView: NSView {
    private(set) var fraction: CGFloat = 0
    private(set) var tier: Int = -1
    private(set) var multiplierText: String = ""

    var meniscusEnabled: Bool = WaveTuning.meniscus { didSet { needsDisplay = true } }
    var showsMultiplier: Bool = WaveTuning.showsMultiplier { didSet { needsDisplay = true } }

    private var animationTimer: Timer?
    private var phaseStart = Date()
    private var settling = false
    private var popoverOpen = false
    private var settleWorkItem: DispatchWorkItem?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        fatalError("WaterlineIconView does not support NSCoder")
    }

    /// Updates the displayed level. When something actually changed, runs a
    /// brief wave flourish so the change is visible, then settles back to a
    /// static render.
    func update(fraction newFraction: CGFloat, tier newTier: Int, multiplierText newText: String, animate: Bool = true) {
        let changed = abs(newFraction - fraction) > 0.0005 || newTier != tier || newText != multiplierText
        fraction = max(0, min(1, newFraction))
        tier = newTier
        multiplierText = newText
        needsDisplay = true
        if changed && animate {
            triggerSettleAnimation()
        }
    }

    func popoverWillOpen() {
        popoverOpen = true
        startAnimating()
    }

    func popoverDidClose() {
        popoverOpen = false
        stopAnimatingIfIdle()
    }

    /// Call on `NSWorkspace.willSleepNotification` or when the status bar
    /// is occluded — no point animating what nobody can see.
    func suspendAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    func resumeAnimationIfNeeded() {
        if settling || popoverOpen { startAnimating() }
    }

    private func triggerSettleAnimation() {
        settling = true
        startAnimating()
        settleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.settling = false
            self?.stopAnimatingIfIdle()
        }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func startAnimating() {
        guard animationTimer == nil else { return }
        phaseStart = Date()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            // Scheduled on RunLoop.main below, so this always runs on the
            // main thread — safe to assume main-actor isolation here.
            MainActor.assumeIsolated {
                self?.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stopAnimatingIfIdle() {
        guard !settling, !popoverOpen else { return }
        animationTimer?.invalidate()
        animationTimer = nil
        needsDisplay = true // freeze on one final static frame
    }

    /// Let clicks fall through to the status item button underneath —
    /// this view is display-only.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }

        let inset = (WaveTuning.boxPoints - WaveTuning.glyphPoints) / 2
        let glyphSize = NSSize(width: WaveTuning.glyphPoints, height: WaveTuning.glyphPoints)
        let concreteShape = shapeForTier(tier)
        let vessel = VesselPath.build(shape: concreteShape, size: glyphSize)
        vessel.path.windingRule = vessel.rule

        let t: TimeInterval = animationTimer != nil ? Date().timeIntervalSince(phaseStart) : 0
        let topColor = WaveTuning.waterTop
        let botColor = WaveTuning.waterBot

        context.saveGraphicsState()
        let translate = NSAffineTransform()
        translate.translateX(by: inset, yBy: inset)
        translate.concat()

        context.saveGraphicsState()
        vessel.path.addClip() // uses vessel.path.windingRule — both fill and clip honor the jug's even-odd rule

        let span = vessel.bottom - vessel.top
        let level = vessel.bottom - span * fraction

        // Span the wave polygon across the full glyph width, not
        // vessel.left/right (the vessel's narrowest point — its base for
        // the glass, which tapers wider toward the rim). The vessel clip
        // above already trims this to the true outline; anchoring to the
        // base width instead left the wider top portion of the glass
        // unfilled even at fraction == 1.
        let fillLeft: CGFloat = 0
        let fillRight = glyphSize.width

        let steps = 20
        let wavePath = NSBezierPath()
        wavePath.move(to: NSPoint(x: fillLeft, y: vessel.bottom + 4))
        let meniscusPath = meniscusEnabled ? NSBezierPath() : nil
        for i in 0...steps {
            let xNorm = CGFloat(i) / CGFloat(steps)
            let x = fillLeft + (fillRight - fillLeft) * xNorm
            let y = level + surfaceOffset(xNorm: xNorm, t: t, unit: WaveTuning.unitPerPoint)
            wavePath.line(to: NSPoint(x: x, y: y))
            if let meniscusPath {
                if i == 0 { meniscusPath.move(to: NSPoint(x: x, y: y)) } else { meniscusPath.line(to: NSPoint(x: x, y: y)) }
            }
        }
        wavePath.line(to: NSPoint(x: fillRight, y: vessel.bottom + 4))
        wavePath.close()

        NSGradient(starting: topColor, ending: botColor)?.draw(in: wavePath, angle: -90)

        if let meniscusPath {
            NSColor.white.withAlphaComponent(0.45).setStroke()
            meniscusPath.lineWidth = 0.6
            meniscusPath.stroke()
        }

        context.restoreGraphicsState() // drop the vessel clip, keep the translate

        NSColor.white.setStroke()
        vessel.path.lineWidth = 1.1
        vessel.path.stroke()

        context.restoreGraphicsState() // drop the translate

        if showsMultiplier, !multiplierText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: WaveTuning.numberSize, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]
            let size = (multiplierText as NSString).size(withAttributes: attrs)
            let origin = NSPoint(
                x: WaveTuning.boxPoints + WaveTuning.gapPoints,
                y: (WaveTuning.boxPoints - size.height) / 2
            )
            (multiplierText as NSString).draw(at: origin, withAttributes: attrs)
        }
    }
}
