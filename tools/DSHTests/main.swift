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
    let y = DSHClient.patchYAML(model: "qwen3-30b-a3b", sessionsRoot: "/tmp/mm-sessions", cwd: "/tmp/work")
    contains(y, "- id: agent-default-model", "含默认模型条目")
    contains(y, "model: qwen3-30b-a3b", "模型名写进去了")
    contains(y, "- id: sessions", "含会话根条目")
    contains(y, "root: /tmp/mm-sessions", "会话根写进去了")
    // 科研技能：覆盖层必须把链接目录告诉 skill-filesystem，否则 dsh 只扫 ~/.dsh/skills，
    // 本机技能一个也看不见（而且是**静默**看不见，agent 那边只是「没技能可用」）。
    let ys = DSHClient.patchYAML(model: "m", sessionsRoot: "/tmp/s", cwd: "/tmp/w",
                                skillsDir: "/tmp/mm-skills")
    contains(ys, "- id: skill-filesystem", "按插件 id 打 skill-filesystem 补丁")
    contains(ys, "customSkillDirs:", "用 customSkillDirs 加扫描根")
    contains(ys, "- \"/tmp/mm-skills\"", "技能目录作为列表项写入（带引号，防路径里有空格/中文）")
    contains(ys, "catalogDescriptionMaxLength: 120", "简介上限压到 120 字（131 条 × 500 字会吃掉上下文）")
    // 推理档位：本地模型不认 thinking 参数，Ollama 见到 high 会 400，
    // 而 dsh 收到 400 后静默转 idle（界面表现是「点了开始没反应」）。
    ok(!y.contains("reasoningEffort"), "默认不碰推理档位（云端不越权改用户设置）")
    ok(!y.contains("llm-deepseek"), "默认不碰适配器（云端保持 thinking 能力）")
    let yt = DSHClient.patchYAML(model: "m", sessionsRoot: "/tmp/s", cwd: "/tmp/w",
                                skillsDir: "/tmp/mm-skills", disableThinking: true)
    contains(yt, "- id: llm-deepseek", "关 thinking 打的是适配器插件（唯一真管用的位置）")
    contains(yt, "thinking: disabled", "写 thinking: disabled")
    contains(yt, "reasoningEffort: off", "同时写 reasoningEffort: off（适配器要求两者配套）")
    // 判据是「模型自己声明了 thinking 没有」，不是「本地还是云端」：
    // 不支持 thinking 的模型被塞 reasoning_effort 会 400，而 dsh 收到 400 静默转 idle；
    // 支持 thinking 的模型（qwen4-35b / mindchan-30b）关掉会明显掉质量。
    let localEp = BackendEndpoint(id: "l", label: "Ollama", kind: .ollamaNative,
                                  baseURL: "http://127.0.0.1:11434", apiKey: "")
    let noThink = DSHClient.disableThinking(for: localEp, model: "qwen25-3b") { _, _ in ["tools", "completion"] }
    ok(noThink, "模型不声明 thinking → 关掉（否则 Ollama 400、界面无反应）")
    let hasThink = DSHClient.disableThinking(for: localEp, model: "qwen4-35b") { _, _ in
        ["tools", "thinking", "completion", "vision"]
    }
    ok(!hasThink, "模型声明了 thinking → 保留（关掉会掉质量，鹈鹕测试实测）")
    ok(DSHClient.disableThinking(for: localEp, model: "x") { _, _ in nil },
       "探不到能力 → 保守关掉")
    ok(!DSHClient.disableThinking(for: BackendEndpoint(id: "c", label: "DeepSeek", kind: .openAICompat,
                                                      baseURL: "https://api.deepseek.com", apiKey: "k"),
                                 model: "deepseek-v4-pro") { _, _ in ["thinking"] },
       "云端不动，保留用户设置")
    ok(DSHClient.disableThinking(for: BackendEndpoint(id: "m", label: "oMLX", kind: .openAICompat,
                                                      baseURL: "http://127.0.0.1:8099", apiKey: ""),
                                 model: "x") { _, _ in ["thinking"] },
       "本地但不是 Ollama（探不到能力）→ 保守关掉")
    ok(!y.contains("\t"), "YAML 里不能有 tab（tab 缩进会让整条 patch 静默失效）")
    // 缩进必须两格且层级正确（实测 cat -A 核对过：`  config:` / `    provider:`）
    ok(y.contains("\n  config:\n    provider: deepseek-official\n    model: qwen3-30b-a3b"),
       "config 两格、provider/model 四格且顺序正确")

    let p = try? DSHClient.writePatch(model: "m1", sessionsRoot: "/tmp/s1", cwd: "/tmp/w1")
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

