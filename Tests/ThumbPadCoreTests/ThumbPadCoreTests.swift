import CoreGraphics
import Foundation
import Testing
@testable import ThumbPadCore

@Suite("DisplayGeometry & Subpixel Tracking")
struct DisplayGeometryTests {
    @Test("Clamps to exact union of offset dual monitors, avoiding dead void")
    func multiMonitorVoidClamping() {
        // Primary 1440x900 at (0,0); secondary 1920x1080 positioned to the left & shifted up (-1920, -180)
        // Dead void exists at x in [0, 1439], y in [-180, -1]
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
        let geom = DisplayGeometry(displays: [primary, secondary])

        // Valid point in secondary negative coordinates stays unchanged
        let negPoint = CGPoint(x: -500, y: -100)
        #expect(geom.clamp(negPoint) == negPoint)

        // Point inside dead void (100, -50) must project to nearest real edge: (100, 0) on primary (dist 50)
        // rather than (-1, -50) on secondary (dist 101)
        let projected = geom.clamp(CGPoint(x: 100, y: -50))
        #expect(projected == CGPoint(x: 100, y: 0))

        // Point near secondary edge inside dead void (10, -120) projects to (-1, -120) (dist 11 < 120)
        let projectedLeft = geom.clamp(CGPoint(x: 10, y: -120))
        #expect(projectedLeft == CGPoint(x: -1, y: -120))
    }

    @Test("Sub-pixel accumulation preserves micro-moves and resets clamped axis on wall hit")
    func subpixelAndWallReset() {
        let geom = DisplayGeometry(displays: [CGRect(x: 0, y: 0, width: 100, height: 100)])
        var tracker = SubpixelCursorTracker()

        // Three 0.4pt steps should accumulate: 0.4 -> 0, 0.8 -> 0, 1.2 -> +1 (rem 0.2)
        let s1 = tracker.apply(dx: 0.4, dy: 0, livePosition: CGPoint(x: 50, y: 50), geometry: geom)
        #expect(s1.deltaX == 0)
        let s2 = tracker.apply(dx: 0.4, dy: 0, livePosition: s1.target, geometry: geom)
        #expect(s2.deltaX == 0)
        let s3 = tracker.apply(dx: 0.4, dy: 0, livePosition: s2.target, geometry: geom)
        #expect(s3.deltaX == 1)
        #expect(s3.target == CGPoint(x: 51, y: 50))

        // Hit right wall at x = 99 with leftover fractional positive remainder
        let wallHit = tracker.apply(dx: 60.8, dy: 0, livePosition: s3.target, geometry: geom)
        #expect(wallHit.target == CGPoint(x: 99, y: 50))
        #expect(wallHit.deltaX == 48) // actual clamped delta, NOT raw 60!

        // Reversing immediately by -1.0 must respond without fighting stale +0.8 remainder
        let reverse = tracker.apply(dx: -1.0, dy: 0, livePosition: wallHit.target, geometry: geom)
        #expect(reverse.deltaX == -1)
        #expect(reverse.target == CGPoint(x: 98, y: 50))
    }

    @Test("Physical mouse movement syncs virtual tracker cleanly")
    func physicalMouseTakeover() {
        let geom = DisplayGeometry(displays: [CGRect(x: 0, y: 0, width: 1000, height: 1000)])
        var tracker = SubpixelCursorTracker()

        let s1 = tracker.apply(dx: 10, dy: 0, livePosition: CGPoint(x: 100, y: 100), geometry: geom)
        #expect(s1.target == CGPoint(x: 110, y: 100))

        // Physical trackpad moved cursor to (600, 400)
        let s2 = tracker.apply(dx: 5, dy: -5, livePosition: CGPoint(x: 600, y: 400), geometry: geom)
        #expect(s2.target == CGPoint(x: 605, y: 395))
        #expect(s2.deltaX == 5)
        #expect(s2.deltaY == -5)
    }
}

