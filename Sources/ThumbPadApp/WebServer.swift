import Foundation
import Network
import ThumbPadCore

/// Single-port HTTP static asset + WebSocket server built directly on Network.framework.
final class ThumbPadServer: @unchecked Sendable {
    typealias MessageHandler = @Sendable (UUID, ClientMessage) -> Void
    typealias DisconnectHandler = @Sendable (UUID) -> Void

    private let queue = DispatchQueue(label: "com.thumbpad.server", qos: .userInteractive)
    private let webRootURL: URL
    private let onMessage: MessageHandler
    private let onDisconnect: DisconnectHandler

    private var listener: NWListener?
    private var connections: [UUID: ClientConnection] = [:]
    public private(set) var port: UInt16 = 0

    init(
        webRootURL: URL,
        onMessage: @escaping MessageHandler,
        onDisconnect: @escaping DisconnectHandler
    ) {
        self.webRootURL = webRootURL
        self.onMessage = onMessage
        self.onDisconnect = onDisconnect
    }

    func start(preferredPort: UInt16 = 8765) throws -> UInt16 {
        var lastError: Error?
        for candidate in preferredPort...(preferredPort + 15) {
            do {
                let startedPort = try startOnPort(candidate)
                self.port = startedPort
                return startedPort
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "ThumbPadServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No available port in range"])
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for conn in connections.values {
                conn.close()
            }
            connections.removeAll()
        }
    }

    func send(_ message: ServerMessage, to connectionId: UUID) {
        let payload = ProtocolCodec.encodeServerMessage(message)
        let frame = WebSocketCodec.encodeServerFrame(opcode: .text, payload: payload)
        queue.async { [weak self] in
            self?.connections[connectionId]?.sendRaw(frame)
        }
    }

    func disconnect(_ connectionId: UUID, code: UInt16 = 1000, reason: String = "") {
        var closePayload = Data()
        closePayload.append(UInt8((code >> 8) & 0xFF))
        closePayload.append(UInt8(code & 0xFF))
        closePayload.append(Data(reason.utf8.prefix(100)))
        let frame = WebSocketCodec.encodeServerFrame(opcode: .close, payload: closePayload)

        queue.async { [weak self] in
            guard let self, let conn = self.connections.removeValue(forKey: connectionId) else { return }
            conn.sendRaw(frame) {
                conn.close()
            }
        }
    }

    private func startOnPort(_ portValue: UInt16) throws -> UInt16 {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVideo
        // Force IPv4 wildcard bind (0.0.0.0) so macOS VPN/Tailscale utun interfaces accept incoming connections too.
        if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOptions.version = .v4
        }

        guard let nwPort = NWEndpoint.Port(rawValue: portValue) else {
            throw NSError(domain: "ThumbPadServer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(portValue)"])
        }

        let newListener = try NWListener(using: params, on: nwPort)
        newListener.service = NWListener.Service(name: Host.current().localizedName ?? "ThumbPad", type: "_thumbpad._tcp")

        let readySem = DispatchSemaphore(value: 0)
        final class StartState: @unchecked Sendable {
            var error: Error?
            var resolved = false
        }
        let state = StartState()

        newListener.stateUpdateHandler = { [weak self] newState in
            switch newState {
            case .ready:
                if !state.resolved {
                    state.resolved = true
                    readySem.signal()
                }
            case let .failed(err):
                if !state.resolved {
                    state.error = err
                    state.resolved = true
                    readySem.signal()
                } else {
                    self?.listener?.cancel()
                }
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] nwConn in
            self?.accept(nwConn)
        }

        newListener.start(queue: queue)
        let waitResult = readySem.wait(timeout: .now() + 2.5)
        if waitResult == .timedOut {
            newListener.cancel()
            throw NSError(domain: "ThumbPadServer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Listener startup timed out"])
        }
        if let err = state.error {
            newListener.cancel()
            throw err
        }

        self.listener = newListener
        return newListener.port?.rawValue ?? portValue
    }

    private func accept(_ nwConn: NWConnection) {
        let id = UUID()
        let client = ClientConnection(
            id: id,
            connection: nwConn,
            queue: queue,
            webRootURL: webRootURL,
            onMessage: onMessage,
            onClosed: { [weak self] closedId, wasWebSocket in
                self?.connections.removeValue(forKey: closedId)
                if wasWebSocket {
                    self?.onDisconnect(closedId)
                }
            }
        )
        connections[id] = client
        client.start()
    }
}

private final class ClientConnection: @unchecked Sendable {
    let id: UUID
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let webRootURL: URL
    private let onMessage: ThumbPadServer.MessageHandler
    private let onClosed: (UUID, Bool) -> Void

    private var isWebSocket = false
    private var isClosed = false
    private var httpBuffer = Data()
    private var wsCodec = WebSocketCodec()

