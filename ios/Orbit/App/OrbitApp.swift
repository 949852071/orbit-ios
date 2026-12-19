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
                .onAppear { Notifier.shared.requestPermission() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.reconnectAll() }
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
        .tint(Theme.accent)
    }
}

enum Theme {
    static let accent = Color(red: 0.36, green: 0.42, blue: 0.98)
    static let agentBubble = Color(.secondarySystemBackground)
    static let userBubble = Color(red: 0.36, green: 0.42, blue: 0.98)
}
