import Foundation
import CommonCrypto

// MARK: - 魔搭（ModelScope）模型文件列表与直链下载
//
// 端点（均已实测通过）：
//   文件列表  GET  https://modelscope.cn/api/v1/models/{org}/{name}/repo/files?Revision=master&Recursive=true
//   直链下载  GET  https://modelscope.cn/api/v1/models/{org}/{name}/repo?Revision=master&FilePath={path}
//             支持 Range（断点续传），返回 206。
//
// 零依赖，纯 URLSession。下载走流式，逐块落盘并回报进度，避免大文件吃内存。

/// 魔搭仓库里的一个文件。
struct MSFile: Identifiable {
    let path: String
    let size: Int64
    let sha256: String?
    let isLFS: Bool
    var id: String { path }

    var sizeGB: String {
        let gb = Double(size) / 1_073_741_824.0
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(size) / 1_048_576.0)
    }

    /// 是否 gguf 文件（含投影器 mmproj）
    var isGGUF: Bool {
        let p = path.lowercased()
        return p.hasSuffix(".gguf") || p.hasSuffix(".mmproj")
    }

    /// 是否投影器（mmproj / clip 视觉编码器），不是主模型
    var isProjector: Bool {
        let p = path.lowercased()
        return p.contains("mmproj") || p.contains("clip")
    }

    /// 是否辅助文件（imatrix 校准矩阵、tokenizer 等），不该被当作模型下载
    var isAux: Bool {
        let p = path.lowercased()
        return p.contains("imatrix") || p.contains("tokenizer") || p.contains("chat.template")
    }
}

/// 一个正在浏览文件列表的魔搭仓库（用于 sheet(item:) 弹层）。
struct MSListing: Identifiable {
    let org: String
    let name: String
    let model: MSModel
    var id: String { org + "/" + name }
}

/// 线程安全的进度累加器。分段/多文件并发下载时，各连接从不同线程回调进度，
/// 这里用 actor 串行化累加，再把聚合后的总量交给 onProgress（可安全跨线程调用）。
actor ProgressMeter {
    private let total: Int64
    private var buckets: [Int: Int64] = [:]
    private let onProgress: (Int64, Int64) -> Void

    init(total: Int64, onProgress: @escaping (Int64, Int64) -> Void) {
        self.total = total
        self.onProgress = onProgress
    }

    /// 更新某个 bucket 的进度，并回调聚合总量。
    func report(_ key: Int, received: Int64) {
        buckets[key] = received
        let sum = buckets.values.reduce(0, +)
        onProgress(sum, total)
    }
}

/// 分片目录的布局凭据：这批 part-N 是按「多大文件 / 多少段」切出来的。
/// 分段数一变，part-N 对应的字节区间就完全不同，绝不能当续传基础。
/// 落盘主要是给排查留证据；真正的防错由 downloadRange 的逐片长度校验完成。
private struct PartsMeta: Codable {
    let total: Int64
    let segments: Int
}

/// 魔搭下载客户端。
enum MSDownload {
    static let host = "https://modelscope.cn/api/v1/models"

