import Foundation

// MARK: - 后端类型
//
// 澄清一个常见误判：oMLX 和 Ollama 都不是「更快的 MindModel」，
// 它们是**文本推理服务器**。MindModel 的核心能力是生图与改图，跑在
// stable-diffusion.cpp（sd-cli）上，两者都不提供扩散模型管线。
//
// 所以本文件解决的是一个范围明确的问题：**文本推理这条线怎么不绑死 Ollama**。
// 生图那条线保持自立，不在本文件范围内。

/// 文本推理的两种线协议。不是两套后端，是两套 HTTP 契约：
/// Ollama 有一套私有的 /api/*；oMLX / vLLM / LM Studio / llama.cpp server
/// 走 OpenAI 的 /v1/*。
enum BackendKind: String, Codable, CaseIterable, Identifiable {
    case ollamaNative
    case openAICompat

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ollamaNative: return "Ollama 原生"
        case .openAICompat:  return "OpenAI 兼容"
        }
    }

    var hint: String {
        switch self {
        case .ollamaNative:
            return "/api/chat、/api/generate。服务端直接回 eval_count / eval_duration，速度是量出来的，不是估的。"
        case .openAICompat:
            return "/v1/chat/completions。oMLX、vLLM、LM Studio、llama.cpp server 都吃这套；但服务端不回耗时，tok/s 只能按客户端墙钟算。"
        }
    }
}

// MARK: - 端点

struct BackendEndpoint: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var kind: BackendKind
    var baseURL: String
    var apiKey: String
    var note: String

    init(id: String, label: String, kind: BackendKind,
         baseURL: String, apiKey: String = "", note: String = "") {
        self.id = id
        self.label = label
        self.kind = kind
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.note = note
    }

    /// 归一化 base：用户手填时 /v1 这一层最常出事——少写拼出来是
    /// /chat/completions（404），多写是 /v1/v1/chat/completions（404）。
    /// 两种都归一化掉，别让用户去记哪家要不要带。
    var normalizedBase: String {
        var b = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        let hasV1 = b.hasSuffix("/v1")
        switch kind {
        case .openAICompat:
            if !hasV1 { b += "/v1" }
        case .ollamaNative:
            if hasV1 {
                b.removeLast(3)
                while b.hasSuffix("/") { b.removeLast() }
            }
        }
        return b
    }

    var port: Int? { URL(string: normalizedBase)?.port }

    func url(_ path: String) -> URL? { URL(string: normalizedBase + path) }

    var isLocal: Bool {
        let h = URL(string: normalizedBase)?.host ?? ""
        return h == "127.0.0.1" || h == "localhost" || h == "::1" || h.hasPrefix("192.168.")
    }
}

extension BackendEndpoint {
    static let ollama = BackendEndpoint(
        id: "ollama-local", label: "本机 Ollama", kind: .ollamaNative,
        baseURL: "http://127.0.0.1:11434", apiKey: "",
        note: "端口固定 11434；模型由 ollama pull / create 注册")

    static func omlx(port: Int = 8000, apiKey: String = "") -> BackendEndpoint {
        BackendEndpoint(
            id: "omlx-local", label: "本机 oMLX", kind: .openAICompat,
            baseURL: "http://127.0.0.1:\(port)", apiKey: apiKey,
            note: "oMLX 的 serve 是 OpenAI 兼容服务器；MLX 权重从 model_dir 发现")
    }
}

// MARK: - 端点发现
//
// 不假设端口。oMLX 默认写 8000，但 8000 上经常已经坐着别的服务
// （本机实测就是被一个 python 进程占着），照默认值写会连到别人身上。

enum BackendRegistry {
    /// 读 ~/.omlx/settings.json 拿真实端口与 api key。
    ///
    /// 注意两个坑，都是实测撞出来的：
    ///   1. oMLX 启动时会把 `--port` **写回** settings.json。所以这里读到的可能
    ///      正是它自己在听的端口。
    ///   2. 因此**绝不能**「端口被占就往后找」——那个端口被占，往往正是因为
    ///      oMLX 就跑在上面。早期版本这么干过，结果把自己跳过了，猜成 8101，
    ///      连到一个不存在的服务上，界面显示「连不上」但配置看着完全正常。
    ///      现在原样返回，让健康探测去说真话。
    ///
    /// `skip_api_key_verification` 在 oMLX 里可能写成字符串 "False"，
    /// 也可能是布尔 false，两种都要认。
    static func omlxFromSettings() -> BackendEndpoint? {
        let p = ("~/.omlx/settings.json" as NSString).expandingTildeInPath
        guard let d = FileManager.default.contents(atPath: p),
              let root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        else { return nil }
        return omlxEndpoint(fromRoot: root)
    }

