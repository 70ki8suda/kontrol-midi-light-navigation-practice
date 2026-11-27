import Darwin
import Foundation

/// Thin blocking wrapper around an AF_UNIX stream socket.
public final class UnixSocket: @unchecked Sendable {
    public let fd: Int32
    private let writeLock = NSLock()
    private var closed = false
    private let closeLock = NSLock()

    init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    // The descriptor is released only when the last reference goes away, so a reader thread that
    // still holds this object can never end up reading a re-used descriptor number.
    deinit { Darwin.close(fd) }

    private static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw ODRError.socketUnavailable("path too long: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    public static func connect(path: String, timeout: TimeInterval) throws -> UnixSocket {
        guard FileManager.default.fileExists(atPath: path) else { throw ODRError.socketUnavailable("\(path) does not exist") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ODRError.io("socket(): \(String(cString: strerror(errno)))") }
        let sock = UnixSocket(fd: fd)
        sock.setTimeout(timeout)
        var addr = try address(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { throw ODRError.socketUnavailable("connect(): \(String(cString: strerror(errno)))") }
        return sock
    }

    /// Listening socket (used by tests to emulate the service).
    public static func listen(path: String) throws -> UnixSocket {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ODRError.io("socket()") }
        let sock = UnixSocket(fd: fd)
        var addr = try address(path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, Darwin.listen(fd, 4) == 0 else { throw ODRError.io("bind/listen: \(String(cString: strerror(errno)))") }
        return sock
    }

    public func accept() throws -> UnixSocket {
        let client = Darwin.accept(fd, nil, nil)
        guard client >= 0 else { throw ODRError.io("accept(): \(String(cString: strerror(errno)))") }
        return UnixSocket(fd: client)
    }

    public func setTimeout(_ seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes all bytes atomically with respect to other writers.
    public func writeAll(_ bytes: [UInt8]) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
            }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN { throw ODRError.timeout }
                throw ODRError.io("write(): \(String(cString: strerror(errno)))")
            }
            sent += n
        }
    }

    /// Returns available bytes; empty array means the peer closed. Throws `.timeout` on receive timeout.
    public func readSome(max: Int = 65536) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, max) }
            if n > 0 { return Array(buffer[0..<n]) }
            if n == 0 { return [] }
            if errno == EINTR { continue }
            if errno == EAGAIN { throw ODRError.timeout }
            throw ODRError.io("read(): \(String(cString: strerror(errno)))")
        }
    }

    public func readExactly(_ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            let chunk = try readSome(max: count - out.count)
            if chunk.isEmpty { throw ODRError.io("connection closed") }
            out += chunk
        }
        return out
    }

    /// Shuts the connection down (wakes blocked readers). The descriptor itself is freed in `deinit`.
    public func close() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
    }
}
