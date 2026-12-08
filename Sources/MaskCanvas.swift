import SwiftUI
import AppKit
import ImageIO

// MARK: - 遮罩画笔的数据模型

/// 一笔画笔轨迹。坐标一律用**归一化**值（0…1，原点左上），
/// 这样画布缩放、窗口大小变化、导出不同分辨率的遮罩都不用换算。
struct MaskStroke: Equatable {
    var points: [CGPoint]
    /// 笔刷半径，同样是归一化的（相对图片宽度）。0.05 ≈ 画在 1024 图上是 51 px。
    var radius: CGFloat
}

extension MaskStroke {
    /// 用蛇形扫描笔画铺满一个归一化矩形。
    ///
    /// 存在的理由是**无人值守验证**：直接塞一段现成的遮罩 PNG 会绕过 MaskRenderer，
    /// 而遮罩渲染本身正是要验的东西（坐标翻转、半径换算、单点/多点分支）。
    /// 走这里的话，验证跑的是和真实画笔完全相同的渲染路径。
    ///
    /// 行距必须由半径反推，不能直接按 `rows` 等分：笔刷是圆头描边，
    /// 行距一旦超过笔刷直径就会扫成条纹而不是实心块（单元测试实测覆盖率只有 51.4%）。
    /// 所以 `rows` 只当「最少行数」，真正行数按 `radius*2*0.6` 的步长向上取。
    static func fill(rect r: CGRect, radius: CGFloat = 0.025, rows: Int = 14) -> [MaskStroke] {
        guard r.width > 0, r.height > 0, radius > 0 else { return [] }
        let maxStep = radius * 2 * 0.6          // 留 40% 重叠，杜绝缝隙
        let needed = max(1, Int(ceil(r.height / maxStep)))
        let n = max(needed, max(1, rows))
        let step = r.height / CGFloat(n)
        var out: [MaskStroke] = []
        // 横向步长取半个半径，保证线条连续（renderer 是连线描边，点稀了会成虚线）
        let dx = max(0.002, radius * 0.5)
        for i in 0..<n {
            let y = r.minY + step * (CGFloat(i) + 0.5)
            var pts: [CGPoint] = []
            let leftToRight = i % 2 == 0
            var x = r.minX
            while x <= r.maxX + 1e-6 {
                pts.append(CGPoint(x: leftToRight ? x : r.maxX - (x - r.minX), y: y))
                x += dx
            }
            if !pts.isEmpty { out.append(MaskStroke(points: pts, radius: radius)) }
        }
        return out
    }
}

/// 把遮罩笔迹渲染成 sd.cpp 需要的单通道 PNG：**白色 = 要重绘的区域**，黑色 = 保留。
enum MaskRenderer {
    /// - Parameters:
    ///   - size: 输出遮罩的像素尺寸，必须与底图一致（sd.cpp 会按底图尺寸缩放，不一致会错位）
    static func png(strokes: [MaskStroke], size: CGSize) -> Data? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 0, h > 0 else { return nil }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // 底：全黑（= 全部保留）
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext 的原点在左下，而笔迹坐标是左上原点，所以 y 要翻转。
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        let r = max(0.5, CGFloat(strokes.first?.radius ?? 0.05) * CGFloat(w))
        ctx.setLineWidth(r * 2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for s in strokes {
            guard let first = s.points.first else { continue }
            let rr = max(0.5, s.radius * CGFloat(w))
            ctx.setLineWidth(rr * 2)
            if s.points.count == 1 {
                // 单击：当成一个圆点，否则单点笔迹会因为「线段长度 0」什么都不画
                let p = first
                ctx.fillEllipse(in: CGRect(x: p.x * CGFloat(w) - rr,
                                           y: (1 - p.y) * CGFloat(h) - rr,
                                           width: rr * 2, height: rr * 2))
                continue
            }
            ctx.beginPath()
            ctx.move(to: CGPoint(x: first.x * CGFloat(w), y: (1 - first.y) * CGFloat(h)))
            for p in s.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: p.x * CGFloat(w), y: (1 - p.y) * CGFloat(h)))
            }
            ctx.strokePath()
        }
        guard let cg = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: w, height: h)
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - 改图结果自检

