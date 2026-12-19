import SwiftUI

@MainActor
struct MachineDetailView: View {
    @ObservedObject var client: BridgeClient
    @EnvironmentObject private var store: MachineStore
    @State private var busyAction = false
    @State private var editingURL = false
    @State private var urlDraft = ""
    @State private var urlError: String?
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
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle(client.machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { try? await client.refreshSessions() }
        .onAppear { client.connect() }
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
            Text(client.needsLogin
                 ? "代理要求先登录。点上面的按钮后，电脑上会打开浏览器完成 Google 账号登录。"
                 : "登录发生在电脑上：agy 会在电脑的浏览器里打开 Google 登录页，手机上不需要输入密码。")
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

    private var sessionsSection: some View {
        Section("会话") {
            if client.sessions.isEmpty && client.remoteSessions.isEmpty {
                Text("还没有会话").foregroundStyle(.secondary)
            }
            ForEach(client.sessions) { s in
                Button { openedSession = s } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.displayTitle).foregroundStyle(.primary).lineLimit(1)
                            Text(s.updatedAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if client.busySessions.contains(s.sessionId) {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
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
