import Foundation

// MARK: - 对话的持久化
//
// 为什么单独一个文件：`App.swift` 三千多行、依赖 SwiftUI；这一层只有 Foundation，
// 能被独立编译进测试。会话存储最容易错的地方不是 UI，是**往返**——
// 图片是 base64、消息带 UUID、标题从首条消息裁出来，任何一处漏编都表现为
// 「重开应用后历史少了半截」，而这种错在界面上看不出来。

/// 一条对话消息。images 里存的是**图片引用**，两种形态：
///
/// - `file:img/<name>.png` —— 图片本体在 `chat/<会话 id>/img/` 下的文件里
/// - 裸 base64 —— 老会话（外置之前落盘的）以及刚附加、还没落盘的新图
///
/// 为什么不一律 base64：一张 2 MB 的照片编成 base64 是 2.7 MB，几条带图消息就
/// 把会话文件顶到十几 MB，每次 save 都要整体重编重写一遍。外置之后 JSON 只留几十字节，
/// 图片按需读、按需删。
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

/// 会话目录的占用情况。孤儿的定义：`chat/<id>/` 存在、`chat/<id>.json` 不在。
///
/// 这种孤儿会真实产生：用户在 Finder 里删掉一个 .json、或者某次 save 写成功而
/// 目录先建好了、又或者升级中途崩过。图片是外置的，没人指着它们，就一直占着盘。
struct ChatStorage: Equatable {
    var totalBytes: Int64 = 0
    var imageCount: Int = 0
    var orphanIDs: [String] = []
    var orphanBytes: Int64 = 0

    var isEmpty: Bool { totalBytes == 0 }

    var totalText: String { ChatStore.sizeText(totalBytes) }
    var orphanText: String { ChatStore.sizeText(orphanBytes) }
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

    // MARK: 图片外置

    /// 引用的前缀。裸 base64 里不会出现 `file:`（它只含 base64 字母表），
    /// 所以这一条判据不存在歧义，不需要额外字段区分版本。
    static let filePrefix = "file:"

    /// `chat/<id>/`
    static func sessionDir(_ id: String) -> URL {
        root().appendingPathComponent(id, isDirectory: true)
    }

    /// `chat/<id>/img/`
    static func imageDir(_ id: String) -> URL {
        sessionDir(id).appendingPathComponent("img", isDirectory: true)
    }

    static func isFileRef(_ s: String) -> Bool { s.hasPrefix(filePrefix) }

