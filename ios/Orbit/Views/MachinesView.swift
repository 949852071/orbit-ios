import SwiftUI

@MainActor
struct MachinesView: View {
    @EnvironmentObject private var store: MachineStore
    @EnvironmentObject private var router: Router
    @State private var showPairing = false
    @State private var pairPrefill: String?
    @State private var path: [Machine] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.machines.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(store.machines) { m in
                            NavigationLink(value: m) { MachineRow(machine: m) }
                                .listRowBackground(GlassRowBackground())
                        }
                        .onDelete { idx in
                            let doomed = idx.map { store.machines[$0] }
                            for m in doomed { store.remove(m) }
                        }
                    }
                }
            }
            .orbitScreen()
            .navigationTitle("我的电脑")
            .navigationDestination(for: Machine.self) { m in
                if let c = store.client(for: m) {
                    MachineDetailView(client: c)
                } else {
                    ContentUnavailableView("密钥丢失", systemImage: "key.slash",
                                           description: Text("钥匙串里找不到这台电脑的配对密钥，请删除后重新配对。"))
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { pairPrefill = nil; showPairing = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("添加电脑")
                }
            }
            .sheet(isPresented: $showPairing) {
                PairingView(prefill: pairPrefill)
            }
            .task {
                if ScreenshotMode.opensMachine, path.isEmpty {
                    for _ in 0..<20 where store.machines.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
                    if let m = store.machines.first { path = [m] }
                }
            }
            .onChange(of: router.pendingPairLink) { _, link in
                guard let link else { return }
                pairPrefill = link
                router.pendingPairLink = nil
                showPairing = true
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 52))
                .foregroundStyle(Theme.accent)
            Text("还没有配对的电脑").font(.title3.bold())
            Text("在电脑上运行 orbit-bridge，它会显示一个二维码。点下面的按钮扫码，就能在手机上控制电脑里的 Antigravity 代理。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button { showPairing = true } label: {
                Label("添加电脑", systemImage: "qrcode.viewfinder").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MachineRow: View {
    let machine: Machine
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer")
                .font(.title2)
                .foregroundStyle(Theme.accent)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(machine.name).font(.headline)
                Text(machine.displayAddress).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
