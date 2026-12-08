import Foundation
import Darwin

// 后端抽象层的回归测试。全部对着真实 Sources/Backends.swift 编译，不复制代码。
//
// 为什么必须有这一套：协议差异的错法特别隐蔽——URL 少一层 /v1 是 404（看得见），
// 但把 Ollama 的 NDJSON 喂给 OpenAI 解析器是**静默返回空**或**拼出乱码**（看不见）。
// 后者会在界面上表现成「模型不回话」或「回答是乱的」，靠人试很难定位。

var passed = 0
var failed = 0

func ok(_ cond: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(name)\(detail().isEmpty ? "" : " — \(detail())")")
    }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String) {
    ok(a == b, name, "期望 \(b)，实得 \(a)")
}

func near(_ a: Double, _ b: Double, _ tol: Double, _ name: String) {
    ok(abs(a - b) <= tol, name, "期望 \(b)±\(tol)，实得 \(a)")
}

func section(_ s: String) { print("\n== \(s) ==") }

// 便捷取值：URL 拼装唯一实现在 LLMBackend 里，测试通过它取，避免另写一份拼法
func chatURL(_ e: BackendEndpoint) -> String { LLMBackend(e).chatURL?.absoluteString ?? "" }
func modelsURL(_ e: BackendEndpoint) -> String { LLMBackend(e).modelsURL?.absoluteString ?? "" }

// MARK: - 1. URL 归一化

section("URL 归一化")

do {
    let e1 = BackendEndpoint(id: "a", label: "a", kind: .openAICompat,
                             baseURL: "http://127.0.0.1:8099", apiKey: "")
    eq(chatURL(e1),
       "http://127.0.0.1:8099/v1/chat/completions", "OpenAI 兼容：缺 /v1 要补上")

    let e2 = BackendEndpoint(id: "b", label: "b", kind: .openAICompat,
                             baseURL: "http://127.0.0.1:8099/v1", apiKey: "")
    eq(chatURL(e2),
       "http://127.0.0.1:8099/v1/chat/completions", "OpenAI 兼容：已有 /v1 不重复")

    let e3 = BackendEndpoint(id: "c", label: "c", kind: .openAICompat,
                             baseURL: "http://127.0.0.1:8099/v1/", apiKey: "")
    eq(chatURL(e3),
       "http://127.0.0.1:8099/v1/chat/completions", "OpenAI 兼容：末尾斜杠要吸收")

    let e4 = BackendEndpoint(id: "d", label: "d", kind: .ollamaNative,
                             baseURL: "http://127.0.0.1:11434/v1", apiKey: "")
    eq(chatURL(e4),
       "http://127.0.0.1:11434/api/chat", "Ollama：误带 /v1 要剥掉")

    let e5 = BackendEndpoint(id: "e", label: "e", kind: .ollamaNative,
                             baseURL: "http://127.0.0.1:11434/", apiKey: "")
    eq(chatURL(e5),
       "http://127.0.0.1:11434/api/chat", "Ollama：末尾斜杠要吸收")
    eq(modelsURL(e5),
       "http://127.0.0.1:11434/api/tags", "Ollama：模型清单走 /api/tags")

    let e6 = BackendEndpoint(id: "f", label: "f", kind: .openAICompat,
                             baseURL: "http://127.0.0.1:8099", apiKey: "")
    eq(modelsURL(e6),
       "http://127.0.0.1:8099/v1/models", "OpenAI 兼容：模型清单走 /v1/models")

    eq(e1.port ?? -1, 8099, "端口解析")
    ok(e1.isLocal, "本机端点识别")
}

// MARK: - 2. 请求体构造

section("请求体构造")

let turnsText = [ChatTurn(role: "user", text: "你好")]
let turnsImg = [ChatTurn(role: "user", text: "这是什么", images: ["QUJD"])]

do {
    let b = LLMBackend.ollamaBody(model: "m", turns: turnsImg,
                                  o: ChatOptions(temperature: 0.3, numPredict: 16, numCtx: 8192),
                                  stream: true)
    eq(b["model"] as? String ?? "", "m", "Ollama：model")
    eq(b["stream"] as? Bool ?? false, true, "Ollama：stream")
    let opts = b["options"] as? [String: Any] ?? [:]
    eq((opts["num_predict"] as? NSNumber)?.intValue ?? -1, 16, "Ollama：num_predict 在 options 里")
    eq((opts["num_ctx"] as? NSNumber)?.intValue ?? -1, 8192, "Ollama：num_ctx 在 options 里")
    let msgs = b["messages"] as? [[String: Any]] ?? []
    let imgs = msgs.first?["images"] as? [String] ?? []
    eq(imgs, ["QUJD"], "Ollama：images 是裸 base64 数组")
    // 关键：Ollama 侧不能出现 OpenAI 的字段名
    ok(b["max_tokens"] == nil, "Ollama：不应出现 max_tokens")
    ok(b["temperature"] == nil, "Ollama：temperature 不该提到顶层")
}