    /// 纯函数版本：只吃解析好的 JSON，不碰文件系统。这样配置语义能被单测覆盖，
    /// 不必依赖这台机器上恰好有 ~/.omlx/settings.json。
    static func omlxEndpoint(fromRoot root: [String: Any]) -> BackendEndpoint? {
        let server = root["server"] as? [String: Any] ?? [:]
        let auth = root["auth"] as? [String: Any] ?? [:]
        // 连 server 段都没有，说明这不是一份 oMLX 配置
        guard root["server"] != nil else { return nil }

        let port = (server["port"] as? NSNumber)?.intValue ?? 8000
        let host = (server["host"] as? String) ?? "127.0.0.1"
        let key = auth["api_key"] as? String ?? ""
        let skip = truthy(auth["skip_api_key_verification"])
        return BackendEndpoint(
            id: "omlx-local", label: "本机 oMLX", kind: .openAICompat,
            baseURL: "http://\(host):\(port)",
            apiKey: skip ? "" : key,
            note: skip ? "settings.json 里已关闭 api key 校验" : "api key 取自 ~/.omlx/settings.json")
    }

    /// 从某个端口起找一个空闲的。只给「新增端点、且没有任何配置可参考」时用，
    /// 不能用来自动修正已有配置——见上面 omlxFromSettings 的注释。
    static func suggestFreePort(from start: Int = 8000, span: Int = 20) -> Int {
        for cand in stride(from: start, through: start + span, by: 1) where !isPortTaken(cand) {
            return cand
        }
        return start
    }

    /// 该端口上是否真的有人在听。用来区分「配置里写了」和「服务真起来了」。
    static func isPortTaken(_ port: Int) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        if s < 0 { return false }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return r == 0
    }

    /// JSON 里的布尔三种写法都见过：true / "true" / "True"
    static func truthy(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String {
            return ["true", "1", "yes"].contains(s.lowercased())
        }
        return false
    }

    /// 本机能自动发现的端点。Ollama 在 11434 有人在听才算数。
    static func discover() -> [BackendEndpoint] {
        var out: [BackendEndpoint] = []
        if isPortTaken(11434) { out.append(.ollama) }
        if let o = omlxFromSettings() { out.append(o) }
        return out
    }
}

// MARK: - 请求 / 响应模型

struct ChatTurn {
    var role: String
    var text: String
    /// base64（不含 data: 前缀）。Ollama 要吃裸 base64，OpenAI 要 data URL，
    /// 由各自 body 构造函数翻译。
    var images: [String]

    init(role: String, text: String, images: [String] = []) {
        self.role = role
        self.text = text
        self.images = images
    }
}

struct ChatOptions {
    var temperature: Double = 0.7
    var numPredict: Int? = nil
    var numCtx: Int = 4096
    /// 仅 Ollama 有意义：0 = 用完立刻卸载权重
    var keepAlive: Int? = nil
    var tools: [[String: Any]]? = nil
    /// 流式时向 OpenAI 兼容端点要用量块（stream_options.include_usage）。
    /// 这是唯一能拿到**服务端** tok/s 的途径——按分片数估算会被合批彻底带偏
    /// （实测 oMLX 用一个分片承载整段正文，估出来 10.9 tok/s，实际 149）。
    var wantUsage: Bool = true
}

/// 速度数据的来源。这个字段不是为了好看——它决定两条数据能不能直接比。
enum StatsSource: String, Codable {
    case serverTiming   // 服务端自报（Ollama）
    case clientTiming   // 客户端墙钟（OpenAI 兼容）

    var label: String {
        switch self {
        case .serverTiming: return "服务端计时"
        case .clientTiming: return "客户端墙钟"
        }
    }
}

struct ChatStats {
    var promptTokens: Int = 0
    var outputTokens: Int = 0
    var prefillTokPerSec: Double = 0
    var decodeTokPerSec: Double = 0
    /// 首个 token（含思考通道）的到达时间。-1 = 未知
    var firstTokenSeconds: Double = -1
    /// 首个**正文** token 的到达时间。思考型模型会显著晚于 firstTokenSeconds，
    /// 两者之差就是「它在想，不是它卡了」的证据。
    var firstContentSeconds: Double = -1
    var source: StatsSource = .clientTiming
    var wallSeconds: Double = 0
    /// 本次输出里有多少字符走了思考通道
    var thinkingChars: Int = 0
}