print("\n== 精简摘要（一行式） ==")
do {
    // 工具的 detail 是多行 JSON，截第一行只会得到 "{"，等于没有信息
    let json = """
    {
      "file_path" : "/Users/sxhfut/Desktop/data.txt",
      "limit" : 1
    }
    """
    let a1 = DSHStepDigest.toolArgs(json)
    contains(a1, "file_path=/Users/sxhfut/Desktop/data.txt", "挑出 file_path")
    contains(a1, "limit=1", "第二个关键参数也带上")
    ok(a1.hasPrefix("(") && a1.hasSuffix(")"), "摘要带括号，界面里跟在工具名后面读得通")
    ok(!a1.contains("\n"), "摘要必须是单行")
    ok(a1 != "{", "不能退化成截第一行（这是最容易犯的错）")

    // bash 这类：command 优先
    let bash = #"{"command": "wc -l /tmp/a.txt", "cwd": "/tmp"}"#
    let a2 = DSHStepDigest.toolArgs(bash)
    contains(a2, "command=wc -l /tmp/a.txt", "命令原样保留（含空格）")

    // 长内容要截断，否则一行摘要会把界面撑成好几屏
    let long = "{\"prompt\": \"\(String(repeating: "x", count: 500))\"}"
    ok(DSHStepDigest.toolArgs(long).count < 120, "长参数被截断")

    // 多行字符串压成一行
    let multi = #"{"content": "第一行\n第二行"}"#
    let a3 = DSHStepDigest.toolArgs(multi)
    ok(!a3.contains("\n"), "参数里的换行被压平")
    contains(a3, "⏎", "换行留一个可见标记，提示这里原本是多行")

    // 不是 JSON 的 detail（斜杠命令）要原样退回
    eq(DSHStepDigest.toolArgs("--now"), "--now", "非 JSON 原样返回")
    eq(DSHStepDigest.toolArgs(""), "（空）", "空 detail 给占位符")

    // 结果行：取第一行，不下钻
    eq(DSHStepDigest.firstLine("1: alpha line\n2: beta"), "1: alpha line", "结果取首行")
    eq(DSHStepDigest.firstLine("  单行  "), "单行", "去首尾空白")

    // 分类：工具走参数摘要，其它走首行
    eq(DSHStepDigest.summary(kind: .tool, title: "调用 read", detail: json).hasPrefix("("), true,
       "工具行走参数摘要")
    eq(DSHStepDigest.summary(kind: .result, title: "工具结果", detail: "ok\n不显示"),
       "ok", "结果行走首行")
}

