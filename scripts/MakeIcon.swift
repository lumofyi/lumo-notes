// 生成 AppIcon.icns:奶油色背景 + 卷角便签纸 + 斜射光束("简光 · 便签" / "Lumo Notes")
// 用法:xcrun swiftc MakeIcon.swift -o make_icon && ./make_icon <输出目录>
import AppKit

func draw(size s: CGFloat) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // 圆角方形背景(macOS 图标留边约 9%)
    let margin = s * 0.09
    let rect = NSRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s * 0.185, yRadius: s * 0.185)

    // 奶油暖色背景,光源在右上,所以渐变整体偏向右上更亮、左下更暖
    let bgGradient = NSGradient(
        starting: NSColor(red: 0.988, green: 0.945, blue: 0.902, alpha: 1),
        ending:   NSColor(red: 0.969, green: 0.859, blue: 0.749, alpha: 1)
    )!
    bgGradient.draw(in: bg, angle: 225)

    // 便签主体:大圆角"胶囊感"卡片,底部露出一条更深的暖金色"纸厚边",营造出一沓便签的厚度感
    let noteRect = NSRect(
        x: rect.minX + rect.width * 0.01,
        y: rect.minY + rect.height * 0.05,
        width: rect.width * 0.72,
        height: rect.height * 0.66
    )
    let noteRadius = min(noteRect.width, noteRect.height) * 0.24

    NSGraphicsContext.saveGraphicsState()
    let noteShadow = NSShadow()
    noteShadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    noteShadow.shadowOffset = NSSize(width: s * 0.010, height: -s * 0.022)
    noteShadow.shadowBlurRadius = s * 0.035
    noteShadow.set()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: noteRect, xRadius: noteRadius, yRadius: noteRadius).fill()
    NSGraphicsContext.restoreGraphicsState()

    // 纸厚边(底部露出一小截更深的金色,暗示是一沓有厚度的便签)
    let edgeRect = NSRect(x: noteRect.minX, y: noteRect.minY - s * 0.018, width: noteRect.width, height: noteRect.height)
    NSColor(red: 0.90, green: 0.66, blue: 0.28, alpha: 1).setFill()
    NSBezierPath(roundedRect: edgeRect, xRadius: noteRadius, yRadius: noteRadius).fill()

    let noteShape = NSBezierPath(roundedRect: noteRect, xRadius: noteRadius, yRadius: noteRadius)
    let noteGradient = NSGradient(
        starting: NSColor(red: 0.99, green: 0.89, blue: 0.65, alpha: 1),
        ending:   NSColor(red: 0.96, green: 0.79, blue: 0.46, alpha: 1)
    )!
    noteGradient.draw(in: noteShape, angle: -90)

    // 卷角:从顶边中点偏右到右边中点偏上,掀起并向右上方卷曲成一个圆润的波浪形,
    // 顶点两侧切线对称,做出平滑的圆头卷边(不是尖角的旗子形状)
    let hingeA = NSPoint(x: noteRect.minX + noteRect.width * 0.46, y: noteRect.maxY)
    let hingeB = NSPoint(x: noteRect.maxX, y: noteRect.maxY - noteRect.height * 0.46)
    let peak = NSPoint(x: noteRect.maxX + noteRect.width * 0.20, y: noteRect.maxY + noteRect.height * 0.18)
    let tangent = noteRect.width * 0.14
    let peakIn = NSPoint(x: peak.x - tangent, y: peak.y - tangent * 0.15)
    let peakOut = NSPoint(x: peak.x + tangent, y: peak.y + tangent * 0.15)

    let flap = NSBezierPath()
    flap.move(to: hingeA)
    flap.curve(
        to: peakIn,
        controlPoint1: NSPoint(x: hingeA.x + noteRect.width * 0.14, y: hingeA.y + noteRect.height * 0.08),
        controlPoint2: NSPoint(x: peakIn.x - noteRect.width * 0.12, y: peakIn.y - noteRect.height * 0.02)
    )
    flap.curve(to: peakOut, controlPoint1: peakIn, controlPoint2: peakOut)
    flap.curve(
        to: hingeB,
        controlPoint1: NSPoint(x: peakOut.x + noteRect.width * 0.06, y: peakOut.y - noteRect.height * 0.20),
        controlPoint2: NSPoint(x: hingeB.x + noteRect.width * 0.12, y: hingeB.y + noteRect.height * 0.16)
    )
    flap.line(to: hingeA)
    flap.close()

    NSGraphicsContext.saveGraphicsState()
    let flapShadow = NSShadow()
    flapShadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
    flapShadow.shadowOffset = NSSize(width: -s * 0.006, height: -s * 0.010)
    flapShadow.shadowBlurRadius = s * 0.020
    flapShadow.set()
    NSColor.white.setFill()
    flap.fill()
    NSGraphicsContext.restoreGraphicsState()

    let flapGradient = NSGradient(
        starting: NSColor(red: 1.0, green: 0.99, blue: 0.94, alpha: 1),
        ending:   NSColor(red: 0.99, green: 0.90, blue: 0.66, alpha: 1)
    )!
    flapGradient.draw(in: flap, angle: 55)

    // 折痕(淡淡一条对角线,强调翻起的边界)
    NSColor(red: 0.85, green: 0.60, blue: 0.24, alpha: 0.35).setStroke()
    let crease = NSBezierPath()
    crease.lineWidth = s * 0.006
    crease.move(to: hingeA)
    crease.line(to: hingeB)
    crease.stroke()

    // 光束:从卷角背后向右上角照射出去,用一个从亮到透明的放射状渐变,
    // 裁切在一个逐渐变宽的扇形区域内,近似出锥形光柱的效果
    NSGraphicsContext.saveGraphicsState()
    bg.addClip()
    let beamOrigin = peak
    let beamTarget = NSPoint(x: rect.maxX + s * 0.10, y: rect.maxY + s * 0.10)
    let bdx = beamTarget.x - beamOrigin.x, bdy = beamTarget.y - beamOrigin.y
    let beamLen = sqrt(bdx * bdx + bdy * bdy)
    let ux = bdx / beamLen, uy = bdy / beamLen
    let nx = -uy, ny = ux
    let halfWidth = s * 0.22
    let baseCenter = NSPoint(x: beamOrigin.x + ux * beamLen * 1.3, y: beamOrigin.y + uy * beamLen * 1.3)

    let cone = NSBezierPath()
    cone.move(to: NSPoint(x: beamOrigin.x + nx * s * 0.03, y: beamOrigin.y + ny * s * 0.03))
    cone.line(to: NSPoint(x: beamOrigin.x - nx * s * 0.03, y: beamOrigin.y - ny * s * 0.03))
    cone.line(to: NSPoint(x: baseCenter.x - nx * halfWidth, y: baseCenter.y - ny * halfWidth))
    cone.line(to: NSPoint(x: baseCenter.x + nx * halfWidth, y: baseCenter.y + ny * halfWidth))
    cone.close()
    cone.addClip()

    let beamGradient = NSGradient(
        starting: NSColor(red: 1.0, green: 0.98, blue: 0.90, alpha: 0.95),
        ending:   NSColor(red: 1.0, green: 0.95, blue: 0.78, alpha: 0.0)
    )!
    beamGradient.draw(fromCenter: beamOrigin, radius: 0, toCenter: beamOrigin, radius: beamLen * 1.1, options: [])
    NSGraphicsContext.restoreGraphicsState()

    // 光束上的星光颗粒:越靠近便签越密、越大,越往外越稀疏细小
    NSGraphicsContext.saveGraphicsState()
    bg.addClip()
    let sparkles: [(t: CGFloat, off: CGFloat, r: CGFloat, a: CGFloat)] = [
        (0.22, 0.05, 0.013, 0.9), (0.34, -0.09, 0.008, 0.7),
        (0.46, 0.11, 0.010, 0.8), (0.55, -0.05, 0.006, 0.6),
        (0.64, 0.08, 0.009, 0.75), (0.74, -0.10, 0.006, 0.55),
        (0.82, 0.04, 0.007, 0.6), (0.90, -0.03, 0.005, 0.5),
    ]
    for sp in sparkles {
        let cx = beamOrigin.x + bdx * sp.t + nx * s * sp.off
        let cy = beamOrigin.y + bdy * sp.t + ny * s * sp.off
        let r = s * sp.r
        NSColor.white.withAlphaComponent(sp.a).setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()

    // 品牌小标记:深蓝短线 + 珊瑚色圆点(便签左下角)
    let markX = noteRect.minX + noteRect.width * 0.20
    let markY = noteRect.minY + noteRect.height * 0.24
    let navy = NSColor(red: 0.11, green: 0.16, blue: 0.35, alpha: 1)
    let coral = NSColor(red: 0.98, green: 0.47, blue: 0.36, alpha: 1)

    let tick = NSBezierPath()
    tick.lineWidth = s * 0.026
    tick.lineCapStyle = .round
    tick.move(to: NSPoint(x: markX, y: markY + s * 0.045))
    tick.line(to: NSPoint(x: markX + s * 0.016, y: markY - s * 0.045))
    navy.setStroke()
    tick.stroke()

    let dotR = s * 0.017
    let dotCenter = NSPoint(x: markX + s * 0.072, y: markY - s * 0.032)
    coral.setFill()
    NSBezierPath(ovalIn: NSRect(
        x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2
    )).fill()
}

func writePNG(pixels: Int, to url: URL) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    draw(size: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let iconset = URL(fileURLWithPath: outDir).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let entries: [(name: String, px: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for e in entries {
    writePNG(pixels: e.px, to: iconset.appendingPathComponent("\(e.name).png"))
}
print("iconset 已生成:\(iconset.path)")