struct BackendToolCall {
    var name: String
    /// 与 Agent 层的 ToolCall 保持同一形状（[String: String]），
    /// 免得在每个后端解析处都做一次类型转换。
    var arguments: [String: String]
}

struct ChatReply {
    var text: String
    var toolCalls: [BackendToolCall]
    var stats: ChatStats
}

struct BackendModelInfo: Identifiable, Equatable {
    var id: String
    var sizeGB: Double
    var detail: String
    /// 能不能对话。oMLX 的 /v1/models 会把 TTS、VAD、embedding 一起列出来，
    /// 不筛掉的话它们会出现在对话页的模型下拉里，一选就报错。
    var chatCapable: Bool = true
}

enum BackendError: LocalizedError {
    case badURL(String)
    case http(Int, String)
    case decode(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let s):   return "地址无效：\(s)"
        case .http(let c, let d):
            let hint = c == 401 ? "（api key 不对）"
                : c == 404 ? "（路径不对，检查要不要带 /v1）" : ""
            return "HTTP \(c)\(hint) \(d.prefix(300))"
        case .decode(let s):   return "返回无法解析：\(s.prefix(200))"
        }
    }
}

// MARK: - 流式事件

enum StreamEvent {
    case delta(String)
    /// 思考通道增量。界面应该把它显示成「正在思考」而不是丢掉——
    /// 否则思考型模型在吞 token 的这段时间里看起来完全没反应。
    case thinking(String)
    case finish(ChatStats)
}

// MARK: - 流式拼装器
//
// 纯解析，不碰网络。这是唯一能被单元测试覆盖的部分，所以把
// 「协议差异」全部压在这里，而不是散在 URLSession 回调里。

final class StreamAssembler {
    let kind: BackendKind
    private(set) var text = ""
    /// 思考通道的内容。思考型模型（qwen4-35b / mindchan 系列 / DeepSeek-R 系）
    /// 会先吐一大段 thinking、content 一直是空串。不单独收起来的话，界面表现为
    /// 「点了没反应」或「模型不回话」，而实际上它在正常工作。
    private(set) var thinking = ""
    private(set) var toolCalls: [BackendToolCall] = []
    private(set) var stats = ChatStats()
    private(set) var deltaCount = 0
    /// 含思考在内的活动片数。用它算 ttft，而不是只算正文——
    /// 否则思考型模型的 ttft 会被算成「整段思考的时长」。
    private(set) var activityCount = 0

    private var startedAt = Date()
    private var firstActivityAt: Date?
    private var firstContentAt: Date?
    private var lastActivityAt: Date?
    private var usage: [String: Any] = [:]
    private var ollamaEval: (count: Int, durationNs: Double, pCount: Int, pDurationNs: Double)?
    private var sawDone = false

    init(kind: BackendKind, startedAt: Date = Date()) {
        self.kind = kind
        self.startedAt = startedAt
    }

    var isDone: Bool { sawDone }
    var hasThinking: Bool { !thinking.isEmpty }

