import CoreGraphics
import Foundation

public enum InputAction: Sendable, Equatable {
    case move(target: CGPoint, deltaX: Int32, deltaY: Int32, dragging: Bool)
    case leftDown(at: CGPoint)
    case leftUp(at: CGPoint)
    case rightClick(at: CGPoint)
    case scroll(dx: Int32, dy: Int32)
    case media(MediaAction)
    case shortcut(keyCode: UInt16, modifiers: [KeyModifier], displayKey: String, label: String?)
    case findCursor
}

public struct WatchdogResult: Sendable, Equatable {
    public let actions: [InputAction]
    public let shouldDisconnect: Bool
    public let releasedByWatchdog: Bool

    public init(actions: [InputAction], shouldDisconnect: Bool, releasedByWatchdog: Bool) {
        self.actions = actions
        self.shouldDisconnect = shouldDisconnect
        self.releasedByWatchdog = releasedByWatchdog
    }
}

public enum ConnectionAttachResult: Sendable, Equatable {
    case attached(supersededConnectionId: UUID?, releaseActions: [InputAction])
    case rejectedOccupied(activeDeviceName: String)
}

/// Authoritative server-side input & watchdog state machine.
/// Guarantees mouse buttons never stay stuck on disconnect, lock, sleep, or heartbeat timeout.
public final class InputSessionStateMachine: @unchecked Sendable {
    public static let dragWatchdogTimeout: TimeInterval = 0.35
    public static let idleDisconnectTimeout: TimeInterval = 5.0

    public private(set) var activeConnectionId: UUID?
    public private(set) var activeDeviceId: String?
    public private(set) var activeDeviceName: String?
    public private(set) var isDragging: Bool = false
    public private(set) var lastHeartbeatAt: Date = .distantPast
    public var naturalScroll: Bool = true

    private var tracker = SubpixelCursorTracker()
    private var lastInjectedPoint: CGPoint = .zero

    public init(naturalScroll: Bool = true) {
        self.naturalScroll = naturalScroll
    }

    public func attach(
        connectionId: UUID,
        deviceId: String,
        deviceName: String,
        liveCursor: CGPoint,
        now: Date = Date()
    ) -> ConnectionAttachResult {
        if let existingConn = activeConnectionId, let existingDevice = activeDeviceId {
            if existingDevice != deviceId {
                return .rejectedOccupied(activeDeviceName: activeDeviceName ?? "其他设备")
            }
            // Same trusted device reconnecting (e.g., Safari woke from sleep): cleanly supersede stale socket.
            var releaseActions: [InputAction] = []
            if isDragging {
                isDragging = false
                releaseActions.append(.leftUp(at: lastInjectedPoint))
            }
            activeConnectionId = connectionId
            activeDeviceName = deviceName
            lastHeartbeatAt = now
            lastInjectedPoint = liveCursor
            tracker.reset()
            return .attached(supersededConnectionId: existingConn, releaseActions: releaseActions)
        }

        activeConnectionId = connectionId
        activeDeviceId = deviceId
        activeDeviceName = deviceName
        isDragging = false
        lastHeartbeatAt = now
        lastInjectedPoint = liveCursor
        tracker.reset()
        return .attached(supersededConnectionId: nil, releaseActions: [])
    }

    public func detach(connectionId: UUID) -> [InputAction] {
        guard activeConnectionId == connectionId else { return [] }
        return forceResetAllState()
    }

    /// Called on system sleep, screen lock, app quit, or manual disconnect from Mac menu bar.
    public func forceResetAllState() -> [InputAction] {
        var actions: [InputAction] = []
        if isDragging {
            isDragging = false
            actions.append(.leftUp(at: lastInjectedPoint))
        }
        activeConnectionId = nil
        activeDeviceId = nil
        activeDeviceName = nil
        tracker.reset()
        return actions
    }