print("\n== 交付物扫描 ==")
do {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mm-artifact-test-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    func touch(_ name: String, _ body: String = "x") -> URL {
        let u = tmp.appendingPathComponent(name)
        try? body.write(to: u, atomically: true, encoding: .utf8)
        return u
    }
    // 真图片：写完前 8 字节就是合法 PNG 头，否则会被魔数校验拦掉
    func touchImage(_ name: String) -> URL {
        let u = tmp.appendingPathComponent(name)
        var d = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        d.append(Data(repeating: 0, count: 64))
        try? d.write(to: u)
        return u
    }

    print("-- 路径提取")
    // 普通 ASCII 路径
    eq(DSHArtifactScanner.paths(in: "saved to /tmp/a.png done").first, "/tmp/a.png",
       "空格后能正确断开（扩展名已知）")
    // 中文文件名
    let cn = DSHArtifactScanner.paths(in: "图片存到 /tmp/雨天工大.png")
    ok(cn.contains("/tmp/雨天工大.png"), "中文文件名整条留住")
    // 中文正文紧跟路径（没有空格）
    let glued = DSHArtifactScanner.paths(in: "已写入 /tmp/b.md完成")
    ok(glued.contains("/tmp/b.md"), "尾部中文被剥掉，露出真路径")
    // 文件名里带空格
    let sp = DSHArtifactScanner.paths(in: "输出 /tmp/我的 图.png 好了")
    ok(sp.contains("/tmp/我的 图.png"), "文件名里的空格不被当分隔符")
    // 引号/括号包裹
    eq(DSHArtifactScanner.paths(in: "(\"/tmp/c.json\")").first, "/tmp/c.json", "被引号包住能取出")
    // 前导空格
    eq(DSHArtifactScanner.paths(in: "  /tmp/d.txt").first, "/tmp/d.txt", "前导空格不吃进路径")
    // 非路径文本
    eq(DSHArtifactScanner.paths(in: "没有路径，只有一个 / 斜杠").count, 0, "孤立斜杠不算路径")
    // ~ 展开：scan 里做，paths 只负责认出来
    ok(DSHArtifactScanner.paths(in: "~/Desktop/x.png").contains("~/Desktop/x.png"),
       "~/ 开头的路径也要认（dsh 经常这么写）")

    print("-- 真文件过滤")
    let img = touchImage("shot.png")
    let doc = touch("report.md")
    let since = Date().addingTimeInterval(-1)

    var steps: [AgentStep] = [
        AgentStep(kind: .tool, title: "调用 bash",
                  detail: "curl -o \(img.path) https://example.com/x"),
        AgentStep(kind: .answer, title: "答复", detail: "已写入 \(doc.path)"),
    ]
    let found = DSHArtifactScanner.scan(steps: steps, since: since)
    eq(Set(found.map { $0.lastPathComponent }), Set(["shot.png", "report.md"]),
       "两个产物都被扫到")

    // 不存在的路径不能凭空出现
    steps.append(AgentStep(kind: .tool, title: "调用 bash", detail: "cat /tmp/根本不存在.png"))
    eq(DSHArtifactScanner.scan(steps: steps, since: since).count, 2, "不存在的路径被丢弃")

    // 旧文件不是本轮产物
    let old = touchImage("old.png")
    try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)],
                                           ofItemAtPath: old.path)
    steps.append(AgentStep(kind: .answer, title: "答复", detail: "还有 \(old.path)"))
    let after = DSHArtifactScanner.scan(steps: steps, since: since)
    ok(!after.contains(old), "早于起始时刻的文件不算本轮交付物（避免把 ls 出来的旧文件当产物）")

    // 非法后缀不认
    let log = touch("run.log")
    steps.append(AgentStep(kind: .answer, title: "答复", detail: log.path))
    ok(!DSHArtifactScanner.scan(steps: steps, since: since).contains(log), "不在白名单里的后缀不算交付物")

    // 目录不认（只认普通文件）
    let dirPath = tmp.appendingPathComponent("sub.png")
    try? FileManager.default.createDirectory(at: dirPath, withIntermediateDirectories: true)
    steps.append(AgentStep(kind: .answer, title: "答复", detail: dirPath.path))
    ok(!DSHArtifactScanner.scan(steps: steps, since: since).contains(dirPath), "同名目录不算产物")

    // 扩展名是图、内容不是图：实测 dsh 会先 write 一个占位 png。
    // 真命令跑成功时它被覆盖、看不出来；真命令失败时它会伪装成交付物。
    let fake = touch("placeholder.png",
                     "This is a placeholder. The actual image will be generated by the command.")
    steps.append(AgentStep(kind: .tool, title: "调用 write", detail: fake.path))
    ok(!DSHArtifactScanner.scan(steps: steps, since: since).contains(fake),
       "占位 png（内容是文本）不算交付物")
    ok(DSHArtifactScanner.isRealImage(img), "真 PNG 认得出")
    ok(!DSHArtifactScanner.isRealImage(fake), "文本冒充的 PNG 认得出")

    // SVG：矢量图，不是光栅图（2026-12 实测漏过）
    // 让 35B 用 SVG 画鹈鹕，文件老老实实落盘了，卡片却报「交付物 0 个」——
    // 原因是后缀表里没有 svg，路径在入口就被过滤掉了。
    let svgFile = touch("pelican.svg",
                        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>")
    steps.append(AgentStep(kind: .result, title: "工具结果", detail: "<path>\(svgFile.path)</path>"))
    ok(DSHArtifactScanner.scan(steps: steps, since: since).contains(svgFile),
       "svg 算交付物（后缀表里漏过它，实测报「交付物 0 个」）")
    ok(!DSHArtifactScanner.isImage(svgFile), "svg 不当光栅图（魔数校验对它一律判假，会误删）")

    // 动画产物里的视频：必须能进交付物，而且要能和图片分开（GIF 当图片、MP4 当视频）
    let vid = touch("pelican.mp4", "not really a video, just bytes")
    steps.append(AgentStep(kind: .result, title: "工具结果", detail: vid.path))
    let withVid = DSHArtifactScanner.scan(steps: steps, since: since)
    ok(withVid.contains(vid), "mp4 算交付物（动画链路的产物）")
    ok(DSHArtifactScanner.isVideo(vid), "mp4 判为视频")
    ok(!DSHArtifactScanner.isImage(vid), "视频不当图片（不然缩略图会裂）")
    ok(!DSHArtifactScanner.isVideo(img), "png 不误判成视频")

    // 依赖目录里的文件不算产物。实测：agent 渲染 SVG 时自己 pip install cairosvg，
    // 安装过程摸了一遍 site-packages，卡片上冒出「文件 · .../cairosvg/surface.py」。
    let pkg = tmp.appendingPathComponent("site-packages/cairosvg/surface.py")
    try? FileManager.default.createDirectory(at: pkg.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    try? "x = 1\n".write(to: pkg, atomically: true, encoding: .utf8)
    steps.append(AgentStep(kind: .result, title: "工具结果", detail: pkg.path))
    ok(!DSHArtifactScanner.scan(steps: steps, since: since).contains(pkg),
       "site-packages 里的 .py 不算交付物（装包的副产物）")
    ok(DSHArtifactScanner.isDependencyPath("/x/node_modules/a/index.js"), "node_modules 也算依赖目录")
    ok(!DSHArtifactScanner.isDependencyPath("/tmp/pelican.svg"), "普通路径不误判")

    print("-- 魔数识别")
    func magicFile(_ name: String, _ bytes: [UInt8]) -> URL {
        let u = tmp.appendingPathComponent(name)
        try? Data(bytes).write(to: u)
        return u
    }
    ok(DSHArtifactScanner.isRealImage(magicFile("a.jpg", [0xFF, 0xD8, 0xFF, 0xE0])), "JPEG")
    ok(DSHArtifactScanner.isRealImage(magicFile("a.gif", Array("GIF89a".utf8))), "GIF")
    ok(DSHArtifactScanner.isRealImage(
        magicFile("a.webp", Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8))), "WEBP")
    ok(!DSHArtifactScanner.isRealImage(magicFile("a.bmp", Array("\u{0}\u{0}".utf8))), "空文件不算图")

    // 去重：同一个文件在参数和结果里各出现一次，只报一次
    steps.append(AgentStep(kind: .result, title: "工具结果", detail: "saved \(img.path)"))
    let dedup = DSHArtifactScanner.scan(steps: steps, since: since)
    eq(dedup.filter { $0.lastPathComponent == "shot.png" }.count, 1, "重复出现的路径只报一次")

    // 同一个文件的两种写法（符号链接 vs realpath）也算同一个。
    // 这不是构造出来的边界：dsh 的 fs 工具回报 `/private/tmp/x`，
    // 模型答复里写 `/tmp/x`，实测一次任务就出现「同一张图报两遍」。
    var alias: [AgentStep] = [
        AgentStep(kind: .result, title: "工具结果", detail: "Created \(img.path)"),
        AgentStep(kind: .answer, title: "答复", detail: "已写入 /private\(img.path)"),
    ]
    let aliasFound = DSHArtifactScanner.scan(steps: alias, since: since)
    eq(aliasFound.count, 1, "符号链接路径与 realpath 归一化后只报一次")
    alias.append(AgentStep(kind: .answer, title: "答复", detail: "还有 \(doc.path)"))
    eq(DSHArtifactScanner.scan(steps: alias, since: since).count, 2, "归一化去重不影响别的文件")

    // 数量上限：任务写得长时不能把整个桌面糊到界面上
    for i in 0..<20 { _ = touchImage("n\(i).png") }
    var many: [AgentStep] = []
    for i in 0..<20 { many.append(AgentStep(kind: .answer, title: "答复", detail: "\(tmp.path)/n\(i).png")) }
    eq(DSHArtifactScanner.scan(steps: many, since: since).count, 12, "最多 12 个（默认上限）")

    // 图片判定
    ok(DSHArtifactScanner.isImage(URL(fileURLWithPath: "/x/a.PNG")), "大写后缀也认得出是图")
    ok(!DSHArtifactScanner.isImage(URL(fileURLWithPath: "/x/a.md")), "md 不是图")
}

