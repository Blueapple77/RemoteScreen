import Foundation
import Darwin

public struct DiscoveredHost: Sendable, Equatable, Identifiable {
    public let name: String
    public let ip: String
    public let port: Int
    public let fingerprint: String
    public let platform: String?
    public var id: String { "\(ip):\(port)" }
}

/// UDP vysílání na port 47801 – server odpoví `DiscoveryReply` JSON.
/// Blokující; volejte z pozadí (`Task.detached`).
public func rsDiscover(timeout: TimeInterval = 2.0) -> [DiscoveredHost] {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { return [] }
    defer { close(fd) }

    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(RSProtocolInfo.discoveryPort).bigEndian
    addr.sin_addr = in_addr(s_addr: INADDR_BROADCAST.bigEndian)

    let request = Data(RSProtocolInfo.discoveryRequest.utf8)
    let sent = request.withUnsafeBytes { ptr -> Int in
        withUnsafePointer(to: &addr) { ap in
            ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                sendto(fd, ptr.baseAddress, request.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    guard sent > 0 else { return [] }

    var hosts: [String: DiscoveredHost] = [:]
    let deadline = Date().addingTimeInterval(timeout)
    var buf = [UInt8](repeating: 0, count: 4096)

    // krátký recv timeout → smyčka může včas skončit
    var tv = timeval(tv_sec: 0, tv_usec: 200_000)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    while Date() < deadline {
        var from = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) { fp -> Int in
            fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                recvfrom(fd, &buf, buf.count, 0, sa, &len)
            }
        }
        guard n > 0 else { continue } // EAGAIN → zkusit znovu do deadline
        guard let reply = try? RSJson.decoder.decode(DiscoveryReplyDTO.self, from: Data(buf[0..<n])) else { continue }

        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var sinAddr = from.sin_addr
        guard inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
        let ip = String(cString: ipBuf)
        hosts[ip] = DiscoveredHost(name: reply.name, ip: ip, port: reply.port,
                                   fingerprint: reply.fingerprint, platform: reply.platform)
    }
    return Array(hosts.values).sorted { $0.name < $1.name }
}
