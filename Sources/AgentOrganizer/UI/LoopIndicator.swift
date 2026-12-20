import AppKit
import SwiftUI

/// A looping "working" indicator animated by Core Animation in the render
/// server. A SwiftUI `repeatForever` animation re-renders the hosting view
/// every display frame, and each frame re-lays out the window, rebuilds its
/// tracking areas and hit-tests the whole view tree (~45% CPU at 120 Hz while
/// one agent was working). Here the app does no per-frame work at all.
struct LoopIndicator: NSViewRepresentable {
    let kind: LoopLayerView.Kind
    let color: Color
    var animated = true

    func makeNSView(context: Context) -> LoopLayerView { LoopLayerView(kind: kind) }

    func updateNSView(_ view: LoopLayerView, context: Context) {
        view.color = NSColor(color)
        view.animated = animated
    }
}

final class LoopLayerView: NSView {
    enum Kind {
        /// 70% arc rotating clockwise, 1.2 s per turn.
        case spinner
        /// Segment 30% of the width sliding back and forth, 1.1 s each way.
        case slider
    }

    private let kind: Kind
    private let shape = CAShapeLayer()

    var color: NSColor = .systemTeal {
        didSet { if color != oldValue { applyColor() } }
    }

    var animated = true {
        didSet { if animated != oldValue { needsLayout = true } }
    }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(shape)
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Decoration only: clicks belong to the tab or row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    // Re-adds the loop after the view is re-parented (tab switch, split view).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        shape.removeAllAnimations()
        let b = bounds
        // First layout pass can be zero-sized; no geometry until there's room.
        guard b.width > 0, b.height > 0 else { return }
        let anim: CABasicAnimation
        switch kind {
        case .spinner:
            shape.frame = b
            shape.path = CGPath(ellipseIn: b.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            shape.fillColor = nil
            shape.lineWidth = 1.5
            shape.lineCap = .round
            shape.strokeEnd = 0.7
            anim = CABasicAnimation(keyPath: "transform.rotation.z")
            anim.fromValue = 0
            anim.toValue = -2 * Double.pi // negative = clockwise in unflipped layers
            anim.duration = 1.2
            anim.timingFunction = CAMediaTimingFunction(name: .linear)
        case .slider:
            let w = b.width * 0.3
            // CoreGraphics asserts (crashes) if 2 * corner > width, e.g. a very narrow tab.
            let r = min(w, b.height) / 2
            shape.frame = CGRect(x: 0, y: 0, width: w, height: b.height)
            shape.path = CGPath(roundedRect: shape.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
            shape.position = CGPoint(x: w / 2, y: b.midY)
            anim = CABasicAnimation(keyPath: "position.x")
            anim.fromValue = w / 2
            anim.toValue = b.width - w / 2
            anim.duration = 1.1
            anim.autoreverses = true
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        }
        guard animated, window != nil else { return }
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        shape.add(anim, forKey: "loop")
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch kind {
            case .spinner: shape.strokeColor = color.cgColor
            case .slider: shape.fillColor = color.cgColor
            }
        }
        CATransaction.commit()
    }
}
