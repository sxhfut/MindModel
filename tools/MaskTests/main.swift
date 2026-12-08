import AppKit
import Foundation

// 遮罩链路与画布交互的回归测试。
//
// 为什么不用 XCTest：这套测试要能在一个没有 Xcode 工程、只有 swiftc 的仓库里跑，
// 而且要能直接对着 Sources/MaskCanvas.swift 编译（不复制代码）。自建断言足够，
// 但失败必须让进程以非零码退出，否则 CI 里等于没跑。
//
// 覆盖的每一条都对应一个真实发生过的风险：
//   - 方向：遮罩上下翻转时，用户涂的和改的不是同一个地方（用对称矩形验不出来，所以用非对称条带）
//   - 通道数：sd.cpp 以 expected_channel=1 读遮罩，RGB/带 alpha 会读错
//   - 单点：单点笔迹若只用描边会画出空路径（线段长度 0）
//   - 交互：SwiftUI/NSView 事件序列没人点过时，坐标归一化与补点全靠推演

var failures = 0
var checks = 0

func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if ok {
        print("  ✓ \(name)")
    } else {
        failures += 1
        let d = detail()
        print("  ✗ \(name)\(d.isEmpty ? "" : " — \(d)")")
    }
}

func section(_ s: String) { print("\n[\(s)]") }

// MARK: - 工具

/// 读回遮罩 PNG 的灰度视图
struct Gray {
    let rep: NSBitmapImageRep
    var w: Int { rep.pixelsWide }
    var h: Int { rep.pixelsHigh }
    var bpp: Int { rep.bitsPerPixel }
    /// 单通道灰度值 0…255（越界返回 0）
    func v(_ x: Int, _ y: Int) -> Int {
        guard x >= 0, y >= 0, x < w, y < h, let c = rep.colorAt(x: x, y: y) else { return 0 }
        return Int((c.whiteComponent * 255).rounded())
    }
}

func grayPixels(_ data: Data) -> Gray? {
    guard let rep = NSBitmapImageRep(data: data) else { return nil }
    return Gray(rep: rep)
}

/// 构造一张纯色 PNG（用于 ImgDiff 的自检）。
///
/// 注意不能用 `NSBitmapImageRep.setColor(atX:y:)` 逐点写：在无窗口进程里它会因
/// 拿不到有效色彩空间而静默失败（日志刷 "Unrecognized colorspace number -1"），
/// 结果是一张全黑图，测试会误判成 ImgDiff 有 bug。直接填 bitmapData 才可靠。
func solidPNG(w: Int, h: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) -> NSImage {
    let bpr = w * 4
    var buf = [UInt8](repeating: 255, count: bpr * h)
    for y in 0..<h {
        for x in 0..<w {
            let i = y * bpr + x * 4
            let (r, g, b) = fill(x, y)
            buf[i] = r; buf[i + 1] = g; buf[i + 2] = b; buf[i + 3] = 255
        }
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: bpr, bitsPerPixel: 32)!
    memcpy(rep.bitmapData!, buf, buf.count)
    let img = NSImage(size: NSSize(width: w, height: h))
    img.addRepresentation(rep)
    return img
}

func white(_ v: Bool) -> (UInt8, UInt8, UInt8) { v ? (255, 255, 255) : (0, 0, 0) }

func writePNG(_ img: NSImage, to path: String) -> URL {
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    return URL(fileURLWithPath: path)
}

let tmp = NSTemporaryDirectory() + "mm-masktests-\(getpid())"
try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)

// MARK: - 1. PNG 格式

section("遮罩 PNG 格式")
do {
    let strokes = [MaskStroke(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.1)]
    guard let data = MaskRenderer.png(strokes: strokes, size: CGSize(width: 200, height: 200)) else {
        check(false, "MaskRenderer 返回数据")
        exit(1)
    }
    guard let g = grayPixels(data) else {
        check(false, "PNG 可解码")
        exit(1)
    }
    check(g.w == 200 && g.h == 200, "尺寸等于请求尺寸", "得到 \(g.w)×\(g.h)")
    // sd.cpp 用 load_sd_image_from_file(..., expected_channel=1) 读，必须是 8bpp 单通道
    check(g.bpp == 8, "单通道 8bpp（sd.cpp 要求 expected_channel=1）", "得到 \(g.bpp) bpp")
}

