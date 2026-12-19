import Foundation

struct ConfigChoice: Identifiable, Hashable {
    var id: String { value }
    let value: String
    let name: String
    let description: String?
}

struct ConfigOption: Identifiable, Hashable {
    let id: String
    let name: String
    let category: String?
    let currentValue: String
    let choices: [ConfigChoice]

    var currentName: String {
        choices.first(where: { $0.value == currentValue })?.name ?? currentValue
    }
}

/// 一个会话可切换的设置：审批模式、模型，以及代理额外提供的选项（例如思考强度）。
/// 优先用 ACP 的 configOptions；代理没提供时退回到 modes / models。
struct SessionConfig: Equatable {
    var modeChoices: [ConfigChoice] = []
    var currentMode: String?
    /// 不为空时用 session/set_config_option 切模式，否则用 session/set_mode。
    var modeConfigId: String?

    var modelChoices: [ConfigChoice] = []
    var currentModel: String?
    /// 不为空时用 session/set_config_option 切模型，否则用 session/set_model。
    var modelConfigId: String?

    var extras: [ConfigOption] = []

    var isEmpty: Bool { modeChoices.isEmpty && modelChoices.isEmpty && extras.isEmpty }

    init() {}

    init(_ v: JSONValue) {
        let options = (v["configOptions"]?.array ?? []).compactMap(Self.parseOption)
        if let mode = options.first(where: { $0.category == "mode" }) {
            modeChoices = mode.choices
            currentMode = mode.currentValue
            modeConfigId = mode.id
        } else if let modes = v["modes"], !(modes.array?.isEmpty ?? false) {
            modeChoices = (modes["availableModes"]?.array ?? []).compactMap { m in
                guard let id = m["id"]?.string else { return nil }
                return ConfigChoice(value: id, name: m["name"]?.string ?? id, description: m["description"]?.string)
            }
            currentMode = modes["currentModeId"]?.string
        }
        if let model = options.first(where: { $0.category == "model" }) {
            modelChoices = model.choices
            currentModel = model.currentValue
            modelConfigId = model.id
        } else if let models = v["models"] {
            modelChoices = (models["availableModels"]?.array ?? []).compactMap { m in
                guard let id = m["modelId"]?.string ?? m["id"]?.string else { return nil }
                return ConfigChoice(value: id, name: m["name"]?.string ?? id, description: m["description"]?.string)
            }
            currentModel = models["currentModelId"]?.string
        }
        extras = options.filter { $0.category != "mode" && $0.category != "model" }
    }

    private static func parseOption(_ o: JSONValue) -> ConfigOption? {
        guard let id = o["id"]?.string, o["type"]?.string == "select" else { return nil }
        var choices: [ConfigChoice] = []
        for entry in o["options"]?.array ?? [] {
            if let group = entry["options"]?.array {
                for g in group { if let c = choice(g) { choices.append(c) } }
            } else if let c = choice(entry) {
                choices.append(c)
            }
        }
        return ConfigOption(id: id, name: o["name"]?.string ?? id, category: o["category"]?.string,
                            currentValue: o["currentValue"]?.string ?? "", choices: choices)
    }

    private static func choice(_ v: JSONValue) -> ConfigChoice? {
        guard let value = v["value"]?.string else { return nil }
        return ConfigChoice(value: value, name: v["name"]?.string ?? value, description: v["description"]?.string)
    }

    var currentModelName: String? {
        guard let m = currentModel else { return nil }
        return modelChoices.first(where: { $0.value == m })?.name ?? m
    }
}

/// agy 的四种审批模式，用中文说清楚它们会不会先问你。
enum ModeLabel {
    static func title(_ id: String, fallback: String? = nil) -> String {
        switch id {
        case "default", "": return "每次都问"
        case "accept-edits": return "自动接受改文件"
        case "auto": return "自动"
        case "plan": return "先出计划"
        default: return fallback ?? id
        }
    }

    static func detail(_ id: String) -> String? {
        switch id {
        case "default", "": return "改文件和跑命令前都先问你"
        case "accept-edits": return "工作区里改文件不问，跑命令前还会问"
        case "auto": return "改文件和安全命令不问，不可撤销的操作还会问"
        case "plan": return "先分析并列出步骤，再动手"
        default: return nil
        }
    }

    static func icon(_ id: String) -> String {
        switch id {
        case "default", "": return "hand.raised"
        case "accept-edits": return "square.and.pencil"
        case "auto": return "bolt.shield"
        case "plan": return "list.bullet.clipboard"
        default: return "slider.horizontal.3"
        }
    }
}
