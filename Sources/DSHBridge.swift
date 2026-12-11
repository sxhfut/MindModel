import Foundation

// MARK: - 智能体引擎
//
// 两套引擎并存，不是替换关系：
//
//   .builtin —— 本文件之外的 Agent.swift，直接在 App 内跑
//               「Ollama/OpenAI function calling + 7 个内置工具」，最多 12 步。
//               优点是零依赖、每一步都能弹窗确认；缺点是能力天花板低：
//               没有子代理、没有持久 shell、没有中途压缩、脚本一长就散架。
//
//   .dsh    —— DeepSeek Harness（@deepseek-ai/dsh）作为**子进程**跑，
//               通过 stdin/stdout 上的 newline-delimited JSON-RPC 2.0 驱动。
//               计划模式、子代理、持久 bash、技能、上下文压缩、会话续聊都在它那边。
//
// 为什么不把 dsh 的推理也搬进来：它是 Node/TypeScript 运行时，230+ 个插件包，
// 用 Swift 复刻没有意义。桥接的是**协议**，不是实现。
//
// 协议面极小（实测 @deepseek-ai/dsh 0.1.5-rc.2 / sdk-minimal）：
//   客户端 → 服务端：initialize / session/prompt / shutdown
//   服务端 → 客户端：session.event / session.status / subagent.started / subagent.finished
// 所以整个桥不到 500 行，且解析全部是可单测的纯函数。

/// 智能体引擎选择。
enum AgentEngine: String, CaseIterable, Identifiable {
    case builtin
    case dsh

    var id: String { rawValue }

    var label: String {
        switch self {
        case .builtin: return "内置"
        case .dsh: return "DeepSeek Harness"
        }
    }

    var hint: String {
        switch self {
        case .builtin:
            return "App 内自己跑的工具环：读/写/列/搜/联网/命令/生图，最多 12 步。零依赖，但能力有限。"
        case .dsh:
            return "外部 dsh 子进程驱动：计划模式、子代理、持久 shell、技能、上下文压缩、会话续聊。需要本机有 Node 与 dsh。"
        }
    }
}

// MARK: - dsh 定位

/// 一处 dsh 安装。`binJS` 是 dsh 包的入口脚本，`node` 是跑它的解释器。
struct DSHLocation {
    var node: String
    var binJS: String
    var version: String
    var profile: String

    /// 候选 node：GUI 应用的 PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin，
    /// 不能指望 `node` 直接可执行，必须逐个探。
    static func nodeCandidates() -> [String] {
        var out: [String] = []
        if let e = ProcessInfo.processInfo.environment["DSH_NODE"], !e.isEmpty { out.append(e) }
        out.append("/opt/homebrew/bin/node")
        out.append("/usr/local/bin/node")
        out.append(NSHomeDirectory() + "/.workbuddy/binaries/node/versions/22.23.4-6/bin/node")
        out.append("/usr/bin/node")
        return out
    }

    /// 候选 dsh 入口。npx 缓存里的路径带哈希，只能扫；
    /// 按修改时间倒序，取最近用过的那个（用户升级后新目录自然排在前面）。
    static func binCandidates() -> [String] {
        var out: [String] = []
        if let e = ProcessInfo.processInfo.environment["DSH_BIN"], !e.isEmpty { out.append(e) }

        let npx = NSHomeDirectory() + "/.npm/_npx"
        if let dirs = try? FileManager.default.contentsOfDirectory(atPath: npx) {
            let found = dirs.compactMap { d -> (String, Date)? in
                let p = npx + "/" + d + "/node_modules/@deepseek-ai/dsh/lib/bin.js"
                guard FileManager.default.fileExists(atPath: p) else { return nil }
                let m = (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date
                return (p, m ?? .distantPast)
            }
            out.append(contentsOf: found.sorted { $0.1 > $1.1 }.map { $0.0 })
        }

        out.append("/opt/homebrew/lib/node_modules/@deepseek-ai/dsh/lib/bin.js")
        out.append("/usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js")
        return out
    }

    /// 探测本机可用的 dsh；返回 nil 表示没装。
    ///
    /// profile 的选择有个容易踩的坑：`sdk-minimal` 模板**刻意不叠 dsh-base**，
    /// 它的补丁里只有 2 个工具（bash / pwsh）。而 `sdk` 模板是
    /// 「dsh-base + dsh-sdk-app」，86 个插件、14 个工具、还带计划模式与子代理。
    /// 所以优先 `mindmodel-agent`，退回 `mindmodel-sdk` 只为了不让旧环境直接坏掉。
    static func discover(profile wanted: String? = nil) -> DSHLocation? {
        let fm = FileManager.default
        let node = nodeCandidates().first { fm.isExecutableFile(atPath: $0) }
        let bin = binCandidates().first { fm.fileExists(atPath: $0) }
        guard let node, let bin else { return nil }

        // 版本号从 package.json 读，读不到就标 unknown（不影响运行）
        var version = "unknown"
        let pkg = ((bin as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/package.json"
        if let d = fm.contents(atPath: pkg),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let v = o["version"] as? String {
            version = v
        }

        let candidates = [wanted,
                          ProcessInfo.processInfo.environment["DSH_PROFILE"],
                          "mindmodel-agent",
                          "mindmodel-sdk"].compactMap { $0 }
        let chosen = candidates.first { profileExists($0) } ?? candidates.first ?? "mindmodel-agent"
        return DSHLocation(node: node, binJS: bin, version: version, profile: chosen)
    }

    static func profilesRoot() -> String {
        NSHomeDirectory() + "/.dsh/profiles"
    }

    static func profileExists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: profilesRoot() + "/" + name + "/package.json")
    }

    /// 用 `sdk` 模板自建 profile（dsh-base + dsh-sdk-app）。
    ///
    /// 为什么应用要自己建：否则用户必须先手敲一条 npx 命令才能用智能体，
    /// 而且很容易敲成 `sdk-minimal`——那样工具只有 2 个，表现为"什么都不会干"。
    /// 一次性代价约十几秒，返回 nil 表示成功。
    static func ensureProfile(_ name: String, at loc: DSHLocation) -> String? {
        if profileExists(name) { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: loc.node)
        p.arguments = [loc.binJS, "--profile", name,
                       "--from-default-profile", "sdk", "--dump-config"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return "无法执行 node：\(error.localizedDescription)" }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return "建 profile 失败（\(p.terminationStatus)）：\(e.prefix(300))"
        }
        return profileExists(name) ? nil : "建 profile 后仍未找到 package.json"
    }
}

