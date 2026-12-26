import AppKit
import SwiftUI
import KiwariCore

/// The building as text, in step with the canvases both ways. Text that does not parse
/// yet stays in the editor; the drawing keeps the last version that did.
struct SourceEditor: View {
    let store: Store
    @State private var errors: [SyntaxError] = []
    var body: some View {
        VStack(spacing: 0) {
            SourceText(store: store, errors: $errors)
            if let e = errors.first {
                Divider()
                HStack(spacing: 7) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(Palette.removed)
                    Text(L("Line \(e.line): \(e.message)", "\(e.line) 行目: \(e.ja)")); Spacer()
                    Text(errors.count > 1 ? L("+\(errors.count - 1) more", "ほか \(errors.count - 1) 件") : L("The drawing shows the last valid version", "図面は直前の正しい状態を表示しています")).foregroundStyle(.secondary)
                }.font(.system(size: 11.5)).padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
    }
}

private struct SourceText: NSViewRepresentable {
    let store: Store
    @Binding var errors: [SyntaxError]
    func makeCoordinator() -> Coordinator { Coordinator(store) }
    func makeNSView(context: Context) -> NSScrollView {
        let v = NSTextView.scrollableTextView(), t = v.documentView as! NSTextView
        t.font = Coordinator.font; t.isRichText = false; t.allowsUndo = false; t.usesFindBar = true; t.isIncrementalSearchingEnabled = true
        t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false; t.isAutomaticTextReplacementEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false
        t.textContainerInset = NSSize(width: 6, height: 8); t.drawsBackground = false; v.drawsBackground = false
        // One element per line: scroll sideways rather than wrap.
        t.isHorizontallyResizable = true; t.textContainer?.widthTracksTextView = false; t.textContainer?.size = NSSize(width: 1e6, height: 1e7); v.hasHorizontalScroller = true
        t.delegate = context.coordinator
        context.coordinator.attach(t) { errors = $0 }
        return v
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let store: Store
        private weak var text: NSTextView?
        private var report: ([SyntaxError]) -> Void = { _ in }
        private var pending: Task<Void, Never>?, busy = false, shownSelection: Set<String> = []
        /// The model the text started from.
        private var base = Document()
        init(_ s: Store) { store = s }

        func attach(_ t: NSTextView, _ r: @escaping ([SyntaxError]) -> Void) {
            text = t; report = r
            track(self) { $0.pull() }
        }
        /// Model → text.
        private func pull() {
            let source = store.shown.source, sel = store.selection
            guard let t = text else { return }
            if pending == nil { base = store.shown }
            // While someone types, only the meaning counts: do not tidy spaces under the cursor.
            let typing = t.window?.firstResponder === t && (try? Document(source: t.string)) == store.shown
            if pending == nil, !typing, t.string != source {
                busy = true
                let r = t.selectedRange(), o = t.enclosingScrollView?.contentView.bounds.origin
                t.string = source
                t.setSelectedRange(NSRange(location: min(r.location, (source as NSString).length), length: 0))
                if let o { t.enclosingScrollView?.contentView.scroll(to: o) }
                busy = false
                highlight(); Task { self.report([]) }
            }
            if sel != shownSelection {
                shownSelection = sel
                highlight()
                if t.window?.firstResponder !== t, sel.count == 1, let line = store.shown.lines[sel.first!] { t.scrollRangeToVisible(range(ofLine: line, t.string as NSString)) }
            }
        }
        /// Text → model, shortly after typing stops.
        func textDidChange(_ n: Notification) {
            guard !busy else { return }
            highlight()
            pending?.cancel()
            pending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, let t = self.text else { return }
                let (d, e) = Document.parse(t.string)
                self.report(e)
                if e.isEmpty { self.store.replaceSource(d, typedOver: self.base) }
                // Keep half-typed text; `pull` resumes once it is valid.
                if e.isEmpty { self.pending = nil; self.pull() }
            }
        }
        func revert() { pending?.cancel(); pending = nil; pull() }
        func textView(_ v: NSTextView, doCommandBy s: Selector) -> Bool {
            if s == #selector(NSResponder.cancelOperation(_:)) { if pending != nil { revert() } else { v.complete(nil) }; return true }
            return false
        }
        func textViewDidChangeSelection(_ n: Notification) {
            guard !busy, let t = text, t.window?.firstResponder === t else { return }
            let s = t.string as NSString, line = s.substring(to: min(s.length, t.selectedRange().location)).components(separatedBy: "\n").count
            if let id = store.shown.lines.first(where: { $0.value == line })?.key, store.selection != [id] { shownSelection = [id]; store.selection = [id]; highlight() }
        }
        private func range(ofLine n: Int, _ s: NSString) -> NSRange {
            var i = 0, k = 1
            while k < n, i < s.length { i = NSMaxRange(s.lineRange(for: NSRange(location: i, length: 0))); k += 1 }
            return s.lineRange(for: NSRange(location: min(i, s.length), length: 0))
        }

