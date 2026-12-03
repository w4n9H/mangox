//
//  TeamLaneBoard.swift
//  助理团队页的**展示层**（2026-12-02，第三次改主轴）。
//
//  ## 为什么泳道回来了，而这次只占一行
//
//  这一页换过两次主轴，各留了一个病:
//    · 2026-11-25 泳道 = **队伍 × 状态**二维。非工作态四列空着 ⇒ 四条空跑道；
//      高度 = 队伍数 × 格高 ⇒ 四支队就吃掉整屏。
//    · 2026-11-27 卡片墙 = 一维平铺。空白没了，但同屏分不清谁在什么状态 ——
//      每张卡自成一体，跨卡扫视没有共同锚点。
//
//  病根不是"泳道"或"卡片"，是**两个维度同时要**。⇒ 这次只留状态这一个维度:
//  一行五列，队伍维度整个撤掉（名单里按队伍分组还给）。格子尺寸与人数无关。
//
//  ## 三条通道，各管一件事
//
//    · **列位置** → 状态。不再靠底色、不再靠明暗（那两个通道已经让出去了）。
//    · **emoji** → 人。真实产品里助理全叫「助理 X」，首字恒是"助"，所以人头像从
//      2026-11-27 起就是内置 emoji 而不是名字首字（见 `TeamAvatar`）。
//    · **描边色** → 队伍（`CodexTheme.teamTints`）。**不给每个人一个颜色** ——
//      色板只有 6 个，15 个人必然重复，重复了就是"两个人长得一样"，比没颜色更糟。
//
//  ## 为什么这层能独立编译
//
//  它只吃 `TeamLanePerson`（一个纯值），不碰 `ScheduledTask`、不碰 `ChatStore`、
//  不查库、不读时钟（`now` 由调用方给）。于是 `scripts/diag/team_lane_probe.py` 能把
//  **这一份真源码**连同真主题渲成图，而不是照着它手画一张 HTML 冒充效果图。
//  与 `TeamBoardText` 那条「视图层没有门 ⇒ 把能断言的抽出来」同一族的纪律。
//

import SwiftUI

// MARK: - 展示值

/// 一个人的**展示态** —— 从 `ScheduledTask` + `TeamState` 映射过来的纯值。
struct TeamLanePerson: Identifiable, Equatable {
    let id: UUID
    let name: String
    /// 内置 emoji（`TeamAvatar`）。
    let glyph: String
    /// 队伍色；`nil` = 未归属（画中性描边）。
    let tint: Color?
    /// 是不是**队伍队长**（`TeamRowText.isTeamLead` 的同一个判据）。
    ///
    /// 为什么这一页需要它: 分组头写的就是队长名，可队长那一行按状态排序后可能落在组中间 ——
    /// 不在第一行、也不和自己组的组头挨着，"谁是队长"就只剩"名字和组头一样"这条暗线索。
    let isLead: Bool
    /// 「管理」/「执行」—— 单独一列（2026-12-03 表格版的列，现在落在名单行上）。
    ///
    /// 为什么不复用 `isLead`: 竖条只画在队长那一行，而"这一队里有几个人是管事的"要横着扫
    /// 才看得出来；一列灰字写明白，比让人去数竖条快。`isLead` 仍然保留 —— 竖条是**位置**
    /// 语言（与定时任务列表页同一套），角色列是**文字**语言，两者回答的不是同一个问题。
    let roleText: String
    let stage: TeamStage
    /// 「12 分钟」。`nil` = 这一档没有"持续多久"（停用 / 已排上 / 一天内的空闲）。
    let ageText: String?
    /// **此刻在干什么** —— 这一轮正在处理的事。空串 = 没在干（空闲 / 停用 / 还没起跑）。
    ///
    /// 它与 `duty` 是两件事: 职责是**他被配成干什么**（稳定，改配置才变），
    /// 这里是**他此刻在处理哪一件**（每轮在变）。名单里两句都要，前者当背景、后者当主角。
    let doing: String
    /// **职责** —— 这个人被配成干什么（`ScheduledTask.description`）。
    let duty: String
    let stat: TeamCardStat
    /// 等回执等过头了（`TeamBoardText.isStuck`）。
    let stuck: Bool
    /// 展开后才显示的四段；`nil` = 调用方还没取（点开时会去取）。
    var detail: TeamLaneDetail? = nil
}

