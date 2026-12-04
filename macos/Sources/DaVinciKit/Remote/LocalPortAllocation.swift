import Darwin
import Foundation

/// Chooses a local port for the listening end of an SSH forward.
///
/// A protocol lets checks describe a port conflict without opening sockets.
/// The system implementation asks the kernel whether the exact address the
/// forward will use — `127.0.0.1` — can be bound.
public protocol LocalPortAllocating: Sendable {
    func isAvailable(_ port: UInt16) -> Bool
    func allocateEphemeral() -> UInt16?
}

extension LocalPortAllocating {
    /// Prefer the remote service's own port so the address shown to the person
    /// stays familiar. When it is taken or privileged, ask the kernel for a
    /// free high port instead.
    public func select(preferred: UInt16) -> UInt16? {
        if preferred >= 1_024, isAvailable(preferred) {
            return preferred
        }
        return allocateEphemeral()
    }
}

public struct SystemLocalPortAllocator: LocalPortAllocating {
    public init() {}

    public func isAvailable(_ port: UInt16) -> Bool {
        guard port >= 1_024 else { return false }
        return withLoopbackSocket { descriptor -> Bool? in
            bindLoopback(descriptor, port: port) == 0 ? true : nil
        } ?? false
    }

    public func allocateEphemeral() -> UInt16? {
        withLoopbackSocket { descriptor in
            guard bindLoopback(descriptor, port: 0) == 0 else { return nil }

            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let result = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(descriptor, $0, &length)
                }
            }
            guard result == 0 else { return nil }
            let port = UInt16(bigEndian: address.sin_port)
            return port > 0 ? port : nil
        }
    }

    private func withLoopbackSocket<T>(_ body: (Int32) -> T?) -> T? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return body(descriptor)
    }

    private func bindLoopback(_ descriptor: Int32, port: UInt16) -> Int32 {
        var reuse: Int32 = 1
        setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuse,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)

        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