    /// 把 base64 写到 `img/` 下，返回 `file:img/<name>.png`。
    /// 已经外置过的引用原样返回（幂等），所以 `save` 可以无条件调一遍。
    static func externalizeImage(_ raw: String, sessionID: String) -> String? {
        if isFileRef(raw) { return raw }
        guard let data = Data(base64Encoded: raw), !data.isEmpty else { return nil }
        let dir = imageDir(sessionID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = UUID().uuidString.lowercased() + ".png"
        guard (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else {
            return nil
        }
        return filePrefix + "img/" + name
    }

    /// 返回**可以直接落盘**的会话：消息里的 base64 全部换成文件引用。
    /// 单独暴露出来，是因为界面内存里的那份也要跟着换成引用——
    /// 否则每轮发送都会把同一张图重新编码、重新写一遍。
    static func externalized(_ s: ChatSession) -> ChatSession {
        var out = s
        for i in out.messages.indices {
            // 解不出来（损坏的 base64）就丢掉，留个读不出来的引用更糟
            out.messages[i].images = out.messages[i].images.compactMap {
                externalizeImage($0, sessionID: s.id)
            }
        }
        return out
    }

    /// 按引用取图片字节。`sessionID` 为空时只能处理裸 base64（会话还没建号）。
    static func imageData(sessionID: String, ref: String) -> Data? {
        guard isFileRef(ref) else { return Data(base64Encoded: ref) }
        let rel = String(ref.dropFirst(filePrefix.count))
        // 引用是自家写的，但仍不放行 `..`：会话文件是外部可改的
        guard !rel.contains(".."), !rel.hasPrefix("/") else { return nil }
        let u = sessionDir(sessionID).appendingPathComponent(rel)
        return try? Data(contentsOf: u)
    }

    /// 发给模型时要 base64。图片外置之后，发送路径也得能读懂引用。
    static func imageBase64(sessionID: String, ref: String) -> String? {
        guard isFileRef(ref) else { return ref }
        return imageData(sessionID: sessionID, ref: ref)?.base64EncodedString()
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
        // 落盘前统一外置：这是唯一的写入口，任何调用方都不会漏掉这一步
        let out = externalized(s)
        guard let data = try? encoder().encode(out) else { return false }
        do {
            try data.write(to: fileURL(s.id), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 删除会话。默认**移入废纸篓**而不是直接抹掉——同一个应用里不能有两套规矩：
    /// 无主数据块回收是可恢复的，删会话却永久销毁，明显不一致。
    /// `mover` 可注入，测试里换成直接删除，免得往用户的废纸篓塞假数据。
    static func delete(_ id: String, using mover: ((URL) throws -> Void)? = nil) {
        func drop(_ u: URL) {
            guard FileManager.default.fileExists(atPath: u.path) else { return }
            do {
                if let mover {
                    try mover(u)
                } else {
                    try FileManager.default.trashItem(at: u, resultingItemURL: nil)
                }
            } catch {
                // 废纸篓不可用（外接盘没废纸篓、权限不足）才退回直接删：
                // 否则用户点了删除、记录还在，比删不掉更让人困惑
                try? FileManager.default.removeItem(at: u)
            }
        }
        drop(fileURL(id))
        // 图片目录跟着会话走，否则删了会话、图还躺在盘上没人回收
        drop(sessionDir(id))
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

    // MARK: 占用与孤儿

    static func sizeText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        return "\(max(0, bytes / 1024)) KB"
    }

    /// 目录本身不计入（只算普通文件），符号链接不跟随——避免统计时把别处的大文件算进来。
    static func dirSize(_ dir: URL) -> (bytes: Int64, files: Int) {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                     options: [.skipsHiddenFiles]) else { return (0, 0) }
        var bytes: Int64 = 0
        var count = 0
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true else { continue }
            bytes += Int64(v?.fileSize ?? 0)
            count += 1
        }
        return (bytes, count)
    }

    /// 统计整棵 chat 目录。会话多了要遍历几百个文件，调用方应放到后台队列。
    static func storageUsage() -> ChatStorage {
        let fm = FileManager.default
        var out = ChatStorage()
        guard let names = try? fm.contentsOfDirectory(atPath: root().path) else { return out }
        let sessionIDs = Set(names.filter { $0.hasSuffix(".json") && $0 != "index.json" }
                                 .map { String($0.dropLast(5)) })
        for n in names {
            let u = root().appendingPathComponent(n)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let (bytes, files) = dirSize(u)
                out.totalBytes += bytes
                out.imageCount += files
                // `<id>/` 对应的会话文件不在 = 孤儿
                if !sessionIDs.contains(n) {
                    out.orphanIDs.append(n)
                    out.orphanBytes += bytes
                }
            } else {
                out.totalBytes += Int64((try? fm.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0)
            }
        }
        out.orphanIDs.sort()
        return out
    }

    /// 回收孤儿目录。默认移入废纸篓（可恢复），这也是应用里所有破坏性操作的既有规矩。
    /// `mover` 可注入：测试里换成直接删除，免得住户的废纸篓被测试塞满假数据。
    @discardableResult
    static func reclaimOrphans(using mover: ((URL) throws -> Void)? = nil) -> (moved: Int, bytes: Int64) {
        let usage = storageUsage()
        var moved = 0
        var freed: Int64 = 0
        for id in usage.orphanIDs {
            let u = sessionDir(id)
            guard (try? FileManager.default.contentsOfDirectory(atPath: u.path)) != nil else { continue }
            let (bytes, _) = dirSize(u)
            do {
                if let mover {
                    try mover(u)
                } else {
                    try FileManager.default.trashItem(at: u, resultingItemURL: nil)
                }
                moved += 1
                freed += bytes
            } catch {
                // 单个失败不影响其它：绝不退回 removeItem 直接抹掉
                continue
            }
        }
        return (moved, freed)
    }

    // MARK: 导出

    /// 导出一个会话为「Markdown + 图片目录」。纯 Foundation，能独立测。
    ///
    /// 为什么不塞成一个文件：图片已经是盘上的文件了，编回 base64 只会让 markdown
    /// 变成一堆无法阅读的字符。md 里用相对路径引用 `img/`，整个目录拷走就能看。
    @discardableResult
    static func exportMarkdown(_ s: ChatSession, to dir: URL) throws -> URL {
        let fm = FileManager.default
        let imgDir = dir.appendingPathComponent("img", isDirectory: true)
        try fm.createDirectory(at: imgDir, withIntermediateDirectories: true)

        var md = "# \(s.title)\n\n"
        md += "- 会话 id：`\(s.id)`\n"
        md += "- 模型：`\(s.model)`\n"
        md += "- 创建：\(stamp.string(from: s.createdAt))\n"
        md += "- 最后更新：\(stamp.string(from: s.updatedAt))\n"
        md += "- 消息数：\(s.messages.count)\n\n---\n\n"

        for m in s.messages {
            let who = m.role == "user" ? "我" : (m.role == "assistant" ? "助手" : m.role)
            md += "## \(who)\n\n"
            for (i, ref) in m.images.enumerated() {
                guard let data = imageData(sessionID: s.id, ref: ref) else { continue }
                let ext = isFileRef(ref) ? ((ref as NSString).pathExtension.isEmpty
                                            ? "png" : (ref as NSString).pathExtension) : "png"
                let name = "\(m.id.uuidString.lowercased())-\(i).\(ext)"
                try? data.write(to: imgDir.appendingPathComponent(name), options: .atomic)
                md += "![图 \(i + 1)](img/\(name))\n\n"
            }
            if !m.text.isEmpty { md += m.text + "\n\n" }
        }
        md += "---\n\n> 由 MindModel 导出，图片按顺序放在同目录 `img/` 下。\n"

        let file = dir.appendingPathComponent("会话.md")
        try md.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// 导出目录名里不能带路径分隔符与冒号，标题里什么都可能有。
    static func safeName(_ raw: String, limit: Int = 40) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        // 非法字符换成空格，再把连续空格收成一个：`周报: 改/三段` 否则会变成
        // `周报  改 三段`，两个空格看着像手滑
        let cleaned = raw.components(separatedBy: bad).joined(separator: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
        let one = cleaned.isEmpty ? "会话" : cleaned
        return one.count > limit ? String(one.prefix(limit)) : one
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// 文件名用的戳：**不能带冒号**。`HH:mm` 里的 ":" 在 APFS 上虽然写得进去，
    /// Finder 会把它显示成 "/"，用户看到的是一个像路径的目录名。
    static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f
    }()
}
