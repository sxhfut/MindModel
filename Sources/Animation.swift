import Foundation

/// 把会动的 SVG 变成能发出去的动画文件（GIF / MP4）。
///
/// 为什么这条路，而不是「接一个视频扩散模型」：
/// 本机的生图运行时（`sd-cli`）只能出**静态**图，没有视频模型权重。
/// 但「动画」这个需求在科研与汇报里出现得很多——示意图、机理演示、
/// 流程走位、徽标动效——这些用矢量动画完全够，而且更清楚、体积极小。
/// 所以链路是：模型写 SMIL 动画 SVG → 这里逐帧渲染 → ffmpeg 合成。
///
/// 为什么抽帧用外部浏览器而不是应用内 WebKit：
/// WKWebView 的 `takeSnapshot` 只能在主线程、要跑 runloop，和「智能体在后台
/// 跑长任务」这件事天然冲突；而 Chrome/Edge 的 headless 能一次性
/// 「seek 到某个时间点并截图」，不需要维持会话。代价是要装浏览器，
/// 找不到就明确报错，而不是静默出一张静态图。
///
/// 这个文件只用 Foundation：它同时被编译进 App 和独立的 `mm-anim` 命令行，
/// 后者是智能体真正调用的那个（见 `installCLI`）。
enum Animation {

    // MARK: 参数与结果

    struct Options {
        var svg: URL
        var outDir: URL
        var duration: Double = 4
        var fps: Int = 12
        /// 0 表示按 SVG 的 viewBox 自适应
        var width: Int = 0
        var height: Int = 0
        var wantGIF = true
        var wantMP4 = true

        func resolvedSize(viewBox: (w: Double, h: Double)?) -> (w: Int, h: Int) {
            if width > 0 && height > 0 { return (width, height) }
            if let vb = viewBox, vb.w > 0, vb.h > 0 {
                let w = width > 0 ? width : Int(vb.w.rounded())
                let h = height > 0 ? height : Int((Double(w) * vb.h / vb.w).rounded())
                return (w, h)
            }
            return (width > 0 ? width : 800, height > 0 ? height : 600)
        }
    }

    struct Result {
        var gif: URL?
        var mp4: URL?
        var frames: Int
        var size: (w: Int, h: Int)
        /// 给人看的一句话（含「没检测到动画」这类如实提示）
        var note: String
    }

    enum Failure: LocalizedError {
        case noBrowser
        case noFFmpeg
        case badSVG(String)
        case renderFailed(String)

        var errorDescription: String? {
            switch self {
            case .noBrowser:
                return "没找到能离屏截图的浏览器。装 Chrome / Edge / Chromium 任一个即可（抽帧靠它的 headless 模式）。"
            case .noFFmpeg:
                return "没找到 ffmpeg，合成不了 GIF/MP4。装一个：brew install ffmpeg"
            case .badSVG(let why):
                return "SVG 读不了：\(why)"
            case .renderFailed(let why):
                return "抽帧失败：\(why)"
            }
        }
    }

    // MARK: 帧计划

    /// 均匀分布在 [0, duration) 上——**不含终点**。
    /// 含终点会让 GIF 首尾各停一帧，循环时看得出来一顿；
    /// 4 秒 48 帧的正确末尾是 3.9167，不是 4.0。
    static func frameTimes(duration: Double, fps: Int) -> [Double] {
        let n = max(1, Int((duration * Double(max(1, fps))).rounded()))
        guard n > 1 else { return [0] }
        return (0..<n).map { Double($0) * duration / Double(n) }
    }

    /// 从 viewBox 里读原始尺寸。读不到就交给调用方用默认值。
    static func viewBox(of svg: String) -> (w: Double, h: Double)? {
        guard let r = svg.range(of: "viewBox=\"") ?? svg.range(of: "viewBox='") else { return nil }
        let rest = svg[r.upperBound...]
        guard let end = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        let parts = rest[..<end].split(whereSeparator: { $0 == " " || $0 == "," })
        guard parts.count == 4, let w = Double(parts[2]), let h = Double(parts[3]),
              w > 0, h > 0 else { return nil }
        return (w, h)
    }

    /// SVG 里到底有没有动画。没有的话仍然可以出片（一张静图循环），
    /// 但那不是用户要的东西，必须如实说一句，不能假装成功。
    static func hasAnimation(_ svg: String) -> Bool {
        svg.contains("<animate") || svg.contains("<set") || svg.contains("@keyframes")
            || svg.contains("animation:") || svg.contains("animateTransform")
    }

    // MARK: 外部工具

    /// 会自己截图的浏览器。
    ///
    /// 选 Chrome 系是因为 `--headless --screenshot` 一行就能「加载 + 到点截图 + 退出」，
    /// 而且能通过 URL 参数把 `setCurrentTime(t)` 传进去（见 `playerHTML`）。
    /// Safari 没有等价的命令行截图；wkhtmltoimage 又不跑 SMIL。
    static let browserCandidates = [
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
    ]

