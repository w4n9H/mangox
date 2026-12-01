//
//  ImageCard.swift
//  P21 批 4: 这一轮画出来的图（2026-12-01）。
//
//  ── 它和 `HtmlPreviewCard` 哪里一样、哪里不一样 ──────────────────────────────
//  同（三件事照抄，理由出自 html 卡且同样成立）：
//    ① 挂在该轮**末条 assistant 正文**下面，与轮末账单同一个宿主 —— 产物归属于"这一轮"；
//    ② 只认 `phase == .done` —— 工具卡在模型**决定**调用的那一刻就进 `messages`，那时
//       文件还不存在；不过滤就会显示"图不在了"且**永不自己恢复**（缓存键只看路径）；
//    ③ **一轮结束才上屏**（`store.isStreaming`）—— 中途上屏 = 把草稿推到眼前。
//
//  不同（一条"不许照抄"，写在这里免得被优化掉）：
//    ① 一轮多张**全都上卡**（见下）。html 一轮只产出一个页面，图不是。
//
//  ── ⚠️ 历史轮次不渲染图（2026-12-01 改，与 html 卡同口径）────────────────────
//  批 4 当时的判断是"历史也要真渲染"，理由是 `NSImage` 走 `NSCache`、200pt 缩略成本
//  几乎为零，而"把图退化成文件名"等于这件事根本没做。
//  **成本这条没错，但结论错了** —— 成本低不等于有用：回看历史时一张 240pt 的缩略图
//  认不出细节，却固定占掉十几行高度，把整条对话拉成一条图片带。⇒ 现在历史轮次
//  只画**一行卡头**（提示词 + 张数 + 档位），要看内容得点「预览」展开，展开仍是 240。
//  这与 html 卡同一个形态：**要看的点开，不看的收起来。**
//
//  ── 一轮出多张：不是"取最后一张" ────────────────────────────────────────────
//  生图和写 html 不一样：**每张图都是一次独立的调用、独立的一笔钱**，模型往往是
//  "画三版挑一版"。只显示最后一张，等于把另外两张的钱画掉了却让人看不见。
//  ⇒ 这一轮**所有**画完了的图都上卡，按生成顺序排，用网格摆。
//
//  ── 高度必须是固定值 ────────────────────────────────────────────────────────
//  同 `Tune.htmlPreviewCardHeight` 那条：对话区是 `LazyVStack`，屏外行只拿**估算**高度。
//  一旦卡高由图片内容决定（每张图比例不同），估算就失真 ⇒ 滚动落点用错基准 ⇒ 白屏。
//  ⇒ 卡高只有**两个确定的取值**：折叠 = 卡头 30；展开 = 卡头 30 + 图片区 240。
//    任何一档都不看图片的宽高比，网格自己去分配格子。
//
//  ── 为什么"再来一张"不是直接再调一次 API ─────────────────────────────────
//  文档初稿写的是"用同一提示词再调一次"。**没这么做**：那样会绕开工具面 —— 一次真花了钱
//  的调用不在轨迹里、不在轮末账单里，而"每一次生成在卡上都看得见、都算得清"是 §05 的
//  立项判据。改成**把提示词填回输入框**：用户改一个词再发，钱和痕迹都还在同一条路上。
//  ⚠️ 所以按钮叫「改提示词」，**不叫「重新生成」** —— 后者在本项目别处指的是真·再跑一遍，
//     同一个词两种后果，人点完会等一张永远不来的图。
//

import AppKit
import SwiftUI

// MARK: - 选哪些图

/// 一轮里画出来的图 —— 判据只有这一处（纯函数，冒烟直接打）。
enum ImageCardTarget {

    /// **这一轮所有画完了的图**，按生成顺序（最早在前）。
    ///
    /// ⚠️ 顺序是**正序**（与 `HtmlPreviewTarget.pick` 的逆序相反，那是有意的）：
    ///    html 只显示一份，"最后改的那个"最符合直觉；图是全显示，那就该按**画的先后**排
    ///    —— 模型"画一版 → 看一眼 → 再改一版"的顺序本身就是叙事。
    ///
    /// ⚠️ **只认 `phase == .done`**（同 html 卡那条）：工具卡在模型决定调用的那一刻就进了
    ///    `messages`，`imagePaths` 那时是空的 —— 但更糟的情况是**上一轮同一路径**的残留。
    ///    过滤是必需的，不是优化。
    ///
    /// ⚠️ **去重按绝对路径**：一张图可能被同一条工具卡报两次（`tool_execution_update` 里
    ///    重复的 image 块），也可能是模型先画一张、再"用这张改一下"生成同一路径 ——
    ///    同一条路径在卡上出现两次，人会以为画了两张。
    static func pick(in messages: [ChatMessage], root: String?) -> [ImageCardItem] {
        var out: [ImageCardItem] = []
        var seen: Set<String> = []
        for msg in messages {
            guard case .tool(let t) = msg.content,
                  t.kind == .imageGen,
                  t.phase == .done else { continue }
            for raw in t.imagePaths {
                guard let abs = ImagePresentation.resolvedPath(raw, basePath: root) else { continue }
                guard seen.insert(abs).inserted else { continue }
                out.append(ImageCardItem(path: abs,
                                         prompt: t.title,
                                         quality: quality(from: t)))
            }
        }
        return out
    }

