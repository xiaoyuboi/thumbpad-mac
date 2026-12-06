import AppKit
import Combine
import Foundation
import ThumbPadCore

struct PendingPairRequest: Equatable, Sendable {
    let connectionId: UUID
    let code: String
    let deviceName: String
    let expiresAt: Date
}

private final class EndpointsSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoints = NetworkEndpoints(lanIP: nil, bonjourHost: ProcessInfo.processInfo.hostName)
    private var port: UInt16 = 0

    func update(endpoints: NetworkEndpoints) {
        lock.withLock { self.endpoints = endpoints }
    }

    func update(port: UInt16) {
        lock.withLock { self.port = port }
    }

    func snapshot() -> (lanHost: String?, port: UInt16) {
        lock.withLock {
            return (endpoints.lanIP, port)
        }
    }
}

private final class PendingPairSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PendingPairRequest?

    func set(_ req: PendingPairRequest?) -> PendingPairRequest? {
        lock.withLock {
            let old = current
            current = req
            return old
        }
    }

    func get(now: Date = Date()) -> PendingPairRequest? {
        lock.withLock {
            guard let req = current, req.expiresAt > now else {
                current = nil
                return nil
            }
            return req
        }
    }

    func take(matching connectionId: UUID? = nil, now: Date = Date()) -> PendingPairRequest? {
        lock.withLock {
            guard let req = current else { return nil }
            if let connectionId, req.connectionId != connectionId { return nil }
            current = nil
            return req.expiresAt > now ? req : nil
        }
    }
}

private final class ServerSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ThumbPadServer?

    func set(_ server: ThumbPadServer?) {
        lock.withLock { value = server }
    }

    func get() -> ThumbPadServer? {
        lock.withLock { value }
    }
}

@MainActor
final class AppController: ObservableObject {
    @Published var isAccessibilityGranted: Bool = false

    @Published var serverPort: UInt16 = 0
    @Published var serverError: String? = nil

    @Published var endpoints: NetworkEndpoints = NetworkEndpoints(lanIP: nil, bonjourHost: ProcessInfo.processInfo.hostName)

    @Published var pairingToken: String? = nil
    @Published var pairingSecondsLeft: Int = 0
    @Published var isPairingQRExpanded: Bool = false
    @Published var pendingPairRequest: PendingPairRequest? = nil
    @Published var qrImage: NSImage? = nil

    @Published var connectedDeviceName: String? = nil
    @Published var isDragging: Bool = false
    @Published var trustedDevices: [TrustedDevice] = []

    @Published var naturalScroll: Bool {
        didSet {
            UserDefaults.standard.set(naturalScroll, forKey: "thumbpad.naturalScroll")
            let connId = stateLock.withLock { () -> UUID? in
                stateMachine.naturalScroll = naturalScroll
                return stateMachine.activeConnectionId
            }
            if let connId {
                serverSlot.get()?.send(
                    .state(dragging: isDragging, naturalScroll: naturalScroll, accessibilityGranted: isAccessibilityGranted),
                    to: connId
                )
            }
        }
    }

    @Published var preventSleepWhenConnected: Bool {
        didSet {
            UserDefaults.standard.set(preventSleepWhenConnected, forKey: "thumbpad.preventSleep")
            updateSleepAssertion()
        }
    }

    private let pairingStore: PairingStore
    private let injector = CGEventInjector()
    private let stateMachine: InputSessionStateMachine
    private let stateLock = NSLock()
    private let halo = CursorHaloOverlay()
    private let actionHUD = ActionHUDOverlay()
    private var sleepMonitor: SleepAndSystemMonitor?
    private let serverSlot = ServerSlot()
    private let endpointsSnapshot = EndpointsSnapshot()
    private let pendingPairSlot = PendingPairSlot()
    private var watchdogTimer: DispatchSourceTimer?
    private var uiTimer: Timer?

    private let hostDisplayName: String = Host.current().localizedName ?? "Mac"