    /// 列出仓库文件（format 决定过滤范围，按大小降序）。
    static func listFiles(org: String, name: String, format: ModelFormat = .ggufOnly) async throws -> [MSFile] {
        let orgEnc = org.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? org
        let nameEnc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let urlStr = "\(host)/\(orgEnc)/\(nameEnc)/repo/files?Revision=master&Recursive=true"
        guard let url = URL(string: urlStr) else {
            throw NSError(domain: "MS", code: -1, userInfo: [NSLocalizedDescriptionKey: "仓库地址无效"])
        }
        let (data, resp) = try await URLSession.shared.data(from: url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "MS", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "文件列表返回 \(http.statusCode)"])
        }
        struct Wrap: Codable {
            struct D: Codable { struct F: Codable {
                let Path: String; let Size: Int64; let Sha256: String?; let IsLFS: Bool?; let `Type`: String
            }; let Files: [F] }
            let Data: D
        }
        let w = try JSONDecoder().decode(Wrap.self, from: data)
        return w.Data.Files
            .filter { $0.Type == "blob" }
            .map { MSFile(path: $0.Path, size: $0.Size, sha256: $0.Sha256, isLFS: $0.IsLFS ?? false) }
            .filter { format.accepts(fileName: $0.path) }
            .sorted { $0.size > $1.size }
    }

    /// 直链下载某个文件到本地目录。返回保存路径。
    /// onProgress: (已下载字节, 总字节) 在后台线程回调。
    /// 用 DataDelegate 流式接收，逐块落盘，避免大文件吃内存；支持 Range 断点续传。
    static func download(org: String, name: String, filePath: String,
                         to dir: URL,
                         onProgress: @escaping (Int64, Int64) -> Void) async throws -> URL {
        guard let url = directURL(org: org, name: name, filePath: filePath) else {
            throw NSError(domain: "MS", code: -1, userInfo: [NSLocalizedDescriptionKey: "下载地址无效"])
        }
        let saveName = (filePath as NSString).lastPathComponent
        return try await download(url: url, saveName: saveName, to: dir, onProgress: onProgress)
    }

    /// 构造魔搭直链 URL（供下载与持久化记录复用）。
    static func directURL(org: String, name: String, filePath: String) -> URL? {
        // FilePath 是 query 参数，用 urlQueryAllowed 转义（含 / 等字符），避免路径被截断
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "/+&=")
        let enc = filePath.addingPercentEncoding(withAllowedCharacters: allowed) ?? filePath
        let orgEnc = org.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? org
        let nameEnc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let urlStr = "\(host)/\(orgEnc)/\(nameEnc)/repo?Revision=master&FilePath=\(enc)"
        return URL(string: urlStr)
    }

    /// 通用直链流式下载（魔搭与 HuggingFace 直链共用）。
    /// 自动路由：文件较小时走单连接（简单可靠）；较大时用多线程分段并发下载。
    /// 内置断点续传 + 自动重试 + 停滞看门狗。
    static func download(url: URL, saveName: String, to dir: URL,
                         onProgress: @escaping (Int64, Int64) -> Void,
                         maxRetries: Int = 8) async throws -> URL {
        // 先探测文件总大小，决定是否走多线程分段
        if let total = await probeSize(url: url), total > segmentThreshold {
            return try await downloadSegmented(url: url, saveName: saveName, total: total, to: dir, onProgress: onProgress)
        }
        return try await downloadSingle(url: url, saveName: saveName, to: dir, onProgress: onProgress, maxRetries: maxRetries)
    }

    /// 单连接流式下载（小文件 / 服务器不支持 Range 时的回退）。
    /// 内置断点续传 + 自动重试：直链（尤其魔搭）常中途断流，这里会把「没下满」的
    /// 情况自动重连续传，最多 maxRetries 轮，而不是让调用方拿到半个文件。
    static func downloadSingle(url: URL, saveName: String, to dir: URL,
                               onProgress: @escaping (Int64, Int64) -> Void,
                               maxRetries: Int = 8) async throws -> URL {
        let dest = dir.appendingPathComponent(saveName)

        for _ in 0...maxRetries {
            if Task.isCancelled { throw CancellationError() }

            // 已存在部分文件则断点续传
            var existingBytes: Int64 = 0
            if let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
               let existing = attrs[.size] as? Int64, existing > 0 {
                existingBytes = existing
            }

            var req = URLRequest(url: url)
            // 连接/请求超时：默认 URLSession 无超时，服务器挂起时会永久卡住（「点了没反应」的根因）。
            // 大文件下载数据本身可能很慢，所以只给「建立连接」和「响应头」设短超时，
            // 数据体不设超时（由下面的「停滞看门狗」负责）。
            req.timeoutInterval = 60
            if existingBytes > 0 {
                req.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
            }

            let streamer = StreamDownloader(dest: dest, resumeAt: existingBytes, onProgress: onProgress)
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 60        // 请求（含响应头）超时
            config.timeoutIntervalForResource = 0        // 资源总时长不设上限，交给看门狗
            let session = URLSession(configuration: config, delegate: streamer, delegateQueue: nil)

            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    streamer.onComplete = {
                        cont.resume()
                    }
                    session.dataTask(with: req).resume()
                }
            } onCancel: {
                session.invalidateAndCancel()
            }
            session.invalidateAndCancel()

            if let e = streamer.error { throw e }
            if Task.isCancelled { throw CancellationError() }

            // 判定是否下满：total 未知（服务器没给长度）时，只要没报错就认为完成；
            // total 已知时，已下字节必须达到 total 才算完整，否则续传重试。
            let received = streamer.received
            let total = streamer.total
            if total <= 0 || received >= total {
                return dest
            }
            // 没下满 → 短暂等待后自动续传（保留已下部分，靠 Range 续传）
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }

        throw NSError(domain: "MS", code: -2,
                      userInfo: [NSLocalizedDescriptionKey: "下载多次中断，仍未完成（已保留部分，可重试）"])
    }

    /// 超过此大小（字节）才启用多线程分段下载。默认 200 MB。
    /// 小于它走单连接更省事（避免分片合并开销与 Range 探测）。
    /// 用 static var 以便测试时可临时调低阈值强制走分段路径。
    static var segmentThreshold: Int64 = 200 * 1_048_576

    /// 分段并发数。魔搭/HF 直链对单 IP 并发连接有限制，8 段在多数网络下已接近带宽上限。
    static var segmentCount: Int = 8

    /// 探测远端文件总大小（发一个 Range: bytes=0-0 请求，读 Content-Range 的 total）。
    /// 服务器不支持 Range 时返回 nil，调用方回退单连接。
    static func probeSize(url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if let r = http.value(forHTTPHeaderField: "Content-Range"),
                   let last = r.split(separator: "/").last, let t = Int64(last) {
                    return t
                }
                // 服务器忽略 Range 返回 200：读 Content-Length
                if let l = http.value(forHTTPHeaderField: "Content-Length"), let t = Int64(l) {
                    return t
                }
            }
        } catch { /* 探测失败就回退单连接 */ }
        return nil
    }

    /// 多线程分段并发下载：把文件切成 segmentCount 段，各自用 Range 并发下载到临时分片，
    /// 全部完成后按顺序合并成最终文件。任一一段失败则整体重试（保留已完成的段）。
    static func downloadSegmented(url: URL, saveName: String, total: Int64, to dir: URL,
                                  onProgress: @escaping (Int64, Int64) -> Void,
                                  maxRetries: Int = 4) async throws -> URL {
        let dest = dir.appendingPathComponent(saveName)

        // 若最终文件已完整，直接返回（幂等）
        if let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
           let sz = attrs[.size] as? Int64, sz == total {
            onProgress(total, total)
            return dest
        }

        // 分片临时目录：dest 同名 + ".parts"
        let partsDir = dir.appendingPathComponent("\(saveName).parts", isDirectory: true)
        try? FileManager.default.createDirectory(at: partsDir, withIntermediateDirectories: true)

        // 落盘本次布局凭据，供事后排查「进度为何停住」。
        // 注意：这里刻意不因为分段数变化就清空整个 .parts —— 用户在 8/10 段之间
        // 切换时，旧分片里仍有可复用的正确字节。逐片有效性由 downloadRange 判定。
        let metaURL = partsDir.appendingPathComponent("meta.json")
        try? JSONEncoder().encode(PartsMeta(total: total, segments: segmentCount)).write(to: metaURL)

        for _ in 0...maxRetries {
            if Task.isCancelled { throw CancellationError() }

            // 计算段边界
            let n = segmentCount
            let seg = total / Int64(n)
            var ranges: [(Int, Int64, Int64)] = []   // (index, from, to) 闭区间
            for i in 0..<n {
                let from = Int64(i) * seg
                let to = (i == n - 1) ? (total - 1) : (from + seg - 1)
                ranges.append((i, from, to))
            }

            // 全局进度聚合（actor 线程安全）
            let meter = ProgressMeter(total: total, onProgress: onProgress)

            do {
                try await withThrowingTaskGroup(of: Error?.self) { group in
                    for (idx, from, to) in ranges {
                        group.addTask {
                            if Task.isCancelled { return CancellationError() }
                            let part = partsDir.appendingPathComponent("part-\(idx)")
                            // 该段已下完则跳过
                            if let a = try? FileManager.default.attributesOfItem(atPath: part.path),
                               let sz = a[.size] as? Int64, sz == (to - from + 1) {
                                await meter.report(idx, received: sz)
                                return nil
                            }
                            let err = await downloadRange(url: url, from: from, to: to, part: part) { recv in
                                Task { await meter.report(idx, received: recv) }
                            }
                            return err
                        }
                    }
                    // 收集结果：任一失败即抛错，触发外层重试
                    for try await err in group {
                        if let err { throw err }
                    }
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // 分段失败 → 稍候重试（保留已下完的段）
                try await Task.sleep(nanoseconds: 1_500_000_000)
                continue
            }

            // 所有段完成 → 合并
            if let err = merge(parts: partsDir, ranges: ranges.map { ($0.0, $0.1) }, to: dest, total: total) {
                throw err
            }
            // 合并成功，清理分片目录
            try? FileManager.default.removeItem(at: partsDir)
            onProgress(total, total)
            return dest
        }

        throw NSError(domain: "MS", code: -2,
                      userInfo: [NSLocalizedDescriptionKey: "分段下载多次失败，仍未完成（已保留部分，可重试）"])
    }

    /// 下载单个 Range 段到分片文件。返回错误（nil 表示成功）。
    /// 复用 StreamDownloader（含停滞看门狗），支持该段内部的断点续传。
    static func downloadRange(url: URL, from: Int64, to: Int64, part: URL,
                              onPartProgress: @escaping (Int64) -> Void) async -> Error? {
        // 该段已存在的字节（断点续传）
        var resume: Int64 = 0
        let segLen = to - from + 1
        if let a = try? FileManager.default.attributesOfItem(atPath: part.path),
           let sz = a[.size] as? Int64, sz > 0 {
            if sz > segLen {
                // 分片比本段还长 ⇒ 一定是另一套分段布局留下的脏数据。
                // 典型场景：分段数从 8 调到 10 后，旧 8 段分片（每片 7.43 GB）
                // 全都大于新 10 段的段长（5.94 GB），旧逻辑用「>= 就算完成」把它们
                // 全部跳过，进度虚高，且 merge 会把多余字节一并写进最终文件。
                // 这里把脏片改名隔离（不删除），从零重下这一段。
                let stale = part.deletingLastPathComponent()
                    .appendingPathComponent("\(part.lastPathComponent).stale-\(Int(Date().timeIntervalSince1970))")
                try? FileManager.default.moveItem(at: part, to: stale)
            } else {
                resume = sz
            }
        }
        if resume >= segLen {
            onPartProgress(segLen)
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.setValue("bytes=\(from + resume)-\(to)", forHTTPHeaderField: "Range")

        let streamer = StreamDownloader(dest: part, resumeAt: resume) { recv, _ in
            onPartProgress(recv)
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 0
        let session = URLSession(configuration: config, delegate: streamer, delegateQueue: nil)

        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                streamer.onComplete = { cont.resume() }
                session.dataTask(with: req).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
        session.invalidateAndCancel()

        if Task.isCancelled { return CancellationError() }
        if let e = streamer.error { return e }
        // 校验该段是否下满
        let got = streamer.received
        if got >= segLen { return nil }
        return NSError(domain: "MS", code: -4,
                       userInfo: [NSLocalizedDescriptionKey: "分段未下满（\(got)/\(segLen)）"])
    }

    /// 把各分片按顺序合并到最终文件。返回错误（nil 表示成功）。
    /// 用流式拷贝（分块读入）避免把整段几百 MB 读进内存导致 OOM。
    static func merge(parts: URL, ranges: [(index: Int, from: Int64)], to dest: URL, total: Int64) -> Error? {
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            let sorted = ranges.sorted(by: { $0.index < $1.index })
            for (i, r) in sorted.enumerated() {
                let idx = r.index
                // 每段应有长度由相邻段起点推出，最后一段补到 total。
                let expectedLen: Int64 = (i == sorted.count - 1)
                    ? total - r.from
                    : sorted[i + 1].from - r.from
                let p = parts.appendingPathComponent("part-\(idx)")
                guard let a = try? FileManager.default.attributesOfItem(atPath: p.path),
                      let sz = a[.size] as? Int64, sz == expectedLen,
                      let fin = FileHandle(forReadingAtPath: p.path) else {
                    try? FileManager.default.removeItem(at: dest)
                    return NSError(domain: "MS", code: -5,
                        userInfo: [NSLocalizedDescriptionKey: "合并前校验失败：part-\(idx) 缺失或长度不符（期望 \(expectedLen) 字节）"])
                }
                defer { try? fin.close() }
                // 分块流式拷贝，每块 8 MB，避免大段整读进内存
                while true {
                    let chunk = fin.readData(ofLength: 8 * 1_048_576)
                    if chunk.isEmpty { break }
                    try out.write(contentsOf: chunk)
                }
            }
            let finalSize = try out.offset()
            try out.synchronize()
            if finalSize != UInt64(total) {
                try? FileManager.default.removeItem(at: dest)
                return NSError(domain: "MS", code: -6,
                    userInfo: [NSLocalizedDescriptionKey: "合并后大小不符（\(finalSize)/\(total)），已阻止生成损坏文件"])
            }
            return nil
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return error
        }
    }

    /// 计算文件的 SHA256（流式分块，避免大文件整读进内存）。
    static func sha256(of url: URL) -> String? {
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return nil }
        defer { try? fh.close() }
        let hasher = SHA256Hasher()
        while true {
            let chunk = fh.readData(ofLength: 8 * 1_048_576)
            if chunk.isEmpty { break }
            hasher.update(chunk)
        }
        return hasher.finalHex()
    }

    /// 校验文件 sha256 是否与期望一致（大小写不敏感）。期望为空时视为「无法校验」返回 nil。
    static func verify(_ url: URL, sha256 expected: String?) -> Bool? {
        guard let expected, !expected.isEmpty else { return nil }
        guard let actual = sha256(of: url) else { return nil }
        return actual.lowercased() == expected.lowercased()
    }
}

