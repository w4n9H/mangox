//
//  TeamBoardText.swift
//  P20 P5 助理团队页的措辞、排序与度量（2026-11-25，2026-12-02 卡片墙退役）。
//
//  设计来源: `docs/P20-functional-design.html` §03「助理团队 · 纯展示」。
//
//  ⚠️ 为什么这些要抽成纯函数: 团队页**视图层没有门**。整个 P5 能被断言的东西，
//     只有"从数据到文字/顺序/宽度"这几步 —— 它们全部不碰库、不读时钟（`now` 由调用方给），
//     于是冒烟可以直接喂一组人和一组状态，把组内排序、字数上限、时长口径逐条钉死。
//     与 P4 的 `TeamRowText` 同一款式（视图层无门 ⇒ 把能断言的抽出来）。
//
//  ⚠️ 2026-12-02 起，"摆得下几张"这件事**不再属于这一层**: 名单是**一行一个人**。
//     原来那套 `cardColumns(available:)` 连同卡片墙一起删了 —— 见下面 `度量` 那一段的说明。
//     （2026-12-03: 泳道那排固定坑也撤了，改成表格）
//

import AppKit
import Foundation

// MARK: - 状态档

/// 状态的五档 —— **顺序即语义**，从"最该被我看见"到"最不需要管"。
///
/// 为什么单独一个枚举而不是直接用 `TeamState`: `TeamState` 带载荷（时刻），
/// 而"哪一档"是**分类**。分类只有五份、顺序固定；载荷每 tick 在变。
/// 把两件事混在一起，排序/配色就会被载荷的相等性牵着走（`Date` 一改就整片重算）。
///
/// ⚠️ 2026-11-27 由 `TeamLane` 改名: 泳道那层已经整层退役（改成分组卡片），
/// 但"五档"本身一点没少 —— 它现在管的是**组内排序 + 左边缘状态色 + 统计行**。
/// 名字叫回 `lane` 会让后来的人以为界面里还有列。
enum TeamStage: Int, CaseIterable, Identifiable {
    case running
    case queued
    case awaiting
    case idle
    case disabled

    var id: Int { rawValue }

    /// 状态 → 档。**全量分支**（不用 `default`）: `TeamState` 将来加一档时，
    /// 这里必须编译不过，而不是把它悄悄折进某个已有的档里。
    static func of(_ s: TeamState) -> TeamStage {
        switch s {
        case .running:  return .running
        case .queued:   return .queued
        case .awaiting: return .awaiting
        case .idle:     return .idle
        case .disabled: return .disabled
        }
    }
}

/// 一个人归谁 —— 2026-11-27 起它不再是"左侧筛选项"，而是**分组的输入**。
///
/// 左栏筛选整层删掉了（boss: 个人用户 3 支队伍 × 3~5 人，列出来反而重复 ——
/// 分组头已经写着「写清楚了的 4 人 · 2 在跑」）。但这个枚举留着: 分组要算的三件事
/// （全部 / 某支队伍含队长本人 / 未归属）一点没变，冒烟里那三条也照旧成立。
enum TeamBoardScope: Equatable {
    case all
    /// 某支队伍: **含队长本人**（他是这支队伍的人，不是"另外一个人"）。
    case team(UUID)
    case orphans
}

// MARK: - 措辞 / 排序 / 度量

enum TeamBoardText {

    // MARK: 范围过滤

    /// worker 但找不到它的 main —— `parentId` 为空，或指向一个已经不在名单里的 id。
    ///
    /// ⚠️ 必须传 `mains`（而不是每次去名单里 `first`）: 这个判据在"过滤整张表"里被调 N 次，
    /// 而 `first` 是 O(n) ⇒ 一百人就是一万次比较。名单在调用方算一次。
    static func isOrphan(_ t: ScheduledTask, mains: Set<UUID>) -> Bool {
        guard t.role == .worker else { return false }
        guard let pid = t.parentId else { return true }
        return !mains.contains(pid)
    }

