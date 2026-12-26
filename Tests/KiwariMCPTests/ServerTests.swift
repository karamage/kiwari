import Foundation
import Testing
import KiwariCore
@testable import KiwariMCP

/// Stands in for the app: a workspace with a person in front of it.
actor FakeApp: ModelHost {
    var workspace: Workspace
    var shown: [String] = []
    init(_ s: String) throws { workspace = Workspace(try Document(source: s)) }
    func access<T: Sendable>(_ body: @Sendable (inout Workspace) throws -> T) throws -> T { try body(&workspace) }
    func humanContext() -> HumanContext? { HumanContext(selection: ["S"], level: "L1", view: "plan", file: nil) }
    func show(_ ids: [String], message: String, from author: Author) { shown = ids }
    func exportFolder() -> URL { FileManager.default.temporaryDirectory }
    func open(_ path: String) throws -> String { throw HostError("no") }
}

struct Client {
    let server: Server
    func call(_ tool: String, _ args: JSON = [:]) async -> (text: String, isError: Bool) {
        let m: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": args]]
        let r = JSON.parse(await server.handle(m.line)!)!["result"]!
        return (r["content"]!.array!.compactMap { $0["text"]?.string }.joined(separator: "\n"), r["isError"]!.bool!)
    }
    func raw(_ s: String) async -> JSON? { await server.handle(Data(s.utf8)).flatMap(JSON.parse) }
}

@Suite struct ServerTests {
    @Test func speaksBothProtocolGenerations() async throws {
        let c = Client(server: Server(host: try FakeApp(Templates.starter)))
        let old = await c.raw(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"claude-code"}}}"#)
        #expect(old?["id"] == "a" && old?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(await c.raw(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"x"}}"#
        let new = await c.raw(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{\#(meta)}}"#)
        #expect(new?["result"]?["resultType"] == "complete" && new?["result"]?["ttlMs"] != nil)
        #expect(new?["result"]?["tools"]?.array?.count == Tools.all.count)
        let bad = await c.raw(#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#)
        #expect(bad?["error"]?["code"] == -32022)
        #expect(await c.raw("nope")?["error"]?["code"] == -32700)
        #expect(await c.raw(#"{"jsonrpc":"2.0","id":4,"method":"nope"}"#)?["error"]?["code"] == -32601)
    }
    @Test func proposalLoopWithAPerson() async throws {
        let app = try FakeApp(Templates.starter), c = Client(server: Server(host: app))
        let r = await c.call("edit", ["script": "set S thickness=180", "message": "thicker south wall"])
        #expect(r.text.contains("proposal P1") && !r.isError)
        #expect(await app.workspace.document["S"]?["thickness"] == .number(150), "main is untouched until a person accepts")
        #expect(await c.call("read", ["ids": ["S"]]).text.contains("thickness=180"), "the agent sees its own proposal")
        #expect(await c.call("history", ["action": "undo"]).isError)
        _ = await c.call("review", ["action": "submit", "text": "done"])
        async let answer = c.call("review", ["action": "wait"])
        try await Task.sleep(for: .milliseconds(100))
        try await app.access { $0.requestChanges("P1", "Try 200", by: Author("Aki")) }
        #expect(await answer.text.contains("Aki: Try 200"))
        _ = await c.call("edit", ["script": "set S thickness=200", "message": "as asked"])
        #expect(await app.workspace.proposals.count == 1, "feedback continues the same proposal")
    }
    @Test func mistakesComeBackAsText() async throws {
        let c = Client(server: Server(host: try FakeApp(Templates.starter)))
        let r = await c.call("edit", ["script": "door D9 in=NOPE at=1", "message": "x"])
        #expect(r.isError && r.text.contains("nothing changed") && r.text.contains("NOPE"))
        #expect(await c.call("edit").isError)
        #expect(await c.call("render", ["view": "nonsense"]).isError)
        let s = await c.call("edit", ["script": "set WN1 at=99999", "message": "x"])
        #expect(s.text.contains("G104") && s.text.contains("fix: set WN1"))
    }
    @Test func contextAndShow() async throws {
        let app = try FakeApp(Templates.starter), c = Client(server: Server(host: app))
        #expect(await c.call("context").text.contains("wall S level=L1"))
        _ = await c.call("show", ["ids": ["D1"], "message": "here"])
        #expect(await app.shown == ["D1"])
        #expect(await c.call("show", ["ids": ["ZZ"]]).isError)
    }
    @Test func exportsCannotLeaveTheFolder() async throws {
        let c = Client(server: Server(host: try FakeApp(Templates.starter)))
        let r = await c.call("export", ["format": "glb", "name": "../../kiwari-test"])
        let path = r.text.components(separatedBy: " (")[0]
        #expect(URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL)
        try? FileManager.default.removeItem(atPath: path)
        #expect(await c.call("export", ["format": "kiwari"]).isError)
    }
    @Test func fileHostSavesAndNoticesOutsideEdits() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("kiwari-\(UUID().uuidString).kiwari").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let c = Client(server: Server(host: try FileHost()))
        #expect(await c.call("read").isError)
        #expect(await c.call("open", ["path": "/etc/passwd"]).isError)
        _ = await c.call("open", ["path": .string(path)])
        _ = await c.call("edit", ["script": "level L1", "message": "start"])
        #expect(try String(contentsOfFile: path, encoding: .utf8).contains("level L1"))
        try "level L1\nlevel L9 elevation=3000\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: path)
        #expect(await c.call("read").text.contains("L9"))
    }
    @Test func twinsGetSeparateProposals() async throws {
        let app = try FakeApp(Templates.starter), names = Names()
        let hello = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"claude-code"}}}"#
        let a = Client(server: Server(host: app, names: names)), b = Client(server: Server(host: app, names: names))
        _ = await a.raw(hello); _ = await b.raw(hello)
        _ = await a.call("edit", ["script": "set S thickness=180", "message": "a"]); _ = await b.call("edit", ["script": "set E thickness=180", "message": "b"])
        #expect(await app.workspace.proposals.map(\.author.name) == ["Claude Code", "Claude Code 2"])
        await a.server.session.close()
        let again = Client(server: Server(host: app, names: names)); _ = await again.raw(hello)
        _ = await again.call("edit", ["script": "set W thickness=180", "message": "c"])
        #expect(await app.workspace.proposals.map { $0.changes.count } == [2, 1], "a returning agent continues its proposal")
    }
    @Test func liveLinkRoundTrip() async throws {
        let path = "/tmp/kiwari-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        #expect(LiveLink.connect(path) == nil)
        #expect(LiveLink.listen(host: try FakeApp(Templates.starter), path: path))
        let h = try #require(LiveLink.connect(path))
        try h.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n".utf8))
        for await line in h.lineStream() { #expect(JSON.parse(line)?["id"] == 7); break }
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600)
    }
}
