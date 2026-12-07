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
//  ## 2026-12-04：整页改三段式（boss 定的）
//
//    · **泳道**（最上，一行）—— 五档各几个人；前三个档还画得出是谁（最多 4 个，不画 +N）。
//    · **事件轴**（中间）—— 已收尾的 10 单：谁、干了什么、成没成、没成为什么。
//    · **名册**（最下）—— 按队伍折叠，**默认收起**；需要人管的组自己露出来（只露那几行）。
//
//  三段的顺序不是排版偏好，是**一个问题从粗到细**的顺序:
//  "现在有没有事"（泳道）→ "最近发生了什么"（事件轴）→ "具体是谁、在干什么"（名册）。
//  三者共用同一批数据，任何一段单独看都不完整 —— 删掉任何一段都会让另外两段失去上下文
//  （2026-12-04 前那一版删过泳道，boss 连问两次"泳道呢"）。
//
//  ⚠️ 三段的高度是**一笔总账**，改任何一段都要重算（账在 `TeamActivity.limit` 的注释里）:
//     泳道压成一行省下的 31pt，正是活动流能站下的那 31pt。
//
//  ## 为什么这层能独立编译
//
//  它只吃 `TeamLanePerson` / `TeamActivity`（两个纯值），不碰 `ScheduledTask`、不碰 `ChatStore`、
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
    ///
    /// `卡住` 不是第六档，是 `等回执` 里**等过头**的那几个（`stuck`）。单独追加它的理由:
    /// 2026-12-04 删掉了顶栏那行「… 卡住 0」的汇总（它把四个不同的数挤成一句，读的人
    /// 还得逐个对回哪一档），而"卡住"这个概念**不能跟着一起消失** —— 它是这一页里
    /// 唯一"已经在等人、而且等太久了"的信号。所以它落在这里: 紧跟「2 等回执」之后，
    /// 变成「2 等回执 · 卡住 1」，读作**子集**而不是第六档。
    ///
    /// ⚠️ 措辞是「卡住 N」不是「N 卡住」: 前五档是"N 个哪一档"，卡住是**等回执的子集**，
    ///    语序跟着 `AssistantLedger` / 展开面板的台账走（两处都是「卡住 N」）。
    ///    写成「1 卡住」会被读成第六档 —— 那正好是这里要躲的误读。
    var summary: String {
        var counts: [TeamStage: Int] = [:]
        for p in people { counts[p.stage, default: 0] += 1 }
        var parts = [String(format: L("%lld 人"), people.count)]
        for stage in TeamStage.allCases {
            guard let n = counts[stage], n > 0 else { continue }
            parts.append(String(format: L("%lld %@"), n, TeamBoardText.stageTitle(stage)))
        }
        let stuck = people.filter(\.stuck).count
        if stuck > 0 { parts.append(String(format: L("卡住 %lld"), stuck)) }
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

    /// 这一档在泳道里**画不画头像**（2026-12-04 boss 定: 只有**停用**不画）。
    ///
    /// ## 空闲为什么画（10:01 → 10:23 两次改口，最后的结论在这里）
    ///
    /// 我先按「空闲与停用只留数字」写过一版，boss 当天改主意:
    /// 「如果空闲状态，一个头像都没有会很奇怪，泳道那里，空闲也显示头像吧，就停用显示数字」。
    /// 他说的"奇怪"是对的，而原因不在这一格、在**整行**:
    ///   · 空闲是**一个真实的人的常态**（干完一件、等下一件），它前面两组的头像在，
    ///     到这里突然空一块，眼睛读成"这一组没加载出来"；
    ///   · 停用不同 —— 那些人是**刻意不派活**的，一串灰头像只能读出"还有几个灰的"，
    ///     而"有几个"数字已经说了。这是唯一"头像是噪音"的一档。
    ///
    /// ⚠️ 这是**产品判断**，但不住在视图里 —— 探针要照它报"每组画几个"，
    ///    留在 `TeamLaneBoard` 私有方法里的话探针只能自己再写一遍（那就是两份）。
    static func drawsAvatars(_ stage: TeamStage) -> Bool {
        switch stage {
        case .running, .queued, .awaiting, .idle: return true
        case .disabled:                          return false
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
    /// 中间那一段（事件轴）的全部内容 —— **已收尾**的派活，倒序。空数组 = 一条都没有。
    ///
    /// 为什么是传进来而不是这里查: 与 `sections` 同一条纪律 —— 视图不读库。它由
    /// `SchedulerService.refreshTeamActivities()` 攒好，随 `teamStates` 一起刷。
    let activities: [TeamActivity]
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
    /// 初始**手动展开**的组 id 集合。`nil` = 从 `UserDefaults` 读（真机）；
    /// 探针给一个空集 ⇒ 出的是"默认折叠 + 需要人管的自己露出来"那一版，即用户真正看到的样子。
    ///
    /// ⚠️ 探针**必须**显式给: 不给就会读到这台机器上调试时的残留值，两张图对照起来
    ///    会莫名其妙地不一样（而且换台机器跑同一份探针得到不同图）。
    var overrideOpenSections: Set<String>? = nil
    /// 内容区宽度的**外部给定值**（探针出图用，真机传 nil）。
    ///
    /// 为什么需要这个口子: `ImageRenderer` 是**单帧**渲染 —— 量宽走的是
    /// `PreferenceKey` → `@State` → 下一帧重新布局，而离屏渲染不会来第二帧。
    /// 探针直接给宽度，视图和探针随后**调同一个** `TeamBoardText.columnTwoWidth`
    /// 与同一个 `doingDutyLine` 切法，所以这条近路不会让图与真机分家。
    var overrideContentWidth: CGFloat? = nil

    /// 系统的"减弱动态效果"。事件轴的新行动效据此关掉 —— 与 `RailParticles` 同一个口径。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expanded: UUID?
    /// **手动展开**的那几组（`TeamFoldStore` 持久化）。不在这里 = 折叠 —— 但折叠不等于不露:
    /// 组里有人需要管时，那几行照样露出来（`visiblePeople(_:)`）。
    @State private var openSections: Set<String>
    /// 真机上量到的内容区宽度（含内容区自己的左右内边距）。
    @State private var measuredWidth: CGFloat?

    private var people: [TeamLanePerson] { sections.flatMap(\.people) }

    /// id → 人。**活动流的头像与颜色从这里借** —— 同一个人的 emoji / 队伍色只允许有一个来源。
    ///
    /// 为什么不在 `SchedulerService` 里另算一份: `TeamAvatar.assign` 是**分组内**分配的
    /// （两支队各有一只猫并不冲突），服务层手上只有一张平表 ⇒ 算出来的 emoji 与名册对不上，
    /// 同一个人在事件轴上和名册里会长得不一样。而那正是这一页最不能出的错。
    private var personMap: [UUID: TeamLanePerson] {
        Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// 名字那一格有多宽 —— **全页算一次**，不是每人一格。
    /// 三个选项的取舍（定值 / 每行自适应 / 按最长名字）见 `TeamBoardText.nameColumnWidth`。
    ///
    /// 2026-12-04: 活动流的助理名列**共用这一格**。两处同一个数才没有"上面名字对齐、
    /// 下面名字跳一格"的分家 —— 它们本来就是同一批人的名字，没有理由是两套宽度。
    private var nameColumnWidth: CGFloat {
        TeamBoardText.nameColumnWidth(people.map(\.name) + activities.map(\.who))
    }

    /// 第②列能用多宽。`nil` = 还没量到（首帧）⇒ 判据一律按"放得下"处理。
    private var columnTwoWidth: CGFloat? {
        guard let w = overrideContentWidth ?? measuredWidth else { return nil }
        return TeamBoardText.columnTwoWidth(contentWidth: w, nameColumnWidth: nameColumnWidth)
    }

    init(sections: [TeamLaneSection],
         activities: [TeamActivity] = [],
         totalPeople: Int, teamCount: Int, now: Date,
         onExpand: ((UUID?) -> Void)? = nil,
         onAction: ((UUID, TeamLaneAction) -> Void)? = nil,
         scrollable: Bool = true,
         initiallyExpanded: UUID? = nil,
         overrideOpenSections: Set<String>? = nil,
         overrideContentWidth: CGFloat? = nil) {
        self.sections = sections
        self.activities = activities
        self.totalPeople = totalPeople
        self.teamCount = teamCount
        self.now = now
        self.onExpand = onExpand
        self.onAction = onAction
        self.scrollable = scrollable
        self.initiallyExpanded = initiallyExpanded
        self.overrideOpenSections = overrideOpenSections
        self.overrideContentWidth = overrideContentWidth
        _expanded = State(initialValue: initiallyExpanded)
        _openSections = State(initialValue: overrideOpenSections ?? TeamFoldStore.load())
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
                .padding(.bottom, Tune.teamSectionGap)
            lane
                .padding(.bottom, Tune.teamSectionGap)
            eventAxis
                .padding(.bottom, Tune.teamSectionGap)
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

    // MARK: 泳道（一行自然流）

    /// 一行自然流：`在跑 8 (头像×4)　已排上 1 (头像)　等回执 2 (头像×2)　空闲 3　停用 2`。
    ///
    /// 2026-12-04 boss 的参考图 + 「泳道效果，和我发的图完全不一样」⇒ 从**五列等分**改成
    /// **一组挨一组往右排**。等分的病在：每组被拉到一样宽（各 1/5），组里只有一两个人时
    /// 右边那一大片是硬凑出来的空，还各配一块圆角底板 —— 图上就是"五个框，两个框里有东西"。
    ///
    /// ⚠️ 不换行。上限由 `Tune.teamLaneAvatarCap`（4）+ 只有前三档画头像一起保证:
    ///    最坏情况 = 4+1+2 = 7 个头像 + 5 个标签 ≈ 450pt，最窄窗口（内容 797 − 左右各 16）
    ///    也放得下。所以这里**不需要** flow layout，一个 HStack 就够 —— 别为了"以后人多了"
    ///    先写一套换行逻辑（那套逻辑没人会去验，出问题时也最难看出来）。
    ///
    /// ⚠️ **紧凑左排，不要把组摊开到整行**。我先试过 `Spacer(minLength:)` 做 space-between
    /// （理由是"参考图上五组摊满整行"），boss 当场否掉: 「要紧凑排列，你看你的在跑头像后面
    /// 和已排上之间的空隙，太大了」。差距确实离谱 —— 1024 的内容宽下每个缝被拉到 ~170pt，
    /// 而组内标签与头像之间只有 12pt ⇒ 眼睛读到的不是"五个组"，是"五颗漂浮的星"。
    /// 现在就是固定 `teamLaneGroupGap`，右边该空就空着。
    private var lane: some View {
        HStack(spacing: Tune.teamLaneGroupGap) {
            ForEach(TeamStage.allCases) { stage in
                laneGroup(stage)
            }
        }
    }

    /// 一个状态组：`标签 计数` + 头像串，**同一行**。
    private func laneGroup(_ stage: TeamStage) -> some View {
        let list = column(stage)
        // 判据在 `TeamLaneStyle.drawsAvatars`（探针要照它报数，不能只住在这里）。
        let shown = TeamLaneStyle.drawsAvatars(stage) ? Array(list.prefix(Tune.teamLaneAvatarCap)) : []
        // 画不下的**补一个 `+N`**（2026-12-04 boss 看到「空闲 6」只画 4 个之后要的:
        // 「空闲6个，只显示了4个头像，没有一个+2的显示」）。
        // ⚠️ 这条**推翻了当天早些时候**的「不做 +N」—— 那次我的理由是"标签后面那个数字
        //    已经说了总数"。boss 的反例说明那说不通: 数字说的是**这一档有几个人**，
        //    而 `+2` 说的是"这里还藏了两个" —— 一个是口径，一个是**排版事实**，
        //    少了它就变成"显示了 4 个，却写着 6"。
        let hidden = max(0, list.count - shown.count)
        return HStack(spacing: Tune.teamLaneLabelGap) {
            HStack(spacing: 4) {
                Text(TeamBoardText.stageTitle(stage))
                    .font(.system(size: 11))
                    // 「等回执」是唯一会变色的那一个 —— 它代表"有人在等我"，这一页要
                    // 一眼撞见的就是它。数字仍然中性，染色的只有词。
                    .foregroundStyle(stage == .awaiting && !list.isEmpty
                                     ? TeamLaneStyle.stageTint(stage) : CodexTheme.textSecondary)
                Text("\(list.count)")
                    .font(CodexFonts.monoFont(10))
                    .foregroundStyle(CodexTheme.textMuted)
            }
            if !shown.isEmpty {
                HStack(spacing: Tune.teamLaneAvatarGap) {
                    ForEach(shown) { p in avatar(p) }
                    if hidden > 0 { overflowChip(hidden) }
                }
            }
        }
        .fixedSize()
    }

    /// 「+2」—— 画不下的那几个人。**尺寸与头像一样、位置就是头像位**，
    /// 所以它是"第 5 个头像"而不是另一样东西。
    ///
    /// 用描边圈而不是实心: 实心圆会被读成"又一个人的脸"，描边圈一眼是"占位"。
    private func overflowChip(_ n: Int) -> some View {
        Text("+\(n)")
            .font(CodexFonts.monoFont(9.5))
            .foregroundStyle(CodexTheme.textMuted)
            .frame(width: Tune.teamAvatarSize, height: Tune.teamAvatarSize)
            .overlay { Circle().strokeBorder(CodexTheme.guide, lineWidth: 1) }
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

    // MARK: 事件轴（活动流 · 2026-12-04）

    /// 中间那一段 —— **已收尾**的最近 N 单，倒序。
    ///
    /// ## 为什么是"已收尾"而不是"全部"
    ///
    /// 这一段回答的是"**发生过**什么"。一张还在 `queued` / `running` 的单子**还没有结果**，
    /// 放进流里只会让同一条反复刷新、把最近 10 条挤满还不知道结局的事；而"正在跑"另有
    /// 地方回答（泳道的「在跑」、名册的胶囊、以及每一行的"此刻在干什么"）。
    ///
    /// ## 为什么每行**不可点**
    ///
    /// boss 定：「活动流的每一行不做可点的功能，纯展示」。理由站得住:
    /// 点开要回答"然后呢" —— 而这一段里能点的东西（会话、那一单的详情）都已经有入口了
    /// （名册里那一行展开、`打开会话`）。多一个半成品入口只会让人多点两下才到。
    ///
    /// ## 一行的骨架（2026-12-04 第二版，按 boss 的参考图）
    ///
    /// ```
    /// 10:30  (头像) 小满  ▎ 跑 0.4.2 全量冒烟                    (✓ 已交活)
    ///        验收 2 项 · 达成 2
    /// ```
    /// 时刻 → 头像 → 名字 → **彩色小竖条** → 标题 → 右侧描边胶囊，标题下面一行副标题。
    /// 第一版做成表格（四列 + 分隔线）被 boss 当场否了 —— 差别不在配色，在于
    /// 表格版**一个可认的锚点都没有**（头像能认人、竖条是行的起笔、胶囊把结果框起来）。
    ///
    /// ## 一条都没有的时候（2026-12-04 boss: 「事件轴如果没有事件的情况下，如何展示」）
    ///
    /// **整段照画，只把行换成一句空态**。两个理由:
    ///   · 这一段在页面上是**固定的一格**。没有事件时整段消失，下面那半页会往上跳 ——
    ///     而"这一段消失了"和"这一段是空的"是两件事，图上分不出来。
    ///   · "空"本身就是信息: 有人却在跑、却一条已收尾的都没有 ⇒ 刚起来、或刚派出去。
    ///     空态那句话把这件事说清，比让版面塌掉有用。
    ///
    /// 空态**不画轴、不画「最近 N 条」** —— 轴上没有节点时那根线是根无主的棍，
    /// 而"最近 0 条"是把"没有"再说一遍。
    private var eventAxis: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L("事件轴"))
                    .font(.system(size: Tune.teamActivityHeaderSize, weight: .medium))
                    .foregroundStyle(CodexTheme.textSecondary)
                Spacer(minLength: 0)
                // 「最近 10 条」—— 说清这一段是**有截断**的。不写的话，
                // 一屏 10 条会被读成"最近就发生了这 10 件"。
                if !activities.isEmpty {
                    Text(String(format: L("最近 %lld 条"), activities.count))
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.textMuted)
                }
            }
            .padding(.bottom, 4)
            if activities.isEmpty {
                Text(L("还没有收尾的活 —— 派出去的活干完之后会出现在这里"))
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textMuted)
                    .padding(.vertical, Tune.teamActivityPadV)
                    // 与段头**左对齐**（不缩进）: 空态是这一段的说明文字，属于「事件轴」
                    // 这三个字；缩进到行内容的位置会被读成"这是一条事件"。
            } else {
                ForEach(activities) { a in
                    activityRow(a)
                        // 新事件从上面 8pt 落下 + 淡入，老事件被推下去。
                        // ⚠️ 用 `.offset` 而不是 `.move(edge: .top)`: 后者会让新行在落位前
                        //    **盖住上面的段头**，而那半秒正好是人在读「事件轴」三个字的时候。
                        //    移除只淡出 —— 一条因为超出上限被挤掉时，滑出去会抢走注意力。
                        .transition(.asymmetric(insertion: .offset(y: -8).combined(with: .opacity),
                                                removal: .opacity))
                }
            }
        }
        // 只在**列表本身变了**的时候动画（`value` 是 id 序列，不是刷新次数）:
        // 这一页是轮询刷新的，绑在"刷新"上会让十条事件每几秒集体抖一次。
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86),
                   value: activities.map(\.id))
    }

    private func activityRow(_ a: TeamActivity) -> some View {
        // 头像与描边色**从名册借**（同一个人的 emoji 与队伍色只有一份来源）——
        // 助理已被删时 person 为 nil，画一个中性圆点。
        let p = personMap[a.whoId]
        let subtitle = TeamActivity.subtitle(a)
        // **一条只有一行**（2026-12-04 boss: 「我的意思就是弄成一行」「因为中间大块的空白，不太好看」）。
        //
        // 曾经是两行: 标题一行、副标题缩进到头像左缘另起一行。问题是副标题通常只有十来字，
        // 第二行右边就空出**半行宽的空白**，而每一条都多占 20pt 高度 —— 空得没有道理。
        // 现在副标题作为**附注**跟在标题后面（`·` 分隔、更小更淡），读作"干了什么，结果如何"。
        return HStack(spacing: 0) {
            activityRail(tint: p?.tint, dimmed: a.kind == .cancelled)
                .padding(.trailing, Tune.teamActivityRailGap)
            HStack(spacing: Tune.teamActivityGap) {
                Text(a.at)
                    .font(CodexFonts.monoFont(Tune.teamActivityTimeSize))
                    .foregroundStyle(CodexTheme.textMuted)
                    .lineLimit(1)
                    .frame(width: Tune.teamActivityTimeWidth, alignment: .leading)
                activityAvatar(p)
                Text(p?.name ?? a.who)
                    .font(.system(size: Tune.teamActivityNameSize, weight: .medium))
                    .foregroundStyle(CodexTheme.textSecondary)
                    .lineLimit(1)
                    .frame(width: nameColumnWidth, alignment: .leading)
                // 那根小竖条 —— 这一行的**起笔**（颜色 = 队伍色，与头像描边同源）。
                RoundedRectangle(cornerRadius: Tune.teamActivityTickWidth / 2)
                    .fill(p?.tint ?? CodexTheme.textMuted)
                    .frame(width: Tune.teamActivityTickWidth, height: Tune.teamActivityTickHeight)
                    .opacity(a.kind == .cancelled ? 0.45 : 1)
                // 标题 + 附注 **同一行**。里面单独一个 HStack 是为了让这两段之间只用 5pt
                // （外层的 12pt 是"五样东西"之间的间隔，拿来当逗号太散）。
                // `.firstTextBaseline` 对齐 —— 12 与 10.5 两档字号同一行时，按基线对齐才是
                // 印刷意义上的同一行；按中心对齐会让小字"浮"起来约 0.7pt。
                HStack(alignment: .firstTextBaseline, spacing: Tune.teamActivityInlineGap) {
                    // 干了什么 —— 这一行的**主角**，所以给正文色、字号大一档。
                    Text(a.goal)
                        .font(.system(size: Tune.teamActivityGoalSize))
                        .foregroundStyle(CodexTheme.textPrimary)
                        .lineLimit(1)
                        .layoutPriority(2)
                    if !subtitle.isEmpty {
                        Text("·")
                            .font(.system(size: Tune.teamActivityNoteSize))
                            .foregroundStyle(CodexTheme.textMuted)
                        // 结果 / 原因 —— **让位的一方**（优先级 1 < 标题的 2）:
                        // 窄窗口下先截它，标题保全文。截断在尾，因为它的头部信息量最大。
                        Text(subtitle)
                            .font(.system(size: Tune.teamActivityNoteSize))
                            .foregroundStyle(CodexTheme.textTertiary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                // ⚠️ 这个 `.layoutPriority(1)` **不能省**（2026-12-04 出图当场看出来的）:
                //    标题/附注这一块与 `Spacer` 都是弹性子视图，不给优先级时 SwiftUI 把可用宽度
                //    在两者之间**按比例分** —— 于是"试跑 fact_install 一天分区"被截成
                //    「试跑 fact_inst…」，而它右边到胶囊之间空着 500pt。
                .layoutPriority(1)
                Spacer(minLength: 8)
                statusPill(a)
            }
            // 留白加在**内容**这一块上，不加在外层 —— 竖线要的是整行高度（含留白），
            // 加了留白它就在两节之间断开 16pt（见 `activityRail` 的注释）。
            .padding(.vertical, Tune.teamActivityPadV)
            .padding(.horizontal, Tune.teamLaneRowPadH)
        }
    }

    /// 时间轴那根**竖线**（2026-12-04 boss: 「时间轴的左侧时间那条，能不能加上一个类似时间轴
    /// 那种一条竖线的效果」）。
    ///
    /// ## 为什么每行画一节，还能连成一条
    ///
    /// 行与行之间 `spacing: 0`，所以只要每一节的高度是**整行**（含上下各 8 的留白），
    /// 一节挨一节就是一条连续的线。所以留白加在**内容**上、竖线留在外面 ——
    /// 反过来的话两节之间会断 16pt，图上就是十根小棍。
    ///
    /// 节点画在整行的垂直中点上，恰好等于标题行里那个 22pt 头像的中心
    /// （`teamActivityPadV` 8 + 22/2 = 19 = 38/2）。不是凑出来的: 头像比文字高，
    /// 一行的视觉中心就是头像中心。
    ///
    /// 颜色用 `CodexTheme.guide`（"引导线"，比 divider 实、比 border 软）:
    /// 这是一条把十条事件串起来的轴，不是边框；画得比边框重就会抢掉标题。
    private func activityRail(tint: Color?, dimmed: Bool) -> some View {
        Rectangle()
            .fill(CodexTheme.guide)
            .frame(width: Tune.teamActivityRailWidth)
            .overlay {
                // 节点 = **这个人的颜色**（与头像描边、标题前那根小竖条同源）。轴上十个点
                // 按队伍色交替下去，这条轴才看得出"谁在什么时候干了什么"，而不是一根灰线。
                Circle()
                    .fill(tint ?? CodexTheme.textMuted)
                    .frame(width: Tune.teamActivityRailDot, height: Tune.teamActivityRailDot)
                    .opacity(dimmed ? 0.45 : 1)
            }
            .frame(maxHeight: .infinity)
    }

    /// 活动流里的头像 —— 与名册行首**同一个形状、同一个尺寸**（22）。
    ///
    /// 复用 `avatar(_:size:glyphSize:)`: 底、队伍色描边、**卡住红环**、停用降透明度
    /// 这四层完全一样，拆开写就是两处要同步改。助理已被删时画中性圆点
    /// （不画空位 —— 空位会被读成"这一行坏了"）。
    ///
    /// ## 红环为什么**留着**（2026-12-04 boss 定的，我原本删了，被驳回）
    ///
    /// 我删的理由是："`stuck` 是**此刻**的状态，而这一行画的是**过去某一单** ——
    /// 三天前交活的行因为今天卡住了而套红环，会被读成这一单卡住了"。
    /// boss: 「为什么不带【当前卡住】，这也是一种活动啊，反正下面会弹窗」。
    ///
    /// 关键在**这个头像代表的主体是"这个人"，不是"这一单"**:
    ///   · 胶囊（右侧）= 这一单怎么了；红环（头像）= 这个人此刻在等你。
    /// 两个通道说的是两个主体，不冲突。而"他卡住了"本身就是要我管的事 ——
    /// 事件轴是我唯一会逐行扫过去的列表，把这个人此刻的状态挂在他的头像上，
    /// 比"只有名册里那一条会亮"更容易被撞见。
    /// ⚠️ 别再按"历史必须干净"的理由把它删掉: 那是**我**的洁癖，不是 boss 要的。
    @ViewBuilder
    private func activityAvatar(_ p: TeamLanePerson?) -> some View {
        if let p {
            avatar(p, size: Tune.teamRowAvatarSize, glyphSize: Tune.teamRowAvatarGlyphSize)
        } else {
            Circle()
                .fill(CodexTheme.bgPill)
                .frame(width: Tune.teamRowAvatarSize, height: Tune.teamRowAvatarSize)
                .overlay { Circle().strokeBorder(CodexTheme.textMuted, lineWidth: 1) }
        }
    }

    /// 结果胶囊 —— **描边 + 极淡同色底 + 图标 + 词**（boss 参考图的那个形状）。
    ///
    /// 为什么不做成纯文字右对齐（第一版那样）: 纯文字夹在一行字里读作"又一个词"，
    /// 框起来才读作"结论"。图标与词说的是同一件事 —— 颜色/图标/词三个通道重复，
    /// 是为了在任何一个通道失效（色弱、截图转灰）时还读得出来。
    private func statusPill(_ a: TeamActivity) -> some View {
        let tint = activityTint(a.kind)
        return HStack(spacing: 3) {
            Image(systemName: TeamActivity.icon(a.kind))
                .font(.system(size: 8, weight: .bold))
            Text(TeamActivity.word(a.kind))
                .font(.system(size: Tune.teamActivityPillFontSize))
        }
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, Tune.teamActivityPillPadH)
        .frame(height: Tune.teamActivityPillHeight)
        .background { Capsule().fill(tint.opacity(0.07)) }
        .overlay { Capsule().strokeBorder(tint.opacity(0.5), lineWidth: 1) }
    }

    /// 四态 → 色。**与 `DelegationStatus` 的色不共用一份映射**:
    /// 那里 `done` 只有一种绿，这里 `done` 要按"回执消费了没有"分绿/琥珀两档 ——
    /// 而"等回执"是这一页唯一"轮到你了"的行，它必须自己有一个颜色。
    private func activityTint(_ k: TeamActivity.Kind) -> Color {
        switch k {
        case .delivered: return CodexTheme.toolDone
        case .awaiting:  return CodexTheme.thinking
        case .failed:    return CodexTheme.toolError
        case .cancelled: return CodexTheme.toolQueued
        }
    }

    // MARK: 名单

    /// 名册 = **有可见行的节**照原样画 + 其余折成一行提示。
    ///
    /// 病在哪: `visiblePeople` 只露"需要人管"的那几行，而原来是**每节无条件画组头**
    /// ⇒ 4 个组头里 2 个下面一行都没有（"写清楚了的 6 人 · 另 6 人"底下直接接下一个组头）。
    /// 量出来组头 129pt、数据行只有 60pt —— 组头给到的空间是数据的两倍。
    ///
    /// ⇒ 划分交给 `TeamBoardText.rosterPlan`（纯函数，冒烟能断言"谁该被合并"）；
    ///    分组 + 人数写在一行提示里，点它把这些组一起展开（组头本来就是唯一的开关，
    ///    合并之后**必须**留一个能打开它们的入口，否则那几个组永远打不开了）。
    private var roster: some View {
        let plan = TeamBoardText.rosterPlan(sections: sections, open: openSections)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.rows) { section in
                sectionHeader(section)
                ForEach(visiblePeople(section)) { p in
                    row(p)
                }
            }
            if !plan.folded.isEmpty {
                foldedSummary(plan.folded)
            }
        }
    }

    /// "另外 N 组 · M 人不需要处理" —— 只占一行，替代原来 N 个空组头。
    ///
    /// 右侧那句「展开」是**动作提示**，不是状态: 这一行只出现在"什么都没画"的组上，
    /// 所以它唯一的动作就是打开。展开之后每个组各自回到"组头 + 行"的形态，
    /// 想收起来点那个组头自己的「收起」。
    private func foldedSummary(_ list: [TeamLaneSection]) -> some View {
        let people = list.reduce(0) { $0 + $1.people.count }
        return Button {
            openFolded(list)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("▸")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.textMuted)
                    .frame(width: 10, alignment: .leading)
                Text(String(format: L("另外 %lld 组 · %lld 人不需要处理"), list.count, people))
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textTertiary)
                Spacer(minLength: 0)
                Text(L("展开"))
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.textMuted)
            }
            .padding(.top, Tune.teamFoldSummaryTop)
            .padding(.bottom, Tune.teamFoldSummaryBottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 把合并提示里的那几组**一起**打开（一次落盘）。
    private func openFolded(_ list: [TeamLaneSection]) {
        openSections.formUnion(list.map(\.id))
        TeamFoldStore.save(openSections)
    }

    /// 这一组现在**画哪几行** —— 判据在 `TeamAttention.visible`（视图层没有门，所以抽出去断言）。
    ///
    /// 三种状态，优先级从高到低:
    ///   ① 用户**手动展开**过 ⇒ 全组都画（他明确说了要看这一组）；
    ///   ② 组里有人需要管（等回执 / 卡住 / 上次没干成）⇒ **只画那些人**，其余藏起来；
    ///   ③ 其余 ⇒ 一行不画，只剩组头。
    ///
    /// ⚠️ ②「只画那些人」是字面执行 boss「"需要人管就自动展开"，只露需要人管的那几行」。
    ///    曾经想过"自动展开就展全组" —— 那会让一屏里冒出十几个不需要看的人，
    ///    把"需要人管"这个信号稀释掉。
    private func visiblePeople(_ s: TeamLaneSection) -> [TeamLanePerson] {
        TeamAttention.visible(s.people, open: openSections.contains(s.id))
    }

    private func toggleSection(_ id: String) {
        if openSections.contains(id) { openSections.remove(id) } else { openSections.insert(id) }
        // 每次点都落盘。写的是"展开过的那几组"（`TeamFoldStore` 里解释了为什么不存折叠集）。
        TeamFoldStore.save(openSections)
    }

    /// 组头 —— **整行可点**（折叠开关）。右侧那半句是这一组"下面还有什么"的唯一说明
    /// （三种提示词的取舍见 `TeamAttention.foldHint`）。
    private func sectionHeader(_ s: TeamLaneSection) -> some View {
        let open = openSections.contains(s.id)
        let hidden = s.people.count - visiblePeople(s).count
        let hint = TeamAttention.foldHint(open: open, hidden: hidden)
        return Button {
            toggleSection(s.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // 用文字三角而不是 SF Symbol: `HStack` 是 `firstTextBaseline` 对齐，
                // 而 `Image` 没有文本基线（`alignmentGuide` 那套要手量，一处没对上整行就歪）。
                Text(open ? "▾" : "▸")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.textMuted)
                    .frame(width: 10, alignment: .leading)
                Text(s.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CodexTheme.textPrimary)
                Text(s.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textTertiary)
                Spacer(minLength: 0)
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.textMuted)
                }
            }
            .padding(.top, Tune.teamSectionHeaderTop)
            .padding(.bottom, Tune.teamSectionHeaderBottom)
            // 整行（含右侧空白）都要能点 —— 只让文字可点的话，右边一大片空白看着像能点却点不动。
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            // ① 头像 + **角色** + 名称 + 胶囊。
            //    2026-12-03: 头像从泳道井里**也搬到行首**。井里那 22 个人只有 7 个画得出来，
            //    名单是全员都在的地方 —— 想通过 emoji 认人，就在名单上认。
            //    2026-12-04 boss: 角色从第④块（职责与读数之间）**挪到名字前面** ——
            //    「把【管理/执行】移动到前面来」。它本来就是"这个人是什么身份"，
            //    跟名字一起读才对（"管理 研究团队"），飘在职责右边只是占一格。
            //    顺带把 34 + 16 让给了职责那一列（它一直是被截断的那个）。
            HStack(spacing: Tune.teamLaneNameGap) {
                avatar(p, size: Tune.teamRowAvatarSize, glyphSize: Tune.teamRowAvatarGlyphSize)
                Text(p.name)
                    .font(.system(size: Tune.teamLaneNameFontSize, weight: .medium))
                    .foregroundStyle(p.stage == .disabled ? CodexTheme.textTertiary : CodexTheme.textPrimary)
                    .lineLimit(1)
                    .frame(width: nameColumnWidth, alignment: .leading)
                // 角色紧跟在**名字后面、胶囊前面**（2026-12-04 boss 两次说清:
                // 「把【管理/执行】移动到前面来」→ 第一次我放到了名字**左边**，错了；
                // 「是在名字和胶囊之间」）。读起来是「研究团队 · 管理 · 空闲」——
                // 名字是谁、角色是什么身份、状态怎么了，三句连着一口气读完。
                // 定宽 34: 逐行参差的列边界会让整页看起来像手写的。
                Text(p.roleText)
                    .font(.system(size: Tune.teamRowRoleFontSize))
                    .foregroundStyle(p.isLead ? CodexTheme.textSecondary : CodexTheme.textTertiary)
                    .lineLimit(1)
                    .frame(width: Tune.teamRowRoleWidth, alignment: .leading)
                stagePill(p, tint: tint)
            }
            .frame(width: Tune.teamRowAvatarSize + Tune.teamLaneNameGap
                        + Tune.teamRowRoleWidth + Tune.teamLaneNameGap
                        + nameColumnWidth + Tune.teamLaneNameGap + Tune.teamLanePillWidth,
                   alignment: .leading)

            // ② 此刻在干什么（主角）+ 职责（背景）—— 一句之内两级字重，两段各有字数上限。
            //    宽度不够时职责**整段不画**（见 `doingLine`）。
            //
            // ⚠️ 2026-12-07: 弹性块**封顶** `teamLaneColumnTwoMax`（520）。窗口一宽，富余原来
            //    全落在这块身上 ⇒ 行读成"左边一簇 + 右边一簇，中间一大片空"。
            //    封顶之后多出来的宽度**留在行尾**（下面那层 `maxWidth: .infinity` 只负责
            //    让分隔线铺满整行，不参与内容排布）。
            //    宽度判据必须**同源**（`TeamBoardText.columnTwoWidth` 也减了这一刀）。
            doingLine(p)
                .frame(maxWidth: Tune.teamLaneColumnTwoMax, alignment: .leading)

            // ④ 读数 —— 压到 240，三格之间只留 14。封顶之后它不再贴窗口右边缘，
            //    而是紧跟第②列（"数字跟着内容走"，行尾留白）。
            readout(p)
                .frame(width: Tune.teamLaneReadoutWidth, alignment: .trailing)
        }
        // 整行仍然占满内容宽 —— 否则 `row()` 底下那条分隔线只画到内容的右边界。
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Tune.teamLaneRowPadV)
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
            .font(.system(size: Tune.teamStagePillFontSize))
            .foregroundStyle(tint)
            .lineLimit(1)
            // 底色**铺满整列宽**（140）。2026-12-04 我一度改成"贴合文字"（底色跟着字走），
            // boss 当场要还原 —— 那版每行胶囊长短不一，一列看下来边缘是锯齿；而铺满之后
            // 每行的状态占的是**同一块地**，扫视时眼睛只认位置不认字宽。
            // ⚠️ 别再用"灰条里字太少"当理由去改它 —— 那一列本来就是"状态灯位"，不是文字框。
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
                Text(unit).font(.system(size: Tune.teamStatFontSize)).foregroundStyle(label)
                Text(value).font(CodexFonts.monoFont(Tune.teamStatFontSize)).foregroundStyle(num)
            } else {
                Text(value).font(CodexFonts.monoFont(Tune.teamStatFontSize)).foregroundStyle(num)
                Text(unit).font(.system(size: Tune.teamStatFontSize)).foregroundStyle(label)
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
