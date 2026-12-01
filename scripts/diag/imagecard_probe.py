#!/usr/bin/env python3
r"""
图片卡网格预览 —— 把"自动排列"渲成 PNG，用眼睛判。

**为什么需要它**（2026-12-01，P21 批 4）:

排列规则是 1 张放大 / 2–3 张横排 / 4 张 2×2 / 5–6 张 2×3。这几条**编译全过、
纯函数断言也全绿** —— 列数算错、最后一行没补齐、多张里混了不同比例把格子撑歪，
都只表现为"看着不对"。而"看着不对"没法用断言写。

⇒ 与 `render_probe.py` 同一套办法（`ImageRenderer`，不启动 App）：编译**真源码**
（`ImageCardGrid.swift` 那一层，它零 store 依赖就是为此拆的），每种张数渲一张图。

## 看图时该盯什么

  · **1 张**：图完整、不裁边（单张走 `fit`），上下有没有多余的空白。
  · **2–3 张**：等宽等高，没有一张被挤扁。
  · **4 张**：2×2，四个角对齐。
  · **5 张**：第一行 3 张、第二行 2 张，**第二行那两张的宽度必须与第一行相同**
    （不正确补齐的话它们会各占 1/2 宽，比第一行宽一截 —— 这是最容易犯的错）。
  · **不同比例混排**：16:9 与 3:4 放在同一行时，格子仍是等分（多张走 `fill` + 裁）。
  · **缺图**：占位方块里写着"文件不在了"，而不是一片空白。

用法: `python3 scripts/diag/imagecard_probe.py`
输出: /tmp/mangox-imagecard-probe/*.png
"""

import os
import shutil
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
WORK = '/tmp/mangox-imagecard-probe'
OUT = os.path.join(WORK, 'png')

# 探针要编译的**真源码** —— 显式清单：新依赖要手补（同 `render_probe.py` 的纪律）。
#
# ⚠️ `ImageCard.swift`（卡外壳）**不在**清单里：它绑着 `ChatStore`，一拖就是整个 App。
#    这里要验的是**排列**，那件事全在 `ImageCardGrid.swift` 里。
SOURCES = [
    'mangox/Localization/AppLanguage.swift',
    'mangox/Theme/CodexTheme.swift',
    'mangox/Theme/CodexFonts.swift',
    'mangox/Models/ImageQuality.swift',
    'mangox/Agent/ImagePipeline.swift',
    'mangox/Views/Chat/ImagePresentation.swift',
    'mangox/Views/Chat/ImageCardGrid.swift',
]

