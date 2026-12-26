import Foundation

/// Connects `kiwari mcp` to the running app through a Unix socket that only the
/// current user can open. No network port is involved.
public enum LiveLink {
    public static var folder: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kiwari") }
    public static var path: String { ProcessInfo.processInfo.environment["KIWARI_SOCKET"] ?? folder.appendingPathComponent("live.sock").path }

    private static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return a
    }
    private static func with<T>(_ a: sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        var a = a
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    /// Socket to the app, or nil when it is not running.
    public static func connect(_ path: String = path) -> FileHandle? {
        guard let a = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard with(a, { Darwin.connect(fd, $0, $1) }) == 0 else { close(fd); return nil }
        var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Accepts agents until the process ends. False when another app instance already listens.
    public static func listen(host: any ModelHost, path: String = path, onChange: @escaping @Sendable (Int) -> Void = { _ in }) -> Bool {
        if connect(path) != nil { return false }
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        guard let a = address(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let mask = umask(0o177)
        let bound = with(a) { bind(fd, $0, $1) }
        umask(mask)
        guard bound == 0, Darwin.listen(fd, 8) == 0 else { close(fd); return false }
        let count = Counter(onChange), names = Names()
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; break }
                var on: Int32 = 1; setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                let h = FileHandle(fileDescriptor: c, closeOnDealloc: true)
                Task {
                    await count.add(1)
                    await Server(host: host, names: names).serve(input: h, output: h)
                    await count.add(-1)
                }
            }
        }
        return true
    }
    private actor Counter {
        var n = 0; let f: @Sendable (Int) -> Void
        init(_ f: @escaping @Sendable (Int) -> Void) { self.f = f }
        func add(_ d: Int) { n += d; f(n) }
    }

    /// Copies stdin to the app and back until either side closes.
    public static func bridge(_ app: FileHandle) {
        @Sendable func pump(_ a: Int32, _ b: Int32) {
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(a, &buf, buf.count)
                if n <= 0 { return }
                var off = 0
                while off < n { let w = write(b, Array(buf[off..<n]), n - off); if w <= 0 { return }; off += w }
            }
        }
        let fd = app.fileDescriptor
        Thread.detachNewThread { pump(0, fd); shutdown(fd, SHUT_WR) }
        pump(fd, 1)
    }
}
