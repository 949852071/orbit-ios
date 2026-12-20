import SwiftUI

@MainActor
struct MachineDetailView: View {
    @ObservedObject var client: BridgeClient
    @EnvironmentObject private var store: MachineStore
    @State private var busyAction = false
    @State private var editingURL = false
    @State private var urlDraft = ""
    @State private var urlError: String?
    @State private var filter: SessionFilter = .all
    @State private var searchText = ""
    @State private var renameTarget: SessionSummary?
    @State private var renameDraft = ""
    @State private var showPhoneLogin = false
    @State private var openedSession: SessionSummary?
    @State private var logLines: [String]?
    @State private var showLogoutConfirm = false

    var body: some View {
        List {
            Group {
                statusSection
                if client.state == .connected {
                    loginSection
                    if !client.pendingPermissions.isEmpty { approvalsSection }
                    newSessionSection
                    sessionsSection
                    toolsSection
                } else if !client.sessions.isEmpty {
                    sessionsSection
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .searchable(text: $searchText, prompt: "搜索会话")
        .navigationTitle(client.machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { try? await client.refreshSessions() }
        .onAppear { client.connect() }
        .onChange(of: client.sessions) { _, list in
            if ScreenshotMode.opensSession, openedSession == nil,
               let s = list.filter({ !$0.archived }).sorted(by: { a, b in a.pinned != b.pinned ? a.pinned : a.updatedAt > b.updatedAt }).first {
                openedSession = s
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    run {
                        let s = try await client.newSession(workspaceIndex: 0)
                        openedSession = s
                    }
                } label: { Image(systemName: "plus.bubble") }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(client.state != .connected || !client.agentRunning || client.workspaces.isEmpty || busyAction)
                .accessibilityLabel("在第一个工作区新建会话")
            }
        }
        .navigationDestination(item: $openedSession) { s in
            SessionView(client: client, session: s)
        }
        .alert("出错了", isPresented: Binding(get: { client.lastError != nil }, set: { if !$0 { client.lastError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(client.lastError ?? "") }
        .sheet(isPresented: Binding(get: { logLines != nil }, set: { if !$0 { logLines = nil } })) {
            NavigationStack {
                ScrollView {
                    Text((logLines ?? []).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle("代理日志")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(isPresented: $showPhoneLogin) {
            PhoneLoginSheet(client: client)
        }
        .alert("重命名会话", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("名字", text: $renameDraft)
            Button("保存") {
                if let t = renameTarget { run { try await client.updateSession(t.sessionId, title: renameDraft) } }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        }
        .confirmationDialog("退出电脑上 agy 的账号？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { run { try await client.logout() } }
        } message: {
            Text("退出后需要重新登录才能继续使用代理。")
        }
    }

    // MARK: - 区块

    private var statusSection: some View {
        Section {
            HStack {
                Circle().fill(statusColor).frame(width: 10, height: 10)
                Text(statusText)
                Spacer()
                if client.state == .connecting { ProgressView() }
            }
            if case .failed(let msg) = client.state {
                Text(msg).font(.footnote).foregroundStyle(.secondary)
                Button("重新连接") { client.disconnect(); client.connect() }
            }
            if client.state == .connected {
                LabeledContent("代理", value: client.agentRunning ? "\(client.agentName) \(client.agentVersion)" : "未运行")
                if let e = client.agentError {
                    Text(e).font(.footnote).foregroundStyle(.red)
                }
                LabeledContent("桥接版本", value: client.bridgeVersion)
                if let w = client.versionWarning {
                    Label(w, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            LabeledContent("地址", value: client.machine.displayAddress)
            LabeledContent("传输", value: client.machine.usesTLS ? "wss（TLS）+ 端到端加密" : "ws + 端到端加密")
            Button("修改连接地址") {
                let m = client.machine
                urlDraft = m.url ?? "ws://\(m.host):\(m.port)"
                urlError = nil
                editingURL = true
            }
            if let urlError { Text(urlError).font(.footnote).foregroundStyle(.red) }
        }
        .alert("连接地址", isPresented: $editingURL) {
            TextField("wss://example.com/orbit", text: $urlDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("保存") { saveURL() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("直连填 ws://主机:8765。用 Caddy 或 nginx 反向代理并配好证书后，填 wss://域名/路径。")
        }
    }

    private func saveURL() {
        let s = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = client.machine
        if s.isEmpty || s == "ws://\(m.host):\(m.port)" {
            store.setURL(nil, for: m.id)
        } else if PairingInfo.isValidSocketURL(s) {
            store.setURL(s, for: m.id)
        } else {
            urlError = "地址要以 ws:// 或 wss:// 开头"
        }
    }

    private var loginSection: some View {
        Section {
            if client.phoneLoginAvailable {
                Button {
                    showPhoneLogin = true
                } label: {
                    Label("在手机上登录 Google 账号", systemImage: "iphone.and.arrow.forward")
                }
            }
            if client.authMethods.isEmpty {
                Text("代理没有提供登录方式。如果新建会话时提示要登录，请在电脑上运行一次 `agy acp --login`。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(client.authMethods) { m in
                    Button {
                        run { try await client.authenticate(m) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("用 \(m.name) 登录", systemImage: "person.badge.key")
                            if let d = m.description { Text(d).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                Button("退出登录", role: .destructive) { showLogoutConfirm = true }
            }
        } header: {
            Text("Antigravity 账号")
        } footer: {
            Text(client.phoneLoginAvailable
                 ? "电脑没有图形界面时，用「在手机上登录」：登录页在手机上打开，授权码在 App 里粘贴回电脑。其他按钮会让电脑自己打开浏览器。"
                 : "登录发生在电脑上：agy 会在电脑的浏览器里打开 Google 登录页。电脑没有图形界面的话，在电脑上运行 agy login --no-browser。")
        }
    }

    private var approvalsSection: some View {
        Section("等你批准") {
            ForEach(client.pendingPermissions) { p in
                PermissionCard(request: p) { optionId in
                    do { try client.answer(p, optionId: optionId) } catch { client.lastError = error.localizedDescription }
                }
            }
        }
    }

    private var newSessionSection: some View {
        Section("新建会话") {
            ForEach(Array(client.workspaces.enumerated()), id: \.offset) { idx, w in
                Button {
                    run {
                        let s = try await client.newSession(workspaceIndex: idx)
                        openedSession = s
                    }
                } label: {
                    HStack {
                        Image(systemName: "folder")
                        VStack(alignment: .leading) {
                            Text((w as NSString).lastPathComponent).foregroundStyle(.primary)
                            Text(w).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Image(systemName: "plus.bubble")
                    }
                }
                .disabled(busyAction || !client.agentRunning)
            }
        }
    }

    private var visibleSessions: [SessionSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return client.sessions
            .filter { s in
                switch filter {
                case .all: return !s.archived
                case .active: return !s.archived && client.busySessions.contains(s.sessionId)
                case .pinned: return s.pinned && !s.archived
                case .unread: return !s.archived && client.isUnread(s)
                case .archived: return s.archived
                }
            }
            .filter { s in
                guard !q.isEmpty else { return true }
                if s.displayTitle.lowercased().contains(q) || s.preview.lowercased().contains(q) { return true }
                return client.conversationText(s.sessionId).lowercased().contains(q)
            }
            .sorted { a, b in a.pinned != b.pinned ? a.pinned : a.updatedAt > b.updatedAt }
    }

    private var sessionsSection: some View {
        Section {
            Picker("显示", selection: $filter) {
                ForEach(SessionFilter.allCases) { f in Text(f.title).tag(f) }
            }
            .pickerStyle(.menu)
            if visibleSessions.isEmpty && (filter != .all || client.remoteSessions.isEmpty) {
                Text(searchText.isEmpty ? "这里还没有会话" : "没有找到匹配的会话").foregroundStyle(.secondary)
            }
            ForEach(visibleSessions) { s in
                Button { openSession(s) } label: {
                    SessionRow(session: s, busy: client.busySessions.contains(s.sessionId), unread: client.isUnread(s))
                }
                .swipeActions(edge: .leading) {
                    Button { toggle(s, pin: !s.pinned) } label: {
                        Label(s.pinned ? "取消置顶" : "置顶", systemImage: s.pinned ? "pin.slash" : "pin")
                    }
                    .tint(.orange)
                    Button { client.markUnread(s.sessionId) } label: { Label("标为未读", systemImage: "circle.badge") }
                        .tint(.blue)
                }
                .swipeActions(edge: .trailing) {
                    Button { toggle(s, archive: !s.archived) } label: {
                        Label(s.archived ? "取消归档" : "归档", systemImage: s.archived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .tint(.gray)
                }
                .contextMenu { sessionMenu(s) }
            }
            if filter == .all {
                ForEach(client.remoteSessions) { s in
                    Button {
                        run {
                            try await client.loadSession(s)
                            openedSession = s
                        }
                    } label: {
                        Label(s.displayTitle, systemImage: "clock.arrow.circlepath")
                    }
                }
            }
        } header: {
            HStack {
                Text("会话")
                Spacer()
                Button { run { try await client.refreshSessions() } } label: { Image(systemName: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
                    .accessibilityLabel("刷新")
            }
        }
    }

    @ViewBuilder
    private func sessionMenu(_ s: SessionSummary) -> some View {
        Button { renameTarget = s; renameDraft = s.title } label: { Label("重命名", systemImage: "pencil") }
        Button { toggle(s, pin: !s.pinned) } label: {
            Label(s.pinned ? "取消置顶" : "置顶", systemImage: s.pinned ? "pin.slash" : "pin")
        }
        Button { client.markUnread(s.sessionId) } label: { Label("标为未读", systemImage: "circle.badge") }
        Button { toggle(s, archive: !s.archived) } label: {
            Label(s.archived ? "取消归档" : "归档", systemImage: s.archived ? "tray.and.arrow.up" : "archivebox")
        }
        Divider()
        Button { UIPasteboard.general.string = s.sessionId } label: { Label("复制会话 ID", systemImage: "doc.on.doc") }
    }

    private func openSession(_ s: SessionSummary) {
        // 没连上时直接看手机上的缓存；电脑重启前的旧会话，发消息时电脑会自动恢复
        if s.stale && client.state == .connected && client.transcripts[s.sessionId] == nil {
            run {
                try await client.loadSession(s)
                openedSession = s
            }
        } else {
            openedSession = s
        }
    }

    private func toggle(_ s: SessionSummary, pin: Bool? = nil, archive: Bool? = nil) {
        run { try await client.updateSession(s.sessionId, pinned: pin, archived: archive) }
    }

    private var toolsSection: some View {
        Section("维护") {
            Button("查看代理日志") { run { logLines = try await client.agentLog() } }
            Button("重启代理") { run { try await client.restartAgent() } }
        }
    }

    // MARK: - 辅助

    private var statusText: String {
        switch client.state {
        case .idle: return "未连接"
        case .connecting: return "正在连接…"
        case .connected: return "已连接"
        case .failed: return "连接失败"
        }
    }

    private var statusColor: Color {
        switch client.state {
        case .connected: return .green
        case .connecting: return .orange
        case .idle: return .gray
        case .failed: return .red
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busyAction = true
        Task { @MainActor in
            defer { busyAction = false }
            do { try await work() } catch { client.lastError = error.localizedDescription }
        }
    }
}

@MainActor
struct PermissionCard: View {
    let request: PermissionRequest
    var resolved = false
    var chosen: String?
    var onChoose: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.toolTitle, systemImage: icon(for: request.toolKind))
                .font(.subheadline.weight(.semibold))
            if resolved {
                Text(chosenText).font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    ForEach(request.options) { o in
                        if o.isAllow {
                            Button(o.name) { onChoose(o.optionId) }.buttonStyle(.borderedProminent)
                        } else {
                            Button(o.name, role: .destructive) { onChoose(o.optionId) }.buttonStyle(.bordered)
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private var chosenText: String {
        guard let chosen, let o = request.options.first(where: { $0.optionId == chosen }) else { return "已取消" }
        return "你选了：\(o.name)"
    }

    private func icon(for kind: String) -> String {
        switch kind {
        case "read": return "doc.text.magnifyingglass"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "move": return "arrow.right.doc.on.clipboard"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "fetch": return "network"
        default: return "wrench.and.screwdriver"
        }
    }
}

enum SessionFilter: String, CaseIterable, Identifiable {
    case all, active, pinned, unread, archived
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部会话"
        case .active: return "正在运行"
        case .pinned: return "已置顶"
        case .unread: return "未读"
        case .archived: return "已归档"
        }
    }
}

private struct SessionRow: View {
    let session: SessionSummary
    let busy: Bool
    let unread: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(unread ? Theme.accent : Color.clear)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if session.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange) }
                    Text(session.displayTitle)
                        .font(unread ? .body.weight(.semibold) : .body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if !session.preview.isEmpty {
                    Text(session.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(session.updatedAt, style: .relative).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if session.archived { Image(systemName: "archivebox").foregroundStyle(.secondary) }
        }
    }
}
