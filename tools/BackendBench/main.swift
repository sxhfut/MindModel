import Foundation

// 跨后端文本推理基准。复用 Sources/Backends.swift —— 和 MindModel 走同一条
// 请求构造与解析路径，所以这里量到的数就是应用里的数，不是另写一份 demo 量出来的。
//
// 用法：
//   ./build/tools/backendbench \
//     --spec "ollama|http://127.0.0.1:11434|qwen4-35b-a3b-uncensored-q8_0:latest" \
//     --spec "openai|http://127.0.0.1:8099|mlx-community/Qwen2.5-3B-Instruct-4bit|sk-omlx-xxx" \
//     --tokens 128 --runs 3
//
// 判读纪律（与生图那套细节指数同源）：
//   1. 同一提示词、同 max_tokens、同一台机器，否则不比。
//   2. 首次运行要丢弃：Metal kernel 编译 / 权重首次上页都发生在第一跑。
//   3. 两个后端的 tok/s 来源不同（服务端计时 vs 客户端墙钟），报告里必须标出来，
//      不能把两种口径的数直接当同一个量比。

// MARK: - 参数

var specs: [(label: String, backend: LLMBackend, model: String)] = []
var maxTokens = 128
var runs = 3
var prompt = "用三句话解释什么是情感计算。"
var warmup = 1

func argValue(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name),
          i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}

func argValues(_ name: String) -> [String] {
    var out: [String] = []
    let a = CommandLine.arguments
    for (i, x) in a.enumerated() where x == name && i + 1 < a.count {
        out.append(a[i + 1])
    }
    return out
}

if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
    print("""
    backendbench —— 跨后端文本推理基准

      --spec "kind|base|model[|apikey]"   kind = ollama | openai（可重复）
      --tokens N                          生成上限，默认 128
      --runs N                            测量轮数，默认 3（取中位数）
      --warmup N                          预热轮数，默认 1（结果丢弃）
      --prompt "..."                      提示词
      --list                              只探测各后端可用模型
    """)
    exit(0)
}

if let t = argValue("--tokens"), let v = Int(t) { maxTokens = v }
if let r = argValue("--runs"), let v = Int(r) { runs = max(1, v) }
if let w = argValue("--warmup"), let v = Int(w) { warmup = max(0, v) }
if let p = argValue("--prompt") { prompt = p }

for s in argValues("--spec") {
    let f = s.components(separatedBy: "|")
    guard f.count >= 3 else {
        print("spec 格式错：\(s)")
        exit(2)
    }
    let kind: BackendKind = f[0] == "ollama" ? .ollamaNative : .openAICompat
    let ep = BackendEndpoint(id: "cli-\(specs.count)", label: f[0], kind: kind,
                             baseURL: f[1], apiKey: f.count > 3 ? f[3] : "")
    let be = LLMBackend(ep)
    specs.append((label: "\(f[0])·\(URL(string: f[1])?.port.map(String.init) ?? f[1])",
                  backend: be, model: f[2]))
}

guard !specs.isEmpty else {
    print("没有 --spec，无法运行。试 --help")
    exit(2)
}

// MARK: - 探测

func probe() async {
    for s in specs {
        print("\n[\(s.label)] \(s.backend.endpoint.normalizedBase)")
        let h = await s.backend.health()
        print("  健康：\(h.ok ? "✓" : "✗") \(h.detail)")
        if h.ok, let ms = try? await s.backend.listModels() {
            for m in ms.prefix(12) {
                let mark = m.id == s.model ? " ←目标" : ""
                let size = m.sizeGB > 0 ? String(format: "%.1f GB", m.sizeGB) : ""
                print("    · \(m.id)  \(size) \(m.detail)\(mark)")
            }
            if ms.count > 12 { print("    … 共 \(ms.count) 个") }
        }
    }
}

if CommandLine.arguments.contains("--list") {
    await probe()
    exit(0)
}

// MARK: - 单轮测量

struct Measurement {
    var ttft: Double
    var firstContent: Double
    var decodeTps: Double
    var outTokens: Int
    var wall: Double
    var source: StatsSource
    var text: String
    var thinkingChars: Int
}

func measureOnce(_ s: (label: String, backend: LLMBackend, model: String)) async throws -> Measurement {
    let turns = [ChatTurn(role: "user", text: prompt)]
    let o = ChatOptions(temperature: 0, numPredict: maxTokens, numCtx: 4096)
    var out = ""
    var stats = ChatStats()
    for try await ev in s.backend.streamChat(model: s.model, turns: turns, o: o, timeout: 900) {
        switch ev {
        case .delta(let d): out += d
        case .thinking: break        // 思考通道只计数，不进正文
        case .finish(let st): stats = st
        }
    }
    return Measurement(ttft: stats.firstTokenSeconds, firstContent: stats.firstContentSeconds,
                       decodeTps: stats.decodeTokPerSec, outTokens: stats.outputTokens,
                       wall: stats.wallSeconds, source: stats.source, text: out,
                       thinkingChars: stats.thinkingChars)
}

// MARK: - 主流程

print("提示词：\(prompt)")
print("上限 \(maxTokens) tokens · 预热 \(warmup) 轮 · 测量 \(runs) 轮（取中位数）")