    init() {
        let savedNatural = UserDefaults.standard.object(forKey: "thumbpad.naturalScroll") as? Bool ?? true
        let savedPreventSleep = UserDefaults.standard.object(forKey: "thumbpad.preventSleep") as? Bool ?? true
        self.naturalScroll = savedNatural
        self.preventSleepWhenConnected = savedPreventSleep
        self.stateMachine = InputSessionStateMachine(naturalScroll: savedNatural)

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let storeURL = appSupport.appendingPathComponent("ThumbPad/trusted_devices.json")
        self.pairingStore = PairingStore(storageURL: storeURL, pairingTTL: 180)
        self.trustedDevices = pairingStore.listDevices()
        self.isAccessibilityGranted = injector.isAccessibilityGranted()

        self.sleepMonitor = SleepAndSystemMonitor { [weak self] in
            self?.forceReleaseAndDisconnect(reason: "Mac sleep/lock")
        }

        startServer()
        refreshNetworkEndpoints()
        startWatchdogTimer()
        startUITimer()

        // First-run convenience: show pairing QR automatically only when no device is paired yet.
        if trustedDevices.isEmpty {
            openPairingWindow()
            isPairingQRExpanded = true
        } else {
            refreshQR()
        }
    }

    var baseURLString: String {
        guard serverPort > 0 else { return "" }
        let host = endpoints.lanIP ?? endpoints.bonjourHost
        return "http://\(host):\(serverPort)"
    }

    var qrURLString: String {
        let base = baseURLString
        guard !base.isEmpty else { return "" }
        if let token = pairingToken, pairingSecondsLeft > 0 {
            return "\(base)/?pair=\(token)"
        }
        return base
    }

    func refreshAccessibilityStatus() {
        isAccessibilityGranted = injector.isAccessibilityGranted()
    }