/// 展开后那四段的内容 —— **只在展开时才去取**（职责说明要读交接文件、最近五次是一次 SQL）。
///
/// 这条纪律与旧版检查器一模一样（`TeamBoardView.refreshInspector` 的注释）:
/// 放进 `body` 就是"每 tick 查一次"，而 `teamStates` 每分钟都在变。视图只负责画，
/// 什么时候取、取谁的，归调用方。
struct TeamLaneDetail: Equatable {
    var dutyDetail: String = ""
    var model: String = ""
    var recent: [TeamLaneRun] = []
    /// 台账那句结论（「3 处差异已列明，合计 2 处待你决定」）。
    var ledgerHead: String = ""
    /// 台账的更新时刻（「更最新 11-28 09:42」）。
    var ledgerAt: String = ""
    /// 有没有可跳的会话（`ScheduledTask.logSessionId`）。
    ///
    /// 放在这里而不是 `TeamLanePerson` 上: 它是**展开后才画的一个按钮的可见性**，
    /// 顶层的扫视面用不到它，塞进 `Person` 只会让"扫视面只吃哪几个字段"变模糊。
    var sessionAvailable: Bool = false
}

/// 展开面板里的两个动作 —— 它们是对**这一行数据**的下一步，不是对整页的。
enum TeamLaneAction {
    case openEditor
    case openSession
}

struct TeamLaneRun: Identifiable, Equatable {
    let id: UUID
    /// 「11-30 07:12」—— 日期与时刻同一格（旧版检查器就是这么排的）。
    let at: String
    let goal: String
    /// 「已交活」/「没干成」/「已排上」/「在跑」/「作废」。
    let word: String
    /// 成功档 = 绿，失败档 = 红，其余中性。
    let tone: Tone

    enum Tone { case good, bad, plain }
}

struct TeamLaneSection: Identifiable, Equatable {
    let id: String
    let name: String
    let people: [TeamLanePerson]

