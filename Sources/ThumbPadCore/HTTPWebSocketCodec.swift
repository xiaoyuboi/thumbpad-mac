import CryptoKit
import Foundation

public struct HTTPRequestHead: Sendable, Equatable {
    public let method: String
    public let target: String
    public let path: String
    public let headers: [String: String] // lowercased keys

    public init(method: String, target: String, path: String, headers: [String: String]) {
        self.method = method
        self.target = target
        self.path = path
        self.headers = headers
    }

    public var isWebSocketUpgrade: Bool {
        let upgrade = headers["upgrade"]?.lowercased() ?? ""
        let connection = headers["connection"]?.lowercased() ?? ""
        return upgrade == "websocket"
            && connection.contains("upgrade")
            && headers["sec-websocket-key"] != nil
    }
}

public enum HTTPParseResult: Sendable, Equatable {
    case incomplete
    case parsed(HTTPRequestHead, consumedBytes: Int)
    case invalid
}

public enum HTTPParser {
    public static let maxHeaderBytes = 16 * 1024

    public static func parseRequestHead(from buffer: Data) -> HTTPParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes ? .invalid : .incomplete
        }
        let headerData = buffer[..<range.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .invalid
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return .invalid }

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                headers[key] = value
            }
        }

        let consumed = buffer.distance(from: buffer.startIndex, to: range.upperBound)
        return .parsed(HTTPRequestHead(method: method, target: target, path: path, headers: headers), consumedBytes: consumed)
    }

    /// Same-origin check for WebSocket upgrade to block Cross-Site WebSocket Hijacking (CSWSH).
    public static func isAllowedWebSocketOrigin(request: HTTPRequestHead) -> Bool {
        guard let origin = request.headers["origin"], !origin.isEmpty else {
            // Non-browser native clients may omit Origin.
            return true
        }
        guard let originURL = URL(string: origin),
              let originHost = originURL.host?.lowercased(),
              let hostHeader = request.headers["host"]?.lowercased() else {
            return false
        }
        let requestHost = stripPort(from: hostHeader)
        return originHost == requestHost
    }

    public static func buildHTTPResponse(
        status: Int,
        reason: String,
        contentType: String,
        body: Data,
        cacheControl: String = "no-store"
    ) -> Data {
        var header = "HTTP/1.1 \(status) \(reason)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: \(cacheControl)\r\n"
        header += "Connection: close\r\n"
        header += "\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    private static func stripPort(from hostHeader: String) -> String {
        if hostHeader.hasPrefix("[") {
            if let endBracket = hostHeader.firstIndex(of: "]") {
                return String(hostHeader[hostHeader.index(after: hostHeader.startIndex)..<endBracket])
            }
            return hostHeader
        }
        return hostHeader.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostHeader
    }
}

public enum WebSocketOpcode: UInt8, Sendable, Equatable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct WebSocketFrame: Sendable, Equatable {
    public let opcode: WebSocketOpcode
    public let payload: Data

    public init(opcode: WebSocketOpcode, payload: Data) {
        self.opcode = opcode
        self.payload = payload
    }
}

public enum WebSocketDecodeResult: Sendable, Equatable {
    case frame(WebSocketFrame)
    case incomplete
    case protocolError(String)
}

public struct WebSocketCodec: Sendable {
    private static let magicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    private let maxPayloadBytes: Int
    private var buffer = Data()
    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedPayload = Data()

    public init(maxPayloadBytes: Int = ProtocolCodec.maxFrameBytes) {
        self.maxPayloadBytes = maxPayloadBytes
    }