    init(
        id: UUID,
        connection: NWConnection,
        queue: DispatchQueue,
        webRootURL: URL,
        onMessage: @escaping ThumbPadServer.MessageHandler,
        onClosed: @escaping (UUID, Bool) -> Void
    ) {
        self.id = id
        self.connection = connection
        self.queue = queue
        self.webRootURL = webRootURL
        self.onMessage = onMessage
        self.onClosed = onClosed
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receiveNext()
            case .failed, .cancelled:
                self.finishClosed()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func sendRaw(_ data: Data, completion: (@Sendable () -> Void)? = nil) {
        guard !isClosed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil {
                self?.close()
            }
            completion?()
        })
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        onClosed(id, isWebSocket)
    }

    private func finishClosed() {
        guard !isClosed else { return }
        isClosed = true
        onClosed(id, isWebSocket)
    }

    private func receiveNext() {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.handleChunk(data)
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receiveNext()
        }
    }

    private func handleChunk(_ chunk: Data) {
        if isWebSocket {
            processWebSocketData(chunk)
            return
        }

        httpBuffer.append(chunk)
        switch HTTPParser.parseRequestHead(from: httpBuffer) {
        case .incomplete:
            return
        case .invalid:
            sendHTTPAndClose(status: 400, reason: "Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8))
            return
        case let .parsed(head, consumed):
            let remaining = httpBuffer.dropFirst(consumed)
            httpBuffer.removeAll(keepingCapacity: false)
            handleHTTPRequest(head, trailingData: Data(remaining))
        }
    }

    private func handleHTTPRequest(_ head: HTTPRequestHead, trailingData: Data) {
        if (head.path == "/ws" || head.path == "/") && head.isWebSocketUpgrade {
            guard HTTPParser.isAllowedWebSocketOrigin(request: head) else {
                sendHTTPAndClose(status: 403, reason: "Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Origin not allowed".utf8))
                return
            }
            guard let key = head.headers["sec-websocket-key"] else {
                sendHTTPAndClose(status: 400, reason: "Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Missing Sec-WebSocket-Key".utf8))
                return
            }
            isWebSocket = true
            let upgrade = WebSocketCodec.buildUpgradeResponse(clientKey: key)
            sendRaw(upgrade)
            if !trailingData.isEmpty {
                processWebSocketData(trailingData)
            }
            return
        }

        guard head.method == "GET" || head.method == "HEAD" else {
            sendHTTPAndClose(status: 405, reason: "Method Not Allowed", contentType: "text/plain; charset=utf-8", body: Data("Method Not Allowed".utf8))
            return
        }

        if head.path == "/health" {
            let body = Data("{\"ok\":true}".utf8)
            sendHTTPAndClose(status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: head.method == "HEAD" ? Data() : body)
            return
        }

        serveStaticAsset(path: head.path, headOnly: head.method == "HEAD")
    }

    private func serveStaticAsset(path: String, headOnly: Bool) {
        let mapped: (file: String, mime: String, cache: String)?
        switch path {
        case "/", "/index.html":
            mapped = ("index.html", "text/html; charset=utf-8", "no-store")
        case "/style.css":
            mapped = ("style.css", "text/css; charset=utf-8", "no-store")
        case "/app.js":
            mapped = ("app.js", "application/javascript; charset=utf-8", "no-store")
        case "/manifest.webmanifest":
            mapped = ("manifest.webmanifest", "application/manifest+json; charset=utf-8", "no-store")
        case "/icon.svg":
            mapped = ("icon.svg", "image/svg+xml", "public, max-age=3600")
        case "/apple-touch-icon.png", "/icon-192.png":
            mapped = ("apple-touch-icon.png", "image/png", "public, max-age=3600")
        default:
            mapped = nil
        }

        guard let asset = mapped else {
            sendHTTPAndClose(status: 404, reason: "Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
            return
        }

        let fileURL = webRootURL.appendingPathComponent(asset.file)
        guard let body = try? Data(contentsOf: fileURL) else {
            sendHTTPAndClose(status: 404, reason: "Not Found", contentType: "text/plain; charset=utf-8", body: Data("Asset Missing".utf8))
            return
        }

        let response = HTTPParser.buildHTTPResponse(
            status: 200,
            reason: "OK",
            contentType: asset.mime,
            body: headOnly ? Data() : body,
            cacheControl: asset.cache
        )
        sendRaw(response) { [weak self] in
            self?.close()
        }
    }

    private func sendHTTPAndClose(status: Int, reason: String, contentType: String, body: Data) {
        let response = HTTPParser.buildHTTPResponse(status: status, reason: reason, contentType: contentType, body: body)
        sendRaw(response) { [weak self] in
            self?.close()
        }
    }

    private func processWebSocketData(_ chunk: Data) {
        wsCodec.append(chunk)
        while !isClosed {
            switch wsCodec.nextFrame() {
            case .incomplete:
                return
            case .protocolError:
                close()
                return
            case let .frame(frame):
                switch frame.opcode {
                case .text, .binary:
                    do {
                        let message = try ProtocolCodec.decodeClientMessage(from: frame.payload)
                        onMessage(id, message)
                    } catch {
                        let errPayload = ProtocolCodec.encodeServerMessage(.error(code: "bad_message", message: "Invalid message"))
                        sendRaw(WebSocketCodec.encodeServerFrame(opcode: .text, payload: errPayload))
                    }
                case .ping:
                    sendRaw(WebSocketCodec.encodeServerFrame(opcode: .pong, payload: frame.payload))
                case .pong:
                    break
                case .close:
                    sendRaw(WebSocketCodec.encodeServerFrame(opcode: .close, payload: Data())) { [weak self] in
                        self?.close()
                    }
                    return
                case .continuation:
                    break
                }
            }
        }
    }
}
