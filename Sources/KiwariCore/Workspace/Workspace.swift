import Foundation

public struct Author: Sendable, Hashable, Codable {
    public var name: String
    public var isAgent: Bool
    public init(_ name: String, isAgent: Bool = false) { self.name = name; self.isAgent = isAgent }
}

/// One entry of the timeline.
public struct Revision: Sendable, Identifiable {
    public var id: Int
    public var author: Author
    public var message: String
    public var date: Date
    public var document: Document
}

/// A pull request for a building: an agent's edits, held apart until a person accepts them.
public struct Proposal: Sendable, Identifiable {
    public enum Status: String, Sendable { case draft, open, changesRequested = "changes_requested", accepted, rejected
        public var isActive: Bool { self == .draft || self == .open || self == .changesRequested }
    }
    public struct Message: Sendable, Hashable {
        public var author: Author
        public var text: String
        public init(author: Author, text: String) { self.author = author; self.text = text }
    }
    public var id: String
    public var title: String
    public var author: Author
    public var status: Status
    /// Main as of the last sync.
    public var base: Document
    public var document: Document
    public var messages: [Message] = []
    public var conflicts: [Merge.Conflict] = []
    public var changes: [Change] { Change.between(base, document) }
}

/// Shared state of a session: the document, its history and open proposals.
/// A value type, so the app, the CLI and tests can all hold it their own way.
public struct Workspace: Sendable {
    public struct Rejected: Error, Sendable {
        public var diagnostics: [Diagnostic]
        public var text: String { diagnostics.map(\.text).joined(separator: "\n") }
    }
    public struct Outcome: Sendable {
        public var changes: [Change]
        public var created: [String]
        public var remarks: [String]
        public var proposal: String?
        public init(changes: [Change], created: [String] = [], remarks: [String] = [], proposal: String? = nil) {
            self.changes = changes; self.created = created; self.remarks = remarks; self.proposal = proposal
        }
    }

    public private(set) var history: [Revision]
    public private(set) var cursor: Int
    public var proposals: [Proposal] = []
    /// When on, agent edits become proposals. When off, they land directly (and can still be undone).
    public var reviewsAgents = true

    public init(_ document: Document = Document(), author: Author = Author("You"), message: String = "Opened") {
        history = [Revision(id: 0, author: author, message: message, date: Date(), document: document)]
        cursor = 0
    }
    public var document: Document { history[cursor].document }
    public var revision: Revision { history[cursor] }
    public var canUndo: Bool { cursor > 0 }
    public var canRedo: Bool { cursor < history.count - 1 }

    public mutating func commit(_ d: Document, by author: Author, _ message: String) {
        guard d != document else { return }
        history.removeSubrange((cursor + 1)...)
        history.append(Revision(id: (history.last?.id ?? 0) + 1, author: author, message: message, date: Date(), document: d))
        // Documents share storage, but keep the timeline bounded.
        if history.count > 500 { history.removeFirst(history.count - 500) }
        cursor = history.count - 1
    }
    @discardableResult public mutating func undo() -> Revision? { guard canUndo else { return nil }; cursor -= 1; return history[cursor + 1] }
    @discardableResult public mutating func redo() -> Revision? { guard canRedo else { return nil }; cursor += 1; return history[cursor] }
    /// Time travel. Later revisions stay available until the next edit.
    public mutating func jump(to index: Int) { cursor = min(max(0, index), history.count - 1) }

    /// Runs a script against a document and refuses results that no longer evaluate.
    public static func evaluate(_ script: String, on doc: Document) throws(Rejected) -> EditScript.Result {
        let r: EditScript.Result
        do { r = try EditScript.apply(script, to: doc) } catch { throw Rejected(diagnostics: [error.diagnostic]) }
        let old = Set(Building.evaluate(doc).1.map(\.id))
        let broken = Building.evaluate(r.document).1.filter { !old.contains($0.id) }
        if !broken.isEmpty { throw Rejected(diagnostics: broken) }
        return r
    }

    /// The document an author sees: their active proposal, or main.
    public func view(for author: Author) -> Document { active(for: author).map { proposals[$0].document } ?? document }
    public func active(for author: Author) -> Int? {
        guard author.isAgent, reviewsAgents else { return nil }
        return proposals.lastIndex { $0.author == author && $0.status.isActive }
    }

    /// Edits as `author`. Agents under review write into a proposal, everyone else into main.
    @discardableResult
    public mutating func edit(_ script: String, by author: Author, message: String) throws(Rejected) -> Outcome {
        guard author.isAgent, reviewsAgents else {
            let before = document
            let r = try Self.evaluate(script, on: before)
            commit(r.document, by: author, message)
            return Outcome(changes: Change.between(before, r.document), created: r.created, remarks: r.remarks, proposal: nil)
        }
        var i = active(for: author)
        if let k = i { sync(k) }
        let before = i.map { proposals[$0].document } ?? document
        let r = try Self.evaluate(script, on: before)
        if i == nil {
            let n = (proposals.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
            proposals.append(Proposal(id: "P\(n)", title: message, author: author, status: .draft, base: document, document: document))
            i = proposals.count - 1
        }
        proposals[i!].document = r.document
        return Outcome(changes: Change.between(before, r.document), created: r.created, remarks: r.remarks, proposal: proposals[i!].id)
    }

    /// Rebases a proposal onto the current main, so reviewers always see an applicable diff.
    public mutating func sync(_ i: Int) {
        guard proposals[i].base != document else { return }
        let m = Merge(base: proposals[i].base, ours: document, theirs: proposals[i].document)
        proposals[i].document = m.document
        proposals[i].base = document
        proposals[i].conflicts += m.conflicts
    }
    public mutating func syncAll() { for i in proposals.indices where proposals[i].status.isActive { sync(i) } }

    /// Merges a proposal, or only some of its elements. The rest stays open.
    public mutating func accept(_ id: String, only: Set<String>? = nil, by author: Author) throws(Rejected) {
        guard let i = proposals.firstIndex(where: { $0.id == id }), proposals[i].status.isActive else { return }
        sync(i)
        let p = proposals[i]
        let m = Merge(base: p.base, ours: document, theirs: p.document, only: only)
        let old = Set(Building.evaluate(document).1.map(\.id))
        let broken = Building.evaluate(m.document).1.filter { !old.contains($0.id) }
        if !broken.isEmpty { throw Rejected(diagnostics: broken) }
        commit(m.document, by: p.author, "\(p.title) (\(p.id), accepted by \(author.name))")
        proposals[i].base = document
        if proposals[i].changes.isEmpty || only == nil { proposals[i].status = .accepted }
    }
    public mutating func reject(_ id: String) {
        if let i = proposals.firstIndex(where: { $0.id == id }) { proposals[i].status = .rejected }
    }
    public mutating func requestChanges(_ id: String, _ text: String, by author: Author) {
        guard let i = proposals.firstIndex(where: { $0.id == id }) else { return }
        proposals[i].messages.append(.init(author: author, text: text))
        proposals[i].status = .changesRequested
    }
}
