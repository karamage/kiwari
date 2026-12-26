import Foundation
import Observation
import KiwariMCP

/// Drives the `claude` CLI already installed and signed in on this Mac, connected to
/// this window through the same MCP server any other agent would use. Built-in tools are
/// switched off, so it can touch the building and nothing else.
@MainActor @Observable final class AgentRunner {
    struct Entry: Identifiable {
        enum Role { case person, agent, tool, error }
        let id = UUID()
        var role: Role
        var text: String
        var detail: String?
    }
    private(set) var log: [Entry] = []
    private(set) var isRunning = false
    /// What the agent is doing this second, and the text it is typing.
    private(set) var activity = ""
    private(set) var typing = ""
    /// How long the agent may think. Quick keeps the conversation flowing.
    var effort = UserDefaults.standard.string(forKey: "effort") ?? "low" { didSet { UserDefaults.standard.set(effort, forKey: "effort") } }
    private var session: String?
    private var process: Process?
    var hasSession: Bool { session != nil }

    func clear() { stop(); log = []; session = nil }
    func stop() { process?.terminate() }

    static let brief = """
    You are the design partner inside Kiwari, a BIM editor. The person sees the plan and 3D view next to this chat and watches your edits appear as a proposal they can accept. \
    Work only through the kiwari tools. Start with guide if you have not read it in this session. Work in visible steps: several small edits rather than one huge one. \
    After editing, fix the problems the tool reports, look at a render, and correct what looks wrong. When done, call review with action submit and do not wait for the answer. \
    Reply briefly in the person's language; do not paste scripts into the chat.
    """

