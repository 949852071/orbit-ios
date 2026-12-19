import Foundation
import CryptoKit

enum EnvelopeError: LocalizedError {
    case badFrame
    case staleTimestamp
    case replayed

    var errorDescription: String? {
        switch self {
        case .badFrame: return "收到无法解密的消息，配对密钥可能已经更换"
        case .staleTimestamp: return "消息时间差太大，请检查手机和电脑的时间"
        case .replayed: return "收到重复的消息，已丢弃"
        }
    }
}

/// 和电脑端 bridge/src/crypto.js 对应的加密信封：
/// base64( nonce(12) | ciphertext | tag(16) )，AES-256-GCM，AAD = "orbit-v1"，
/// 明文 JSON 为 { "ts": 毫秒时间戳, "msg": {...} }。
final class Envelope {
    private static let aad = Data("orbit-v1".utf8)
    private static let maxSkewMs: Double = 5 * 60 * 1000

    private let key: SymmetricKey
    private var seen: [Data: Date] = [:]

    init(keyData: Data) {
        self.key = SymmetricKey(data: keyData)
    }

    func seal(_ msg: JSONValue) throws -> String {
        let wrapper: JSONValue = [
            "ts": .number((Date().timeIntervalSince1970 * 1000).rounded()),
            "msg": msg,
        ]
        let plain = try wrapper.encoded()
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(), authenticating: Self.aad)
        guard let combined = box.combined else { throw EnvelopeError.badFrame }
        return combined.base64EncodedString()
    }

    func open(_ frame: String) throws -> JSONValue {
        guard let data = Data(base64Encoded: frame.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count > 28 else { throw EnvelopeError.badFrame }
        let box: AES.GCM.SealedBox
        let plain: Data
        do {
            box = try AES.GCM.SealedBox(combined: data)
            plain = try AES.GCM.open(box, using: key, authenticating: Self.aad)
        } catch {
            throw EnvelopeError.badFrame
        }
        let obj = try JSONValue.decode(plain)
        let now = Date().timeIntervalSince1970 * 1000
        guard let ts = obj["ts"]?.double, abs(now - ts) <= Self.maxSkewMs else { throw EnvelopeError.staleTimestamp }
        let nonce = Data(data.prefix(12))
        gc()
        if seen[nonce] != nil { throw EnvelopeError.replayed }
        seen[nonce] = Date()
        return obj["msg"] ?? .null
    }

    private func gc() {
        guard seen.count > 4096 else { return }
        let cutoff = Date().addingTimeInterval(-600)
        seen = seen.filter { $0.value > cutoff }
    }
}