    /// 吃一行（SSE 的 `data: ...`、Ollama 的裸 JSON、或空行）。
    /// 返回本行带来的新**正文**片段；只有思考增量时返回 nil（但内部会计入活动）。
    @discardableResult
    func feed(_ rawLine: String, now: Date = Date()) -> String? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }

        if kind == .openAICompat {
            // SSE：只有 data: 行有内容；event:/id:/retry: 全部忽略
            guard line.hasPrefix("data:") else { return nil }
            line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if line == "[DONE]" {
                sawDone = true
                return nil
            }
        }

        guard let d = line.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        else { return nil }

        switch kind {
        case .ollamaNative:
            if let m = o["message"] as? [String: Any] {
                collectToolCalls(m["tool_calls"])
                if let th = m["thinking"] as? String, !th.isEmpty {
                    thinking += th
                    touch(now)
                }
                if let piece = m["content"] as? String, !piece.isEmpty {
                    return append(piece, now: now)
                }
            }
            if o["done"] as? Bool == true {
                sawDone = true
                ollamaEval = (
                    (o["eval_count"] as? NSNumber)?.intValue ?? 0,
                    (o["eval_duration"] as? NSNumber)?.doubleValue ?? 0,
                    (o["prompt_eval_count"] as? NSNumber)?.intValue ?? 0,
                    (o["prompt_eval_duration"] as? NSNumber)?.doubleValue ?? 0
                )
            }
        case .openAICompat:
            if let u = o["usage"] as? [String: Any] { usage = u }
            guard let choices = o["choices"] as? [[String: Any]], let c0 = choices.first else {
                return nil
            }
            if let delta = c0["delta"] as? [String: Any] {
                collectToolCalls(delta["tool_calls"])
                // vLLM / DeepSeek 风格用 reasoning_content；也有实现叫 reasoning
                for k in ["reasoning_content", "reasoning"] {
                    if let th = delta[k] as? String, !th.isEmpty {
                        thinking += th
                        touch(now)
                    }
                }
                if let piece = delta["content"] as? String, !piece.isEmpty {
                    return append(piece, now: now)
                }
            }
            if let fr = c0["finish_reason"] as? String, !fr.isEmpty {
                sawDone = true
            }
        }
        return nil
    }

    private func touch(_ now: Date) {
        activityCount += 1
        if firstActivityAt == nil { firstActivityAt = now }
        lastActivityAt = now
    }

    private func append(_ piece: String, now: Date) -> String {
        text += piece
        deltaCount += 1
        if firstContentAt == nil { firstContentAt = now }
        touch(now)
        return piece
    }

    private func collectToolCalls(_ any: Any?) {
        guard let list = any as? [[String: Any]] else { return }
        for c in list {
            guard let f = c["function"] as? [String: Any],
                  let name = f["name"] as? String else { continue }
            var args: [String: String] = [:]
            // arguments 可能是对象，也可能是 JSON 字符串，两种都接
            if let a = f["arguments"] as? [String: Any] {
                for (k, v) in a { args[k] = String(describing: v) }
            } else if let s = f["arguments"] as? String,
                      let d = s.data(using: .utf8),
                      let a = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                for (k, v) in a { args[k] = String(describing: v) }
            }
            toolCalls.append(BackendToolCall(name: name, arguments: args))
        }
    }

    /// 流结束，结算统计。
    /// Ollama 用服务端 eval_count/eval_duration（精确）；
    /// OpenAI 兼容没有这个，只能按客户端墙钟 + 分片数估，source 标成 clientTiming。
    func settle(now: Date = Date()) -> ChatStats {
        var s = ChatStats()
        s.wallSeconds = now.timeIntervalSince(startedAt)
        s.thinkingChars = thinking.count
        // ttft 用「首个活动」（含思考）而不是「首个正文字」。思考型模型前几秒
        // 全在 thinking 通道，按正文算会把 ttft 记成几十秒，看着像卡死。
        if let f = firstActivityAt { s.firstTokenSeconds = f.timeIntervalSince(startedAt) }
        if let f = firstContentAt { s.firstContentSeconds = f.timeIntervalSince(startedAt) }

        if kind == .ollamaNative, let e = ollamaEval, e.count > 0 {
            s.outputTokens = e.count
            s.promptTokens = e.pCount
            s.decodeTokPerSec = e.durationNs > 0 ? Double(e.count) / (e.durationNs / 1e9) : 0
            s.prefillTokPerSec = e.pDurationNs > 0 ? Double(e.pCount) / (e.pDurationNs / 1e9) : 0
            s.source = .serverTiming
        } else {
            s.outputTokens = (usage["completion_tokens"] as? NSNumber)?.intValue ?? activityCount
            s.promptTokens = (usage["prompt_tokens"] as? NSNumber)?.intValue ?? 0
            // oMLX / vLLM 的 usage 块会带上服务端计时，字段名不完全统一，
            // 能读到就用服务端的——那才是和 Ollama 同口径的数。
            let serverTps = (usage["generation_tokens_per_second"] as? NSNumber)?.doubleValue
                ?? (usage["output_tokens_per_second"] as? NSNumber)?.doubleValue ?? 0
            let serverPrefill = (usage["prompt_tokens_per_second"] as? NSNumber)?.doubleValue ?? 0
            let serverTtft = (usage["time_to_first_token"] as? NSNumber)?.doubleValue ?? -1
            if serverTps > 0 {
                s.decodeTokPerSec = serverTps
                s.prefillTokPerSec = serverPrefill
                if serverTtft >= 0 { s.firstTokenSeconds = serverTtft }
                s.source = .serverTiming
            } else {
                s.source = (usage["completion_tokens"] as? NSNumber) != nil ? .serverTiming : .clientTiming
                // 退路：按分片估。合批的服务端会让这个数严重偏低，
                // 所以只在拿不到服务端计时时使用，并且口径标成客户端墙钟。
                if let a = firstActivityAt, let b = lastActivityAt, activityCount > 1 {
                    let span = b.timeIntervalSince(a)
                    s.decodeTokPerSec = span > 0 ? Double(activityCount - 1) / span : 0
                }
            }
        }
        stats = s
        return s
    }
}

