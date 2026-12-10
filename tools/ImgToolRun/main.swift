import Foundation

// 直接调用智能体用的生图执行器（不经过模型），验证的是执行器本身：
// 挑模型、拼参数、起 sd-cli、把产物搬到指定路径、把绝对路径回报出来。
//
// 用法：
//   MM_IMGGEN_MODEL=moss-sft-uncensored-merged-q8 build/tools/imagent \
//     "a rainy campus library" /tmp/agent-img/out.png 512 8
//
// 参数顺序：prompt 路径 [边长] [步数]

let args = Array(CommandLine.arguments.dropFirst())

// 自检模式：只查注入文案与脚本形状，不碰磁盘上的权重。
// 放这里而不是 tools/DSHTests，是因为 Agent 层刻意不依赖 ImageGen.swift
// （否则 dsh 桥的测试单元要把 SwiftUI 一起拖进来），而文案恰恰住在 ImageGen 里。
if args.first == "--selftest" {
    var pass = 0, fail = 0
    func ok(_ c: Bool, _ name: String) {
        if c { pass += 1; print("  ok   \(name)") } else { fail += 1; print("  FAIL \(name)") }
    }
    let hint = ImgAgentTool.cliHint("/tmp/a b/img")
    ok(hint.contains("\"/tmp/a b/img\""), "示例命令给路径加引号（漏引号实测 exit 127）")
    ok(hint.contains("image-generation"), "点名禁用云端 image-generation 技能（实测它先跑去调那个）")
    ok(hint.contains("README"), "禁止往输出目录写 README / 日志（实测混进假交付物）")
    // 占位 png 是它连写两轮的习惯动作。规则从列表里挪到命令正下方、并给出代价，
    // 是因为列表里的第 3 条压不住它——紧贴命令的位置更有效。
    ok(hint.contains("不需要预先占位"), "把「别预建占位 png」放在命令正下方，而不是藏在规则列表里")
    ok(hint.contains("curl"), "仍然禁止 curl 下网图")
    ok(hint.contains("-W 512") && hint.contains("--steps 8"), "示例用小图低步数，降低超时风险")
    ok(hint.contains("任务："), "提示末尾留出任务位（否则外部引擎可能把说明当任务）")

    // 启动器的路径不能含空格：dsh 会把示例命令重构出来、漏引号就 exit 127。
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    ok((home + "/.mindmodel/bin/mindmodel-imggen").contains(" ") == false,
       "启动器落点不含空格")
    print("===== \(pass) 通过 / \(fail) 失败 =====")
    exit(fail == 0 ? 0 : 1)
}

// 诊断模式：只打印给外部智能体（dsh）用的命令与提示，不真的出图。
// 这条路径出问题时症状是「agent 又去 curl 网图了」，得能单独检查脚本本身。
if args.first == "--install" {
    if let p = ImgAgentTool.installCLI() {
        print("命令：\(p)")
        print("--- 内容 ---")
        print((try? String(contentsOfFile: p, encoding: .utf8)) ?? "（读不出来）")
        print("--- 注入的提示 ---")
        print(ImgAgentTool.cliHint(p))
        exit(0)
    }
    print("装不出来：没有齐全的权重或找不到 sd-cli")
    exit(1)
}
guard args.count >= 2 else {
    print("用法: imagent \"prompt\" /abs/out.png [size] [steps]")
    exit(2)
}
var a: [String: String] = ["prompt": args[0], "path": args[1]]
if args.count >= 3 { a["width"] = args[2]; a["height"] = args[2] }
if args.count >= 4 { a["steps"] = args[3] }
print("模型选择入口：\(ImgAgentTool.pickModel(nil)?.id ?? "（没有齐全的权重）")")

let r = await ImgAgentTool.run(a)
print(r.ok ? "成功" : "失败")
print(r.output)
exit(r.ok ? 0 : 1)