    /// 「6 人 · 5 在跑」—— **只列非零的档**，与顶栏 chip 同一口径。
    /// 队伍归属是这一层的标题，所以这里不再重复队名。
    var summary: String {
        var counts: [TeamStage: Int] = [:]
        for p in people { counts[p.stage, default: 0] += 1 }
        var parts = [String(format: L("%lld 人"), people.count)]
        for stage in TeamStage.allCases {
            guard let n = counts[stage], n > 0 else { continue }
            parts.append(String(format: L("%lld %@"), n, TeamBoardText.stageTitle(stage)))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 配色

/// 五档的**唯一一份**色映射（原来住在 `TeamBoardView.stageTint`，视图层私有 ⇒
/// 这份展示层要复用它，只能搬出来。两份各写一遍的下场是"同一个状态两个颜色"）。
enum TeamLaneStyle {
    static func stageTint(_ stage: TeamStage) -> Color {
        switch stage {
        case .running:  return CodexTheme.thinking
        case .queued:   return CodexTheme.toolQueued
        case .awaiting: return CodexTheme.accent
        case .idle:     return CodexTheme.textTertiary
        case .disabled: return CodexTheme.textMuted
        }
    }
}

// MARK: - 板子

/// 内容区实宽的量尺（`content` 把 `GeometryReader` 塞进 background，往上传一个数）。
///
/// 只有一处消费者: 判断第②列放不放得下职责那半句。所以它不需要"取最大值"之外的
/// 任何语义 —— 一个板子只有一个内容区，重复上报只发生在多背景叠加时，取大即可。
private struct TeamLaneWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TeamLaneBoard: View {
    let sections: [TeamLaneSection]
    let totalPeople: Int
    let teamCount: Int
    let now: Date
    /// 展开的那一行变了（`nil` = 收起了）。调用方据此去取 / 清那一行的详情。
    ///
    /// 为什么回报"哪个 id"而不是"点了谁": 同一行点第二下是收起，`nil` 也是**有效状态**
    /// （要清掉取回来的东西，否则收起再展开另一个人时会闪一下上一份）。只回报"点了谁"
    /// 的话，调用方分不出"点开"和"收起"，只能自己再猜一遍。
    var onExpand: ((UUID?) -> Void)? = nil
    /// 展开面板里的动作（打开编辑器 / 打开会话）。调用方决定"能打开"还是"打不开"。
    var onAction: ((UUID, TeamLaneAction) -> Void)? = nil
    /// 是否包在 `ScrollView` 里。
    ///
    /// ⚠️ `ImageRenderer` 渲 `ScrollView` 会得到**一整张空白** —— 滚动容器在离屏渲染里
    ///    拿不到内容尺寸（不是"没滚动"那么简单，是内容根本没布局）。所以探针必须走
    ///    `false` 这条路。这个开关不是为了探针而设的特例: 它把"内容"与"怎么滚"分开，
    ///    顺带让这一层在任何非滚动容器（sheet、预览）里也能直接用。
    var scrollable: Bool = true
    /// 初始展开的那一行（探针出图用；真机上永远是 nil，靠点击）。
    var initiallyExpanded: UUID? = nil
    /// 内容区宽度的**外部给定值**（探针出图用，真机传 nil）。
    ///
    /// 为什么需要这个口子: `ImageRenderer` 是**单帧**渲染 —— 量宽走的是
    /// `PreferenceKey` → `@State` → 下一帧重新布局，而离屏渲染不会来第二帧。
    /// 探针直接给宽度，视图和探针随后**调同一个** `TeamBoardText.columnTwoWidth`
    /// 与同一个 `doingDutyLine` 切法，所以这条近路不会让图与真机分家。
    var overrideContentWidth: CGFloat? = nil

    @State private var expanded: UUID?
    /// 真机上量到的内容区宽度（含内容区自己的左右内边距）。
    @State private var measuredWidth: CGFloat?

    private var people: [TeamLanePerson] { sections.flatMap(\.people) }

    /// 名字那一格有多宽 —— **全页算一次**，不是每人一格。
    /// 三个选项的取舍（定值 / 每行自适应 / 按最长名字）见 `TeamBoardText.nameColumnWidth`。
    private var nameColumnWidth: CGFloat {
        TeamBoardText.nameColumnWidth(people.map(\.name))
    }

    /// 第②列能用多宽。`nil` = 还没量到（首帧）⇒ 判据一律按"放得下"处理。
    private var columnTwoWidth: CGFloat? {
        guard let w = overrideContentWidth ?? measuredWidth else { return nil }
        return TeamBoardText.columnTwoWidth(contentWidth: w, nameColumnWidth: nameColumnWidth)
    }

    init(sections: [TeamLaneSection], totalPeople: Int, teamCount: Int, now: Date,
         onExpand: ((UUID?) -> Void)? = nil,
         onAction: ((UUID, TeamLaneAction) -> Void)? = nil,
         scrollable: Bool = true,
         initiallyExpanded: UUID? = nil,
         overrideContentWidth: CGFloat? = nil) {
        self.sections = sections
        self.totalPeople = totalPeople
        self.teamCount = teamCount
        self.now = now
        self.onExpand = onExpand
        self.onAction = onAction
        self.scrollable = scrollable
        self.initiallyExpanded = initiallyExpanded
        self.overrideContentWidth = overrideContentWidth
        _expanded = State(initialValue: initiallyExpanded)
    }

    private func column(_ stage: TeamStage) -> [TeamLanePerson] {
        people.filter { $0.stage == stage }
    }

    var body: some View {
        Group {
            if scrollable {
                ScrollView { content }
            } else {
                content
            }
        }
        // 量内容宽 ⇒ 决定第②列放不放得下职责那半句。
        // 只在**真的变了**（窗口拉宽/收窄）时才写一次 state，不是每帧。
        .onPreferenceChange(TeamLaneWidthKey.self) { w in
            let next: CGFloat? = w > 0 ? w : nil
            if next != measuredWidth { measuredWidth = next }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
                .padding(.bottom, 14)
            lane
                .padding(.bottom, 18)
            Divider().overlay(CodexTheme.divider)
                .padding(.bottom, 6)
            roster
        }
        .padding(.horizontal, Tune.teamBoardHPadding)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodexTheme.bgChat)
        .background {
            // 透明的量尺。放在 `.background(CodexTheme.bgChat)` **之后** ⇒
            // 它更靠里画不着，也不会挡住底色的任何一部分（里面是 Color.clear）。
            GeometryReader { g in
                Color.clear.preference(key: TeamLaneWidthKey.self, value: g.size.width)
            }
        }
    }

    // MARK: 顶栏

    /// 顶栏 = 标题 + 右侧一句总量。
    ///
    /// ⚠️ **不再列五档 chip**（2026-12-02）：泳道的五个列头已经把「在跑 8 / 已排上 1 /
    ///    等回执 2 / 空闲 3 / 停用 2」一字不差地写了一遍，顶栏再来一遍是同一个数字说两次，
    ///    而且两次分处屏幕上下两端，读的人还得对一遍是不是同一个数。
    ///    这里只回答"这一页有多少人、多少队" —— 那两件列头不说的。
    private var headerBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(L("团队"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CodexTheme.textPrimary)
            Spacer(minLength: 0)
            Text(String(format: L("%lld 个助理 · %lld 支队伍"), totalPeople, teamCount))
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textTertiary)
        }
    }

    // MARK: 泳道（一行五列）

    private var lane: some View {
        HStack(alignment: .top, spacing: Tune.teamLaneColumnGap) {
            ForEach(TeamStage.allCases) { stage in
                laneColumn(stage)
            }
        }
    }

