import SwiftUI

/// 会话旁边的工具面板：审阅改动、浏览文件、终端。界面是 Orbit 自己的设计。
@MainActor
struct WorkspaceToolsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case review, files, terminal
        var id: String { rawValue }
        var title: String {
            switch self {
            case .review: return "审阅"
            case .files: return "文件"
            case .terminal: return "终端"
            }
        }
    }

    @ObservedObject var client: BridgeClient
    let session: SessionSummary
    @State private var tab: Tab
    @Environment(\.dismiss) private var dismiss

    init(client: BridgeClient, session: SessionSummary, initialTab: Tab) {
        self.client = client
        self.session = session
        _tab = State(initialValue: initialTab)
    }

    private var workspace: String { session.workspace ?? client.workspaces.first ?? "" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("面板", selection: $tab) {
                    ForEach(Tab.allCases) { t in Text(t.title).tag(t) }
                }
                .pickerStyle(.segmented)
                .padding()
                Group {
                    switch tab {
                    case .review: ReviewPanel(client: client, session: session, workspace: workspace)
                    case .files: FileBrowserPanel(client: client, workspace: workspace)
                    case .terminal: TerminalPanel(client: client, session: session, workspace: workspace)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .background(OrbitBackground())
            .navigationTitle((workspace as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

// MARK: - 审阅

@MainActor
private struct ReviewPanel: View {
    @ObservedObject var client: BridgeClient
    let session: SessionSummary
    let workspace: String
    @State private var git: GitChanges?
    @State private var loading = false
    @State private var error: String?

    private var sessionDiffs: [DiffInfo] {
        var out: [DiffInfo] = []
        for item in client.transcripts[session.sessionId]?.items ?? [] {
            if case .tool(let info) = item.kind { out.append(contentsOf: info.diffs) }
        }
        return out
    }

    var body: some View {
        List {
            Section("这次会话里代理改的文件") {
                if sessionDiffs.isEmpty {
                    Text("代理还没有在这个会话里改文件").foregroundStyle(.secondary)
                }
                ForEach(Array(sessionDiffs.enumerated()), id: \.offset) { _, d in
                    NavigationLink {
                        ScrollView { DiffBlock(diff: d).padding() }
                            .background(OrbitBackground())
                            .navigationTitle((d.path as NSString).lastPathComponent)
                    } label: {
                        Label(d.path, systemImage: d.oldText == nil ? "doc.badge.plus" : "pencil")
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .listRowBackground(GlassRowBackground())
            Section {
                if loading { ProgressView() }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if let git {
                    if !git.isRepo {
                        Text("这个工作区不是 Git 仓库").foregroundStyle(.secondary)
                    } else if git.files.isEmpty {
                        Text("没有未提交的改动").foregroundStyle(.secondary)
                    }
                    ForEach(git.files) { f in
                        NavigationLink {
                            ScrollView {
                                PatchView(patch: f.patch.isEmpty ? "（没有文本差异，可能是新文件或二进制文件）" : f.patch)
                                    .padding()
                            }
                            .background(OrbitBackground())
                            .navigationTitle((f.path as NSString).lastPathComponent)
                        } label: {
                            HStack {
                                Text(f.statusText)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.accent.opacity(0.2), in: Capsule())
                                Text(f.path).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    if git.truncated { Text("改动太多，只显示了一部分").font(.caption).foregroundStyle(.secondary) }
                }
            } header: {
                HStack {
                    Text("工作区里未提交的改动（Git）")
                    Spacer()
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .scrollContentBackground(.hidden)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { git = try await client.gitChanges(workspace: workspace); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct DiffBlock: View {
    let diff: DiffInfo
    var body: some View {
        let old = diff.oldText.map { $0.components(separatedBy: "\n") } ?? []
        let new = diff.newText.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(old.prefix(400).enumerated()), id: \.offset) { _, l in
                Text("- " + l).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(Array(new.prefix(400).enumerated()), id: \.offset) { _, l in
                Text("+ " + l).foregroundStyle(.green).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .padding(10)
        .glassCard(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct PatchView: View {
    let patch: String
    var body: some View {
        let lines = patch.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.prefix(2000).enumerated()), id: \.offset) { _, l in
                Text(l.isEmpty ? " " : l)
                    .foregroundStyle(color(l))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .textSelection(.enabled)
        .padding(10)
        .glassCard(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func color(_ l: String) -> Color {
        if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("diff ") || l.hasPrefix("index ") { return Color.secondary }
        if l.hasPrefix("@@") { return Theme.accent }
        if l.hasPrefix("+") { return Color.green }
        if l.hasPrefix("-") { return Color.red }
        return Color.primary
    }
}

// MARK: - 文件

@MainActor
private struct FileBrowserPanel: View {
    @ObservedObject var client: BridgeClient
    let workspace: String
    @State private var path = ""
    @State private var entries: [FileEntry] = []
    @State private var search = ""
    @State private var error: String?
    @State private var opened: FileTarget?

    struct FileTarget: Identifiable, Hashable { let path: String; var id: String { path } }

    private var shown: [FileEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? entries : entries.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在当前文件夹里找文件", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(10)
            .glassCard(Capsule())
            .padding(.horizontal)
            List {
                Section {
                    if !path.isEmpty {
                        Button { goUp() } label: { Label("上一级", systemImage: "arrow.turn.left.up") }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                    ForEach(shown) { e in
                        Button {
                            let p = path.isEmpty ? e.name : path + "/" + e.name
                            if e.isDir { Task { await load(p) } } else { opened = FileTarget(path: p) }
                        } label: {
                            HStack {
                                Image(systemName: e.isDir ? "folder.fill" : "doc.text")
                                    .foregroundStyle(e.isDir ? Theme.accent : .secondary)
                                Text(e.name).foregroundStyle(.primary).lineLimit(1)
                                Spacer()
                                if !e.isDir {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(e.size), countStyle: .file))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("/" + path).textCase(nil)
                }
                .listRowBackground(GlassRowBackground())
            }
            .scrollContentBackground(.hidden)
        }
        .task { await load("") }
        .navigationDestination(item: $opened) { t in
            FileContentView(client: client, workspace: workspace, path: t.path)
        }
    }

    private func goUp() {
        var parts = path.split(separator: "/").map(String.init)
        _ = parts.popLast()
        Task { await load(parts.joined(separator: "/")) }
    }

    private func load(_ p: String) async {
        do {
            entries = try await client.listFiles(workspace: workspace, path: p)
            path = p
            search = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
private struct FileContentView: View {
    @ObservedObject var client: BridgeClient
    let workspace: String
    let path: String
    @State private var file: FileContent?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let file {
                if file.binary {
                    Text("这是二进制文件，手机上不显示内容").foregroundStyle(.secondary).padding()
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if file.truncated { Text("文件太大，只显示前 512 KB").font(.caption).foregroundStyle(.secondary) }
                        let lines = file.content.components(separatedBy: "\n")
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text("\(i + 1)").foregroundStyle(.tertiary).frame(minWidth: 32, alignment: .trailing)
                                        Text(l.isEmpty ? " " : l)
                                    }
                                }
                            }
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        }
                        .padding(10)
                        .glassCard(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding()
                }
            } else if let error {
                Text(error).foregroundStyle(.red).padding()
            } else {
                ProgressView().padding()
            }
        }
        .background(OrbitBackground())
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { UIPasteboard.general.string = file?.content } label: { Image(systemName: "doc.on.doc") }
                    .disabled(file == nil || file?.binary == true)
                    .accessibilityLabel("复制全文")
            }
        }
        .task {
            do { file = try await client.readFile(workspace: workspace, path: path) }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - 终端

@MainActor
private struct TerminalPanel: View {
    @ObservedObject var client: BridgeClient
    let session: SessionSummary
    let workspace: String
    @State private var command = ""
    @State private var confirmRun = false
    @State private var runId: String?
    @State private var error: String?
    @State private var sentToAgent = false

    private var run: TerminalRun? { runId.flatMap { client.terminalRuns[$0] } }

    var body: some View {
        VStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView {
                    SelectableText(text: outputText, textStyle: .caption1, monospaced: true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .id("out")
                }
                .glassCard(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onChange(of: run?.output.count ?? 0) { _, _ in proxy.scrollTo("out", anchor: .bottom) }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            HStack(spacing: 8) {
                Text("$").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                TextField("要运行的命令", text: $command)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if run?.running == true {
                    Button { if let id = runId { Task { await client.killCommand(id) } } } label: {
                        Image(systemName: "stop.circle.fill").font(.title2)
                    }
                    .tint(.red)
                }
            }
            .padding(10)
            .glassCard(Capsule())
            HStack {
                Button {
                    askAgent()
                } label: {
                    Label("交给代理运行", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                if client.terminalEnabled {
                    Button { confirmRun = true } label: { Label("直接运行", systemImage: "play.fill") }
                        .buttonStyle(.bordered)
                        .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty || run?.running == true)
                }
            }
            Text(client.terminalEnabled
                 ? "「交给代理运行」会按当前审批模式先问你；「直接运行」在电脑的工作区里立刻执行，不经过代理。"
                 : "「交给代理运行」会按当前审批模式先问你。想直接运行命令，在电脑上用 --allow-terminal 启动桥接。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .confirmationDialog("在电脑上直接运行这条命令？", isPresented: $confirmRun, titleVisibility: .visible) {
            Button("运行", role: .destructive) { direct() }
        } message: {
            Text("\(command)\n\n工作区：\(workspace)\n命令会立刻执行，不经过代理的审批。")
        }
    }

    private var outputText: String {
        if let run {
            var t = "$ \(run.command)\n" + run.output
            if !run.running { t += "\n[结束，退出码 \(run.exitCode.map(String.init) ?? "?")]" }
            return t
        }
        return sentToAgent ? "已经交给代理，回到对话里看它的结果和审批。" : "输出会显示在这里。"
    }

    private func askAgent() {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                try await client.sendPrompt("请在工作区里运行下面这条命令，并告诉我结果：\n```\n\(cmd)\n```", to: session.sessionId)
                sentToAgent = true
                runId = nil
                command = ""
            } catch { self.error = error.localizedDescription }
        }
    }

    private func direct() {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                runId = try await client.runCommand(cmd, workspace: workspace)
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - 用量

struct UsageSheet: View {
    let usage: JSONValue?
    let config: SessionConfig?

    var body: some View {
        NavigationStack {
            List {
                if let model = config?.currentModelName {
                    Section("模型") { Text(model) }
                }
                Section("这个会话的用量") {
                    if let usage, let obj = usage.object {
                        ForEach(obj.keys.sorted().filter { $0 != "sessionUpdate" }, id: \.self) { k in
                            LabeledContent(label(k), value: describe(obj[k] ?? .null))
                        }
                    } else {
                        Text("代理还没报告这个会话的用量").foregroundStyle(.secondary)
                    }
                }
            }
            .orbitScreen()
            .navigationTitle("用量")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func label(_ k: String) -> String {
        switch k {
        case "used": return "已用"
        case "size": return "上下文上限"
        case "cost": return "费用"
        case "inputTokens": return "输入 tokens"
        case "outputTokens": return "输出 tokens"
        case "totalTokens": return "总 tokens"
        default: return k
        }
    }

    private func describe(_ v: JSONValue) -> String {
        switch v {
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(format: "%.4f", n)
        case .string(let s): return s
        case .bool(let b): return b ? "是" : "否"
        case .object(let o):
            if let amount = o["amount"]?.double { return "\(String(format: "%.4f", amount)) \(o["currency"]?.string ?? "")" }
            return o.map { "\($0.key)=\(describe($0.value))" }.sorted().joined(separator: ", ")
        case .array(let a): return a.map(describe).joined(separator: ", ")
        case .null: return "—"
        }
    }
}
