import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import ThumbPadCore

/// Injects mouse, scroll, and media key events into macOS using CGEvent.
/// Uses Quartz global coordinates (primary top-left = (0,0), +Y downward) throughout.
final class CGEventInjector: @unchecked Sendable {
    private let lock = NSLock()
    private let eventSource: CGEventSource?
    private var lastLeftClickTime: TimeInterval = 0
    private var lastLeftClickPoint: CGPoint = .zero
    private var leftClickCount: Int64 = 0

    // Standard Apple HID auxiliary media/brightness key codes (IOKit/hidsystem/ev_keymap.h)
    private static let nxKeySoundUp: Int = 0
    private static let nxKeySoundDown: Int = 1
    private static let nxKeyBrightnessUp: Int = 2
    private static let nxKeyBrightnessDown: Int = 3
    private static let nxKeyMute: Int = 7
    private static let nxKeyPlay: Int = 16
    private static let nxKeyFast: Int = 19
    private static let nxKeyRewind: Int = 20

    init() {
        let source = CGEventSource(stateID: .hidSystemState)
        // CRITICAL: default is 0.25s, which stalls the physical trackpad/mouse after every injected move.
        source?.localEventsSuppressionInterval = 0.0
        self.eventSource = source
    }

    func isAccessibilityGranted() -> Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func liveCursorPosition() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    func activeDisplayGeometry() -> DisplayGeometry {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return DisplayGeometry(displays: [CGDisplayBounds(CGMainDisplayID())])
        }
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &displayIDs, &displayCount) == .success else {
            return DisplayGeometry(displays: [CGDisplayBounds(CGMainDisplayID())])
        }
        let rects = displayIDs.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
        return DisplayGeometry(displays: rects)
    }

    func execute(_ action: InputAction) {
        lock.withLock {
            switch action {
            case let .move(target, deltaX, deltaY, dragging):
                let type: CGEventType = dragging ? .leftMouseDragged : .mouseMoved
                guard let event = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: type,
                    mouseCursorPosition: target,
                    mouseButton: .left
                ) else { return }
                event.setIntegerValueField(.mouseEventDeltaX, value: Int64(deltaX))
                event.setIntegerValueField(.mouseEventDeltaY, value: Int64(deltaY))
                event.post(tap: .cghidEventTap)

            case let .leftDown(point):
                let now = ProcessInfo.processInfo.systemUptime
                let doubleClickInterval = NSEvent.doubleClickInterval
                let dist = hypot(point.x - lastLeftClickPoint.x, point.y - lastLeftClickPoint.y)
                if now - lastLeftClickTime <= doubleClickInterval && dist <= 5.0 {
                    leftClickCount = min(leftClickCount + 1, 3)
                } else {
                    leftClickCount = 1
                }
                lastLeftClickTime = now
                lastLeftClickPoint = point

                guard let event = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: .leftMouseDown,
                    mouseCursorPosition: point,
                    mouseButton: .left
                ) else { return }
                event.setIntegerValueField(.mouseEventClickState, value: leftClickCount)
                event.post(tap: .cghidEventTap)

            case let .leftUp(point):
                guard let event = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: .leftMouseUp,
                    mouseCursorPosition: point,
                    mouseButton: .left
                ) else { return }
                event.setIntegerValueField(.mouseEventClickState, value: max(leftClickCount, 1))
                event.post(tap: .cghidEventTap)

            case let .rightClick(point):
                guard let down = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: .rightMouseDown,
                    mouseCursorPosition: point,
                    mouseButton: .right
                ),
                let up = CGEvent(
                    mouseEventSource: eventSource,
                    mouseType: .rightMouseUp,
                    mouseCursorPosition: point,
                    mouseButton: .right
                ) else { return }
                down.setIntegerValueField(.mouseEventClickState, value: 1)
                up.setIntegerValueField(.mouseEventClickState, value: 1)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)

            case let .scroll(dx, dy):
                guard let event = CGEvent(
                    scrollWheelEvent2Source: eventSource,
                    units: .pixel,
                    wheelCount: 2,
                    wheel1: dy,
                    wheel2: dx,
                    wheel3: 0
                ) else { return }
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                event.post(tap: .cghidEventTap)

            case let .media(mediaAction):
                let keyCode: Int
                switch mediaAction {
                case .playPause: keyCode = Self.nxKeyPlay
                case .prevTrack: keyCode = Self.nxKeyRewind
                case .nextTrack: keyCode = Self.nxKeyFast
                case .volumeUp: keyCode = Self.nxKeySoundUp
                case .volumeDown: keyCode = Self.nxKeySoundDown
                case .mute: keyCode = Self.nxKeyMute
                case .brightnessUp: keyCode = Self.nxKeyBrightnessUp
                case .brightnessDown: keyCode = Self.nxKeyBrightnessDown
                }
                postAuxMediaKey(keyCode)

            case let .shortcut(keyCode, modifiers, _, _):
                postKeyboardShortcut(keyCode: keyCode, modifiers: modifiers)

            case .findCursor:
                break
            }
        }
    }

    private func postAuxMediaKey(_ keyCode: Int) {
        let downData1 = (keyCode << 16) | (0x0A << 8)
        let upData1 = (keyCode << 16) | (0x0B << 8)

        if let downEvent = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: 0x0A00),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: downData1,
            data2: -1
        )?.cgEvent {
            downEvent.post(tap: .cghidEventTap)
        }

        if let upEvent = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: 0x0B00),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: upData1,
            data2: -1
        )?.cgEvent {
            upEvent.post(tap: .cghidEventTap)
        }
    }

    private func postKeyboardShortcut(keyCode: UInt16, modifiers: [KeyModifier]) {
        var flags: CGEventFlags = []
        for mod in modifiers {
            switch mod {
            case .cmd: flags.insert(.maskCommand)
            case .ctrl: flags.insert(.maskControl)
            case .opt: flags.insert(.maskAlternate)
            case .shift: flags.insert(.maskShift)
            }
        }

        guard let keyDown = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
            return
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        usleep(8_000)
        keyUp.post(tap: .cghidEventTap)
    }
}