    func send(_ text: String, context: String = "") {
        guard !isRunning else { return }
        log.append(Entry(role: .person, text: text))
        isRunning = true
        let resume = session
        Task {
            activity = L("Starting…", "起動しています…")
            defer { isRunning = false; process = nil; typing = ""; activity = "" }
            guard let claude = await Self.locate("claude") else {
                log.append(Entry(role: .error, text: L("Claude Code was not found. Install it, sign in, and try again. Any other MCP agent can connect too: see Connect an agent.", "Claude Code が見つかりません。インストールしてサインインしてから、もう一度お試しください。ほかの MCP エージェントも「エージェントを接続」からつなげます。")))
                return
            }
            guard let tool = Self.bridge else { log.append(Entry(role: .error, text: "kiwari command line tool is missing from the app bundle")); return }
            let config: JSON = ["mcpServers": ["kiwari": ["command": .string(tool), "args": ["mcp"], "env": ["KIWARI_SOCKET": .string(LiveLink.path), "KIWARI_OWNER": .string("\(ProcessInfo.processInfo.processIdentifier)")]]]]
            var args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--mcp-config", String(decoding: config.line, as: UTF8.self), "--strict-mcp-config",
                        "--tools", "", "--allowedTools", "mcp__kiwari", "--append-system-prompt", Self.brief, "--effort", effort]
            args += Self.isolation()
            if let resume { args += ["--resume", resume] }
            await run(claude, args, prompt: text + context)
        }
    }

    /// The prompt goes through stdin: it may start with a dash, and `ps` should not show it.
    private func run(_ path: String, _ args: [String], prompt: String) async {
        let p = Process(), out = Pipe(), err = Pipe(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = out; p.standardError = err; p.standardInput = input
        // A neutral folder, so no project's own instructions leak in.
        try? FileManager.default.createDirectory(at: LiveLink.folder, withIntermediateDirectories: true)
        p.currentDirectoryURL = LiveLink.folder
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = [URL(fileURLWithPath: path).deletingLastPathComponent().path, env["PATH"] ?? "/usr/bin:/bin", "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        p.environment = env
        do { try p.run() } catch { log.append(Entry(role: .error, text: error.localizedDescription)); return }
        process = p
        signal(SIGPIPE, SIG_IGN)
        try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8)); try? input.fileHandleForWriting.close()
        let errors = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }
        var finished = false
        for await line in out.fileHandleForReading.lines() {
            guard let m = JSON.parse(line) else { continue }
            if let s = m["session_id"]?.string { session = s }
            switch m["type"]?.string {
            case "stream_event":
                let e = m["event"]
                switch e?["type"]?.string {
                case "content_block_start":
                    switch e?["content_block"]?["type"]?.string {
                    case "thinking": activity = L("Thinking…", "考えています…")
                    case "tool_use": activity = (e?["content_block"]?["name"]?.string ?? "").hasSuffix("edit") ? L("Writing an edit…", "編集内容を書いています…") : L("Using a tool…", "ツールを使っています…")
                    default: activity = ""; typing = ""
                    }
                case "content_block_delta": if let t = e?["delta"]?["text"]?.string { typing += t }
                default: break
                }
            case "assistant":
                typing = ""
                for c in m["message"]?["content"]?.array ?? [] {
                    if c["type"] == "text", let t = c["text"]?.string, !t.isEmpty { log.append(Entry(role: .agent, text: t)) }
                    if c["type"] == "tool_use", let n = c["name"]?.string { log.append(Self.describe(n, c["input"])) }
                }
            case "result":
                finished = true
                if m["is_error"]?.bool == true { log.append(Entry(role: .error, text: m["result"]?.string ?? m["subtype"]?.string ?? "error")) }
            default: break
            }
        }
        let e = String(decoding: await errors.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !finished {
            if p.isRunning { p.waitUntilExit() }
            log.append(Entry(role: .error, text: p.terminationReason == .uncaughtSignal ? L("Stopped", "停止しました") : (e.isEmpty ? L("The agent ended unexpectedly", "エージェントが途中で終了しました") : String(e.prefix(600)))))
        }
    }

    private static func describe(_ name: String, _ input: JSON?) -> Entry {
        let n = name.replacingOccurrences(of: "mcp__kiwari__", with: "")
        switch n {
        case "edit": return Entry(role: .tool, text: input?["message"]?.string ?? "edit", detail: input?["script"]?.string)
        case "render": return Entry(role: .tool, text: L("Looks at ", "確認: ") + (input?["view"]?.string ?? "view"))
        case "check": return Entry(role: .tool, text: L("Checks the model", "モデルを検査"))
        case "guide", "read", "context", "report": return Entry(role: .tool, text: L("Reads ", "参照: ") + (n == "read" ? L("the model", "モデル") : input?["name"]?.string ?? n))
        case "review": return Entry(role: .tool, text: L("Submits for review", "レビューに提出"), detail: input?["text"]?.string)
        case "show": return Entry(role: .tool, text: L("Points at ", "提示: ") + (input?["ids"]?.strings ?? []).joined(separator: " "))
        default: return Entry(role: .tool, text: n)
        }
    }

    /// Personal hooks, plugins, memories and advisors belong to coding sessions, not here.
    /// The chosen model is kept, and so are the settings of people who sign in through them.
    static func isolation(_ url: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")) -> [String] {
        let s = (try? Data(contentsOf: url)).flatMap(JSON.parse)
        var env: [String] = []
        if case .object(let o)? = s?["env"] { env = Array(o.keys) }
        if s?["apiKeyHelper"] != nil || env.contains(where: { $0.hasPrefix("ANTHROPIC_") || $0.hasPrefix("AWS_") || $0.hasPrefix("CLAUDE_CODE_USE_") }) {
            return ["--settings", #"{"advisorModel":"","disableAllHooks":true}"#]
        }
        return ["--setting-sources", ""] + (s?["model"]?.string.map { ["--model", $0] } ?? [])
    }

    /// The `kiwari` tool: inside the app bundle, or next to the binary during development.
    static var bridge: String? {
        let dir = Bundle.main.executableURL?.deletingLastPathComponent()
        return [dir?.deletingLastPathComponent().appendingPathComponent("Helpers/kiwari"), dir?.appendingPathComponent("kiwari")]
            .compactMap { $0?.path }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Apps started from Finder get a bare PATH, so ask the login shell.
    private static func locate(_ tool: String) async -> String? {
        let home = NSHomeDirectory()
        for p in ["\(home)/.local/bin/\(tool)", "\(home)/.claude/local/\(tool)", "/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)"] where FileManager.default.isExecutableFile(atPath: p) { return p }
        return await Task.detached {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            p.arguments = ["-lic", "command -v \(tool)"]; p.standardOutput = o; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return s.split(separator: "\n").map(String.init).last { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
        }.value
    }
}