print("\n== 生图工具（generate_image） ==")
do {
    let defs = AgentTools.definitions
    let gi = defs.first { ($0["function"] as? [String: Any])?["name"] as? String == "generate_image" }
    ok(gi != nil, "工具清单里有 generate_image")

    let fn = gi?["function"] as? [String: Any]
    let params = fn?["parameters"] as? [String: Any]
    let required = params?["required"] as? [String] ?? []
    eq(required, ["prompt"], "prompt 是唯一必填项")
    let props = params?["properties"] as? [String: Any] ?? [:]
    ok(props["path"] != nil, "能指定输出路径（交付物卡片靠路径定位产物）")
    ok(props["seed"] != nil, "能固定种子（同一提示词可复现）")
    ok(props["negative"] != nil, "支持反向提示词")

    // 这条描述是被实测错误逼出来的：没有它，agent 会 curl 网图再 PIL 放大。
    let desc = fn?["description"] as? String ?? ""
    ok(desc.contains("curl"), "描述里点名禁止 curl 下载网图")
    ok(desc.contains("1–4 分钟") || desc.contains("1-4 分钟"), "提前说明这一步很慢，避免模型中途放弃")


    // 没注入执行器：必须明确失败并说清缺什么，不能静默返回成功
    AgentExecutor.imageRunner = nil
    let r1 = await AgentExecutor.execute(ToolCall(name: "generate_image", arguments: ["prompt": "x"]))
    eq(r1.ok, false, "运行时缺席时失败")
    ok(r1.output.contains("sd-cli"), "失败原因指向缺 sd-cli，而不是含糊的「未知错误」")

    // 注入后：参数原样转发
    var got: [String: String] = [:]
    AgentExecutor.imageRunner = { a in
        got = a
        return ToolResult(name: "generate_image", ok: true, output: "ok")
    }
    let r2 = await AgentExecutor.execute(
        ToolCall(name: "generate_image", arguments: ["prompt": "cat", "width": "512"]))
    eq(r2.ok, true, "注入执行器后成功")
    eq(got["prompt"], "cat", "prompt 原样转发")
    eq(got["width"], "512", "宽高原样转发")
    AgentExecutor.imageRunner = nil

    // 其它工具不受影响（异步改造后仍要按名字分派）
    let r3 = await AgentExecutor.execute(ToolCall(name: "list_dir", arguments: ["path": "/tmp"]))
    eq(r3.ok, true, "改 async 后其它工具照常工作")
}

