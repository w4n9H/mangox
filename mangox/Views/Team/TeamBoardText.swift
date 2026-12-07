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
//  ⚠️ 2026-12-02 起，"摆得下几张"这件事**不再属于这一层**: 泳道是**一行自然流**
//     （2026-12-04 从五列等分改成自然流，每组最多 `Tune.teamLaneAvatarCap` 个头像），
//     名单是一行一个人。
//     原来那套 `cardColumns(available:)` 连同卡片墙一起删了 —— 见下面 `度量` 那一段的说明。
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

    /// 活动流里那一句「跑 XXX」—— 取 `delegation.goal` 的**第一句**。
    ///
    /// 为什么取第一句而不是截若干字: `goal` 是派活时写的一段话（"跑一遍全量冒烟，重点看
    /// 团队页与 CLI 两段；跑完把失败项列出来"）。第一句通常是这件事的名字，后面的都是要求。
    /// 流里一行只放得下一件事的名字 —— 截字数会在半个要求上断开，看着像话说了一半。
    ///
    /// 分隔符认 `。` `；` 与句点后的空白（`goal` 可能是中英混写）。**不认 ASCII 句点**:
    /// `0.4.2` / `v1.0` / 文件名里的点会把一句话切碎。
    static func firstSentence(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return flat }
        for mark in ["。", "；"] {
            if let r = flat.range(of: mark) {
                let head = String(flat[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return head }
            }
        }
        // 英文句点只在**后面跟空白**时算句末（`v1.0 ` 那种），`0.4.2` 不算。
        if let r = flat.range(of: ". ") {
            let head = String(flat[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { return head }
        }
        return flat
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
    /// 六项：内容区左右内边距 · 名单行左右内边距 · ① 块（行首头像 + 间隔 + **角色** + 间隔 +
    /// 名字 + 间隔 + 胶囊）· **两处**块间距 · 读数。
    ///
    /// ⚠️ **加一列就要来这里减一次**。2026-12-03 名单行加了行首头像与角色列，这里同步减掉；
    ///    只改 `rowLine` 不改这里的话，第②列会以为自己还有原来那么宽 —— 职责那一段
    ///    就会在放不下的宽度上被画出去（省略号的判断全错）。
    /// 2026-12-04: 角色列从"独立一块"**挪进 ① 块、名字前面**（boss: 「把【管理/执行】
    ///    移动到前面来」）⇒ 少一处块间距（3 → 2）、多一个名字间隔（10）。净 +40pt 给第②列。
    static func columnTwoWidth(contentWidth: CGFloat, nameColumnWidth: CGFloat) -> CGFloat {
        let raw = contentWidth
            - Tune.teamBoardHPadding * 2
            - Tune.teamLaneRowPadH * 2
            - (Tune.teamRowAvatarSize + Tune.teamLaneNameGap
               + Tune.teamRowRoleWidth + Tune.teamLaneNameGap
               + nameColumnWidth + Tune.teamLaneNameGap + Tune.teamLanePillWidth)
            - Tune.teamLaneBlockGap * 2
            - Tune.teamLaneReadoutWidth
        // 2026-12-07: **封顶**（理由在 `Tune.teamLaneColumnTwoMax`）。窄窗口下这个 min 不起作用，
        // 宽窗口下它把"多出来的宽度"交还给行尾 —— 视图那边同一刀，两处必须同源。
        return min(raw, Tune.teamLaneColumnTwoMax)
    }

    // MARK: 名册的分组计划（2026-12-07）

    /// 名册的**三段**划分 —— 纯函数，因为"谁被合并进那一行提示"是**语义**，住在视图里就只能靠肉眼。
    ///
    /// 病（boss：「名册还是不够紧凑」）：`visible` 只露需要人管的那几行，而 `roster` 是
    /// **每节无条件画组头** ⇒ 4 个组头里 2 个下面一行都没有（"写清楚了的 6 人 · 另 6 人"
    /// 底下直接接下一个组头）。量出来组头 129pt、数据行只有 60pt。
    ///
    /// ⇒ 分三段：
    ///   · `rows`   —— 有可见行的节，**照原样**画组头 + 行（次序不变）；
    ///   · `folded` —— 一个可见行都没有、但**里面确实有人**的节 ⇒ 合并成**一行**提示
    ///     （"另外 N 组 · M 人不需要处理"），点它把这些组一起展开；
    ///   · 一个**人也没有**的节 ⇒ 两边都不进（画一个空组头只是让页面更长）。
    ///
    /// ⚠️ `folded` 里的组**必须保留"能打开"的入口** —— 合并之后如果只是把组头删掉，
    ///    那几个组就永远打不开了（组头就是唯一的开关）。所以这一行是**按钮**，不是纯文字。
    static func rosterPlan(sections: [TeamLaneSection],
                           open: Set<String>) -> (rows: [TeamLaneSection], folded: [TeamLaneSection]) {
        var rows: [TeamLaneSection] = []
        var folded: [TeamLaneSection] = []
        for s in sections {
            if s.people.isEmpty { continue }
            if TeamAttention.visible(s.people, open: open.contains(s.id)).isEmpty {
                folded.append(s)
            } else {
                rows.append(s)
            }
        }
        return (rows, folded)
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
    //    卡片墙退役，这一页不再有"摆几张"这回事: 泳道是一行自然流（每个组按人头占宽，
    //    没有"列"也没有"坑"），名单是一行一个人。留着它同样是"只有冒烟在守的死代码"。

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
    /// 最后一张派活单是不是**没干成**（`failed`）—— 名册折叠后"要不要自动露出来"的第三判据。
    ///
    /// 2026-12-04: 名册默认折叠，"没干成"的人必须自己露出来（否则失败比空闲还难被看到）。
    /// 真源与「交活」同一张表（`agent_delegations`），只读、不加表。
    /// ⚠️ 已知缺口: **单人助理**（没人派活给它）不会有任何 delegation 行 ⇒ 这一格恒 false。
    ///    要根治得等"每轮运行记录"落库（活动流那一批的后续），别用别的东西凑一个近似值。
    var lastFailed: Bool = false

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

// MARK: - 折叠 / 活动流（2026-12-04）

/// 折叠组的**记住** —— 键是分组 id（队伍 UUID 或 `orphans`），值是一个字符串集合。
///
/// 为什么放 `UserDefaults` 而不是 settings 表: 这是**这台机器上这个人怎么看这一页**的偏好，
/// 不是产品配置 —— 换台机器不该带过去，也不该进备份/跨设备同步。
/// ⚠️ 默认**空集 = 全折叠**（boss 定）。空集与"全部展开"必须能区分开，所以存的是
///    **展开的那几组**，不是折叠的那几组 —— 存折叠集的话，"新加了一支队伍"会被默认展开，
///    而这片页子的默认是收起。
enum TeamFoldStore {
    static let key = "teamOpenSections"

    static func load(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    static func save(_ ids: Set<String>, _ defaults: UserDefaults = .standard) {
        // 排序后再存: `Set` 的顺序随哈希种子变，不排序的话每次写盘内容都不同 ——
        // 调试时 `defaults read` 出来的东西一直在跳，会让人以为状态没记住。
        defaults.set(ids.sorted(), forKey: key)
    }
}

/// 这个人**要不要在折叠态下也露出来**（boss 2026-12-04: 「等回执 / 卡住 / 没干成的组必须自动展开」）。
///
/// 三条判据各回答一件事:
///   · `awaiting` —— 它交了活，等我看；
///   · `stuck`    —— 它等回执等过头了（等得比阈值久），光"在等"不会亮；
///   · `lastFailed` —— 上一单没干成，得有人管。
///
/// ⚠️ 这是**展示层**的一条判据，不参与排序: 露出来的人仍然按组内原序排（`TeamBoardText.order`），
///    不因为"需要人管"被提到组内最前面 —— 那样一有人状态一变，那一行就会跳位置。
///
/// ⚠️ 两个函数都放在这里、而不是留在 `TeamLaneBoard` 里当私有方法: 视图层没有门，
///    而"哪几行露出来"是这一版最大的行为变化 —— 它必须能被冒烟断言（与
///    `TeamBoardText.doingDutyLine` 同一条纪律: 能断言的从视图里抽出来）。
enum TeamAttention {
    static func needed(stage: TeamStage, stuck: Bool, lastFailed: Bool) -> Bool {
        stage == .awaiting || stuck || lastFailed
    }

    /// 折叠态下这一组**画哪几行**。
    ///
    /// `open` = 用户手动展开过这一组 ⇒ 全画（他明确说了要看）。
    /// 否则**只画需要人管的那些**（boss:「只露需要人管的那几行」）。
    ///
    /// ⚠️ 输出恒是输入的**子序列**（按原序过滤，不重排、不去重）——
    ///    排序是 `TeamBoardText.order` 的事，这里只负责"藏谁"。
    ///    顺手排一次的话，一有人状态变化，剩下那几行的相对位置就会跳。
    static func visible(_ people: [TeamLanePerson], open: Bool) -> [TeamLanePerson] {
        guard !open else { return people }
        return people.filter { needed(stage: $0.stage, stuck: $0.stuck, lastFailed: $0.stat.lastFailed) }
    }

    /// 组头右侧那半句 —— 折叠态与展开态**说不同的话**，因为要做的事不同:
    ///   · 展开着 ⇒ 「收起」（点了会收起来）；
    ///   · 折叠着但有藏起来的 ⇒ 「另 4 人」（点了会露出来，而且**必须**写清楚还藏了几个 ——
    ///     "3 人"的组下面只看到 1 行，不解释就成了"数据丢了"）；
    ///   · 折叠着且一个也没藏（全员都需要人管）⇒ **空串**：没有可展开的东西，
    ///     写一个「展开」等于请人去点一个空动作。
    static func foldHint(open: Bool, hidden: Int) -> String {
        if open { return L("收起") }
        return hidden > 0 ? String(format: L("另 %lld 人"), hidden) : ""
    }
}

/// 活动流一条 = **一次已经收尾的派活**。
///
/// 为什么只要终态: 见 `PersistenceStore.recentFinishedDelegations` 的注释 —— "发生了什么"
/// 是历史，"正在发生"不在流里。
///
/// ## 2026-12-04 第二版: 按 boss 的参考图重排
///
/// 第一版做成了**表格**（时刻/名字/目标/结果四列 + 分隔线）。boss: 「和我给的完全不是一个事」
/// —— 他的图是**事件卡片流**: 头像 → 名字 → 一根彩色小竖条 → 标题 → 下一行副标题 → 右侧描边胶囊。
/// 结构差别不在配色，而在"一行里有几个锚点":
///   · 头像让"谁"变成**可认的**（扫视时不用读名字）；
///   · 那根小竖条是**行的起笔**（title 从它右边开始，读的时候眼睛有个落点）；
///   · 胶囊把结果**框起来**（纯文字右对齐时它读作"又一个词"，框起来才读作"结论"）；
///   · 副标题承载**那一单的细节**（验收进度 / 为什么没干成 / 等你决定什么）。
/// 表格版这四样都没有，所以哪怕信息一样，读起来也只是"一张日志表"。
struct TeamActivity: Identifiable, Equatable {
    let id: UUID
    /// 「10:30」/「12-03」—— **已格式化好的字符串**，不是 `Date`。
    ///
    /// 为什么在这里就定型: 它一天要画几十遍（每次 `teamStates` 变一次就重排一次 body），
    /// 而 `DateFormatter` 建一个要几百微秒 —— 逐行建十次就是每帧几毫秒。组装方
    /// （`SchedulerService.refreshTeamActivities`）一次性格式化，视图只负责贴上去。
    ///
    /// ⚠️ 两种形态**等宽**（都是 5 个字符）: 今天的写 `HH:mm`，更早的写 `MM-dd`。
    ///    全用 `HH:mm` 会让昨天 22:40 和今天 22:40 长得一样（这一页上一版就被这条坑过:
    ///    「07:12 分不清是今天还是上周」）；全用 `MM-dd HH:mm` 又比参考图宽一截。
    let at: String
    /// 这个人是谁 —— 头像与描边色**从名册里借**（`TeamLanePerson`），不在这里另存一份
    /// （另存就要自己算 emoji 与队伍色，两处各算一遍必然有一天不一样）。
    let whoId: UUID
    /// 名字的兜底（助理已被删时用得上；有 `whoId` 时以名册为准）。
    let who: String
    /// 这一单要干什么（`delegation.goal` 的首句）。
    let goal: String
    let kind: Kind
    /// 失败/作废的原因 —— `delegation.note`。
    ///
    /// boss 2026-12-04: 「"没干成"要带上原因」。没有这一行，"没干成"三个字就只是个判决，
    /// 读的人还得自己去翻会话才知道为什么 —— 而这一页的用处正是"不用翻"。
    let note: String?
    /// 交活时 worker 写的一句话结论 —— 已交活/等回执那一行的副标题就是它。
    ///
    /// ⚠️ 曾经还想显示「验收 N 项 · 达成 M」。那要**落库快照**（台账文件是当前态，
    ///    现读会让历史数字跟着后来变），而 boss 2026-12-04 明确说这批不做 ⇒ 已撤回，
    ///    `agent_delegations` 一列都没加。副标题只用**已经存着的东西**（note / summary）。
    let summary: String?

    /// 四态 —— 与 `DelegationStatus` **不是**一一对应: `done` 要按"回执消费了没有"劈成两档
    /// （`awaiting` = 交了活但我还没看，那是这一页唯一"轮到你了"的行）。
    ///
    /// ⚠️ 这个劈法与应用自己的判据同源（`SchedulerService.refreshTeamStates` 里
    ///    「等回执」那一档读的就是 `latestUnreportedByWorker`），不是这里另发明一个。
    enum Kind: Equatable {
        case delivered      // 已交活（回执也消化了）
        case awaiting       // 等回执（交了活，我还没看）
        case failed         // 没干成
        case cancelled      // 作废
    }

    /// 上限 —— 10 条（boss 定，且留了"以后看 10 / 15 的区别"的口子）。
    ///
    /// 依据（出图量出来的，不是拍的）: 一行 **55pt**（标题 19 + 上 8 下 8 + 副标题 16 + 间距 4），
    /// 十行 550pt。整页在 13 寸（可用高约 700pt）里的账:
    ///   顶栏 30 + 泳道（列头 16 + 井 40）56 + 间距 14 + 活动流 572（含段头）
    ///   + 分隔 10 + 四组**折叠**的组头 4×34 = 136 + 自动露出的 2 行 2×32 = 64 + 上下留白 40
    ///   ⇒ 约 **920pt**。
    ///
    /// ⚠️ **这一页要滚**（第一版做成表格时不用，那时一行 25pt；改成参考图那种两行卡片之后就超了）。
    ///    这是**有意的取舍**: 副标题（交活时那句结论 / 为什么没干成）是这一版存在的理由，
    ///    为了"不滚"把它删掉等于把这一版退回表格。想让它一屏放下只有一个旋钮 —— 把这个数调到 6，
    ///    但先算清楚: 6 条 = 330pt，整页约 680pt，刚好卡进 700。
    /// ⚠️ 调大（15）时: +275pt ⇒ 整页 1195pt，滚得更长。
    static let limit = 10

    /// 结果词 —— 与名册的**状态**词是两套: 那是"现在是哪一档"，这是"这一单怎么了"。
    static func word(_ k: Kind) -> String {
        switch k {
        case .delivered: return L("已交活")
        case .awaiting:  return L("等回执")
        case .failed:    return L("没干成")
        case .cancelled: return L("作废")
        }
    }

    /// 胶囊里那个小图标 —— 与词一起回答"这一单怎么了"，不单独承载信息
    /// （颜色 + 图标 + 词三样说同一件事，是为了在任何一种通道失效时都还读得出来）。
    static func icon(_ k: Kind) -> String {
        switch k {
        case .delivered: return "checkmark"
        case .awaiting:  return "hourglass"
        case .failed:    return "xmark"
        case .cancelled: return "minus"
        }
    }

    /// 副标题 —— **一行字，说清那一单的细节**。两种来源:
    ///   ① 没干成 / 作废 ⇒ 原因（`note`）原文照搬；
    ///   ② 已交活 / 等回执 ⇒ 交活时那句结论（`summary`）的首句。
    ///
    /// 空串 = 这一行没有副标题（不画 `·`、不画空行、也不画占位破折号）。
    ///
    /// ## 为什么不再带「—— 这一件没干成」这句判决（2026-12-04 boss: 「把那个冗余去掉」）
    ///
    /// 活动流收成**一行**之后，右边那个胶囊就挨在同一行的尾巴上、写着「✕ 没干成」——
    /// 附注里再说一遍「—— 这一件没干成」是同一句话说两遍。作废原来也是这个道理（`note`
    /// 里常已经写着"先作废"），现在两者合并成一条。
    /// 没有 `note` 时**也不硬造一句话**: 胶囊已经说明结局，"没有留下原因"这种话是替系统
    /// 自证清白，读的人只想知道发生了什么。
    ///
    /// ⚠️ 只用 `agent_delegations` **已经存着的**两个字段（`note` / `summary`）。
    ///    「验收 N 项 · 达成 M」需要落库快照 —— boss 2026-12-04 明确这批不做，已撤回。
    /// ⚠️ 纯函数，所以冒烟能断言（`CaseAgentTeam` ㊼）。
    static func subtitle(_ a: TeamActivity) -> String {
        switch a.kind {
        case .failed, .cancelled:
            guard let note = a.note, !note.isEmpty else { return "" }
            return note
        case .delivered, .awaiting:
            guard let s = a.summary, !s.isEmpty else { return "" }
            return TeamBoardText.firstSentence(s)
        }
    }

}