do {
    let b = LLMBackend.openAIBody(model: "m", turns: turnsImg,
                                  o: ChatOptions(temperature: 0.3, numPredict: 16, numCtx: 8192),
                                  stream: true)
    eq(b["model"] as? String ?? "", "m", "OpenAI：model")
    eq((b["max_tokens"] as? NSNumber)?.intValue ?? -1, 16, "OpenAI：num_predict → max_tokens")
    near((b["temperature"] as? NSNumber)?.doubleValue ?? -1, 0.3, 1e-9, "OpenAI：temperature 在顶层")
    // 关键回归：OpenAI 端点绝不能收到 Ollama 私有字段
    ok(b["options"] == nil, "OpenAI：不应出现 options 对象")
    ok(b["keep_alive"] == nil, "OpenAI：不应出现 keep_alive")

    let msgs = b["messages"] as? [[String: Any]] ?? []
    let content = msgs.first?["content"]
    ok(content is [[String: Any]], "OpenAI：带图时 content 是数组")
    let parts = content as? [[String: Any]] ?? []
    let imgPart = parts.first { ($0["type"] as? String) == "image_url" }
    let url = ((imgPart?["image_url"]) as? [String: Any])?["url"] as? String ?? ""
    ok(url.hasPrefix("data:image/png;base64,"), "OpenAI：图片是 data URL", url)
}

do {
    let b = LLMBackend.openAIBody(model: "m", turns: turnsText,
                                  o: ChatOptions(), stream: false)
    let msgs = b["messages"] as? [[String: Any]] ?? []
    ok((msgs.first?["content"] as? String) == "你好", "OpenAI：无图时 content 仍是字符串")
    eq(b["stream"] as? Bool ?? true, false, "OpenAI：非流式")
}

do {
    // keep_alive=0 有语义（用完卸载），不能被当成 nil 丢掉
    let b = LLMBackend.ollamaBody(model: "m", turns: turnsText,
                                  o: ChatOptions(keepAlive: 0), stream: false)
    ok(b["keep_alive"] != nil, "Ollama：keep_alive=0 要写进去，不能当空值丢掉")
    eq((b["keep_alive"] as? NSNumber)?.intValue ?? -1, 0, "Ollama：keep_alive 值为 0")
}

// MARK: - 3. 流式解析

section("流式解析 · Ollama")

do {
    let asm = StreamAssembler(kind: .ollamaNative, startedAt: Date(timeIntervalSince1970: 0))
    let lines = [
        #"{"message":{"role":"assistant","content":"情"}}"#,
        #"{"message":{"role":"assistant","content":"感"}}"#,
        "",
        #"{"message":{"role":"assistant","content":"计算"},"done":false}"#,
        #"{"done":true,"eval_count":120,"eval_duration":2000000000,"prompt_eval_count":30,"prompt_eval_duration":500000000}"#,
    ]
    for l in lines { asm.feed(l, now: Date(timeIntervalSince1970: 1)) }
    eq(asm.text, "情感计算", "Ollama：多行拼接")
    eq(asm.deltaCount, 3, "Ollama：delta 计数（空行不计）")
    ok(asm.isDone, "Ollama：done 标记")

    let s = asm.settle(now: Date(timeIntervalSince1970: 3))
    eq(s.outputTokens, 120, "Ollama：eval_count 来自服务端")
    near(s.decodeTokPerSec, 60, 0.01, "Ollama：120 tok / 2 s = 60 tok/s")
    near(s.prefillTokPerSec, 60, 0.01, "Ollama：30 tok / 0.5 s = 60 tok/s")
    eq(s.source, .serverTiming, "Ollama：统计来源标成服务端")
}

section("流式解析 · OpenAI 兼容")

do {
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date(timeIntervalSince1970: 0))
    let lines = [
        ": keep-alive",
        "",
        #"event: message"#,
        #"data: {"choices":[{"delta":{"content":"情"}}]}"#,
        #"data: {"choices":[{"delta":{"content":"感"}}]}"#,
        #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
        #"data: [DONE]"#,
    ]
    for l in lines { asm.feed(l, now: Date(timeIntervalSince1970: 1)) }
    eq(asm.text, "情感", "OpenAI：只吃 data: 行，忽略注释与 event:")
    eq(asm.deltaCount, 2, "OpenAI：delta 计数")
    ok(asm.isDone, "OpenAI：[DONE] 与 finish_reason 都算结束")
}

