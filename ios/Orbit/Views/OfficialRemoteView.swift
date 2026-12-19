import SwiftUI
import SafariServices

/// 官方的 Remote Control 只有网页版。这里用系统 Safari 视图打开它：
/// Google 账号登录在 Safari 里完成，App 拿不到你的密码或登录凭据。
@MainActor
struct OfficialRemoteView: View {
    @AppStorage("orbit.officialURL") private var officialURL = "https://antigravity.google.com"
    @State private var showSafari = false
    @Environment(\.openURL) private var openURL

    private var url: URL? { URL(string: officialURL) }

    var body: some View {
        NavigationStack {
            List {
                Group {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("官方远程控制").font(.headline)
                        Text("这是官方自带的远程控制，在网页上使用。命令行里用 `agy --remote-control` 启动（或在会话里输入 `/remote-control`），桌面版在设置里打开「Enable Remote Control」，再用同一个 Google 账号登录这个网页。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Button {
                        showSafari = true
                    } label: {
                        Label("在 App 内打开并登录", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .disabled(url == nil)
                    Button {
                        if let url { openURL(url) }
                    } label: {
                        Label("在 Safari 中打开", systemImage: "safari")
                    }
                    .disabled(url == nil)
                } footer: {
                    Text("想要完成任务和需要批准时的推送，可以在 Safari 里把它“添加到主屏幕”，这是官方网页版自带的功能。")
                }
                Section("什么时候用哪个") {
                    LabeledContent("我的电脑", value: "经 orbit-bridge 开的会话")
                    LabeledContent("官方网页", value: "agy --remote-control 开的会话")
                }
                }
                .listRowBackground(GlassRowBackground())
            }
            .orbitScreen()
            .navigationTitle("官方网页")
            .sheet(isPresented: $showSafari) {
                if let url { SafariView(url: url).ignoresSafeArea() }
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .close
        return vc
    }

    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}