    /// 某个范围里有谁。**纯函数**（只吃名单，不碰库）⇒ 冒烟能直接断言"未归属到底是谁"。
    static func people(_ scope: TeamBoardScope, all: [ScheduledTask]) -> [ScheduledTask] {
        let mains = Set(all.filter { $0.role == .main }.map(\.id))
        switch scope {
        case .all:
            return all
        case .team(let id):
            // 队长本人也在这支队伍里 —— 少了它，"CI 看守 4" 里的那个 1 就无处可寻
            // （而泳道里明明画着它）。
            return all.filter { $0.id == id || $0.parentId == id }
        case .orphans:
            return all.filter { isOrphan($0, mains: mains) }
        }
    }

    // MARK: 档名

    /// 那一档的字。**不用 `TeamRowText.stateWord` 那一套** —— 那是"一句话"（在跑 4 分钟），
    /// 这里要的是"这一档叫什么"（在跑），用在统计行与检查器。
    ///
    /// 用「停用」而不是「已停用」: 这里是**标签**不是**状态叙述**，两个字并排更好排。
    static func stageTitle(_ stage: TeamStage) -> String {
        switch stage {
        case .running:  return L("在跑")
        case .queued:   return L("已排上")
        case .awaiting: return L("等回执")
        case .idle:     return L("空闲")
        case .disabled: return L("停用")
        }
    }

    // MARK: 时长 / 卡住（2026-12-02，泳道单行化时新增）

    /// 状态**持续了多久** —— 只给时长本身，不带状态词。
    ///
    /// 为什么要从 `TeamRowText.stateWord` 里拆出来: 泳道页把"状态"和"多久"放在**两列**上
    /// （胶囊管状态、右端管时长），而 `stateWord` 返回的是拼好的一整句（"在跑 12 分钟"）。
    /// 在视图里拿 `split` 去切那句话，等于让**措辞**决定**布局** —— 换一种语言的语序，
    /// 切出来就是错的。所以两件事各出一个函数。
    ///
    /// 口径与 `stateWord` 同源（同一批阈值、同样 `max(1,)` 兜底），只是不带前缀 ——
    /// 否则同一时刻两处显示会差一分钟。
    ///
    /// `nil` = 这一档没有"持续多久"这回事（停用 / 已排上 / 一天以内的空闲）。
    static func ageWord(_ s: TeamState, now: Date) -> String? {
        switch s {
        case .disabled, .queued:
            return nil
        case .running(let since):
            guard let since else { return nil }
            return spanText(now.timeIntervalSince(since))
        case .awaiting(let since):
            return spanText(now.timeIntervalSince(since))
        case .idle(let last):
            // 一天以内不报（"空闲 0 天"是噪音，与 `stateWord` 同一条）。
            guard let last, now.timeIntervalSince(last) >= 86_400 else { return nil }
            return spanText(now.timeIntervalSince(last))
        }
    }

