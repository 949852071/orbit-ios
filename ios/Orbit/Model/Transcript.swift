import Foundation

struct PermissionOption: Identifiable, Hashable {
    var id: String { optionId }
    let optionId: String
    let name: String
    let kind: String // allow_once / allow_always / reject_once / reject_always

    var isAllow: Bool { kind.hasPrefix("allow") }
}

struct PermissionRequest: Identifiable, Hashable {
    var id: String { requestId }
    let requestId: String
    let sessionId: String
    let toolTitle: String
    let toolKind: String
    let options: [PermissionOption]

    init?(_ v: JSONValue) {
        guard let rid = v["requestId"]?.string else { return nil }
        requestId = rid
        sessionId = v["sessionId"]?.string ?? ""
        let tc = v["toolCall"]
        toolTitle = tc?["title"]?.string ?? tc?["toolCallId"]?.string ?? "工具调用"
        toolKind = tc?["kind"]?.string ?? "other"
        options = (v["options"]?.array ?? []).compactMap { o in
            guard let id = o["optionId"]?.string else { return nil }
            return PermissionOption(optionId: id, name: o["name"]?.string ?? id, kind: o["kind"]?.string ?? "")
        }
    }
}

struct DiffInfo: Hashable {
    let path: String
    let oldText: String?
    let newText: String
}

struct ToolInfo: Hashable {
    var toolCallId: String
    var title: String
    var kind: String
    var status: String
    var detail: String
    var diffs: [DiffInfo]
}

struct PlanEntry: Hashable, Identifiable {
    let id = UUID()
    let content: String
    let status: String
}

struct ChatItem: Identifiable, Hashable {
    enum Kind: Hashable {
        case user(String)
        case agent(String)
        case thought(String)
        case tool(ToolInfo)
        case plan([PlanEntry])
        case permission(PermissionRequest, chosen: String?, resolved: Bool)
        /// 图片，id 是 ImageStore 里的编号
        case image(String, fromUser: Bool)
        case notice(String)
    }
    let id: String
    var kind: Kind
    var messageId: String?
}

/// 把 ACP 的 session/update 流还原成一条可显示的对话。
struct Transcript {
    private(set) var items: [ChatItem] = []

    mutating func reset() { items = [] }

    mutating func apply(update u: JSONValue) {
        let type = u["sessionUpdate"]?.string ?? ""
        let messageId = u["messageId"]?.string
        switch type {
        case "user_message_chunk" where Self.isImage(u["content"]):
            if let id = Self.imageId(u["content"]) { items.append(ChatItem(id: "img-\(UUID().uuidString)", kind: .image(id, fromUser: true))) }
        case "agent_message_chunk" where Self.isImage(u["content"]):
            if let id = Self.imageId(u["content"]) { items.append(ChatItem(id: "img-\(UUID().uuidString)", kind: .image(id, fromUser: false))) }
        case "user_message_chunk":
            appendText(Self.text(of: u["content"]), messageId: messageId) { .user($0) } match: {
                if case .user(let t) = $0 { return t }; return nil
            }
        case "agent_message_chunk":
            appendText(Self.text(of: u["content"]), messageId: messageId) { .agent($0) } match: {
                if case .agent(let t) = $0 { return t }; return nil
            }
        case "agent_thought_chunk":
            appendText(Self.text(of: u["content"]), messageId: messageId) { .thought($0) } match: {
                if case .thought(let t) = $0 { return t }; return nil
            }
        case "tool_call":
            let id = u["toolCallId"]?.string ?? UUID().uuidString
            let info = ToolInfo(
                toolCallId: id,
                title: u["title"]?.string ?? "工具调用",
                kind: u["kind"]?.string ?? "other",
                status: u["status"]?.string ?? "pending",
                detail: Self.contentText(u["content"]),
                diffs: Self.diffs(u["content"])
            )
            if let i = toolIndex(id) { items[i].kind = .tool(info) } else {
                items.append(ChatItem(id: "tool-\(id)", kind: .tool(info)))
            }
        case "tool_call_update":
            let id = u["toolCallId"]?.string ?? ""
            guard let i = toolIndex(id), case .tool(var info) = items[i].kind else {
                // 没见过开头的工具调用，当作新的
                var copy = u.object ?? [:]
                copy["sessionUpdate"] = "tool_call"
                apply(update: .object(copy))
                return
            }
            if let t = u["title"]?.string { info.title = t }
            if let k = u["kind"]?.string { info.kind = k }
            if let s = u["status"]?.string { info.status = s }
            if u["content"] != nil {
                let text = Self.contentText(u["content"])
                if !text.isEmpty { info.detail = text }
                let d = Self.diffs(u["content"])
                if !d.isEmpty { info.diffs = d }
            }
            items[i].kind = .tool(info)
        case "plan", "plan_update":
            let entries = (u["entries"]?.array ?? []).map {
                PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending")
            }
            if let i = items.lastIndex(where: { if case .plan = $0.kind { return true }; return false }) {
                items[i].kind = .plan(entries)
            } else {
                items.append(ChatItem(id: "plan-\(UUID().uuidString)", kind: .plan(entries)))
            }
        case "current_mode_update":
            if let m = u["currentModeId"]?.string { notice("审批模式：\(ModeLabel.title(m))") }
        case "notice":
            notice(Self.text(of: u["content"]).isEmpty ? (u["message"]?.string ?? "提示") : Self.text(of: u["content"]))
        default:
            break // available_commands_update、usage_update 等先不显示
        }
    }