// MARK: - 2. 方向（最关键）

section("遮罩方向（上下翻转会造成「涂这里、改那里」）")
do {
    // 只涂顶部一条横带：归一化 y 0.05…0.15
    let band = MaskStroke.fill(rect: CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.10),
                              radius: 0.01, rows: 4)
    let data = MaskRenderer.png(strokes: band, size: CGSize(width: 300, height: 300))!
    let g = grayPixels(data)!

    var rowHits = [Int](repeating: 0, count: g.h)
    for y in 0..<g.h {
        var c = 0
        for x in 0..<g.w where g.v(x, y) > 127 { c += 1 }
        rowHits[y] = c
    }
    let top = rowHits[0..<60].reduce(0, +)          // 0–20%
    let bottom = rowHits[240..<300].reduce(0, +)    // 80–100%
    let first = rowHits.firstIndex(where: { $0 > 0 }) ?? -1
    let last = rowHits.lastIndex(where: { $0 > 0 }) ?? -1

    check(top > 0, "白色出现在画面上部", "上部像素和 \(top)")
    check(bottom == 0, "画面下部全黑（未翻转）", "下部像素和 \(bottom)")
    // y 0.05…0.15 → 行 15…45，含笔刷半径 ±3 行
    check(first >= 8 && first <= 22, "白色起始行在 8…22 之间", "实际 \(first)")
    check(last >= 40 && last <= 56, "白色结束行在 40…56 之间", "实际 \(last)")
}

// MARK: - 3. 半径换算

section("笔刷半径换算（归一化 → 像素）")
do {
    // 半径 0.05 在 200px 宽图上应为 10px → 直径 20px，面积 ≈ π·10² ≈ 314
    let dot = MaskStroke(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.05)
    let data = MaskRenderer.png(strokes: [dot], size: CGSize(width: 200, height: 200))!
    let g = grayPixels(data)!
    var n = 0
    for y in 0..<g.h { for x in 0..<g.w where g.v(x, y) > 127 { n += 1 } }
    // 椭圆填充的抗锯齿与像素化留 ±20% 余量
    check(n > 250 && n < 380, "单点覆盖面积 ≈ π·(0.05·200)²", "实际 \(n) 像素（期望 314±20%）")
}

// MARK: - 4. 单点笔迹（fillEllipse 分支）

section("单点笔迹（描边长度 0 会画出空路径）")
do {
    let data = MaskRenderer.png(strokes: [MaskStroke(points: [CGPoint(x: 0.3, y: 0.7)], radius: 0.03)],
                               size: CGSize(width: 100, height: 100))!
    let g = grayPixels(data)!
    var n = 0
    for y in 0..<g.h { for x in 0..<g.w where g.v(x, y) > 127 { n += 1 } }
    check(n > 0, "单点笔迹非空", "像素数 \(n)")
} 
do {
    // 空笔迹数组不能崩，也不能画出东西
    let data = MaskRenderer.png(strokes: [], size: CGSize(width: 50, height: 50))
    check(data != nil, "空笔迹仍返回全黑 PNG（不应崩溃）")
}

// MARK: - 5. fill(rect:) 覆盖

section("MaskStroke.fill 覆盖矩形（无人值守验证用的合成笔画）")
do {
    let r = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    let strokes = MaskStroke.fill(rect: r, radius: 0.01, rows: 12)
    check(!strokes.isEmpty, "生成了笔画", "笔画数 \(strokes.count)")

    let data = MaskRenderer.png(strokes: strokes, size: CGSize(width: 200, height: 200))!
    let g = grayPixels(data)!
    var inRect = 0, inArea = 0, outRect = 0
    for y in 0..<g.h {
        for x in 0..<g.w {
            let nx = Double(x) / 200.0, ny = Double(y) / 200.0
            let inside = nx >= r.minX && nx <= r.maxX && ny >= r.minY && ny <= r.maxY
            let white = g.v(x, y) > 127
            if inside { inArea += 1; if white { inRect += 1 } }
            // 矩形外允许一个笔刷半径的边缘外溢
            if !inside && white && (nx < r.minX - 0.03 || nx > r.maxX + 0.03
                                    || ny < r.minY - 0.03 || ny > r.maxY + 0.03) { outRect += 1 }
        }
    }
    let cover = Double(inRect) / Double(inArea)
    check(cover > 0.95, "矩形内覆盖率 > 95%", String(format: "实际 %.1f%%", cover * 100))
    check(outRect == 0, "矩形外（含笔刷外溢余量）无白色", "越界像素 \(outRect)")
}