// MARK: - 帧解析（纯函数，可单测）

/// 一行传输里的三种帧。协议里没有 batch，所以一条就是一条。
enum DSHFrame: Equatable {
    case response(id: Int, result: String?, errorCode: Int?, errorMessage: String?)
    case notification(method: String)
    case garbage

    /// 把一行 JSON 判成响应 / 通知 / 垃圾。
    /// 只解析出判别所需的最小信息；params 与 result 的细分交给上层按需再解一层，
    /// 这样这个函数可以脱离 Foundation 的 JSONSerialization 之外的任何依赖被测试。
    static func parse(_ line: String) -> DSHFrame {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let d = t.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return .garbage }

        if let method = o["method"] as? String {
            // 带 id 的 method 是「请求」（服务端反向调用），这里当前不会出现；
            // 协议只有单向通知，所以一律按通知处理。
            return .notification(method: method)
        }
        guard let id = o["id"] as? Int else { return .garbage }
        if let err = o["error"] as? [String: Any] {
            return .response(id: id,
                             result: nil,
                             errorCode: err["code"] as? Int,
                             errorMessage: err["message"] as? String)
        }
        var result: String?
        if let r = o["result"],
           let rd = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) {
            result = String(data: rd, encoding: .utf8)
        }
        return .response(id: id, result: result, errorCode: nil, errorMessage: nil)
    }
}

// MARK: - 事件 → 界面步骤（纯函数，可单测）

/// 一条待办。dsh 的 `todo_write` 是**整表替换**（没有增量更新），
/// 所以每次拿到 events 里的 `todo/write` 就整体覆盖界面上的那一栏。
struct DSHTodo: Identifiable, Equatable {
    var id: String { content }
    var content: String
    var status: String   // pending / in_progress / completed

    var label: String {
        switch status {
        case "completed": return "已完成"
        case "in_progress": return "进行中"
        default: return "待开始"
        }
    }
}

/// 从智能体的步骤里捡出「真的落到磁盘上的产物」。
///
/// 为什么靠扫文本而不是靠协议：dsh 有 `present` 工具（模型显式声明交付物），
/// 但 `sdk` 模板里没启用它。模型实际的产出方式五花八门——
/// `write` 工具、`bash` 里跑 python 存图、`cp`、`curl -o`——
/// 唯一共同的痕迹是**工具输出或参数里出现了绝对路径**。所以扫路径、再 stat 验真。
///
/// 只认绝对路径，不做相对路径猜测：猜错了会把无关文件当成产物，比漏报更糟。
enum DSHArtifactScanner {