    mutating func addPermission(_ p: PermissionRequest) {
        guard !items.contains(where: { $0.id == "perm-\(p.requestId)" }) else { return }
        items.append(ChatItem(id: "perm-\(p.requestId)", kind: .permission(p, chosen: nil, resolved: false)))
    }

    mutating func resolvePermission(_ requestId: String, optionId: String?) {
        guard let i = items.firstIndex(where: { $0.id == "perm-\(requestId)" }),
              case .permission(let p, _, _) = items[i].kind else { return }
        items[i].kind = .permission(p, chosen: optionId, resolved: true)
    }

    mutating func turnEnded(_ reason: String, message: String?) {
        switch reason {
        case "end_turn": break
        case "cancelled": notice("已取消")
        case "max_tokens": notice("回复达到长度上限")
        case "max_turn_requests": notice("这一轮的请求次数到上限了")
        case "refusal": notice("代理拒绝了这条请求")
        case "error": notice("出错了：\(message ?? "未知错误")")
        default: notice("结束：\(reason)")
        }
    }

    mutating func notice(_ text: String) {
        items.append(ChatItem(id: "n-\(UUID().uuidString)", kind: .notice(text)))
    }

    // MARK: - 工具函数

    private mutating func appendText(_ text: String, messageId: String?,
                                     make: (String) -> ChatItem.Kind,
                                     match: (ChatItem.Kind) -> String?) {
        guard !text.isEmpty else { return }
        if let last = items.indices.last, let existing = match(items[last].kind),
           messageId == nil || items[last].messageId == nil || items[last].messageId == messageId {
            items[last].kind = make(existing + text)
            if items[last].messageId == nil { items[last].messageId = messageId }
        } else {
            items.append(ChatItem(id: "m-\(UUID().uuidString)", kind: make(text), messageId: messageId))
        }
    }

    private func toolIndex(_ id: String) -> Int? {
        items.lastIndex { $0.id == "tool-\(id)" }
    }

    static func isImage(_ block: JSONValue?) -> Bool {
        block?["type"]?.string == "image"
    }

    /// 电脑发来的是编号；老版本或代理直接给的是 base64 数据，就先存到手机上再用编号。
    static func imageId(_ block: JSONValue?) -> String? {
        if let id = block?["imageId"]?.string { return id }
        if let b64 = block?["data"]?.string, let data = Data(base64Encoded: b64) { return ImageStore.shared.save(data) }
        return nil
    }

    static func text(of block: JSONValue?) -> String {
        guard let b = block else { return "" }
        switch b["type"]?.string {
        case "text": return b["text"]?.string ?? ""
        case "resource_link": return b["uri"]?.string ?? b["name"]?.string ?? ""
        case "resource": return b["resource"]?["text"]?.string ?? b["resource"]?["uri"]?.string ?? ""
        case "image": return "[图片]"
        default: return b["text"]?.string ?? ""
        }
    }

    static func contentText(_ content: JSONValue?) -> String {
        guard let arr = content?.array else { return "" }
        var parts: [String] = []
        for c in arr {
            switch c["type"]?.string {
            case "content": parts.append(text(of: c["content"]))
            case "diff": parts.append("修改 \(c["path"]?.string ?? "文件")")
            case "terminal": parts.append("终端输出（在电脑上查看）")
            default: break
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func diffs(_ content: JSONValue?) -> [DiffInfo] {
        (content?.array ?? []).compactMap { c in
            guard c["type"]?.string == "diff" else { return nil }
            return DiffInfo(path: c["path"]?.string ?? "", oldText: c["oldText"]?.string, newText: c["newText"]?.string ?? "")
        }
    }
}
