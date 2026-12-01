import AppKit

/// Non-blocking custom slider: thin rounded track filled up to a round white knob.
/// Supports mouse dragging, keyboard arrows/Home/End, and VoiceOver increment/decrement.
@MainActor
final class LogoSlider: NSView {
    /// Normalized value in `0...1`.
    var value = 1.0 { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { needsDisplay = true } }
    var onChange: ((Double) -> Void)?
    var onTrackingEnded: (() -> Void)?
    private(set) var isTracking = false

    static let knobDiameter: CGFloat = 22
    private let trackHeight: CGFloat = 4

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        switch event.specialKey {
        case .leftArrow, .downArrow: _ = step(by: -0.05)
        case .rightArrow, .upArrow: _ = step(by: 0.05)
        case .home: setValueFromUser(0)
        case .end: setValueFromUser(1)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isEnabled ? 1.0 : 0.45
        let radius = Self.knobDiameter / 2
        let track = NSRect(
            x: radius,
            y: bounds.midY - trackHeight / 2,
            width: max(0, bounds.width - Self.knobDiameter),
            height: trackHeight
        )
        let knobX = track.minX + CGFloat(value) * track.width

        NSColor.labelColor.withAlphaComponent(0.12 * alpha).setFill()
        NSBezierPath(roundedRect: track, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()

        var filled = track
        filled.size.width = knobX - track.minX
        NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: filled, xRadius: trackHeight / 2, yRadius: trackHeight / 2).fill()

        let knob = NSRect(
            x: knobX - radius,
            y: bounds.midY - radius,
            width: Self.knobDiameter,
            height: Self.knobDiameter
        ).insetBy(dx: 1, dy: 1)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3 * alpha)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.set()
        NSColor.white.withAlphaComponent(alpha).setFill()
        NSBezierPath(ovalIn: knob).fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(0.06 * alpha).setStroke()
        NSBezierPath(ovalIn: knob.insetBy(dx: 0.25, dy: 0.25)).stroke()

        if window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let focus = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            focus.lineWidth = 2
            focus.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        isTracking = true
        track(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isTracking else { return }
        track(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard isTracking else { return }
        isTracking = false
        onTrackingEnded?()
    }

    private func track(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let usable = max(1, bounds.width - Self.knobDiameter)
        setValueFromUser(Double((x - Self.knobDiameter / 2) / usable))
    }

    private func setValueFromUser(_ newValue: Double) {
        let clamped = min(max(newValue, 0), 1)
        guard clamped != value else { return }
        value = clamped
        onChange?(clamped)
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityValue() -> Any? { NSNumber(value: value) }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformIncrement() -> Bool { step(by: 0.1) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -0.1) }

    private func step(by delta: Double) -> Bool {
        guard isEnabled else { return false }
        setValueFromUser(value + delta)
        return true
    }
}