    /// 常见产物后缀。限定的目的是别把 `.log` / `.tmp` 也当交付物。
    static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "bmp", "tiff",
        "pdf", "md", "txt", "csv", "json", "html",
        // svg 单独列：它是矢量图、不是光栅图，魔数校验对它会一律判假
        // （`<svg` 开头对不上 PNG/JPEG 那几种头）。2026-12 实测：让 35B 用 SVG
        // 画鹈鹕，文件老老实实落盘了，卡片却显示「交付物 0 个」——就是这个漏洞。
        "svg",
        // 动画产物：`mm-anim` 默认出 GIF 与 MP4。GIF 归图片（能直接显示首帧），
        // MP4 这类视频单列一类，否则它会被当成「其它文件」只有一行文件名。
        "mp4", "mov", "m4v", "webm",
        "docx", "xlsx", "pptx", "zip",
        "swift", "py", "js", "ts", "sh",
    ]

    /// 从一段文本里提取形如绝对路径的候选串。用 Scanner 手写而不是正则：
    /// 路径里带中文、空格、括号时，正则的字符类要么吞掉后续内容，要么在中文处断开，两头都不对。
    ///
    /// 三条规则（都是被真实误判逼出来的）：
    /// 1. 中文算路径字符。孙老师这边的文件名很多时候是中文，按 ASCII 切会把真产物切碎。
    /// 2. 空格先当路径字符，**当且仅当**当前串还没有已知扩展名——
    ///    `我的 图.png` 要留住空格，`/tmp/a.txt 然后写…` 要在空格处断开。
    /// 3. 中文正文紧跟路径时整串会粘在一起（`…/图.png完成`），
    ///    所以额外吐一个「削掉尾部中文」的候选，让扩展名检查去挑对的那个。
    static func paths(in text: String) -> [String] {
        var out: [String] = []
        var cur = ""

        func looksLikePath(_ s: String) -> Bool { s.hasPrefix("/") || s.hasPrefix("~/") }
        func flush() {
            defer { cur = "" }
            var c = cur
            while c.hasSuffix(" ") { c.removeLast() }   // 空格可能是刚被当路径字符吃进来的
            guard looksLikePath(c), !c.contains("/ "), c.count > 1 else { return }
            out.append(c)
            var trimmed = c
            while let last = trimmed.last, isCJK(last) { trimmed.removeLast() }
            if trimmed != c, looksLikePath(trimmed) { out.append(trimmed) }
        }

        for ch in text {
            switch ch {
            case "/":
                // 路径从 "/" 起算。前面若攒的是正文（"saved to "），必须在斜杠处重开，
                // 否则整串变成 "saved to /tmp/a.png"，hasPrefix("/") 一判就整条丢掉。
                // 例外：`~` 单独攒着时要留住，否则 `~/Desktop/x.png` 会退化成 `/Desktop/x.png`。
                if !cur.isEmpty && cur != "~" && !looksLikePath(cur) { cur = "" }
                cur.append(ch)
            case ".", "-", "_", "+":
                cur.append(ch)
            case " ":
                // 串还没开始（前导空格）就丢掉，否则下一段 "/tmp/x" 会带着前导空格起头，
                // 判定 hasPrefix("/") 失败，整条路径被漏掉。
                if cur.isEmpty { break }
                // 已带已知扩展名 → 空格是分隔符；否则当成文件名里的空格
                if extensions.contains((cur as NSString).pathExtension.lowercased()) {
                    flush()
                } else {
                    cur.append(ch)
                }
            case "\t", "\n", "\"", "'", ")", "]", "}", ",", ":", "=",
                 "*", "@", "|", ";", "<", ">", "?", "（", "）", "(", "[", "{":
                flush()
            default:
                if ch.isLetter || ch.isNumber || ch == "~" { cur.append(ch) }
                else { flush() }
            }
        }
        flush()
        return out
    }

    /// 汉字 / 全角符号。用来剥掉「路径后面紧跟正文」那一截。
    private static func isCJK(_ ch: Character) -> Bool {
        for u in ch.unicodeScalars {
            let v = u.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) { return true }
        }
        return false
    }

    /// 扫步骤，返回真实存在、且修改时间不早于 `since` 的文件（按修改时间倒序、去重）。
    ///
    /// `since` 用来排除「只是读到的旧文件」——智能体常会把 cwd 里早就存在的
    /// 文件列出来，那些不是本轮产物，显示成交付物会误导。
    static func scan(steps: [AgentStep], since: Date, limit: Int = 12) -> [URL] {
        var seen = Set<String>()
        // 归一化去重：dsh 的 fs 工具在结果里回报 realpath（`/private/tmp/x`），
        // 而模型在答复里常写符号链接路径（`/tmp/x`）。字符串不同、文件是同一个，
        // 只按字面去重的话「交付物 2 个」里会出现两个同名文件。
        var seenReal = Set<String>()
        var found: [(URL, Date)] = []

        for s in steps {
            for candidate in paths(in: s.title + "\n" + s.detail) {
                let p = (candidate as NSString).expandingTildeInPath
                guard p.hasPrefix("/"), !seen.contains(p) else { continue }
                seen.insert(p)

                let ext = (p as NSString).pathExtension.lowercased()
                guard extensions.contains(ext) else { continue }
                // 依赖目录里的文件不算交付物。实测：让 agent 渲染 SVG 时它自己
                // `pip install cairosvg`，安装过程把 site-packages 里的 .py 全摸了一遍，
                // 卡片上就冒出「文件 · .../cairosvg/surface.py」这种谁都不要的东西。
                if isDependencyPath(p) { continue }
                let attrs = try? FileManager.default.attributesOfItem(atPath: p)
                guard let attrs,
                      (attrs[.type] as? FileAttributeType) == .typeRegular,
                      let mtime = attrs[.modificationDate] as? Date,
                      mtime >= since.addingTimeInterval(-2) else { continue }
                // 归一化之后再判重（放在验真之后：不存在的路径不该挡住后面那条真路径）
                let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
                guard !seenReal.contains(real) else { continue }
                // 扩展名说是图、内容不是图：多半是 agent 用 write 造了个占位 png。
                // 不认它，否则卡片上会出现一张裂图，还让人以为「出好了」。
                if isImage(URL(fileURLWithPath: p)), !isRealImage(URL(fileURLWithPath: p)) {
                    continue
                }
                seenReal.insert(real)
                found.append((URL(fileURLWithPath: p), mtime))
            }
        }

        return found.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0 }
    }

    /// 依赖目录：产物里出现这些路径，多半是「装包 / 编译」的副产物，不是用户要的东西。
    static func isDependencyPath(_ path: String) -> Bool {
        for m in ["/site-packages/", "/node_modules/", "/.git/", "/dist-packages/",
                  "/.venv/", "/venv/", "/__pycache__/", "/.build/"] where path.contains(m) {
            return true
        }
        return false
    }

    /// 视频产物（动画链路出的短片）。GIF 不算在内——它能当图片直接显示。
    static func isVideo(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v", "webm"].contains(url.pathExtension.lowercased())
    }

    static func isImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "webp", "gif", "heic", "bmp", "tiff"]
            .contains(url.pathExtension.lowercased())
    }

    /// 扩展名说是图片、内容却不是。
    ///
    /// 实测 dsh 会先 `write` 一个占位文件到目标 png 路径（内容是
    /// "This is a placeholder. The actual image will be generated…"），
    /// 真命令跑成功后把它覆盖掉，所以平时看不出来。但真命令失败时，
    /// 卡片会把一个纯文本当图片展示——缩略图裂开，还会让人以为「图出好了」。
    /// 扩展名可以是任意字符串，前 12 字节骗不了人。
    static func isRealImage(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 12)) ?? Data()
        guard head.count >= 4 else { return false }
        func byte(_ i: Int) -> UInt8? { i < head.count ? head[head.startIndex + i] : nil }
        func ascii(_ r: Range<Int>) -> String? {
            guard head.count >= r.upperBound else { return nil }
            return String(bytes: head[head.startIndex + r.lowerBound..<head.startIndex + r.upperBound],
                          encoding: .ascii)
        }
        // PNG / JPEG / GIF / BMP / WEBP / TIFF / HEIC
        if [0x89, 0x50, 0x4E, 0x47].indices.allSatisfy({ byte($0) == [0x89, 0x50, 0x4E, 0x47][$0] }) {
            return true
        }
        if byte(0) == 0xFF, byte(1) == 0xD8, byte(2) == 0xFF { return true }
        if ascii(0..<4) == "GIF8" { return true }
        if ascii(0..<2) == "BM" { return true }
        if ascii(0..<4) == "RIFF", ascii(8..<12) == "WEBP" { return true }
        if ascii(0..<4) == "II*\u{0}" || ascii(0..<4) == "MM\u{0}*" { return true }
        if ascii(4..<8) == "ftyp" { return true }
        return false
    }
}

