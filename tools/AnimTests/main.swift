import Foundation

// 动画链路的自检。
//
//   build/tools/animtests --selftest          断言纯逻辑（不渲染、不联网）
//   build/tools/animtests <svg> [选项]        真跑一遍（等价于 mm-anim）
//
// 为什么纯逻辑要单独测：这条命令由**模型**拼参数调用，它不会读 --help。
// 参数解析错一次、命名错一次，表现都是「命令跑完了但产物找不到」。

if CommandLine.arguments.dropFirst().first == "--selftest" {
    var pass = 0, fail = 0
    func ok(_ c: Bool, _ what: String) {
        if c { pass += 1; print("  ok   \(what)") } else { fail += 1; print("  FAIL \(what)") }
    }
    func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
        if a == b { pass += 1; print("  ok   \(what)") }
        else { fail += 1; print("  FAIL \(what)  期望 \(b) 实际 \(a)") }
    }

    print("== 帧计划 ==")
    let t48 = Animation.frameTimes(duration: 4, fps: 12)
    eq(t48.count, 48, "4 秒 12fps = 48 帧")
    eq(t48.first, 0, "第一帧在 0 秒")
    ok(t48.last! < 4.0, "最后一帧不到 4 秒（含终点会让 GIF 首尾各停一帧、循环时一顿）")
    ok(abs(t48[1] - 4.0 / 48) < 1e-9, "帧间隔 = duration / 帧数")
    eq(Animation.frameTimes(duration: 4, fps: 12).count, t48.count, "同样的参数帧数稳定")
    eq(Animation.frameTimes(duration: 1, fps: 0).count, 1, "fps 非法也不崩，退化成 1 帧")

    print("== viewBox ==")
    eq(Animation.viewBox(of: "<svg viewBox=\"0 0 800 600\"></svg>")?.w ?? 0, 800, "读到宽")
    eq(Animation.viewBox(of: "<svg viewBox='0 0 1920 1080'></svg>")?.h ?? 0, 1080, "单引号也读")
    ok(Animation.viewBox(of: "<svg width=\"10\"></svg>") == nil, "没有 viewBox 返回 nil，交给默认值")

    print("== 尺寸自适应 ==")
    var o = Animation.Options(svg: URL(fileURLWithPath: "/tmp/a.svg"),
                              outDir: URL(fileURLWithPath: "/tmp"))
    eq(o.resolvedSize(viewBox: (800, 600)).w, 800, "默认按 viewBox 宽")
    eq(o.resolvedSize(viewBox: (800, 600)).h, 600, "默认按 viewBox 等比高")
    eq(o.resolvedSize(viewBox: (1920, 1080)).w, 1920, "viewBox 更大就按原始尺寸，不擅自缩")
    o.width = 400
    let s2 = o.resolvedSize(viewBox: (800, 600))
    eq(s2.h, 300, "只给宽时按比例算高")
    o.width = 0; o.height = 512
    eq(o.resolvedSize(viewBox: nil).w, 800, "什么都没给时退回 800")

    print("== 有没有动画 ==")
    ok(Animation.hasAnimation("<svg><circle><animate attributeName=\"r\"/></circle></svg>"),
       "SMIL animate 认得出")
    ok(Animation.hasAnimation("<svg><g><animateTransform type=\"rotate\"/></g></svg>"),
       "animateTransform 认得出")
    ok(Animation.hasAnimation("<svg><style>.a{animation: spin 2s}</style></svg>"),
       "CSS animation 认得出")
    ok(!Animation.hasAnimation("<svg><circle r=\"5\"/></svg>"),
       "静态 SVG 判为没有动画（会如实提示，不假装成功）")

    print("== 关联工具定位 ==")
    ok(Animation.browserPath(paths: ["/nope/Chrome"]) == nil, "一个都不存在时返回 nil")
    ok(Animation.browserPath(paths: ["/nope/Chrome", "/bin/sh"]) == "/bin/sh",
       "存在可执行的就返回它")
    ok(Animation.ffmpegPath() != nil, "本机找得到 ffmpeg（找不到时这条会红，属正常）")

    print("== 参数解析 ==")
    let a = Animation.parse(["--svg", "/tmp/p.svg", "--duration", "3", "--fps", "24", "--no-mp4"])
    eq(a?.options.duration ?? 0, 3, "--duration 生效")
    eq(a?.options.fps ?? 0, 24, "--fps 生效")
    ok(a?.options.wantMP4 == false, "--no-mp4 生效")
    ok(a?.options.wantGIF == true, "GIF 默认开着")
    eq(a?.options.outDir.path, "/tmp", "没给 --out 时落在 SVG 同目录")
    eq(a?.options.svg.path, "/tmp/p.svg", "展开了 ~ 与相对路径")

    let b = Animation.parse(["--svg", "~/x/y.svg", "--out", "/tmp/o"])
    eq(b?.options.svg.path, NSHomeDirectory() + "/x/y.svg", "~ 展开")
    eq(b?.options.outDir.path, "/tmp/o", "--out 生效")

    ok(Animation.parse([]) == nil, "没给 --svg 返回 nil（不该猜一个路径出来）")
    ok(Animation.parse(["--duration", "3"]) == nil, "只给时长也不猜")
    ok(Animation.parse(["--svg", "/tmp/p.svg", "--fps", "9999"])?.options.fps == 12,
       "离谱帧率被拒，保留默认（而不是渲染 9999 帧把人等死）")
    ok(Animation.parse(["--svg", "/tmp/p.svg", "--duration", "-1"])?.options.duration == 4,
       "负时长被拒")
    ok(Animation.parse(["--svg", "/tmp/p.svg", "--nonsense"])?.options.svg.path == "/tmp/p.svg",
       "未知参数忽略，不因一个拼写错误整条命令不可用")
    ok(Animation.parse(["--help"])?.wantsHelp == true, "--help 可识别")

    print("== 播放页 ==")
    let html = Animation.playerHTML(svg: "<svg viewBox=\"0 0 10 10\"></svg>")
    ok(html.contains("pauseAnimations"), "先暂停动画（不暂停的话每次截到的相位不可控）")
    ok(html.contains("setCurrentTime"), "再 seek 到指定时间")
    ok(html.contains("<svg"), "SVG 原样内联，不去引外部文件")

    print("== 用法与注入文案 ==")
    ok(Animation.usage.contains("--svg"), "用法里有 --svg")
    ok(Animation.usage.contains("Chrome"), "用法里说明抽帧依赖 Chrome")
    ok(Animation.usage.contains("ffmpeg"), "用法里说明合成依赖 ffmpeg")
    let hint = Animation.agentHint("/Users/x/.mindmodel/bin/mindmodel-anim")
    ok(hint.contains("mindmodel-anim --svg"), "给模型的说明里直接给命令形状")
    ok(hint.contains("SMIL"), "说明必须有 SMIL 才有动画")
    ok(hint.contains("pip install"), "明确禁止自己装渲染库（实测会污染交付物）")
    ok(!hint.contains("任务："), "不带任务位，避免和生图那段抢同一个标记")

    print("== 启动器 ==")
    let tmp = NSTemporaryDirectory() + "mm-anim-launcher-\(UUID().uuidString)"
    if let p = Animation.installCLI(binary: "/Applications/X.app/Contents/MacOS/mm-anim") {
        ok(FileManager.default.isExecutableFile(atPath: p), "启动器可执行")
        ok(!p.contains(" "), "落点路径不含空格（dsh 重构命令会漏引号，含空格就 exit 127）")
        let body = (try? String(contentsOfFile: p, encoding: .utf8)) ?? ""
        ok(body.contains("exec \"/Applications/X.app/Contents/MacOS/mm-anim\""),
           "启动器 exec 到随包的 mm-anim（带引号）")
        try? FileManager.default.removeItem(atPath: p)
    } else {
        ok(false, "installCLI 应能写出启动器")
    }
    ok(Animation.installCLI(binary: nil) == nil, "找不到随包二进制时不写启动器（免得留个坏命令）")
    _ = tmp

    print("===== \(pass) 通过 / \(fail) 失败 =====")
    exit(fail == 0 ? 0 : 1)
}

// MARK: 真跑

exit(Animation.main(Array(CommandLine.arguments.dropFirst())))