MAIN = r'''
import AppKit
import Foundation
import SwiftUI

let OUT = "OUTDIR"

/// 造一张测试图：底色 + 内框 + 尺寸文字。
///
/// ⚠️ 内框与尺寸文字是**判据的一部分**，不是装饰：
///   · 内框贴边 ⇒ 被裁掉一条边一眼就看得出来（多张走 `fill`）；
///   · 尺寸文字 ⇒ 一眼确认"这张图本来是什么比例"，而不是只看到一块色。
func makeImage(_ name: String, _ w: Int, _ h: Int, hue: CGFloat) -> String {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx

    let rect = NSRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
    NSColor(hue: hue, saturation: 0.48, brightness: 0.78, alpha: 1).setFill()
    NSBezierPath(rect: rect).fill()

    // 内框：贴着一个 6% 的边距 —— 裁切会把这条边切掉，很直观
    let inset = CGFloat(min(w, h)) * 0.06
    let border = NSBezierPath(rect: rect.insetBy(dx: inset, dy: inset))
    border.lineWidth = CGFloat(min(w, h)) * 0.012
    NSColor.white.withAlphaComponent(0.85).setStroke()
    border.stroke()

    // 对角线：单张 `fit` 与多张 `fill` 的裁切方向都能看出来
    let diag = NSBezierPath()
    diag.move(to: NSPoint(x: inset, y: inset))
    diag.line(to: NSPoint(x: CGFloat(w) - inset, y: CGFloat(h) - inset))
    diag.lineWidth = CGFloat(min(w, h)) * 0.006
    NSColor.white.withAlphaComponent(0.35).setStroke()
    diag.stroke()

    let text = "\(w)×\(h)" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: CGFloat(min(w, h)) * 0.13, weight: .semibold),
        .foregroundColor: NSColor.white,
    ]
    // ⚠️ 画在**左上角**而不是正中: 多张走 `fill` 时左右/上下会被裁掉一条，
    //    文字在正中会被切一半 —— 那条切痕比图本身还显眼，反而看不出裁了多少。
    let size = text.size(withAttributes: attrs)
    text.draw(at: NSPoint(x: inset * 2, y: CGFloat(h) - size.height - inset * 2),
              withAttributes: attrs)

    NSGraphicsContext.restoreGraphicsState()

    let png = rep.representation(using: .png, properties: [:])!
    let path = OUT + "/" + name + ".png"
    try! png.write(to: URL(fileURLWithPath: path))
    return path
}

@MainActor
func render(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) {
    let wrapped = view
        .frame(width: width, height: height, alignment: .top)
        .background(CodexTheme.bgChat)
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: wrapped)
    renderer.scale = 2
    guard let img = renderer.nsImage,
          let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("FAIL - 渲染失败: " + name)
        return
    }
    try! png.write(to: URL(fileURLWithPath: OUT + "/" + name + ".png"))
    print("  " + name + ".png  " + "\(Int(width))×\(Int(height))pt @2x")
}

MainActor.assumeIsolated {
    // 四种比例：1:1 / 16:9 / 3:4 / 3:2 —— 混排时才看得出"格子等分"这件事
    let kind: [(Int, Int, CGFloat)] = [
        (1024, 1024, 0.58),   // 方
        (1920, 1080, 0.08),   // 宽
        (768, 1024, 0.92),    // 高
        (1536, 1024, 0.33),   // 横
    ]
    var paths: [String] = []
    for (i, k) in kind.enumerated() {
        paths.append(makeImage("src-\(i)", k.0, k.1, hue: k.2))
    }
    // 缺图场景：路径存在但文件不存在
    let missingPath = OUT + "/definitely-not-here.png"

    func items(_ n: Int, mixed: Bool = true) -> [ImageCardItem] {
        (0 ..< n).map { i in
            ImageCardItem(path: paths[mixed ? i % paths.count : 0],
                          prompt: "第 \(i + 1) 张：画一只在窗台上晒太阳的猫",
                          quality: .best)
        }
    }

    print("渲染中（760pt 宽 = 对话列宽的量级）")
    for n in 1 ... 6 {
        render("grid-\(n)", ImageCardGrid(items: items(n), height: 400) { _ in },
               width: 760, height: 400)
    }
    // 历史轮次尺寸（200pt）—— 单张与 3 张各一张，看缩到一半还认不认得出来
    render("history-1", ImageCardGrid(items: items(1), height: 200) { _ in },
           width: 760, height: 200)
    render("history-3", ImageCardGrid(items: items(3), height: 200) { _ in },
           width: 760, height: 200)
    // 7 张：只画前 6 格（卡头会照实写 7）
    render("grid-7", ImageCardGrid(items: items(7), height: 400) { _ in },
           width: 760, height: 400)
    // 缺图：占位必须说出来，不许留白
    render("missing", ImageCardGrid(items: [
        ImageCardItem(path: missingPath, prompt: "不存在的图", quality: .best),
    ], height: 400) { _ in }, width: 760, height: 400)

    print("")
    print("看图要点: 5 张时第二行那两张必须与第一行**等宽**; 单张不裁边; 缺图有字。")
}
'''


def main():
    if os.path.exists(WORK):
        shutil.rmtree(WORK)
    os.makedirs(OUT)
    with open(os.path.join(WORK, 'main.swift'), 'w', encoding='utf-8') as handle:
        handle.write(MAIN.replace('OUTDIR', OUT))

    binary = os.path.join(WORK, 'probe')
    cmd = ['xcrun', 'swiftc', '-O', 'main.swift']
    cmd += [os.path.join(ROOT, s) for s in SOURCES]
    cmd += ['-o', binary]
    built = subprocess.run(cmd, cwd=WORK, capture_output=True, text=True)
    if built.returncode != 0:
        print('FAIL - 编译探针失败（新增依赖要补进 SOURCES 清单）')
        print((built.stdout or built.stderr)[-3000:])
        return 1

    ran = subprocess.run([binary], capture_output=True, text=True)
    for line in ran.stdout.splitlines():
        if 'CoreText note' in line or 'CTFontLogSystemFontNameRequest' in line:
            continue
        print(line)
    if ran.returncode != 0:
        print((ran.stderr or '')[-2000:])
        return 1
    print("")
    print("输出目录: " + OUT)
    return 0


if __name__ == '__main__':
    sys.exit(main())
