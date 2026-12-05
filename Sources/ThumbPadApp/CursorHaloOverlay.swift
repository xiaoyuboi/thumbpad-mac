import AppKit
import CoreGraphics
import QuartzCore

/// On-demand click-through pulsing halo around the Mac cursor (no Screen Recording permission needed).
@MainActor
final class CursorHaloOverlay {
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private let size: CGFloat = 148

    func flash(atQuartzPoint quartzPoint: CGPoint) {
        let appKitPoint = quartzToAppKit(quartzPoint)
        let frame = NSRect(
            x: appKitPoint.x - size / 2,
            y: appKitPoint.y - size / 2,
            width: size,
            height: size
        )

        let panel = ensurePanel()
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        if let haloView = panel.contentView as? HaloPulseView {
            haloView.triggerPulse()
        }

        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = HaloPulseView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        self.panel = panel
        return panel
    }

    /// Converts Quartz global point (primary top-left origin, +Y down) to AppKit screen point (primary bottom-left origin, +Y up).
    private func quartzToAppKit(_ point: CGPoint) -> CGPoint {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}

private final class HaloPulseView: NSView {
    private let outerRing = CAShapeLayer()
    private let innerRing = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        outerRing.fillColor = NSColor.clear.cgColor
        outerRing.strokeColor = NSColor.systemCyan.withAlphaComponent(0.95).cgColor
        outerRing.lineWidth = 4.5
        outerRing.shadowColor = NSColor.systemCyan.cgColor
        outerRing.shadowOpacity = 0.85
        outerRing.shadowRadius = 10
        outerRing.shadowOffset = .zero

        innerRing.fillColor = NSColor.systemCyan.withAlphaComponent(0.18).cgColor
        innerRing.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        innerRing.lineWidth = 2.0

        layer?.addSublayer(outerRing)
        layer?.addSublayer(innerRing)
        updatePaths()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updatePaths()
    }

    private func updatePaths() {
        outerRing.frame = bounds
        innerRing.frame = bounds
        outerRing.path = CGPath(ellipseIn: bounds.insetBy(dx: 14, dy: 14), transform: nil)
        innerRing.path = CGPath(ellipseIn: bounds.insetBy(dx: 46, dy: 46), transform: nil)
    }

    func triggerPulse() {
        outerRing.removeAllAnimations()
        innerRing.removeAllAnimations()

        let scaleOuter = CABasicAnimation(keyPath: "transform.scale")
        scaleOuter.fromValue = 1.15
        scaleOuter.toValue = 0.35
        scaleOuter.duration = 0.78
        scaleOuter.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let opacityOuter = CAKeyframeAnimation(keyPath: "opacity")
        opacityOuter.values = [0.0, 1.0, 0.9, 0.0]
        opacityOuter.keyTimes = [0.0, 0.12, 0.72, 1.0]
        opacityOuter.duration = 0.82

        let groupOuter = CAAnimationGroup()
        groupOuter.animations = [scaleOuter, opacityOuter]
        groupOuter.duration = 0.82
        groupOuter.fillMode = .forwards
        groupOuter.isRemovedOnCompletion = false
        outerRing.add(groupOuter, forKey: "pulse")

        let scaleInner = CABasicAnimation(keyPath: "transform.scale")
        scaleInner.fromValue = 0.65
        scaleInner.toValue = 1.25
        scaleInner.duration = 0.6
        scaleInner.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let opacityInner = CAKeyframeAnimation(keyPath: "opacity")
        opacityInner.values = [0.0, 1.0, 0.0]
        opacityInner.keyTimes = [0.0, 0.2, 1.0]
        opacityInner.duration = 0.75

        let groupInner = CAAnimationGroup()
        groupInner.animations = [scaleInner, opacityInner]
        groupInner.duration = 0.75
        groupInner.fillMode = .forwards
        groupInner.isRemovedOnCompletion = false
        innerRing.add(groupInner, forKey: "pulse")
    }
}