/// 注入给外部引擎的「科研检索」说明。和生图那段同一个机制：外部进程拿不到 App 的任何东西，
/// 只能靠一段话说清「这台机器上哪条路是通的」。
///
/// 为什么必须给：`web_search` 在本机是 `@deepseek-ai/dsh-web-search-deepseek`，
/// 凭据来自 `DEEPSEEK_API_KEY`（见 `--dump-config` 的组合树）。本机没有这个 key，
/// 实测每次都返回 `HTTP 401 Authentication Fails`，模型会反复重试、把整个任务时间耗光。
/// 而 `web_fetch` 是纯 HTTP，不需要任何 key——学术 API（arXiv / Crossref / S2）恰好都免 key，
/// 所以科研检索这条路**通**，只是得明确告诉它打哪个地址。
enum DSHResearch {

    static func hint() -> String {
        """
        【本机科研检索能力】这一段是环境说明，不是任务内容。

        通用网页搜索在本机不可用（没有配置凭据，调用会返回 401）。**不要反复重试它**，
        把时间花在下面这些免凭据的学术接口上，用 web_fetch 直接取：

            候选检索
            https://export.arxiv.org/api/query?search_query=all:"<英文关键词>"&max_results=10
            https://api.crossref.org/works?query.bibliographic=<英文关键词>&rows=10
            https://api.semanticscholar.org/graph/v1/paper/search?query=<英文关键词>&limit=10&fields=title,year,authors,externalIds

            取详情
            https://arxiv.org/abs/<arxiv id>
            https://api.crossref.org/works/<doi>

        规则（每一条都是为了引用可追溯，写论文和申报书时会被逐条核对）：
        1. 一律用 https。http 会被跨域重定向挡下来（实测报 cross-origin redirect），白跑一轮。
        2. 每条文献必须带**可点开的标识**：arXiv id 或 DOI。拿不到标识的条目，不要写进结论。
        3. 只写返回里真实存在的标题 / 年份 / 作者。**绝不补全、绝不凭记忆编造**。
           检索不到就直接说检索不到——编一条看起来合理的引用，比空着危害大得多。
        4. 中文课题先把术语翻成英文再检索（这条库以英文文献为主）。
        5. 一次最多引 10 条，避免把上下文塞满导致后半段任务质量下降。
        6. 你写进笔记的每一条都会被**机器核验**：arXiv id 与 DOI 会被逐个解析，
           解析到的真实标题会和你写的标题比对。标识真实但标题对不上的，会被判为「标题错配」
           ——这比编号写错更难发现，也最伤引用链。所以标题必须**原样复制**接口返回的值，
           不要自己翻译、改写或补全。真实数据里没有这条，就把它删掉，不要留着占位。

        """
    }
}

/// 精简模式下「一行摘要」的取数逻辑。
/// 放在桥这一侧而不是 View 里，是为了能测：工具参数是**多行 JSON**，
/// 直接截第一行永远得到 `{`，界面上看着像「参数没传进来」，
/// 实际是渲染取错了字段——这种错很难靠眼睛归因。
enum DSHStepDigest {

    static func summary(kind: AgentStep.Kind, title: String, detail: String) -> String {
        kind == .tool ? toolArgs(detail) : firstLine(detail)
    }

    /// 从工具参数（`prettyArgs` 出来的 JSON 字符串）里挑「动了什么」写到一行。
    /// 解不出 JSON 就退回第一行原文——`命令 /xxx` 这类 detail 本来就不是 JSON。
    static func toolArgs(_ detail: String) -> String {
        guard let d = detail.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: d),
              let obj = raw as? [String: Any], !obj.isEmpty else {
            return firstLine(detail)
        }
        // 这些键决定这次调用到底动了什么，是用户唯一想认出的信息
        let prefer = ["file_path", "path", "command", "prompt", "url", "query",
                      "pattern", "dir", "task", "description", "content"]
        var parts: [String] = []
        var used = Set<String>()
        for k in prefer {
            guard let v = obj[k] else { continue }
            parts.append("\(k)=\(flat(v, limit: 70))")
            used.insert(k)
            if parts.count == 2 { break }
        }
        // 首选键不够两个时用剩下的补：`read` 的 limit、`bash` 的 cwd 这类参数
        // 恰恰是判断「它到底要干什么」的关键，丢掉就只剩一个光秃秃的路径。
        if parts.count < 2 {
            for (k, v) in obj.sorted(by: { $0.key < $1.key }) where !used.contains(k) {
                parts.append("\(k)=\(flat(v, limit: 36))")
                if parts.count == 2 { break }
            }
        }
        return "(" + parts.joined(separator: ", ") + ")"
    }

    static func firstLine(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = t.firstIndex(of: "\n") { return String(t[t.startIndex..<i]) }
        return t.isEmpty ? "（空）" : t
    }

    private static func flat(_ v: Any, limit: Int) -> String {
        var s: String
        if let str = v as? String {
            s = str
        } else if JSONSerialization.isValidJSONObject(v),
                  let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]),
                  let enc = String(data: d, encoding: .utf8) {
            s = enc
        } else {
            s = "\(v)"
        }
        s = s.replacingOccurrences(of: "\n", with: "⏎")
            .replacingOccurrences(of: "\t", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.count > limit ? String(s.prefix(limit)) + "…" : s
    }
}