/// 把「输出」与「底图」逐像素比较，并按遮罩分区统计差异。
///
/// 这是唯一能直接回答「我说要改的地方真的改了吗、我没说的部分有没有被动」的量。
/// 实测基线（MOSS-Image Q4_K，1024²/20 步 dpm++2m，强度 0.75）：
///   遮罩内平均绝对差异 15.1 ／ 遮罩外 1.8。
/// 遮罩外的 1.8 不是 0，它等于 VAE 编解码往返误差——即「没涂的地方没重画」。
/// 所以判读方式不是「越接近 0 越好」，而是「遮罩外必须显著小于遮罩内」。
enum ImgDiff {
    struct Result {
        /// 遮罩内平均绝对亮度差（0…255）
        let inside: Double
        /// 遮罩外平均绝对亮度差
        let outside: Double
        /// 遮罩覆盖的画面比例（0…1），用来识别「几乎涂满整幅」的情况
        let covered: Double
    }

    /// 读图片的**像素**尺寸。不能用 NSImage.size：那是点，2x 屏上只有实际像素的一半。
    static func pixelSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// 按目标尺寸重采样成 RGBA8 缓冲。两张图尺寸可能不同（底图按对齐规则被重采样过），
    /// 不统一尺寸就没法逐像素比，所以一律走 CG 缩放而不是直接读 rep.bitmapData。
    private static func rgba(_ img: NSImage, w: Int, h: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    static func compare(initImage: URL, output: URL, mask: URL) -> Result? {
        guard let outImg = NSImage(contentsOf: output),
              let baseImg = NSImage(contentsOf: initImage),
              let maskImg = NSImage(contentsOf: mask),
              let px = pixelSize(of: output) else { return nil }
        let w = Int(px.width), h = Int(px.height)
        guard w > 0, h > 0, w * h <= 16_000_000 else { return nil }
        guard let a = rgba(baseImg, w: w, h: h),
              let b = rgba(outImg, w: w, h: h),
              let m = rgba(maskImg, w: w, h: h) else { return nil }

        var sumIn = 0.0, sumOut = 0.0
        var nIn = 0, nOut = 0
        var i = 0
        while i < w * h {
            let o = i * 4
            // 亮度用 Rec.601 权重；两张图取同一公式，差值才有意义。
            let la = 0.299 * Double(a[o]) + 0.587 * Double(a[o + 1]) + 0.114 * Double(a[o + 2])
            let lb = 0.299 * Double(b[o]) + 0.587 * Double(b[o + 1]) + 0.114 * Double(b[o + 2])
            let d = abs(la - lb)
            // 遮罩是灰度 PNG，三通道相同；>127 视为重绘区（与 MaskRenderer 的 0/255 对应）
            if m[o] > 127 { sumIn += d; nIn += 1 } else { sumOut += d; nOut += 1 }
            i += 1
        }
        guard nIn > 0 else {
            // 遮罩里一个亮像素都没有。这一般只会在「遮罩全黑」时出现，
            // 以前直接返回 nil，界面就会报「自检没跑成（读图失败）」——那是误导：
            // 图读到了，只是没有可比的对象。返回 covered=0 让上层说清楚。
            return Result(inside: 0, outside: nOut > 0 ? sumOut / Double(nOut) : 0, covered: 0)
        }
        return Result(inside: sumIn / Double(nIn),
                      outside: nOut > 0 ? sumOut / Double(nOut) : 0,
                      covered: Double(nIn) / Double(w * h))
    }
}

// MARK: - 画布

/// 画布工具。框选不是「画笔的替代」而是补足：涂一整块招牌、一段文字、一件衣服，
/// 拖一个矩形比反复涂抹快得多，也不会涂漏边角。
enum MaskTool: String, CaseIterable {
    case brush = "画笔"
    case rect = "框选"
}

/// 在底图上涂抹遮罩的画布。
///
/// 为什么自己写 NSView 而不用 SwiftUI Canvas + DragGesture：
/// 画笔需要「按下即画、拖动连续、单击也留点」的精确事件序列，并且要把笔迹按
/// 底图原始像素导出成遮罩。NSView 的 mouseDown/Dragged 语义最直接，
/// SwiftUI 的拖动手势在快速移动时会丢采样点，画出来是断续的珠子。
struct MaskCanvas: NSViewRepresentable {
    var image: NSImage?
    @Binding var strokes: [MaskStroke]
    var brushRadius: CGFloat
    var tool: MaskTool = .brush
    /// 显示用：把遮罩区染成半透明红，方便对准要改的地方
    var showOverlay: Bool = true