    /// 档位从卡头那句 `"best · ¥0.143"` 里取第一段。
    ///
    /// ⚠️ 解析字符串而不是给 `ToolCall` 加字段：那份 `command` 由 `toolHead` 一次生成、
    ///    是同一条真相的两个消费者（人看的那行 · 这里）。加一个结构化字段 = 两处要一起改，
    ///    而漏掉那一处不会有红灯（档位会静默变成缺省的 best）。
    ///    万一格式变了，回落 `.best` —— 宁可多标一毛四，也不让卡头空着。
    static func quality(from call: ToolCall) -> ImageQuality {
        guard let command = call.command else { return .best }
        let head = command.split(separator: " ").first.map(String.init) ?? ""
        return ImageQuality.resolve(head)
    }

    /// 这一轮该不该挂卡。
    ///
    /// ⚠️ **回合还在跑就先不挂**（同 html 卡，2026-11-26 boss 定）：图的时机是"画完了给我看"，
    ///    不是"边画边直播"。判据用 `store.isStreaming`（会话级回合在途），**不是**"文件写完没"。
    /// ⚠️ `isLive` 决定**画不画图片区**（历史只留一行，要展开得点「预览」）——
    ///    2026-12-01 起与 html 卡同口径，不再是"只影响尺寸"。
    static func hint(isLastGroup: Bool, turnRunning: Bool, items: [ImageCardItem]) -> ImageCardHint? {
        guard !items.isEmpty else { return nil }
        if isLastGroup && turnRunning { return nil }
        return ImageCardHint(items: items, isLive: isLastGroup)
    }

    // MARK: 卡头文案（纯函数 —— 这两句是用户会读的字，值得被断言，而不是只靠肉眼）

    /// 卡头标题：单张就是提示词；多张追加 `+N`，**N = 总数 − 1**（后面还有几张）。
    ///
    /// ⚠️ N 用的是**总数**而不是"显示出来的张数"：超过 6 张时只画前 6 格，但"这一轮一共
    ///    画了几张"才是这句话要回答的问题。写成 `visibleCount − 1` 会让 9 张显示成 `+5`。
    /// ⚠️ 单张**不加** `+0` —— 一句完整的话后面挂个零，读起来像坏了。
    static func headerTitle(firstPrompt: String, totalCount: Int) -> String {
        guard totalCount > 1 else { return firstPrompt }
        return firstPrompt + "  +\(totalCount - 1)"
    }

    /// 卡头档位。
    ///
    /// · 单张：`best · ¥0.143`（带单价 —— 让人能自己算账，§05 那条的配套）；
    /// · 多张且**档位一致**：`N × best`；
    /// · 多张**混档**：只写张数。一句"3 × best"在两档混着画时是**假话**，
    ///   而算账看的是每张自己的工具卡（轨迹里有）。
    ///
    /// ⚠️ N 是**总数**不是"显示出来的张数"：超出 6 格只画 6 张，但钱是按 9 张花的。
    ///    （2026-12-01 之前这里写的是 `shown.count`，9 张会少报 3 张的账。）
    static func headerTier(qualities: [ImageQuality], totalCount: Int) -> String {
        if totalCount == 1, let one = qualities.first {
            return one.rawValue + " · " + one.unitPrice
        }
        let distinct = Set(qualities)
        if distinct.count == 1, let only = distinct.first {
            return "\(totalCount) × " + only.rawValue
        }
        return "\(totalCount)"
    }

    /// 往 `dir` 里放 `filename` 时**绝不覆盖**已有文件：重名就依次试 `-2`、`-3`……
    ///
    /// ⚠️ 为什么不是"覆盖"：那是**用户的目录**，同名文件很可能是他自己放的东西，
    ///    而覆盖是一次静默、不可撤销的删除 —— 比"存成 `xxx-2.png`"难发现得多。
    /// ⚠️ 为什么从 **2** 开始：出现同名就意味着"原件 + 一份副本"，`-1` 读起来像"第一张"。
    /// ⚠️ `exists` 用闭包注入：判据本身是纯函数，冒烟可以不碰文件系统就把规则钉住。
    static func availableDestination(in dir: URL, filename: String,
                                     exists: (String) -> Bool = {
                                         FileManager.default.fileExists(atPath: $0)
                                     }) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        func name(_ n: Int) -> String {
            guard n > 1 else { return filename }
            return ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
        }
        var n = 1
        var url = dir.appendingPathComponent(name(n))
        while exists(url.path) {
            n += 1
            url = dir.appendingPathComponent(name(n))
        }
        return url
    }
}