    /// 秒数 → 「12 分钟」/「3 小时」/「2 天」。
    ///
    /// ⚠️ 进位点是 **60 分 / 24 时整整跨过**，不是四舍五入 —— 59 分钟要写「59 分钟」
    ///    而不是「1 小时」（那会让人以为已经过了一个整点）。与「59.9 秒不许提前跳 1:00」
    ///    同族的判据。
    private static func spanText(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return String(format: L("%lld 分钟"), minutes) }
        let hours = minutes / 60
        if hours < 24 { return String(format: L("%lld 小时"), hours) }
        return String(format: L("%lld 天"), hours / 24)
    }

    /// 超过 `max` 个字符就截断并补一个省略号 —— **可见长度不超过 `max`**。
    ///
    /// 为什么计入省略号: 说"最多 14 字"就应该是 14 个位置，不是"14 字正文 + 一个额外的点"。
    /// 差一个字符在列表里看不出来，但它是**这一行的宽度节拍**，一行的节拍错了整列就歪。
    ///
    /// ⚠️ 按 `Character` 数，不是按 `utf8.count` 也不是按 `utf16.count`:
    ///    中文一个字算一个，emoji（含组合 emoji）算一个 —— 按字节数会让"🐱"这种字
    ///    只占一个位置却被算成四五个，截出来的长度和眼睛看到的对不上。
    /// ⚠️ `max <= 1` 时只留省略号: 不返回空串（空串会让那一格读成"没数据"）。
    static func clipped(_ s: String, max: Int) -> String {
        guard max > 0 else { return s }
        guard s.count > max else { return s }
        guard max > 1 else { return "…" }
        return String(s.prefix(max - 1)) + "…"
    }

    /// 一段文字排出来有多宽 —— `NSFont` **实测**，不是"字数 × 单位宽"。
    ///
    /// 为什么不用字数估: 第②列是中英混排（`跑 0.4.2 全量冒烟`、`Kev 在等槽位`），
    /// 英文和数字只有汉字的三到四成宽。按字数算会把"放得下"判成"放不下"，
    /// 于是本该露出来的职责被整段吞掉 —— 而这个函数的唯一用处就是决定吞不吞。
    static func lineWidth(_ s: String, fontSize: CGFloat = Tune.teamLaneBodySize,
                          weight: NSFont.Weight = .regular) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        return (s as NSString).size(withAttributes: [.font: font]).width
    }

    /// 按**宽度**裁一段文字（不是按字数）。
    ///
    /// 为什么需要它: 第②列能用多宽是**量出来的**（`columnTwoWidth`），而能放多少字取决于中英
    /// 文比例 —— 同样 487pt，中文放得下 42 个字，`Web Search, Compute` 那种放得下 60 多。
    /// 按字数裁两边都会裁错: 中文留一大片空白（2026-12-02 boss 截图里那块红框就是这个），
    /// 英文又切得太早。
    ///
    /// ⚠️ 尾部一律补 `…`，判据是**补完之后**仍然放得下（所以先扣掉省略号自己的宽度）。
    /// ⚠️ 连一个字都放不下时返回 `…` 而不是空串 —— 空串会让那一格读成"这个人没有数据"
    ///    （同 `clipped(_:max:)` 的判据）。
    static func clippedToWidth(_ s: String, width: CGFloat,
                               fontSize: CGFloat = Tune.teamLaneBodySize,
                               weight: NSFont.Weight = .regular) -> String {
        guard !s.isEmpty, width > 0 else { return "" }
        if lineWidth(s, fontSize: fontSize, weight: weight) <= width { return s }
        let ellipsis = "…"
        let room = width - lineWidth(ellipsis, fontSize: fontSize, weight: weight)
        guard room > 0 else { return ellipsis }
        // 二分: 找"放得下的最长前缀"。逐字减在长职责上是 O(n) 次 NSFont 测量。
        var lo = 0
        var hi = s.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineWidth(String(s.prefix(mid)), fontSize: fontSize, weight: weight) <= room {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo == 0 ? ellipsis : String(s.prefix(lo)) + ellipsis
    }

    /// 第②列那一行的**切法**：`正在干 · 职责` 按宽度分，不按字数。
    ///
    /// 结论只有三种，**最多一个省略号**（这是这个函数的全部目的）:
    ///   · 「正在干」+ 分隔 + 职责最少额度都放得下 ⇒ 保留完整的「正在干」，
    ///     剩下的宽度全给职责（职责可能被尾部截一次 —— 那也只有一个省略号）;
    ///   · 「正在干」自己就超宽 ⇒ 只截它，**职责整段不画**。前两道门只能把职责截短，
    ///     截到剩两三个字时一行会出现两个省略号（`… · 设计稿配色与暗…`），
    ///     读的人得先分辨"这行是不全还是就这么多"（2026-12-02 A 案）;
    ///   · 剩下的宽度不够 `teamLaneDutyMinChars` 个汉字 ⇒ 职责也不画（半截比不画更脏）。
    ///
    /// `width == nil` = 首帧还没量到内容宽 ⇒ 退回**旧的字数上限**
    /// （`Tune.teamLaneDoingMaxChars` / `…DutyMaxChars`）先画出来，宽度收敛后的第二帧再按真宽度算。
    /// 传 `0`（窄到没有第②列）⇒ 职责不画、正在干照画（与改前的 `dutyFits(in: 0)` 同结论）。
    static func doingDutyLine(doing: String, duty: String, in width: CGFloat?,
                              fontSize: CGFloat = Tune.teamLaneBodySize)
        -> (doing: String, duty: String) {
        guard let width else {
            return (clipped(doing, max: Tune.teamLaneDoingMaxChars),
                    clipped(duty, max: Tune.teamLaneDutyMaxChars))
        }
        guard width > 0 else { return (doing, "") }
        guard !duty.isEmpty else { return (clippedToWidth(doing, width: width, fontSize: fontSize), "") }
        let sep = doing.isEmpty ? 0 : lineWidth(Tune.teamLaneDotSeparator, fontSize: fontSize)
        let doingW = lineWidth(doing, fontSize: fontSize)
        // 汉字方块宽 = 字号，所以 N 个汉字 = N × 字号，不必再过一遍 NSFont。
        let reserve = CGFloat(Tune.teamLaneDutyMinChars) * fontSize
        if doingW + sep + reserve <= width {
            return (doing, clippedToWidth(duty, width: width - doingW - sep, fontSize: fontSize))
        }
        return (clippedToWidth(doing, width: width, fontSize: fontSize), "")
    }

    // MARK: 第②列的宽度账

    /// 内容宽 → 名单第②列（「在干什么 · 职责」）能用多宽。
    ///
    /// **全仓唯一一份**算法。以前这套账散在三处（`rowLine` 的字面量、探针的手算常数、
    /// 注释里的估算），于是探针报 295 而实际是 279 —— 漏了行内左右各 8 的 padding，
    /// 差这 16pt 就够让最长那行多吞一个半字。视图与探针都调这里，别再手抄。
    ///
    /// 六项：内容区左右内边距 · 名单行左右内边距 · ① 块（名字 + 间隔 + 胶囊）· 两处块间距 · 读数。
    /// 第②列（弹性那一块）能拿到的宽度 —— 视图 `rowLine` 那一行 HStack 的**算术副本**。
    ///
    /// ⚠️ **改版式时这里必须与 `TeamLaneBoard.rowLine` 一起改**：两边是两份手写，漂了之后
    ///    切字按错的宽度算，表现是"明明放得下却截了一个省略号"（或反过来，画出去被 `lineLimit`
    ///    二次截成两个省略号）。冒烟 ㊲ 的 `colDelta` 只抓"公式里混进了按比例的项"，
    ///    抓不到漏掉一个定宽块 —— 那种错只有人对账。
    static func columnTwoWidth(contentWidth: CGFloat, nameColumnWidth: CGFloat) -> CGFloat {
        contentWidth
            - Tune.teamBoardHPadding * 2
            - Tune.teamLaneRowPadH * 2
            // ① 块：头像 + 间隔 + 名字格 + 间隔 + 胶囊（2026-12-03 表格版把头像搬到了行首）
            - (Tune.teamRowAvatarSize + Tune.teamLaneNameGap
               + nameColumnWidth + Tune.teamLaneNameGap + Tune.teamLanePillWidth)
            // 四块之间**三个**间隔（①② / ②③ / ③④）—— 原来只有三块所以是 2。
            - Tune.teamLaneBlockGap * 3
            - Tune.teamRowRoleWidth
            - Tune.teamLaneReadoutWidth
    }

    /// **卡住**了没有 —— 等回执且已经等过 `thresholdHours`。
    ///
    /// 为什么"等回执"要单独判: 它和"在跑"在界面上的重量完全不同。在跑是**它在干活**，
    /// 等回执是**我该动手了**；一单等了两天，那已经不是状态，是事故。
    /// 阈值从外面传（住 `Tune`），这样冒烟能喂极值、不必真等两天。
    static func isStuck(_ s: TeamState, now: Date, thresholdHours: Double) -> Bool {
        guard case .awaiting(let since) = s else { return false }
        return now.timeIntervalSince(since) >= thresholdHours * 3600
    }

    // MARK: 卡片第二行 / 状态行
    //
    // ⚠️ `cardSubtitle`（"归属 · 时态"→"只写归属"）2026-12-02 **随卡片墙一起删了**。
    //    它是那面墙的第二行，而墙没了 —— 留着就成了一条只有冒烟在守的死代码
    //    （断言恒绿、界面根本没画，本仓把这叫"假门"）。现在"这人归谁"由**分组**回答:
    //    他站在哪一节的组头下面。同一件事不再需要第二处措辞。

    // 卡片上那行**状态** = `TeamRowText.stateWord`，本文件**不再有 `cardStateLine`**。
    //
    // ⚠️ 2026-11-27 出图后改回单标签：上一版让停用档多带一句后果（「停用 · 派了会被拒」），
    //    而一屏三张停用卡就是**同一句后果复读三遍**，同时顶栏 chip 还写着「3 停用」。
    //    后果本身没丢，搬去了检查器（`whoBlock`）—— 点开那一栏有整行空间把它说完。
    //    判据：**卡片是扫视面，一句话只许出现一次；要解释的话去检查器说。**

    // MARK: 组内排序

    /// 组内排序 —— **不是按名字，是按"最该被我看见的"**。
    ///
    /// 两级: ① **档位**（在跑 → 已排上 → 等回执 → 空闲 → 停用，即 `TeamStage.rawValue`）；
    /// ② 同档内按各自的时刻键:
    ///   · 在跑 —— 起跑时刻**升序**（跑得久的浮上来: 那是"卡住了"的最大嫌疑）
    ///   · 已排上 —— 到点时刻**升序**（最快起跑的在上）
    ///   · 等回执 —— 交活时刻**升序**（等最久的在上）
    ///   · 空闲 —— 最后动过**升序**，`nil` 排最前（"从没跑过"= 最久没动）
    ///   · 停用 —— 同空闲。**文档说"按停用时刻"，而本仓没有这个字段**
    ///     （`ScheduledTask` 没有 `updatedAt`）⇒ 用"最后动过"顶替，并在界面上不声称是停用时刻。
    ///     这是**如实降级**，不是凑数: 两档之间唯一有意义的比较本来就是"谁更久没动静"。
    ///
    /// ⚠️ 2026-11-27 起**不再按档过滤**（泳道退役，一张卡只属于一个组，不归属某一列）。
    ///    档位从"第几次调用"变成"排序的第一级键" —— 顺序语义一字未改。
    ///
    /// 排序必须**确定**: 键相等时按 `createdAt`（建人顺序）再按名字。
    /// `sort` 本身不稳定，少了这个 tiebreaker，同键的两张卡每 tick 换位 —— 而"位置固定"
    /// 正是这个页面敢叫人靠位置认人的前提。
    static func order(_ people: [ScheduledTask], states: [UUID: TeamState]) -> [ScheduledTask] {
        people.sorted { a, b in
            let sa = stateOfOrIdle(a, states), sb = stateOfOrIdle(b, states)
            let ra = TeamStage.of(sa).rawValue, rb = TeamStage.of(sb).rawValue
            if ra != rb { return ra < rb }
            let ka = sortKey(sa) ?? .distantPast
            let kb = sortKey(sb) ?? .distantPast
            if ka != kb { return ka < kb }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.name < b.name
        }
    }

    /// 没算过状态的人当"从没动过"（与 `SchedulerService.teamState(of:)` 的兜底同一个值）——
    /// 页面不会因为一条还没进快照的行就少画一个人。
    private static func stateOfOrIdle(_ t: ScheduledTask, _ states: [UUID: TeamState]) -> TeamState {
        states[t.id] ?? .idle(lastActive: t.lastRunAt)
    }

    private static func sortKey(_ s: TeamState) -> Date? {
        switch s {
        case .running(let d):  return d
        case .queued(let d):   return d
        case .awaiting(let d): return d
        case .idle(let d):     return d
        case .disabled:        return nil
        }
    }

    // MARK: 队伍色

    /// 看板上每支队伍的**色板下标**（key = main 的 id）。
    ///
    /// 三条都要，缺一条就出"看起来一样"或者"颜色乱跳":
    ///   · **互不相同**（队伍数 ≤ 色板数时）—— 这条就是 boss 那句「不同的团队，应该有颜色区分」
    ///     的白话。第一版按 uuid 取哈希取模，六色两支队伍有 1/6 概率**撞成同色**，而撞了之后
    ///     每一张卡都"看起来是对的"，只有并排摆着才看得出来 ⇒ 拿互不相同当判据。
    ///   · **同 uuid 同色，且与传入顺序无关**（先按 uuid 排序再取位）—— 排序是确定的，
    ///     所以 `mains` 这一年的排列怎么变都不影响颜色。
    ///   · **不随进程重播种** —— 不碰 `hashValue`（Swift 每个进程重播种，重启一次全换色）。
    /// 代价明写: 队伍数变了（新建/删一支）时，排它后面的那些会挪一个色 —— 要"永不挪"就得容忍
    /// 撞色（确定性哈希的必然结果），两者只能选一个，这里选**不撞色**。
    static func tintIndexMap(teamIds: [UUID]) -> [UUID: Int] {
        let sorted = teamIds.sorted { $0.uuidString < $1.uuidString }
        var out: [UUID: Int] = [:]
        for (i, id) in sorted.enumerated() { out[id] = i % CodexTheme.teamTints.count }
        return out
    }

    /// 这张卡的颜色下标 —— **worker 跟它那支队伍同色**（否则一张卡写着"归 X"却与 X 不同色）。
    ///
    /// `nil` = 它没有队伍，调用方画中性灰。两种来源: ① 老库里本来就空着的 `parentId`;
    /// ② **挂在已被删除的 main 上**（`parentId` 是个悬挂值 —— 域层故意不置空，见
    /// `PersistenceStore` 那段「删 main 之后故意不置空」）。第二种只有调用方知道，
    /// 所以 `parentIsAlive` 从外面传进来 —— 与卡片第二行那个「未归属」用同一个判据，
    /// 不能一处说"没队伍"、另一处还给它上队伍色。第三种是"自己的 id 不在表里"——
    /// 那只可能是**筛选后没列出来的那支**，同样按"没队伍"处理，别现编一个色出来。
    static func cardTintIndex(_ t: ScheduledTask, parentIsAlive: Bool,
                              tintMap: [UUID: Int]) -> Int? {
        if t.role == .worker {
            guard let pid = t.parentId, parentIsAlive else { return nil }
            return tintMap[pid]
        }
        return tintMap[t.id]
    }

    // MARK: 度量
    //
    // ⚠️ `cardColumns(available:)`（"一行摆几张 200pt 的卡"）2026-12-02 **删了** ——
    //    卡片墙退役，这一页不再有"摆几张"这回事: 名单是一行一个人（2026-12-03 起是表格）。
    //    留着它同样是"只有冒烟在守的死代码"。

    /// 名字那一格多宽 —— **按这一页最长的名字算一次**，不是每人一格、也不是写死一个数。
    ///
    /// 三个选项都试过，只有这个同时成立:
    ///   · **写死 120**（2026-12-02 第一版）: 人均 2~4 个汉字 = 25.5~51pt，白放 70~95pt ⇒
    ///     boss 原话「名称和胶囊现在离的比较远」。
    ///   · **每行按内容撑**: 名字长短不一 ⇒ 胶囊的左边线逐行参差，而胶囊那一列正是扫视的锚。
    ///   · **按全页最长的名字算一次**（现在）: 全页一个宽度 ⇒ 胶囊仍然对齐；名字普遍短的那一页
    ///     自然就贴得近。代价: 谁把某个助理改成很长的名字，整页①块会变宽一点（罕见事件，
    ///     而且那本来就该是编辑器里的事）。
    ///
    /// 中文字宽**实测**（`NSFont`，字重与视图一致），左右共留 6pt 余量；
    /// 上下夹在 `[teamLaneNameMinWidth, teamLaneNameMaxWidth]` —— 上限之外的名字尾部截断。
    ///
    /// ⚠️ 2026-12-02 第三轮: 原来是 `6 + 字数 × 12.5`。那个式子两端都错 ——
    ///    对拉丁名**高估近 2 倍**（`DataVisualization` 实测 103.6pt，估成 218.5pt），
    ///    而上限 96 又把它砍掉一半 ⇒ 队里两个英文名一起被截成 `DataVisualiza…`。
    ///    现在直接量: 谁最宽就是谁，量出来多少给多少（上限仍是 150 兜底）。
    static func nameColumnWidth(_ names: [String]) -> CGFloat {
        let widest = names.map {
            lineWidth($0, fontSize: Tune.teamLaneNameFontSize, weight: .medium)
        }.max() ?? 0
        return min(Tune.teamLaneNameMaxWidth, max(Tune.teamLaneNameMinWidth, widest + 6))
    }

    // MARK: 统计行
    //
    // ⚠️ `statChips` / `scopeLines` 2026-12-02 **一起删了**（连同 `StatChip` 结构:
    //    它只服务这两个函数）。顶栏那排 chip 与它们守的"只列非零档 / 队伍数 >1 才出现"
    //    随卡片墙退役 —— 五列的列头（"在跑 8 / 已排上 1 / …"）已经把同一批数字说了一遍，
    //    顶栏现在只回答列头不说的那件事: 这一页有多少人、多少支队伍（`TeamLaneBoard.headerBar`）。

    /// 一个人都还没有时的整页空态（**一句去哪里建**）。
    ///
    /// 判据: 空态必须给出**下一步去哪**，而不是只说"还没有"。这个页面的入口在侧栏，
    /// 而人可以是从定时任务页点过来的 —— 只写"还没有助理"，他下一步会去翻设置。
    static func emptyBoardLine() -> String {
        L("还没有助理。去「定时任务」新建一个，或把已有的改成助理（执行）")
    }

    // MARK: 名单右端那三格数字

    /// `41.2k` / `1.2k` / `860` / `—`。
    ///
    /// 为什么用 k 而不是原始位数: 三格挤在名单右端一块 240pt 里（间距 14），
    /// `1234567` 这种七位数会把整块撑宽、连带把第②列「在干什么」挤短。
    /// 一位小数够用来比较量级，而"具体多少"在展开面板里（那是逐人查的）。
    ///
    /// `0 → "—"` 是**如实**: 没跑过的人没有 token 这个概念，写 `0` 会被读成"跑了但没花钱"。
    static func tokenLabel(_ n: Int) -> String {
        guard n > 0 else { return "—" }
        if n >= 1_000_000 {
            return String(format: "%.1fm", Double(n) / 1_000_000)
        }
        if n >= 10_000 {
            return String(format: "%.1fk", Double(n) / 1_000)
        }
        if n >= 1_000 {
            return String(format: "%.2fk", Double(n) / 1_000)
        }
        return "\(n)"
    }

}