struct Result {
    var label: String
    var model: String
    var ttft: Double
    var firstContent: Double
    var tps: Double
    var tokens: Int
    var wall: Double
    var source: StatsSource
    var sample: String
    var thinkingChars: Int
}

var results: [Result] = []

for s in specs {
    print("\n========== \(s.label) · \(s.model) ==========")

    // 预热：首跑含 Metal kernel 编译与权重上页，必须丢弃，
    // 否则会把「第一次慢」当成「一直慢」。
    for i in 0..<warmup {
        do {
            let m = try await measureOnce(s)
            print(String(format: "  预热 %d：首字 %.2fs · 首正文 %.2fs · %.1f tok/s · %d tokens · 墙钟 %.1fs",
                         i + 1, m.ttft, m.firstContent, m.decodeTps, m.outTokens, m.wall))
        } catch {
            print("  预热失败：\(error.localizedDescription)")
            if let be = error as? BackendError { print("  \(be.errorDescription ?? "")") }
        }
    }

    var got: [Measurement] = []
    for i in 0..<runs {
        do {
            let m = try await measureOnce(s)
            got.append(m)
            print(String(format: "  第 %d 轮：首字 %.2fs · 首正文 %.2fs · %.1f tok/s · %d tokens · 墙钟 %.1fs [%@]",
                         i + 1, m.ttft, m.firstContent, m.decodeTps, m.outTokens,
                         m.wall, m.source.label))
        } catch {
            print("  第 \(i + 1) 轮失败：\(error.localizedDescription)")
        }
    }
    guard !got.isEmpty else {
        print("  全部失败，跳过")
        continue
    }
    // 中位数而不是均值：偶发一次内存压力不该拉偏结论
    let tps = got.map(\.decodeTps).sorted()
    let ttft = got.map(\.ttft).filter { $0 >= 0 }.sorted()
    let med = { (a: [Double]) -> Double in
        a.isEmpty ? -1 : (a.count % 2 == 1 ? a[a.count / 2]
                                           : (a[a.count / 2 - 1] + a[a.count / 2]) / 2)
    }
    let best = got.max { $0.outTokens < $1.outTokens } ?? got[0]
    results.append(Result(label: s.label, model: s.model,
                          ttft: med(ttft), firstContent: best.firstContent,
                          tps: med(tps),
                          tokens: best.outTokens, wall: best.wall,
                          source: best.source, sample: best.text,
                          thinkingChars: best.thinkingChars))
    print(String(format: "  → 中位：首字 %.2fs · %.1f tok/s [%@]%@",
                 med(ttft), med(tps), best.source.label,
                 best.thinkingChars > 0 ? "  ⚠ 本次输出有 \(best.thinkingChars) 字走思考通道" : ""))
}

// MARK: - 汇总
//
// 不用 %-28@ 这类带宽度修饰的 %@：Foundation 的格式化对中文宽度按字节算，
// 列会错到看不出对应关系。自己按「显示宽度」补空格（中文算 2）。

func displayWidth(_ s: String) -> Int {
    s.reduce(0) { acc, ch in
        acc + (ch.unicodeScalars.first.map { $0.value > 0x1100 ? 2 : 1 } ?? 1)
    }
}

func pad(_ s: String, _ width: Int) -> String {
    let w = displayWidth(s)
    return w >= width ? s : s + String(repeating: " ", count: width - w)
}

guard results.count >= 1 else {
    print("\n没有任何有效结果")
    exit(1)
}

print("\n===== 汇总 =====")
print(pad("后端", 26) + pad("模型", 40) + pad("首字s", 9) + pad("解码tok/s", 12) + "口径")
for r in results {
    let m = r.model.count > 34 ? String(r.model.prefix(32)) + "…" : r.model
    let ttftStr = r.ttft < 0 ? "—" : String(format: "%.2f", r.ttft)
    print(pad(r.label, 26) + pad(m, 40) + pad(ttftStr, 9)
        + pad(String(format: "%.1f", r.tps), 12) + r.source.label)
}

if results.count >= 2 {
    print("\n===== 对照 =====")
    let base = results[0]
    for r in results.dropFirst() {
        let ratio = base.tps > 0 ? r.tps / base.tps : 0
        let faster = ratio >= 1
        print(String(format: "  %@ 比 %@ %@%.0f%%（%.1f vs %.1f tok/s）",
                     r.label as NSString, base.label as NSString,
                     (faster ? "快" : "慢") as NSString,
                     abs(ratio - 1) * 100, r.tps, base.tps))
        if r.source != base.source {
            print("    ⚠️ 两个数的口径不同：\(base.source.label) vs \(r.source.label)。"
                + "服务端计时不含网络与首包排队，客户端墙钟含；差异需要打折看。")
        }
        if base.tokens != r.tokens {
            print("    ⚠️ 实际生成 token 数不同（\(base.tokens) vs \(r.tokens)），tok/s 可比性下降。")
        }
    }
}

print("\n样本输出（前 120 字）：")
for r in results {
    let t = r.sample.replacingOccurrences(of: "\n", with: " ")
    print("  [\(r.label)] \(t.prefix(120))")
}