    public static func acceptKey(for clientKey: String) -> String {
        let combined = clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + magicGUID
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    public static func buildUpgradeResponse(clientKey: String) -> Data {
        let accept = acceptKey(for: clientKey)
        let response =
            "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(accept)\r\n" +
            "\r\n"
        return Data(response.utf8)
    }

    public static func encodeServerFrame(opcode: WebSocketOpcode, payload: Data) -> Data {
        var out = Data()
        out.append(0x80 | opcode.rawValue)
        let length = payload.count
        if length < 126 {
            out.append(UInt8(length))
        } else if length <= 65535 {
            out.append(126)
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
        } else {
            out.append(127)
            let len64 = UInt64(length)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        out.append(payload)
        return out
    }

    public mutating func append(_ chunk: Data) {
        buffer.append(chunk)
    }

    public mutating func nextFrame() -> WebSocketDecodeResult {
        while true {
            guard buffer.count >= 2 else { return .incomplete }
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.startIndex + 1]

            let fin = (b0 & 0x80) != 0
            let rsv = b0 & 0x70
            if rsv != 0 { return .protocolError("Non-zero RSV bits") }

            guard let opcode = WebSocketOpcode(rawValue: b0 & 0x0F) else {
                return .protocolError("Unsupported opcode")
            }

            let masked = (b1 & 0x80) != 0
            // RFC 6455 requires client-to-server frames to be masked.
            if !masked {
                return .protocolError("Client frame must be masked")
            }

            var cursor = 2
            var payloadLen = Int(b1 & 0x7F)
            if payloadLen == 126 {
                guard buffer.count >= 4 else { return .incomplete }
                payloadLen = (Int(buffer[buffer.startIndex + 2]) << 8) | Int(buffer[buffer.startIndex + 3])
                cursor = 4
            } else if payloadLen == 127 {
                guard buffer.count >= 10 else { return .incomplete }
                var len64: UInt64 = 0
                for i in 0..<8 {
                    len64 = (len64 << 8) | UInt64(buffer[buffer.startIndex + 2 + i])
                }
                if len64 > UInt64(maxPayloadBytes) {
                    return .protocolError("Payload exceeds limit")
                }
                payloadLen = Int(len64)
                cursor = 10
            }

            if payloadLen > maxPayloadBytes {
                return .protocolError("Payload exceeds limit")
            }

            let totalFrameBytes = cursor + 4 + payloadLen
            guard buffer.count >= totalFrameBytes else { return .incomplete }

            let maskStart = buffer.startIndex + cursor
            let mask0 = buffer[maskStart]
            let mask1 = buffer[maskStart + 1]
            let mask2 = buffer[maskStart + 2]
            let mask3 = buffer[maskStart + 3]

            var unmasked = Data(count: payloadLen)
            unmasked.withUnsafeMutableBytes { dstRaw in
                buffer.withUnsafeBytes { srcRaw in
                    let src = srcRaw.bindMemory(to: UInt8.self)
                    let dst = dstRaw.bindMemory(to: UInt8.self)
                    let masks: (UInt8, UInt8, UInt8, UInt8) = (mask0, mask1, mask2, mask3)
                    let offset = cursor + 4
                    for i in 0..<payloadLen {
                        let m: UInt8
                        switch i & 3 {
                        case 0: m = masks.0
                        case 1: m = masks.1
                        case 2: m = masks.2
                        default: m = masks.3
                        }
                        dst[i] = src[offset + i] ^ m
                    }
                }
            }

            buffer.removeFirst(totalFrameBytes)

            // Control frames may be interleaved and cannot be fragmented.
            let isControl = opcode.rawValue >= 0x8
            if isControl {
                if !fin || payloadLen > 125 {
                    return .protocolError("Invalid control frame")
                }
                return .frame(WebSocketFrame(opcode: opcode, payload: unmasked))
            }

            if opcode == .continuation {
                guard let activeOpcode = fragmentedOpcode else {
                    return .protocolError("Unexpected continuation frame")
                }
                if fragmentedPayload.count + unmasked.count > maxPayloadBytes {
                    return .protocolError("Fragmented message exceeds limit")
                }
                fragmentedPayload.append(unmasked)
                if fin {
                    let complete = fragmentedPayload
                    fragmentedOpcode = nil
                    fragmentedPayload = Data()
                    return .frame(WebSocketFrame(opcode: activeOpcode, payload: complete))
                }
                continue
            } else {
                if fragmentedOpcode != nil {
                    return .protocolError("New data frame while fragmented message pending")
                }
                if fin {
                    return .frame(WebSocketFrame(opcode: opcode, payload: unmasked))
                } else {
                    fragmentedOpcode = opcode
                    fragmentedPayload = unmasked
                    continue
                }
            }
        }
    }
}
