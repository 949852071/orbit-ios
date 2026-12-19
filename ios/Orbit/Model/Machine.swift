import Foundation

/// 一台配对过的电脑（运行着 orbit-bridge）。密钥不在这里，在钥匙串里。
struct Machine: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var pairedAt: Date

    var displayAddress: String { "\(host):\(port)" }

    var webSocketURL: URL? {
        var h = host
        if h.contains(":") && !h.hasPrefix("[") { h = "[\(h)]" } // IPv6
        return URL(string: "ws://\(h):\(port)")
    }
}

struct PairingInfo {
    var name: String
    var host: String
    var port: Int
    var key: Data

    enum ParseError: LocalizedError {
        case notPairingLink, missingField(String), badKey
        var errorDescription: String? {
            switch self {
            case .notPairingLink: return "这不是 Orbit 的配对链接（应以 orbit://pair 开头）"
            case .missingField(let f): return "配对链接缺少 \(f)"
            case .badKey: return "配对链接里的密钥不完整"
            }
        }
    }

    /// 解析 orbit://pair?h=主机&p=端口&n=名字#k=密钥(base64url)
    static func parse(_ text: String) throws -> PairingInfo {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), comps.scheme == "orbit", comps.host == "pair" else {
            throw ParseError.notPairingLink
        }
        let items = comps.queryItems ?? []
        func q(_ k: String) -> String? { items.first(where: { $0.name == k })?.value }
        guard let host = q("h"), !host.isEmpty else { throw ParseError.missingField("主机地址") }
        guard let ps = q("p"), let port = Int(ps), (1...65535).contains(port) else { throw ParseError.missingField("端口") }
        var keyString: String?
        for part in (comps.fragment ?? "").split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == "k" { keyString = kv[1] }
        }
        guard let ks = keyString, let key = Data(base64URLEncoded: ks), key.count == 32 else { throw ParseError.badKey }
        return PairingInfo(name: q("n") ?? host, host: host, port: port, key: key)
    }
}
