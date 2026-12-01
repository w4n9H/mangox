//
//  ImageCardGrid.swift
//  P21 批 4: 一轮 N 张图怎么摆（2026-12-01）。
//
//  ── 为什么这一半单独成文件 ──────────────────────────────────────────────────
//  "自动排列"是这一批里唯一**只能靠眼睛判**的东西 —— 列数算错、最后一行没补齐、
//  单张没放大，编译全过、断言全绿，界面就是难看。所以要能**离屏渲染出来看**，
//  而 `ImageCard`（卡外壳）绑着 `ChatStore`，一拖就是整个 App。
//  ⇒ 拆两层：这一层只吃 `[ImageCardItem] + 高度`，零 store、零动作、零 `ChatMessage`，
//    于是 `scripts/diag/imagecard_probe.py` 能只编译它并把真源码渲成 PNG。
//  ⚠️ 这不是"为了测试而拆"：卡外壳（动作 / sheet / 结果提示）与网格布局本来就没有共同状态，
//     挤在一个 struct 里只是历史原因。
//
//  ── 排列规则（boss 2026-12-01 定的）─────────────────────────────────────────
//  1 张 → 放大；2–3 张 → 横排；4 张 → 2×2；5–6 张 → 2×3（**2 行 3 列**，屏幕是宽的）。
//  超过 6 张只画前 6 格，但卡头照实写总数（`ImageCardTarget.headerTitle`）。
//
//  ── 高度为什么是参数而不是自适应 ────────────────────────────────────────────
//  同 `Tune.htmlPreviewCardHeight`：对话区是 `LazyVStack`，屏外行只拿估算高度；
//  一旦卡高由图片比例决定，估算就失真 ⇒ 滚动落点用错基准 ⇒ 白屏。
//

import AppKit
import SwiftUI

// MARK: - 一张图在卡上的身份

/// `path` 是绝对路径（已解析、已确认是这一轮真画出来的）。
struct ImageCardItem: Equatable, Identifiable {
    let path: String
    /// 提示词原文 —— 卡头标题 + 「复制提示词」都用它。
    ///
    /// ⚠️ `ToolCall.title` 对生图**不截断**（见 `PiRpcTransport.toolHead` 那条）：
    ///    截断的提示词复制出去就废了，而卡头显示本来就有 `lineLimit(1)` 管着。
    let prompt: String

    /// 这张是用哪个档位画的 —— 卡头要按它算账（同一轮里可能两档混着画）。
    ///
    /// ⚠️ 它不是"写死的当前设置"：读的是**那次调用**的档位（从工具卡那句
    ///    `"best · ¥0.143"` 反解）。否则用户中途改了设置，回看老图会被标成新价钱。
    let quality: ImageQuality

    var id: String { path }
}

// MARK: - 网格规则

/// 一轮 N 张图怎么摆。**纯函数**，冒烟直接打（这是批 4 最该被钉住的一处）。
enum ImageGrid {

    /// 一屏最多摆几格。超过就只画前 6 张（卡头照实写总数）。
    ///
    /// ⚠️ 不提供"+N 展开"：那要引入第二个展开态、第二次布局、以及在 `LazyVStack` 里
    ///    变高度的风险。而"一轮画 7 张以上"本身就不该发生 —— §05 那条"一次一张、
    ///    每次都看得见"就是冲着"别一屏画十张"去的。真到那一步再说。
    static let maxCells = 6

    /// 列数。
    static func columns(for count: Int) -> Int {
        switch count {
        case ..<2:  return 1     // 0 / 1：单张大图
        case 2:     return 2     // 并排
        case 3:     return 3     // 三等分横排
        case 4:     return 2     // 2×2
        default:    return 3     // 5 / 6：2×3
        }
    }

    /// 行数（向上取整 —— 5 张 + 3 列 = 2 行）。
    static func rows(for count: Int) -> Int {
        let c = columns(for: count)
        return (max(count, 1) + c - 1) / c
    }