do {
    // usage 在末行。注意：有的服务在 [DONE] 之后单独发一行纯 usage，choices 为空，
    // 这种行不能因为「没有 choices」被丢掉。
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date(timeIntervalSince1970: 0))
    asm.feed(#"data: {"choices":[{"delta":{"content":"好"}}]}"#)
    asm.feed(#"data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":88}}"#)
    let s = asm.settle()
    eq(s.outputTokens, 88, "OpenAI：末行 usage 要收到（不能被空 choices 跳过）")
    eq(s.promptTokens, 12, "OpenAI：prompt_tokens")
}

section("协议错配必须静默失败，不能拼出乱码")

do {
    // 把 Ollama 的 NDJSON 喂给 OpenAI 解析器：一行都不该产出
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date())
    asm.feed(#"{"message":{"role":"assistant","content":"情"}}"#)
    asm.feed(#"{"done":true,"eval_count":10,"eval_duration":1000000000}"#)
    eq(asm.text, "", "Ollama 报文落进 OpenAI 解析器 → 零输出")
    eq(asm.deltaCount, 0, "Ollama 报文落进 OpenAI 解析器 → 零 delta")

    // 反向：OpenAI 的 SSE 行喂给 Ollama 解析器
    let asm2 = StreamAssembler(kind: .ollamaNative, startedAt: Date())
    asm2.feed(#"data: {"choices":[{"delta":{"content":"情"}}]}"#)
    eq(asm2.text, "", "OpenAI 报文落进 Ollama 解析器 → 零输出")
}

// MARK: - 3b. 思考通道
//
// 这一组来自实测：mindchan-4b 在 num_predict=8 时全在吐 thinking、content 恒为空。
// 若不单独收 thinking，界面就是「点了没反应」，且 ttft 会被算成整段思考时长。

section("思考通道 · Ollama")

do {
    let asm = StreamAssembler(kind: .ollamaNative, startedAt: Date(timeIntervalSince1970: 0))
    // 只有思考，没有正文 —— 这正是实测遇到的形态
    asm.feed(#"{"message":{"content":"","thinking":"首先"},"done":false}"#,
             now: Date(timeIntervalSince1970: 2))
    asm.feed(#"{"message":{"content":"","thinking":"，用户"},"done":false}"#,
             now: Date(timeIntervalSince1970: 3))
    eq(asm.text, "", "思考型：正文仍为空")
    eq(asm.thinking, "首先，用户", "思考型：thinking 要被收下来")
    ok(asm.hasThinking, "思考型：hasThinking 为真")

    let s = asm.settle(now: Date(timeIntervalSince1970: 5))
    near(s.firstTokenSeconds, 2, 0.01, "思考型：ttft 按首个活动算，不能被记成整段思考")
    eq(s.firstContentSeconds, -1, "思考型：没有正文时 firstContentSeconds 保持 -1")
    ok(s.thinkingChars > 0, "思考型：thinkingChars 要计上")
}

do {
    // 先想后答：两段时间都要能分开
    let asm = StreamAssembler(kind: .ollamaNative, startedAt: Date(timeIntervalSince1970: 0))
    asm.feed(#"{"message":{"content":"","thinking":"想一想"},"done":false}"#,
             now: Date(timeIntervalSince1970: 1))
    asm.feed(#"{"message":{"content":"答"},"done":false}"#,
             now: Date(timeIntervalSince1970: 4))
    eq(asm.text, "答", "先想后答：正文")
    eq(asm.thinking, "想一想", "先想后答：思考内容不混进正文")
    let s = asm.settle(now: Date(timeIntervalSince1970: 6))
    near(s.firstTokenSeconds, 1, 0.01, "先想后答：ttft = 开始想的时刻")
    near(s.firstContentSeconds, 4, 0.01, "先想后答：首正文 = 4s")
}

section("思考通道 · OpenAI 兼容")

do {
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date(timeIntervalSince1970: 0))
    asm.feed(#"data: {"choices":[{"delta":{"reasoning_content":"推理中"}}]}"#,
             now: Date(timeIntervalSince1970: 1))
    asm.feed(#"data: {"choices":[{"delta":{"content":"结论"}}]}"#,
             now: Date(timeIntervalSince1970: 3))
    eq(asm.text, "结论", "OpenAI：正文")
    eq(asm.thinking, "推理中", "OpenAI：reasoning_content 要收进思考通道")
    let s = asm.settle()
    near(s.firstTokenSeconds, 1, 0.01, "OpenAI：ttft 按思考起点")
    near(s.firstContentSeconds, 3, 0.01, "OpenAI：首正文")
}

section("服务端计时（oMLX 的 usage 块）")
//
// 实测依据：oMLX 会对整段正文只发一个分片。按分片数估 tok/s 得到 10.9，
// 而 usage 里服务端自报 generation_tokens_per_second = 148.77，差 13 倍。
// 所以必须要把 usage 块里的计时读出来，且口径标成服务端计时。

do {
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date(timeIntervalSince1970: 0))
    // 一个分片承载整段正文 —— 这正是 oMLX 的实际形态
    asm.feed(#"data: {"choices":[{"delta":{"content":"情感计算是"}}]}"#)
    asm.feed(#"data: {"choices":[],"usage":{"prompt_tokens":32,"completion_tokens":4,"generation_tokens_per_second":148.77,"prompt_tokens_per_second":132.74,"time_to_first_token":0.24}}"#)
    let s = asm.settle()
    eq(s.source, .serverTiming, "含服务端计时时必须标服务端口径")
    near(s.decodeTokPerSec, 148.77, 0.01, "decode tok/s 取服务端自报")
    near(s.prefillTokPerSec, 132.74, 0.01, "prefill tok/s 取服务端自报")
    near(s.firstTokenSeconds, 0.24, 0.01, "ttft 取服务端自报")
    eq(s.outputTokens, 4, "outputTokens 取 usage")
    eq(s.promptTokens, 32, "promptTokens 取 usage")
}

do {
    // 服务端只回 usage 不回计时 → 仍算服务端口径（token 数准），
    // 但 tok/s 只能按分片估，这种情况下不能声称是服务端速度。
    let asm = StreamAssembler(kind: .openAICompat, startedAt: Date(timeIntervalSince1970: 0))
    asm.feed(#"data: {"choices":[{"delta":{"content":"甲"}}]}"#, now: Date(timeIntervalSince1970: 1))
    asm.feed(#"data: {"choices":[{"delta":{"content":"乙"}}]}"#, now: Date(timeIntervalSince1970: 3))
    asm.feed(#"data: {"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2}}"#)
    let s = asm.settle(now: Date(timeIntervalSince1970: 4))
    eq(s.outputTokens, 2, "无计时时有 usage 的 token 数仍可用")
    ok(s.decodeTokPerSec > 0, "无服务端计时时退化按分片估，不为 0")
}

section("stream_options 只在流式且想要用量时加")

do {
    let withUsage = LLMBackend.openAIBody(model: "m", turns: turnsText,
                                          o: ChatOptions(wantUsage: true), stream: true)
    ok(withUsage["stream_options"] != nil, "流式 + wantUsage → 带 stream_options")
    let noUsage = LLMBackend.openAIBody(model: "m", turns: turnsText,
                                        o: ChatOptions(wantUsage: false), stream: true)
    ok(noUsage["stream_options"] == nil, "wantUsage=false → 不带")
    let nonStream = LLMBackend.openAIBody(model: "m", turns: turnsText,
                                          o: ChatOptions(wantUsage: true), stream: false)
    ok(nonStream["stream_options"] == nil, "非流式 → 不带")
}

// MARK: - 4. 非流式解析

section("非流式解析")

do {
    let json = #"{"message":{"role":"assistant","content":"答"},"done":true,"eval_count":50,"eval_duration":1000000000,"prompt_eval_count":10,"prompt_eval_duration":200000000}"#
    let r = try LLMBackend.parseReply(kind: .ollamaNative, data: Data(json.utf8))
    eq(r.text, "答", "Ollama：非流式文本")
    near(r.stats.decodeTokPerSec, 50, 0.01, "Ollama：非流式 tok/s")
    eq(r.stats.source, .serverTiming, "Ollama：非流式来源")
}

do {
    let json = #"{"choices":[{"message":{"role":"assistant","content":"答"},"finish_reason":"stop"}],"usage":{"prompt_tokens":9,"completion_tokens":42}}"#
    let r = try LLMBackend.parseReply(kind: .openAICompat, data: Data(json.utf8))
    eq(r.text, "答", "OpenAI：非流式文本")
    eq(r.stats.outputTokens, 42, "OpenAI：非流式 usage")
}

do {
    // 有些兼容实现把 content 回成 [{type:text,text:...}]
    let json = #"{"choices":[{"message":{"content":[{"type":"text","text":"甲"},{"type":"text","text":"乙"}]}}]}"#
    let r = try LLMBackend.parseReply(kind: .openAICompat, data: Data(json.utf8))
    eq(r.text, "甲乙", "OpenAI：content 为数组时要拼起来")
}

do {
    // tool_calls 的 arguments 两种形态：JSON 字符串 / 对象
    let j1 = #"{"choices":[{"message":{"content":"","tool_calls":[{"function":{"name":"run","arguments":"{\"path\":\"/tmp\"}"}}]}}]}"#
    let r1 = try LLMBackend.parseReply(kind: .openAICompat, data: Data(j1.utf8))
    eq(r1.toolCalls.count, 1, "OpenAI：tool_calls 解析")
    eq(r1.toolCalls.first?.name ?? "", "run", "OpenAI：工具名")

    let j2 = #"{"message":{"content":"","tool_calls":[{"function":{"name":"run","arguments":{"path":"/tmp"}}}]},"done":true}"#
    let r2 = try LLMBackend.parseReply(kind: .ollamaNative, data: Data(j2.utf8))
    eq(r2.toolCalls.count, 1, "Ollama：tool_calls 解析")
}

// MARK: - 5. 配置解析

section("配置解析")

ok(BackendRegistry.truthy(true), "truthy(true)")
ok(BackendRegistry.truthy("True"), "truthy(\"True\") —— oMLX 实际就写字符串")
ok(BackendRegistry.truthy("true"), "truthy(\"true\")")
ok(BackendRegistry.truthy(1), "truthy(1)")
ok(!BackendRegistry.truthy("False"), "truthy(\"False\") 必须为假")
ok(!BackendRegistry.truthy(false), "truthy(false)")
ok(!BackendRegistry.truthy(nil), "truthy(nil)")

// MARK: - 6. 从 oMLX 配置解析端点
//
// 实测背景：oMLX 启动时把 --port 写回 settings.json。早期实现「端口被占就往后找」，
// 于是把正跑着的 oMLX 跳过、猜成 8101，界面显示连不上而配置看着完全正常。
// 这组测试钉死「配置里写什么就用什么」。

section("oMLX 配置解析")

do {
    let root: [String: Any] = [
        "server": ["port": 8099, "host": "127.0.0.1"],
        "auth": ["api_key": "sk-omlx-test", "skip_api_key_verification": "False"],
    ]
    guard let e = BackendRegistry.omlxEndpoint(fromRoot: root) else {
        ok(false, "应当能解析出端点")
        exit(1)
    }
    eq(e.port ?? -1, 8099, "端口必须原样取配置值，不被占用状态改写")
    eq(e.baseURL, "http://127.0.0.1:8099", "baseURL 用配置的 host 与 port")
    eq(e.kind, .openAICompat, "oMLX 是 OpenAI 兼容")
    eq(e.apiKey, "sk-omlx-test", "skip 为 \"False\" 字符串时要带 key")
    eq(chatURL(e), "http://127.0.0.1:8099/v1/chat/completions", "拼出 /v1/chat/completions")
}

do {
    let root: [String: Any] = [
        "server": ["port": 8000],
        "auth": ["api_key": "sk-x", "skip_api_key_verification": true],
    ]
    let e = BackendRegistry.omlxEndpoint(fromRoot: root)
    eq(e?.apiKey, "", "skip 为布尔 true 时不带 key")
}

do {
    let root: [String: Any] = [
        "server": ["port": 8000],
        "auth": ["skip_api_key_verification": "True"],
    ]
    let e = BackendRegistry.omlxEndpoint(fromRoot: root)
    eq(e?.apiKey, "", "skip 为字符串 \"True\" 时不带 key")
}

do {
    // 缺 server 段 = 不是 oMLX 配置，不要硬造一个端点出来
    let e = BackendRegistry.omlxEndpoint(fromRoot: ["auth": ["api_key": "x"]])
    ok(e == nil, "没有 server 段应返回 nil，而不是默认 8000")
}

// MARK: - 7. 端口探测
section("端口探测")

ok(!BackendRegistry.isPortTaken(59321), "必然空闲的端口应报未占用")
// 11434 取决于本机是否在跑 Ollama，只报告不判定
print("  · 11434 当前\(BackendRegistry.isPortTaken(11434) ? "在听" : "未听")（Ollama）")

// MARK: - 汇总

print("\n通过 \(passed) 项，失败 \(failed) 项")
if failed > 0 {
    print("失败")
    exit(1)
}
print("全部通过")