@Suite("PairingStore Security")
struct SessionSecurityTests {
    @Test("One-time pairing token redeems once, persists hashed credentials, and revokes cleanly")
    func pairingLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("thumbpad-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("devices.json")

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = PairingStore(storageURL: fileURL, pairingTTL: 120)
        let ticket = store.openPairingWindow(now: now)

        // Expired token rejected
        let expired = store.redeemPairingToken(ticket.token, deviceName: "iPhone", now: now.addingTimeInterval(121))
        #expect(expired == .expiredOrInvalid)

        // Re-open and redeem validly
        let ticket2 = store.openPairingWindow(now: now)
        let result = store.redeemPairingToken(ticket2.token, deviceName: "iPhone 16", now: now.addingTimeInterval(10))
        guard case let .success(device, rawToken) = result else {
            Issue.record("Expected pairing success")
            return
        }

        // Replay of same one-time token fails
        let replay = store.redeemPairingToken(ticket2.token, deviceName: "Attacker", now: now.addingTimeInterval(11))
        #expect(replay == .expiredOrInvalid)

        // Raw token must NOT appear in persisted disk file
        let diskText = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!diskText.contains(rawToken))
        #expect(diskText.contains(device.tokenHashHex))

        // Reload from disk and authenticate
        let reloaded = PairingStore(storageURL: fileURL, pairingTTL: 120)
        #expect(reloaded.authenticate(deviceId: device.id, rawToken: "wrong-token", deviceName: nil) == nil)
        let authed = reloaded.authenticate(deviceId: device.id, rawToken: rawToken, deviceName: "iPhone 16")
        #expect(authed?.id == device.id)

        // Revoke all invalidates device
        reloaded.revokeAllDevices()
        #expect(reloaded.authenticate(deviceId: device.id, rawToken: rawToken, deviceName: nil) == nil)
    }
}

@Suite("InputSessionStateMachine & Watchdog")
struct InputSessionStateMachineTests {
    let geometry = DisplayGeometry(displays: [CGRect(x: 0, y: 0, width: 1440, height: 900)])

    @Test("Flushes move before click, suppresses duplicate drag events, and auto-releases on watchdog")
    func dragWatchdogAndFlush() {
        let sm = InputSessionStateMachine(naturalScroll: true)
        let conn = UUID()
        let t0 = Date(timeIntervalSince1970: 1_000)

        let attachRes = sm.attach(connectionId: conn, deviceId: "dev-1", deviceName: "iPhone", liveCursor: CGPoint(x: 200, y: 200), now: t0)
        #expect(attachRes == .attached(supersededConnectionId: nil, releaseActions: []))

        // Click with pending delta flushes move first
        let clickActs = sm.handle(connectionId: conn, message: .click(button: .left, dx: 12, dy: -8), liveCursor: CGPoint(x: 200, y: 200), geometry: geometry, now: t0.addingTimeInterval(0.05))
        #expect(clickActs == [
            .move(target: CGPoint(x: 212, y: 192), deltaX: 12, deltaY: -8, dragging: false),
            .leftDown(at: CGPoint(x: 212, y: 192)),
            .leftUp(at: CGPoint(x: 212, y: 192))
        ])

        // Drag start -> duplicate dragStart ignored -> move emits dragging: true
        let dStart = sm.handle(connectionId: conn, message: .dragStart(dx: 0, dy: 0), liveCursor: CGPoint(x: 212, y: 192), geometry: geometry, now: t0.addingTimeInterval(0.1))
        #expect(dStart == [.leftDown(at: CGPoint(x: 212, y: 192))])
        #expect(sm.isDragging == true)

        let dupStart = sm.handle(connectionId: conn, message: .dragStart(dx: 0, dy: 0), liveCursor: CGPoint(x: 212, y: 192), geometry: geometry, now: t0.addingTimeInterval(0.12))
        #expect(dupStart.isEmpty)

        let dragMove = sm.handle(connectionId: conn, message: .move(dx: 30, dy: 20), liveCursor: CGPoint(x: 212, y: 192), geometry: geometry, now: t0.addingTimeInterval(0.15))
        #expect(dragMove == [.move(target: CGPoint(x: 242, y: 212), deltaX: 30, deltaY: 20, dragging: true)])

        // Heartbeat silence >= 0.35s triggers watchdog leftUp without dropping connection yet
        let wd = sm.evaluateWatchdog(now: t0.addingTimeInterval(0.55))
        #expect(wd.releasedByWatchdog == true)
        #expect(wd.shouldDisconnect == false)
        #expect(wd.actions == [.leftUp(at: CGPoint(x: 242, y: 212))])
        #expect(sm.isDragging == false)

        // Idle timeout >= 5s disconnects cleanly
        let idleWd = sm.evaluateWatchdog(now: t0.addingTimeInterval(5.5))
        #expect(idleWd.shouldDisconnect == true)
        #expect(sm.activeConnectionId == nil)
    }

    @Test("Same device reconnect supersedes old socket and releases drag; different device is rejected")
    func singleControllerEnforcement() {
        let sm = InputSessionStateMachine()
        let c1 = UUID()
        let c2 = UUID()
        let c3 = UUID()
        let t0 = Date(timeIntervalSince1970: 2_000)

        _ = sm.attach(connectionId: c1, deviceId: "iphone-a", deviceName: "我的 iPhone", liveCursor: CGPoint(x: 300, y: 300), now: t0)
        _ = sm.handle(connectionId: c1, message: .dragStart(dx: 0, dy: 0), liveCursor: CGPoint(x: 300, y: 300), geometry: geometry, now: t0)

        // Different device gets rejected
        let rejected = sm.attach(connectionId: c2, deviceId: "iphone-b", deviceName: "陌生手机", liveCursor: CGPoint(x: 300, y: 300), now: t0)
        #expect(rejected == .rejectedOccupied(activeDeviceName: "我的 iPhone"))

        // Same device reconnects -> supersedes c1 and emits leftUp release!
        let superseded = sm.attach(connectionId: c3, deviceId: "iphone-a", deviceName: "我的 iPhone", liveCursor: CGPoint(x: 300, y: 300), now: t0)
        #expect(superseded == .attached(supersededConnectionId: c1, releaseActions: [.leftUp(at: CGPoint(x: 300, y: 300))]))
        #expect(sm.activeConnectionId == c3)
        #expect(sm.isDragging == false)
    }
}

