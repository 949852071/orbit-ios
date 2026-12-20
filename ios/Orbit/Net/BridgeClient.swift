import Foundation
import SwiftUI

struct AuthMethod: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
}

struct SessionSummary: Identifiable, Hashable {
    var id: String { sessionId }
    let sessionId: String
    var workspace: String?
    var title: String
    var busy: Bool
    var updatedAt: Date
    var pinned: Bool = false
    var archived: Bool = false
    var preview: String = ""
    var usage: JSONValue?
    var stale: Bool = false

    init(_ v: JSONValue) {
        sessionId = v["sessionId"]?.string ?? ""
        workspace = v["workspace"]?.string ?? v["cwd"]?.string
        title = v["title"]?.string ?? ""
        busy = v["busy"]?.bool ?? false
        if let ms = v["updatedAt"]?.double { updatedAt = Date(timeIntervalSince1970: ms / 1000) }
        else if let s = v["updatedAt"]?.string, let d = ISO8601DateFormatter().date(from: s) { updatedAt = d }
        else { updatedAt = Date() }
        pinned = v["pinned"]?.bool ?? false
        archived = v["archived"]?.bool ?? false
        preview = v["preview"]?.string ?? ""
        if let u = v["usage"], !u.isNull { usage = u }
        stale = v["stale"]?.bool ?? false
    }

    /// 存进手机缓存时用的格式，和电脑发来的一样。
    var json: JSONValue {
        var o: [String: JSONValue] = [
            "sessionId": .string(sessionId), "title": .string(title), "busy": .bool(false),
            "updatedAt": .number(updatedAt.timeIntervalSince1970 * 1000),
            "pinned": .bool(pinned), "archived": .bool(archived), "preview": .string(preview), "stale": .bool(stale),
        ]
        if let workspace { o["workspace"] = .string(workspace) }
        if let usage { o["usage"] = usage }
        return .object(o)
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        let folder = workspace.map { ($0 as NSString).lastPathComponent } ?? "会话"
        return "\(folder) · \(sessionId.suffix(6))"
    }
}

struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 与一台电脑上的 orbit-bridge 之间的连接。所有状态都在主线程更新，供 SwiftUI 直接使用。
@MainActor
final class BridgeClient: ObservableObject {
    enum State: Equatable {
        case idle, connecting, connected
        case failed(String)
    }

    @Published private(set) var machine: Machine
    @Published private(set) var state: State = .idle
    @Published private(set) var bridgeVersion: String = ""
    @Published private(set) var agentRunning = false
    @Published private(set) var agentName: String = ""
    @Published private(set) var agentVersion: String = ""
    @Published private(set) var agentError: String?
    @Published private(set) var supportsImages = false
    @Published private(set) var authMethods: [AuthMethod] = []
    @Published private(set) var workspaces: [String] = []
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var remoteSessions: [SessionSummary] = []
    @Published private(set) var transcripts: [String: Transcript] = [:]
    @Published private(set) var busySessions: Set<String> = []
    @Published private(set) var pendingPermissions: [PermissionRequest] = []
    @Published private(set) var sessionConfigs: [String: SessionConfig] = [:]
    @Published var lastError: String?
    @Published var needsLogin = false
    @Published private(set) var terminalEnabled = false
    @Published private(set) var phoneLoginAvailable = false
    @Published private(set) var loginOutput = ""
    @Published private(set) var loginRunning = false
    @Published private(set) var loginExitCode: Int?
    @Published private(set) var versionWarning: String?
    @Published private(set) var lastSeen: [String: Double] = [:]
    @Published private(set) var terminalRuns: [String: TerminalRun] = [:]

    /// 这个 App 说的消息格式版本，和 bridge.js 里的 PROTOCOL 对应。
    static let expectedProtocol = 3

