import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation

struct NetworkEndpoints: Sendable, Equatable {
    let lanIP: String?
    let bonjourHost: String
}

enum NetworkAddresses {
    static func discover() -> NetworkEndpoints {
        let interfaces = scanIPv4Interfaces()
        let lanIP = pickBestLANIP(from: interfaces)
        let bonjourHost = ProcessInfo.processInfo.hostName
        return NetworkEndpoints(
            lanIP: lanIP,
            bonjourHost: bonjourHost
        )
    }

    static func generateQRCode(for string: String, dimension: CGFloat = 200) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let scaleX = dimension / outputImage.extent.size.width
        let scaleY = dimension / outputImage.extent.size.height
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
    }

    private struct InterfaceIP {
        let name: String
        let ip: String
    }

    private static func scanIPv4Interfaces() -> [InterfaceIP] {
        var result: [InterfaceIP] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return result
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ipLength = hostname.firstIndex(of: 0) ?? hostname.count
                    let ip = String(decoding: hostname.prefix(ipLength).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.hasPrefix("169.254.") {
                        result.append(InterfaceIP(name: name, ip: ip))
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    private static func pickBestLANIP(from interfaces: [InterfaceIP]) -> String? {
        let lanOnly = interfaces.filter { !isCGNATAddress($0.ip) }
        if let en0 = lanOnly.first(where: { $0.name == "en0" }) {
            return en0.ip
        }
        if let en = lanOnly.first(where: { $0.name.hasPrefix("en") }) {
            return en.ip
        }
        return lanOnly.first?.ip
    }

    private static func isCGNATAddress(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127
    }
}