print("\n== 引擎枚举 ==")
do {
    eq(AgentEngine.allCases.count, 2, "两套引擎")
    eq(AgentEngine.builtin.label, "内置", "内置标签")
    eq(AgentEngine.dsh.label, "DeepSeek Harness", "dsh 标签")
    ok(AgentEngine.dsh.hint.contains("子代理"), "dsh 的说明提到子代理")
    eq(AgentEngine(rawValue: "dsh"), .dsh, "rawValue 可反解（用于持久化）")
}


print("\n== 科研检索说明（DSHResearch） ==")
do {
    let h = DSHResearch.hint()
    ok(h.contains("web_fetch"), "指向 web_fetch（web_search 本机没凭据）")
    ok(h.contains("401"), "写明 401 的原因，避免它反复重试网页搜索")
    ok(h.contains("export.arxiv.org") && h.contains("api.crossref.org")
       && h.contains("api.semanticscholar.org"), "三个免凭据的学术接口都给了")
    ok(h.contains("https"), "要求 https（http 会跨域重定向失败，实测过）")
    ok(h.contains("DOI") || h.contains("arXiv id"), "要求每条带可点开标识")
    ok(h.contains("编造"), "明确禁止编造引用")
    ok(!h.contains("任务："), "不带任务位（任务位由生图那段/调用方给，避免两段说明抢同一个标记）")
    // 覆盖层：沙箱收紧 + approval 保持 never（SDK 无法回话，设 ask 会卡死）
    let y = DSHClient.patchYAML(model: "m", sessionsRoot: "/tmp/s", cwd: "/tmp/w")

    ok(y.contains("policy: never"), "approval 保持 never，避免需要批准时卡死")
    ok(!y.contains("sandbox-policy"), "覆盖层不碰沙箱（macOS 27 上 sandbox-exec 被禁，非 full 模式启动即断）")
    ok(y.contains("- id: approval"), "按插件 id 打 approval 补丁")
    // 环境：不设 DSH_PERMISSION_MODE，否则启动失败
    let env = DSHClient.environment(for: BackendEndpoint(id: "x", label: "oMLX",
        kind: .openAICompat, baseURL: "http://127.0.0.1:8099", apiKey: "k"))
    ok(env["DSH_PERMISSION_MODE"] == nil, "不设 DSH_PERMISSION_MODE（设了会 SANDBOX_UNAVAILABLE 直接断）")
    ok(y.contains("root: /tmp/s"), "会话根仍按参数写入（原有行为没被破坏）")

    // 沙箱收紧没能落地：macOS 27 上 sandbox-exec 被禁（sandbox_apply: Operation not permitted），
    // 任何非 full-access 模式都让 dsh 启动即断。所以补丁里不该再出现 sandbox-policy，
    // 下面那条「覆盖层不碰沙箱」的断言就是防有人再把它加回来。
    ok(!y.contains("workspaceRoot"), "补丁不写 workspaceRoot（沙箱这条路走不通，见上面的取舍）")
    ok(DSHClient.yamlScalar(#"/Users/a b/x"#) == #""/Users/a b/x""#, "含空格路径被引号包住")
    ok(DSHClient.yamlScalar(#"a"b"#) == #""a\"b""#, "双引号被转义")

}

print("\n===== \(pass) 通过 / \(fail) 失败 =====")
if fail > 0 { exit(1) }
