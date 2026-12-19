import SwiftUI

/// 会话顶部的一排毛玻璃按钮：审批模式、模型，以及代理额外提供的选项（例如思考强度）。
@MainActor
struct SessionControlBar: View {
    let config: SessionConfig
    var onMode: (String) -> Void
    var onModel: (String) -> Void
    var onOption: (ConfigOption, String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !config.modeChoices.isEmpty { modeMenu }
                if !config.modelChoices.isEmpty { modelMenu }
                ForEach(config.extras) { opt in optionMenu(opt) }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private var modeMenu: some View {
        let current = config.currentMode ?? "default"
        return Menu {
            Section("审批模式") {
                ForEach(config.modeChoices) { c in
                    Button {
                        onMode(c.value)
                    } label: {
                        if c.value == current {
                            Label(ModeLabel.title(c.value, fallback: c.name), systemImage: "checkmark")
                        } else {
                            Text(ModeLabel.title(c.value, fallback: c.name))
                        }
                        if let d = ModeLabel.detail(c.value) ?? c.description { Text(d) }
                    }
                }
            }
        } label: {
            Chip(icon: ModeLabel.icon(current), text: ModeLabel.title(current))
        }
    }

    private var modelMenu: some View {
        Menu {
            Section("模型") {
                ForEach(config.modelChoices) { c in
                    Button {
                        onModel(c.value)
                    } label: {
                        if c.value == config.currentModel {
                            Label(c.name, systemImage: "checkmark")
                        } else {
                            Text(c.name)
                        }
                        if let d = c.description { Text(d) }
                    }
                }
            }
        } label: {
            Chip(icon: "cpu", text: config.currentModelName ?? "模型")
        }
    }

    private func optionMenu(_ opt: ConfigOption) -> some View {
        Menu {
            Section(optionTitle(opt)) {
                ForEach(opt.choices) { c in
                    Button {
                        onOption(opt, c.value)
                    } label: {
                        if c.value == opt.currentValue {
                            Label(c.name, systemImage: "checkmark")
                        } else {
                            Text(c.name)
                        }
                    }
                }
            }
        } label: {
            Chip(icon: opt.category == "thought_level" ? "brain" : "slider.horizontal.3",
                 text: "\(optionTitle(opt))：\(opt.currentName)")
        }
    }

    private func optionTitle(_ opt: ConfigOption) -> String {
        switch opt.category {
        case "thought_level": return "思考强度"
        case "speed": return "速度"
        default: return opt.name
        }
    }
}

private struct Chip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2).opacity(0.7)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassCard(Capsule())
    }
}
