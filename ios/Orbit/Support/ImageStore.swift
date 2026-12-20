import Foundation
import UIKit
import CryptoKit

/// 会话里的图片存在手机上，按内容的 SHA-256 编号，和电脑端 ~/.orbit-bridge/images 里的编号一致。
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()

    private let cache = NSCache<NSString, UIImage>()

    private var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OrbitCache", isDirectory: true)
            .appendingPathComponent("images", isDirectory: true)
    }

    static func id(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ id: String) -> URL? {
        guard id.count == 64, id.allSatisfy({ $0.isHexDigit }) else { return nil }
        return dir.appendingPathComponent(id)
    }

    @discardableResult
    func save(_ data: Data) -> String {
        let id = Self.id(for: data)
        if let f = file(id), !FileManager.default.fileExists(atPath: f.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return id
    }

    func has(_ id: String) -> Bool {
        guard let f = file(id) else { return false }
        return FileManager.default.fileExists(atPath: f.path)
    }

    func image(_ id: String) -> UIImage? {
        if let img = cache.object(forKey: id as NSString) { return img }
        guard let f = file(id), let data = try? Data(contentsOf: f), let img = UIImage(data: data) else { return nil }
        cache.setObject(img, forKey: id as NSString)
        return img
    }
}
