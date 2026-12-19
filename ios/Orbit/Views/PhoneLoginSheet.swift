import SwiftUI

/// 给没有图形界面的电脑登录 Antigravity：
/// 电脑上跑 agy login --no-browser，把登录链接发到手机；你在手机上登录，再把授权码粘贴回来。
@MainActor
struct PhoneLoginSheet: View {
    @ObservedObject var client: BridgeClient
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var showSafari = false
    @State private var error: String?
    @State private var signedIn: Bool?

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        stepRow(1, "打开登录页，用你的 Google 账号登录")
                        if let url = client.loginURL {
                            Button { showSafari = true } label: { Label("打开登录页", systemImage: "safari") }
                            Button { UIPasteboard.general.url = url } label: { Label("复制链接", systemImage: "doc.on.doc") }
                        } else if client.loginRunning {
                            HStack { ProgressView(); Text("正在等电脑给出登录链接…").foregroundStyle(.secondary) }
                        }
                    }
                    Section {
                        stepRow(2, "登录后页面会显示授权码，复制后粘贴到这里")
                        TextField("授权码", text: $code)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                        HStack {
                            Button("从剪贴板粘贴") { code = UIPasteboard.general.string ?? code }
                            Spacer()
                            Button("发送给电脑") { send() }
                                .buttonStyle(.borderedProminent)
                                .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || !client.loginRunning)
                        }
                    }
                    Section {
                        if let ok = signedIn {
                            Label(ok ? "已登录，代理已经重新启动" : "还没有登录成功，可以重新开始",
                                  systemImage: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(ok ? Color.green : Color.orange)
                        }
                        if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                        if !client.loginRunning {
                            Button("重新开始") { Task { await start() } }
                        }
                    }
                    Section("电脑上的输出") {
                        Text(client.loginOutput.isEmpty ? "—" : client.loginOutput)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .listRowBackground(GlassRowBackground())
            }
            .orbitScreen()
            .navigationTitle("在手机上登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if client.loginRunning { Task { await client.cancelPhoneLogin() } }
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showSafari) {
                if let url = client.loginURL { SafariView(url: url).ignoresSafeArea() }
            }
            .task { await start() }
            .onChange(of: client.loginExitCode) { _, c in
                guard c != nil else { return }
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    signedIn = (try? await client.checkSignedIn()) ?? (c == 0)
                }
            }
        }
    }

    private func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.bold())
                .frame(width: 22, height: 22)
                .background(Theme.accent.opacity(0.25), in: Circle())
            Text(text)
        }
    }

    private func start() async {
        signedIn = nil
        error = nil
        code = ""
        do { try await client.startPhoneLogin() } catch { self.error = error.localizedDescription }
    }

    private func send() {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do { try await client.sendLoginCode(c) } catch { self.error = error.localizedDescription }
        }
    }
}