/// 把 dsh 的 session.event 翻译成界面上那一行。返回 nil = 不渲染（噪音事件）。
///
/// 事件信封实测形状：
///   { "type": "assistant/message", "seq": 9, "time": 1796775965808,
///     "data": { "turn": 1, "step": 1, "message": { "role": "assistant",
///       "content": [ { "type": "tool-call", "id": "call_x", "name": "bash",
///                      "arguments": "{\"command\": \"wc -l f\"}" } ],
///       "source": { "kind": "model", "provider": "...", "model": "..." } } } }
///
/// 注意 `arguments` 是**JSON 字符串**而不是对象 —— 这是 dsh 的线格式，
/// 按字典取会拿到 nil，工具参数就全丢了。
enum DSHMapper {

    /// 一个 assistant/message 可能同时含文字与多个工具调用，所以返回数组。
    /// `session` 用于把子代理的步骤归到它自己名下（事件流是一条共用通道）。
    static func steps(from event: [String: Any], session: String = "") -> [AgentStep] {
        guard let type = event["type"] as? String,
              let data = event["data"] as? [String: Any] else { return [] }
        let rows = rawSteps(type: type, data: data)
        guard !session.isEmpty else { return rows }
        return rows.map { s in
            var c = s
            c.session = session
            return c
        }
    }

    private static func rawSteps(type: String, data: [String: Any]) -> [AgentStep] {

        switch type {
        case "turn/start":
            let turn = data["turn"] as? Int ?? 0
            return [AgentStep(kind: .thought, title: "第 \(turn) 轮", detail: "提交任务，模型开始规划。")]

        case "assistant/message":
            guard let msg = data["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return [] }
            var out: [AgentStep] = []
            for block in content {
                switch block["type"] as? String {
                case "reasoning":
                    if let t = block["text"] as? String, !t.isEmpty {
                        out.append(AgentStep(kind: .thought, title: "思考", detail: clip(t, 4000)))
                    }
                case "tool-call":
                    let name = block["name"] as? String ?? "?"
                    let raw = block["arguments"] as? String ?? ""
                    out.append(AgentStep(kind: .tool, title: "调用 \(name)",
                                         detail: clip(prettyArgs(raw), 4000)))
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty {
                        out.append(AgentStep(kind: .answer, title: "答复", detail: t))
                    }
                default:
                    break
                }
            }
            return out

        case "tool/result":
            guard let msg = data["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]],
                  let first = content.first else { return [] }
            let isError = (first["isError"] as? Bool) ?? false
            let inner = first["content"] as? [[String: Any]] ?? []
            let text = inner.compactMap { $0["text"] as? String }.joined(separator: "\n")
            let callId = first["toolCallId"] as? String ?? ""
            return [AgentStep(kind: .result,
                              title: isError ? "工具失败" : "工具结果",
                              detail: clip((text.isEmpty ? "（无输出）" : text)
                                           + (callId.isEmpty ? "" : "\n[callId: \(callId)]"),
                                           4000))]

        case "subagent.started":
            let child = data["childSessionId"] as? String ?? "?"
            return [AgentStep(kind: .thought, title: "派生子代理",
                              detail: "子会话 \(clip(child, 40)) 已创建。")]

        case "subagent.finished":
            let st = data["status"] as? String ?? "?"
            return [AgentStep(kind: .result, title: "子代理结束", detail: "状态：\(st)")]

        case "compaction/start":
            return [AgentStep(kind: .thought, title: "压缩上下文",
                              detail: "会话变长，dsh 开始把前半段摘要掉。长任务里这一行出现是正常的。")]

        case "compaction/summary":
            let n = data["shadowedTokenCount"] as? Int ?? 0
            let model = (data["model"] as? String) ?? ""
            return [AgentStep(kind: .result, title: "压缩完成",
                              detail: "摘要掉约 \(n) tokens" + (model.isEmpty ? "" : "（由 \(model) 生成摘要）"))]

        case "approval/asked":
            // 这一行是「诚实告知」而不是功能：SDK 协议只有服务端→客户端的单向通知，
            // 没有让客户端回话的通道，所以这里只能显示，不能替用户点同意。
            let tool = data["toolName"] as? String ?? "?"
            let why = data["reason"] as? String ?? ""
            return [AgentStep(kind: .result, title: "需要批准 · \(tool)",
                              detail: (why.isEmpty ? "dsh 在等一个批准。" : why)
                                  + "\n（当前 SDK 通道无法回话，请在 dsh 侧配置权限预设，或改用完整 Web 界面）")]

        case "goal/change":
            let g = data["goal"] as? String ?? ""
            return g.isEmpty ? [] : [AgentStep(kind: .thought, title: "目标", detail: clip(g, 500))]

        case "command/run":
            let n = data["name"] as? String ?? "?"
            let a = data["args"] as? String ?? ""
            return [AgentStep(kind: .tool, title: "命令 /\(n)", detail: a.isEmpty ? "（无参数）" : a)]

        default:
            // turn/end、step/start、step/end、request/header、request/context、
            // session/title、agent/inbox/spliced 等一律不渲染，否则一屏全是噪音
            return []
        }
    }

    /// `plan/mode`：计划模式开关。返回 nil = 这条事件不是计划模式。
    static func planActive(from event: [String: Any]) -> Bool? {
        guard (event["type"] as? String) == "plan/mode",
              let data = event["data"] as? [String: Any] else { return nil }
        return data["active"] as? Bool
    }

    /// `todo/write`：整表替换的待办清单。返回 nil = 这条事件不是待办写入。
    ///
    /// 注意区分「没有待办」和「这条事件与待办无关」：前者要给空数组，
    /// 后者要给 nil，否则每收到一条无关事件就会把界面上的清单清空。
    static func todos(from event: [String: Any]) -> [DSHTodo]? {
        guard (event["type"] as? String) == "todo/write",
              let data = event["data"] as? [String: Any] else { return nil }
        guard let raw = data["todos"] as? [[String: Any]] else { return [] }
        return raw.compactMap { o in
            guard let c = o["content"] as? String, !c.isEmpty else { return nil }
            return DSHTodo(content: c, status: (o["status"] as? String) ?? "pending")
        }
    }

    /// 工具参数是 JSON 字符串：能解就按 key 排序重排（好看且稳定），解不了就原样。
    static func prettyArgs(_ raw: String) -> String {
        guard !raw.isEmpty else { return "（无参数）" }
        guard let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d),
              let rd = try? JSONSerialization.data(withJSONObject: o,
                                                   options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: rd, encoding: .utf8) else { return raw }
        return s
    }

    private static func clip(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)) + "\n…（截断，共 \(s.count) 字符）" : s
    }
}