    func makeNSView(context: Context) -> MaskEditorView {
        let v = MaskEditorView()
        v.onChange = { newStrokes in
            DispatchQueue.main.async { self.strokes = newStrokes }
        }
        return v
    }

    func updateNSView(_ v: MaskEditorView, context: Context) {
        v.image = image
        v.brushRadius = brushRadius
        v.tool = tool
        v.showOverlay = showOverlay
        // 正在画的时候不能回灌 strokes：SwiftUI 的更新可能带着上一帧的数组回来，
        // 会把当前这一笔截断（表现为画到一半突然断开）。
        if v.current == nil && v.draggingRect == nil && v.strokes != strokes {
            v.strokes = strokes
        }
        v.needsDisplay = true
    }
}

final class MaskEditorView: NSView {
    var image: NSImage?
    var strokes: [MaskStroke] = []
    var brushRadius: CGFloat = 0.06
    var tool: MaskTool = .brush
    var showOverlay = true
    var onChange: (([MaskStroke]) -> Void)?

    /// 正在画的那一笔。外部（updateNSView）读取它，判断能不能把 strokes 回灌下来。
    private(set) var current: MaskStroke?
    /// 框选拖拽中的起止点（归一化）。非 nil 表示正在拖框。
    private(set) var draggingRect: CGRect?
    private var rectStart: CGPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 键盘撤销。画布一旦响应鼠标就会成为第一响应者，此时 ⌘Z 是最自然的回退方式。
    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers?.lowercased() == "z" {
            undoLast()
            return
        }
        super.keyDown(with: e)
    }

