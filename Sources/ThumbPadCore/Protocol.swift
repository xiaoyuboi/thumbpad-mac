import Foundation

public enum MouseButton: String, Codable, Sendable, Equatable {
    case left
    case right
}

public enum MediaAction: String, Codable, Sendable, Equatable {
    case playPause
    case prevTrack
    case nextTrack
    case volumeUp
    case volumeDown
    case mute
    case brightnessUp
    case brightnessDown
}

public enum KeyModifier: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case cmd
    case ctrl
    case opt
    case shift
}

/// Canonical macOS ANSI virtual key code lookup (Carbon/HIToolbox Events.h).
public enum ShortcutKeyMap {
    public static let table: [String: UInt16] = [
        // Letters
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05,
        "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C,
        "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F,
        "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "k": 0x28,
        "n": 0x2D, "m": 0x2E,
        // Digits
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
        "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D,
        // Punctuation
        "=": 0x18, "-": 0x1B, "]": 0x1E, "[": 0x21, "'": 0x27, ";": 0x29,
        "\\": 0x2A, ",": 0x2B, "/": 0x2C, ".": 0x2F, "`": 0x32,
        // Editing & Navigation
        "return": 0x24, "tab": 0x30, "space": 0x31, "delete": 0x33, "escape": 0x35,
        "forwarddelete": 0x75, "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        // Function keys
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
        "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F
    ]

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func keyCode(for rawKey: String) -> UInt16? {
        table[normalize(rawKey)]
    }
}

public enum ClientMessage: Sendable, Equatable {
    case pair(token: String, deviceName: String)
    case pairAsk(code: String, deviceName: String)
    case auth(deviceId: String, token: String, deviceName: String)
    case move(dx: Double, dy: Double)
    case click(button: MouseButton, dx: Double, dy: Double)
    case dragStart(dx: Double, dy: Double)
    case dragEnd(dx: Double, dy: Double)
    case scroll(dx: Double, dy: Double)
    case media(action: MediaAction)
    case shortcut(key: String, modifiers: [KeyModifier], label: String? = nil)
    case findCursor
    case ping(ts: Int64)
}

public enum ServerMessage: Sendable, Equatable {
    case pairPending(code: String)
    case paired(
        deviceId: String,
        deviceToken: String,
        hostName: String,
        naturalScroll: Bool,
        lanHost: String? = nil,
        tailscaleHost: String? = nil,
        port: UInt16? = nil,
        accessibilityGranted: Bool? = nil
    )
    case ready(
        deviceId: String,
        hostName: String,
        naturalScroll: Bool,
        dragging: Bool,
        lanHost: String? = nil,
        tailscaleHost: String? = nil,
        port: UInt16? = nil,
        accessibilityGranted: Bool? = nil
    )
    case state(dragging: Bool, naturalScroll: Bool, accessibilityGranted: Bool? = nil)
    case pong(ts: Int64, dragging: Bool)
    case error(code: String, message: String)
}

public enum ProtocolParseError: Error, Equatable, Sendable {
    case invalidUTF8
    case invalidJSON
    case missingType
    case unknownType(String)
    case invalidField(String)
}

public enum ProtocolCodec {
    public static let maxFrameBytes = 16 * 1024

