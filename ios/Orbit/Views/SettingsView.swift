import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var store: MachineStore
    @AppStorage(Prefs.officialURL) private var officialURL = "https://antigravity.google.com"
    @AppStorage(Prefs.feedbackURL) private var feedbackURL = Prefs.defaultFeedbackURL
    @Environment(\.openURL) private var openURL
    @State private var confirmClear = false

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v)（构建 \(b)）"
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section("偏好") {
                        NavigationLink { GeneralSettingsView() } label: { Label("通用", systemImage: "gearshape") }
                        NavigationLink { AppearanceSettingsView() } label: { Label("外观", systemImage: "paintpalette") }
                        NavigationLink { VoiceSettingsView() } label: { Label("语音", systemImage: "waveform") }
                        NavigationLink { ShortcutsView() } label: { Label("键盘快捷键", systemImage: "keyboard") }
                    }
                    Section("代理") {
                        NavigationLink { ModelsUsageView() } label: { Label("模型与用量", systemImage: "cpu") }
                        NavigationLink { PermissionsSettingsView() } label: { Label("审批权限", systemImage: "hand.raised") }
                    }
                    Section("系统") {
                        NavigationLink { EnvironmentsView() } label: { Label("电脑与工作区", systemImage: "desktopcomputer") }
                        Button {
                            if let u = URL(string: feedbackURL) { openURL(u) }
                        } label: { Label("反馈问题", systemImage: "exclamationmark.bubble") }
                    }
                    Section("官方网页地址") {
                        TextField("https://…", text: $officialURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("恢复默认") { officialURL = "https://antigravity.google.com" }
                    }
                    Section {
                        Text("手机和电脑之间的每条消息都用配对密钥做 AES-256-GCM 加密，电脑端会拒绝密钥不对、过期或重复的消息。")
                        Text("密钥只存在这台 iPhone 的钥匙串里，不会同步到 iCloud。")
                        Text("放在公网上的电脑，建议用 wss 地址或 Tailscale 这类私有网络连接。")
                    } header: {
                        Text("安全")
                    }
                    .font(.footnote)
                    Section {
                        Button("删除所有配对", role: .destructive) { confirmClear = true }
                            .disabled(store.machines.isEmpty)
                    }
                    Section("关于") {
                        LabeledContent("版本", value: appVersion)
                        LabeledContent("消息格式", value: "v\(BridgeClient.expectedProtocol)")
                        Text("Orbit 是一个独立的第三方工具，不是 Google 的产品。Antigravity 是 Google 的商标。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(GlassRowBackground())
            }
            .orbitScreen()
            .navigationTitle("设置")
            .confirmationDialog("删除所有配对？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("删除", role: .destructive) { store.removeAll() }
            } message: {
                Text("删除后需要重新扫码才能连接这些电脑。")
            }
        }
    }
}

// MARK: - 通用

struct GeneralSettingsView: View {
    @State private var confirmClear = false
    @AppStorage(Prefs.notify) private var notify = true
    @AppStorage(Prefs.keepAwake) private var keepAwake = false
    @AppStorage(Prefs.haptics) private var haptics = true
    @AppStorage(Prefs.feedbackURL) private var feedbackURL = Prefs.defaultFeedbackURL