struct ImageCardHint: Equatable {
    let items: [ImageCardItem]
    /// 是不是"最近一轮"。
    ///
    /// ⚠️ 2026-12-01 改了语义：原来它**只影响尺寸**（400 / 200）、历史照样真渲染缩略图；
    ///    现在它与 html 卡同口径 —— **历史只画一行卡头**，要看内容得点「预览」展开。
    ///    理由：240pt 的缩略图对"回看历史"没有信息量（认不出细节、还占三行高度），
    ///    而它每次滚动都要走一遍解码与布局。要看就点开，不看就一行。
    let isLive: Bool
}

// MARK: - 卡

struct ImageCard: View {

    let hint: ImageCardHint
    /// 由 `ChatView` 传下来（同 `MessageBlockView`）—— 两个动作用到它：
    /// 保存的默认目录（`activeProjectPath`）与「改提示词」回填的 `draft`。
    @ObservedObject var store: ChatStore

    @State private var hovering = false
    @State private var zoomTarget: ZoomTarget?
    @State private var savedNote: String?
    /// 历史轮次的展开态。**只对历史有意义** —— 最近一轮恒展开（`isLive`）。
    @State private var expanded = false

    /// 画不画图片区：最近一轮恒画，历史要用户点过「预览」才画。
    private var showsGrid: Bool { hint.isLive || expanded }

    /// 图片区的总高（不含卡头）。⚠️ 固定值（理由见 `Tune.imageCardHeight`）。
    private var contentHeight: CGFloat { Tune.imageCardHeight }

    private static let gap: CGFloat = 4

    private var shown: [ImageCardItem] { Array(hint.items.prefix(ImageGrid.maxCells)) }

    private var totalCount: Int { hint.items.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if showsGrid {
                Divider().overlay(CodexTheme.divider)
                // 网格是**独立的一层**（`ImageCardGrid`）：它只吃 items + 高度，零 store 依赖，
                // 于是 `scripts/diag/imagecard_probe.py` 能把真源码离屏渲成 PNG 看排列。
                ImageCardGrid(items: hint.items, height: contentHeight) { item in
                    zoomTarget = ZoomTarget(path: item.path)
                }
                .padding(Self.gap)
            }
        }
        .background(CodexTheme.bgCard)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(CodexTheme.divider, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .sheet(item: $zoomTarget) { target in
            ImageFullSheet(path: target.path) { zoomTarget = nil }
        }
    }

