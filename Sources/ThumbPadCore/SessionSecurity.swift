import CryptoKit
import Foundation
import Security

public struct TrustedDevice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public let tokenHashHex: String
    public let createdAt: Date
    public var lastSeenAt: Date

    public init(id: String, name: String, tokenHashHex: String, createdAt: Date, lastSeenAt: Date) {
        self.id = id
        self.name = name
        self.tokenHashHex = tokenHashHex
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }
}

public struct PairingTicket: Sendable, Equatable {
    public let token: String
    public let expiresAt: Date

    public init(token: String, expiresAt: Date) {
        self.token = token
        self.expiresAt = expiresAt
    }
}

public enum PairingResult: Sendable, Equatable {
    case success(device: TrustedDevice, rawDeviceToken: String)
    case expiredOrInvalid
}

public final class PairingStore: @unchecked Sendable {
    private let lock = NSLock()
    private let storageURL: URL?
    private let pairingTTL: TimeInterval
    private var activeTicket: PairingTicket?
    private var devices: [String: TrustedDevice] = [:]

    public init(storageURL: URL?, pairingTTL: TimeInterval = 180) {
        self.storageURL = storageURL
        self.pairingTTL = pairingTTL
        loadFromDiskLocked()
    }

    public func currentPairingTicket(now: Date = Date()) -> PairingTicket? {
        lock.withLock {
            guard let ticket = activeTicket, ticket.expiresAt > now else {
                activeTicket = nil
                return nil
            }
            return ticket
        }
    }

    @discardableResult
    public func openPairingWindow(now: Date = Date()) -> PairingTicket {
        lock.withLock {
            let ticket = PairingTicket(
                token: Self.randomURLSafeToken(byteCount: 18),
                expiresAt: now.addingTimeInterval(pairingTTL)
            )
            activeTicket = ticket
            return ticket
        }
    }

    public func closePairingWindow() {
        lock.withLock {
            activeTicket = nil
        }
    }

    public func redeemPairingToken(_ token: String, deviceName: String, now: Date = Date()) -> PairingResult {
        lock.withLock {
            guard let ticket = activeTicket,
                  ticket.expiresAt > now,
                  Self.constantTimeEqual(ticket.token, token) else {
                if let ticket = activeTicket, ticket.expiresAt <= now {
                    activeTicket = nil
                }
                return .expiredOrInvalid
            }

            // One-time pairing token is consumed immediately on successful redemption.
            activeTicket = nil

            let issued = issueDeviceLocked(deviceName: deviceName, now: now)
            return .success(device: issued.device, rawDeviceToken: issued.rawDeviceToken)
        }
    }

    /// Issues a persistent trusted device credential after explicit Mac-side user approval (e.g. 4-digit Bonjour code match).
    public func issueApprovedDevice(deviceName: String, now: Date = Date()) -> (device: TrustedDevice, rawDeviceToken: String) {
        lock.withLock {
            issueDeviceLocked(deviceName: deviceName, now: now)
        }
    }

    private func issueDeviceLocked(deviceName: String, now: Date) -> (device: TrustedDevice, rawDeviceToken: String) {
        let deviceId = UUID().uuidString.lowercased()
        let rawToken = Self.randomURLSafeToken(byteCount: 32)
        let device = TrustedDevice(
            id: deviceId,
            name: deviceName,
            tokenHashHex: Self.sha256Hex(rawToken),
            createdAt: now,
            lastSeenAt: now
        )
        devices[deviceId] = device
        saveToDiskLocked()
        return (device, rawToken)
    }

    public func authenticate(deviceId: String, rawToken: String, deviceName: String?, now: Date = Date()) -> TrustedDevice? {
        lock.withLock {
            guard var device = devices[deviceId] else { return nil }
            let hash = Self.sha256Hex(rawToken)
            guard Self.constantTimeEqual(device.tokenHashHex, hash) else { return nil }
            device.lastSeenAt = now
            if let name = deviceName, !name.isEmpty {
                device.name = name
            }
            devices[deviceId] = device
            saveToDiskLocked()
            return device
        }
    }

    public func listDevices() -> [TrustedDevice] {
        lock.withLock {
            devices.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
        }
    }

    public func revokeDevice(id: String) {
        lock.withLock {
            devices.removeValue(forKey: id)
            saveToDiskLocked()
        }
    }

    public func revokeAllDevices() {
        lock.withLock {
            devices.removeAll()
            saveToDiskLocked()
        }
    }

    public static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func randomURLSafeToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with status \(status)")
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func loadFromDiskLocked() {
        guard let url = storageURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([TrustedDevice].self, from: data) else {
            return
        }
        devices = Dictionary(uniqueKeysWithValues: decoded.map { ($0.id, $0) })
    }

    private func saveToDiskLocked() {
        guard let url = storageURL else { return }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Array(devices.values)) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
