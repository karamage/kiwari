import SwiftUI
import KiwariCore
import KiwariMCP

struct AgentPanel: View {
    @Bindable var store: Store
    @State private var text = ""
    @FocusState private var typing: Bool
    private var ideas: [String] { [
        L("Review this plan as an experienced architect and leave notes", "経験豊かな建築士としてこの間取りを講評し、コメントを残して"),
        L("Fix every problem and tell me what you changed", "検出された問題をすべて直して、変更点を教えて"),
        L("Suggest a layout with more morning light in the living room", "リビングにもっと朝の光が入る案を出して"),
    ] }
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if store.agent.log.isEmpty, store.activeProposals.isEmpty { empty }
                        ForEach(store.agent.log) { entry($0) }
                        if !store.agent.typing.isEmpty { Text(store.agent.typing).font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading) }
                        if store.agent.isRunning { HStack(spacing: 7) { ProgressView().controlSize(.small); Text(store.agent.activity.isEmpty ? L("Working…", "作業中…") : store.agent.activity).font(.caption).foregroundStyle(.secondary) } }
                        ForEach(store.activeProposals) { ProposalCard(store: store, proposal: $0) }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12)
                }
                .onChange(of: store.agent.isRunning) { proxy.scrollTo("end") }
                .onChange(of: store.activeProposals.count) { proxy.scrollTo("end") }
                .onChange(of: store.agent.log.count) { withAnimation { proxy.scrollTo("end") } }
            }
            Divider()
            composer
        }
    }
    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Design together", "一緒に設計する")).font(.system(size: 15, weight: .semibold))
            Text(L("Describe a change. The agent edits a proposal, you review it in plan and 3D, and nothing touches your model until you accept.", "変更したいことを書いてください。エージェントは提案の中だけを編集します。平面と 3D で確認し、承認するまでモデルは変わりません。")).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(ideas, id: \.self) { i in
                Button { store.sendToAgent(i) } label: {
                    Text(i).font(.system(size: 12)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.agent.opacity(0.09))).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button(L("Connect Claude Code, Codex, Cursor…", "Claude Code・Codex・Cursor などを接続…")) { store.showConnect = true }.buttonStyle(.link).font(.system(size: 12))
        }.padding(.vertical, 4)
    }
    @ViewBuilder private func entry(_ e: AgentRunner.Entry) -> some View {
        switch e.role {
        case .person:
            Text(e.text).font(.system(size: 12.5)).textSelection(.enabled).padding(9).background(RoundedRectangle(cornerRadius: 9).fill(Palette.human.opacity(0.16))).frame(maxWidth: .infinity, alignment: .trailing)
        case .agent:
            Text((try? AttributedString(markdown: e.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(e.text)).font(.system(size: 12.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            let line = HStack(spacing: 6) { Circle().fill(Palette.agent).frame(width: 5, height: 5); Text(e.text).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2) }
            if let d = e.detail {
                DisclosureGroup { Text(d).font(.system(size: 10.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6).background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.05))) } label: { line }
            } else { line }
        case .error:
            Label(e.text, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.removed).textSelection(.enabled)
        }
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !store.selection.isEmpty {
                HStack(spacing: 4) { Image(systemName: "scope"); Text(store.selection.sorted().prefix(6).joined(separator: " ")).lineLimit(1) }.font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Palette.human)
            }
            TextField(L("Ask for a change…", "変更したいことを書く…"), text: $text, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...6).focused($typing).onSubmit(send)
            HStack {
                Toggle(isOn: $store.reviewsAgents) { Text(L("Review edits", "編集をレビュー")).font(.system(size: 11)) }.toggleStyle(.switch).controlSize(.mini).help(L("On: agents work in proposals. Off: agents edit the model directly.", "オン: エージェントは提案を作ります。オフ: モデルを直接編集します。"))
                Picker("", selection: $store.agent.effort) { Text(L("Quick", "すばやく")).tag("low"); Text(L("Balanced", "標準")).tag("medium"); Text(L("Thorough", "じっくり")).tag("high") }
                    .labelsHidden().pickerStyle(.menu).controlSize(.mini).fixedSize().help(L("How long the agent thinks", "考える時間の長さ"))
                Spacer()
                if !store.agent.log.isEmpty, !store.agent.isRunning { Button(L("New chat", "新しい会話")) { store.agent.clear() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary) }
                Button { store.agent.isRunning ? store.agent.stop() : send() } label: { Image(systemName: store.agent.isRunning ? "stop.fill" : "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(width: 26, height: 26).background(Circle().fill(Palette.agent.opacity(text.isEmpty && !store.agent.isRunning ? 0.4 : 1))) }
                    .buttonStyle(.plain).disabled(text.isEmpty && !store.agent.isRunning).accessibilityLabel(store.agent.isRunning ? L("Stop", "停止") : L("Send", "送信"))
            }
        }.padding(12)
    }
    private func send() { let t = text.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty, !store.agent.isRunning else { return }; text = ""; store.sendToAgent(t) }
}