/// 名单右端那三格数字的**快照**（2026-11-27，2026-12-02 从卡底搬进名单行）。
///
/// ⚠️ 为什么必须是快照而不是 `body` 里现算: 每格都是一条聚合查询，而一个人要三格。
/// 七个人放进 `body` = 一次滚动求值几十次 × 七个人 —— 与本文件头那条「视图层没有门，
/// 把能断言的抽出来」同源的纪律，也是 `teamStates` 那条「界面读快照」。
/// 刷新点与 `teamStates` **同一个**（`SchedulerService.refreshTeamStates`），不另开时点。
///
/// ⚠️ **三格全部来自 db，一格都不读盘**（2026-11-27 boss：「台账计算有点麻烦，能不能换成
///    别的可以从 db 获取的指标」）。原来第三格是「台账 · 验收 7/9」，要每人读一次交接文件
///    （≤4420 字）再逐行 parse —— 那是这一页唯一碰文件系统的地方，也是"麻烦"的全部来源。
///    换成**交活**（`agent_delegations` 里 `status = 'done'` 的条数）之后:
///    三格都是"这台机器上它一共产出过多少"，语义还更齐（token / 回合 / 交活都是累计量）。
///    ⚠️ 台账本身没消失 —— 它还在**展开面板**里（点开谁才读一次，本来就只读一次）。
struct TeamCardStat: Equatable {
    var tokens: Int = 0
    var turns: Int = 0
    /// 交过几次活 —— `agent_delegations.status = 'done'` 的条数。
    var doneDelegations: Int = 0

    static let empty = TeamCardStat()

    var tokenLabel: String { TeamBoardText.tokenLabel(tokens) }
    /// 交活数: 0 显示 `—`（与 token 同一条理由 —— 没交过就是没交过，写 `0` 会被读成"交了但记成 0"）。
    var doneLabel: String { doneDelegations > 0 ? "\(doneDelegations)" : "—" }
    /// 回合数: 0 也显示 `—`。
    ///
    /// ⚠️ 2026-12-02 补的: 原来直接写 `"\(turns)"`，于是同一行读成
    ///    `— token · 0 回合 · 交活 —` —— **两个 `—` 夹着一个 `0`**。而这两组数只有一种
    ///    同时为零的原因（没跑过），同一件事给出两种写法，读的人得先判断哪个是真的。
    var turnsLabel: String { turns > 0 ? "\(turns)" : "—" }

    // ⚠️ 曾经有过一个 `isQuiet`（三项全零）用来"待命卡省掉那一行"，2026-11-27 已删:
    //    boss 的判据是**版式不许随状态变形** —— 同一张卡今天一句话、明天三格，
    //    读的人每次都得重新认一次版式，比「— 0 —」那点噪声难受得多。
    //    所以三格**恒在**，别再为"空"加特判。
}