    public static func decodeClientMessage(from data: Data) throws -> ClientMessage {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let dict = rawObject as? [String: Any] else {
            throw ProtocolParseError.invalidJSON
        }
        guard let type = dict["type"] as? String else {
            throw ProtocolParseError.missingType
        }

        switch type {
        case "pair":
            guard let token = dict["token"] as? String, !token.isEmpty else {
                throw ProtocolParseError.invalidField("token")
            }
            let deviceName = sanitizeDeviceName(dict["deviceName"] as? String)
            return .pair(token: token, deviceName: deviceName)

        case "pairAsk":
            guard let code = dict["code"] as? String,
                  code.count == 4,
                  code.allSatisfy(\.isNumber) else {
                throw ProtocolParseError.invalidField("code")
            }
            let deviceName = sanitizeDeviceName(dict["deviceName"] as? String)
            return .pairAsk(code: code, deviceName: deviceName)

        case "auth":
            guard let deviceId = dict["deviceId"] as? String, !deviceId.isEmpty else {
                throw ProtocolParseError.invalidField("deviceId")
            }
            guard let token = dict["token"] as? String, !token.isEmpty else {
                throw ProtocolParseError.invalidField("token")
            }
            let deviceName = sanitizeDeviceName(dict["deviceName"] as? String)
            return .auth(deviceId: deviceId, token: token, deviceName: deviceName)

        case "move":
            let dx = finiteDouble(dict["dx"]) ?? 0
            let dy = finiteDouble(dict["dy"]) ?? 0
            return .move(dx: clampDelta(dx), dy: clampDelta(dy))

        case "click":
            guard let rawButton = dict["button"] as? String,
                  let button = MouseButton(rawValue: rawButton) else {
                throw ProtocolParseError.invalidField("button")
            }
            let dx = clampDelta(finiteDouble(dict["dx"]) ?? 0)
            let dy = clampDelta(finiteDouble(dict["dy"]) ?? 0)
            return .click(button: button, dx: dx, dy: dy)

        case "dragStart":
            let dx = clampDelta(finiteDouble(dict["dx"]) ?? 0)
            let dy = clampDelta(finiteDouble(dict["dy"]) ?? 0)
            return .dragStart(dx: dx, dy: dy)

        case "dragEnd":
            let dx = clampDelta(finiteDouble(dict["dx"]) ?? 0)
            let dy = clampDelta(finiteDouble(dict["dy"]) ?? 0)
            return .dragEnd(dx: dx, dy: dy)

        case "scroll":
            let dx = clampScroll(finiteDouble(dict["dx"]) ?? 0)
            let dy = clampScroll(finiteDouble(dict["dy"]) ?? 0)
            return .scroll(dx: dx, dy: dy)

        case "media":
            guard let rawAction = dict["action"] as? String,
                  let action = MediaAction(rawValue: rawAction) else {
                throw ProtocolParseError.invalidField("action")
            }
            return .media(action: action)

        case "shortcut":
            guard let rawKey = dict["key"] as? String else {
                throw ProtocolParseError.invalidField("key")
            }
            let normalizedKey = ShortcutKeyMap.normalize(rawKey)
            guard ShortcutKeyMap.keyCode(for: normalizedKey) != nil else {
                throw ProtocolParseError.invalidField("key")
            }
            var modifiers: [KeyModifier] = []
            if let rawMods = dict["modifiers"] as? [String] {
                var seen: Set<KeyModifier> = []
                for rawMod in rawMods {
                    guard let mod = KeyModifier(rawValue: rawMod.lowercased()) else {
                        throw ProtocolParseError.invalidField("modifiers")
                    }
                    if seen.insert(mod).inserted {
                        modifiers.append(mod)
                    }
                }
            }
            let rawLabel = (dict["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (rawLabel?.isEmpty == false) ? String(rawLabel!.prefix(32)) : nil
            return .shortcut(key: normalizedKey, modifiers: modifiers, label: label)

        case "findCursor":
            return .findCursor

        case "ping":
            let ts: Int64
            if let num = dict["ts"] as? NSNumber {
                ts = num.int64Value
            } else {
                ts = 0
            }
            return .ping(ts: ts)

        default:
            throw ProtocolParseError.unknownType(type)
        }
    }

    public static func encodeServerMessage(_ message: ServerMessage) -> Data {
        var dict: [String: Any]
        switch message {
        case let .pairPending(code):
            dict = [
                "type": "pairPending",
                "code": code
            ]
        case let .paired(deviceId, deviceToken, hostName, naturalScroll, lanHost, tailscaleHost, port, accessibilityGranted):
            dict = [
                "type": "paired",
                "deviceId": deviceId,
                "deviceToken": deviceToken,
                "hostName": hostName,
                "naturalScroll": naturalScroll
            ]
            if let lanHost, !lanHost.isEmpty { dict["lanHost"] = lanHost }
            if let tailscaleHost, !tailscaleHost.isEmpty { dict["tailscaleHost"] = tailscaleHost }
            if let port, port > 0 { dict["port"] = Int(port) }
            if let accessibilityGranted { dict["accessibilityGranted"] = accessibilityGranted }
        case let .ready(deviceId, hostName, naturalScroll, dragging, lanHost, tailscaleHost, port, accessibilityGranted):
            dict = [
                "type": "ready",
                "deviceId": deviceId,
                "hostName": hostName,
                "naturalScroll": naturalScroll,
                "dragging": dragging
            ]
            if let lanHost, !lanHost.isEmpty { dict["lanHost"] = lanHost }
            if let tailscaleHost, !tailscaleHost.isEmpty { dict["tailscaleHost"] = tailscaleHost }
            if let port, port > 0 { dict["port"] = Int(port) }
            if let accessibilityGranted { dict["accessibilityGranted"] = accessibilityGranted }
        case let .state(dragging, naturalScroll, accessibilityGranted):
            dict = [
                "type": "state",
                "dragging": dragging,
                "naturalScroll": naturalScroll
            ]
            if let accessibilityGranted { dict["accessibilityGranted"] = accessibilityGranted }
        case let .pong(ts, dragging):
            dict = [
                "type": "pong",
                "ts": ts,
                "dragging": dragging
            ]
        case let .error(code, message):
            dict = [
                "type": "error",
                "code": code,
                "message": message
            ]
        }
        return (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{\"type\":\"error\",\"code\":\"encode\"}".utf8)
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let num = value as? NSNumber else { return nil }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }

    private static func clampDelta(_ value: Double) -> Double {
        min(max(value, -2000), 2000)
    }

    private static func clampScroll(_ value: Double) -> Double {
        min(max(value, -1200), 1200)
    }

    private static func sanitizeDeviceName(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "iPhone" }
        return String(trimmed.prefix(40))
    }
}