    static func browserPath(paths: [String] = browserCandidates) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func ffmpegPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/opt/anaconda3/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ]
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return p
        }
        // PATH 里可能有别的（nix / asdf / 用户自编译）
        if let env = ProcessInfo.processInfo.environment["PATH"] {
            for dir in env.split(separator: ":") {
                let p = String(dir) + "/ffmpeg"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    // MARK: 播放页

    /// 抽帧用的包装页。
    ///
    /// 关键在最后那段脚本：`pauseAnimations()` + `setCurrentTime(t)`。
    /// 只 pause 不 seek 的话，headless 每次截到的都是「加载后已经跑了多少算多少」，
    /// 帧与帧之间的相位不可控，合出来的动画会抖。
    static func playerHTML(svg: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><style>
        html,body{margin:0;padding:0;background:#fff;overflow:hidden}
        svg{display:block}
        </style></head><body>
        \(svg)
        <script>
        (function(){
          var q = new URLSearchParams(location.search).get('t');
          var t = parseFloat(q !== null ? q : (location.hash ? location.hash.slice(1) : '0'));
          if (isNaN(t)) t = 0;
          var svg = document.querySelector('svg');
          if (!svg) return;
          if (svg.pauseAnimations) svg.pauseAnimations();
          if (svg.setCurrentTime) svg.setCurrentTime(t);
          document.documentElement.setAttribute('data-seeked', '1');
        })();
        </script>
        </body></html>
        """
    }

    // MARK: 主流程

    static func render(_ o: Options,
                       browser: String? = Animation.browserPath(),
                       ffmpeg: String? = Animation.ffmpegPath(),
                       log: (String) -> Void = { _ in }) throws -> Result {
        guard let svgText = try? String(contentsOf: o.svg, encoding: .utf8) else {
            throw Failure.badSVG(o.svg.lastPathComponent)
        }
        guard browser != nil else { throw Failure.noBrowser }
        if o.wantGIF || o.wantMP4 {
            guard ffmpeg != nil else { throw Failure.noFFmpeg }
        }

        let size = o.resolvedSize(viewBox: viewBox(of: svgText))
        let times = frameTimes(duration: o.duration, fps: o.fps)
        log("动画：\(times.count) 帧 / \(o.fps) fps / \(String(format: "%.1f", o.duration))s，输出 \(size.w)×\(size.h)")

        let fm = FileManager.default
        let work = o.outDir.appendingPathComponent(".mm-anim-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let page = work.appendingPathComponent("player.html")
        try playerHTML(svg: svgText).write(to: page, atomically: true, encoding: .utf8)

        // 逐帧截图
        var frames: [URL] = []
        for (i, t) in times.enumerated() {
            let out = work.appendingPathComponent(String(format: "f%04d.png", i))
            let ok = shot(browser: browser!, page: page, time: t,
                          width: size.w, height: size.h, out: out)
            guard ok, fm.fileExists(atPath: out.path) else {
                throw Failure.renderFailed("第 \(i + 1) 帧没截出来（t=\(String(format: "%.3f", t))s）")
            }
            frames.append(out)
            if i % 12 == 0 || i == times.count - 1 {
                log("  截帧 \(i + 1)/\(times.count)")
            }
        }

        // 合成
        let stem = o.svg.deletingPathExtension().lastPathComponent
        var gif: URL?, mp4: URL?
        if o.wantGIF {
            let g = o.outDir.appendingPathComponent(stem + ".gif")
            try compose(ffmpeg: ffmpeg!, frames: frames, fps: o.fps, size: size, to: g, gif: true)
            gif = g
            log("GIF：\(g.path)")
        }
        if o.wantMP4 {
            let m = o.outDir.appendingPathComponent(stem + ".mp4")
            try compose(ffmpeg: ffmpeg!, frames: frames, fps: o.fps, size: size, to: m, gif: false)
            mp4 = m
            log("MP4：\(m.path)")
        }

        var note = "\(times.count) 帧 / \(o.fps) fps / \(String(format: "%.1f", o.duration))s"
        if !hasAnimation(svgText) {
            note += "。注意：这份 SVG 里没有 SMIL/CSS 动画，产物是一张静图在循环"
        }
        return Result(gif: gif, mp4: mp4, frames: times.count, size: size, note: note)
    }

    /// 截一帧。
    ///
    /// `--virtual-time-budget` 给的是「让页面跑到多久」，不是动画时间——
    /// 动画时间靠 URL 里的 `t` 精确指定。这里给 1500ms 足够加载与执行脚本，
    /// 又不至于让 48 帧等成几分钟（实测每帧约 0.7–0.9 秒）。
    static func shot(browser: String, page: URL, time: Double,
                     width: Int, height: Int, out: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: browser)
        var url = page.absoluteString
        url += "?t=" + String(format: "%.4f", time)
        p.arguments = [
            "--headless=new", "--no-sandbox", "--disable-gpu", "--hide-scrollbars",
            "--window-size=\(width),\(height)",
            "--screenshot=" + out.path,
            "--virtual-time-budget=1500",
            url,
        ]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func compose(ffmpeg: String, frames: [URL], fps: Int,
                        size: (w: Int, h: Int), to out: URL, gif: Bool) throws {
        guard let first = frames.first else { throw Failure.renderFailed("没有帧") }
        let pattern = first.deletingLastPathComponent().path + "/f%04d.png"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        var args = ["-y", "-loglevel", "error", "-framerate", "\(fps)", "-i", pattern]
        if gif {
            // 两遍调色板：直接用默认 256 色调色板，渐变（天空、羽毛）会出现明显色带
            let palette = first.deletingLastPathComponent().path + "/palette.png"
            args += ["-vf", "palettegen=stats_mode=diff", palette]
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()

            let p2 = Process()
            p2.executableURL = URL(fileURLWithPath: ffmpeg)
            p2.arguments = ["-y", "-loglevel", "error", "-framerate", "\(fps)", "-i", pattern,
                            "-i", palette,
                            "-lavfi", "paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle",
                            "-loop", "0", out.path]
            p2.standardOutput = FileHandle.nullDevice
            p2.standardError = FileHandle.nullDevice
            do { try p2.run() } catch { throw Failure.renderFailed("ffmpeg 起不来") }
            p2.waitUntilExit()
            guard p2.terminationStatus == 0 else { throw Failure.renderFailed("GIF 合成失败（ffmpeg 退出 \(p2.terminationStatus)）") }
            return
        }

        args += ["-vf", "scale=\(size.w):\(size.h):flags=lanczos,format=yuv420p",
                 "-c:v", "libx264", "-preset", "medium", "-crf", "20",
                 "-movflags", "+faststart", out.path]
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure.renderFailed("ffmpeg 起不来") }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure.renderFailed("MP4 合成失败（ffmpeg 退出 \(p.terminationStatus)）") }
    }

    // MARK: 命令行

    /// 装一个不含空格的启动器（和生图那个同样理由：dsh 会把示例命令原样
    /// 重构出来，路径里有空格就会漏引号、报 exit 127）。
    static func installCLI(binary: String? = Animation.bundledBinary()) -> String? {
        guard let binary else { return nil }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".mindmodel/bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("mindmodel-anim")
        let body = """
        #!/bin/bash
        # 由 MindModel 自动生成，勿手改（每次跑智能体会重写）。
        exec "\(binary)" "$@"
        """
        guard (try? body.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    /// 随包的 `mm-anim` 可执行文件位置。
    ///
    /// 三个来源都要认：
    /// 1. 与主程序同级（App 里就是 `Contents/MacOS/mm-anim`）；
    /// 2. 自己就是 mm-anim（编译出来的命令行直接跑）；
    /// 3. **向上找 `MindModel.app`** —— 这是给 `build/tools/dshrun` 这类验证工具用的：
    ///    它的同级目录没有 mm-anim，早期版本因此拿不到路径、也就没注入动画说明，
    ///    实测那次 agent 只好自己写 40 帧、自己拼 ffmpeg，跑了 415 秒。
    static func bundledBinary(executable: URL? = nil) -> String? {
        let exe = executable ?? Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let fm = FileManager.default
        let sibling = exe.deletingLastPathComponent().appendingPathComponent("mm-anim")
        if fm.isExecutableFile(atPath: sibling.path) { return sibling.path }
        if exe.lastPathComponent == "mm-anim" { return exe.path }
        var dir = exe.deletingLastPathComponent()
        for _ in 0..<5 {
            let inApp = dir.appendingPathComponent("MindModel.app/Contents/MacOS/mm-anim")
            if fm.isExecutableFile(atPath: inApp.path) { return inApp.path }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return nil
    }

    /// 用法说明。给 `--help` 与错误提示共用，避免两处文案不一致。
    static let usage = """
    用法：mindmodel-anim --svg <文件.svg> [选项]

      --out <目录>        产物落点，默认与 SVG 同目录
      --duration <秒>     动画时长，默认 4
      --fps <整数>        帧率，默认 12
      --width <像素>      输出宽度，默认取 viewBox
      --height <像素>     输出高度，默认按 viewBox 等比
      --gif / --no-gif    是否出 GIF，默认出
      --mp4 / --no-mp4    是否出 MP4，默认出

    说明：本机没有视频扩散模型。要「动」的东西走矢量动画——
    模型写 SMIL 动画 SVG，这里逐帧渲染再合成 GIF/MP4。
    抽帧需要 Chrome/Edge/Chromium 之一，合成需要 ffmpeg。
    """

    struct ParsedArgs {
        var options: Options
        var wantsHelp = false
    }

    /// 解析命令行。抽成纯函数是为了能测：参数解析错一次，
    /// 智能体拿到的就是「命令跑不了」，而它往往不会去读 `--help`。
    static func parse(_ args: [String]) -> ParsedArgs? {
        guard !args.isEmpty else { return nil }
        var svg: String?
        var out: String?
        var o = Options(svg: URL(fileURLWithPath: "/"), outDir: URL(fileURLWithPath: "/"))
        var i = 0
        while i < args.count {
            let a = args[i]
            func value() -> String? {
                guard i + 1 < args.count else { return nil }
                i += 1
                return args[i]
            }
            switch a {
            case "--help", "-h": return ParsedArgs(options: o, wantsHelp: true)
            case "--svg": svg = value()
            case "--out": out = value()
            case "--duration": if let v = value(), let d = Double(v), d > 0 { o.duration = d }
            case "--fps": if let v = value(), let f = Int(v), f > 0, f <= 60 { o.fps = f }
            case "--width": if let v = value(), let w = Int(v), w > 0 { o.width = w }
            case "--height": if let v = value(), let h = Int(v), h > 0 { o.height = h }
            case "--gif": o.wantGIF = true
            case "--no-gif": o.wantGIF = false
            case "--mp4": o.wantMP4 = true
            case "--no-mp4": o.wantMP4 = false
            default: break   // 未知参数忽略，不因一个拼写错误整条命令不可用
            }
            i += 1
        }
        guard let s = svg else { return nil }
        let svgURL = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        o.svg = svgURL
        o.outDir = out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? svgURL.deletingLastPathComponent()
        return ParsedArgs(options: o)
    }

    /// 命令行入口。返回进程退出码：0 成功，6 工具缺失，5 渲染失败，2 用法。
    static func main(_ args: [String]) -> Int32 {
        guard let parsed = parse(args) else {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return 2
        }
        if parsed.wantsHelp {
            print(usage)
            return 0
        }
        var o = parsed.options
        if !FileManager.default.fileExists(atPath: o.outDir.path) {
            try? FileManager.default.createDirectory(at: o.outDir, withIntermediateDirectories: true)
        }
        do {
            let r = try render(o) { print($0) }
            print(r.note)
            if let g = r.gif { print("GIF  \(g.path)") }
            if let m = r.mp4 { print("MP4  \(m.path)") }
            return 0
        } catch let f as Animation.Failure {
            // 工具缺失（退出码 6）与渲染失败（5）分开：前者让模型知道该去装东西，
            // 后者说明是这一份 SVG 的问题，它应该改图而不是重试。
            let missing: Bool = {
                if case .noBrowser = f { return true }
                if case .noFFmpeg = f { return true }
                return false
            }()
            FileHandle.standardError.write(Data(("错误：\(f.errorDescription ?? "未知")\n").utf8))
            return missing ? 6 : 5
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            FileHandle.standardError.write(Data(("错误：\(why)\n").utf8))
            return 5
        }
    }

    // MARK: 给智能体的说明

    /// 注入到任务前面的环境说明。
    ///
    /// 措辞都是被真实失败磨出来的：
    /// - 不写「可以用浏览器渲染」这种含糊话，直接给命令形状；
    /// - 明确禁止 `pip install cairosvg` 这类自作主张——实测它装完还把
    ///   site-packages 的文件当成交付物报上来；
    /// - 说明「SVG 里必须有 SMIL 才有动画」，否则它会以为画几张静态图叠在一起就是动画。
    static func agentHint(_ cli: String) -> String {
        """
        【本机生成动画的能力】这一段是环境说明，不是任务内容。

        本机没有视频扩散模型，**不要试图调用文生视频接口**，会白等超时。
        要「动」的东西，走矢量动画：

        1. 用 write 写一个自包含的 SVG，动画用 SMIL 写进去
           （`<animate>` / `<animateTransform>`，4 秒循环最稳）。
           没有 SMIL 的 SVG 只会得到一张静图在循环。
        2. 然后跑这一条，它负责逐帧渲染并合成 GIF/MP4：

               \(cli) --svg <你的.svg> --duration 4 --fps 12

           产物落在 SVG 同目录：`<同名>.gif` 与 `<同名>.mp4`。
           要改尺寸加 `--width 800 --height 600`，只出一种加 `--no-gif` 或 `--no-mp4`。
        3. 不要自己 `pip install` 渲染库、不要自己拼 ffmpeg 命令、不要逐帧 write 图片
           ——那条路既慢又经常缺依赖，还会把依赖目录里的文件混进交付物。

        一次最多产一个动画；帧率超过 24 会让渲染时间翻倍而没有明显收益。
        """
    }
}