// MARK: - 后端

struct LLMBackend {
    let endpoint: BackendEndpoint

    init(_ e: BackendEndpoint) { self.endpoint = e }

    var kind: BackendKind { endpoint.kind }

    // MARK: URL

    var chatURL: URL? {
        endpoint.url(kind == .ollamaNative ? "/api/chat" : "/chat/completions")
    }

    /// 裸补全。Ollama 走 /api/generate，OpenAI 兼容没有对应端点，用单条 user
    /// 消息的 chat 代替。
    /// 为什么必须留着这条：注册后试跑、实测、长上下文测试原本都用 /api/generate，
    /// 对**基础模型**（没有对话模板的 completion 模型）走 /api/chat 会得到空回复，
    /// 会被误判成「这个模型不能用」。
    var generateURL: URL? {
        endpoint.url(kind == .ollamaNative ? "/api/generate" : "/chat/completions")
    }

    var modelsURL: URL? {
        endpoint.url(kind == .ollamaNative ? "/api/tags" : "/models")
    }

    var versionURL: URL? {
        endpoint.url(kind == .ollamaNative ? "/api/version" : "/models")
    }

    // MARK: 请求构造（纯函数，可单测）

    func request(url: URL, body: [String: Any], timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !endpoint.apiKey.isEmpty {
            r.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        r.timeoutInterval = timeout
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return r
    }

    static func ollamaBody(model: String, turns: [ChatTurn],
                           o: ChatOptions, stream: Bool) -> [String: Any] {
        var opts: [String: Any] = ["num_ctx": o.numCtx, "temperature": o.temperature]
        if let n = o.numPredict { opts["num_predict"] = n }
        let msgs: [[String: Any]] = turns.map { t in
            var m: [String: Any] = ["role": t.role, "content": t.text]
            // Ollama 视觉：images 是裸 base64 数组，挂在消息上
            if !t.images.isEmpty { m["images"] = t.images }
            return m
        }
        var b: [String: Any] = ["model": model, "messages": msgs,
                                "stream": stream, "options": opts]
        if let t = o.tools { b["tools"] = t }
        if let ka = o.keepAlive { b["keep_alive"] = ka }
        return b
    }

    static func openAIBody(model: String, turns: [ChatTurn],
                           o: ChatOptions, stream: Bool) -> [String: Any] {
        let msgs: [[String: Any]] = turns.map { t in
            if t.images.isEmpty {
                return ["role": t.role, "content": t.text]
            }
            // OpenAI 视觉：content 变成数组，图片是 data URL
            var parts: [[String: Any]] = [["type": "text", "text": t.text]]
            for b64 in t.images {
                parts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:image/png;base64,\(b64)"],
                ])
            }
            return ["role": t.role, "content": parts]
        }
        var b: [String: Any] = [
            "model": model, "messages": msgs,
            "stream": stream, "temperature": o.temperature,
        ]
        if let n = o.numPredict { b["max_tokens"] = n }
        if let t = o.tools { b["tools"] = t }
        if stream && o.wantUsage {
            // OpenAI 规范：流式默认不返回 usage，要显式要。
            // 这是拿到服务端计时（含 tok/s）的唯一途径。
            b["stream_options"] = ["include_usage": true]
        }
        return b
    }

    func body(model: String, turns: [ChatTurn], o: ChatOptions, stream: Bool) -> [String: Any] {
        switch kind {
        case .ollamaNative: return Self.ollamaBody(model: model, turns: turns, o: o, stream: stream)
        case .openAICompat: return Self.openAIBody(model: model, turns: turns, o: o, stream: stream)
        }
    }

    static func ollamaGenerateBody(model: String, prompt: String,
                                   o: ChatOptions, stream: Bool) -> [String: Any] {
        var opts: [String: Any] = ["num_ctx": o.numCtx, "temperature": o.temperature]
        if let n = o.numPredict { opts["num_predict"] = n }
        var b: [String: Any] = ["model": model, "prompt": prompt,
                                "stream": stream, "options": opts]
        if let ka = o.keepAlive { b["keep_alive"] = ka }
        return b
    }

    /// 裸补全请求体。OpenAI 兼容端点退化成「一条 user 消息」的 chat 请求。
    func completeBody(model: String, prompt: String, o: ChatOptions, stream: Bool) -> [String: Any] {
        switch kind {
        case .ollamaNative:
            return Self.ollamaGenerateBody(model: model, prompt: prompt, o: o, stream: stream)
        case .openAICompat:
            return Self.openAIBody(model: model, turns: [ChatTurn(role: "user", text: prompt)],
                                   o: o, stream: stream)
        }
    }

    // MARK: 非流式响应解析（纯函数）

    static func parseReply(kind: BackendKind, data: Data) throws -> ChatReply {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw BackendError.decode(String(data: data, encoding: .utf8) ?? "<binary>")
        }
        var s = ChatStats()

        switch kind {
        case .ollamaNative:
            let msg = o["message"] as? [String: Any] ?? [:]
            // /api/chat 给 message.content；/api/generate 把结果放在顶层 response
            let text = (msg["content"] as? String) ?? (o["response"] as? String) ?? ""
            var calls: [BackendToolCall] = []
            for c in (msg["tool_calls"] as? [[String: Any]] ?? []) {
                guard let f = c["function"] as? [String: Any],
                      let name = f["name"] as? String else { continue }
                var args: [String: String] = [:]
                if let a = f["arguments"] as? [String: Any] {
                    for (k, v) in a { args[k] = String(describing: v) }
                } else if let str = f["arguments"] as? String,
                          let d = str.data(using: .utf8),
                          let a = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    for (k, v) in a { args[k] = String(describing: v) }
                }
                calls.append(BackendToolCall(name: name, arguments: args))
            }
            let ec = (o["eval_count"] as? NSNumber)?.doubleValue ?? 0
            let ed = (o["eval_duration"] as? NSNumber)?.doubleValue ?? 0
            let pc = (o["prompt_eval_count"] as? NSNumber)?.doubleValue ?? 0
            let pd = (o["prompt_eval_duration"] as? NSNumber)?.doubleValue ?? 0
            s.outputTokens = Int(ec)
            s.promptTokens = Int(pc)
            s.decodeTokPerSec = (ec > 0 && ed > 0) ? ec / (ed / 1e9) : 0
            s.prefillTokPerSec = (pc > 0 && pd > 0) ? pc / (pd / 1e9) : 0
            s.source = .serverTiming
            return ChatReply(text: text, toolCalls: calls, stats: s)

        case .openAICompat:
            let choices = o["choices"] as? [[String: Any]] ?? []
            let msg = (choices.first?["message"] as? [String: Any]) ?? [:]
            var text = msg["content"] as? String ?? ""
            if text.isEmpty, let arr = msg["content"] as? [[String: Any]] {
                text = arr.compactMap { $0["text"] as? String }.joined()
            }
            var calls: [BackendToolCall] = []
            for c in (msg["tool_calls"] as? [[String: Any]] ?? []) {
                guard let f = c["function"] as? [String: Any],
                      let name = f["name"] as? String else { continue }
                var args: [String: String] = [:]
                if let str = f["arguments"] as? String,
                   let d = str.data(using: .utf8),
                   let a = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    for (k, v) in a { args[k] = String(describing: v) }
                } else if let a = f["arguments"] as? [String: Any] {
                    for (k, v) in a { args[k] = String(describing: v) }
                }
                calls.append(BackendToolCall(name: name, arguments: args))
            }
            if let u = o["usage"] as? [String: Any] {
                s.outputTokens = (u["completion_tokens"] as? NSNumber)?.intValue ?? 0
                s.promptTokens = (u["prompt_tokens"] as? NSNumber)?.intValue ?? 0
                s.source = .serverTiming
            }
            return ChatReply(text: text, toolCalls: calls, stats: s)
        }
    }

    /// 原始消息体：智能体环用。消息里含 assistant(tool_calls) 与 role=tool 的结果，
    /// 用 ChatTurn 表达不了（ChatTurn 没有 tool 语义）。
    func rawChatBody(model: String, messages: [[String: Any]],
                     o: ChatOptions, stream: Bool) -> [String: Any] {
        switch kind {
        case .ollamaNative:
            var opts: [String: Any] = ["num_ctx": o.numCtx, "temperature": o.temperature]
            if let n = o.numPredict { opts["num_predict"] = n }
            var b: [String: Any] = ["model": model, "messages": messages,
                                    "stream": stream, "options": opts]
            if let t = o.tools { b["tools"] = t }
            if let ka = o.keepAlive { b["keep_alive"] = ka }
            return b
        case .openAICompat:
            var b: [String: Any] = ["model": model, "messages": messages,
                                    "stream": stream, "temperature": o.temperature]
            if let n = o.numPredict { b["max_tokens"] = n }
            if let t = o.tools { b["tools"] = t }
            return b
        }
    }

    /// 把 Ollama 方言的消息历史翻成 OpenAI 方言。
    ///
    /// 差异在两处，缺一处工具环就断：
    ///   1. assistant 的 tool_calls 在 OpenAI 里必须带 id 和 type:"function"，
    ///      arguments 必须是 JSON **字符串**（Ollama 允许对象）。
    ///   2. role=tool 的结果必须用 tool_call_id 指回具体那次调用；
    ///      Ollama 只用 name 配对。没有 id 配对，第二轮请求会被服务端 400。
    ///
    /// id 是本地合成的（call_0, call_1…）。只要同一次会话内保持一致即可，
    /// 它只用于配对，不参与推理。
    static func openAIMessages(fromOllama msgs: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var pendingIDs: [String] = []
        var counter = 0
        for m in msgs {
            let role = m["role"] as? String ?? "user"
            switch role {
            case "tool":
                var one: [String: Any] = [
                    "role": "tool",
                    "content": m["content"] as? String ?? "",
                ]
                one["tool_call_id"] = pendingIDs.first ?? "call_missing"
                if !pendingIDs.isEmpty { pendingIDs.removeFirst() }
                out.append(one)
            case "assistant":
                var one: [String: Any] = ["role": "assistant",
                                          "content": m["content"] as? String ?? ""]
                if let tc = m["tool_calls"] as? [[String: Any]], !tc.isEmpty {
                    var conv: [[String: Any]] = []
                    pendingIDs = []
                    for c in tc {
                        let f = c["function"] as? [String: Any] ?? [:]
                        let name = f["name"] as? String ?? ""
                        var argsStr = "{}"
                        if let s = f["arguments"] as? String {
                            argsStr = s
                        } else if let a = f["arguments"] as? [String: Any],
                                  let d = try? JSONSerialization.data(withJSONObject: a),
                                  let s = String(data: d, encoding: .utf8) {
                            argsStr = s
                        }
                        let id = "call_\(counter)"
                        counter += 1
                        pendingIDs.append(id)
                        conv.append(["id": id, "type": "function",
                                     "function": ["name": name, "arguments": argsStr]])
                    }
                    one["tool_calls"] = conv
                }
                out.append(one)
            default:
                out.append(m)
            }
        }
        return out
    }

    /// 非流式、原始消息（带工具）。智能体环用。
    func rawChat(model: String, messages: [[String: Any]], o: ChatOptions,
                 timeout: TimeInterval = 600) async throws -> ChatReply {
        guard let url = chatURL else { throw BackendError.badURL(endpoint.baseURL) }
        let req = request(url: url,
                          body: rawChatBody(model: model, messages: messages, o: o, stream: false),
                          timeout: timeout)
        let t0 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            throw BackendError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        var r = try Self.parseReply(kind: kind, data: data)
        r.stats.wallSeconds = Date().timeIntervalSince(t0)
        return r
    }

    // MARK: 网络

    /// 非流式一次调用。agentCall 用它（要完整 tool_calls）。
    func chat(model: String, turns: [ChatTurn], o: ChatOptions,
              timeout: TimeInterval = 600) async throws -> ChatReply {
        guard let url = chatURL else { throw BackendError.badURL(endpoint.baseURL) }
        var opts = o
        // 非流式不需要 numPredict 之外的流控
        if opts.numPredict == nil { opts.numPredict = 512 }
        let req = request(url: url, body: body(model: model, turns: turns, o: opts, stream: false),
                          timeout: timeout)
        let t0 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            throw BackendError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        var r = try Self.parseReply(kind: kind, data: data)
        r.stats.wallSeconds = Date().timeIntervalSince(t0)
        if r.stats.source == .clientTiming, r.stats.wallSeconds > 0 {
            r.stats.decodeTokPerSec = Double(r.stats.outputTokens) / r.stats.wallSeconds
        }
        return r
    }

    /// 裸补全一次调用。注册后试跑、实测、长上下文测试用它。    ///
    /// 注意 keepAlive：Ollama 传 0 表示用完立刻卸载权重（试跑时避免 60 GB
    /// 权重一直压在内存里）；OpenAI 兼容端点没有这个概念，会被自然丢掉。
    func complete(model: String, prompt: String, o: ChatOptions,
                  timeout: TimeInterval = 600) async throws -> ChatReply {
        guard let url = generateURL else { throw BackendError.badURL(endpoint.baseURL) }
        let req = request(url: url,
                          body: completeBody(model: model, prompt: prompt, o: o, stream: false),
                          timeout: timeout)
        let t0 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            throw BackendError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        var r = try Self.parseReply(kind: kind, data: data)
        r.stats.wallSeconds = Date().timeIntervalSince(t0)
        if r.stats.source == .clientTiming, r.stats.wallSeconds > 0, r.stats.outputTokens == 0 {
            // OpenAI 兼容端点偶尔不回 usage，退化用墙钟估
            r.stats.outputTokens = max(1, r.text.count / 2)
            r.stats.decodeTokPerSec = Double(r.stats.outputTokens) / r.stats.wallSeconds
        }
        return r
    }

    /// 流式。对话页用它。
    func streamChat(model: String, turns: [ChatTurn], o: ChatOptions,
                    timeout: TimeInterval = 600) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { cont in
            guard let url = chatURL else {
                cont.finish(throwing: BackendError.badURL(endpoint.baseURL))
                return
            }
            let asm = StreamAssembler(kind: kind)

            func pump(allowUsage: Bool) async throws {
                var opts = o
                opts.wantUsage = allowUsage
                let req = request(url: url,
                                  body: body(model: model, turns: turns, o: opts, stream: true),
                                  timeout: timeout)
                let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                if code != 200 {
                    var detail = ""
                    for try await l in bytes.lines { detail += l }
                    throw BackendError.http(code, detail)
                }
                var yieldedThinking = 0
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if let piece = asm.feed(line) {
                        cont.yield(.delta(piece))
                    }
                    if asm.thinking.count > yieldedThinking {
                        let fresh = String(asm.thinking.dropFirst(yieldedThinking))
                        yieldedThinking = asm.thinking.count
                        cont.yield(.thinking(fresh))
                    }
                }
            }

            let task = Task {
                do {
                    do {
                        try await pump(allowUsage: o.wantUsage)
                    } catch BackendError.http(let code, let detail)
                        where code == 400 && detail.lowercased().contains("stream_options") {
                        // 该服务端不认 stream_options。去掉再试一次——
                        // 拿不到服务端计时只是精度降级，不该让整个请求失败。
                        try await pump(allowUsage: false)
                    }
                    cont.yield(.finish(asm.settle()))
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// 模型清单。Ollama 走 /api/tags；OpenAI 兼容走 /models。
    func listModels(timeout: TimeInterval = 8) async throws -> [BackendModelInfo] {
        guard let url = modelsURL else { throw BackendError.badURL(endpoint.baseURL) }
        var r = URLRequest(url: url)
        r.timeoutInterval = timeout
        if !endpoint.apiKey.isEmpty {
            r.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else {
            throw BackendError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw BackendError.decode("models")
        }

        switch kind {
        case .ollamaNative:
            let list = o["models"] as? [[String: Any]] ?? []
            return list.compactMap { m in
                guard let n = m["name"] as? String else { return nil }
                let size = (m["size"] as? NSNumber)?.doubleValue ?? 0
                let det = m["details"] as? [String: Any] ?? [:]
                let p = det["parameter_size"] as? String ?? ""
                let q = det["quantization_level"] as? String ?? ""
                return BackendModelInfo(id: n, sizeGB: size / 1e9,
                                        detail: [p, q].filter { !$0.isEmpty }.joined(separator: " "))
            }
        case .openAICompat:
            let list = o["data"] as? [[String: Any]] ?? []
            return list.compactMap { m in
                guard let n = m["id"] as? String else { return nil }
                // oMLX 会额外给 model_type / max_model_len；没有就按名字猜
                let t = (m["model_type"] as? String) ?? ""
                let ctx = (m["max_model_len"] as? NSNumber)?.intValue ?? 0
                var detail = t.isEmpty ? "OpenAI 兼容" : t
                if ctx > 0 { detail += " · \(ctx / 1024)K" }
                let lower = n.lowercased()
                let nonChat = t == "audio_tts" || t == "audio_asr" || t == "embedding"
                    || lower.contains("tts") || lower.contains("vad")
                    || lower.contains("whisper") || lower.contains("embedding")
                return BackendModelInfo(id: n, sizeGB: 0, detail: detail, chatCapable: !nonChat)
            }
        }
    }

    /// 健康探测：连不上 / 401 / 路径错，三种要能区分开。
    func health() async -> (ok: Bool, detail: String) {
        guard endpoint.url("/") != nil else { return (false, "地址无效") }
        // 直接打模型清单：它同时验证了地址、鉴权、协议三件事
        do {
            let ms = try await listModels()
            return (true, "\(ms.count) 个模型 · \(kind.label)")
        } catch let e as BackendError {
            return (false, e.errorDescription ?? "失败")
        } catch {
            return (false, "连不上：\(error.localizedDescription)")
        }
    }
}
