import Foundation
import KiwariCore

/// What the person is doing right now, so "this wall" means something.
public struct HumanContext: Sendable {
    public var selection: [String]
    public var level: String?
    public var view: String
    public var file: String?
    public init(selection: [String], level: String?, view: String, file: String?) { self.selection = selection; self.level = level; self.view = view; self.file = file }
}

/// Where the model lives: the running app, or a file.
public protocol ModelHost: Sendable {
    /// Atomic access to the shared workspace.
    func access<T: Sendable>(_ body: @Sendable (inout Workspace) throws -> T) async throws -> T
    /// Nil when no person is watching.
    func humanContext() async -> HumanContext?
    /// Points the person at elements.
    func show(_ ids: [String], message: String, from author: Author) async
    /// Folder that exports may be written to.
    func exportFolder() async -> URL
    /// Switches to another file. Only for headless use.
    func open(_ path: String) async throws -> String
}

public struct HostError: Error, Sendable { public var message: String; public init(_ m: String) { message = m } }

/// Headless host: edits a `.kiwari` file in place. Git is the review.
public actor FileHost: ModelHost {
    private var url: URL?
    private var workspace = Workspace()
    private var stamp: Date?

    public init(path: String? = nil) throws {
        workspace.reviewsAgents = false
        if let path { let u = URL(fileURLWithPath: path); (workspace, stamp) = try Self.load(u); url = u }
    }
    private static func load(_ u: URL) throws -> (Workspace, Date?) {
        var w = Workspace()
        if FileManager.default.fileExists(atPath: u.path) {
            let (d, errors) = Document.parse(try String(contentsOf: u, encoding: .utf8))
            guard errors.isEmpty else { throw HostError("\(u.lastPathComponent) has syntax errors:\n" + errors.map(\.description).joined(separator: "\n")) }
            w = Workspace(d)
        }
        w.reviewsAgents = false
        return (w, modified(u))
    }
    private static func modified(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }

    public func open(_ path: String) throws -> String {
        guard path.hasSuffix(".kiwari") else { throw HostError("Kiwari files end in .kiwari") }
        let u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        (workspace, stamp) = try Self.load(u)
        url = u
        return FileManager.default.fileExists(atPath: u.path) ? "opened \(u.path)" : "new model, will be saved to \(u.path)"
    }
    public func access<T: Sendable>(_ body: @Sendable (inout Workspace) throws -> T) throws -> T {
        guard let url else { throw HostError("No model is open. Call the open tool with a path ending in .kiwari (it is created if missing), or start the Kiwari app.") }
        // Someone may have edited the file in the meantime.
        if let m = Self.modified(url), m != stamp { (workspace, stamp) = try Self.load(url) }
        let before = workspace.document
        let r = try body(&workspace)
        if workspace.document != before {
            try workspace.document.source.write(to: url, atomically: true, encoding: .utf8)
            stamp = Self.modified(url)
        }
        return r
    }
    public func humanContext() -> HumanContext? { nil }
    public func show(_ ids: [String], message: String, from author: Author) {}
    public func exportFolder() -> URL { url?.deletingLastPathComponent() ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }
}
