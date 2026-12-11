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
// `--patch` 打印覆盖层正文。给 make-test 用：YAML 缩进错一格，
// dsh 会拒掉整份覆盖层并退回用户设置（实测踩过一次，界面表现是「点了没反应」）。
// 所以每次测试都把它过一遍真正的 YAML 解析器，而不是靠肉眼看缩进。
// `--validate-patch` 把生成的覆盖层交给 dsh 自己的 YAML 解析器过一遍。
// 为什么用 dsh 解析而不是本机找个 yaml 库：它才是真正的判官——
// 缩进错一格，dsh 报 `YAMLException: bad indentation` 并**丢掉整份覆盖层**，
// 然后退回用户设置。界面上的表现只是「点了开始没反应」，看不出是补丁坏了。
if args.first == "--validate-patch" {
    guard let loc = DSHLocation.discover() else {
        print("跳过：本机没找到 dsh")
        exit(0)
    }
    let local = BackendEndpoint(id: "l", label: "Ollama", kind: .ollamaNative,
                                baseURL: "http://127.0.0.1:11434", apiKey: "")
    let body = DSHClient.patchYAML(model: "qwen25-3b-q4km:latest",
                                   sessionsRoot: "/tmp/mm-sessions", cwd: "/tmp/mm-work",
                                   skillsDir: "/tmp/mm-skills",
                                   disableThinking: true)
    let tmp = NSTemporaryDirectory() + "mm-patch-validate.yml"
    try? body.write(toFile: tmp, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: loc.node)
    p.arguments = [loc.binJS, "--profile", loc.profile, "--patch", tmp, "--dump-config"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch {
        print("跑不起来 dsh：\(error.localizedDescription)")
        exit(1)
    }
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    p.waitUntilExit()
    var bad = 0
    if p.terminationStatus != 0 {
        print("  FAIL dsh 拒绝这份覆盖层（退出码 \(p.terminationStatus)）")
        if let line = out.split(separator: "\n").first(where: { $0.contains("YAMLException") }) {
            print("       \(line)")
        }
        bad += 1
    } else {
        print("  ok   覆盖层被 dsh 接受（退出码 0）")
    }
    for (needle, what) in [("thinking: disabled", "thinking 关掉生效"),
                           ("customSkillDirs", "技能目录生效"),
                           ("catalogDescriptionMaxLength: 120", "简介上限生效")] where !out.contains(needle) {
        print("  FAIL 合成后的配置里看不到「\(what)」")
        bad += 1
    }
    if bad == 0 { print("  ok   三项配置都进了合成树") }
    print("===== \(bad == 0 ? "1" : "0") 通过 / \(bad) 失败 =====")
    exit(bad == 0 ? 0 : 1)
}

// `--anim-cli` 打印动画命令的解析结果。给排查用：
// 「App 里有、命令行没有」这种落差，靠这一行就能定位是哪一层没找到。
if args.first == "--anim-cli" {
    if let cli = Animation.installCLI() {
        print("动画命令：\(cli)")
        print("随包二进制：\(Animation.bundledBinary() ?? "（没找到）")")
        exit(0)
    }
    print("没装成：找不到随包的 mm-anim（bundledBinary 返回 nil）")
    exit(1)
}

if args.first == "--patch" {
    let local = BackendEndpoint(id: "l", label: "Ollama", kind: .ollamaNative,
                                baseURL: "http://127.0.0.1:11434", apiKey: "")
    print(DSHClient.patchYAML(model: "qwen25-3b-q4km:latest",
                              sessionsRoot: "/tmp/mm-sessions", cwd: "/tmp/mm-work",
                              skillsDir: "/tmp/mm-skills",
                              disableThinking: true),
          terminator: "")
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
    patch = try DSHClient.writePatch(model: model, sessionsRoot: sessionsRoot, cwd: cwd,
                                     disableThinking: DSHClient.disableThinking(for: ep, model: model))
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

// 与 App 里真正跑的路径保持一致：同样拼这几段环境说明。
// 不一致的话会重演「命令行通、App 不通」——那正是这个工具当初存在的理由。
// 注意 ImgAgentTool 在 ImageGen.swift 里，DSHRun 没链那个文件，
// 所以生图那段说明在这里**故意缺失**（CLI 只验协议与动画命令，不验生图）。
var dispatched = DSHResearch.hint()
if let anim = Animation.installCLI() {
    dispatched += Animation.agentHint(anim)
    print("（已注入动画说明：\(anim)）")
}
dispatched += task

client.run(task: dispatched, sessionId: "cli-" + UUID().uuidString.lowercased()) { u in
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
