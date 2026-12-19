import Foundation

struct FileEntry: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let isDir: Bool
    let size: Int
    let modified: Date?

    init(_ v: JSONValue) {
        name = v["name"]?.string ?? "?"
        isDir = v["dir"]?.bool ?? false
        size = v["size"]?.int ?? 0
        modified = v["mtime"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
    }
}

struct FileContent {
    let path: String
    let size: Int
    let truncated: Bool
    let binary: Bool
    let content: String

    init(_ v: JSONValue) {
        path = v["path"]?.string ?? ""
        size = v["size"]?.int ?? 0
        truncated = v["truncated"]?.bool ?? false
        binary = v["binary"]?.bool ?? false
        content = v["content"]?.string ?? ""
    }
}

struct GitFileChange: Identifiable, Hashable {
    var id: String { path }
    let status: String
    let path: String
    var patch: String

    var statusText: String {
        switch status {
        case "M": return "修改"
        case "A": return "新增"
        case "D": return "删除"
        case "R": return "重命名"
        case "??": return "未跟踪"
        default: return status
        }
    }
}

struct GitChanges {
    let isRepo: Bool
    let truncated: Bool
    var files: [GitFileChange]

    init(_ v: JSONValue) {
        isRepo = v["isRepo"]?.bool ?? false
        truncated = v["truncated"]?.bool ?? false
        let diff = v["diff"]?.string ?? ""
        // 按文件拆开 unified diff
        var patches: [String: String] = [:]
        var current: String?
        var buf: [String] = []
        func flush() { if let c = current { patches[c] = buf.joined(separator: "\n") } }
        for line in diff.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") {
                flush()
                buf = []
                let parts = line.components(separatedBy: " b/")
                current = parts.count > 1 ? parts.last : nil
            }
            buf.append(line)
        }
        flush()
        files = (v["files"]?.array ?? []).map { f in
            let p = f["path"]?.string ?? ""
            let clean = p.components(separatedBy: " -> ").last ?? p
            return GitFileChange(status: f["status"]?.string ?? "", path: clean, patch: patches[clean] ?? "")
        }
    }
}

struct TerminalRun: Hashable {
    let command: String
    var output: String = ""
    var running = true
    var exitCode: Int?
}