/// A pull request for a building.
struct ProposalCard: View {
    @Bindable var store: Store
    let proposal: Proposal
    @State private var picked: Set<String>?
    @State private var reply = ""
    @State private var effect: (area: Double, problems: Int, oldArea: Double, oldProblems: Int)?
    var body: some View {
        let changes = proposal.changes, open = store.reviewing == proposal.id, chosen = picked ?? Set(changes.map(\.id))
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Pill(text: proposal.id, color: Palette.agent)
                Text(proposal.author.name).font(.system(size: 11)).foregroundStyle(.secondary); Spacer()
                Text(state).font(.system(size: 11, weight: .medium)).foregroundStyle(proposal.status == .open ? Palette.added : .secondary)
            }
            Text(proposal.title).font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach([Change.Status.added, .changed, .removed], id: \.self) { s in
                    let n = changes.filter { $0.status == s }.count
                    if n > 0 { Text((s == .added ? "+" : s == .removed ? "−" : "~") + "\(n)").foregroundStyle(s.color) }
                }
                Spacer()
                if let e = effect {
                    Text(String(format: "%+.1f m²", e.area - e.oldArea)).foregroundStyle(.secondary).help(L("Floor area", "延べ面積の増減"))
                    Label("\(e.oldProblems) → \(e.problems)", systemImage: "checklist").foregroundStyle(e.problems > e.oldProblems ? Palette.removed : Palette.added).help(L("Problems before and after", "問題数の変化"))
                }
            }.font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            if open {
                Picker("", selection: $store.comparing) { Text(L("Before", "変更前")).tag(true); Text(L("After", "変更後")).tag(false) }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { ForEach(changes) { row($0, chosen.contains($0.id), chosen) } }
                }.frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
                ForEach(proposal.conflicts, id: \.self) { c in Label(L("\(c.id).\(c.attribute): you have \(c.ours), the proposal wants \(c.theirs)", "\(c.id).\(c.attribute): 現在は \(c.ours)、提案は \(c.theirs)"), systemImage: "arrow.triangle.branch").font(.system(size: 11)).foregroundStyle(Palette.changed) }
                ForEach(Array(proposal.messages.enumerated()), id: \.offset) { _, m in
                    (Text(m.author.name + "  ").font(.system(size: 11, weight: .semibold)).foregroundStyle(m.author.isAgent ? Palette.agent : Palette.human) + Text(m.text).font(.system(size: 12))).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    TextField(L("Request a change…", "修正を依頼…"), text: $reply).textFieldStyle(.roundedBorder).controlSize(.small).onSubmit(ask)
                    Button(L("Send", "送る"), action: ask).controlSize(.small).disabled(reply.isEmpty)
                }
                HStack {
                    Button(L("Reject", "却下")) { store.reject(proposal.id) }
                    Spacer()
                    Button(L("Close", "閉じる")) { store.reviewing = nil }
                    Button(chosen.count == changes.count ? L("Accept", "承認") : L("Accept \(chosen.count) of \(changes.count)", "\(changes.count) 件中 \(chosen.count) 件を承認")) { store.accept(proposal.id, only: chosen.count == changes.count ? nil : chosen); picked = nil }
                        .buttonStyle(.borderedProminent).tint(Palette.added).disabled(chosen.isEmpty)
                }.controlSize(.small)
            } else {
                Button { store.reviewing = proposal.id } label: { Text(L("Review", "レビューする")).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(Palette.agent).controlSize(.small)
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045))).overlay(RoundedRectangle(cornerRadius: 10).stroke(open ? Palette.agent : Color.primary.opacity(0.08), lineWidth: open ? 1.5 : 1))
        .task(id: proposal.document.source.hashValue ^ proposal.base.source.hashValue) {
            let a = proposal.base, b = proposal.document
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            effect = await Task.detached {
                let x = Compiled(a), y = Compiled(b)
                func n(_ c: Compiled) -> Int { Checker.check(c).filter { $0.severity != .info }.count }
                return (Metrics(y).floorArea, n(y), Metrics(x).floorArea, n(x))
            }.value
        }
    }
    private var state: String {
        switch proposal.status { case .draft: L("Drafting", "作成中"); case .open: L("Ready for review", "レビュー待ち"); case .changesRequested: L("Changes requested", "修正依頼中"); default: proposal.status.rawValue }
    }
    private func ask() { guard !reply.isEmpty else { return }; store.requestChanges(proposal.id, reply); reply = "" }
    private func row(_ c: Change, _ on: Bool, _ chosen: Set<String>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Toggle("", isOn: Binding(get: { on }, set: { v in picked = v ? chosen.union([c.id]) : chosen.subtracting([c.id]) })).toggleStyle(.checkbox).labelsHidden().controlSize(.mini).accessibilityLabel(c.id)
            Text(c.id).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(c.status.color)
            Text(c.status == .changed ? c.fields.map { "\($0.name): \($0.old ?? "–") → \($0.new ?? "–")" }.joined(separator: ", ") : c.kind.title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }.padding(.vertical, 2.5).padding(.horizontal, 4).background(store.hover == c.id ? Color.primary.opacity(0.07) : .clear).contentShape(Rectangle())
            .onHover { store.hover = $0 ? c.id : nil }.onTapGesture { store.selection = [c.id]; store.side = .agent; store.focus([c.id]) }
    }
}