    private func laneColumn(_ stage: TeamStage) -> some View {
        let list = column(stage)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(TeamBoardText.stageTitle(stage))
                    .font(.system(size: 11))
                    .foregroundStyle(stage == .awaiting && !list.isEmpty
                                     ? TeamLaneStyle.stageTint(stage) : CodexTheme.textSecondary)
                Text("\(list.count)")
                    .font(CodexFonts.monoFont(10))
                    .foregroundStyle(CodexTheme.textMuted)
                Spacer(minLength: 0)
            }
            well(list, stage: stage)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 8 个固定的坑 —— **高度只跟 `Tune.teamLaneRows` 有关，跟这一列有几个人无关**。
    ///
    /// 前 `teamLaneAvatarCap` 个坑放人；第 `cap+1` 个坑（= `slots`）在**真的溢出**时放 `+N`。
    /// 7 人 ⇒ 七个坑有人、第八个空着（`+N` 不出现，因为它只回答"还有几个没画出来"）。
    private func well(_ list: [TeamLanePerson], stage: TeamStage) -> some View {
        let cap = Tune.teamLaneAvatarCap
        let overflow = max(0, list.count - cap)
        func person(_ i: Int) -> TeamLanePerson? { i < min(list.count, cap) ? list[i] : nil }
        return VStack(spacing: Tune.teamLaneGap) {
            ForEach(0..<Tune.teamLaneRows, id: \.self) { row in
                // ⚠️ 每个坑**等分列宽**、头像在坑里居中 —— 不是左对齐挤在一起。
                //    列宽随窗口变（1024 时每列 198），左对齐会让四个头像挤在左边 119pt 里、
                //    右边空着 60pt，整列读成"没排满"。等分之后空隙均匀落在头像之间。
                HStack(spacing: 0) {
                    ForEach(0..<Tune.teamLaneColumns, id: \.self) { col in
                        let i = row * Tune.teamLaneColumns + col
                        slot(person(i), overflow: overflow, index: i, cap: cap)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.horizontal, Tune.teamLanePadH)
        .padding(.vertical, Tune.teamLanePadV)
        .frame(maxWidth: .infinity, minHeight: Tune.teamLaneWellHeight, alignment: .topLeading)
        .background {
            // ⚠️ **空列不画底框**（2026-12-02 第三轮）。列头已经写着「在跑 0」，
            //    再铺一块 72pt 高的灰框是同一个事实说两遍 —— 而代价是四个空列并排时
            //    一屏 1/6 的面积是空灰（boss 截图）。
            //    `minHeight` 保留 ⇒ 五列的列头与基线照旧对齐，只是没有内容的地方不画底。
            if !list.isEmpty {
                RoundedRectangle(cornerRadius: CodexTheme.radius)
                    .fill(stage == .awaiting ? CodexTheme.teamLaneAwaitBg : CodexTheme.bgElevated)
            }
        }
    }

    @ViewBuilder
    private func slot(_ p: TeamLanePerson?, overflow: Int, index: Int, cap: Int) -> some View {
        if let p {
            avatar(p)
        } else if index == cap && overflow > 0 {
            // `+N` 占第八个坑 —— 坑位固定，所以它的出现**不会**把这一列撑高一行。
            Text("+\(overflow)")
                .font(CodexFonts.monoFont(10))
                .foregroundStyle(CodexTheme.textSecondary)
                .frame(width: Tune.teamAvatarSize, height: Tune.teamAvatarSize)
                .background { Circle().fill(CodexTheme.bgPill) }
        } else {
            Color.clear.frame(width: Tune.teamAvatarSize, height: Tune.teamAvatarSize)
        }
    }

    /// 头像 —— **中性底 + emoji + 队伍色描边**（与卡片版同一个形状，2026-11-27 boss 定）。
    ///
    /// 底不用实心队伍色: emoji 自带颜色，再垫一层彩色圆就是两层色彩打架。
    /// 队伍色仍在那一圈描边上 —— 身份颜色这个通道没丢，只是从"面"挪到了"线"。
    /// 2026-12-03: 同一个头像有**两种尺寸**了 —— 泳道井里 26（一格一人，它是主角），
    /// 名单行首 22（表格行的小锚点）。不拆成两个函数的理由: 底、描边、卡住红环、
    /// 停用降透明度这四层是完全一样的，拆开就是两处要同步改。
    private func avatar(_ p: TeamLanePerson,
                        size: CGFloat = Tune.teamAvatarSize,
                        glyphSize: CGFloat = 13) -> some View {
        Text(p.glyph)
            .font(.system(size: glyphSize))
            .frame(width: size, height: size)
            .background { Circle().fill(CodexTheme.bgPill) }
            .overlay {
                Circle().strokeBorder(p.tint ?? CodexTheme.textMuted, lineWidth: 1.5)
            }
            .overlay {
                // 卡住 = 等回执等过头。**红环套在队伍色环外面**（不是替换掉它）——
                // 替换会把"它归谁"这个信息吃掉，而这两件事一点都不冲突。
                if p.stuck {
                    Circle().strokeBorder(CodexTheme.accent, lineWidth: 1.5)
                        .padding(-2.5)
                }
            }
            .opacity(p.stage == .disabled ? 0.55 : 1)
    }

    // MARK: 名单

    private var roster: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
                sectionHeader(section)
                ForEach(section.people) { p in
                    row(p)
                }
            }
        }
    }

