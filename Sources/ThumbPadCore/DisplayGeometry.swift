import CoreGraphics
import Foundation

/// Pure Quartz-coordinate multi-display clamping and sub-pixel cursor accumulator.
/// Quartz global coordinates: primary display top-left is (0, 0), +Y points down,
/// secondary displays may have negative X or Y coordinates and non-aligned heights.
public struct DisplayGeometry: Sendable, Equatable {
    public let displays: [CGRect]

    public init(displays: [CGRect]) {
        self.displays = displays.filter { $0.width > 0 && $0.height > 0 }
    }

    /// Clamps `point` to the exact union of display rectangles (not their bounding box),
    /// projecting any point that lands in a dead void between displays onto the nearest valid pixel.
    public func clamp(_ point: CGPoint) -> CGPoint {
        guard !displays.isEmpty else { return point }

        if displays.contains(where: { Self.containsInclusive($0, point) }) {
            return point
        }

        var bestPoint = point
        var bestDistSq = Double.infinity

        for rect in displays {
            let candidate = Self.clamp(point, to: rect)
            let dx = Double(candidate.x - point.x)
            let dy = Double(candidate.y - point.y)
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestPoint = candidate
            }
        }
        return bestPoint
    }

    /// Moves from `origin` by `(dx, dy)` while clamping cleanly along actual display boundaries.
    /// Returns the clamped point and whether X or Y hit a hard boundary.
    public func move(from origin: CGPoint, dx: Double, dy: Double) -> (point: CGPoint, clampedX: Bool, clampedY: Bool) {
        let rawTarget = CGPoint(x: origin.x + dx, y: origin.y + dy)
        let clamped = clamp(rawTarget)
        let clampedX = abs(Double(clamped.x - rawTarget.x)) > 1e-6
        let clampedY = abs(Double(clamped.y - rawTarget.y)) > 1e-6
        return (clamped, clampedX, clampedY)
    }

    private static func containsInclusive(_ rect: CGRect, _ point: CGPoint) -> Bool {
        let maxX = max(rect.minX, rect.maxX - 1)
        let maxY = max(rect.minY, rect.maxY - 1)
        return point.x >= rect.minX && point.x <= maxX && point.y >= rect.minY && point.y <= maxY
    }

    private static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        // Quartz valid cursor coordinates stop at maxX - 1 / maxY - 1 to stay inside display bounds.
        let maxX = max(rect.minX, rect.maxX - 1)
        let maxY = max(rect.minY, rect.maxY - 1)
        return CGPoint(
            x: min(max(point.x, rect.minX), maxX),
            y: min(max(point.y, rect.minY), maxY)
        )
    }
}

public struct CursorMoveStep: Sendable, Equatable {
    public let target: CGPoint
    public let deltaX: Int32
    public let deltaY: Int32

    public init(target: CGPoint, deltaX: Int32, deltaY: Int32) {
        self.target = target
        self.deltaX = deltaX
        self.deltaY = deltaY
    }
}

/// Maintains fractional sub-pixel remainder across small movements and syncs cleanly
/// when the user physically moves the Mac's mouse or trackpad.
public struct SubpixelCursorTracker: Sendable {
    private var virtualPosition: CGPoint?
    private var remainderX: Double = 0
    private var remainderY: Double = 0

    public init() {}

    public mutating func reset() {
        virtualPosition = nil
        remainderX = 0
        remainderY = 0
    }

    /// Applies relative `(dx, dy)` in Quartz points against `livePosition` (read from macOS)
    /// and clamps against `geometry`. Drops remainder on any clamped axis so reversing responds immediately.
    public mutating func apply(
        dx: Double,
        dy: Double,
        livePosition: CGPoint,
        geometry: DisplayGeometry
    ) -> CursorMoveStep {
        // If user moved the physical mouse/trackpad (> 1.5pt drift), adopt live position cleanly.
        let base: CGPoint
        if let tracked = virtualPosition,
           hypot(Double(tracked.x - livePosition.x), Double(tracked.y - livePosition.y)) <= 1.5 {
            base = tracked
        } else {
            base = geometry.clamp(livePosition)
            remainderX = 0
            remainderY = 0
        }

        let totalX = dx + remainderX
        let totalY = dy + remainderY
        let stepX = totalX.rounded(.towardZero)
        let stepY = totalY.rounded(.towardZero)
        remainderX = totalX - stepX
        remainderY = totalY - stepY

        let result = geometry.move(from: base, dx: stepX, dy: stepY)
        if result.clampedX { remainderX = 0 }
        if result.clampedY { remainderY = 0 }

        let actualDX = Int32((result.point.x - base.x).rounded())
        let actualDY = Int32((result.point.y - base.y).rounded())
        virtualPosition = result.point

        return CursorMoveStep(target: result.point, deltaX: actualDX, deltaY: actualDY)
    }

    public mutating func syncPosition(_ point: CGPoint) {
        virtualPosition = point
        remainderX = 0
        remainderY = 0
    }
}
