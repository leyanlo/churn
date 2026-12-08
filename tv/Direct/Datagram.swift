import Foundation
import Network

extension NWEndpoint {
    var ipBytes: Data? {
        switch self {
        case .hostPort(.ipv4(let ip), _): return ip.rawValue
        case .hostPort(.ipv6(let ip), _): return ip.rawValue
        default: return nil
        }
    }
}

// Use the TCP connection's actual peer and local interface for all three UDP sockets.
// Ignore addresses in the session description and never send to arbitrary hosts.
final class Datagram {
    private let fd: Int32
    private let reader: DispatchSourceRead
    private let peer: Data
    private var destination: sockaddr_storage
    let port: UInt16
    var handle: (Data) -> Void = { _ in }

    init(local: NWEndpoint, remote: NWEndpoint, destinationPort: UInt16, queue: DispatchQueue) throws {
        guard let ip = remote.ipBytes, let localIP = local.ipBytes, ip.count == localIP.count else {
            throw ReceiverError.transport
        }
        peer = ip
        destination = try Self.address(remote, port: destinationPort)
        var address = try Self.address(local, port: 0)
        let socket = Darwin.socket(Int32(address.ss_family), SOCK_DGRAM, 0)
        guard socket >= 0 else { throw ReceiverError.transport }
        var len = socklen_t(address.ss_len)
        let ok = withUnsafeMutablePointer(to: &address) { storage in
            storage.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, len) == 0 && getsockname(socket, $0, &len) == 0
            }
        }
        guard ok, fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            close(socket)
            throw ReceiverError.transport
        }
        fd = socket
        port = withUnsafeBytes(of: address) { $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self).bigEndian }
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        reader.setCancelHandler { close(socket) }
        reader.resume()
    }

    deinit { reader.cancel() }

    private static func address(_ endpoint: NWEndpoint, port: UInt16) throws -> sockaddr_storage {
        var result = sockaddr_storage()
        switch endpoint {
        case .hostPort(.ipv4(let ip), _):
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout.size(ofValue: addr))
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            withUnsafeMutableBytes(of: &addr.sin_addr) { $0.copyBytes(from: ip.rawValue) }
            withUnsafeMutableBytes(of: &result) { $0.storeBytes(of: addr, as: sockaddr_in.self) }
        case .hostPort(.ipv6(let ip), _):
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout.size(ofValue: addr))
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            addr.sin6_scope_id = UInt32(ip.interface?.index ?? 0)
            withUnsafeMutableBytes(of: &addr.sin6_addr) { $0.copyBytes(from: ip.rawValue) }
            withUnsafeMutableBytes(of: &result) { $0.storeBytes(of: addr, as: sockaddr_in6.self) }
        default: throw ReceiverError.transport
        }
        return result
    }

    private func drain() {
        var bytes = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<32 {
            var address = sockaddr_storage()
            var length = socklen_t(MemoryLayout.size(ofValue: address))
            let count = withUnsafeMutablePointer(to: &address) { storage in
                storage.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &bytes, 8192, 0, $0, &length)
                }
            }
            if count < 0 { return }
            let matches = withUnsafeBytes(of: address) { raw in
                switch Int32(address.ss_family) {
                case AF_INET: return raw[4..<8].elementsEqual(peer)
                case AF_INET6: return raw[8..<24].elementsEqual(peer)
                default: return false
                }
            }
            if matches && count > 0 && count < bytes.count { handle(Data(bytes.prefix(count))) }
        }
    }

    func send(_ bytes: [UInt8]) {
        let length = socklen_t(destination.ss_len)
        _ = withUnsafePointer(to: &destination) { storage in
            storage.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, length)
            }
        }
    }
}
