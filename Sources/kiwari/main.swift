import Foundation
import KiwariCore
import KiwariMCP
import KiwariRender

let usage = """
kiwari \(kiwariVersion) — buildings as source code

  kiwari new FILE                         start from a small template
  kiwari check FILE... [--json] [--strict]  report problems; exit 1 on errors (--strict: also on warnings)
  kiwari fix FILE                         apply quick fixes in place
  kiwari fmt FILE...                      canonical formatting in place
  kiwari edit FILE [SCRIPT | -]           run an edit script (stdin by default)
  kiwari diff A B [--render OUT.png]      semantic diff, optionally as a picture
  kiwari render FILE [-o OUT.png] [--view VIEW] [--level L1] [--room ID] [--photo] [--ids]
                     [--width N] [--samples N] [--month M] [--hour H] [--cut MM] [--mode clay|xray]
  kiwari report FILE [areas|rooms|doors|windows|quantities] [--csv]
  kiwari export FILE FORMAT [-o DIR]      \(Studio.formats.joined(separator: " "))
  kiwari reference                        language reference
  kiwari mcp [FILE]                       MCP server on stdio. Without FILE it joins the running app.

Views: \(Studio.views.joined(separator: " "))
"""

struct Failure: Error { var message: String }
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(2) }

/// Positional arguments and `--name value` options.
struct Arguments {
    var positional: [String] = [], options: [String: String] = [:]
    init(_ a: [String], flags: Set<String>) {
        var i = 0
        while i < a.count {
            if a[i].hasPrefix("-"), a[i] != "-" {
                let k = String(a[i].drop { $0 == "-" })
                if flags.contains(k) { options[k] = "1" } else {
                    guard i + 1 < a.count else { fail("\(a[i]) needs a value") }
                    options[k] = a[i + 1]; i += 1
                }
            } else { positional.append(a[i]) }
            i += 1
        }
    }
    func number(_ k: String) -> Double? {
        guard let v = options[k] else { return nil }
        guard let n = Double(v) else { fail("--\(k) needs a number") }
        return n
    }
}

func load(_ path: String) throws -> Document {
    guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { throw Failure(message: "cannot read \(path)") }
    let (d, errors) = Document.parse(s)
    guard errors.isEmpty else { throw Failure(message: errors.map { "\(path):\($0.line): error E001: \($0.message)" }.joined(separator: "\n")) }
    return d
}
func save(_ d: Document, _ path: String) throws { try d.source.write(toFile: path, atomically: true, encoding: .utf8) }

let argv = Array(CommandLine.arguments.dropFirst())
guard let command = argv.first, !["-h", "--help", "help"].contains(command) else { print(usage); exit(0) }
let args = Arguments(Array(argv.dropFirst()), flags: ["json", "strict", "photo", "ids", "csv"])
let files = args.positional
func file(_ i: Int = 0) throws -> String { guard files.count > i else { throw Failure(message: usage) }; return files[i] }