    private func sectionHeader(_ s: TeamLaneSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(s.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CodexTheme.textPrimary)
            Text(s.summary)
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    /// 一行 = **三块**：名称+胶囊 / 职责 / 读数（2026-12-02 boss 定）。
    ///
    /// ## 为什么是三块，而不是六列
    ///
    /// 六列版每一段都是"定宽的窄条"，能铺满但读起来碎 —— 六样东西并排，眼睛找不到边界。
    /// 三块讲的是三件事，边界就是"这里换了个话题":
    ///   · ① **这个人是谁、此刻在什么状态**（名字 + 含时长的胶囊）
    ///   · ② **他被配成干什么**（职责）
    ///   · ③ **他一共产出过多少**（token / 回合 / 交活）
    /// 三块**按比例**吃满整行，块内各自撑满 —— 空白就从"行中间的洞"变成"块里的余量"，
    /// 而那是有边界的余量，读作排版松，不读作缺一块。
    ///
    /// ⚠️ 三块的宽度是**定值**（①见下 / 弹性 / 240），不是按内容撑:
    ///    逐行参差的列边界会让整页看起来像手写的；定宽之后每一行的 ①②③ 都落在同一条线上，
    ///    那是"表格"的全部意义。钱花在"边界稳定"上，不花在"宽度贴合内容"上。
    ///
    /// ## ①块为什么不再是一个固定数（2026-12-02 第二轮）
    ///
    /// boss: 「名称和胶囊现在离的比较远，离近一点是不是可以有效缓解 1053 那种两个 …」。
    /// 量出来的账（`NSFont` 实测，不是估的）:
    ///   · 名字那一格原来 120pt，而人均 2~4 个汉字 = **25.5~51pt** ⇒ 白放 70~95pt；
    ///   · 胶囊**不能压** —— 中文最长「等回执 · 12 小时」79.7pt，而英文
    ///     「Awaiting report · 2 days」**120.9pt**，140pt 只剩 19pt 余量；
    ///   · 间隔 16 → 10: 胶囊自己左右各有约 30pt 的空气，眼睛读到的分界是胶囊边。
    /// ⇒ 名字格**按全页最长的名字算一次**（`TeamBoardText.nameColumnWidth`），
    /// 空出的一律给第②列。窗 1053 那一档第②列 217 → **279pt**。
    /// 代价明写: 名字超过约 7 个汉字会尾部截断（原来能放 9.6 个）。
    /// ⚠️ 279 仍然装不下最长那行（「正在干」14 字 + 职责 20 字 ≈ 390pt），
    ///    所以"两个省略号"不是靠这一步收窄治好的 —— 是靠 `doingLine` 的第三道门
    ///    （放不下就整段不画职责）。先收窄是把 25.6 字的额度从 19 提到 25 个字。
    private func row(_ p: TeamLanePerson) -> some View {
        let isOpen = expanded == p.id
        return VStack(spacing: 0) {
            rowLine(p)
            if isOpen {
                expandedPanel(p)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(CodexTheme.divider).frame(height: 0.5)
        }
    }

    private func rowLine(_ p: TeamLanePerson) -> some View {
        let tint = TeamLaneStyle.stageTint(p.stage)
        let isOpen = expanded == p.id
        return HStack(spacing: Tune.teamLaneBlockGap) {
            // ① 头像 + 名称 + 胶囊 —— 块内三样撑满 `头像 + gap + 名字格 + gap + 胶囊定宽`
            //    2026-12-03: 头像从泳道井里**也搬到行首**。井里那 22 个人只有 7 个画得出来，
            //    名单是全员都在的地方 —— 想通过 emoji 认人，就在名单上认。
            HStack(spacing: Tune.teamLaneNameGap) {
                avatar(p, size: Tune.teamRowAvatarSize, glyphSize: 12)
                Text(p.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(p.stage == .disabled ? CodexTheme.textTertiary : CodexTheme.textPrimary)
                    .lineLimit(1)
                    .frame(width: nameColumnWidth, alignment: .leading)
                stagePill(p, tint: tint)
            }
            .frame(width: Tune.teamRowAvatarSize + Tune.teamLaneNameGap
                        + nameColumnWidth + Tune.teamLaneNameGap + Tune.teamLanePillWidth,
                   alignment: .leading)

            // ② 此刻在干什么（主角）+ 职责（背景）—— 一句之内两级字重，两段各有字数上限。
            //    宽度不够时职责**整段不画**（见 `doingLine`）。
            doingLine(p)
                .frame(maxWidth: .infinity, alignment: .leading)

            // ③ 角色 —— 定宽一列。宽度取「管理」「执行」两个汉字 + 余量；
            //    定宽的理由与胶囊、读数同一套: 逐行参差的列边界会让整页看起来像手写的。
            Text(p.roleText)
                .font(.system(size: 11.5))
                .foregroundStyle(p.isLead ? CodexTheme.textSecondary : CodexTheme.textTertiary)
                .lineLimit(1)
                .frame(width: Tune.teamRowRoleWidth, alignment: .leading)

            // ④ 读数 —— 压到 240 并靠右，三格之间只留 14
            readout(p)
                .frame(width: Tune.teamLaneReadoutWidth, alignment: .trailing)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, Tune.teamLaneRowPadH)
        .overlay(alignment: .leading) {
            // 队长竖条 —— 与定时任务列表页同一个语言（`Tune.teamIdentityBarWidth`）。
            // 用中性灰而不是队伍色: 队伍已经由"在哪一组"回答，竖条只回答"这一行是队长"。
            if p.isLead {
                Rectangle()
                    .fill(CodexTheme.textMuted.opacity(0.55))
                    .frame(width: Tune.teamIdentityBarWidth)
                    .padding(.vertical, 3)
            }
        }
        // ⚠️ 手势只挂在这一行上，**不挂包着面板的 VStack** —— 挂在外层的话，
        //    点面板内部（选一段职责说明、点空白处）也会把面板收起来。
        //    面板里那两个按钮更糟: 按钮的动作和收起的动作会一起发生。
        .contentShape(Rectangle())
        .onTapGesture {
            // 点同一行 = 收起。必须能关: 展开是这一页唯一"点一下换个样子"的地方，
            // 没有手势能把它关掉的话，用户只能去点别人 —— 而那会连带选中别人。
            let next: UUID? = isOpen ? nil : p.id
            expanded = next
            onExpand?(next)
        }
    }

    /// 「**改登录页的空态文案**  ·  登录与注册流程的空态、错误态文案」。
    ///
    /// 两件事挤一行，靠**字重**分开而不是靠列: 正在干的事用正文色（它每轮都在变，
    /// 是"此刻谁在动"的答案），职责用最淡的一档（它是背景，读一遍就够，不必每轮重读）。
    ///
    /// ⚠️ 没有"正在"那半句时（空闲 / 停用 / 还没起跑）**不画那个占位破折号** ——
    ///    直接给职责。留一个 `—` 在前面会让"他没在干"读成"这一格缺数据"。
    ///
    /// ⚠️ **恒一行**（`lineLimit(1)`）—— 判据是**高度**，与切法不重叠:
    ///    折行会让同一个列表里出现一行高一行矮（实测 1053 档：整页从 970pt 涨到 1085pt，
    ///    米粒一行、小满两行），而"逐行对齐"是这一页的立身之本。切法负责"这行有多满"，
    ///    `lineLimit(1)` 负责"这行多高"，两者互不代替。
    private func doingLine(_ p: TeamLanePerson) -> some View {
        // 切法住在 `TeamBoardText.doingDutyLine`（**按宽度**，不按字数）—— 视图这边只上色。
        //
        // ⚠️ 2026-12-02 第三轮: 原来是"两段各按字数截 + 第三道门判职责露不露"。
        //    字数上限与可用宽度无关，于是 487pt 的列里只放 20 个汉字（255pt），
        //    右边空着 232pt —— boss 截图里那块红框就是它（裁了字却没让出空间）。
        //    现在按**量出来的**宽度分，同一列能放约 42 个字，空白自己就没了。
        //    三道门合并成一个纯函数，保证**一行里最多一个省略号**。
        let parts = TeamBoardText.doingDutyLine(doing: p.doing,
                                                duty: p.duty.isEmpty ? "—" : p.duty,
                                                in: columnTwoWidth)
        // 职责压到 `teamLaneDuty`（比 textMuted 再淡半档）: 深色下 primary 与 tertiary 只差
        // 3A3A41 的亮度，两段挤在一行里几乎分不出谁是主角（2026-12-02 出图看出来的）。
        let doingPart = Text(parts.doing).foregroundStyle(CodexTheme.textPrimary)
        let dutyPart = Text(parts.duty).foregroundStyle(CodexTheme.teamLaneDuty)
        let dotPart = Text(Tune.teamLaneDotSeparator).foregroundStyle(CodexTheme.textMuted)
        // 空串而不是"没画" —— 空闲那一行也要**从同一个 x 开始**排职责，
        // 拿掉这半句会让职责左移 40pt，16 行里 5 行缩进不同，比不画还乱。
        // （那是"职责还在只是位置不同"的情形；职责整段不画时这条不适用，整列只剩「正在干」。）
        let line: Text = parts.duty.isEmpty
            ? doingPart                                   // 分隔符也不留，孤零零一个「·」更怪
            : (parts.doing.isEmpty ? dutyPart : doingPart + dotPart + dutyPart)
        return line
            .font(.system(size: Tune.teamLaneBodySize))
            .lineLimit(1)
    }

    /// 状态胶囊 —— **时长住在里面**（2026-12-02 boss: 「把运行时间放在胶囊里面」）。
    ///
    /// 定宽 140 而不是跟着内容撑: 胶囊是这一页唯一逐行对齐的东西（扫视靠它），
    /// 宽度一变，整列的左边线就成了锯齿。`在跑 · 12 分钟` 是最长的那一种，140 让它左右各留出 25 的呼吸（原 104 是贴边的）。
    private func stagePill(_ p: TeamLanePerson, tint: Color) -> some View {
        let title = TeamBoardText.stageTitle(p.stage)
        return Text(p.ageText.map { "\(title) · \($0)" } ?? title)
            .font(.system(size: 10.5))
            .foregroundStyle(tint)
            .lineLimit(1)
            .frame(width: Tune.teamLanePillWidth, height: 18)
            .background {
                // 中性底 + 彩字（与顶栏 chip 同一款）。半透明的状态色叠在深色底上会变成
                // 一团暗棕，字和底一起沉下去 —— 2026-12-02 出图当场看出来的。
                // 停用档给**半档**底而不是不要底: 完全透明时那一格在行里是个空槽，
                // 读成"这一列没画"而不是"这个人停用了"（2026-12-02 出图看出来的）。
                Capsule().fill(CodexTheme.bgPill.opacity(p.stage == .disabled ? 0.45 : 1))
            }
    }

    /// 三个累计读数 —— **紧凑挨着**（2026-12-02 boss: 「哪怕挨着也不要紧」）。
    ///
    /// 从"336 三等分"退回"240 内 spacing 14": 三等分时三格相距 110，读它们要横着扫三次；
    /// 而这一页的注意力应该给第②列的"正在干什么"，读数只是佐证。整块右对齐收口，
    /// 行尾仍然是齐的，只是三个数自己靠在一起。
    ///
    /// ⚠️ 2026-12-03 试过"数字在上、单位在下"的两行排法（表格版），boss 否了:
    ///    「token/回合/交活，那里可以维持原样，不需要上下排列」。别再加回来。
    private func readout(_ p: TeamLanePerson) -> some View {
        let quiet = p.stat.tokens == 0 && p.stat.turns == 0 && p.stat.doneDelegations == 0
        let num = quiet ? CodexTheme.textMuted : CodexTheme.textPrimary
        let label = CodexTheme.textTertiary
        return HStack(spacing: 14) {
            // 三格**各自定宽**（不是自然宽 + 整块右对齐）。自然宽时
            // `41.2k token / 128 回合` 与 `— token / — 回合` 的格子左边缘每行都不一样 ——
            // 那正是当初给胶囊定宽 140 治的"锯齿列"，读数块没道理再犯一次。
            statCell(p.stat.tokenLabel, L("token"), num: num, label: label)
                .frame(width: Tune.teamLaneStatTokenW, alignment: .trailing)
            statCell(p.stat.turnsLabel, L("回合"), num: num, label: label)
                .frame(width: Tune.teamLaneStatTurnsW, alignment: .trailing)
            statCell(p.stat.doneLabel, L("交活"), num: num, label: label, labelFirst: true)
                .frame(width: Tune.teamLaneStatDoneW, alignment: .trailing)
        }
    }

    /// `labelFirst` —— 「交活 9」而不是「9 交活」。
    ///
    /// 为什么单独开一个口子: 前两格的单位是**量词**（token / 回合），中文里跟在数字后面；
    /// 第三格的「交活」是**动词**，只能在前。硬凑成"9 交活"会读成"9 次交活"的残缺版。
    private func statCell(_ value: String, _ unit: String, num: Color, label: Color,
                          labelFirst: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if labelFirst {
                Text(unit).font(.system(size: 10)).foregroundStyle(label)
                Text(value).font(CodexFonts.monoFont(10.5)).foregroundStyle(num)
            } else {
                Text(value).font(CodexFonts.monoFont(10.5)).foregroundStyle(num)
                Text(unit).font(.system(size: 10)).foregroundStyle(label)
            }
        }
        .lineLimit(1)
    }

    // MARK: 展开面板

    /// 点开一行后在**它自己下面**插的一段。旧版是屏幕底部一条 200pt 定高横栏。
    ///
    /// ## 为什么从底部横栏搬到行内（2026-12-02）
    ///
    /// 定高横栏有两个老毛病，都在旧注释里记过:
    ///   · 选中行与内容分处屏幕上下两端，中间隔着整页名单 ⇒ 读的时候眼睛要来回跳，
    ///     "我看的是哪个人"只能靠记；
    ///   · 200pt 是**硬顶**，四格里任何一格超长就被底边切掉（旧注释：「最后一行模型
    ///     正好被底边切掉一半，看上去就是这里坏了」）。
    /// 行内展开把"这是谁的读数"和"人在哪"绑在一起，高度随内容走，那个硬顶就没有了。
    ///
    /// ## 四段照旧，按语义切而不是按平均
    ///
    /// ① 职责说明（+ 模型，它是"被配成什么样"的一部分）② 最近五次执行 ③ 台账 ④ 动作。
    /// 前三段等分吃满，动作固定 260 靠右 —— 与前一条「三块定宽」同一个理由:
    /// 动作是按钮，宽度跟着文案撑，左侧三段才有稳定的切分线。
    ///
    /// ⚠️ `detail == nil` 时**不画空段**，而是四段都换成那三个点的占位:
    ///    真机上点开那一瞬数据还没回来（要读交接文件 + 一次 SQL），画成"没被派过活"
    ///    是在说假话 —— 那是"查完了，确实是空的"才该说的话。
    private func expandedPanel(_ p: TeamLanePerson) -> some View {
        HStack(alignment: .top, spacing: 16) {
            dutyCol(p).frame(maxWidth: .infinity, alignment: .leading)
            Divider().overlay(CodexTheme.divider)
            recentCol(p).frame(maxWidth: .infinity, alignment: .leading)
            Divider().overlay(CodexTheme.divider)
            VStack(alignment: .leading, spacing: 10) {
                ledgerCol(p)
                actionRow(p)
                Spacer(minLength: 0)
            }
            .frame(width: 260, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            // 比正文面亮半档 —— 它是"从这一行里长出来的一块"，不是又一行。
            RoundedRectangle(cornerRadius: CodexTheme.radius)
                .fill(CodexTheme.bgElevated)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
    }

    /// 第 ① 格 —— 职责说明 + 模型。
    private func dutyCol(_ p: TeamLanePerson) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            panelBlock(L("职责说明"), p.detail?.dutyDetail, placeholder: L("还没写说明"))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L("模型"))
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.textMuted)
                Text(p.detail?.model ?? "…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    /// 第 ② 格 —— 最近五次执行。**按 `created_at` 降序**，还没落定的那一单也在里面。
    private func recentCol(_ p: TeamLanePerson) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("最近五次执行"))
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.textMuted)
            if let runs = p.detail?.recent {
                if runs.isEmpty {
                    Text(L("还没被派过活"))
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.textMuted)
                } else {
                    ForEach(runs) { r in
                        HStack(spacing: 6) {
                            Text(r.at)
                                .font(CodexFonts.monoFont(9.5))
                                .foregroundStyle(CodexTheme.textMuted)
                            Text(r.goal)
                                .font(.system(size: 10.5))
                                .foregroundStyle(CodexTheme.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(r.word)
                                .font(.system(size: 9.5))
                                .foregroundStyle(runTint(r.tone))
                                .lineLimit(1)
                        }
                    }
                }
            } else {
                dotLine
            }
        }
    }

    /// 第 ③ 格 —— 台账结论 + 更新时间。
    private func ledgerCol(_ p: TeamLanePerson) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("台账 · 完成状态"))
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.textMuted)
            if let d = p.detail {
                Text(d.ledgerHead.isEmpty ? L("还没有账本") : d.ledgerHead)
                    .font(.system(size: 11))
                    .foregroundStyle(d.ledgerHead.isEmpty ? CodexTheme.textMuted : CodexTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !d.ledgerAt.isEmpty {
                    Text(d.ledgerAt)
                        .font(CodexFonts.monoFont(9.5))
                        .foregroundStyle(CodexTheme.textMuted)
                }
            } else {
                dotLine
            }
        }
    }

    /// 第 ④ 格 —— 两个动作。「打开会话」只在真有会话时出现（否则点了是空动作）。
    private func actionRow(_ p: TeamLanePerson) -> some View {
        HStack(spacing: 8) {
            panelButton(L("打开编辑器")) { onAction?(p.id, .openEditor) }
            if p.detail?.sessionAvailable == true {
                panelButton(L("打开会话")) { onAction?(p.id, .openSession) }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 面板小件

    private var dotLine: some View {
        Text("…")
            .font(.system(size: 11))
            .foregroundStyle(CodexTheme.textMuted)
    }

    /// `nil` = 还没取回来（画三点），空串 = 取回来了但没写（画 `placeholder`）。
    ///
    /// ⚠️ 这两种情况**必须分开**: 前者是"不确定"，后者是"确定是空的"。
    ///    旧版把两者画成一样，结果刚点开那一瞬的"还没读出来"被读成"这个人没写职责说明"。
    private func panelBlock(_ title: String, _ body: String?, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.textMuted)
            if let body {
                Text(body.isEmpty ? placeholder : body)
                    .font(.system(size: 11.5))
                    .foregroundStyle(body.isEmpty ? CodexTheme.textMuted : CodexTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                dotLine
            }
        }
    }

    private func runTint(_ tone: TeamLaneRun.Tone) -> Color {
        switch tone {
        case .good:  return CodexTheme.toolDone
        case .bad:   return CodexTheme.toolError
        case .plain: return CodexTheme.textTertiary
        }
    }

    private func panelButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: CodexTheme.radiusSm)
                        .fill(CodexTheme.bgPill)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
