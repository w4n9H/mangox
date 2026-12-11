//
//  AXSnapshot.swift
//  P18 批 1: AX 树 → 编号表 → 差分。**纯数据**, 不 import ApplicationServices。
//
//  为什么这里不直接调 AX: 判据要能被断言(P18 §05「一条会撞碎的不变量」) ——
//  真 AX 调用只在 helper 里, 这边只认 `AXNode` 这种自有结构。真机侧写一个 adapter 把
//  `AXUIElement` 拍成 `AXNode`, 于是"剪枝/编号/差分/遮蔽"全部能在冒烟里跑, 不需要真屏幕。
//
//  三条整形规则(§03 改动二):
//    ① 剪枝 —— 只留可交互角色 + 有文本的叶子, 容器只借道不下场;
//    ② 去冗余 —— 子节点的文本与父节点标题相同时丢弃;
//    ③ 编号 + 差分 —— 动作后只回**变化**, 不重发整棵树。
//
//  ⚠️ 模型寻址用**编号**, 不用坐标: 坐标会因窗口移动/滚动/缩放失效, 而编号背后是
//     "那个叫『发送』的按钮" —— 语义稳定。坐标只写给人看(审批卡里"点哪儿")。
//

import Foundation

/// 一个矩形 —— 只用来写给人看。**不参与差分判据**(窗口抖一格不该算"界面变了")。
struct AXRect: Equatable, Codable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int

    var short: String { "(\(x),\(y) \(w)×\(h))" }
}

/// AX 元素的自有表示。真机侧由 adapter 拍平出来, 冒烟里手搓。
struct AXNode: Equatable {
    var role: String
    var title: String = ""
    /// `AXDescription`。**不是** title 的同义词: 有些 App 只往这儿写名字(见 `AXSnapshot.label`)。
    var detail: String = ""
    var value: String = ""
    /// AX 的受保护内容标记(`kAXProtectedContentAttribute`)。
    var isProtected: Bool = false
    /// `AXSubrole`。**网页密码框唯一的身份标记就在这儿**（实测 Safari：`AXRole` 是
    /// `AXTextField`、`AXProtectedContent` 为 nil、`AXSubrole` 才是 `AXSecureTextField`）⇒
    /// 只读 role 的话，**网页里的密码框一条判据都不命中**（遮蔽与动作判定都会把它当普通输入框）。
    var subrole: String = ""
    /// `AXIdentifier` —— 有它就用它当差分键(比索引路径稳)。
    var identifier: String = ""
    /// 支持的动作名(`AXPress` / `AXConfirm` …), 空 = 不可交互。
    var actions: [String] = []
    var frame: AXRect?
    var children: [AXNode] = []
}

/// 一棵树的整形结果: 编号行 + 元信息。
struct AXSnapshot: Equatable {

    /// 一行 = 模型看到的一个可寻址元素。
    struct Row: Equatable {
        /// 模型用的编号(从 1 开始, 按遍历序)。
        let number: Int
        /// 缩进层数(只按**保留下来的**祖先算)。
        let indent: Int
        let role: String
        let title: String
        /// 已经过遮蔽的值 —— 这里存的就是最终能进上下文的字节。
        let value: String
        let frame: AXRect?
        let actions: [String]
        /// 差分键: `id:<AXIdentifier>` 优先, 否则 `path:<索引路径>`。
        let key: String
        /// 在**原始树**上的索引路径(`[]` = 窗口根)。
        ///
        /// ⚠️ 批 2b 加它: 动作面要按编号找回那个 `AXUIElement`。原来只有 `key` 一个字符串,
        ///    从 `"path:0/2/1"` 里反解路径属于"靠字符串前缀猜语义" —— 换个键格式就静默失效。
        ///    ⚠️ 路径对的是**剪枝前**的树(剪枝不重编号), 所以它和 `key` 是两件事, 不能合并。
        let path: [Int]
    }

    let appName: String
    let windowTitle: String
    /// 窗口外框(全局坐标)。
    ///
    /// ⚠️ **只有截断那一处用它** —— 判一行是不是落在窗口顶部的「固定区」。不进差分
    ///    (`frame` 本来就不参与差分), 也不进渲染。根节点没报坐标时为 `nil` ⇒ 整条
    ///    固定区策略不生效, 退回纯遍历序截断(批 2l 之前的行为)。
    let windowFrame: AXRect?
    let rows: [Row]

    /// 编号 → 行。动作指令(`ui_act`)按编号找回目标, 找不回就是过期的旧快照。
    var byNumber: [Int: Row] { Dictionary(uniqueKeysWithValues: rows.map { ($0.number, $0) }) }

    func row(_ number: Int) -> Row? { rows.first { $0.number == number } }

    // MARK: - 整形

    /// 剪枝 + 编号。`appName` / `windowTitle` 只进表头, 不参与判据。
    static func build(root: AXNode, appName: String, windowTitle: String) -> AXSnapshot {
        var rows: [Row] = []
        var counter = 0
        _ = walk(node: root,
                 path: [],
                 keptIndent: -1,
                 lastText: nil,
                 rows: &rows,
                 counter: &counter)
        return AXSnapshot(appName: appName,
                          windowTitle: windowTitle,
                          windowFrame: root.frame,
                          rows: rows)
    }

