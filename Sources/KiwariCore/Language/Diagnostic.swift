import Foundation

/// A finding, compiler style: stable code, severity, place, and where possible a fix
/// expressed as an edit script that a person or an agent can apply as is.
public struct Diagnostic: Sendable, Hashable, Identifiable {
    public enum Severity: String, Sendable, Comparable, CaseIterable {
        case error, warning, info
        private var rank: Int { self == .error ? 0 : self == .warning ? 1 : 2 }
        public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    }
    public struct Fix: Sendable, Hashable {
        public var title: String
        public var script: String
        public init(_ title: String, _ script: String) { self.title = title; self.script = script }
    }
    public var code: String
    public var severity: Severity
    public var message: String
    public var ja: String
    public var elements: [String]
    public var level: String?
    public var at: Vec2?
    public var line: Int?
    public var fix: Fix?

    public init(_ code: String, _ severity: Severity, _ message: String, ja: String, elements: [String] = [],
                level: String? = nil, at: Vec2? = nil, line: Int? = nil, fix: Fix? = nil) {
        self.code = code; self.severity = severity; self.message = message; self.ja = ja
        self.elements = elements; self.level = level; self.at = at; self.line = line; self.fix = fix
    }
    /// Stable across edits that do not affect the finding.
    public var id: String { code + ":" + elements.joined(separator: ",") + (elements.isEmpty ? message : "") }

    /// One line, the format used by the CLI and by agents.
    public var text: String {
        var s = "\(severity.rawValue) \(code)"
        if let line { s += " line \(line)" }
        if !elements.isEmpty { s += " [" + elements.joined(separator: " ") + "]" }
        s += ": " + message
        if let fix { s += "\n    fix: " + fix.script.replacingOccurrences(of: "\n", with: "\n         ") }
        return s
    }
}
