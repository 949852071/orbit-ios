import SwiftUI
import PhotosUI

@MainActor
struct SessionView: View {
    @ObservedObject var client: BridgeClient
    let session: SessionSummary
    @State private var draft = ""
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var images: [Data] = []
    @State private var sending = false
    @State private var showThoughts = false
    @State private var toolsTab: WorkspaceToolsView.Tab?
    @State private var renaming = false
    @State private var renameDraft = ""
    @State private var showUsage = false
    @State private var voiceBase = ""
    @StateObject private var speech = SpeechInput()
    @AppStorage(Prefs.chatFont) private var chatFont = "medium"
    @AppStorage(Prefs.keepAwake) private var keepAwake = false
    @AppStorage(Prefs.voiceLocale) private var voiceLocale = "zh-CN"
    @FocusState private var inputFocused: Bool

    private var summary: SessionSummary {
        client.sessions.first(where: { $0.sessionId == session.sessionId }) ?? session
    }

    private var items: [ChatItem] { client.transcripts[session.sessionId]?.items ?? [] }
    private var isBusy: Bool { client.busySessions.contains(session.sessionId) }

    private var config: SessionConfig { client.sessionConfigs[session.sessionId] ?? SessionConfig() }

    var body: some View {
        VStack(spacing: 0) {
            if client.state != .connected {
                Label("没连上电脑，显示的是手机上缓存的记录", systemImage: "icloud.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .glassCard(Capsule())
                    .padding(.top, 4)
            }
            if !config.isEmpty {
                SessionControlBar(
                    config: config,
                    onMode: { v in change { try await client.setMode(v, for: session.sessionId) } },
                    onModel: { v in change { try await client.setModel(v, for: session.sessionId) } },
                    onOption: { opt, v in change { try await client.setOption(opt.id, value: v, for: session.sessionId) } }
                )
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            ChatRow(item: item, showThoughts: showThoughts, font: Prefs.chatFont(chatFont), textStyle: Prefs.chatTextStyle(chatFont), client: client) { request, optionId in
                                do { try client.answer(request, optionId: optionId) }
                                catch { client.lastError = error.localizedDescription }
                            }
                            .id(item.id)
                        }
                        if isBusy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("代理正在工作…").font(.footnote).foregroundStyle(.secondary)
                            }
                            .id("busy")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: items.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: items.last) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }
        .background(OrbitBackground())
        .navigationTitle(summary.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { toolsTab = .review } label: { Image(systemName: "sidebar.right") }
                    .keyboardShortcut("k", modifiers: .command)
                    .accessibilityLabel("审阅、文件和终端")
                Menu {
                    Section {
                        Button { renameDraft = summary.title; renaming = true } label: { Label("重命名", systemImage: "pencil") }
                        Button { update(pinned: !summary.pinned) } label: {
                            Label(summary.pinned ? "取消置顶" : "置顶", systemImage: summary.pinned ? "pin.slash" : "pin")
                        }
                        Button { client.markUnread(session.sessionId) } label: { Label("标为未读", systemImage: "circle.badge") }
                        Button { update(archived: !summary.archived) } label: {
                            Label(summary.archived ? "取消归档" : "归档", systemImage: summary.archived ? "tray.and.arrow.up" : "archivebox")
                        }
                    }
                    Section {
                        Menu {
                            Button("整段对话") { UIPasteboard.general.string = client.conversationText(session.sessionId) }
                            Button("最后一条回复") { UIPasteboard.general.string = client.lastAgentText(session.sessionId) ?? "" }
                            Button("会话 ID") { UIPasteboard.general.string = session.sessionId }
                        } label: { Label("复制", systemImage: "doc.on.doc") }
                    }
                    Section {
                        Button { toolsTab = .review } label: { Label("审阅改动", systemImage: "doc.text.magnifyingglass") }
                        Button { toolsTab = .files } label: { Label("打开文件", systemImage: "folder") }
                        Button { toolsTab = .terminal } label: { Label("终端", systemImage: "terminal") }
                        Button { showUsage = true } label: { Label("用量", systemImage: "chart.bar") }
                    }
                    Section {
                        Toggle("显示思考过程", isOn: $showThoughts)
                        Button("重新载入历史") { Task { try? await client.loadHistory(session.sessionId) } }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(item: $toolsTab) { tab in
            WorkspaceToolsView(client: client, session: summary, initialTab: tab)
        }
        .sheet(isPresented: $showUsage) {
            UsageSheet(usage: summary.usage, config: client.sessionConfigs[session.sessionId])
                .presentationDetents([.medium, .large])
        }
        .alert("重命名会话", isPresented: $renaming) {
            TextField("名字", text: $renameDraft)
            Button("保存") { update(title: renameDraft) }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            client.markSeen(session.sessionId)
            if keepAwake { UIApplication.shared.isIdleTimerDisabled = true }
        }
        .onDisappear {
            client.markSeen(session.sessionId)
            UIApplication.shared.isIdleTimerDisabled = false
            speech.stop()
        }
        .onChange(of: items.count) { _, _ in client.markSeen(session.sessionId) }
        .onChange(of: speech.transcript) { _, t in
            if speech.isRecording { draft = voiceBase.isEmpty ? t : voiceBase + " " + t }
        }
        .alert("语音输入", isPresented: Binding(get: { speech.error != nil }, set: { if !$0 { speech.error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(speech.error ?? "") }
        .task {
            do { try await client.loadHistory(session.sessionId) }
            catch { /* 刚新建的会话可能还没有历史，忽略 */ }
        }
        .onChange(of: pickedItems) { _, newItems in
            Task {
                var out: [Data] = []
                for it in newItems {
                    if let d = try? await it.loadTransferable(type: Data.self),
                       let img = UIImage(data: d),
                       let jpg = img.resizedForUpload().jpegData(compressionQuality: 0.8) {
                        out.append(jpg)
                    }
                }
                images = out
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if !images.isEmpty {
                HStack {
                    Label("\(images.count) 张图片", systemImage: "photo")
                        .font(.caption)
                    Spacer()
                    Button("移除") { images = []; pickedItems = [] }.font(.caption)
                }
                .padding(.horizontal)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if client.supportsImages {
                    PhotosPicker(selection: $pickedItems, maxSelectionCount: 4, matching: .images) {
                        Image(systemName: "photo.on.rectangle").font(.title3)
                    }
                    .disabled(isBusy)
                }
                Button {
                    if !speech.isRecording { voiceBase = draft }
                    speech.toggle(locale: voiceLocale)
                } label: {
                    Image(systemName: speech.isRecording ? "waveform.circle.fill" : "mic")
                        .font(.title3)
                        .symbolEffect(.pulse, isActive: speech.isRecording)
                }
                .tint(speech.isRecording ? .red : Theme.accent)
                .accessibilityLabel(speech.isRecording ? "停止语音输入" : "语音输入")
                TextField(isBusy ? "代理在工作，可以先打好下一条" : "让代理做点什么…", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.vertical, 6)
                    .focused($inputFocused)
                if isBusy {
                    Button {
                        Task { await client.cancel(session.sessionId) }
                    } label: {
                        Image(systemName: "stop.circle.fill").font(.title)
                    }
                    .tint(.red)
                    .keyboardShortcut(".", modifiers: .command)
                    .accessibilityLabel("取消这一轮")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }
                    .disabled(sending || (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty))
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("发送")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassCard(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }

    private func update(title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) {
        Task { @MainActor in
            do { try await client.updateSession(session.sessionId, title: title, pinned: pinned, archived: archived) }
            catch { client.lastError = error.localizedDescription }
        }
    }

    private func change(_ work: @escaping () async throws -> Void) {
        if Prefs.bool(Prefs.haptics, true) { UISelectionFeedbackGenerator().selectionChanged() }
        Task { @MainActor in
            do { try await work() } catch { client.lastError = error.localizedDescription }
        }
    }

    private func send() {
        speech.stop()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let imgs = images
        sending = true
        Task { @MainActor in
            defer { sending = false }
            do {
                try await client.sendPrompt(text, images: imgs, to: session.sessionId)
                draft = ""
                images = []
                pickedItems = []
            } catch {
                client.lastError = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct ChatRow: View {
    let item: ChatItem
    let showThoughts: Bool
    let font: Font
    let textStyle: UIFont.TextStyle
    let client: BridgeClient
    var onPermission: (PermissionRequest, String?) -> Void

    var body: some View {
        switch item.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 40)
                SelectableText(text: text, textStyle: textStyle, color: .white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        LinearGradient(colors: [Theme.userBubble, Color(red: 0.55, green: 0.38, blue: 0.98)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .shadow(color: Theme.userBubble.opacity(0.35), radius: 8, y: 3)
            }
        case .agent(let text):
            SelectableText(text: text, markdown: true, textStyle: textStyle)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(RoundedRectangle(cornerRadius: 18, style: .continuous))
        case .thought(let text):
            if showThoughts {
                Text(text)
                    .font(.footnote.italic())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        case .tool(let info):
            ToolRow(info: info)
        case .plan(let entries):
            VStack(alignment: .leading, spacing: 4) {
                Label("计划", systemImage: "list.bullet.clipboard").font(.caption.bold())
                ForEach(entries) { e in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: e.status == "completed" ? "checkmark.circle.fill"
                              : e.status == "in_progress" ? "circle.dotted" : "circle")
                            .foregroundStyle(e.status == "completed" ? Color.green : Color.secondary)
                        Text(e.content).font(.footnote)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .permission(let req, let chosen, let resolved):
            PermissionCard(request: req, resolved: resolved, chosen: chosen) { onPermission(req, $0) }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(RoundedRectangle(cornerRadius: 16, style: .continuous), tint: resolved ? nil : .orange)
        case .image(let id, let fromUser):
            HStack {
                if fromUser { Spacer(minLength: 60) }
                ChatImageView(imageId: id, client: client)
                if !fromUser { Spacer(minLength: 60) }
            }
        case .notice(let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

private struct ToolRow: View {
    let info: ToolInfo
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    statusIcon
                    Text(info.title).font(.footnote.weight(.medium)).lineLimit(expanded ? nil : 1)
                    Spacer()
                    if !info.detail.isEmpty || !info.diffs.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            if expanded {
                if !info.detail.isEmpty {
                    SelectableText(text: info.detail, textStyle: .caption1, color: .secondaryLabel, monospaced: true)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(info.diffs, id: \.self) { d in DiffView(diff: d) }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var statusIcon: some View {
        switch info.status {
        case "completed": Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case "failed": Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case "cancelled": Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case "in_progress": ProgressView().controlSize(.mini)
        default: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

private struct DiffView: View {
    let diff: DiffInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(diff.path).font(.caption2.bold()).padding(.bottom, 2)
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.prefix(300).enumerated()), id: \.offset) { _, l in
                        Text(l.text)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(l.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(l.color.opacity(0.08))
                    }
                    if lines.count > 300 {
                        Text("……还有 \(lines.count - 300) 行，请在电脑上查看").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private struct Line { let text: String; let color: Color }

    /// 简单的逐行对比：去掉首尾相同的行，中间部分显示为删除和新增。
    private var lines: [Line] {
        let old = (diff.oldText ?? "").components(separatedBy: "\n")
        let new = diff.newText.components(separatedBy: "\n")
        if diff.oldText == nil { return new.map { Line(text: "+ " + $0, color: .green) } }
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var endOld = old.count, endNew = new.count
        while endOld > start, endNew > start, old[endOld - 1] == new[endNew - 1] { endOld -= 1; endNew -= 1 }
        var out: [Line] = []
        if start > 0 { out.append(Line(text: "  …（前 \(start) 行没变）", color: .secondary)) }
        out += old[start..<endOld].map { Line(text: "- " + $0, color: .red) }
        out += new[start..<endNew].map { Line(text: "+ " + $0, color: .green) }
        if endNew < new.count { out.append(Line(text: "  …（后 \(new.count - endNew) 行没变）", color: .secondary)) }
        return out
    }
}

extension UIImage {
    /// 上传前把长边缩到 1600 像素以内，省流量也避免超过消息大小。
    func resizedForUpload(maxSide: CGFloat = 1600) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: target).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