    /// 返回值 = **这一棵子树里最后被保留下来的那段文本**。
    ///
    /// ⚠️ 必须回传, 不能只在调用栈里往下传: 去冗余说的"同一个词不写两遍"是**兄弟之间**的事
    ///   (标题 StaticText + 子 StaticText 各写一遍)。只往下传时, 兄弟俩谁也看不见谁 ——
    ///   实测就是这样漏掉的: 断言报"实际 5 项", 多出来的正是重复那条。
    @discardableResult
    private static func walk(node: AXNode,
                             path: [Int],
                             keptIndent: Int,
                             lastText: String?,
                             rows: inout [Row],
                             counter: inout Int) -> String? {
        let kind = classify(node)
        let text = Self.visibleText(node)
        var childIndent = keptIndent
        var carried = lastText

        switch kind {
        case .container:
            // 容器只借道 —— 不下场, 但孩子接着走。
            break

        case .element:
            // 去冗余: 纯文本叶子与上一个被保留的文本相同 ⇒ 丢(同一个词不写两遍)。
            let isStaticText = staticTextRoles.contains(cleanRoleName(node.role))
            if isStaticText, !text.isEmpty, text == lastText {
                return lastText
            }
            counter += 1
            let indent = keptIndent + 1
            childIndent = indent
            if !text.isEmpty { carried = text }
            rows.append(Row(
                number: counter,
                indent: indent,
                role: cleanRoleName(node.role),
                title: text,
                value: ComputerRedline.maskedValue(node.value,
                                                   role: node.role,
                                                   isProtected: node.isProtected,
                                                   subrole: node.subrole),
                frame: node.frame,
                actions: node.actions,
                key: node.identifier.isEmpty
                    ? "path:" + path.map(String.init).joined(separator: "/")
                    : "id:" + node.identifier,
                path: path
            ))
        }

        for (i, child) in node.children.enumerated() {
            carried = walk(node: child,
                           path: path + [i],
                           keptIndent: childIndent,
                           lastText: carried,
                           rows: &rows,
                           counter: &counter) ?? carried
        }
        return carried
    }

    private enum NodeKind { case container, element }

    private static func classify(_ node: AXNode) -> NodeKind {
        let r = cleanRoleName(node.role).lowercased()
        if interactiveRoles.contains(r) { return .element }
        if staticTextRoles.contains(r) {
            // 有文本才有信息量; 空的 StaticText 是布局占位。
            // ⚠️ 判"有没有文本"必须走 `visibleText` —— 有的 App 把文本只写在 description 里,
            //    更多 App 把它写在 **value** 里; 只看 title 会把一条真文本当占位丢掉。
            return Self.visibleText(node).isEmpty ? .container : .element
        }
        // ① 结构根恒只借道 —— 表头已经写了它是谁(`# 快照 · 前台:· 窗口:`),
        //    再占一行只是把同一句话再说一遍, 白吃一个编号。
        if rootRoles.contains(r) { return .container }
        // ② 其余容器**有名字就留**: 名字标记的是它下面那棵子树。
        //    Finder 的 `outline "边栏"` 就是这类 —— 丢了它, 模型只看见一串格子,
        //    分不清哪些属于边栏、哪些属于文件列表。
        //
        // ⚠️ 这里原来还有一条 `|| !node.actions.isEmpty` 的逃生口, 2026-10-28 实测后**删掉**:
        //    Chromium 给**每个 DOM 元素**都挂 `AXScrollToVisible` + `AXShowMenu` ⇒ 网页里 453 个
        //    无名 group 全被当成"可交互"留下来, 快照 1601 行中 1285 行是这么来的, 真正的正文
        //    被挤到 120 行截断之后 —— **读到了却看不见**, 比读不到更糟。容器只借道, 就只借道。
        return Self.label(node).isEmpty ? .container : .element
    }

    /// `AXButton` → `button`。**统一小写**: 它是写给模型看的 token, 大小写混着来会让
    /// 模型在不同 App 间学出两套写法(而且 `AXButton`/`AXbutton` 这种脏数据真的存在)。
    static func cleanRoleName(_ role: String) -> String {
        var r = role.lowercased()
        if r.hasPrefix("ax") { r = String(r.dropFirst(2)) }
        return r
    }