@Suite("HTTP & RFC 6455 WebSocket Codec")
struct HTTPWebSocketCodecTests {
    @Test("RFC 6455 official Sec-WebSocket-Accept vector and Same-Origin check")
    func handshakeAndOrigin() {
        // Official RFC 6455 Section 4.2.2 test vector
        let accept = WebSocketCodec.acceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        #expect(accept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        let goodReq = "GET /ws?x=1 HTTP/1.1\r\nHost: 192.168.1.5:8765\r\nOrigin: http://192.168.1.5:8765\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
        guard case let .parsed(head, _) = HTTPParser.parseRequestHead(from: Data(goodReq.utf8)) else {
            Issue.record("Failed to parse valid upgrade request")
            return
        }
        #expect(head.path == "/ws")
        #expect(head.isWebSocketUpgrade == true)
        #expect(HTTPParser.isAllowedWebSocketOrigin(request: head) == true)

        let evilReq = "GET /ws HTTP/1.1\r\nHost: macbook-pro-m3x:8765\r\nOrigin: https://evil.example\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: abc\r\n\r\n"
        guard case let .parsed(evilHead, _) = HTTPParser.parseRequestHead(from: Data(evilReq.utf8)) else {
            Issue.record("Failed to parse evil request")
            return
        }
        #expect(HTTPParser.isAllowedWebSocketOrigin(request: evilHead) == false)
    }

    @Test("Decodes masked small, 16-bit extended, and fragmented WebSocket frames")
    func frameDecoding() {
        func makeMaskedClientFrame(fin: Bool, opcode: UInt8, payload: Data, mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]) -> Data {
            var out = Data()
            out.append((fin ? 0x80 : 0x00) | opcode)
            if payload.count < 126 {
                out.append(0x80 | UInt8(payload.count))
            } else {
                out.append(0x80 | 126)
                out.append(UInt8((payload.count >> 8) & 0xFF))
                out.append(UInt8(payload.count & 0xFF))
            }
            out.append(contentsOf: mask)
            for (idx, byte) in payload.enumerated() {
                out.append(byte ^ mask[idx & 3])
            }
            return out
        }

