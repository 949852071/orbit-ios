import Foundation
import SwiftUI

@MainActor
final class MachineStore: ObservableObject {
    @Published private(set) var machines: [Machine] = []
    private var clients: [UUID: BridgeClient] = [:]
    private let defaultsKey = "orbit.machines.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let list = try? JSONDecoder().decode([Machine].self, from: data) {
            machines = list
        }
    }

    @discardableResult
    func add(_ info: PairingInfo) -> Machine {
        // 同一地址再次配对时覆盖旧的密钥
        if let i = machines.firstIndex(where: { $0.host == info.host && $0.port == info.port }) {
            var m = machines[i]
            m.name = info.name
            m.url = info.url
            m.pairedAt = Date()
            machines[i] = m
            Keychain.save(info.key, account: m.id.uuidString)
            clients[m.id]?.disconnect()
            clients[m.id] = nil
            persist()
            return m
        }
        let m = Machine(id: UUID(), name: info.name, host: info.host, port: info.port, pairedAt: Date(), url: info.url)
        Keychain.save(info.key, account: m.id.uuidString)
        machines.append(m)
        persist()
        return m
    }

    func rename(_ m: Machine, to name: String) {
        guard let i = machines.firstIndex(of: m) else { return }
        machines[i].name = name
        persist()
    }

    /// 改连接地址（比如换成反向代理后的 wss:// 地址），不用重新配对。
    func setURL(_ url: String?, for id: UUID) {
        guard let i = machines.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        machines[i].url = (trimmed?.isEmpty ?? true) ? nil : trimmed
        persist()
        clients[id]?.update(machine: machines[i])
    }

    func remove(_ m: Machine) {
        clients[m.id]?.disconnect()
        clients[m.id] = nil
        Keychain.delete(account: m.id.uuidString)
        BridgeClient.deleteCache(for: m.id)
        machines.removeAll { $0.id == m.id }
        persist()
    }

    func removeAll() {
        for m in machines { remove(m) }
    }

    func client(for m: Machine) -> BridgeClient? {
        if let c = clients[m.id] { return c }
        guard let key = Keychain.load(account: m.id.uuidString) else { return nil }
        let c = BridgeClient(machine: m, keyData: key)
        clients[m.id] = c
        return c
    }

    func saveAllCaches() {
        for c in clients.values { c.saveCacheNow() }
    }

    func reconnectAll() {
        for c in clients.values where c.wantsConnection { c.connect() }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(machines) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
