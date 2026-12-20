import Foundation

/// 只给文档截图用：CI 在模拟器里启动 App 时通过环境变量打开某个页面。
/// 平时运行 App 不会设置这些变量，这里什么都不做。
enum ScreenshotMode {
    private static let env = ProcessInfo.processInfo.environment

    /// machines / detail / session / settings
    static var screen: String? { env["ORBIT_SHOT_SCREEN"] }
    static var isActive: Bool { screen != nil }

    @MainActor
    static func bootstrap(store: MachineStore, router: Router) {
        guard isActive else { return }
        if store.machines.isEmpty, let link = env["ORBIT_SHOT_PAIR"], let info = try? PairingInfo.parse(link) {
            store.add(info)
        }
        if screen == "settings" { router.tab = .settings }
    }

    static var opensMachine: Bool { screen == "detail" || screen == "session" }
    static var opensSession: Bool { screen == "session" }
}