// MARK: - 桥客户端

/// 向界面回报的一次更新。
enum DSHUpdate {
    case ready(version: String)      // 握手成功
    case step(AgentStep)             // 一行可见进展
    case plan(Bool)                  // 计划模式开关（plan/mode）
    case todos([DSHTodo])            // 待办清单整表替换（todo/write）
    case child(id: String, status: String)  // 子代理 started / finished
    case status(String)              // running / idle
    case finished(ok: Bool, message: String)  // 收尾
}

/// 一个 dsh 子进程 + 一条 JSON-RPC 通道。
///
/// 全同步 + 回调的实现，刻意不用 async/await：stdout 的读循环天然是阻塞的，
/// 用 continuation 去包反而要自己管锁和取消；回调版在 Swift 5 模式下更稳。
final class DSHClient {

    private let loc: DSHLocation
    private let cwd: String
    private let patchPath: String
    private let env: [String: String]

    private var proc: Process?
    private var stdinFH: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: (String?, Int?, String?) -> Void] = [:]
    private let lock = NSLock()
    private var finishedOnce = false

    /// 每个请求的超时。工具环里一次模型调用可能很久，
    /// 但握手与关停必须快速失败，否则界面会一直转圈。
    var handshakeTimeout: TimeInterval = 30

    init(location: DSHLocation, cwd: String, patchPath: String, env: [String: String]) {
        self.loc = location
        self.cwd = cwd
        self.patchPath = patchPath
        self.env = env
    }

    // MARK: 环境

    /// 由当前选中的推理后端拼出 dsh 要的环境变量。
    ///
    /// dsh 的 LLM 适配器读 `DEEPSEEK_BASE_URL`，请求体是 OpenAI 的 chat/completions 形状。
    /// Ollama 与 oMLX 都提供 `/v1/chat/completions`，所以同一套环境对两边都成立：
    /// 智能体因此跟着「推理后端」这个开关走，不需要第二处配置。
    static func environment(for endpoint: BackendEndpoint) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        // 注意：`normalizedBase` 对 ollamaNative 是**剥掉** /v1 的（给原生 /api/* 用），
        // 但 dsh 走的是 OpenAI 形状，必须带 /v1 —— Ollama 的兼容端点在 /v1/chat/completions。
        // 这里补回来，等于把「哪家要不要带 v1」这个坑在本层收掉，不再外泄。
        let base = endpoint.kind == .openAICompat
            ? endpoint.normalizedBase
            : endpoint.normalizedBase + "/v1"
        e["DEEPSEEK_BASE_URL"] = base
        // Ollama 的 OpenAI 兼容端点不校验 key，给个占位；oMLX 要真的 key。
        e["DEEPSEEK_API_KEY"] = endpoint.apiKey.isEmpty ? "local" : endpoint.apiKey
        e["DSH_CONTEXT_WINDOW"] = "32768"
        // 这里**刻意不设** `DSH_PERMISSION_MODE`。
        //
        // 本来想把它钉成 workspace-write，把 agent 的写入限制在工作目录内
        // （默认 danger-full-access 意味着它能往全盘任何位置写，「生成图片直接扔桌面」就是这么来的）。
        // 实测做不到：macOS 27 上 `sandbox-exec` 已被系统禁用
        //   $ sandbox-exec -p '(version 1)(allow default)' /bin/echo ok
        //   sandbox-exec: sandbox_apply: Operation not permitted
        // dsh-sandbox-local 拿不到可用的 runner，于是任何非 full-access 模式都
        // 以 SANDBOX_UNAVAILABLE 失败——表现出来是启动即断：握手 -32603
        // `cannot create effect on inactive context`，0.6 秒退出。
        // 所以这条约束是 macOS 版本给的，不是配置能解决的：
        // 退而求其次，用提示词把产物位置钉在 cwd（见 ImageGen.cliHint 第 6 条），
        // 并用交付物卡片把绝对路径显式摊给用户看。
        return e
    }

    /// 生成覆盖层：只覆盖「默认模型」与「会话落盘根」两处。
    ///
    /// 为什么不复用仓库里那份 local-omlx.patch.yml：那份是给人手动跑探针用的，
    /// 模型名写死成 example；App 里模型名来自界面选择，必须每次按当前选择生成。
    static func writePatch(model: String, sessionsRoot: String, cwd: String,
                           disableThinking: Bool = false) throws -> String {
        let dir = NSHomeDirectory() + "/Library/Application Support/MindModel"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let path = dir + "/dsh.patch.yml"
        try patchYAML(model: model, sessionsRoot: sessionsRoot, cwd: cwd,
                      disableThinking: disableThinking)
            .write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// 本地端点要不要关掉 thinking。
    ///
    /// 本地模型（qwen / llama / mindchan 这些）不认 thinking 参数，Ollama 见到
    /// `reasoning_effort: high` 直接 400，而 dsh 收到 400 后静默转 idle。
    /// 所以本地一律关掉：要推理档位得等模型自己支持 thinking，
    /// 这里替它猜只会换来「点了开始没反应」。云端保持默认，不越权改用户设置。
    static func disableThinking(for endpoint: BackendEndpoint, model: String,
                               probe: (String, String) -> Set<String>? = { base, model in
                                   OllamaCapabilities.probe(base, model)
                               })
        -> Bool {
        guard endpoint.isLocal else { return false }
        // 只有 Ollama 有这个自省接口。oMLX 之类的 OpenAI 兼容端点探不到能力，
        // 保守关掉：不同实现对未知字段的处理差别太大，宁可少一段推理，
        // 也不要「启动就 400、界面毫无反应」。
        guard endpoint.kind == .ollamaNative else { return true }
        guard let caps = probe(endpoint.normalizedBase, model) else { return true }
        // 模型自己声明了 thinking 就别关。判据来自 `POST /api/show` 的 capabilities，
        // 不是「本地还是云端」：qwen4-35b / mindchan-30b 声明了 thinking，
        // qwen25-3b 没有——后者被塞 reasoning_effort 会直接 400。
        //
        // 「别关」不只是为了不报错，质量上也有对照（鹈鹕测试，同一提示、temperature 0.6、
        // 各跑一次）：开着 thinking 那份轮辐、车座、腿与踏板的接触关系都对；
        // 关掉后车座直接没画、鸟腿和车架粘成一片。单次样本，只作方向性证据。
        return !caps.contains("thinking")
    }

    /// 覆盖层正文。抽成纯函数是为了能单测：YAML 缩进错一格，
    /// dsh 会静默忽略整条 patch（config 不生效但不报错），排查起来极费劲。
    static func patchYAML(model: String, sessionsRoot: String, cwd: String,
                          skillsDir: String = ResearchSkills.linkDir(),
                          disableThinking: Bool = false) -> String {
        // 本地端点为什么要关 thinking：
        // 用户级设置里 `agent-default-model.reasoningEffort: high` 会被原样带进请求
        // （实测请求体 `reasoning_effort: "high"`）。本地模型大多不认这个参数，
        // Ollama 直接 400：`"qwen25-3b-q4km:latest" does not support thinking`。
        // dsh 收到 400 后**不报错**、直接转 idle —— 界面上就是「点了开始，什么都没发生」。
        //
        // 绕了一圈才找到能生效的开关：`agent-default-model` 的 config 里写 reasoningEffort
        // 是无效的（dsh README 写明它「belongs to the settings layer」，写进去被静默忽略，
        // 请求里照旧是 high）；把 settings 文档单独指一份也没能改变请求。
        // 真正管用的是 llm-deepseek 适配器自己的两个字段——它的源码里有一条约束：
        //   if (config.thinking === "disabled" && reasoningEffort !== "off") throw
        // 所以两个一起写：thinking 关掉，档位写 off。实测请求里就不再带 reasoning_effort。
        let think = disableThinking ? """

        # 本地模型不认 thinking 参数（Ollama 会 400），两个字段必须一起写：
        # 适配器里明确要求 thinking=disabled 时 reasoningEffort 只能是 off。
        - id: llm-deepseek
          config:
            thinking: disabled
            reasoningEffort: off
        """ : ""
        return """
        # 由 MindModel 生成的覆盖层。改动会在下一次启动智能体时被覆盖，不要手改。
        - id: agent-default-model
          config:
            provider: deepseek-official
            model: \(model)

        # sdk-minimal 的 dsh-session-persistence-jsonl 是 compression: none，
        # 而 web/desktop profile 往 ~/.dsh/sessions 写 *.jsonl.zstd。
        # 两个后端共用同一根目录会报
        #   `session artifact "...jsonl.zstd" uses .jsonl.zstd, but this backend
        #    is configured for compression "none"; use a separate root or select
        #    the matching compression mode`
        # 所以智能体会话单独一堆。
        - id: sessions
          config:
            root: \(sessionsRoot)

        # 沙箱收紧到「只能写工作目录」。
        # 默认是 danger-full-access + approval=never，意味着 agent 可以往全盘任何
        # 位置写——「让它生成图片，直接扔桌面」就是这么发生的。
        # approval 仍然保持 never，是有意的：SDK 通道**无法回话**（见 §3.4），
        # 设成 ask 会让需要批准的动作直接卡死。代价是越界写入被沙箱拒绝，
        # agent 会看到错误并换路径，而不是静默写到你没指定的地方。
        # approval 钉成 never：SDK 通道无法回话（见 §3.4），ask 会让动作卡死。
        - id: approval
          config:
            policy: never

        # 科研技能：把 ~/.mindmodel/skills（ResearchSkills 建的链接目录）加进扫描根。
        # dsh 默认只看 ~/.dsh/skills 与 <project>/.dsh/skills，那里没有我们的技能。
        - id: skill-filesystem
          config:
            customSkillDirs:
              - \(yamlScalar(skillsDir))

        # 技能目录在**每次请求之前**整份注入。默认每条简介上限 500 字，
        # 一百多条就是几万字，本地 32K 上下文会被吃掉一大块。压到 160 字：
        # 够看清「这技能是干什么的」，正文等模型真要用时再加载。
        - id: tool-skill
          config:
            catalogDescriptionMaxLength: 120\(think)
        """
    }

    /// YAML 标量兜底：路径里可能有空格、冒号、中文。
    /// 双引号包裹并转义反斜杠与双引号，避免 `workspaceRoot: /Users/a b/x` 这类值被截断。
    static func yamlScalar(_ v: String) -> String {
        let esc = v.replacingOccurrences(of: "\\", with: "\\\\")
                   .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(esc)\""
    }

    // MARK: 生命周期

    func start() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: loc.node)
        var args = [loc.binJS, "--profile", loc.profile]
        if !patchPath.isEmpty { args += ["--patch", patchPath] }
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.environment = env

        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        stdinFH = inPipe.fileHandleForWriting

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            guard !d.isEmpty else { return }
            self?.consume(d)
        }
        // stderr 里有推理流与诊断；只把看着像错误的行往界面递，避免刷屏
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            for line in s.split(separator: "\n") where line.count < 400 {
                let l = String(line)
                if l.lowercased().contains("error") || l.contains("失败") || l.contains("not found") {
                    self?.emit(.step(AgentStep(kind: .result, title: "dsh 诊断", detail: l)))
                }
            }
        }

        try p.run()
        proc = p
    }

    func stop() {
        lock.lock()
        let p = proc
        proc = nil
        lock.unlock()
        if let p, p.isRunning { p.terminate() }
        try? stdinFH?.close()
        stdinFH = nil
    }

    var isRunning: Bool { proc?.isRunning ?? false }

    // MARK: 发送

    private func write(_ obj: [String: Any]) {
        guard let fh = stdinFH,
              let d = try? JSONSerialization.data(withJSONObject: obj),
              var s = String(data: d, encoding: .utf8) else { return }
        s += "\n"
        try? fh.write(contentsOf: Data(s.utf8))
    }

    /// 发一个请求，等它的响应（按 id 配对）。回调在读循环线程上，不要直接碰 UI。
    private func request(_ method: String, _ params: [String: Any],
                         _ done: @escaping (String?, Int?, String?) -> Void) {
        lock.lock()
        let id = nextID
        nextID += 1
        pending[id] = done
        lock.unlock()
        write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }

    // MARK: 接收

    private func consume(_ d: Data) {
        lock.lock()
        buffer.append(d)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let head = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let s = String(data: head, encoding: .utf8) { lines.append(s) }
        }
        lock.unlock()

        for line in lines {
            switch DSHFrame.parse(line) {
            case let .response(id, result, code, msg):
                lock.lock()
                let cb = pending.removeValue(forKey: id)
                lock.unlock()
                cb?(result, code, msg)
            case let .notification(method):
                handleNotification(method, line)
            case .garbage:
                continue
            }
        }
    }

    private func handleNotification(_ method: String, _ raw: String) {
        guard let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let params = o["params"] as? [String: Any] else { return }

        switch method {
        case "session.event":
            guard let ev = params["event"] as? [String: Any] else { return }
            let sid = params["sessionId"] as? String ?? ""
            // 三路并出：计划状态、待办清单、可见步骤。前两者是「面板状态」，
            // 不该混进步骤流里——否则清单更新会在对话里刷出一堆行。
            if let p = DSHMapper.planActive(from: ev) { emit(.plan(p)) }
            if let t = DSHMapper.todos(from: ev) { emit(.todos(t)) }
            for step in DSHMapper.steps(from: ev, session: sid) { emit(.step(step)) }
        case "subagent.started":
            emit(.child(id: params["childSessionId"] as? String ?? "?", status: "started"))
        case "subagent.finished":
            emit(.child(id: params["childSessionId"] as? String ?? "?", status: "finished"))
        case "session.status":
            let st = params["status"] as? String ?? "?"
            emit(.status(st))
            if st == "idle" { finishOnce(ok: true, message: "智能体已空闲") }
        default:
            break
        }
    }

    // MARK: 对外的一次任务

    /// 跑一次任务。`onUpdate` 会在后台线程被调用，调用方自己跳主线程。
    func run(task: String, sessionId: String, onUpdate: @escaping (DSHUpdate) -> Void) {
        self.onUpdate = onUpdate

        // 握手
        request("initialize",
                ["cwd": cwd, "provider": "deepseek-official", "model": currentModel]) {
            result, code, msg in
            if let code, code != 0 {
                self.emit(.finished(ok: false, message: "握手失败（\(code)）：\(msg ?? "")"))
                return
            }
            var version = "unknown"
            if let r = result, let d = r.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let info = o["serverInfo"] as? [String: Any] {
                version = (info["version"] as? String) ?? "unknown"
            }
            self.emit(.ready(version: version))
            self.request("session/prompt",
                         ["sessionId": sessionId,
                          "contentBlocks": [["type": "text", "text": task]]]) {
                _, code, msg in
                if let code, code != 0 {
                    self.emit(.finished(ok: false, message: "提交任务失败（\(code)）：\(msg ?? "")"))
                }
            }
        }
    }

    /// initialize 里要报的模型名。由 AppState 在构造后写入。
    var currentModel = ""

    private var onUpdate: ((DSHUpdate) -> Void)?

    private func emit(_ u: DSHUpdate) {
        onUpdate?(u)
    }

    private func finishOnce(ok: Bool, message: String) {
        lock.lock()
        if finishedOnce { lock.unlock(); return }
        finishedOnce = true
        lock.unlock()
        emit(.finished(ok: ok, message: message))
    }
}
