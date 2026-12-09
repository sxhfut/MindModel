import Foundation

// DSH 桥的回归测试。全部跑纯函数，不需要 dsh 在跑、不需要 node、不需要网络。
//
// 夹具 fixtures/session-frames.jsonl 是**真实抓下来的帧**：
//   DEEPSEEK_BASE_URL=http://127.0.0.1:8099/v1 node probe.mjs "…" 期间的 DSH_DUMP 产物
// 用真帧而不是手写假数据，是因为这套协议最坑的地方恰恰在"看起来一样"：
//   - 工具参数 arguments 是 JSON **字符串**，不是对象；
//   - 工具结果显示在 tool/result 里两层嵌套的 content 里；
//   - 绝大部分事件（step/start、request/header…）是不该渲染的噪音。
// 这三条只要有一条按直觉写，界面上就是"工具有调用没结果"或"一屏全是废话"。

var pass = 0
var fail = 0

func ok(_ cond: Bool, _ what: String) {
    if cond { pass += 1; print("  ok   \(what)") }
    else { fail += 1; print("  FAIL \(what)") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
    if a == b { pass += 1; print("  ok   \(what)") }
    else { fail += 1; print("  FAIL \(what)\n         期望: \(b)\n         实际: \(a)") }
}

func contains(_ hay: String, _ needle: String, _ what: String) {
    if hay.contains(needle) { pass += 1; print("  ok   \(what)") }
    else { fail += 1; print("  FAIL \(what)\n         期望包含: \(needle)\n         实际: \(hay.prefix(200))") }
}

// MARK: 夹具

let fixturePath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().appendingPathComponent("fixtures/session-frames.jsonl").path

guard let fixtureText = try? String(contentsOfFile: fixturePath, encoding: .utf8) else {
    print("找不到夹具：\(fixturePath)")
    exit(2)
}
let frames = fixtureText.split(separator: "\n").map(String.init).filter { !$0.isEmpty }

/// 把一行帧解成 event 字典（测试辅助；应用里由 DSHClient 解）
func eventOf(_ line: String) -> [String: Any]? {
    guard let d = line.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let p = o["params"] as? [String: Any],
          let e = p["event"] as? [String: Any] else { return nil }
    return e
}

print("== 帧判别 ==")
do {
    let resp = #"{"jsonrpc":"2.0","id":2,"result":{"messageId":"abc"}}"#
    eq(DSHFrame.parse(resp), .response(id: 2, result: #"{"messageId":"abc"}"#, errorCode: nil, errorMessage: nil),
       "响应帧：取到 id 与 result")

    let err = #"{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"boom"}}"#
    eq(DSHFrame.parse(err), .response(id: 2, result: nil, errorCode: -32603, errorMessage: "boom"),
       "错误帧：取到 code 与 message")

    eq(DSHFrame.parse(#"{"jsonrpc":"2.0","method":"session.status","params":{}}"#),
       .notification(method: "session.status"), "通知帧")
    eq(DSHFrame.parse(#"{"jsonrpc":"2.0","method":"session.event","params":{}}"#),
       .notification(method: "session.event"), "session.event 是通知，不是响应")

    // 噪音/坏帧一律不崩
    eq(DSHFrame.parse(""), .garbage, "空行 → garbage")
    eq(DSHFrame.parse("   "), .garbage, "纯空白 → garbage")
    eq(DSHFrame.parse("not json"), .garbage, "非 JSON → garbage")
    eq(DSHFrame.parse("[1,2,3]"), .garbage, "JSON 数组（协议无 batch）→ garbage")
    eq(DSHFrame.parse(#"{"jsonrpc":"2.0"}"#), .garbage, "既无 id 又无 method → garbage")
    eq(DSHFrame.parse(#"{"id":1}"#), .response(id: 1, result: nil, errorCode: nil, errorMessage: nil),
       "只有 id 的帧按响应处理，result 为 nil")
}

print("\n== 事件映射（真帧）==")
do {
    var sawAnswer = false, sawTool = false, sawResult = false, sawFailResult = false
    var noise = 0, rendered = 0

    for line in frames {
        guard let ev = eventOf(line) else { continue }
        let steps = DSHMapper.steps(from: ev)
        rendered += steps.count
        if steps.isEmpty { noise += 1 }
        for s in steps {
            switch s.kind {
            case .answer:
                sawAnswer = true
                if s.detail.isEmpty { fail += 1; print("  FAIL 答复正文为空") }
            case .tool:
                sawTool = true
                contains(s.title, "调用 ", "工具行标题含「调用」")
            case .result:
                sawResult = true
                if s.title == "工具失败" { sawFailResult = true }
            case .thought:
                break
            }
        }
    }
    ok(sawAnswer, "真帧里至少解出一条答复")
    ok(sawTool, "真帧里至少解出一条工具调用")
    ok(sawResult, "真帧里至少解出一条工具结果")
    ok(sawFailResult, "真帧里的失败结果被标成「工具失败」")
    ok(noise >= 6, "噪音事件被丢弃（\(noise) 条，含 step/start·request/header·session/title）")
    ok(rendered > 0 && rendered < frames.count, "渲染条数少于总帧数：\(rendered) < \(frames.count)")
}

print("\n== 工具参数：字符串 vs 对象这个坑 ==")
do {
    // dsh 的 arguments 是 JSON 字符串。按字典取会拿到 nil，
    // 这一条就是防止有人「顺手」把它改成 [String: Any]。
    let line = frames.first { $0.contains(#""type":"tool-call""#) }
    ok(line != nil, "夹具里有 tool-call 帧")
    if let line, let ev = eventOf(line),
       let data = ev["data"] as? [String: Any],
       let msg = data["message"] as? [String: Any],
       let content = msg["content"] as? [[String: Any]],
       let block = content.first(where: { ($0["type"] as? String) == "tool-call" }) {
        ok(block["arguments"] is String, "arguments 的线类型确实是 String 而不是对象")
        ok(!(block["arguments"] is [String: Any]), "arguments 不是字典（误当成字典就会丢参数）")
        let pretty = DSHMapper.prettyArgs(block["arguments"] as? String ?? "")
        contains(pretty, "\n", "prettyArgs 把单行 JSON 排成多行")
        ok(pretty.contains("\"command\""), "prettyArgs 保留 command 键")
    }
    eq(DSHMapper.prettyArgs(""), "（无参数）", "空参数给出可读占位")
    eq(DSHMapper.prettyArgs("不是 json"), "不是 json", "解不开就原样返回，不吞掉")
}

print("\n== 事件映射（构造用例）==")
do {
    let turnStart: [String: Any] = ["type": "turn/start", "data": ["turn": 3]]
    let s = DSHMapper.steps(from: turnStart)
    eq(s.count, 1, "turn/start 产出一行")
    contains(s.first?.detail ?? "", "规划", "turn/start 说明是规划阶段")

    let reasoning: [String: Any] = ["type": "assistant/message",
                                   "data": ["message": ["content": [["type": "reasoning", "text": "先看看目录"]]]]]
    eq(DSHMapper.steps(from: reasoning).first?.kind, .thought, "reasoning 块 → 思考")

    let sub: [String: Any] = ["type": "subagent.started",
                              "data": ["childSessionId": "child-123"]]
    let ss = DSHMapper.steps(from: sub)
    eq(ss.count, 1, "subagent.started 产出一行")
    contains(ss.first?.detail ?? "", "child-123", "子会话 id 出现在明细里")

    // 未显式处理的事件类型不能崩，也不能渲染
    for t in ["step/start", "step/end", "turn/end", "session/title",
              "request/header", "request/context", "agent/inbox/spliced", "system/message", "user/message"] {
        eq(DSHMapper.steps(from: ["type": t, "data": [:]]).count, 0, "\(t) 不渲染")
    }
    eq(DSHMapper.steps(from: [:]).count, 0, "空事件不渲染也不崩")
    eq(DSHMapper.steps(from: ["type": "assistant/message"]).count, 0, "缺 data 的 assistant/message 不崩")
}

print("\n== 环境变量：Ollama 的 /v1 要补回来 ==")
do {
    let ollama = BackendEndpoint(id: "o", label: "Ollama", kind: .ollamaNative,
                                 baseURL: "http://127.0.0.1:11434", apiKey: "")
    let e1 = DSHClient.environment(for: ollama)
    eq(e1["DEEPSEEK_BASE_URL"] ?? "", "http://127.0.0.1:11434/v1",
       "ollamaNative 补 /v1（normalizedBase 本身是剥掉 /v1 的）")
    eq(e1["DEEPSEEK_API_KEY"] ?? "", "local", "没 key 时给占位，不让 dsh 报缺凭据")

    let omlx = BackendEndpoint(id: "m", label: "oMLX", kind: .openAICompat,
                               baseURL: "http://127.0.0.1:8099", apiKey: "sk-test")
    let e2 = DSHClient.environment(for: omlx)
    eq(e2["DEEPSEEK_BASE_URL"] ?? "", "http://127.0.0.1:8099/v1", "openAICompat 归一化补 /v1")
    eq(e2["DEEPSEEK_API_KEY"] ?? "", "sk-test", "key 透传")

    let dup = BackendEndpoint(id: "d", label: "dup", kind: .openAICompat,
                              baseURL: "http://127.0.0.1:8099/v1/", apiKey: "k")
    eq(DSHClient.environment(for: dup)["DEEPSEEK_BASE_URL"] ?? "", "http://127.0.0.1:8099/v1",
       "多写的 /v1/ 不会变成 /v1/v1")
}

print("\n== 覆盖层 YAML ==")
do {
    let y = DSHClient.patchYAML(model: "qwen3-30b-a3b", sessionsRoot: "/tmp/mm-sessions")
    contains(y, "- id: agent-default-model", "含默认模型条目")
    contains(y, "model: qwen3-30b-a3b", "模型名写进去了")
    contains(y, "- id: sessions", "含会话根条目")
    contains(y, "root: /tmp/mm-sessions", "会话根写进去了")
    ok(!y.contains("\t"), "YAML 里不能有 tab（tab 缩进会让整条 patch 静默失效）")
    // 缩进必须两格且层级正确（实测 cat -A 核对过：`  config:` / `    provider:`）
    ok(y.contains("\n  config:\n    provider: deepseek-official\n    model: qwen3-30b-a3b"),
       "config 两格、provider/model 四格且顺序正确")

    let p = try? DSHClient.writePatch(model: "m1", sessionsRoot: "/tmp/s1")
    ok(p != nil, "writePatch 能落盘")
    if let p { ok(FileManager.default.fileExists(atPath: p), "落盘路径存在：\(p)") }
}

print("\n== 定位 dsh ==")
do {
    let nodes = DSHLocation.nodeCandidates()
    ok(nodes.count >= 3, "node 候选有多个（GUI 的 PATH 只有 /usr/bin）")
    eq(nodes.first, ProcessInfo.processInfo.environment["DSH_NODE"] ?? "/opt/homebrew/bin/node",
       "DSH_NODE 优先，其次 Homebrew")

    let bins = DSHLocation.binCandidates()
    ok(!bins.isEmpty, "dsh 入口候选非空")
    ok(bins.allSatisfy { $0.hasSuffix("/lib/bin.js") }, "候选都以 /lib/bin.js 结尾")

    if let loc = DSHLocation.discover() {
        print("  info 本机 dsh：\(loc.node) · v\(loc.version) · profile \(loc.profile)")
        ok(loc.version != "unknown", "版本号从 package.json 读到")
        ok(FileManager.default.isExecutableFile(atPath: loc.node), "node 可执行")
        ok(FileManager.default.fileExists(atPath: loc.binJS), "bin.js 存在")
    } else {
        print("  info 本机未装 dsh（跳过发现断言）")
    }
}

print("\n== 面板数据：计划 / 待办 / 子代理 ==")
do {
    eq(DSHMapper.planActive(from: ["type": "plan/mode", "data": ["active": true]]), true,
       "plan/mode active=true")
    eq(DSHMapper.planActive(from: ["type": "plan/mode", "data": ["active": false]]), false,
       "plan/mode active=false")
    eq(DSHMapper.planActive(from: ["type": "turn/start", "data": ["turn": 1]]), nil,
       "非 plan/mode 事件返回 nil（不是 false）")

    let tw: [String: Any] = ["type": "todo/write", "data": ["todos": [
        ["content": "读 data.txt", "status": "completed"],
        ["content": "统计行数", "status": "in_progress"],
        ["content": "写结论", "status": "pending"],
    ]]]
    let ts = DSHMapper.todos(from: tw) ?? []
    eq(ts.count, 3, "todo/write 解出三条")
    eq(ts.first?.status, "completed", "状态保留")
    eq(ts.first?.label, "已完成", "状态中文标签")
    eq(ts.last?.label, "待开始", "pending 标签")

    let empty: [String: Any] = ["type": "todo/write", "data": ["todos": []]]
    eq((DSHMapper.todos(from: empty) ?? []).count, 0, "空清单给空数组（清空面板）")
    eq(DSHMapper.todos(from: ["type": "turn/start", "data": [:]]), nil,
       "非 todo 事件返回 nil（不能误清面板）")

    let bad: [String: Any] = ["type": "todo/write", "data": ["todos": [
        ["status": "pending"], ["content": "ok", "status": "pending"],
    ]]]
    eq((DSHMapper.todos(from: bad) ?? []).count, 1, "缺 content 的条目被跳过而不是崩")

    // 会话归属：子代理的步骤要靠 session 区分
    let am: [String: Any] = ["type": "assistant/message", "data": ["message": ["content": [
        ["type": "text", "text": "子代理的结论"]
    ]]]]
    eq(DSHMapper.steps(from: am, session: "child-1").first?.session, "child-1", "步骤带上会话 id")
    eq(DSHMapper.steps(from: am).first?.session, nil, "不传会话时 session 为 nil")

    var main = AgentStep(kind: .answer, title: "a", detail: "d"); main.session = "s-main"
    var child = AgentStep(kind: .answer, title: "b", detail: "d"); child.session = "s-child"
    ok(!main.isFromChild(of: "s-main"), "主会话步骤不标子代理")
    ok(child.isFromChild(of: "s-main"), "子会话步骤标子代理")
    ok(!child.isFromChild(of: ""), "主 id 未知时不误标")

    // 压缩：长任务里会真的出现，要能看见
    let comp: [String: Any] = ["type": "compaction/summary",
                              "data": ["shadowedTokenCount": 18432, "model": "qwen3-30b-a3b"]]
    let cs = DSHMapper.steps(from: comp)
    eq(cs.first?.kind, .result, "压缩摘要是一行结果")
    contains(cs.first?.detail ?? "", "18432", "压缩条数写进明细")

    // 审批：能显示，但要如实说明当前通道回不了话
    let appr: [String: Any] = ["type": "approval/asked",
                               "data": ["toolName": "bash", "reason": "要写文件"]]
    let as1 = DSHMapper.steps(from: appr)
    contains(as1.first?.title ?? "", "bash", "审批行带上工具名")
    contains(as1.first?.detail ?? "", "无法回话", "审批行必须注明当前通道不能回应")

    let cmd: [String: Any] = ["type": "command/run", "data": ["name": "compact", "args": "--now"]]
    eq(DSHMapper.steps(from: cmd).first?.kind, .tool, "斜杠命令按工具行渲染")
}

print("\n== 引擎枚举 ==")
do {
    eq(AgentEngine.allCases.count, 2, "两套引擎")
    eq(AgentEngine.builtin.label, "内置", "内置标签")
    eq(AgentEngine.dsh.label, "DeepSeek Harness", "dsh 标签")
    ok(AgentEngine.dsh.hint.contains("子代理"), "dsh 的说明提到子代理")
    eq(AgentEngine(rawValue: "dsh"), .dsh, "rawValue 可反解（用于持久化）")
}

print("\n===== \(pass) 通过 / \(fail) 失败 =====")
if fail > 0 { exit(1) }