        var codec = WebSocketCodec()

        // 1. Standard masked text frame
        let msg = Data("{\"type\":\"findCursor\"}".utf8)
        codec.append(makeMaskedClientFrame(fin: true, opcode: 0x1, payload: msg))
        #expect(codec.nextFrame() == .frame(WebSocketFrame(opcode: .text, payload: msg)))

        // 2. 16-bit extended length payload (>125 bytes)
        let big = Data(repeating: 0x41, count: 300)
        codec.append(makeMaskedClientFrame(fin: true, opcode: 0x1, payload: big))
        #expect(codec.nextFrame() == .frame(WebSocketFrame(opcode: .text, payload: big)))

        // 3. Fragmented 2-part frame
        codec.append(makeMaskedClientFrame(fin: false, opcode: 0x1, payload: Data("{\"type\":".utf8)))
        #expect(codec.nextFrame() == .incomplete)
        codec.append(makeMaskedClientFrame(fin: true, opcode: 0x0, payload: Data("\"ping\",\"ts\":42}".utf8)))
        #expect(codec.nextFrame() == .frame(WebSocketFrame(opcode: .text, payload: Data("{\"type\":\"ping\",\"ts\":42}".utf8))))

        // 4. Unmasked client frame must fail with protocol error
        var unmasked = Data([0x81, 0x02, 0x68, 0x69])
        codec.append(unmasked)
        unmasked.removeAll()
        if case .protocolError = codec.nextFrame() {
            // expected
        } else {
            Issue.record("Expected protocol error on unmasked client frame")
        }
    }

    @Test("ProtocolCodec decodes valid messages, pairAsk, and clamps extreme values")
    func protocolParsing() throws {
        let move = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"move\",\"dx\":99999,\"dy\":-99999}".utf8))
        #expect(move == .move(dx: 2000, dy: -2000))

        let media = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"media\",\"action\":\"brightnessUp\"}".utf8))
        #expect(media == .media(action: .brightnessUp))

        let shortcut = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"shortcut\",\"key\":\"C\",\"modifiers\":[\"ctrl\",\"ctrl\",\"shift\"],\"label\":\"快捷键 A\"}".utf8))
        #expect(shortcut == .shortcut(key: "c", modifiers: [.ctrl, .shift], label: "快捷键 A"))
        #expect(ShortcutKeyMap.keyCode(for: "c") == 0x08)
        #expect(ShortcutKeyMap.keyCode(for: "escape") == 0x35)
        #expect(ShortcutKeyMap.keyCode(for: "space") == 0x31)

        #expect(throws: ProtocolParseError.self) {
            _ = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"shortcut\",\"key\":\"nonexistent\",\"modifiers\":[\"cmd\"]}".utf8))
        }

        let pairAsk = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"pairAsk\",\"code\":\"4821\",\"deviceName\":\"iPhone 17\"}".utf8))
        #expect(pairAsk == .pairAsk(code: "4821", deviceName: "iPhone 17"))

        #expect(throws: ProtocolParseError.self) {
            _ = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"pairAsk\",\"code\":\"abc\"}".utf8))
        }

        let encoded = ProtocolCodec.encodeServerMessage(
            .paired(deviceId: "d1", deviceToken: "t1", hostName: "Mac", naturalScroll: true, lanHost: "192.168.1.9", tailscaleHost: "macbook", port: 8765, accessibilityGranted: false)
        )
        let obj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(obj["lanHost"] as? String == "192.168.1.9")
        #expect(obj["tailscaleHost"] as? String == "macbook")
        #expect(obj["port"] as? Int == 8765)
        #expect(obj["accessibilityGranted"] as? Bool == false)

        let stateEncoded = ProtocolCodec.encodeServerMessage(
            .state(dragging: false, naturalScroll: true, accessibilityGranted: true)
        )
        let stateObj = try #require(JSONSerialization.jsonObject(with: stateEncoded) as? [String: Any])
        #expect(stateObj["accessibilityGranted"] as? Bool == true)

        #expect(throws: ProtocolParseError.self) {
            _ = try ProtocolCodec.decodeClientMessage(from: Data("{\"type\":\"unknown\"}".utf8))
        }
    }
}
