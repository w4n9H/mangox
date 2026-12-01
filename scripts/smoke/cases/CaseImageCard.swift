//
//  CaseImageCard.swift
//  P21 批 4: 图片卡的**选图**与**排版**（2026-12-01）。
//
//  ── 这个文件判什么 ───────────────────────────────────────────────────────────
//  ① **网格规则**（boss 定的）：1 张放大、2–3 张横排、4 张 2×2、5–6 张 2×3。
//     这几条是**产品决定**，写错了没有编译信号 —— 1 张排成 2 列、5 张排成 4 列，
//     界面照常出来，只是看着不对。
//  ② **选图**：只认 `.imageGen`（不是 `.image`，那是读图）、只认 `.done`（否则图上屏时
//     文件还不存在）、按**生成顺序**、同路径去重。
//  ③ **产物认领**：工具回执文本里的路径要能变成 `imagePaths`（2026-12-01 补的 —— 这条断链
//     让"图存了、钱付了、卡不出现"整整一版没有报错）。
//  ④ **上屏时机**：最后一组在跑时不挂；历史轮次 `isLive = false`（只影响尺寸）。
//  ⑦ **多张保存**：撞名依次加序号，**绝不覆盖**用户目录里的同名文件。
//
//  ⚠️ 文案不判（`L()` 吃用户语言设置，钉死中文会在英文环境下假红）。
//

import AppKit
import Foundation

extension SmokeMain {

    /// 造一张"画完的"生图工具卡。
    ///
    /// ⚠️ `command` 必须与 `PiRpcTransport.toolHead` **逐字同格式**（`<档位> · <单价>`）：
    ///    卡头的档位是从这一句反解出来的（`ImageCardTarget.quality(from:)`），
    ///    夹具写成别的样子就等于在测一个现实中不存在的输入。
    static func imageCall(paths: [String], prompt: String = "一只猫",
                          quality: ImageQuality = .best,
                          phase: ToolPhase = .done,
                          kind: ToolKind = .imageGen) -> ToolCall {
        ToolCall(kind: kind,
                 title: prompt,
                 command: quality.rawValue + " · " + quality.unitPrice,
                 phase: phase,
                 imagePaths: paths)
    }

    static func imageMessages(_ calls: [ToolCall]) -> [ChatMessage] {
        calls.map { ChatMessage(role: .assistant, content: .tool($0)) }
    }