// MARK: - 6. ImgDiff 数值

section("ImgDiff 自检数值（改图判词的唯一依据）")
do {
    let w = 64, h = 64
    // 底图全黑
    let base = writePNG(solidPNG(w: w, h: h) { _, _ in white(false) }, to: "\(tmp)/base.png")
    // 输出图：左半白、右半黑
    let out = writePNG(solidPNG(w: w, h: h) { x, _ in white(x < w / 2) }, to: "\(tmp)/out.png")
    // 遮罩：左半白（与差异区重合）
    let maskHit = writePNG(solidPNG(w: w, h: h) { x, _ in white(x < w / 2) }, to: "\(tmp)/mask1.png")
    // 遮罩：右半白（与差异区错开）
    let maskMiss = writePNG(solidPNG(w: w, h: h) { x, _ in white(x >= w / 2) }, to: "\(tmp)/mask2.png")

    if let d = ImgDiff.compare(initImage: base, output: out, mask: maskHit) {
        check(d.inside > 250, "遮罩与差异重合时 inside ≈ 255", String(format: "%.1f", d.inside))
        check(d.outside < 3, "遮罩与差异重合时 outside ≈ 0", String(format: "%.1f", d.outside))
        check(abs(d.covered - 0.5) < 0.02, "遮罩占比 ≈ 50%", String(format: "%.3f", d.covered))
    } else {
        check(false, "ImgDiff 返回结果（重合样例）")
    }
    if let d = ImgDiff.compare(initImage: base, output: out, mask: maskMiss) {
        // 差异全在左半，遮罩标的是右半 → inside 应接近 0，outside 应接近 255
        check(d.inside < 3, "遮罩与差异错开时 inside ≈ 0", String(format: "%.1f", d.inside))
        check(d.outside > 250, "遮罩与差异错开时 outside ≈ 255", String(format: "%.1f", d.outside))
    } else {
        check(false, "ImgDiff 返回结果（错开样例）")
    }
    // 尺寸不一致（底图 32×32、输出 64×64）必须仍能比，不能返回 nil
    let smallBase = writePNG(solidPNG(w: 32, h: 32) { _, _ in white(false) }, to: "\(tmp)/small.png")
    check(ImgDiff.compare(initImage: smallBase, output: out, mask: maskHit) != nil,
          "底图与输出尺寸不同时仍可比（内部会重采样）")
}

// MARK: - 7. 画布交互（真实事件序列）