    private(set) var wantsConnection = false
    private let envelope: Envelope
    private var task: URLSessionWebSocketTask?
    private var nextRid = 1
    private var waiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var reconnectDelay: Double = 1
    private var pingTimer: Timer?
    private var generation = 0

    init(machine: Machine, keyData: Data) {
        self.machine = machine
        self.envelope = Envelope(keyData: keyData)
        if let d = UserDefaults.standard.dictionary(forKey: lastSeenKey) as? [String: Double] { lastSeen = d }
        loadCache()
    }

    private var lastSeenKey: String { "orbit.lastSeen.\(machine.id.uuidString)" }

    // MARK: - 手机上的缓存：断线、重开 App 或电脑重启后，旧会话照样能看

    /// 每个会话的原始事件（和电脑上 history 的格式一样），用来重建对话和存盘。
    private var rawEvents: [String: [JSONValue]] = [:]
    private var saveTask: Task<Void, Never>?
    @Published private(set) var showingCachedData = false

    static func cacheDir(for id: UUID) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OrbitCache", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func deleteCache(for id: UUID) {
        try? FileManager.default.removeItem(at: cacheDir(for: id))
    }

    static func deleteAllCaches() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent("OrbitCache", isDirectory: true))
    }

    private var cacheDir: URL { Self.cacheDir(for: machine.id) }

    private func eventsFile(_ sid: String) -> URL {
        let safe = sid.replacingOccurrences(of: "/", with: "_")
        return cacheDir.appendingPathComponent("events-\(safe).json")
    }

    private func loadCache() {
        let dir = cacheDir
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("sessions.json")),
              let list = try? JSONValue.decode(data).array else { return }
        sessions = list.map(SessionSummary.init).sorted { $0.updatedAt > $1.updatedAt }
        for s in sessions {
            if let d = try? Data(contentsOf: eventsFile(s.sessionId)), let events = try? JSONValue.decode(d).array {
                rawEvents[s.sessionId] = events
                transcripts[s.sessionId] = Self.buildTranscript(events, sessionId: s.sessionId)
            }
        }
        showingCachedData = !sessions.isEmpty
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.saveCacheNow()
        }
    }

    func saveCacheNow() {
        let dir = cacheDir
        let sessionsJSON = JSONValue.array(sessions.map(\.json))
        let events = rawEvents
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let d = try? sessionsJSON.encoded() {
                try? d.write(to: dir.appendingPathComponent("sessions.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            for (sid, list) in events {
                let safe = sid.replacingOccurrences(of: "/", with: "_")
                if let d = try? JSONValue.array(Array(list.suffix(3000))).encoded() {
                    try? d.write(to: dir.appendingPathComponent("events-\(safe).json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
        }
    }

    /// 电脑报来的会话为准；电脑已经没有、但手机上还缓存着记录的旧会话也留着，只能看不能继续。
    private func mergeWithCache(_ remote: [SessionSummary]) -> [SessionSummary] {
        var out = remote
        let known = Set(remote.map(\.sessionId))
        for s in sessions where !known.contains(s.sessionId) && !(rawEvents[s.sessionId]?.isEmpty ?? true) {
            var copy = s
            copy.stale = true
            copy.busy = false
            out.append(copy)
        }
        return out.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func appendRaw(_ sid: String, _ event: JSONValue) {
        rawEvents[sid, default: []].append(event)
        if rawEvents[sid]!.count > 3500 { rawEvents[sid]!.removeFirst(rawEvents[sid]!.count - 3000) }
        scheduleSave()
    }

    static func buildTranscript(_ events: [JSONValue], sessionId: String) -> Transcript {
        var t = Transcript()
        for e in events {
            switch e["kind"]?.string {
            case "update": if let u = e["update"] { t.apply(update: u) }
            case "permission":
                var o = e.object ?? [:]
                o["sessionId"] = .string(sessionId)
                if let p = PermissionRequest(.object(o)) { t.addPermission(p) }
            case "permissionResolved":
                if let rid = e["requestId"]?.string { t.resolvePermission(rid, optionId: e["optionId"]?.string) }
            case "turnEnded":
                t.turnEnded(e["stopReason"]?.string ?? "end_turn", message: e["message"]?.string)
            default: break
            }
        }
        return t
    }

    // MARK: - 连接

    func connect() {
        wantsConnection = true
        guard state != .connecting, state != .connected else { return }
        guard let url = machine.webSocketURL else {
            state = .failed("地址无效：\(machine.displayAddress)")
            return
        }
        generation += 1
        let gen = generation
        state = .connecting
        let t = URLSession.shared.webSocketTask(with: url)
        t.maximumMessageSize = 32 * 1024 * 1024
        task = t
        t.resume()
        receiveLoop(t, gen: gen)
        Task {
            do {
                let welcome = try await call(["type": "hello"], timeout: 45)
                guard gen == generation else { return }
                applyWelcome(welcome)
                showingCachedData = false
                state = .connected
                scheduleSave()
                reconnectDelay = 1
                startPing()
            } catch {
                guard gen == generation else { return }
                fail(error.localizedDescription)
            }
        }
    }

    func update(machine m: Machine) {
        let was = wantsConnection
        disconnect()
        machine = m
        if was { connect() }
    }

    func disconnect() {
        wantsConnection = false
        generation += 1
        stopPing()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failWaiters(BridgeError(message: "已断开"))
        state = .idle
    }

    private func fail(_ message: String) {
        stopPing()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failWaiters(BridgeError(message: message))
        state = .failed(message)
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wantsConnection else { return }
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 30)
        let gen = generation
        Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard self.wantsConnection, gen == self.generation else { return }
            if case .failed = self.state { self.connect() }
        }
    }

    private func startPing() {
        stopPing()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let t = self.task else { return }
                t.sendPing { err in
                    if let err {
                        Task { @MainActor in self.fail("连接中断：\(err.localizedDescription)") }
                    }
                }
            }
        }
    }

    private func stopPing() {
        pingTimer?.invalidate()
        pingTimer = nil
    }

    private func failWaiters(_ error: Error) {
        let w = waiters
        waiters = [:]
        for c in w.values { c.resume(throwing: error) }
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask, gen: Int) {
        Task {
            while true {
                do {
                    let message = try await t.receive()
                    guard gen == self.generation else { return }
                    switch message {
                    case .string(let s): self.handleFrame(s)
                    case .data(let d): self.handleFrame(String(decoding: d, as: UTF8.self))
                    @unknown default: break
                    }
                } catch {
                    guard gen == self.generation else { return }
                    let reason: String
                    if t.closeCode == .policyViolation {
                        reason = "电脑拒绝了连接：配对密钥不对或已更换，请重新扫码配对"
                    } else if (error as NSError).code == NSURLErrorServerCertificateUntrusted
                                || (error as NSError).code == NSURLErrorSecureConnectionFailed {
                        reason = "连不上 \(self.machine.displayAddress)：服务器的 TLS 证书不被 iPhone 信任，请用正规证书（例如 Let's Encrypt）"
                    } else {
                        reason = "连不上 \(self.machine.displayAddress)：\(error.localizedDescription)"
                    }
                    self.fail(reason)
                    return
                }
            }
        }
    }

    // MARK: - 收发

    private func send(_ msg: JSONValue) throws {
        guard let t = task else { throw BridgeError(message: "未连接") }
        let frame = try envelope.seal(msg)
        t.send(.string(frame)) { [weak self] err in
            if let err {
                Task { @MainActor in self?.lastError = "发送失败：\(err.localizedDescription)" }
            }
        }
    }

    /// 发一条请求并等待带同一 rid 的回复。
    @discardableResult
    func call(_ msg: JSONValue, timeout: Double = 60) async throws -> JSONValue {
        let rid = nextRid
        nextRid += 1
        var obj = msg.object ?? [:]
        obj["rid"] = .number(Double(rid))
        let payload = JSONValue.object(obj)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
            waiters[rid] = cont
            do { try send(payload) } catch {
                waiters[rid] = nil
                cont.resume(throwing: error)
                return
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let c = self.waiters.removeValue(forKey: rid) {
                    c.resume(throwing: BridgeError(message: "电脑没有及时回应（\(Int(timeout)) 秒）"))
                }
            }
        }
    }

    private func handleFrame(_ frame: String) {
        let msg: JSONValue
        do { msg = try envelope.open(frame) } catch {
            if (error as? EnvelopeError) == .replayed { return }
            fail(error.localizedDescription)
            return
        }
        let type = msg["type"]?.string ?? ""
        if let rid = msg["rid"]?.int, let cont = waiters.removeValue(forKey: rid) {
            if type == "error" {
                let text = msg["message"]?.string ?? "未知错误"
                if Self.looksLikeAuthError(msg) { needsLogin = true }
                cont.resume(throwing: BridgeError(message: text))
            } else {
                cont.resume(returning: msg)
            }
        }
        handleEvent(type, msg)
    }

    private static func looksLikeAuthError(_ msg: JSONValue) -> Bool {
        if msg["code"]?.int == -32000 { return true }
        let t = (msg["message"]?.string ?? "").lowercased()
        return t.contains("auth") || t.contains("login") || t.contains("sign in") || t.contains("登录")
    }

    private func handleEvent(_ type: String, _ msg: JSONValue) {
        switch type {
        case "update":
            guard let sid = msg["sessionId"]?.string, let u = msg["update"] else { return }
            ensureSessionKnown(sid)
            transcripts[sid, default: Transcript()].apply(update: u)
            appendRaw(sid, ["kind": "update", "update": u])
            if u["sessionUpdate"]?.string == "session_info_update", let title = u["title"]?.string,
               let i = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[i].title = title
            }
            if u["sessionUpdate"]?.string == "usage_update", let i = sessions.firstIndex(where: { $0.sessionId == sid }) {
                sessions[i].usage = u
            }
            if let i = sessions.firstIndex(where: { $0.sessionId == sid }) { sessions[i].updatedAt = Date() }
        case "loginOutput":
            loginOutput += msg["data"]?.string ?? ""
        case "loginExit":
            loginRunning = false
            loginExitCode = msg["code"]?.int
            if loginExitCode == 0 { needsLogin = false }
        case "terminalOutput":
            guard let id = msg["runId"]?.string else { return }
            terminalRuns[id, default: TerminalRun(command: "")].output += msg["data"]?.string ?? ""
        case "terminalExit":
            guard let id = msg["runId"]?.string else { return }
            terminalRuns[id, default: TerminalRun(command: "")].running = false
            terminalRuns[id]?.exitCode = msg["code"]?.int
        case "sessionConfig":
            if let sid = msg["sessionId"]?.string { sessionConfigs[sid] = SessionConfig(msg) }
        case "turnStarted":
            if let sid = msg["sessionId"]?.string { busySessions.insert(sid) }
        case "turnEnded":
            guard let sid = msg["sessionId"]?.string else { return }
            busySessions.remove(sid)
            let reason = msg["stopReason"]?.string ?? "end_turn"
            transcripts[sid, default: Transcript()].turnEnded(reason, message: msg["message"]?.string)
            var ended: [String: JSONValue] = ["kind": "turnEnded", "stopReason": .string(reason)]
            if let m = msg["message"]?.string { ended["message"] = .string(m) }
            appendRaw(sid, .object(ended))
            if reason == "error", Self.looksLikeAuthError(msg) { needsLogin = true }
            if Prefs.bool(Prefs.notify, true) {
                Notifier.shared.notify(title: machine.name, body: reason == "end_turn" ? "代理完成了这一轮，等你看结果" : "这一轮结束：\(reason)")
            }
            if reason == "end_turn", Prefs.bool(Prefs.speakReplies, false), let last = lastAgentText(sid) {
                Speaker.shared.speak(last, locale: Prefs.string(Prefs.voiceLocale, "zh-CN"))
            }
        case "permissionRequest":
            guard let p = PermissionRequest(msg) else { return }
            if !pendingPermissions.contains(where: { $0.requestId == p.requestId }) { pendingPermissions.append(p) }
            transcripts[p.sessionId, default: Transcript()].addPermission(p)
            appendRaw(p.sessionId, ["kind": "permission", "requestId": .string(p.requestId),
                                    "toolCall": msg["toolCall"] ?? .null, "options": msg["options"] ?? .array([])])
            if Prefs.bool(Prefs.notify, true) {
                Notifier.shared.notify(title: machine.name, body: "代理请求批准：\(p.toolTitle)")
            }
        case "permissionResolved":
            guard let rid = msg["requestId"]?.string else { return }
            let p = pendingPermissions.first { $0.requestId == rid }
            pendingPermissions.removeAll { $0.requestId == rid }
            var resolved: [String: JSONValue] = ["kind": "permissionResolved", "requestId": .string(rid)]
            if let o = msg["optionId"]?.string { resolved["optionId"] = .string(o) }
            if let p { appendRaw(p.sessionId, .object(resolved)) }
            if let p { transcripts[p.sessionId]?.resolvePermission(rid, optionId: msg["optionId"]?.string) }
            else { for k in transcripts.keys { transcripts[k]?.resolvePermission(rid, optionId: msg["optionId"]?.string) } }
        case "agentStatus":
            agentRunning = msg["running"]?.bool ?? false
            if !agentRunning { busySessions.removeAll(); pendingPermissions.removeAll() }
        case "sessionsChanged":
            Task { try? await refreshSessions() }
        case "error":
            if msg["rid"] == nil { lastError = msg["message"]?.string }
        default:
            break
        }
    }

    private func applyWelcome(_ w: JSONValue) {
        bridgeVersion = w["bridge"]?["version"]?.string ?? ""
        terminalEnabled = w["features"]?["terminal"]?.bool ?? false
        phoneLoginAvailable = w["features"]?["phoneLogin"]?.bool ?? false
        let proto = w["bridge"]?["protocol"]?.int ?? 1
        if proto < Self.expectedProtocol {
            versionWarning = "电脑端桥接程序是旧版（\(bridgeVersion.isEmpty ? "未知版本" : bridgeVersion)）。请在电脑上 git pull 后重启，否则部分功能用不了。"
        } else if proto > Self.expectedProtocol {
            versionWarning = "电脑端桥接程序比这个 App 新（\(bridgeVersion)），请安装最新的 IPA。"
        } else {
            versionWarning = nil
        }
        let agent = w["agent"]
        agentRunning = agent?["running"]?.bool ?? false
        agentError = agent?["error"]?.string
        agentName = agent?["info"]?["title"]?.string ?? agent?["info"]?["name"]?.string ?? ""
        agentVersion = agent?["info"]?["version"]?.string ?? ""
        supportsImages = agent?["capabilities"]?["promptCapabilities"]?["image"]?.bool ?? false
        authMethods = (agent?["authMethods"]?.array ?? []).compactMap { m in
            guard let id = m["id"]?.string else { return nil }
            return AuthMethod(id: id, name: m["name"]?.string ?? id, description: m["description"]?.string)
        }
        workspaces = (w["workspaces"]?.array ?? []).compactMap { $0.string }
        sessions = mergeWithCache((w["sessions"]?.array ?? []).map(SessionSummary.init))
        busySessions = Set(sessions.filter(\.busy).map(\.sessionId))
        pendingPermissions = (w["pendingPermissions"]?.array ?? []).compactMap(PermissionRequest.init)
    }

    private func ensureSessionKnown(_ sid: String) {
        if !sessions.contains(where: { $0.sessionId == sid }) {
            sessions.insert(SessionSummary(["sessionId": .string(sid)]), at: 0)
        }
    }

    // MARK: - 操作

    func refreshSessions() async throws {
        let r = try await call(["type": "listSessions"])
        sessions = mergeWithCache((r["sessions"]?.array ?? []).map(SessionSummary.init))
        let known = Set(sessions.map(\.sessionId))
        remoteSessions = (r["remote"]?.array ?? []).map(SessionSummary.init).filter { !known.contains($0.sessionId) }
    }

    func newSession(workspaceIndex: Int) async throws -> SessionSummary {
        let r = try await call(["type": "newSession", "workspace": .number(Double(workspaceIndex))], timeout: 90)
        let s = SessionSummary(r["session"] ?? .null)
        if !sessions.contains(where: { $0.sessionId == s.sessionId }) { sessions.insert(s, at: 0) }
        transcripts[s.sessionId] = Transcript()
        sessionConfigs[s.sessionId] = SessionConfig(r)
        needsLogin = false
        markSeen(s.sessionId)
        let preferred = Prefs.string(Prefs.defaultMode, "")
        if !preferred.isEmpty, let cfg = sessionConfigs[s.sessionId], cfg.currentMode != preferred,
           cfg.modeChoices.contains(where: { $0.value == preferred }) {
            try? await setMode(preferred, for: s.sessionId)
        }
        return s
    }

    func loadSession(_ s: SessionSummary) async throws {
        var t = Transcript()
        t.reset()
        transcripts[s.sessionId] = t
        var msg: JSONValue = ["type": "loadSession", "sessionId": .string(s.sessionId)]
        if let w = s.workspace, var o = msg.object { o["workspace"] = .string(w); msg = .object(o) }
        let r = try await call(msg, timeout: 120)
        sessionConfigs[s.sessionId] = SessionConfig(r)
        if !sessions.contains(where: { $0.sessionId == s.sessionId }) { sessions.insert(s, at: 0) }
        remoteSessions.removeAll { $0.sessionId == s.sessionId }
    }

    /// 打开会话时拉一次完整历史（电脑上保存的最近 3000 条事件）。
    func loadHistory(_ sessionId: String) async throws {
        let r = try await call(["type": "history", "sessionId": .string(sessionId)])
        let remote = r["events"]?.array ?? []
        let cached = rawEvents[sessionId] ?? []
        // 电脑上的记录更全就用电脑的；电脑那边没了（比如旧版桥接重启过）就保留手机上的缓存
        let events = remote.count >= cached.count || cached.isEmpty ? remote : cached
        rawEvents[sessionId] = events
        scheduleSave()
        var t = Self.buildTranscript(events, sessionId: sessionId)
        // 还没处理的审批，保持可点
        for p in pendingPermissions where p.sessionId == sessionId { t.addPermission(p) }
        transcripts[sessionId] = t
        let cfg = SessionConfig(r)
        if !cfg.isEmpty || sessionConfigs[sessionId] == nil { sessionConfigs[sessionId] = cfg }
        if r["busy"]?.bool == true { busySessions.insert(sessionId) } else { busySessions.remove(sessionId) }
    }

    /// 手机上没有这张图时，从电脑上取回来存好。
    func fetchImage(_ imageId: String) async throws {
        let r = try await call(["type": "getImage", "imageId": .string(imageId)], timeout: 60)
        guard let b64 = r["data"]?.string, let data = Data(base64Encoded: b64) else {
            throw BridgeError(message: "电脑没有返回图片")
        }
        ImageStore.shared.save(data)
    }

    func sendPrompt(_ text: String, images: [Data] = [], to sessionId: String) async throws {
        for d in images { ImageStore.shared.save(d) }
        var msg: [String: JSONValue] = ["type": "prompt", "sessionId": .string(sessionId), "text": .string(text)]
        if !images.isEmpty {
            msg["images"] = .array(images.map { (d: Data) -> JSONValue in
                ["mimeType": "image/jpeg", "data": .string(d.base64EncodedString())]
            })
        }
        try await call(.object(msg), timeout: 60)
        busySessions.insert(sessionId)
    }

    // MARK: - 会话管理

    func isUnread(_ s: SessionSummary) -> Bool {
        guard !busySessions.contains(s.sessionId) else { return false }
        guard let seen = lastSeen[s.sessionId] else { return false }
        return s.updatedAt.timeIntervalSince1970 > seen + 1
    }

    func markSeen(_ sessionId: String) {
        lastSeen[sessionId] = Date().timeIntervalSince1970
        UserDefaults.standard.set(lastSeen, forKey: lastSeenKey)
    }

    func markUnread(_ sessionId: String) {
        lastSeen[sessionId] = 0
        UserDefaults.standard.set(lastSeen, forKey: lastSeenKey)
    }

    func updateSession(_ sessionId: String, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) async throws {
        var msg: [String: JSONValue] = ["type": "updateSession", "sessionId": .string(sessionId)]
        if let title { msg["title"] = .string(title) }
        if let pinned { msg["pinned"] = .bool(pinned) }
        if let archived { msg["archived"] = .bool(archived) }
        let r = try await call(.object(msg))
        let s = SessionSummary(r["session"] ?? .null)
        if let i = sessions.firstIndex(where: { $0.sessionId == sessionId }) { sessions[i] = s }
    }

    func lastAgentText(_ sessionId: String) -> String? {
        for item in (transcripts[sessionId]?.items ?? []).reversed() {
            if case .agent(let t) = item.kind { return t }
        }
        return nil
    }

    func conversationText(_ sessionId: String) -> String {
        var lines: [String] = []
        for item in transcripts[sessionId]?.items ?? [] {
            switch item.kind {
            case .user(let t): lines.append("我：\(t)")
            case .agent(let t): lines.append("代理：\(t)")
            case .tool(let info): lines.append("【\(info.title)】\(info.status)")
            case .notice(let t): lines.append("（\(t)）")
            default: break
            }
        }
        return lines.joined(separator: "\n\n")
    }

    // MARK: - 文件、改动、终端

    func listFiles(workspace: String, path: String) async throws -> [FileEntry] {
        let r = try await call(["type": "listFiles", "workspace": .string(workspace), "path": .string(path)])
        return (r["entries"]?.array ?? []).map(FileEntry.init)
    }

    func readFile(workspace: String, path: String) async throws -> FileContent {
        let r = try await call(["type": "readFile", "workspace": .string(workspace), "path": .string(path)])
        return FileContent(r)
    }

    func gitChanges(workspace: String) async throws -> GitChanges {
        let r = try await call(["type": "gitChanges", "workspace": .string(workspace)], timeout: 60)
        return GitChanges(r)
    }

    func runCommand(_ command: String, workspace: String) async throws -> String {
        let r = try await call(["type": "runCommand", "workspace": .string(workspace), "command": .string(command)])
        guard let id = r["runId"]?.string else { throw BridgeError(message: "电脑没有返回运行编号") }
        terminalRuns[id] = TerminalRun(command: command)
        return id
    }

    func killCommand(_ runId: String) async {
        _ = try? await call(["type": "killCommand", "runId": .string(runId)])
    }

    func agentSettings() async throws -> (file: String, settings: JSONValue?) {
        let r = try await call(["type": "agentSettings"])
        let s = r["settings"]
        return (r["file"]?.string ?? "", (s?.isNull ?? true) ? nil : s)
    }

    // MARK: - 审批模式和模型

    func setMode(_ value: String, for sessionId: String) async throws {
        let cfg = sessionConfigs[sessionId] ?? SessionConfig()
        let r: JSONValue
        if let configId = cfg.modeConfigId {
            r = try await call(["type": "setConfigOption", "sessionId": .string(sessionId),
                                "configId": .string(configId), "value": .string(value)])
        } else {
            r = try await call(["type": "setMode", "sessionId": .string(sessionId), "modeId": .string(value)])
        }
        sessionConfigs[sessionId] = SessionConfig(r)
    }

    func setModel(_ value: String, for sessionId: String) async throws {
        let cfg = sessionConfigs[sessionId] ?? SessionConfig()
        let r: JSONValue
        if let configId = cfg.modelConfigId {
            r = try await call(["type": "setConfigOption", "sessionId": .string(sessionId),
                                "configId": .string(configId), "value": .string(value)])
        } else {
            r = try await call(["type": "setModel", "sessionId": .string(sessionId), "modelId": .string(value)])
        }
        sessionConfigs[sessionId] = SessionConfig(r)
    }

    func setOption(_ configId: String, value: String, for sessionId: String) async throws {
        let r = try await call(["type": "setConfigOption", "sessionId": .string(sessionId),
                                "configId": .string(configId), "value": .string(value)])
        sessionConfigs[sessionId] = SessionConfig(r)
    }

    func cancel(_ sessionId: String) async {
        _ = try? await call(["type": "cancel", "sessionId": .string(sessionId)])
    }

    func answer(_ p: PermissionRequest, optionId: String?) throws {
        var msg: [String: JSONValue] = ["type": "permission", "requestId": .string(p.requestId)]
        if let optionId { msg["optionId"] = .string(optionId) }
        try send(.object(msg))
        pendingPermissions.removeAll { $0.requestId == p.requestId }
        transcripts[p.sessionId]?.resolvePermission(p.requestId, optionId: optionId)
    }

    /// 让电脑上的 agy 走它自己的 Google 账号登录流程（通常会在电脑上打开浏览器）。
    func authenticate(_ method: AuthMethod) async throws {
        do {
            try await call(["type": "authenticate", "methodId": .string(method.id)], timeout: 300)
        } catch {
            let text = error.localizedDescription
            if text.lowercased().contains("browser") || text.lowercased().contains("display") {
                throw BridgeError(message: "电脑没有图形界面，打不开浏览器。请改用「在手机上登录 Google 账号」。")
            }
            throw error
        }
        needsLogin = false
    }

    /// 在手机上完成 agy login --no-browser：电脑把登录链接发过来，手机把授权码发回去。
    func startPhoneLogin() async throws {
        loginOutput = ""
        loginExitCode = nil
        loginRunning = true
        do { try await call(["type": "loginStart"]) } catch { loginRunning = false; throw error }
    }

    func sendLoginCode(_ code: String) async throws {
        try await call(["type": "loginInput", "text": .string(code)])
    }

    func cancelPhoneLogin() async {
        _ = try? await call(["type": "loginCancel"])
        loginRunning = false
    }

    func checkSignedIn() async throws -> Bool {
        let r = try await call(["type": "loginStatus"], timeout: 30)
        return r["signedIn"]?.bool ?? false
    }

    /// 登录输出里的第一个 https 链接。
    var loginURL: URL? {
        guard let range = loginOutput.range(of: #"https://[^\s"'<>]+"#, options: .regularExpression) else { return nil }
        return URL(string: String(loginOutput[range]))
    }

    func logout() async throws {
        try await call(["type": "logout"], timeout: 60)
    }

    func restartAgent() async throws {
        try await call(["type": "restartAgent"], timeout: 60)
        let w = try await call(["type": "hello"], timeout: 45)
        applyWelcome(w)
    }

    func agentLog() async throws -> [String] {
        let r = try await call(["type": "agentLog"])
        return (r["lines"]?.array ?? []).compactMap { $0.string }
    }
}