struct ConnectSheet: View {
    @Bindable var store: Store
    var body: some View {
        let tool = AgentRunner.bridge ?? "kiwari"
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Connect an agent", "エージェントを接続")).font(.title2.bold())
            Text(L("While this window is open, any MCP agent on this Mac can see and edit the building in it. Its edits arrive as proposals.", "このウインドウを開いている間、この Mac の MCP 対応エージェントは、表示中の建物を参照・編集できます。編集は提案として届きます。")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            snippet("Claude Code", "claude mcp add kiwari -- \"\(tool)\" mcp")
            snippet("Codex", "codex mcp add kiwari -- \"\(tool)\" mcp")
            snippet("Cursor / Claude Desktop / …", "{ \"mcpServers\": { \"kiwari\": { \"command\": \"\(tool)\", \"args\": [\"mcp\"] } } }")
            HStack { Circle().fill(store.connectedAgents > 0 ? Palette.added : .gray).frame(width: 8, height: 8); Text(L("\(store.connectedAgents) connected", "\(store.connectedAgents) 件接続中")); Spacer(); Button(L("Done", "完了")) { store.showConnect = false }.keyboardShortcut(.defaultAction) }
        }.padding(22).frame(width: 560)
    }
    private func snippet(_ t: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.system(size: 12, weight: .semibold))
            HStack { Text(s).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading); Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string); store.say(L("Copied", "コピーしました")) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help(L("Copy", "コピー")) }
                .padding(9).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
        }
    }
}