    func requestAccessibilityPermission() {
        injector.requestAccessibilityPrompt()
        injector.openAccessibilitySettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshAccessibilityStatus()
        }
    }

    func openPairingWindow() {
        let ticket = pairingStore.openPairingWindow()
        pairingToken = ticket.token
        pairingSecondsLeft = max(0, Int(ticket.expiresAt.timeIntervalSinceNow.rounded(.up)))
        isPairingQRExpanded = true
        refreshQR()
    }

    func togglePairingQR() {
        if isPairingQRExpanded && !trustedDevices.isEmpty {
            isPairingQRExpanded = false
        } else {
            openPairingWindow()
        }
    }

    func collapsePairingQRIfPaired() {
        if !trustedDevices.isEmpty {
            isPairingQRExpanded = false
        }
    }

    func refreshNetworkEndpoints() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let discovered = NetworkAddresses.discover()
            DispatchQueue.main.async {
                guard let self else { return }
                self.endpoints = discovered
                self.endpointsSnapshot.update(endpoints: discovered)
                self.refreshQR()
            }
        }
    }

    func disconnectActiveDevice() {
        forceReleaseAndDisconnect(reason: "Disconnected from Mac")
    }

    func revokeAllDevices() {
        forceReleaseAndDisconnect(reason: "Revoked")
        pairingStore.revokeAllDevices()
        trustedDevices = []
        openPairingWindow()
    }

    func approvePendingPairRequest() {
        guard let req = pendingPairSlot.take() else {
            pendingPairRequest = nil
            return
        }
        pendingPairRequest = nil
        let issued = pairingStore.issueApprovedDevice(deviceName: req.deviceName)
        attachAuthenticatedConnection(
            connectionId: req.connectionId,
            device: issued.device,
            newlyIssuedToken: issued.rawDeviceToken
        )
    }

    func rejectPendingPairRequest() {
        guard let req = pendingPairSlot.take() else {
            pendingPairRequest = nil
            return
        }
        pendingPairRequest = nil
        serverSlot.get()?.send(.error(code: "pair_rejected", message: "Mac 端拒绝了本次配对请求"), to: req.connectionId)
        serverSlot.get()?.disconnect(req.connectionId, code: 4003, reason: "Pair rejected")
    }

    func shutdown() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        uiTimer?.invalidate()
        uiTimer = nil
        forceReleaseAndDisconnect(reason: "Server stopping")
        sleepMonitor?.cleanup()
        serverSlot.get()?.stop()
        serverSlot.set(nil)
    }

    private func refreshQR() {
        let url = qrURLString
        if url.isEmpty {
            qrImage = nil
        } else {
            qrImage = NetworkAddresses.generateQRCode(for: url, dimension: 184)
        }
    }

    private func startServer() {
        let webRoot = Self.locateWebRoot()
        let srv = ThumbPadServer(
            webRootURL: webRoot,
            onMessage: { [weak self] connId, message in
                self?.handleClientMessage(connectionId: connId, message: message)
            },
            onDisconnect: { [weak self] connId in
                self?.handleClientDisconnect(connectionId: connId)
            }
        )
        do {
            let boundPort = try srv.start(preferredPort: 8765)
            self.serverSlot.set(srv)
            self.serverPort = boundPort
            self.endpointsSnapshot.update(port: boundPort)
            self.serverError = nil
        } catch {
            self.serverError = "启动服务失败：\(error.localizedDescription)"
        }
    }

    private nonisolated func handleClientMessage(connectionId: UUID, message: ClientMessage) {
        switch message {
        case let .pair(token, deviceName):
            switch pairingStore.redeemPairingToken(token, deviceName: deviceName) {
            case .expiredOrInvalid:
                serverSlot.get()?.send(.error(code: "pair_invalid", message: "配对二维码已过期或已使用，请在 Mac 菜单栏重新开启配对"), to: connectionId)
                return
            case let .success(device, rawDeviceToken):
                attachAuthenticatedConnection(
                    connectionId: connectionId,
                    device: device,
                    newlyIssuedToken: rawDeviceToken
                )
            }

        case let .pairAsk(code, deviceName):
            let req = PendingPairRequest(
                connectionId: connectionId,
                code: code,
                deviceName: deviceName,
                expiresAt: Date().addingTimeInterval(60)
            )
            if let old = pendingPairSlot.set(req), old.connectionId != connectionId {
                serverSlot.get()?.send(.error(code: "pair_superseded", message: "有新的配对请求，请重试"), to: old.connectionId)
                serverSlot.get()?.disconnect(old.connectionId, code: 4003, reason: "Superseded")
            }
            serverSlot.get()?.send(.pairPending(code: code), to: connectionId)
            DispatchQueue.main.async { [weak self] in
                self?.pendingPairRequest = req
            }

        case let .auth(deviceId, token, deviceName):
            guard let device = pairingStore.authenticate(deviceId: deviceId, rawToken: token, deviceName: deviceName) else {
                serverSlot.get()?.send(.error(code: "auth_failed", message: "设备未配对或已被撤销，请重新扫码配对"), to: connectionId)
                return
            }
            attachAuthenticatedConnection(
                connectionId: connectionId,
                device: device,
                newlyIssuedToken: nil
            )

        case let .ping(ts):
            let (isActive, dragging) = stateLock.withLock { () -> (Bool, Bool) in
                guard stateMachine.activeConnectionId == connectionId else { return (false, false) }
                _ = stateMachine.handle(
                    connectionId: connectionId,
                    message: .ping(ts: ts),
                    liveCursor: .zero,
                    geometry: DisplayGeometry(displays: [])
                )
                return (true, stateMachine.isDragging)
            }
            if isActive {
                serverSlot.get()?.send(.pong(ts: ts, dragging: dragging), to: connectionId)
            }

        default:
            let liveCursor = injector.liveCursorPosition()
            let geometry = injector.activeDisplayGeometry()
            let (actions, draggingNow, draggingChanged) = stateLock.withLock { () -> ([InputAction], Bool, Bool) in
                let before = stateMachine.isDragging
                let acts = stateMachine.handle(
                    connectionId: connectionId,
                    message: message,
                    liveCursor: liveCursor,
                    geometry: geometry
                )
                return (acts, stateMachine.isDragging, before != stateMachine.isDragging)
            }

            var triggerFindCursor = false
            var hudPayload: (title: String, detail: String?)? = nil
            for action in actions {
                switch action {
                case .findCursor:
                    triggerFindCursor = true
                case let .shortcut(_, modifiers, displayKey, label):
                    injector.execute(action)
                    hudPayload = ActionHUDOverlay.formatShortcutFeedback(
                        displayKey: displayKey,
                        modifiers: modifiers,
                        label: label
                    )
                case let .media(mediaAction):
                    injector.execute(action)
                    hudPayload = ActionHUDOverlay.formatMediaFeedback(mediaAction)
                default:
                    injector.execute(action)
                }
            }

            if triggerFindCursor {
                let point = injector.liveCursorPosition()
                DispatchQueue.main.async { [weak self] in
                    self?.halo.flash(atQuartzPoint: point)
                }
            }

            if let hud = hudPayload {
                let point = injector.liveCursorPosition()
                DispatchQueue.main.async { [weak self] in
                    self?.actionHUD.show(title: hud.title, detail: hud.detail, nearQuartzPoint: point)
                }
            }

            if draggingChanged {
                DispatchQueue.main.async { [weak self] in
                    self?.isDragging = draggingNow
                }
            }
        }
    }

    private nonisolated func attachAuthenticatedConnection(
        connectionId: UUID,
        device: TrustedDevice,
        newlyIssuedToken: String?
    ) {
        let liveCursor = injector.liveCursorPosition()
        let (result, currentNatural) = stateLock.withLock {
            (
                stateMachine.attach(
                    connectionId: connectionId,
                    deviceId: device.id,
                    deviceName: device.name,
                    liveCursor: liveCursor
                ),
                stateMachine.naturalScroll
            )
        }

        switch result {
        case let .rejectedOccupied(otherName):
            serverSlot.get()?.send(.error(code: "occupied", message: "当前已有设备「\(otherName)」正在控制这台 Mac"), to: connectionId)
            serverSlot.get()?.disconnect(connectionId, code: 4001, reason: "Occupied")
        case let .attached(superseded, releaseActions):
            for action in releaseActions {
                injector.execute(action)
            }
            if let oldId = superseded {
                serverSlot.get()?.disconnect(oldId, code: 4000, reason: "Superseded")
            }
            let snap = endpointsSnapshot.snapshot()
            let axGranted = injector.isAccessibilityGranted()
            if let rawToken = newlyIssuedToken {
                serverSlot.get()?.send(
                    .paired(
                        deviceId: device.id,
                        deviceToken: rawToken,
                        hostName: hostDisplayName,
                        naturalScroll: currentNatural,
                        lanHost: snap.lanHost,
                        port: snap.port,
                        accessibilityGranted: axGranted
                    ),
                    to: connectionId
                )
            } else {
                serverSlot.get()?.send(
                    .ready(
                        deviceId: device.id,
                        hostName: hostDisplayName,
                        naturalScroll: currentNatural,
                        dragging: false,
                        lanHost: snap.lanHost,
                        port: snap.port,
                        accessibilityGranted: axGranted
                    ),
                    to: connectionId
                )
            }

            let devicesSnapshot = pairingStore.listDevices()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.connectedDeviceName = device.name
                self.isDragging = false
                self.trustedDevices = devicesSnapshot
                if newlyIssuedToken != nil {
                    self.pairingToken = nil
                    self.pairingSecondsLeft = 0
                    self.isPairingQRExpanded = false
                    self.refreshQR()
                }
                self.updateSleepAssertion()
            }
        }
    }

    private nonisolated func handleClientDisconnect(connectionId: UUID) {
        if pendingPairSlot.take(matching: connectionId) != nil {
            DispatchQueue.main.async { [weak self] in
                if self?.pendingPairRequest?.connectionId == connectionId {
                    self?.pendingPairRequest = nil
                }
            }
        }
        let (releaseActions, disconnectedActive) = stateLock.withLock { () -> ([InputAction], Bool) in
            let wasActive = stateMachine.activeConnectionId == connectionId
            let acts = stateMachine.detach(connectionId: connectionId)
            return (acts, wasActive)
        }
        for action in releaseActions {
            injector.execute(action)
        }
        if disconnectedActive {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.connectedDeviceName = nil
                self.isDragging = false
                self.updateSleepAssertion()
            }
        }
    }

    private nonisolated func forceReleaseAndDisconnect(reason: String) {
        let (connToClose, releaseActions) = stateLock.withLock { () -> (UUID?, [InputAction]) in
            let conn = stateMachine.activeConnectionId
            let acts = stateMachine.forceResetAllState()
            return (conn, acts)
        }
        for action in releaseActions {
            injector.execute(action)
        }
        if let connToClose {
            serverSlot.get()?.disconnect(connToClose, code: 1000, reason: reason)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.connectedDeviceName = nil
            self.isDragging = false
            self.updateSleepAssertion()
        }
    }

    private func startWatchdogTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.runWatchdogTick()
        }
        timer.resume()
        watchdogTimer = timer
    }

    private nonisolated func runWatchdogTick() {
        let (result, activeConn, currentNatural) = stateLock.withLock { () -> (WatchdogResult, UUID?, Bool) in
            let connBefore = stateMachine.activeConnectionId
            let res = stateMachine.evaluateWatchdog()
            return (res, connBefore, stateMachine.naturalScroll)
        }

        for action in result.actions {
            injector.execute(action)
        }

        if result.shouldDisconnect, let conn = activeConn {
            serverSlot.get()?.disconnect(conn, code: 4002, reason: "Heartbeat timeout")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.connectedDeviceName = nil
                self.isDragging = false
                self.updateSleepAssertion()
            }
        } else if result.releasedByWatchdog, let conn = activeConn {
            serverSlot.get()?.send(
                .state(dragging: false, naturalScroll: currentNatural, accessibilityGranted: injector.isAccessibilityGranted()),
                to: conn
            )
            DispatchQueue.main.async { [weak self] in
                self?.isDragging = false
            }
        }
    }

    private func startUITimer() {
        uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let newAccessibility = self.injector.isAccessibilityGranted()
                if newAccessibility != self.isAccessibilityGranted {
                    self.isAccessibilityGranted = newAccessibility
                    let connId = self.stateLock.withLock { self.stateMachine.activeConnectionId }
                    if let connId {
                        self.serverSlot.get()?.send(
                            .state(dragging: self.isDragging, naturalScroll: self.naturalScroll, accessibilityGranted: newAccessibility),
                            to: connId
                        )
                    }
                }
                if let ticket = self.pairingStore.currentPairingTicket() {
                    let remaining = max(0, Int(ticket.expiresAt.timeIntervalSinceNow.rounded(.up)))
                    self.pairingSecondsLeft = remaining
                } else if self.pairingToken != nil {
                    self.pairingToken = nil
                    self.pairingSecondsLeft = 0
                    self.refreshQR()
                }
                if let pending = self.pendingPairRequest, pending.expiresAt <= Date() {
                    if let expired = self.pendingPairSlot.take(matching: pending.connectionId) {
                        self.serverSlot.get()?.send(.error(code: "pair_timeout", message: "配对确认已超时，请重试"), to: expired.connectionId)
                        self.serverSlot.get()?.disconnect(expired.connectionId, code: 4003, reason: "Pair timeout")
                    }
                    self.pendingPairRequest = nil
                }
            }
        }
    }

    private func updateSleepAssertion() {
        let active = (connectedDeviceName != nil) && preventSleepWhenConnected
        sleepMonitor?.setPreventSleep(active)
    }

    private static func locateWebRoot() -> URL {
        // 1. Packaged .app bundle: Contents/Resources/Web
        if let mainRes = Bundle.main.resourceURL?.appendingPathComponent("Web"),
           FileManager.default.fileExists(atPath: mainRes.appendingPathComponent("index.html").path) {
            return mainRes
        }
        // 2. SwiftPM Bundle.module: Resources/Web
        if let modRes = Bundle.module.resourceURL?.appendingPathComponent("Web"),
           FileManager.default.fileExists(atPath: modRes.appendingPathComponent("index.html").path) {
            return modRes
        }
        // 3. Development fallback relative to current working directory
        let fallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/ThumbPadApp/Resources/Web")
        return fallback
    }
}