        // MARK: completion

        func textView(_ v: NSTextView, completions words: [String], forPartialWordRange r: NSRange, indexOfSelectedItem i: UnsafeMutablePointer<Int>?) -> [String] {
            let s = v.string as NSString, part = s.substring(with: r), start = s.lineRange(for: NSRange(location: r.location, length: 0)).location
            let head = s.substring(with: NSRange(location: start, length: r.location - start))
            i?.pointee = -1
            func pick(_ all: [String]) -> [String] { all.filter { part.isEmpty || $0.lowercased().hasPrefix(part.lowercased()) } }
            guard let k = head.split(separator: " ").first.flatMap({ Kind(rawValue: String($0)) }) else { return pick(Kind.allCases.map(\.rawValue)) }
            let spec = Schema.spec(k)
            if head.hasSuffix("="), let name = head.dropLast().split(separator: " ").last, let a = spec.attr(String(name)) {
                switch a.type {
                case .choice(let c): return pick(c)
                case .ref(let kinds): return pick(store.shown.elements.filter { kinds.isEmpty || kinds.contains($0.kind) }.map(\.id))
                default: return pick(store.shown.all(.param).map(\.id))
                }
            }
            return pick(spec.attrs.map(\.name).filter { !head.contains(" \($0)=") }.map { $0 + "=" })
        }

        // MARK: colours

        private static let rules: [(NSRegularExpression, NSColor)] = [
            (try! NSRegularExpression(pattern: "\\b\\d+(\\.\\d+)?"), .systemOrange),
            (try! NSRegularExpression(pattern: "\\b[a-z_]+(?==)"), .secondaryLabelColor),
            (try! NSRegularExpression(pattern: "^[a-z]+", options: .anchorsMatchLines), .systemBlue),
            (try! NSRegularExpression(pattern: "\"(\\\\.|[^\"\\\\\n])*\""), .systemGreen),
            (try! NSRegularExpression(pattern: "(^|\\s)#.*$", options: .anchorsMatchLines), .tertiaryLabelColor),
        ]
        private func highlight() {
            guard let t = text, let st = t.textStorage else { return }
            let s = t.string, all = NSRange(location: 0, length: st.length)
            st.beginEditing()
            st.setAttributes([.font: Self.font, .foregroundColor: NSColor.labelColor], range: all)
            for (re, c) in Self.rules { re.enumerateMatches(in: s, range: all) { m, _, _ in if let m { st.addAttribute(.foregroundColor, value: c, range: m.range) } } }
            let lines = store.shown.lines
            for id in store.selection { if let n = lines[id] { st.addAttribute(.backgroundColor, value: NSColor(Palette.human).withAlphaComponent(0.18), range: range(ofLine: n, s as NSString)) } }
            st.endEditing()
        }
    }
}
