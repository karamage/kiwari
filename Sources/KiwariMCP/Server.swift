import Foundation
import KiwariCore

/// JSON-RPC side of the Model Context Protocol. Speaks the stateless 2026-07-28
/// revision and the older handshake revisions on the same connection.
public struct Server: Sendable {
    public static let modern = "2026-07-28"
    public static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    let session: Session
    public init(host: any ModelHost) { session = Session(host: host) }
    init(host: any ModelHost, names: Names) { session = Session(host: host, names: names) }

    /// Handles one message. Nil for notifications.
    public func handle(_ data: Data) async -> Data? {
        guard let m = JSON.parse(data) else { return error(.null, -32700, "Parse error") }
        guard let method = m["method"]?.string else { return m["id"] == nil ? error(.null, -32600, "Invalid request") : nil }
        guard let id = m["id"], id != .null else { return nil }
        let params = m["params"] ?? [:], meta = params["_meta"]
        let version = meta?["io.modelcontextprotocol/protocolVersion"]?.string
        if let v = version, v != Self.modern {
            return JSON.object(["jsonrpc": "2.0", "id": id, "error": ["code": -32022, "message": "Unsupported protocol version", "data": ["supported": .array(([Self.modern] + Self.legacy).map { .string($0) }), "requested": .string(v)]]]).line
        }
        if version != nil { await session.identify(meta?["io.modelcontextprotocol/clientInfo"]) }
        let info: JSON = ["name": "kiwari", "title": "Kiwari", "version": .string(kiwariVersion)]

        func ok(_ r: [String: JSON], cache: Bool = false) -> Data {
            var r = r
            if version != nil {
                r["resultType"] = "complete"
                r["_meta"] = ["io.modelcontextprotocol/serverInfo": info]
                if cache { r["ttlMs"] = 300_000; r["cacheScope"] = "public" }
            }
            return JSON.object(["jsonrpc": "2.0", "id": id, "result": .object(r)]).line
        }
        switch method {
        case "server/discover":
            return ok(["supportedVersions": [.string(Self.modern)], "capabilities": ["tools": [:]], "instructions": .string(Guide.instructions)], cache: true)
        case "initialize":
            await session.identify(params["clientInfo"])
            let want = params["protocolVersion"]?.string ?? ""
            return ok(["protocolVersion": .string(Self.legacy.contains(want) ? want : Self.legacy[0]), "capabilities": ["tools": [:]], "serverInfo": info, "instructions": .string(Guide.instructions)])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": .array(Tools.all.map(\.json))], cache: true)
        case "tools/call":
            guard let name = params["name"]?.string, Tools.all.contains(where: { $0.name == name }) else { return error(id, -32602, "Unknown tool: \(params["name"]?.string ?? "")") }
            do {
                let c = try await session.call(name, params["arguments"] ?? [:])
                return ok(["content": .array(c.map { switch $0 {
                    case .text(let t): ["type": "text", "text": .string(t)]
                    case .image(let d): ["type": "image", "mimeType": "image/png", "data": .string(d.base64EncodedString())]
                } }), "isError": false])
            } catch {
                // Tool errors go to the model as text, so it can correct itself.
                let text: String = switch error {
                case let e as Workspace.Rejected: "rejected, nothing changed:\n" + e.text
                case let e as HostError: e.message
                default: "\(error)"
                }
                return ok(["content": [["type": "text", "text": .string(text)]], "isError": true])
            }
        default: return error(id, -32601, "Method not found: \(method)")
        }
    }
    private func error(_ id: JSON, _ code: Int, _ m: String) -> Data {
        JSON.object(["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(m)]]).line
    }

    /// Serves newline-delimited messages until the input closes. Requests are answered in
    /// order, except `review wait`, which must not hold up the others.
    public func serve(input: FileHandle, output: FileHandle) async {
        let out = LineWriter(output)
        for await line in input.lineStream() where !line.isEmpty {
            if line.range(of: Data("\"wait\"".utf8)) != nil {
                Task { if let r = await handle(line) { await out.write(r) } }
            } else if let r = await handle(line) { await out.write(r) }
        }
        await session.close()
    }
}

/// Keeps agents apart when two of the same kind are connected at once: the second
/// becomes "Claude Code 2" and gets a proposal of its own. A name is free again as soon
/// as its agent leaves, so one that reconnects continues where it was.
actor Names {
    private var taken: Set<String> = []
    func claim(_ base: String) -> String {
        var n = base, i = 2
        while !taken.insert(n).inserted { n = "\(base) \(i)"; i += 1 }
        return n
    }
    func release(_ base: String, _ name: String) { taken.remove(name) }
}

actor LineWriter {
    private let handle: FileHandle
    init(_ h: FileHandle) { handle = h }
    func write(_ d: Data) { try? handle.write(contentsOf: d + Data([10])) }
}

extension FileHandle {
    public func lines() -> AsyncStream<Data> { lineStream() }
    /// Blocking reads on a private thread, delivered as whole lines.
    func lineStream() -> AsyncStream<Data> {
        let fd = fileDescriptor
        return AsyncStream { c in
            Thread.detachNewThread {
                var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = Darwin.read(fd, &chunk, chunk.count)
                    if n < 0, errno == EINTR { continue }
                    if n <= 0 { break }
                    buffer.append(contentsOf: chunk[0..<n])
                    while let i = buffer.firstIndex(of: 10) {
                        c.yield(Data(buffer[buffer.startIndex..<i]))
                        buffer = Data(buffer[(i + 1)...])
                    }
                    // A client that never sends a newline does not get to fill memory.
                    if buffer.count > 32 << 20 { break }
                }
                if !buffer.isEmpty { c.yield(buffer) }
                c.finish()
            }
        }
    }
}
