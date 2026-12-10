import Foundation

// 用 Swift 侧的 DSHClient 跑一个真实任务，把事件流打到终端。
//
// 存在的意义：probe.mjs 验证的是「协议通不通」，这个验证的是**桥接代码对不对**。
// 两者不能互相替代——探针是 JS 写的，桥是 Swift 写的，中间那层（帧判别、
// 事件映射、YAML 生成、环境拼装）任何一处错，都会在 App 里表现为
// 「点了开始，界面没反应」或「工具调用看不到结果」。
//
// 用法：
//   DSH_BASE=http://127.0.0.1:8099/v1 DSH_KEY=<key> \
//   build/tools/dshrun "看看当前目录有几个文件"
//
// 环境变量：DSH_BASE / DSH_KEY / DSH_MODEL / DSH_CWD / DSH_BIN / DSH_NODE

let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else {
    print("用法: dshrun \"任务\"   （或用 DSH_MODEL / DSH_BASE / DSH_KEY 指定模型与端点）")
    exit(2)
}
// `--hint` 只打印 App 会注入到任务前的那段环境说明，便于命令行复核文案本身，
// 也让 CLI 验证与 App 里真正跑的路径保持一致（否则「命令行通、App 不通」无从排查）。
if args.first == "--hint" {
    print(DSHResearch.hint(), terminator: "")
    exit(0)
}
let task = args.joined(separator: " ")
let env = ProcessInfo.processInfo.environment
let model = env["DSH_MODEL"] ?? "qwen3-30b-a3b"
let cwd = env["DSH_CWD"] ?? FileManager.default.currentDirectoryPath

guard let loc = DSHLocation.discover() else {
    print("没找到 dsh：先装 Node，再试 npx @deepseek-ai/dsh --version")
    exit(2)
}

// 端点：默认指向 oMLX 的 8099；key 从 oMLX 配置文件里读，省得每次手抄
var key = env["DSH_KEY"] ?? ""
if key.isEmpty {
    let p = NSHomeDirectory() + "/.omlx/settings.json"
    if let d = FileManager.default.contents(atPath: p),
       let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let auth = o["auth"] as? [String: Any],
       let k = auth["api_key"] as? String {
        key = k
    }
}
let ep = BackendEndpoint(id: "cli", label: "oMLX", kind: .openAICompat,
                         baseURL: env["DSH_BASE"] ?? "http://127.0.0.1:8099", apiKey: key)

let sessionsRoot = NSTemporaryDirectory() + "mm-dsh-cli-sessions"
let patch: String
do {
    patch = try DSHClient.writePatch(model: model, sessionsRoot: sessionsRoot, cwd: cwd)
} catch {
    print("写覆盖层失败：\(error.localizedDescription)")
    exit(2)
}

print("dsh \(loc.version) · profile \(loc.profile)")
print("模型 \(model) · 端点 \(ep.normalizedBase) · 目录 \(cwd)")
print("---")

let client = DSHClient(location: loc, cwd: cwd, patchPath: patch,
                       env: DSHClient.environment(for: ep))
client.currentModel = model
do {
    try client.start()
} catch {
    print("启动失败：\(error.localizedDescription)")
    exit(2)
}

let done = DispatchSemaphore(value: 0)
var answer = ""
var steps: [AgentStep] = []
let t0 = Date()

client.run(task: task, sessionId: "cli-" + UUID().uuidString.lowercased()) { u in
    switch u {
    case .ready(let v):
        print("[就绪] runtime \(v)  (+\(String(format: "%.2f", Date().timeIntervalSince(t0)))s)")
    case .step(let s):
        steps.append(s)
        let tag: String
        switch s.kind {
        case .thought: tag = "思考"
        case .tool:    tag = "工具"
        case .result:  tag = "结果"
        case .answer:  tag = "答复"; answer = s.detail
        }
        print("[\(tag)] \(s.title)")
        for line in s.detail.split(separator: "\n", omittingEmptySubsequences: false) {
            print("       \(line)")
        }
    case .status(let st):
        print("[状态] \(st)")
    case .plan(let active):
        print("[计划] \(active ? "进入计划模式" : "退出计划模式")")
    case .todos(let list):
        let done = list.filter { $0.status == "completed" }.count
        print("[待办] \(done)/\(list.count)")
        for t in list { print("       \(t.label) · \(t.content)") }
    case .child(let id, let status):
        print("[子代理] \(String(id.prefix(8))) → \(status)")
    case .finished(let ok, let msg):
        print("---")
        print(ok ? "结束：\(msg)" : "失败：\(msg)")
        print("最终答复：\(answer.isEmpty ? "（无）" : answer)")
        print("耗时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        // 交付物：界面上的「交付物」卡片就是靠这一步扫出来的。
        // 在 CLI 里同样打出来，才能在不打开 GUI 的情况下核对扫描规则。
        let arts = DSHArtifactScanner.scan(steps: steps, since: t0, limit: 20)
        print("交付物 \(arts.count) 个")
        for u in arts { print("       \(DSHArtifactScanner.isImage(u) ? "图" : "文件") · \(u.path)") }
        done.signal()
    }
}

if done.wait(timeout: .now() + 600) == .timedOut {
    print("超时（600s）")
    client.stop()
    exit(3)
}
client.stop()