    // MARK: 卡头

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.textTertiary)
            // ⚠️ `verbatim`: 提示词是**用户/模型写的内容**，不是界面文案 ——
            //    走 `LocalizedStringKey` 会把它当 key 去查表（查不到就原样，白查一次），
            //    而万一某个提示词恰好撞上词表的 key（"关闭" / "重试"），它就会被**翻译**
            //    ⇒ 卡头写的不是当初那句话。
            Text(verbatim: titleText)
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(verbatim: tierText)
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.textTertiary)
            // 历史轮次只留一行 ⇒ 它唯一的主动作就是"点开看看"。
            // ⚠️ 与下面三个 hover 按钮**并存**（不像 html 卡那样互斥）：历史图照样能保存、
            //    复制提示词、改提示词 —— 那些动作跟"展开"没有关系。
            if !hint.isLive {
                action(expanded ? L("收起") : L("预览"),
                       expanded ? "chevron.up" : "eye") {
                    expanded.toggle()
                }
            }
            if hovering && savedNote == nil {
                // 三个按钮只在悬停时出现 —— 常驻会跟"这一轮画了什么"抢注意力，
                // 而它们 95% 的时间不会被点（同 `HtmlPreviewCard` / `footerToolbar` 那条取舍）。
                // ⚠️ `&& savedNote == nil`：结果文字与三按钮**抢同一块地方**（都在 trailing）。
                //    否则点完保存、鼠标还停在卡上 ⇒ 结果被按钮盖住 ⇒ 看起来"点了没反应"。
                action(saveTitle, "square.and.arrow.down") { saveToWorkspace() }
                action(L("复制提示词"), "doc.on.doc") { copyPrompt() }
                // ⚠️ 文案**不能说「重新生成」** —— 它只是把提示词填回输入框，一张图都不会重画。
                //    「重新生成」在别处指的是真·再跑一遍（消息重发），同一个词两种后果 = 点完等不到图。
                action(L("改提示词"), "square.and.pencil") { refillPrompt() }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .overlay(alignment: .trailing) {
            // 保存的结果只在这里闪一下 —— 弹一个 alert 去说"存好了"是过度反应，
            // 而不说又等于"点了没反应"（同一个毛病在分享那条记过）。
            if let savedNote {
                Text(savedNote)
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.toolDone)
                    .padding(.trailing, 10)
                    .transition(.opacity)
            }
        }
    }

    /// 多张时保存的是**这一轮全部**，不是第一张 —— 文案必须跟着变，
    /// 否则"保存到工作区"会让人以为剩下几张也一起走了（它们没有）。
    private var saveTitle: String {
        totalCount > 1 ? L("保存这一轮全部") : L("保存到工作区")
    }

    /// 单张：提示词原文。多张：提示词 + ` +N`（想看的细节是"这一轮在画什么"，
    /// 张数用一个小后缀就够，不值得为它挤掉标题）。
    private var titleText: String {
        ImageCardTarget.headerTitle(firstPrompt: shown.first?.prompt ?? "",
                                    totalCount: totalCount)
    }

    /// 卡头那行小字。规则见 `ImageCardTarget.headerTier`。
    ///
    /// ⚠️ 传**全部 items** 的档位（不是 `shown`）：混档判断要按整轮算，而 `shown` 被
    ///    6 格上限截短了 —— 9 张里后 3 张是另一档时，只看前 6 张会给出"3 × best"那句假话。
    private var tierText: String {
        ImageCardTarget.headerTier(qualities: hint.items.map(\.quality), totalCount: totalCount)
    }

    private func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9))
                Text(title).font(.system(size: 10))
            }
            .foregroundStyle(CodexTheme.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    // MARK: 动作

    /// 存到工作区。**唯一会把图挪出会话目录的动作**，所以必须是人点的（§06）。
    ///
    /// ⚠️ 单张走 `NSSavePanel`（选文件名），**多张走 `NSOpenPanel` 选目录** —— 一轮三张时
    ///    逐个弹三次面板是折磨，而"只存第一张"是骗人（见 `saveTitle`）。
    private func saveToWorkspace() {
        let items = hint.items
        guard !items.isEmpty else { return }
        if items.count == 1 { saveOne(items[0]) } else { saveAll(items) }
    }

    private func saveOne(_ item: ImageCardItem) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = (item.path as NSString).lastPathComponent
        if let root = store.activeProjectPath, !root.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: root)
        }
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            // 目标已存在 ⇒ 先删再拷。**"是否替换"是面板问的**（NSSavePanel 在撞名时会先问一次），
            // 所以这里不会绕过任何一步确认。
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: item.path), to: dest)
            note(L("已保存"))
        } catch {
            note(L("存不进去：") + error.localizedDescription)
        }
    }

    private func saveAll(_ items: [ImageCardItem]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("存到这里")
        panel.message = L("选一个目录，这一轮画的图都存进去")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        var saved = 0
        for item in items {
            let src = URL(fileURLWithPath: item.path)
            // 撞名不覆盖，依次加序号（规则见 `ImageCardTarget.availableDestination`）。
            let dest = ImageCardTarget.availableDestination(in: dir, filename: src.lastPathComponent)
            if (try? FileManager.default.copyItem(at: src, to: dest)) != nil { saved += 1 }
        }
        // 一张都没成功时不报"存好了 \(0) 张" —— 那是把失败说成成功。
        if saved == items.count {
            note(L("这一轮的图都存好了") + " (\(saved))")
        } else {
            note(L("有图没存进去") + " (\(saved)/\(items.count))")
        }
    }

    private func copyPrompt() {
        guard let item = shown.first else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.prompt, forType: .string)
        note(L("提示词已复制"))
    }

    /// 把提示词填回输入框 —— **不直接再调 API**（理由见文件头最后一段）。
    private func refillPrompt() {
        guard let item = shown.first else { return }
        store.draft = item.prompt
        note(L("提示词已填回输入框"))
    }

    /// 结果显示两秒后自己消失。⚠️ 不用 alert：为了"存好了"三个字弹一个模态，
    /// 比不提示更烦；而什么都不说等于"点了没反应"。
    private func note(_ text: String) {
        savedNote = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if savedNote == text { savedNote = nil }
        }
    }
}

/// 大图 sheet 的 `item` 载体（`String` 不能直接当 `Identifiable`）。
private struct ZoomTarget: Identifiable {
    let path: String
    var id: String { path }
}

