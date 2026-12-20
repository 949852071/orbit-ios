import SwiftUI

@main
struct OrbitApp: App {
    @StateObject private var store = MachineStore()
    @StateObject private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(router)
                .onOpenURL { url in router.handle(url) }
                .onAppear {
                    if !ScreenshotMode.isActive { Notifier.shared.requestPermission() }
                    ScreenshotMode.bootstrap(store: store, router: router)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.reconnectAll() }
            if phase == .background { store.saveAllCaches() }
        }
    }
}

/// 处理从系统相机扫到的 orbit://pair 链接。
@MainActor
final class Router: ObservableObject {
    @Published var pendingPairLink: String?
    @Published var tab: RootView.Tab = .machines

    func handle(_ url: URL) {
        guard url.scheme == "orbit" else { return }
        pendingPairLink = url.absoluteString
        tab = .machines
    }
}

struct RootView: View {
    enum Tab: Hashable { case machines, official, settings }
    @EnvironmentObject private var router: Router
    @AppStorage(Prefs.theme) private var theme = "system"
    @AppStorage(Prefs.accent) private var accent = "indigo"

    var body: some View {
        TabView(selection: $router.tab) {
            MachinesView()
                .tabItem { Label("我的电脑", systemImage: "desktopcomputer") }
                .tag(Tab.machines)
            OfficialRemoteView()
                .tabItem { Label("官方网页", systemImage: "globe") }
                .tag(Tab.official)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .tint(Prefs.accentColor(accent))
        .preferredColorScheme(Prefs.colorScheme(theme))
    }
}

enum Theme {
    static var accent: Color { Prefs.accentColor(Prefs.string(Prefs.accent, "indigo")) }
    static let agentBubble = Color(.secondarySystemBackground)
    static var userBubble: Color { accent }
}
