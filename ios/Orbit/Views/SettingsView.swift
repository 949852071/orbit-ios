import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var store: MachineStore
    @AppStorage("orbit.officialURL") private var officialURL = "https://antigravity.google.com"
    @State private var confirmClear = false

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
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
                    Text("建议通过 Tailscale 之类的私有网络连接家里的电脑，不要把桥接端口直接暴露到公网。")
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