    /// 模型看到的**名字**。
    ///
    /// ⚠️ 为什么不直接用 `node.title`: 2026-10-28 实测(同一个探针、同一次辅助功能授权) ——
    ///   · Chrome 的工具栏按钮**两个属性都写**: `d=7 title=返回 desc=返回`
    ///   · Safari 的同类按钮 **`title` 是空的, 只写 `AXDescription`**
    ///   ⇒ 只认 title 时 Safari 那一排全是无名的 `[14] button`: 模型指不动(它只会说"点第 14 个"),
    ///     人也看不懂审批卡上写的是什么。**名字 = title 优先, 空则退到 description**。
    ///
    /// ⚠️ **密码类角色不许退到 description**: 第三方 App 会往这个属性里乱写(它和
    ///   `AXPlaceholder` 并不是同一个东西, 但没人强制), 有把输入内容露出来的可能。
    ///   宁可这一行没有名字 —— 值那栏恒 `••••`, 名字这里不能再开一个后门。
    static func label(_ node: AXNode) -> String {
        let t = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if ComputerRedline.isPasswordRole(node.role, subrole: node.subrole) { return "" }
        let d = node.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty { return d }
        // ⚠️ **只有 `datetimearea` 这一族**退到 `AXIdentifier`, 不是普遍规则(批 2m, 2026-11-04)。
        //    实测: 日历事件编辑器展开时间之后是**四个长得一模一样**的格子(起/止 × 日期/时间),
        //    title 与 description 都是空的, 名字只在 identifier 里(`start-timepicker` …)。
        //    不借它, 快照里就是四行同名同值的 `datetimearea`, 模型只能瞎猜该写哪一个 ——
        //    猜错的后果是把**开始**时间写进了**结束**时间。
        //    别的角色一律不借: 那里常常是 `__NS:3421` 这种纯噪音。
        if cleanRoleName(node.role) == "datetimearea" {
            return node.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// 这一行**看得见的那段字** —— 名字优先, 没有就用值(去首尾空白)。
    ///
    /// 用途只有两个: 判"有没有东西可看"(剪枝) 与 判"是不是同一个词"(去冗余)。
    /// ⚠️ **不能**拿它当行的名字: 只有值没有名字的 `statictext` 会让渲染出
    ///    `"更多" (值:"更多")` 这种同一句话说两遍的行 —— 名字只认 `label`。
    ///
    /// ⚠️ 也不能只认 `label`: 2026-10-28 实测百度首页, 每个导航项都是
    ///    `link "新闻"` + 子 `statictext (值:"新闻")` —— 文本住在**值**里 ⇒ 只认名字时
    ///    去冗余整个失效, 111 行里 50 行是这种成对重复(实测截图里 [2]-[22] 正是这个)。
    static func visibleText(_ node: AXNode) -> String {
        let l = label(node)
        if !l.isEmpty { return l }
        return node.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let interactiveRoles: Set<String> = [
        "button", "textfield", "textarea", "searchfield", "securetextfield",
        "checkbox", "radiobutton", "popupbutton", "combobox", "menuitem",
        "menubaritem", "menubutton", "tab", "link", "slider", "toggle",
        "switch", "disclosuretriangle", "colorwell", "incrementor", "cell",
        // 批 2m(2026-11-04): 日历事件编辑器里的时间格子。它**只写 identifier、不写
        // title/description**, 留在下面那条"容器有名字才留"的规则里必被当容器剪掉 ——
        // 而那四格是"改一条日程的时间"唯一能落脚、唯一能写的地方。
        "datetimearea",
    ]

    private static let staticTextRoles: Set<String> = [
        "statictext", "text", "heading", "listitem",
    ]

    /// **结构根** —— 恒只借道, 名字不进行。判据是"它的名字已经写在表头里了"
    /// (`# 快照 · 前台:X · 窗口:Y`), 再占一行只是重复。
    private static let rootRoles: Set<String> = [
        "window", "sheet", "drawer", "dialog", "application",
    ]

    // MARK: - 「窗口是空的」还是「这个 App 不暴露界面」(2026-10-28 实测微信后加)

    /// 承载**内容**的角色。判据是"有没有一层能读的控件", 不是"节点多不多"。
    ///
    /// ⚠️ 三类**故意不在**这张表里, 每一类都是实测逼出来的:
    ///    · `button` —— 微信的树恰好是 `window + group×2 + button×3`(窗口那三个红绿灯按钮),
    ///      把它算内容 ⇒ 自绘 App 全判成"可读", 这条判据当场就废;
    ///    · `group` / `window` —— 任何树都有, 算进来等于恒真。
    ///
    /// ⚠️ 也**不能**写成"节点数 < N": 一个只有标题栏的小工具窗节点同样少, 而它是可读的。
    private static let contentRoles: Set<String> = staticTextRoles.union([
        "textfield", "textarea", "searchfield", "securetextfield", "combobox",
        "scrollarea", "table", "outline", "list", "row", "cell", "webarea", "browser",
    ])

    /// 这个角色算不算"承载内容" —— 给**动作面**用（`ComputerPointRule.missKind` 要判断
    /// "坐标底下这块区域里到底有没有格子"）。
    ///
    /// ⚠️ 开这个口而不是把 `contentRoles` 公开：那张表是"窗口空不空"的判据，改了它就改了
    ///    那条判据；这里要的是**同一个定义的第二处读者**（自绘画布 vs 被截断的容器），
    ///    所以只开放"问一句", 不开放"改表"。
    static func isContentRole(_ role: String) -> Bool {
        contentRoles.contains(cleanRoleName(role))
    }

    /// 窗口**两个方向**都不小于这个值才做判断 —— 排除窄条与对话框。
    ///
    /// ⚠️ 取 `min(w, h)` 而不是 `max`: "确定/取消"那种弹窗常有 300×120, 用 max 会把它们
    ///    一起拉进来判; 而它们只要有一句提示文案就够读了, 判错只是让回执多一句废话。
    static let readableMinSide = 200

    /// 一次 `read` 最多渲染多少行 —— **按 App** 给，不是一个全局常数。
    ///
    /// 参数表住在 `ComputerAppProfile`（0.2.8 收口）：这里只转发，不再自己按 bundle 分叉。
    /// 加一个 App 去改那张表 —— 在这里写分支会被 `run.sh` 的扫源钉住（表外出现按 bundle 的
    /// 等值比较就 FAIL）。为什么不能散着写、以及表里为什么只有「渲染上限」这一个字段，
    /// 记在 `ComputerAppProfile` 的文件头。
    static func renderLineLimit(for bundle: String) -> Int {
        ComputerAppProfile.lineLimit(for: bundle)
    }

    /// 这棵树里有没有一层能承载内容的控件。
    static func hasReadableControls(root: AXNode) -> Bool {
        if contentRoles.contains(cleanRoleName(root.role)) { return true }
        return root.children.contains { hasReadableControls(root: $0) }
    }

    /// 窗口够大、但整棵树没有一个内容角色 ⇒ **这个窗口没有可读的控件层**。
    ///
    /// 实测依据(2026-10-28, 同一个探针、同一次辅助功能授权):
    ///   · 微信 `com.tencent.xinWeChat` 主窗口 1052×754 ⇒ **6 个节点, 0 个内容角色**
    ///     (消息列表 / 聊天正文 / 输入框一个都没有 —— 微信没有实现 AX)
    ///   · Finder ⇒ 567 个节点 / 311 处文本; 企业微信 ⇒ 570 / 190
    ///     ⇒ 这不是"节点少的程度差异", 是微信**根本没给**这一层。
    ///
    /// ⚠️ 命中之后**不许把话说死**: 一个真的空白窗口(新建的白页)也长这样。回执里必须把
    ///    两种可能都写出来 —— 猜成"这里什么都没有"会让模型以为自己读成功了。
    static func lacksReadableControls(root: AXNode) -> Bool {
        guard let f = root.frame, min(f.w, f.h) >= readableMinSide else { return false }
        return !hasReadableControls(root: root)
    }

    // MARK: - 批 2c: 懒加载兜底

    /// 内容角色**盖住了窗口的多少**(0~1)。
    ///
    /// ⚠️ 为什么需要它: `hasReadableControls` 只问"树里有没有一片内容控件", 而 Safari 的
    ///    **搜索栏**本身就是一个 `textfield` ⇒ 整页正文一个字都没读到, 那条判据照样成立、
    ///    警告一个字不响。实测(2026-10-29): 第一次读 apple.com.cn 拿到 **20 个节点, 全是地址栏
    ///    与工具栏**, 判据说"可读", 模型只看见 20 个导航按钮。
    ///
    /// 算法: 把每个内容角色的 rect **裁到窗口内**再求和, 除以窗口面积。
    ///    · 重叠会重复计 ⇒ 只会**高估** ⇒ 偏向判成"有内容", 不会凭空报警;
    ///    · 超出窗口的 rect 真实存在(实测 Safari 一条 `image` 的 x 是 −579、宽 3009),
    ///      不裁的话一个跑出屏幕的元素就能把覆盖率刷满。
    ///
    /// ⚠️ 这个数**只用来决定"要不要再读一次"**, 不进报警文案 —— 一个 800×600 的对话框里
    ///    只有一句 700×40 的提示, 覆盖率同样只有几个百分点, 但它就是**全部内容**。
    ///    两者在 AX 树上同构, 分不开。所以"低覆盖"只当**触发重读**的信号, 报不报警仍归
    ///    `lacksReadableControls`。
    static func contentCoverage(root: AXNode) -> Double {
        guard let win = root.frame, win.w > 0, win.h > 0 else { return 1 }
        var covered = 0.0
        func walk(_ node: AXNode) {
            if contentRoles.contains(cleanRoleName(node.role)), let f = node.frame, f.w > 0, f.h > 0 {
                let x0 = max(f.x, win.x)
                let y0 = max(f.y, win.y)
                let x1 = min(f.x + f.w, win.x + win.w)
                let y1 = min(f.y + f.h, win.y + win.h)
                if x1 > x0, y1 > y0 { covered += Double(x1 - x0) * Double(y1 - y0) }
            }
            for c in node.children { walk(c) }
        }
        walk(root)
        return min(1, covered / (Double(win.w) * Double(win.h)))
    }

    /// 覆盖率低于这个数就值得**再读一次**。
    ///
    /// 取 0.15 的依据: 工具栏那一层(地址栏 + 按钮)在 1425×4627 的页面上占 **0.2%**,
    /// 而 Finder / 企业微信那种真读到了的树, 列表与文本占掉大半个窗口。中间没有任何
    /// 真实样本 —— 0.15 落在两个数量级之间, 怎么挪都不影响这两类。
    static let rereadBelowCoverage = 0.15

    /// 最多重读几次。
    ///
    /// 不再多: 每次重读都要等一个间隔, 而"读界面"是个交互动作 —— 等超过 1 秒, 人就已经
    /// 自己动手了。两次(0.2s + 0.4s)覆盖到"页面刚打开"的那一段, 再慢就该如实说"没内容"。
    static let maxRereads = 2

    /// 这次读的树**可能只是没加载完** ⇒ 值得隔一会儿再读一次。
    ///
    /// 只在窗口够大时才判(与 `lacksReadableControls` 同一条下限): 小工具窗本来就没多少面积。
    ///
    /// ⚠️ 还有一道前提: **得有一个内容角色报得出坐标**。有的 App 只给角色不给 rect, 那样
    ///    覆盖率恒为 0 ⇒ 每次读都白等; 而"一个内容角色都没有"的树(微信那种)本来就不实现
    ///    AX, 重读一百次也还是那 6 个按钮。
    static func worthRereading(root: AXNode) -> Bool {
        guard let f = root.frame, min(f.w, f.h) >= readableMinSide else { return false }
        guard hasFramedContent(root: root) else { return false }
        return contentCoverage(root: root) < rereadBelowCoverage
    }

    /// 重读预算**用尽之后**仍然低覆盖 ⇒ 这份快照读到的只是窗口外壳。
    ///
    /// ⚠️ 与 `worthRereading` 共用同一条几何判据，但**时机与说法都不同**：
    ///    读之前问 `worthRereading`（"可能只是没建好，再等一会儿"）；
    ///    重读到上限之后再问 `looksShellOnly`（"再读也没用了，正文根本不在 AX 里"）。
    ///    两者混着用，回执就会在"再读一次"和"读也没用"之间反复横跳，而模型两种都会照做。
    ///
    /// ⚠️ 命中之后**不许把话说死**：一块真的空白文档覆盖率同样是 0~1%
    ///    （2026-11-19 WPS 实测：七个字的文档 1%、表格 3%），两者在树上同构。
    static func looksShellOnly(root: AXNode) -> Bool {
        worthRereading(root: root)
    }

    /// 树里有没有**报得出坐标**的内容角色。
    private static func hasFramedContent(root: AXNode) -> Bool {
        if contentRoles.contains(cleanRoleName(root.role)), let f = root.frame, f.w > 0, f.h > 0 {
            return true
        }
        return root.children.contains { hasFramedContent(root: $0) }
    }

    // MARK: - 批 2b: 动作面要的两次转换

    /// 索引路径 → **元素表的键**。
    ///
    /// ⚠️ helper 建表用它、按编号查表也用它, 必须是**同一个函数**: 两边各拼一次 `"0/2/1"`,
    ///    迟早有一天拼得不一样, 而症状是"按了没反应"(零信号 —— 编译过、编号照查得到)。
    static func pathKey(_ path: [Int]) -> String {
        path.map(String.init).joined(separator: "/")
    }

    /// sheet 里的按钮**位置**(下标 = `sheet.children` 里的位置)。
    ///
    /// ⚠️ 这是"按哪个键"的唯一判据 —— helper 拿它去元素表里取对应的 `AXUIElement`。
    ///    如果 helper 自己再筛一遍按钮(比如"role 是 button 且标题非空"), 两边迟早筛得不一样,
    ///    而错位的后果是**按到了旁边那个键**(存盘弹窗里旁边就是"不保存")。
    static func buttonIndices(in sheet: AXNode) -> [Int] {
        sheet.children.indices.filter { i in
            let c = sheet.children[i]
            return cleanRoleName(c.role) == "button" && !Self.label(c).isEmpty
        }
    }

    /// 一个现场读出来的 sheet 节点 → 存盘判据要的形状(`ComputerActWindow`)。
    static func actWindow(from sheet: AXNode?) -> ComputerActWindow {
        guard let s = sheet else { return .none }
        return ComputerActWindow(sheetTitle: Self.label(s),
                                 sheetButtons: buttonIndices(in: s).map { Self.label(s.children[$0]) })
    }

    // MARK: - 批 2l: 截断不许吃掉固定区

    /// 窗口顶部这么高的一带 = **固定区**(工具栏 / 视图切换器 / 标题栏)。
    ///
    /// ⚠️ 它现在的角色是**探针**而不是筛子: 只用来找"chrome 尾巴从哪一行开始"(见 `keepIndices`)。
    ///    所以宁愿偏小 —— 一旦认定进 chrome 区, 后面整段都捞, 带画大了会把内容也圈进去。
    ///
    /// 48 这个数是量出来的(2026-11-04, 本机真窗口):
    ///   · 日历(窗口 y=201): 工具栏按钮 `rel-y` 0~11(`添加日程` 0、`日/周/月/年` 7、`搜索` 7);
    ///   · 访达(窗口 y=204): 工具栏 `rel-y` 0~41(含 `返回/前进` 那行说明文字), 内容从 `rel-y` 52 起。
    /// ⇒ 48 落在 41 与 52 **之间**: 两个 App 的工具栏都在带内。
    ///
    /// ⚠️ 这里只认**几何**, 不认角色。工具栏在 AX 里是 `AXToolbar`(容器, 不进快照), 它的
    ///    子按钮才是行 —— 按角色一个都认不出来。反过来"窗口顶部"是布局事实, 与本机是否
    ///    实现某个角色无关。
    static let fixedRegionBand = 48

    /// 一次最多从"本来会被截掉的那批"里捞回多少行。
    ///
    /// 封顶是因为它们要**占内容的名额**: 一个几百行的工具栏能把整份快照占满。24 = 实测
    /// 日历 10、访达 16 都装得下, 又不到 120 的 1/5。
    static let fixedRegionCap = 24

    /// 这一行是不是落在窗口顶部的固定区里。
    ///
    /// ⚠️ 拿不到坐标就一律当"不是"(行没 `frame`, 或根节点没报 `frame`)—— 没有判据就不猜,
    ///    退回旧行为。反过来**允许 `rel-y` 为负**(元素在这些 App 里可能报在窗口外一点点),
    ///    那种行同样是 chrome。
    func isFixedRegion(_ row: Row) -> Bool {
        guard let w = windowFrame, let f = row.frame else { return false }
        return f.y - w.y < Self.fixedRegionBand
    }

    /// 这一行是不是贴在**窗口底部**的固定区里（输入框 / 状态栏 / 底部工具栏）。
    ///
    /// 与 `isFixedRegion` 是**同一件事的反方向**：屏幕最下面那排控件，在 AX 遍历里同样排最后，
    /// 所以"截断 = 切尾巴"一样会把它们切掉。实测起因（2026-11-13，企业微信 5.0.9）:
    /// 输入框 `textarea (802,682) 600×234` 在 1264 行的树里排第 1195 行，底边距窗口底只有
    /// **5pt** —— 只救顶部时，上限开到 400 也读不到它，而会话越长它越往后挪。
    ///
    /// ⚠️ 判据与顶部**故意不对称**: 顶部那条允许 `rel-y` 为负（"元素报在窗口外一点点"同样是
    ///    chrome），这条**要求整个元素落在窗口内**。少了"在窗口内"这半个条件，同一棵 1264 行
    ///    的树命中 **1056 行** —— 那时它抓的不是"贴底那排控件"，而是"所有底边低于窗口底的
    ///    内容"（滚到窗口下方之外的全都算）。加上之后只命中 **7 行**，其中正好是那个输入框。
    ///
    /// ⚠️ 与顶部共用 `fixedRegionBand`: 48 是"chrome 那一带有多高"的量级，上下没有理由不同。
    /// ⚠️ 拿不到坐标就一律当"不是" —— 同 `isFixedRegion`，没有判据就不猜。
    func isBottomFixedRegion(_ row: Row) -> Bool {
        guard let w = windowFrame, let f = row.frame else { return false }
        guard f.y >= w.y - 1, f.y + f.h <= w.y + w.h + 1 else { return false }
        return (w.y + w.h) - (f.y + f.h) < Self.fixedRegionBand
    }

    /// 渲染要保留哪些行(下标升序)。
    ///
    /// 规则: 先按遍历序从头取, 取满之后**回头看尾巴** —— 从被截的那批里**第一个落在固定区的行**
    /// 起, 后面**整段**都捞回来, 并从内容那边让出同样多的名额; 总条数仍是 `limit`。
    ///
    /// ⚠️ 为什么必须这么改(2026-11-04 实测): 截断是按 **AX 遍历序**切尾巴的, 而 AppKit 把
    ///    工具栏排在遍历**末尾** —— 它在屏幕上是"最上面那一行", 在树里却是"最后一行"。
    ///    日历月视图 130 行 / 上限 120 ⇒ 被切掉的 10 行正是 `添加日程` 与 `日/周/月/年`。
    ///    ⇒ **同一件事能不能做, 取决于当时界面上有多少个格子**(切「收件箱」树只剩 113 行,
    ///    它才出现), 而模型从回执里完全看不出这个原因。
    ///
    /// ⚠️ 为什么是"从第一个固定区行起、后面整段", 而不是"逐行判在不在带里"(初版就是这么写的,
    ///    场景回归当场把它打回来了): 点「添加日程」弹出的浮层 `textfield "新建快速日程"` 在
    ///    `rel-y` **50**, 正好在 48pt 带**外** —— 逐行判 ⇒ 浮层照旧被截, 于是"新建日程"这个
    ///    最日常的场景在树稍大一点时就做不到, 而回执只会说"还有 N 项未显示"。
    ///    整段捞的理由是实测出来的**顺序事实**: chrome 在遍历末尾连成一片(工具栏 → 弹层 → 红绿灯),
    ///    一旦进了 chrome 区, 后面的都还是 chrome。
    ///
    /// ⚠️ **底部**走另一条路(2026-11-13): 那批行**不连成一片**(窗口底部那排控件散落在树的
    ///    各处, 中间夹着被截的内容), 所以"整段捞"的策略搬不过来 —— 改成**逐行判** + 共用封顶。
    ///    逐行判在这里是安全的, 因为判据要求"整体在窗口内且贴底", 它圈不进来远处的浮层。
    func keepIndices(limit: Int) -> [Int] {
        let total = rows.count
        guard limit > 0 else { return [] }
        guard total > limit else { return Array(0..<total) }
        // ① 顶部固定区 —— 批 2l 的老逻辑, 一个字不动。
        let start = (limit..<total).first { isFixedRegion(rows[$0]) }
        let topRescued = start.map { Array(($0..<total).prefix(Self.fixedRegionCap)) } ?? []
        // ② 底部固定区 —— 只认**没被①捞走**的那些, 与①共用同一个封顶。
        //    先到先得(下标升序): 被截的那批里靠前的先捞, 与①"从第一个命中起"同一口味。
        var bottomRescued: [Int] = []
        for i in limit..<total where bottomRescued.count < Self.fixedRegionCap {
            guard !topRescued.contains(i) else { continue }
            if isBottomFixedRegion(rows[i]) { bottomRescued.append(i) }
        }
        let rescued = (topRescued + bottomRescued).sorted()
        let budget = max(0, limit - rescued.count)
        return Array(0..<budget) + rescued
    }

    // MARK: - 渲染

    /// 拼成模型看的那段文本。
    ///
    /// `limit` 是**上界不是配额**: 一棵几千节点的树整段塞进上下文没有信息量, 只是贵。
    /// 截断时**必须**把"还有多少没显示"写出来 —— 否则模型会以为那就是全部。
    /// 固定区那部分见 `keepIndices`(批 2l): 被截的若是工具栏, 它不是"看不见", 是"永远做不到"。
    ///
    /// ⚠️ 生产端**不要**用这里的默认值, 传 `renderLineLimit(for:)` —— 那个按 App 给
    ///    （Safari 3000 / 其余 120）。默认值只是给冒烟与诊断留一个稳定的基准。
    func rendered(limit: Int = 120) -> String {
        rendered(from: 1, limit: limit)
    }

    /// 从第 `from` 项（1 起，**就是编号**）开始渲染一页。
    ///
    /// P2（2026-12-11）: 长窗口不再只有"截断"一条路。原来那句 `gapNote` 只能告诉模型
    /// "还有 70 项, 重读也一样" —— 它读到这句的唯一反应就是再读一遍, 而再读一遍拿到的
    /// 还是同一页。
    ///
    /// ⚠️ **分页不改编号**（这条是整件事成立的前提）: `from` 是**序号**, 而序号就是
    ///    `Row.number`（`rows[i].number == i + 1`, 因为只有 element 行进 `rows`）。
    ///    所以第 2 页第一行的编号仍然是可以拿去 `act` 的那个数 —— 不会"这一页从 #1 重排"。
    ///    反过来: 一旦这里给编号加了偏移, 模型按第 1 页的编号去动就会**打到别的格子上**,
    ///    而且回执里一个错字都没有。
    ///
    /// ⚠️ 固定区（工具栏）只在**第 1 页**做补偿: 它的意义是"别让工具栏被内容挤出去",
    ///    而翻页的人已经明确要看后面了, 再插一段工具栏只会把这一页搅乱。
    func rendered(from: Int, limit: Int = 120) -> String {
        var lines: [String] = []
        let total = rows.count
        // ⚠️ 下界夹到 1，上界**不夹** —— 夹了的话 `from: 201`（总数 200）会被悄悄当成第 200 项，
        //    回执变成"这是最后一页"，而模型问的是"再往后一页"。越界必须如实说越界。
        let first = max(1, from)
        var header = "# 快照 · 前台:\(appName) · 窗口:\(windowTitle)"
        if total > limit || first > 1 {
            header += " · 共 \(total) 项"
        }
        lines.append(header)

        if first > 1 {
            if first > total {
                // 越界**不许给一段空文本**: 空 = 模型以为"这个窗口什么都没有"。
                lines.append(Self.pastEndNote(total: total, from: first))
                return lines.joined(separator: "\n")
            }
            // 翻页: 从那一项起按顺序给, 不绕固定区（工具栏只在第 1 页补偿）。
            let end = min(total, first - 1 + max(0, limit))
            for i in (first - 1)..<end { lines.append(Self.line(rows[i])) }
            lines.append(Self.pageNote(first: first, end: end, total: total,
                                       limit: limit, paged: true))
            return lines.joined(separator: "\n")
        }

        let kept = keepIndices(limit: limit)
        var cursor = 0
        for i in kept {
            if i > cursor {
                // 缺口后面紧跟固定区行 ⇒ 这个缺口是**为了让工具栏进来**才有的。
                let makesRoom = i < rows.count && isFixedRegion(rows[i])
                lines.append(Self.gapNote(count: i - cursor, start: cursor + 1,
                                           limit: limit, makesRoom: makesRoom))
            }
            lines.append(Self.line(rows[i]))
            cursor = i + 1
        }
        // ⚠️ `cursor` 是"已经覆盖到第几项"，**不是** `min(total, limit)`: 固定区被捞回来之后
        //    覆盖的范围会伸到后面（访达实测 1–224），拿 limit 算就会把"还剩 16 项"报成"还有 120 项"
        //    —— 数字错了不会有人发现，而模型会照着错的那个数去翻页。
        if cursor < total {
            lines.append(Self.pageNote(first: 1, end: cursor, total: total,
                                       limit: limit, paged: false))
        }
        return lines.joined(separator: "\n")
    }

    /// 这一页的收尾: **必须同时说清"还剩多少"和"怎么看到"**。
    ///
    /// ⚠️ 只说"还有 N 项"是不够的（P1 之前那句就是这么写的, 而模型的反应是再读一遍拿同一页）。
    ///    P2 起这里直接给出下一条 `read(from:)` 的**字面参数**, 模型照抄就行。
    /// ⚠️ 末页不说"还有" —— 让人以为后面还有, 它就会一直翻。
    /// ⚠️ `end` 是"覆盖到的最后一项"而不是"渲染了几行": 两者在有缺口时**不相等**（见上）。
    static func pageNote(first: Int, end: Int, total: Int, limit: Int, paged: Bool) -> String {
        let rest = total - end
        if rest <= 0 {
            return paged ? "… 第 \(first)–\(end) 项 (共 \(total) 项, 已到末尾)" : ""
        }
        let next = "`read(from: \(end + 1))`"
        // 第 1 页不写区段: 有固定区补偿时"第 1–224 项"会被读成"渲染了 224 行"，而实际只有 120 行。
        //    页码那几句只在**第 2 页起**才有意义（那时渲染顺序就是连续的）。
        let head = paged ? "… 第 \(first)–\(end) 项 / 共 \(total) 项, " : "… "
        return "\(head)还有 \(rest) 项未显示 (每页 \(limit) 项) → \(next) 看下一页"
    }

    /// `from` 超过总项数时的那句话。
    ///
    /// ⚠️ 与"窗口是空的"必须分得开: 前者是**你要的那一页不存在**, 后者是**真的没有内容**。
    ///    两者都给一段空文本的话, 模型会去换 App 或者干脆放弃。
    static func pastEndNote(total: Int, from: Int) -> String {
        "… `from: \(from)` 超出了这份快照的项数 (共 \(total) 项) —— 这一页是空的。"
            + " 要看后面的内容: `read(from: 1)` 从头读, 或者先 `act` 让界面滚动再 `read`"
    }

    /// 截断时插在**缺口位置**的那句话。
    ///
    /// ⚠️ 两种缺口说的不是一回事, 合成一句就是骗人(2026-11-04):
    ///   · `makesRoom`: 缺口后面紧跟着固定区行 ⇒ 名额是被固定区占走的(访达实测: 一个 291 行的
    ///     树会出现**两个**这样的缺口 —— 工具栏 271~283 一段、窗口那几个红绿灯按钮 288~291 一段,
    ///     中间夹着的标签页栏 284~287 落在 48pt 带外, 没被捞, 于是又断了一次);
    ///   · 否则: 尾巴被上限切了 —— 后面再也接不上。
    ///
    /// ⚠️ 两种缺口都**不许**说"让出来的是内容行": 第二个缺口里被省掉的恰恰不是内容行。
    ///    能说的只有一件事实 —— 固定区优先, 其余照旧受上限约束。
    ///
    /// ⚠️ 旧的这一句写的是"被截的可能是工具栏这类固定区域 —— 它在可视区里, 滚也滚不到",
    ///    那是**在描述病**, 不是在说规则。批 2l 之后工具栏根本不会被截, 这句话要么不成立
    ///    (工具栏已经在) 要么把内容行说成"滚也滚不到"(它们本来就在可滚区里)。改成说清
    ///    **上限是常数、重读没有用**: 模型上一版读到"还有 N 项"的唯一反应就是再读一遍。
    ///
    /// 🔺 P2（2026-12-11）: "重读没有用"这句现在也**不完整**了 —— 有用了, 但要带参数。
    ///    两种缺口都改成给出**字面参数** `read(from: start)`（`start` = 缺口第一项的编号）。
    ///    ⚠️ 这段最容易漏: `rendered(from:)` 的收尾注记只覆盖"尾巴"; 而工具栏被优先保住时,
    ///    剩下一截内容会**卡在中间**（第 1 页实测: 1–119 显示 / 120–200 是缺口 / 201 是工具栏,
    ///    那时收尾注记一句都不发 —— 只改尾巴的话, 中间那截照样没有任何出路）。
    static func gapNote(count: Int, start: Int, limit: Int, makesRoom: Bool) -> String {
        let next = "`read(from: \(start))` 从这里接着看"
        if makesRoom {
            return "… 中间 \(count) 项未显示 (渲染上限 \(limit) 项: 顶部固定区/工具栏已优先保住, 其余仍受这个上限约束) → \(next)"
        }
        return "… 还有 \(count) 项未显示 (渲染上限 \(limit) 项) → \(next)"
    }

    static func line(_ row: Row) -> String {
        let pad = String(repeating: "  ", count: min(row.indent, 2))
        var s = "\(pad)[\(row.number)] \(row.role)"
        if !row.title.isEmpty { s += " \"\(row.title)\"" }
        // ⚠️ 值与名字相同时不写 —— 实测 Safari 的 `statictext` 把同一段字既放进
        //    `AXDescription` 又放进 `AXValue`(百度首页整页都是) ⇒ 不判就渲染成
        //    `"设置" (值:"设置")`, 同一句话两遍, 只是把上下文撑长。
        if !row.value.isEmpty, row.value != row.title { s += " (值:\"\(row.value)\")" }
        if let f = row.frame { s += " \(f.short)" }
        return s
    }

    // MARK: - 差分

    /// 两棵树之间"变了什么"。动作后只回这个, 不重发整棵树。
    struct Diff: Equatable {
        struct Change: Equatable {
            let before: Row
            let after: Row
        }
        var added: [Row] = []
        var removed: [Row] = []
        var changed: [Change] = []

        var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

        /// 拼成模型看的一句话。空差分也要说出来 —— "什么都没变"本身是信息。
        ///
        /// ⚠️ 空差分**只**证明"这份文本快照没变", 不是"界面没动"(2026-11-04 真机端到端实测):
        ///    小月历上 open 一个日期, 界面确实跳了, 可 AX 文本里一个字都不变 —— 选中、高亮
        ///    这类变化**只改绘制**。旧文案写"界面没动"是**过度断言**: 回执前半句刚说"可能
        ///    已经打开了, 看下面重读的结果", 后半句又断言"界面没动" ⇒ 模型会当成动作白做、重试。
        func rendered() -> String {
            if isEmpty { return "— 变化:文本上没看出变化(界面可能已经动了 —— 选中、高亮这类只改颜色, 我读不到)" }
            var parts: [String] = []
            if !changed.isEmpty {
                let s = changed.map { one -> String in
                    let before = one.before
                    let after = one.after
                    return "\(before.title.isEmpty ? before.role : before.title)"
                        + "  \"\(before.value)\" → \"\(after.value)\""
                }
                parts.append("改:" + s.joined(separator: "; "))
            }
            if !added.isEmpty {
                parts.append("新增:" + added.map { "[\($0.number)] \($0.title.isEmpty ? $0.role : $0.title)" }
                    .joined(separator: " "))
            }
            if !removed.isEmpty {
                parts.append("消失:" + removed.map { $0.title.isEmpty ? $0.role : $0.title }
                    .joined(separator: " "))
            }
            return "— 变化:" + parts.joined(separator: " · ")
        }
    }

    /// 差分判据:
    ///   · **键**: `AXIdentifier` 优先, 没有就用索引路径(见 `key`);
    ///   · **算变**: 标题 / 值 / 角色 任一不同;
    ///   · **不算变**: `frame` —— 窗口抖一格、滚动条挪两像素都会让坐标变, 那不是"界面变了"。
    ///
    /// ⚠️ 索引路径的**已知弱点**: 中间插入一个兄弟节点, 后面所有路径都退一位 ⇒ 会报成
    ///   "一批消失了、一批出现了"。真机侧应当优先读 `AXIdentifier`; 没有标识的 App 只能
    ///   靠这一层兜(这也是 §05 代价表里"AX 覆盖率是天花板"的一条具体表现)。
    static func diff(from old: AXSnapshot, to new: AXSnapshot) -> Diff {
        var result = Diff()
        var oldByKey: [String: Row] = [:]
        for r in old.rows { oldByKey[r.key] = r }
        var seen = Set<String>()

        for r in new.rows {
            seen.insert(r.key)
            guard let before = oldByKey[r.key] else {
                result.added.append(r)
                continue
            }
            if before.title != r.title || before.value != r.value || before.role != r.role {
                result.changed.append(Diff.Change(before: before, after: r))
            }
        }
        for r in old.rows where !seen.contains(r.key) {
            result.removed.append(r)
        }
        return result
    }
}