do {
    switch command {
    case "--version", "version": print(kiwariVersion)
    case "reference": print(Guide.text("start") + "\n\n# Elements\n" + Schema.reference() + "\n# Checks\n" + Guide.text("checks"))
    case "new":
        let p = try file()
        guard !FileManager.default.fileExists(atPath: p) else { throw Failure(message: "\(p) already exists") }
        try Templates.starter.write(toFile: p, atomically: true, encoding: .utf8); print("created \(p)")
    case "check":
        guard !files.isEmpty else { throw Failure(message: usage) }
        var failed = false
        for f in files {
            guard let s = try? String(contentsOfFile: f, encoding: .utf8) else { throw Failure(message: "cannot read \(f)") }
            let (d, errors) = Document.parse(s)
            let lines = d.lines
            let all = errors.map(\.diagnostic) + (errors.isEmpty ? Checker.check(Compiled(d)) : [])
            failed = failed || all.contains { $0.severity == .error || (args.options["strict"] != nil && $0.severity == .warning) }
            if args.options["json"] != nil {
                for x in all {
                    var o: [String: JSON] = ["file": .string(f), "code": .string(x.code), "severity": .string(x.severity.rawValue), "message": .string(x.message), "elements": .array(x.elements.map { .string($0) })]
                    if let l = x.line ?? x.elements.first.flatMap({ lines[$0] }) { o["line"] = .number(Double(l)) }
                    if let q = x.fix { o["fix"] = .string(q.script) }
                    print(String(decoding: JSON.object(o).line, as: UTF8.self))
                }
            } else {
                for x in all { print("\(f):\(x.line ?? x.elements.first.flatMap { lines[$0] } ?? 1): \(x.severity.rawValue) \(x.code): \(x.message)" + (x.fix.map { "\n    fix: " + $0.script } ?? "")) }
                if all.isEmpty { print("\(f): no problems") }
            }
        }
        exit(failed ? 1 : 0)
    case "fix":
        let p = try file(), r = Fixer.fix(try load(p))
        try save(r.document, p)
        r.applied.forEach { print("fixed: \($0.script)") }
        let left = Checker.check(Compiled(r.document)); print("\(r.applied.count) fixed, \(left.count) left")
    case "fmt": for p in files { let d = try load(p); try save(d, p) }
    case "edit":
        let p = try file(), d = try load(p)
        let script = files.count > 1 && files[1] != "-" ? files[1] : String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        let r: EditScript.Result
        do { r = try Workspace.evaluate(script, on: d) } catch { throw Failure(message: error.text) }
        try save(r.document, p)
        Change.between(d, r.document).forEach { print($0.text) }
    case "diff":
        let a = try load(file(0)), b = try load(file(1)), changes = Change.between(a, b)
        changes.forEach { print($0.text) }
        if let out = args.options["render"] {
            var s = Studio.Shot(); s.changes = changes; s.view = args.options["view"] ?? "southwest"; s.level = args.options["level"]
            try await Studio.shared.image(b, s).write(to: URL(fileURLWithPath: out))
        }
        exit(changes.isEmpty ? 0 : 1)
    case "render":
        let p = try file(), d = try load(p)
        var s = Studio.Shot(); let o = args.options
        s.view = o["view"] ?? (o["room"] != nil ? "room" : "southwest"); s.level = o["level"]; s.room = o["room"]; s.photo = o["photo"] != nil; s.ids = o["ids"] != nil
        s.width = Int(args.number("width") ?? 1600); s.height = Int(args.number("height") ?? Double(s.width) * 0.625)
        s.samples = Int(args.number("samples") ?? 72); s.month = Int(args.number("month") ?? 5); s.hour = args.number("hour") ?? 10
        s.section = args.number("section") ?? 0.44; s.cut = args.number("cut"); s.mode = .init(rawValue: o["mode"] ?? "shaded") ?? .shaded
        if let h = o["highlight"] { s.highlight = h.split(separator: ",").map(String.init) }
        let out = o["o"] ?? URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent + ".png"
        try await Studio.shared.image(d, s).write(to: URL(fileURLWithPath: out)); print(out)
    case "report":
        let c = Compiled(try load(file())), which = files.count > 1 ? files[1] : nil
        let tables = Schedule.all(c).filter { which == nil || $0.id == which }
        guard !tables.isEmpty else { throw Failure(message: "unknown report '\(which!)'") }
        for t in tables { print(args.options["csv"] != nil ? t.csv : "## \(t.title)\n\(t.markdown)") }
    case "export":
        let p = try file(), d = try load(p), dir = args.options["o"] ?? "."
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for f in try await Studio.shared.files(d, format: try file(1), name: URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent) {
            let u = URL(fileURLWithPath: dir).appendingPathComponent(f.name); try f.data.write(to: u); print(u.path)
        }
    case "mcp":
        // Started by the app for its own agent: when that window is gone, so is the job.
        if let o = ProcessInfo.processInfo.environment["KIWARI_OWNER"].flatMap(Int32.init), kill(o, 0) != 0 { throw Failure(message: "the Kiwari window that started this agent was closed") }
        if files.isEmpty, let app = LiveLink.connect() { LiveLink.bridge(app); exit(0) }
        let host = try FileHost()
        if let p = files.first { _ = try await host.open(p) }
        await Server(host: host).serve(input: .standardInput, output: .standardOutput)
    default: throw Failure(message: "unknown command '\(command)'\n\n\(usage)")
    }
} catch let e as Failure { fail(e.message) } catch let e as HostError { fail(e.message) } catch { fail("\(error)") }