    @MainActor
    static func caseImageCard() async {
        print("== T-ICARD 图片卡: 网格规则 / 选图 / 档位 / 上屏时机 ==")

        // ── ① 网格规则 ────────────────────────────────────────────────────────
        // (张数, 期望列数, 期望行数)
        let table: [(Int, Int, Int)] = [
            (1, 1, 1),
            (2, 2, 1),
            (3, 3, 1),
            (4, 2, 2),
            (5, 3, 2),   // 3 + 2
            (6, 3, 2),   // 3 + 3
        ]
        for (n, cols, rows) in table {
            let gotCols = ImageGrid.columns(for: n)
            let gotRows = ImageGrid.rows(for: n)
            check(gotCols == cols && gotRows == rows,
                  "T-ICARD ①\(n) 张 ⇒ \(cols) 列 × \(rows) 行 (实测 \(gotCols) × \(gotRows))")
        }
        // 反例自证: 如果 `columns` 恒返回 3，上面 1/2/4 张那三行会红 —— 验一下它真的分档。
        check(Set([ImageGrid.columns(for: 1), ImageGrid.columns(for: 2),
                   ImageGrid.columns(for: 3), ImageGrid.columns(for: 4)]).count == 3,
              "T-ICARD ①列数真的分档（不是恒等于某一个值）")

        // 2×3 的「3」是**列**不是行 —— 屏幕是宽的，列先满。
        check(ImageGrid.columns(for: 5) == 3 && ImageGrid.rows(for: 5) == 2,
              "T-ICARD ①5 张 = 3 列 2 行（不是 2 列 3 行）")

        // 行切片: 5 张按 3 列切 = [3, 2]（最后一行不满）
        check(ImageGrid.rowSizes(for: 5) == [3, 2],
              "T-ICARD ①5 张切成 [3, 2] (实测 \(ImageGrid.rowSizes(for: 5)))")
        check(ImageGrid.rowSizes(for: 4) == [2, 2],
              "T-ICARD ①4 张切成 [2, 2]")
        check(ImageGrid.rowSizes(for: 3) == [3],
              "T-ICARD ①3 张一行放下")
        check(ImageGrid.rowSizes(for: 1) == [1],
              "T-ICARD ①单张就是单格")

        // 上限 6 格；超过只画前 6 张
        check(ImageGrid.maxCells == 6, "T-ICARD ①一屏最多 6 格")
        check(ImageGrid.visibleCount(9) == 6, "T-ICARD ①9 张只画前 6 张")
        check(ImageGrid.visibleCount(6) == 6 && ImageGrid.visibleCount(2) == 2,
              "T-ICARD ①没超上限就全画")

        // ── ② 选图 ────────────────────────────────────────────────────────────
        let a = "/tmp/mx-card-a.png", b = "/tmp/mx-card-b.png", c = "/tmp/mx-card-c.png"

        // 正序: 画一张、再画一张 ⇒ 卡上顺序与生成顺序一致
        let ordered = ImageCardTarget.pick(
            in: imageMessages([imageCall(paths: [a], prompt: "第一张"),
                               imageCall(paths: [b], prompt: "第二张")]),
            root: nil)
        check(ordered.map(\.path) == [a, b],
              "T-ICARD ②按生成顺序（正序），不是倒序 (实测 \(ordered.map(\.path)))")
        check(ordered.first?.prompt == "第一张", "T-ICARD ②提示词跟着那张图走")

        // ⚠️ 反例: 读图（`kind == .image`）**不许**混进来。
        //    它也有 `imagePaths`，判据只写 `imagePaths 非空` 的话，读过的图会全部跑到卡上。
        let withRead = ImageCardTarget.pick(
            in: imageMessages([imageCall(paths: [c], kind: .image)]),
            root: nil)
        check(withRead.isEmpty,
              "T-ICARD ②反例: 读图 (.image) 不进生图卡 (实测 \(withRead.count) 张)")

        // ⚠️ 只认 `.done`：还在跑的那张图文件还不存在，上屏就是"文件不在了"且永不恢复。
        let running = ImageCardTarget.pick(
            in: imageMessages([imageCall(paths: [a], phase: .running)]),
            root: nil)
        check(running.isEmpty, "T-ICARD ②还在跑 (.running) 的不上卡")
        let queued = ImageCardTarget.pick(
            in: imageMessages([imageCall(paths: [a], phase: .queued)]),
            root: nil)
        check(queued.isEmpty, "T-ICARD ②排队中 (.queued) 的不上卡")

        // 同路径去重（模型"用这张改一下"生成同一路径时会出现）
        let dup = ImageCardTarget.pick(
            in: imageMessages([imageCall(paths: [a]), imageCall(paths: [a])]),
            root: nil)
        check(dup.count == 1, "T-ICARD ②同路径只出现一次 (实测 \(dup.count) 次)")

        // 一张卡里多条 imagePaths 也都要收（一次调用落了两张的老数据）
        let multi = ImageCardTarget.pick(in: imageMessages([imageCall(paths: [a, b])]), root: nil)
        check(multi.map(\.path) == [a, b], "T-ICARD ②同一条卡的多个路径都收")

        // 相对路径按 root 解析；解析不出来就跳过（不猜）
        let rel = ImageCardTarget.pick(in: imageMessages([imageCall(paths: ["out/x.png"])]),
                                       root: "/work")
        check(rel.first?.path == "/work/out/x.png",
              "T-ICARD ②相对路径按项目根解析 (实测 \(rel.first?.path ?? "nil"))")
        let noRoot = ImageCardTarget.pick(in: imageMessages([imageCall(paths: ["out/x.png"])]),
                                          root: nil)
        check(noRoot.isEmpty, "T-ICARD ②没有基准就不猜（跳过而不是拼一个错的）")

        // ── ③ 产物认领：工具回执里的路径必须能变成 `imagePaths` ────────────────
        // ⚠️ 这一组补的是批 4 漏掉的**整条断链**（2026-12-01 实测才发现）：
        //    `imagePaths` 全仓只有一个写入点，它认的是工具结果里的 **image content block**，
        //    而生图扩展**刻意**只回文本（base64 不进上下文）⇒ 图存了盘、钱付了、
        //    卡永远不出现，而且**零报错**。批 4 的用例是手工造 `imagePaths` 去测
        //    "选图对不对"，从没测"paths 会不会被填上" —— 正是"冒烟绿 ≠ 改对了"。
        let owner = UUID()
        let sessionDir = "/Users/someone/.mangox/attachments/" + owner.uuidString
        let p1 = sessionDir + "/A1.png"
        let p2 = sessionDir + "/B2.png"
        let has: (String) -> Bool = { $0 == p1 || $0 == p2 }
        func claimed(_ text: String, _ exists: @escaping (String) -> Bool = { _ in true }) -> [String] {
            PiRpcTransport.imageGenPaths(in: text, owner: owner,
                                         directory: sessionDir, exists: exists)
        }

        // 中文回执（`Result.summaryLine` 的真实形状）
        check(claimed("图已存好 · " + p1 + " · 1024×1024", has) == [p1],
              "T-ICARD ③中文回执里的路径能被认出来")
        // 英文回执：分隔符与语序都变了，但**目录前缀没变** ⇒ 照样认得出。
        // 这一条是"为什么按前缀认、不按格式切"的守门。
        check(claimed("Image saved · " + p2 + " · 1024x1024", has) == [p2],
              "T-ICARD ③英文回执也能认（不解析格式，只认目录前缀）")
        // 一段话里提到两张（模型复述了两个路径）⇒ 都收，顺序按出现顺序
        check(claimed("图已存好 · " + p1 + " · 1024×1024；另一张 " + p2, has) == [p1, p2],
              "T-ICARD ③一段话里两个路径都收 (实测 \(claimed("图已存好 · " + p1 + " · 1024×1024；另一张 " + p2, has)))")

        // 反例①: 文件真不在了 ⇒ 不认。认了就是"卡上一张打不开的图"，比没有卡更糟。
        check(claimed("图已存好 · " + p1, { _ in false }).isEmpty,
              "T-ICARD ③反例: 文件不在了就不认")
        // 反例②: 不是本会话目录下的路径 ⇒ 不认（别人的图、用户自己的图都不许混进来）
        check(claimed("图已存好 · /Users/someone/Pictures/cat.png", { _ in true }).isEmpty,
              "T-ICARD ③反例: 别的目录的路径不认")
        // 反例③: 只提到目录本身、斜杠后面没东西 ⇒ 不认（否则会认出一条"目录"当图）
        check(claimed("存到 " + sessionDir + "/ 里了", { _ in true }).isEmpty,
              "T-ICARD ③反例: 只提到目录不认")

        // ── ④ 上屏时机 ────────────────────────────────────────────────────────
        let items = ImageCardTarget.pick(in: imageMessages([imageCall(paths: [a])]), root: nil)
        check(ImageCardTarget.hint(isLastGroup: true, turnRunning: true, items: items) == nil,
              "T-ICARD ④最后一组还在跑 ⇒ 不挂（同 html 卡那条）")
        check(ImageCardTarget.hint(isLastGroup: false, turnRunning: true, items: items) != nil,
              "T-ICARD ④历史组不受「在跑」影响")
        check(ImageCardTarget.hint(isLastGroup: true, turnRunning: false,
                                   items: []) == nil,
              "T-ICARD ④这一轮没画东西 ⇒ 不挂")
        let live = ImageCardTarget.hint(isLastGroup: true, turnRunning: false, items: items)
        check(live?.isLive == true, "T-ICARD ④最近一轮 isLive = true（图片区恒展开）")
        let past = ImageCardTarget.hint(isLastGroup: false, turnRunning: false, items: items)
        check(past?.isLive == false,
              "T-ICARD ④历史轮次 isLive = false（只画一行卡头，点「预览」才展开）")
        // ⚠️ 卡高与滚动看门狗是**联动**的，而这条以前一条断言都没有 —— 改坏它零红灯。
        //    卡撑开那一下的 `gap` 约等于卡高，只有 `gap > healthyGap` 才会被「欠冲」
        //    那条接住并补一拍到底；卡高一压到阈值以下，视口会停在卡下方一带空白上。
        //    2026-12-01 把图片卡从 400 降到 240 时，240 的阈值正好卡在边界（`240 > 240` 假）。
        check(min(Tune.imageCardHeight, Tune.htmlPreviewCardHeight) > ChatFollowWatchdog.healthyGap,
              "T-ICARD ④两张产物卡都高于跟随阈值（撑开才补得到底）实测卡 \(Tune.imageCardHeight)")

        // ── ⑤ 卡头文案 ────────────────────────────────────────────────────────
        // 这两句是用户会读的字。⚠️ 判的是**规则**不是"复述实现"：
        //   `+N` 的 N 必须是"总数 − 1"（不是总数、也不是显示张数 − 1）。

        // 单张: 就是提示词，不追加 +0
        check(ImageCardTarget.headerTitle(firstPrompt: "一只猫", totalCount: 1) == "一只猫",
              "T-ICARD ⑤单张不加 +0（一句完整的话后面挂个零像坏了）")
        // 5 张: +4（后面还有 4 张）
        let t5 = ImageCardTarget.headerTitle(firstPrompt: "一只猫", totalCount: 5)
        check(t5.hasSuffix("+4"), "T-ICARD ⑤5 张后缀是 +4 (实测 \(t5))")
        // ⚠️ 反例: 常见错法是写成总数（+5，把第一张也算了）。这条专门钉它。
        check(!t5.hasSuffix("+5"), "T-ICARD ⑤反例: 不是 +5（第一张不能算进「还有几张」）")
        // 超过 6 张也只画 6 格，但"一共几张"要照实说: 9 张 ⇒ +8
        let t9 = ImageCardTarget.headerTitle(firstPrompt: "猫", totalCount: 9)
        check(t9.hasSuffix("+8"),
              "T-ICARD ⑤9 张后缀是 +8（按总数算，不是按显示的 6 张算 +5）实测 \(t9)")

        // 档位小字。
        //
        // ⚠️ 这里要传**档位本身**，而不是只看"有没有写出来"：卡头是唯一的账目出口，
        //    "写了个错的钱数"和"没写"一样坏。批 5 那条只剩一档时的断言（只查 image-01）
        //    在有 H3 之后会**恒真** —— 因为单张永远命中第一个分支。
        let one = ImageCardTarget.headerTier(qualities: [.best], totalCount: 1)
        check(one == "best · ¥0.143",
              "T-ICARD ⑤单张带档位与真单价 (实测 \(one))")
        // ⚠️ 反例: 同一句话换成 fast 必须换一个钱数，否则上面那条是靠"恒返回一句常量"过的。
        let oneFast = ImageCardTarget.headerTier(qualities: [.fast], totalCount: 1)
        check(oneFast == "fast · ¥0.025",
              "T-ICARD ⑤反例: fast 单张写 0.025，不写 best 的价 (实测 \(oneFast))")
        // 多张: N × 档位
        let three = ImageCardTarget.headerTier(qualities: [.best, .best, .best], totalCount: 3)
        check(three == "3 × best", "T-ICARD ⑤3 张 ⇒ `3 × best` (实测 \(three))")
        // ⚠️ 混档时**不许**写「N × 某档」—— 一句"3 × best"在两档混着画时是假话。
        let mixed = ImageCardTarget.headerTier(qualities: [.best, .fast, .best], totalCount: 3)
        check(mixed == "3",
              "T-ICARD ⑤混档只写张数（写 `3 × best` 是假话）实测 \(mixed)")
        // ⚠️ 超出 6 张时 N 用**总数**：钱按画出来的算，不是按显示出来的算。
        //    第一版这里写的是 `shown.count`，9 张会少报 3 张的账。
        let many = ImageCardTarget.headerTier(qualities: Array(repeating: .best, count: 9),
                                             totalCount: 9)
        check(many == "9 × best",
              "T-ICARD ⑤9 张报 9（不是显示出来的 6）实测 \(many)")

        // ⚠️ 卡头的档位是**从 command 那句反解**出来的（`ImageCardTarget.quality(from:)`）。
        //    这条判的是"写进去的能读回来"—— 两边任一侧改了格式，卡上就会静默变回默认档，
        //    而钱是按另一档扣的。0.4.1 的夹具写的是**模型名**（`image-01`）而不是 rawValue，
        //    那时只有一档所以看不出来；现在它会解成 `.best`（错的），所以夹具也一并改了。
        let fastCall = imageCall(paths: ["out/x.png"], quality: .fast)
        let bestCall = imageCall(paths: ["out/y.png"], quality: .best)
        // 一正一反合成一条: fast 读得回 + best 也读得回 —— 后者钉住"不是恒返回某一个值"。
        checkMirror(ImageCardTarget.quality(from: fastCall) == .fast,
                    ImageCardTarget.quality(from: bestCall) == .best,
                    "T-ICARD ⑤command 里的档位两个档都读得回（不是恒返回某一个值）实测 "
                    + "\(ImageCardTarget.quality(from: fastCall)) / \(ImageCardTarget.quality(from: bestCall))")
        // 没有 command（老消息）⇒ 回落 best，卡头不许空着。
        let noCommand = ToolCall(kind: .imageGen, title: "猫", command: nil,
                                 phase: .done, imagePaths: [])
        check(ImageCardTarget.quality(from: noCommand) == .best,
              "T-ICARD ⑤没有 command 时回落 best（宁可多标一毛四，也不让卡头空着）")

        // ── ⑥ 与 html 卡的顺序 ────────────────────────────────────────────────
        // 顺序写在 `MessageBlockView.body` 里（图在前、html 在后）。判据是**两个 hint 同时
        // 存在时都能读到** —— 顺序本身由源码保证（那条注释写明"不许按时间排"）。
        // ⚠️ 这条判的是"两张卡不互斥"，不是顺序 —— 顺序没有纯函数可判，记在未验项里。
        let both = ImageCardTarget.hint(isLastGroup: true, turnRunning: false, items: items)
        check(both != nil, "T-ICARD ⑥与 html 卡互不排斥（同一轮可以两张卡都有）")

        // ── ⑦ 多张保存：撞名**绝不覆盖** ──────────────────────────────────────
        // 规则在 `ImageCardTarget.availableDestination`。⚠️ 覆写用户的同名文件是一次
        // 静默、不可撤销的删除 —— 比"存成 a-2.png"难发现得多，所以要钉住。
        // `exists` 用闭包注入 ⇒ 这条判据不碰文件系统。
        let dir = URL(fileURLWithPath: "/tmp/icard-⑦")
        var taken: Set<String> = []
        func dest(_ name: String) -> String {
            ImageCardTarget.availableDestination(in: dir, filename: name) { taken.contains($0) }
                .lastPathComponent
        }

        let d1 = dest("a.png")
        check(d1 == "a.png", "T-ICARD ⑦空目录用原名 (实测 \(d1))")

        taken.insert(dir.appendingPathComponent(d1).path)
        let d2 = dest("a.png")
        check(d2 == "a-2.png", "T-ICARD ⑦撞一次 ⇒ a-2.png (实测 \(d2))")
        // ⚠️ 反例：常见写法是 `-1`，但"出现同名"意味着原件 + 副本，`-1` 读起来像"第一张"。
        check(d2 != "a-1.png", "T-ICARD ⑦反例: 不是 a-1.png（从 2 开始）")

        taken.insert(dir.appendingPathComponent(d2).path)
        let d3 = dest("a.png")
        check(d3 == "a-3.png", "T-ICARD ⑦撞两次 ⇒ a-3.png（连续递增，不是一直 -2）(实测 \(d3))")

        // 没有扩展名的文件不许拼出 "name-2." 这种尾巴。
        taken.insert(dir.appendingPathComponent(dest("README")).path)
        let dNoExt = dest("README")
        check(dNoExt == "README-2", "T-ICARD ⑦无扩展名不产生尾部点 (实测 \(dNoExt))")

        // ── ⑧ 分享图必须带上这一轮的图（2026-12-01）────────────────────────────
        // 用户报的："分享出去只有正文，图没跟走 —— html view 都支持了"。
        // ⚠️ 这一段是那条需求的守门：没有它，"把 imageItems 从分享链路里摘掉"零红灯。
        let contentW = Tune.shareWidth - Tune.sharePadding * 2
        check(ShareCardText.stripWidth(itemCount: 0) == 0,
              "T-ICARD ⑧没有图 ⇒ 宽度 0（不占位）")
        // 单张**不撑满**：撑满会得到 240×240 的图居中夹在两百多 pt 空白里。
        checkMirror(ShareCardText.stripWidth(itemCount: 1) == Tune.imageCardHeight,
                    ShareCardText.stripWidth(itemCount: 1) < contentW,
                    "T-ICARD ⑧单张宽度 = 图高且比内容区窄（正方形，不撑满）实测 "
                    + "\(ShareCardText.stripWidth(itemCount: 1)) / 内容区 \(contentW)")
        check(ShareCardText.stripWidth(itemCount: 2) == Tune.imageCardHeight * 2 + 4,
              "T-ICARD ⑧2 张并排（两格 + 一个缝）实测 \(ShareCardText.stripWidth(itemCount: 2))")
        // 3 张起就超内容宽 ⇒ 封顶。6 张是 3 列 2 行，宽度仍是封顶值（行数不加宽）。
        check(ShareCardText.stripWidth(itemCount: 3) == contentW,
              "T-ICARD ⑧3 张封顶到内容宽实测 \(ShareCardText.stripWidth(itemCount: 3))")
        check(ShareCardText.stripWidth(itemCount: 6) == contentW,
              "T-ICARD ⑧6 张（3 列）宽度不超内容区实测 \(ShareCardText.stripWidth(itemCount: 6))")

        // 真渲染一张 —— 上面几条只钉住"宽度算得对"，钉不住"图真的画进去了"。
        let px = 64
        let img = NSImage(size: NSSize(width: px, height: px))
        img.lockFocus()
        NSColor.systemOrange.setFill()
        NSRect(x: 0, y: 0, width: px, height: px).fill()
        img.unlockFocus()
        if let tiff = img.tiffRepresentation,
           let bm = NSBitmapImageRep(data: tiff),
           let pngData = bm.representation(using: .png, properties: [:]) {
            let f = dir.appendingPathComponent("share-fixture.png")
            try? pngData.write(to: f)
            let one = ImageCardItem(path: f.path, prompt: "一只猫", quality: .best)
            let plain = try? MessageImageShare.png(text: "一只猫", basePath: nil,
                                                   caption: nil, dark: false)
            let withImg = try? MessageImageShare.png(text: "一只猫", basePath: nil,
                                                     caption: nil, imageItems: [one], dark: false)
            let h0 = plain.flatMap { NSImage(data: $0) }?.size.height ?? 0
            let h1 = withImg.flatMap { NSImage(data: $0) }?.size.height ?? 0
            check(h0 > 0 && h1 > h0,
                  "T-ICARD ⑧带上图之后分享图更高（真渲染）实测 \(h0) → \(h1)")
            // 增量必须接近图片区，不能是"多了一行空白"。
            check(h1 - h0 >= Tune.imageCardHeight,
                  "T-ICARD ⑧多出来的高度至少是整个图片区（实测 +\(h1 - h0)，期望 ≥ \(Tune.imageCardHeight)）")
        } else {
            check(false, "T-ICARD ⑧夹具图造不出来（PNG 编码失败）")
        }
    }
}
