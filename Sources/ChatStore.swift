import Foundation

// MARK: - 对话的持久化
//
// 为什么单独一个文件：`App.swift` 三千多行、依赖 SwiftUI；这一层只有 Foundation，
// 能被独立编译进测试。会话存储最容易错的地方不是 UI，是**往返**——
// 图片是 base64、消息带 UUID、标题从首条消息裁出来，任何一处漏编都表现为
// 「重开应用后历史少了半截」，而这种错在界面上看不出来。

/// 一条对话消息。images 是 base64（不带 data: 前缀），Ollama 的 /api/chat 直接收这个格式。
///
/// `id` 用 var：要能 Codable 往返。原来是 `let id = UUID()`，落盘后读回来
/// 每条都得有稳定身份，否则 ForEach 会把整列当成新行重建（列表跳动、滚动位置丢）。
struct ChatMsg: Identifiable, Equatable, Codable {
    var id = UUID()
    var role: String        // user / assistant / system
    var text: String
    var images: [String] = []

    init(role: String, text: String, images: [String] = []) {
        self.role = role
        self.text = text
        self.images = images
    }
}

/// 会话索引项。列表只需要这几个字段，不必把全部消息读进内存。
struct ChatSessionMeta: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var messageCount: Int
}

/// 一个完整会话。`model` 记下当时用的模型——续聊时按它恢复选择，
/// 否则换过模型的会话会被拿另一个模型接着答，答出来的风格对不上。
struct ChatSession: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var model: String
    var messages: [ChatMsg]

    var meta: ChatSessionMeta {
        ChatSessionMeta(id: id, title: title, createdAt: createdAt,
                        updatedAt: updatedAt, messageCount: messages.count)
    }
}

enum ChatStore {

    /// 测试用的根目录覆盖。没有它，单元测试会写进真实的会话目录——
    /// 跑一次测试就把用户的历史混进假数据，这种"测试污染"比没测试更糟。
    static var rootOverride: URL?

    /// `~/Library/Application Support/MindModel/chat`
    /// 不用 UserDefaults：一个带图的会话几百 KB，塞进偏好文件会拖慢每次读写偏好。
    static func root() -> URL {
        if let r = rootOverride {
            try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
            return r
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MindModel/chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(_ id: String) -> URL {
        root().appendingPathComponent("\(id).json")
    }

    private static var indexURL: URL { root().appendingPathComponent("index.json") }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: 索引

    static func loadIndex() -> [ChatSessionMeta] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? decoder().decode([ChatSessionMeta].self, from: data) else { return [] }
        // 索引里可能留着早已被删掉的会话（上次删除时写盘失败），读的时候顺手剔掉
        return list.filter { FileManager.default.fileExists(atPath: fileURL($0.id).path) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func saveIndex(_ list: [ChatSessionMeta]) {
        guard let data = try? encoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    /// 把一条索引项写回（有则替换，无则插入），并整体重排后落盘。
    /// 索引是「由会话文件派生」的缓存，**丢了能重建**，所以这里用覆盖而不是合并。
    static func upsert(_ meta: ChatSessionMeta, into list: [ChatSessionMeta]) -> [ChatSessionMeta] {
        var out = list.filter { $0.id != meta.id }
        out.append(meta)
        out.sort { $0.updatedAt > $1.updatedAt }
        return out
    }

    // MARK: 会话

    static func load(_ id: String) -> ChatSession? {
        guard let data = try? Data(contentsOf: fileURL(id)) else { return nil }
        return try? decoder().decode(ChatSession.self, from: data)
    }

    @discardableResult
    static func save(_ s: ChatSession) -> Bool {
        guard let data = try? encoder().encode(s) else { return false }
        do {
            try data.write(to: fileURL(s.id), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    /// 首条用户消息裁成标题。空会话给「新会话」——不能给空串，
    /// 列表里出现一行空白，用户根本点不中它。
    static func title(from messages: [ChatMsg], limit: Int = 28) -> String {
        let first = messages.first { $0.role == "user" && !$0.text.isEmpty }
        guard let t = first?.text else { return "新会话" }
        let one = t.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 只有空格的消息不能被当成标题：列表里会出现一行空白，
        // 用户既点不中也删不掉（他根本看不出那是一条会话）。
        guard !one.isEmpty else { return "新会话" }
        return one.count > limit ? String(one.prefix(limit)) + "…" : one
    }

    /// 索引丢了（升级、误删、写到一半断电）就从会话文件重建。
    /// 这条不是锦上添花：索引是缓存，缓存坏了不能等于历史没了。
    static func rebuildIndex() -> [ChatSessionMeta] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root().path) else { return [] }
        var out: [ChatSessionMeta] = []
        for n in names where n.hasSuffix(".json") && n != "index.json" {
            let id = String(n.dropLast(5))
            if let s = load(id) { out.append(s.meta) }
        }
        out.sort { $0.updatedAt > $1.updatedAt }
        saveIndex(out)
        return out
    }
}