    var body: some View {
        List {
            Group {
                Section {
                    Toggle("代理完成或需要批准时提醒我", isOn: $notify)
                } footer: {
                    Text("App 在后台还没被系统挂起时才能收到。离开很久的话，用官方网页加到主屏幕的推送更可靠。")
                }
                Section {
                    Toggle("看会话时屏幕不自动锁", isOn: $keepAwake)
                    Toggle("切换模式时轻微震动", isOn: $haptics)
                }
                Section {
                    Button("清除手机上的会话缓存", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("会话记录会缓存在这台 iPhone 上，断线或电脑重启后也能看。清除后，连上电脑时会重新从电脑读取。")
                }
                Section("反馈地址") {
                    TextField("https://…", text: $feedbackURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("通用")
        .confirmationDialog("清除所有会话缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) { BridgeClient.deleteAllCaches() }
        } message: {
            Text("电脑上的记录不受影响。下次打开 App 时生效。")
        }
    }
}

// MARK: - 外观

struct AppearanceSettingsView: View {
    @AppStorage(Prefs.theme) private var theme = "system"
    @AppStorage(Prefs.accent) private var accent = "indigo"
    @AppStorage(Prefs.glass) private var glass = "liquid"
    @AppStorage(Prefs.chatFont) private var chatFont = "medium"

    var body: some View {
        List {
            Group {
                Section("主题") {
                    Picker("主题", selection: $theme) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    .pickerStyle(.segmented)
                }
                Section("强调色") {
                    HStack(spacing: 16) {
                        ForEach(["indigo", "teal", "coral", "violet"], id: \.self) { name in
                            Button { accent = name } label: {
                                Circle()
                                    .fill(Prefs.accentColor(name))
                                    .frame(width: 34, height: 34)
                                    .overlay(Circle().stroke(Color.primary, lineWidth: accent == name ? 3 : 0))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Picker("玻璃效果", selection: $glass) {
                        Text("液态玻璃").tag("liquid")
                        Text("磨砂").tag("frosted")
                        Text("不透明").tag("solid")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("玻璃效果")
                } footer: {
                    Text("液态玻璃需要 iOS 26，更早的系统会自动用磨砂。")
                }
                Section("对话字号") {
                    Picker("字号", selection: $chatFont) {
                        Text("小").tag("small")
                        Text("中").tag("medium")
                        Text("大").tag("large")
                    }
                    .pickerStyle(.segmented)
                    Text("代理的回复会用这个字号显示。")
                        .font(Prefs.chatFont(chatFont))
                        .padding(10)
                        .glassCard(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("外观")
    }
}

// MARK: - 语音

struct VoiceSettingsView: View {
    @AppStorage(Prefs.voiceLocale) private var voiceLocale = "zh-CN"
    @AppStorage(Prefs.speakReplies) private var speakReplies = false

    var body: some View {
        List {
            Group {
                Section {
                    Picker("识别语言", selection: $voiceLocale) {
                        Text("普通话").tag("zh-CN")
                        Text("粤语").tag("zh-HK")
                        Text("English").tag("en-US")
                    }
                } footer: {
                    Text("在会话输入框左边点麦克风说话，识别出的文字会填进输入框，确认后再发送。")
                }
                Section {
                    Toggle("代理完成一轮后朗读回复", isOn: $speakReplies)
                    Button("试听") { Speaker.shared.speak("这是 Orbit 的朗读效果。", locale: voiceLocale) }
                }
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("语音")
    }
}

// MARK: - 键盘快捷键

struct ShortcutsView: View {
    private struct Shortcut: Identifiable {
        let keys: String
        let action: String
        var id: String { keys }
    }

    private let items: [Shortcut] = [
        Shortcut(keys: "⌘ ↩", action: "发送消息"),
        Shortcut(keys: "⌘ .", action: "取消这一轮"),
        Shortcut(keys: "⌘ N", action: "在第一个工作区新建会话"),
        Shortcut(keys: "⌘ R", action: "刷新会话列表"),
        Shortcut(keys: "⌘ K", action: "打开审阅、文件和终端面板"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    LabeledContent(item.action) {
                        Text(item.keys).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("接上蓝牙或妙控键盘时可用。")
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("键盘快捷键")
    }
}

// MARK: - 模型与用量

@MainActor
struct ModelsUsageView: View {
    @EnvironmentObject private var store: MachineStore

    var body: some View {
        List {
            ForEach(store.machines) { m in
                if let c = store.client(for: m) {
                    MachineModelsSection(client: c)
                }
            }
            if store.machines.isEmpty {
                Text("还没有配对的电脑").foregroundStyle(.secondary).listRowBackground(GlassRowBackground())
            }
            Section {
                Text("模型列表和用量都由电脑上的 agy 报告。账号额度可以在电脑上的 agy 里输入 /usage 查看，ACP 接口目前不提供账号级的额度数字。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("模型与用量")
    }
}

@MainActor
private struct MachineModelsSection: View {
    @ObservedObject var client: BridgeClient

    var body: some View {
        Section(client.machine.name) {
            if client.state != .connected {
                Text("未连接，打开这台电脑后再看").foregroundStyle(.secondary)
            }
            let models = client.sessionConfigs.values.first(where: { !$0.modelChoices.isEmpty })?.modelChoices ?? []
            if models.isEmpty && client.state == .connected {
                Text("新建或打开一个会话后，这里会列出能用的模型").foregroundStyle(.secondary)
            }
            ForEach(models) { m in
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name)
                    if let d = m.description { Text(d).font(.caption).foregroundStyle(.secondary) }
                }
            }
            ForEach(client.sessions.filter { $0.usage != nil }) { s in
                NavigationLink {
                    UsageSheet(usage: s.usage, config: client.sessionConfigs[s.sessionId])
                } label: {
                    Label(s.displayTitle, systemImage: "chart.bar")
                }
            }
        }
        .listRowBackground(GlassRowBackground())
    }
}

// MARK: - 审批权限

@MainActor
struct PermissionsSettingsView: View {
    @EnvironmentObject private var store: MachineStore
    @AppStorage(Prefs.defaultMode) private var defaultMode = ""

    var body: some View {
        List {
            Group {
                Section {
                    Picker("新会话默认", selection: $defaultMode) {
                        Text("跟随电脑上的设置").tag("")
                        ForEach(["default", "accept-edits", "auto", "plan"], id: \.self) { id in
                            Label(ModeLabel.title(id), systemImage: ModeLabel.icon(id)).tag(id)
                        }
                    }
                } header: {
                    Text("审批模式")
                } footer: {
                    Text("新建会话后自动切到这个模式；代理不支持的模式会被跳过。每个会话里也可以随时在顶部切换。")
                }
                Section("各模式的意思") {
                    ForEach(["default", "accept-edits", "auto", "plan"], id: \.self) { id in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(ModeLabel.title(id), systemImage: ModeLabel.icon(id))
                            Text(ModeLabel.detail(id) ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listRowBackground(GlassRowBackground())
            ForEach(store.machines) { m in
                if let c = store.client(for: m) { AgentRulesSection(client: c) }
            }
        }
        .orbitScreen()
        .navigationTitle("审批权限")
    }
}

@MainActor
private struct AgentRulesSection: View {
    @ObservedObject var client: BridgeClient
    @State private var text: String?
    @State private var file = ""
    @State private var error: String?

    var body: some View {
        Section {
            if let text {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            } else if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            } else {
                Button("读取电脑上 agy 的权限规则") { Task { await load() } }
                    .disabled(client.state != .connected)
            }
        } header: {
            Text("\(client.machine.name) 的权限规则")
        } footer: {
            Text(file.isEmpty
                 ? "只读显示。要修改，在电脑上的 agy 里用 /permissions。这些规则优先于审批模式。"
                 : "来自 \(file)，只读显示。要修改，在电脑上的 agy 里用 /permissions。")
        }
        .listRowBackground(GlassRowBackground())
    }

    private func load() async {
        do {
            let r = try await client.agentSettings()
            file = r.file
            if let s = r.settings, let data = try? JSONEncoder().encode(s),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                text = String(decoding: pretty, as: UTF8.self)
            } else {
                text = "电脑上还没有自定义的权限规则，用的是 agy 的默认设置。"
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 电脑与工作区

@MainActor
struct EnvironmentsView: View {
    @EnvironmentObject private var store: MachineStore

    var body: some View {
        List {
            ForEach(store.machines) { m in
                if let c = store.client(for: m) { EnvironmentSection(client: c) }
            }
            if store.machines.isEmpty {
                Text("还没有配对的电脑").foregroundStyle(.secondary).listRowBackground(GlassRowBackground())
            }
            Section {
                Text("工作区只能在电脑上用 -w 参数或一键脚本添加，手机上不能新增，避免代理被指到不该去的目录。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .listRowBackground(GlassRowBackground())
        }
        .orbitScreen()
        .navigationTitle("电脑与工作区")
    }
}

@MainActor
private struct EnvironmentSection: View {
    @ObservedObject var client: BridgeClient

    var body: some View {
        Section(client.machine.name) {
            LabeledContent("地址", value: client.machine.displayAddress)
            LabeledContent("状态", value: client.state == .connected ? "已连接" : "未连接")
            if client.state == .connected {
                LabeledContent("桥接版本", value: client.bridgeVersion)
                LabeledContent("代理", value: "\(client.agentName) \(client.agentVersion)")
                LabeledContent("直接运行终端命令", value: client.terminalEnabled ? "已开启" : "未开启")
                ForEach(client.workspaces, id: \.self) { w in
                    Label(w, systemImage: "folder").font(.footnote).lineLimit(1).truncationMode(.middle)
                }
            }
            if let w = client.versionWarning {
                Text(w).font(.footnote).foregroundStyle(.orange)
            }
        }
        .listRowBackground(GlassRowBackground())
        .onAppear { client.connect() }
    }
}
