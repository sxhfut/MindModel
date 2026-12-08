import AppKit
import Foundation

// 细节指数：把「这张图看起来细不细」变成一个可对照的数。
//
// 定义：中心 256×256 **原生像素**裁切的 var(Laplacian) / var(luma)。
//   - 必须原生裁切，不能先把整图缩放到同尺寸：缩放本身就是低通滤波，
//     不同分辨率的整图拿这个数直接比是错的。
//   - 除以 var(luma) 是为了去掉「整体对比度高所以看起来锐」的干扰。
//
// 重要：这个指标会骗人两次（都真实发生过）：
//   1. karras 调度器把指数抬到 ×8.74，实际结构崩成一团灰泥——
//      因为对比度塌陷（39.5→13.4）把比值虚抬了；
//   2. 8 步蒸馏 + dpm++2m 指数 0.241，实际过饱和发脆、树叶成噪点。
// 所以每次数值异动都必须回看原图。此工具只负责给数，不负责下结论。

func loadRGBA(_ path: String) -> (w: Int, h: Int, px: [UInt8])? {
    guard let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let w = cg.width, h = cg.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ok: Bool = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? (w, h, buf) : nil
}

struct Metrics {
    let detail: Double     // var(Laplacian) / var(luma)
    let lumaVar: Double    // 对比度（方差），用来识破「对比度塌陷虚抬指数」
    let crop: Int
}

func metrics(_ path: String, crop requested: Int = 256) -> Metrics? {
    guard let (w, h, px) = loadRGBA(path) else { return nil }
    let c = min(requested, w, h)
    let x0 = (w - c) / 2, y0 = (h - c) / 2

    var luma = [Double](repeating: 0, count: c * c)
    for y in 0..<c {
        for x in 0..<c {
            let i = ((y0 + y) * w + (x0 + x)) * 4
            luma[y * c + x] = 0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])
        }
    }
    let mean = luma.reduce(0, +) / Double(luma.count)
    let varL = luma.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(luma.count)

    // 4-邻域 Laplacian，边界一圈跳过（否则会引入零填充的边缘伪高频）
    var sum = 0.0, sum2 = 0.0
    var n = 0
    for y in 1..<(c - 1) {
        for x in 1..<(c - 1) {
            let i = y * c + x
            let lap = luma[i - c] + luma[i + c] + luma[i - 1] + luma[i + 1] - 4 * luma[i]
            sum += lap; sum2 += lap * lap; n += 1
        }
    }
    let meanLap = sum / Double(n)
    let varLap = sum2 / Double(n) - meanLap * meanLap
    guard varL > 1e-6 else { return nil }
    return Metrics(detail: varLap / varL, lumaVar: varL, crop: c)
}

// MARK: - 入口

let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else {
    print("用法: detailindex <图片> [图片…]")
    exit(2)
}

var rows: [(String, Metrics)] = []
for a in args {
    if let m = metrics(a) {
        rows.append((a, m))
    } else {
        print("跳过（无法读取或图像过小/纯色）: \(a)")
    }
}
guard let base = rows.first?.1 else { exit(1) }

// 按字符数补齐（不信 String(format:) 的 %s：中文表头会错位）
func pad(_ s: String, _ n: Int) -> String {
    s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count)
}
func num(_ v: Double, _ decimals: Int, _ n: Int) -> String {
    pad(String(format: "%.\(decimals)f", v), n)
}

print(pad("文件", 46) + pad("细节指数", 12) + pad("×基线", 9) + pad("对比度", 12))
for (path, m) in rows {
    let name = (path as NSString).lastPathComponent
    print(pad(name, 46) + num(m.detail, 4, 12) + num(m.detail / base.detail, 2, 9) + num(m.lumaVar, 1, 12))
}
print("\n首行为基线；裁切 \(base.crop)×\(base.crop) 原生像素。数值异动请务必回看原图。")