    /// 实际画几张。
    static func visibleCount(_ count: Int) -> Int { min(count, maxCells) }

    /// 每一行有几格（最后一行可能不满）。
    static func rowSizes(for count: Int) -> [Int] {
        let shown = visibleCount(count)
        let c = columns(for: shown)
        var out: [Int] = []
        var left = shown
        while left > 0 {
            let take = min(c, left)
            out.append(take)
            left -= take
        }
        return out
    }

    /// 按列数切成若干行（最后一行可能不满）。网格渲染与冒烟共用这一处。
    static func slice(_ items: [ImageCardItem]) -> [[ImageCardItem]] {
        let shown = Array(items.prefix(maxCells))
        let cols = columns(for: shown.count)
        var out: [[ImageCardItem]] = []
        var i = 0
        while i < shown.count {
            let end = min(i + cols, shown.count)
            out.append(Array(shown[i ..< end]))
            i = end
        }
        return out
    }
}

// MARK: - 网格

/// 只画格子。**不含卡头、不含动作** —— 那两样在 `ImageCard` 里。
struct ImageCardGrid: View {

    let items: [ImageCardItem]
    /// 图片区总高（不含卡头）。固定值，理由见文件头。
    let height: CGFloat
    let onOpen: (ImageCardItem) -> Void

    private static let gap: CGFloat = 4

    private var rows: [[ImageCardItem]] { ImageGrid.slice(items) }
    private var cols: Int { ImageGrid.columns(for: ImageGrid.visibleCount(items.count)) }
    private var isSingle: Bool { ImageGrid.visibleCount(items.count) == 1 }

    var body: some View {
        GeometryReader { geo in
            let cellW = (geo.size.width - Self.gap * CGFloat(max(cols - 1, 0))) / CGFloat(max(cols, 1))
            let cellH = (geo.size.height - Self.gap * CGFloat(max(rows.count - 1, 0)))
                / CGFloat(max(rows.count, 1))
            VStack(spacing: Self.gap) {
                ForEach(rows.indices, id: \.self) { ri in
                    HStack(spacing: Self.gap) {
                        ForEach(rows[ri]) { item in
                            ImageCellView(item: item, isSingle: isSingle) { onOpen(item) }
                                .frame(width: cellW, height: cellH)
                        }
                        // 不满的那一行用透明占位补齐 —— 否则 5 张（3 + 2）的第二行
                        // 每格是 1/2 宽，比第一行的 1/3 宽一截，网格看起来就是错的。
                        ForEach(0 ..< max(cols - rows[ri].count, 0), id: \.self) { _ in
                            Color.clear.frame(width: cellW, height: cellH)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height)
        .clipped()
    }
}

// MARK: - 一格

struct ImageCellView: View {
    let item: ImageCardItem
    /// 单张时用 `fit`（完整显示，不裁）；多张时 `fill` + 裁（等分格子里比例必须一致）。
    let isSingle: Bool
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Color.clear
            .overlay {
                if let img = image {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: isSingle ? .fit : .fill)
                } else {
                    // 静默留白会被读成渲染 bug（同 html 卡那条）⇒ 照实说。
                    missing
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay {
                if hovering {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(CodexTheme.accent.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .onHover { hovering = $0 }
            .help(item.prompt)
    }

    /// 单张走**原图**（要清晰）；多张走**缩略**
    /// （按展示尺寸降采样 —— `CGImageSource` 的 thumbnail 通路，见 `ImagePipeline.cachedThumbnail`）。
    private var image: NSImage? {
        isSingle
            ? ImagePipeline.cachedImage(atPath: item.path)
            : ImagePipeline.cachedThumbnail(atPath: item.path, maxPixels: 800)
    }

    private var missing: some View {
        VStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 12))
            Text("文件不在了")
                .font(.system(size: 9))
        }
        .foregroundStyle(CodexTheme.textMuted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.bgPill)
    }
}