    /// 图片在视图里的实际绘制矩形（等比填充，留黑边）。
    /// 笔迹坐标必须相对这个矩形归一化，否则窗口一拉大，遮罩就和图错位。
    private var imageRect: CGRect {
        guard let img = image, img.size.width > 0, img.size.height > 0 else { return .zero }
        let box = bounds
        let scale = min(box.width / img.size.width, box.height / img.size.height)
        let w = img.size.width * scale, h = img.size.height * scale
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    private func normalized(_ p: CGPoint) -> CGPoint? {
        let r = imageRect
        guard r.width > 0, r.height > 0, r.contains(p) else { return nil }
        return CGPoint(x: (p.x - r.minX) / r.width, y: (r.maxY - p.y) / r.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard let img = image else {
            let s = "把底图拖到这里，或点上方「选择图片」"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ]
            let sz = s.size(withAttributes: attrs)
            s.draw(at: CGPoint(x: (bounds.width - sz.width) / 2,
                               y: (bounds.height - sz.height) / 2), withAttributes: attrs)
            return
        }
        let r = imageRect
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)

        // 遮罩叠加层：半透明红。用「叠加」而不是「替换」，
        // 是为了让用户仍然看得见底图细节，否则涂完什么都看不见。
        if showOverlay {
            NSGraphicsContext.saveGraphicsState()
            let path = NSBezierPath()
            for s in strokes {
                let pts = s.points.map { CGPoint(x: r.minX + $0.x * r.width,
                                                y: r.maxY - $0.y * r.height) }
                guard let first = pts.first else { continue }
                let rad = s.radius * r.width
                if pts.count == 1 {
                    path.appendOval(in: CGRect(x: first.x - rad, y: first.y - rad,
                                              width: rad * 2, height: rad * 2))
                } else {
                    path.move(to: first)
                    for p in pts.dropFirst() { path.line(to: p) }
                    path.lineWidth = rad * 2
                    path.lineCapStyle = .round
                    path.lineJoinStyle = .round
                    path.stroke()
                    path.removeAllPoints()
                }
            }
            NSColor.systemRed.withAlphaComponent(0.40).setFill()
            NSColor.systemRed.withAlphaComponent(0.40).setStroke()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        // 画布边框
        NSColor.separatorColor.setStroke()
        let border = NSBezierPath(rect: r)
        border.lineWidth = 1
        border.stroke()

        // 框选拖拽中的预览框。虚线是为了和「已经涂好的遮罩」区分开：
        // 实线红块是「已经生效的区域」，虚线框是「松开后才会生效的区域」。
        if let b = draggingRect {
            let box = CGRect(x: r.minX + b.minX * r.width,
                             y: r.maxY - (b.minY + b.height) * r.height,
                             width: b.width * r.width,
                             height: b.height * r.height)
            let p = NSBezierPath(rect: box)
            p.lineWidth = 1
            p.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            p.stroke()
            NSColor.systemRed.withAlphaComponent(0.18).setFill()
            box.fill()
        }
    }

    override func mouseDown(with e: NSEvent) {
        guard let p = normalized(convert(e.locationInWindow, from: nil)) else { return }
        if tool == .rect {
            // 框选：按下只记起点，松手才落遮罩（中途取消不会留下半成品）
            rectStart = p
            draggingRect = CGRect(x: p.x, y: p.y, width: 0, height: 0)
            needsDisplay = true
            return
        }
        current = MaskStroke(points: [p], radius: brushRadius)
        strokes.append(current!)
        onChange?(strokes)
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        if tool == .rect {
            guard let s = rectStart, let p = normalized(convert(e.locationInWindow, from: nil)) else { return }
            draggingRect = CGRect(x: min(s.x, p.x), y: min(s.y, p.y),
                                  width: abs(p.x - s.x), height: abs(p.y - s.y))
            needsDisplay = true
            return
        }
        guard var c = current else { return }
        guard let p = normalized(convert(e.locationInWindow, from: nil)) else { return }
        // 快速拖动时事件点数有限，这里不插值也能连成线（NSBezierPath 会连线），
        // 但间隔太大时补点可以让遮罩在导出后更平滑。
        if let last = c.points.last {
            let d = hypot(p.x - last.x, p.y - last.y)
            if d > 0.01 {
                let steps = min(8, Int(d / 0.01))
                for i in 1..<max(1, steps) {
                    let t = CGFloat(i) / CGFloat(max(1, steps))
                    c.points.append(CGPoint(x: last.x + (p.x - last.x) * t,
                                            y: last.y + (p.y - last.y) * t))
                }
            }
        }
        c.points.append(p)
        strokes[strokes.count - 1] = c
        current = c
        onChange?(strokes)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        if tool == .rect {
            defer { rectStart = nil; draggingRect = nil; needsDisplay = true }
            guard let b = draggingRect, b.width > 0.005, b.height > 0.005 else { return }
            // 半径取小值：框选要的是「整块实心」，笔刷半径只在边缘起柔化作用。
            // 半径过大反而会让遮罩溢出框外，改到不该改的地方。
            let radius = min(max(brushRadius * 0.4, 0.008), 0.02)
            strokes += MaskStroke.fill(rect: b, radius: radius)
            onChange?(strokes)
            return
        }
        current = nil
    }

    /// 撤销最后一笔。画笔没有精细撤销，一笔一笔退最符合直觉。
    func undoLast() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        onChange?(strokes)
        needsDisplay = true
    }

    func clearAll() {
        strokes.removeAll()
        onChange?(strokes)
        needsDisplay = true
    }
}
