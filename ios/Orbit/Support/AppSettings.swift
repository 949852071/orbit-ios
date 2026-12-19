import SwiftUI

/// 所有本机偏好设置的键和默认值。界面里用 @AppStorage，非界面代码用这里的读取函数。
enum Prefs {
    static let theme = "orbit.theme"            // system / light / dark
    static let accent = "orbit.accent"          // indigo / teal / coral / violet
    static let glass = "orbit.glass"            // liquid / frosted / solid
    static let chatFont = "orbit.chatFont"      // small / medium / large
    static let notify = "orbit.notify"
    static let keepAwake = "orbit.keepAwake"
    static let haptics = "orbit.haptics"
    static let speakReplies = "orbit.speakReplies"
    static let voiceLocale = "orbit.voiceLocale"
    static let defaultMode = "orbit.defaultMode" // 空 = 用代理自己的默认
    static let feedbackURL = "orbit.feedbackURL"
    static let officialURL = "orbit.officialURL"

    static let defaultFeedbackURL = "https://github.com/949852071/orbit-ios/issues"

    static func string(_ key: String, _ fallback: String) -> String {
        UserDefaults.standard.string(forKey: key) ?? fallback
    }

    static func bool(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? fallback : UserDefaults.standard.bool(forKey: key)
    }

    static func accentColor(_ name: String) -> Color {
        switch name {
        case "teal": return Color(red: 0.16, green: 0.70, blue: 0.72)
        case "coral": return Color(red: 0.98, green: 0.45, blue: 0.38)
        case "violet": return Color(red: 0.62, green: 0.40, blue: 0.98)
        default: return Color(red: 0.36, green: 0.42, blue: 0.98)
        }
    }

    static func colorScheme(_ name: String) -> ColorScheme? {
        switch name {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    static func chatFont(_ name: String) -> Font {
        switch name {
        case "small": return .subheadline
        case "large": return .title3
        default: return .body
        }
    }
}