section("画布交互（mouseDown / Dragged / Up 事件序列）")
do {
    let v = MaskEditorView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    v.image = solidPNG(w: 100, h: 100) { _, _ in (128, 128, 128) }
    v.brushRadius = 0.05
    var callbacks = 0
    v.onChange = { _ in callbacks += 1 }

    func ev(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: 1)!
    }

    // 从 (25,75) 拖到 (75,25)：视图非翻转，原点左下，
    // 归一化后应为 (0.25,0.25) → (0.75,0.75)（y 自上而下）
    v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 25, y: 75)))
    check(v.strokes.count == 1, "按下即起一笔", "笔画数 \(v.strokes.count)")
    check(callbacks == 1, "按下触发一次 onChange", "回调 \(callbacks) 次")

    v.mouseDragged(with: ev(.leftMouseDragged, NSPoint(x: 75, y: 25)))
    v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 75, y: 25)))
    check(callbacks == 2, "拖动触发一次 onChange", "回调 \(callbacks) 次")

    if let s = v.strokes.first {
        let p0 = s.points.first!, p1 = s.points.last!
        check(abs(p0.x - 0.25) < 0.01 && abs(p0.y - 0.25) < 0.01,
              "起点归一化正确（左上原点）", String(format: "得到 (%.3f, %.3f)", p0.x, p0.y))
        check(abs(p1.x - 0.75) < 0.01 && abs(p1.y - 0.75) < 0.01,
              "终点归一化正确", String(format: "得到 (%.3f, %.3f)", p1.x, p1.y))
        // 一次拖动跨半屏，必须补点，否则导出时线条是折线
        check(s.points.count > 2, "快速拖动补了中间点", "点数 \(s.points.count)")
        check(abs(s.radius - 0.05) < 1e-9, "笔迹记录当时的笔刷半径")
    } else {
        check(false, "存在一笔可供检查")
    }

    // 视图外按下不应起笔
    let before = v.strokes.count
    v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 500, y: 500)))
    check(v.strokes.count == before, "画布外按下不起笔")
    v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 500, y: 500)))

    // 撤销 / 清空
    v.undoLast()
    check(v.strokes.isEmpty, "undoLast 移除最后一笔")
    v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 50, y: 50)))
    v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 50, y: 50)))
    v.clearAll()
    check(v.strokes.isEmpty, "clearAll 清空全部")
}

// MARK: - 8. 框选工具

section("框选工具（拖一个矩形，一次成块）")
do {
    let v = MaskEditorView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    v.image = solidPNG(w: 100, h: 100) { _, _ in (128, 128, 128) }
    v.tool = .rect
    v.brushRadius = 0.06
    var callbacks = 0
    v.onChange = { _ in callbacks += 1 }

    func ev(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: 1)!
    }

    v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 20, y: 80)))
    check(v.strokes.isEmpty, "框选按下时不立刻落遮罩（避免半成品）")
    check(v.draggingRect != nil, "拖拽状态已建立")

    v.mouseDragged(with: ev(.leftMouseDragged, NSPoint(x: 80, y: 20)))
    // 视图原点左下：从 (20,80) 到 (80,20)，归一化后是 x 0.2…0.8、y 0.2…0.8
    if let b = v.draggingRect {
        check(abs(b.minX - 0.2) < 0.01 && abs(b.minY - 0.2) < 0.01
              && abs(b.width - 0.6) < 0.01 && abs(b.height - 0.6) < 0.01,
              "预览框归一化正确", "得到 \(b)")
    } else {
        check(false, "拖拽中应存在预览框")
    }

    v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 80, y: 20)))
    check(!v.strokes.isEmpty, "松手后落下一组笔画", "笔画数 \(v.strokes.count)")
    check(callbacks == 1, "松手只触发一次 onChange", "回调 \(callbacks) 次")
    check(v.draggingRect == nil, "松手后清空预览框")

    // 落下的笔画必须真的铺满那个矩形
    if let data = MaskRenderer.png(strokes: v.strokes, size: CGSize(width: 200, height: 200)) {
        let g = grayPixels(data)!
        var white = 0
        for y in 40..<160 where g.v(100, y) > 127 { white += 1 }   // x=0.5 竖线穿过矩形
        check(white > 110, "框内中心竖线基本全白", "200 高里命中 \(white) 行")
        var outside = 0
        for y in 0..<200 where y < 30 || y > 170 {
            if g.v(100, y) > 127 { outside += 1 }
        }
        check(outside == 0, "框外（留边距）无白色", "越界 \(outside) 行")
    }

    // 极小的误触不应落遮罩
    let before = v.strokes.count
    v.mouseDown(with: ev(.leftMouseDown, NSPoint(x: 50, y: 50)))
    v.mouseDragged(with: ev(.leftMouseDragged, NSPoint(x: 50.2, y: 50.2)))
    v.mouseUp(with: ev(.leftMouseUp, NSPoint(x: 50.2, y: 50.2)))
    check(v.strokes.count == before, "误触（框小于 0.5%）不产生遮罩")
}

// MARK: - 汇总

print("\n———————————————")
if failures == 0 {
    print("全部通过：\(checks) 项")
    exit(0)
} else {
    print("失败 \(failures) / \(checks) 项")
    exit(1)
}