/// 极简 SHA256 实现（用 CommonCrypto）。分块 update，避免大文件整读。
final class SHA256Hasher {
    private var ctx = CC_SHA256_CTX()
    init() { CC_SHA256_Init(&ctx) }
    func update(_ data: Data) {
        data.withUnsafeBytes { buf in
            _ = CC_SHA256_Update(&ctx, buf.baseAddress, CC_LONG(data.count))
        }
    }
    func finalHex() -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        digest.withUnsafeMutableBytes { buf in
            _ = CC_SHA256_Final(buf.bindMemory(to: UInt8.self).baseAddress, &ctx)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 下载记录持久化（断点续传）

/// 一次下载任务的持久化记录。用于应用重启后识别磁盘上的半截文件并提供「继续下载」。
/// 关键：半截文件本身不知道原始总大小，所以必须把 totalSize 与远端地址一起落盘。
struct DownloadRecord: Codable, Identifiable, Equatable {
    var id: String { fileName }
    /// 本地保存的文件名（不含目录）
    let fileName: String
    /// 远端直链 URL（重新下载/续传用）
    let remoteURL: String
    /// 文件总大小（字节）
    let totalSize: Int64
    /// 来源：ms / hf
    let source: String
    /// 创建时间戳（Unix 秒）
    let createdAt: Int64
    /// 期望的 sha256（可选，用于下载完成后校验完整性）
    let sha256: String?

    /// 磁盘上已下载的字节数（含 .parts 分片累计），由检测函数实时计算，不持久化
    var downloadedBytes: Int64 {
        // 单文件直下
        if let a = try? FileManager.default.attributesOfItem(atPath: localPath.path),
           let sz = a[.size] as? Int64 {
            return min(sz, totalSize)
        }
        // 分段下载：只累计有效的 part-<序号> 分片。
        // 排除 meta.json 与被隔离的 .stale-* 脏片；并封顶到 totalSize。
        // 否则残留分片会把进度推过 100%，任务会被误判「已完成」。
        var sum: Int64 = 0
        let parts = localPartsDir
        if let names = try? FileManager.default.contentsOfDirectory(atPath: parts.path) {
            for n in names where n.hasPrefix("part-")
                        && !n.dropFirst(5).isEmpty
                        && n.dropFirst(5).allSatisfy({ $0.isNumber }) {
                let p = parts.appendingPathComponent(n)
                if let a = try? FileManager.default.attributesOfItem(atPath: p.path),
                   let sz = a[.size] as? Int64 {
                    sum += sz
                }
            }
        }
        return min(sum, totalSize)
    }

    /// 续传进度 0~1
    var progress: Double {
        totalSize > 0 ? min(1.0, Double(downloadedBytes) / Double(totalSize)) : 0
    }

    var percentText: String {
        String(format: "%.0f%%", progress * 100)
    }

    /// 是否已完整：只有最终文件落盘、且字节数精确等于远端总大小才算完成。
    /// 绝不能用 .parts 分片累计判断 —— 分片目录可能残留另一套分段布局的旧文件，
    /// 累计值会虚高甚至超过 total，导致任务被误判完成、续传凭据被清除。
    var isComplete: Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: localPath.path),
              let sz = a[.size] as? Int64, sz == totalSize else { return false }
        return true
    }