    public func handle(
        connectionId: UUID,
        message: ClientMessage,
        liveCursor: CGPoint,
        geometry: DisplayGeometry,
        now: Date = Date()
    ) -> [InputAction] {
        guard activeConnectionId == connectionId else { return [] }
        lastHeartbeatAt = now

        switch message {
        case .pair, .pairAsk, .auth:
            return []

        case .ping:
            return []

        case let .move(dx, dy):
            guard dx != 0 || dy != 0 else { return [] }
            let step = tracker.apply(dx: dx, dy: dy, livePosition: liveCursor, geometry: geometry)
            lastInjectedPoint = step.target
            if step.deltaX == 0 && step.deltaY == 0 {
                return []
            }
            return [.move(target: step.target, deltaX: step.deltaX, deltaY: step.deltaY, dragging: isDragging)]

        case let .click(button, dx, dy):
            var actions: [InputAction] = []
            let point = flushMoveIfNeeded(dx: dx, dy: dy, liveCursor: liveCursor, geometry: geometry, into: &actions)
            switch button {
            case .left:
                if isDragging {
                    // Clicking left while drag-locked cleanly releases drag instead of double-down.
                    isDragging = false
                    actions.append(.leftUp(at: point))
                } else {
                    actions.append(.leftDown(at: point))
                    actions.append(.leftUp(at: point))
                }
            case .right:
                if isDragging {
                    isDragging = false
                    actions.append(.leftUp(at: point))
                }
                actions.append(.rightClick(at: point))
            }
            return actions

        case let .dragStart(dx, dy):
            var actions: [InputAction] = []
            let point = flushMoveIfNeeded(dx: dx, dy: dy, liveCursor: liveCursor, geometry: geometry, into: &actions)
            if !isDragging {
                isDragging = true
                actions.append(.leftDown(at: point))
            }
            return actions

        case let .dragEnd(dx, dy):
            var actions: [InputAction] = []
            let point = flushMoveIfNeeded(dx: dx, dy: dy, liveCursor: liveCursor, geometry: geometry, into: &actions)
            if isDragging {
                isDragging = false
                actions.append(.leftUp(at: point))
            }
            return actions

        case let .scroll(dx, dy):
            var actions: [InputAction] = []
            if isDragging {
                // Never scroll while holding left button down.
                isDragging = false
                actions.append(.leftUp(at: lastInjectedPoint))
            }
            let sign: Double = naturalScroll ? 1.0 : -1.0
            let pixelY = Int32((dy * sign).rounded())
            let pixelX = Int32((dx * sign).rounded())
            if pixelX != 0 || pixelY != 0 {
                actions.append(.scroll(dx: pixelX, dy: pixelY))
            }
            return actions

        case let .media(action):
            return [.media(action)]

        case let .shortcut(key, modifiers, label):
            guard let keyCode = ShortcutKeyMap.keyCode(for: key) else { return [] }
            return [.shortcut(keyCode: keyCode, modifiers: modifiers, displayKey: key, label: label)]

        case .findCursor:
            return [.findCursor]
        }
    }

    public func evaluateWatchdog(now: Date = Date()) -> WatchdogResult {
        guard activeConnectionId != nil else {
            return WatchdogResult(actions: [], shouldDisconnect: false, releasedByWatchdog: false)
        }
        let elapsed = now.timeIntervalSince(lastHeartbeatAt)
        var actions: [InputAction] = []
        var released = false

        if isDragging && elapsed >= Self.dragWatchdogTimeout {
            isDragging = false
            actions.append(.leftUp(at: lastInjectedPoint))
            released = true
        }

        if elapsed >= Self.idleDisconnectTimeout {
            if isDragging {
                isDragging = false
                actions.append(.leftUp(at: lastInjectedPoint))
                released = true
            }
            activeConnectionId = nil
            activeDeviceId = nil
            activeDeviceName = nil
            tracker.reset()
            return WatchdogResult(actions: actions, shouldDisconnect: true, releasedByWatchdog: released)
        }

        return WatchdogResult(actions: actions, shouldDisconnect: false, releasedByWatchdog: released)
    }

    private func flushMoveIfNeeded(
        dx: Double,
        dy: Double,
        liveCursor: CGPoint,
        geometry: DisplayGeometry,
        into actions: inout [InputAction]
    ) -> CGPoint {
        if dx != 0 || dy != 0 {
            let step = tracker.apply(dx: dx, dy: dy, livePosition: liveCursor, geometry: geometry)
            lastInjectedPoint = step.target
            if step.deltaX != 0 || step.deltaY != 0 {
                actions.append(.move(target: step.target, deltaX: step.deltaX, deltaY: step.deltaY, dragging: isDragging))
            }
            return step.target
        } else {
            let clamped = geometry.clamp(liveCursor)
            lastInjectedPoint = clamped
            tracker.syncPosition(clamped)
            return clamped
        }
    }
}