    var localPath: URL {
        DownloadRecord.downloadDir.appendingPathComponent(fileName)
    }

    var localPartsDir: URL {
        DownloadRecord.downloadDir.appendingPathComponent("\(fileName).parts", isDirectory: true)
    }

    /// 下载目录（与 AppState.downloadDir 一致，但此处非隔离可同步调用）。
    static let downloadDir: URL = {
        let dl = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = dl.appendingPathComponent("MindModel", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    var remote: URL? { URL(string: remoteURL) }
}

/// 下载记录的存取。UserDefaults key mm.downloads。
enum DownloadStore {
    static let key = "mm.downloads"

    static func load() -> [DownloadRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([DownloadRecord].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [DownloadRecord]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func upsert(_ rec: DownloadRecord) {
        var list = load()
        list.removeAll { $0.id == rec.id }
        list.append(rec)
        save(list)
    }

    static func remove(_ fileName: String) {
        var list = load()
        list.removeAll { $0.id == fileName }
        save(list)
    }
}

// MARK: - 下载历史（已完成下载的清单）

/// 一次已完成的下载（历史记录）。用于「下载历史」清单，支持复用/删除。
struct HistoryRecord: Codable, Identifiable, Equatable {
    var id: String { fileName }
    let fileName: String
    let source: String        // ms / hf
    let totalSize: Int64
    let sha256: String?       // 校验后的实际哈希（若有）
    let completedAt: Int64    // Unix 秒
    var localPath: URL { DownloadRecord.downloadDir.appendingPathComponent(fileName) }
    var exists: Bool { FileManager.default.fileExists(atPath: localPath.path) }
    var sizeText: String {
        let gb = Double(totalSize) / 1_073_741_824.0
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(totalSize) / 1_048_576.0)
    }
}

enum HistoryStore {
    static let key = "mm.history"

    static func load() -> [HistoryRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([HistoryRecord].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [HistoryRecord]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func upsert(_ rec: HistoryRecord) {
        var list = load()
        list.removeAll { $0.id == rec.id }
        list.append(rec)
        save(list)
    }

    static func remove(_ fileName: String) {
        var list = load()
        list.removeAll { $0.id == fileName }
        save(list)
    }
}

/// 流式下载：DataDelegate 逐块写盘，回报进度。不把整个文件留在内存。
/// 内置「停滞看门狗」：若连续 `stallTimeout` 秒没有任何数据到达（服务器保持连接但已停止
/// 发送，或网络半开），主动取消任务并报错，避免 `withCheckedContinuation` 永久等待——
/// 这正是「点了下载没反应、进度条卡死」的根因之一。
final class StreamDownloader: NSObject, URLSessionDataDelegate {
    let dest: URL
    var resumeAt: Int64
    let onProgress: (Int64, Int64) -> Void
    var received: Int64 = 0
    var total: Int64 = 0
    var error: Error?
    /// 最后一次响应的 HTTP 状态码。0 表示还没拿到响应。
    /// 必须显式记录：镜像对「内容政策拒绝」的仓库回的是 **403 + 一段 64 字节的文字**，
    /// 而 body 本身会正常走完 dataTask，不记录状态码就会把「被拒绝」当成「下完了」，
    /// 最后只在校验阶段报「体积不符」，真实原因完全看不见。
    var statusCode: Int = 0
    /// 非 2xx 响应的正文（截断保存）。镜像的拒绝理由就写在这里面。
    var bodyText: String = ""
    var onComplete: (() -> Void)?
    private var fh: FileHandle?
    private weak var task: URLSessionDataTask?
    /// 连续无数据到达的上限（秒）。下载慢但持续有数据不触发；只有彻底停流才触发。
    private let stallTimeout: TimeInterval = 30
    private var stallTimer: DispatchSourceTimer?
    private var completed = false

    init(dest: URL, resumeAt: Int64, onProgress: @escaping (Int64, Int64) -> Void) {
        self.dest = dest
        self.resumeAt = resumeAt
        self.received = resumeAt   // 断点续传时进度从已有字节起算
        self.onProgress = onProgress
        super.init()
    }

    private func armStallWatchdog() {
        stallTimer?.cancel()
        stallTimer = nil
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + stallTimeout)
        t.setEventHandler { [weak self] in
            guard let self, !self.completed else { return }
            // 连续 30 秒没有任何数据 → 判为停滞，主动中断
            if self.error == nil {
                self.error = NSError(domain: "MS", code: -3,
                    userInfo: [NSLocalizedDescriptionKey: "下载停滞：连续 \(Int(self.stallTimeout)) 秒无数据，已中断（可重试续传）"])
            }
            self.task?.cancel()
        }
        t.resume()
        stallTimer = t
    }

    private func stopWatchdog() {
        stallTimer?.cancel()
        stallTimer = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.task = dataTask
        if let http = response as? HTTPURLResponse {
            statusCode = http.statusCode
            // 4xx/5xx：不建文件、不写盘。服务器回的是一段说明文字（镜像拒绝时是 64 字节），
            // 若照常落盘，会在磁盘上留下一个「看起来下好了」的假文件。
            if http.statusCode >= 400 {
                completionHandler(.allow)   // 仍读完 body，好把拒绝理由取出来
                return
            }
            if let r = http.value(forHTTPHeaderField: "Content-Range"),
               let last = r.split(separator: "/").last, let t = Int64(last) {
                total = t
            } else if let l = http.value(forHTTPHeaderField: "Content-Length"), let t = Int64(l) {
                total = t
            }
            // 服务器忽略 Range 返回 200（完整文件）时，从头写，不回退到 resumeAt
            if http.statusCode == 200 {
                resumeAt = 0
                received = 0
            }
        }
        do {
            if !FileManager.default.fileExists(atPath: dest.path) {
                FileManager.default.createFile(atPath: dest.path, contents: nil)
            }
            fh = try FileHandle(forWritingTo: dest)
            if resumeAt == 0 {
                try fh?.truncate(atOffset: 0)
            } else {
                try fh?.seek(toOffset: UInt64(resumeAt))
            }
        } catch {
            self.error = error
        }
        armStallWatchdog()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        armStallWatchdog()   // 每收到一块数据就重置停滞计时
        if statusCode >= 400 {
            // 错误响应体：只留前 512 字节做诊断，不写进目标文件
            if bodyText.utf8.count < 512,
               let s = String(data: data, encoding: .utf8) {
                bodyText += s
            }
            return
        }
        do { try fh?.write(contentsOf: data) } catch { self.error = error }
        received += Int64(data.count)
        onProgress(received, total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        completed = true
        stopWatchdog()
        try? fh?.close()
        fh = nil
        if let err { self.error = err }
        // HTTP 层错误优先于网络错误上报：状态码是判断「镜像内容政策拒绝」的唯一依据，
        // 网络错误信息（如 -1011）会把 403 这个事实盖掉。
        if statusCode >= 400 {
            self.error = MSError.httpStatus(statusCode, body: bodyText)
        }
        onComplete?()
    }
}

/// 下载层的结构化错误。`code` 保留 HTTP 状态码，方便调用方按 403 做「镜像→直连」回退，
/// 而不必去解析 `localizedDescription` 的字符串。
enum MSError {
    case httpStatus(Int, body: String)

    var statusCode: Int {
        if case let .httpStatus(s, _) = self { return s }
        return 0
    }

    static func asNSError(_ s: Int, body: String) -> NSError {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = trimmed.isEmpty ? "" : "：\(String(trimmed.prefix(160)))"
        return NSError(domain: "MS", code: s,
                       userInfo: [NSLocalizedDescriptionKey: "服务器返回 HTTP \(s)\(detail)"])
    }
}

extension MSError: Error {}

extension MSError: LocalizedError {
    var errorDescription: String? {
        if case let .httpStatus(s, body) = self {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = trimmed.isEmpty ? "" : "：\(String(trimmed.prefix(160)))"
            return "服务器返回 HTTP \(s)\(detail)"
        }
        return nil
    }
}
