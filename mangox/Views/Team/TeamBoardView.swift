//
//  TeamBoardView.swift
//  P20 P5 助理团队页 —— **接线层**（2026-12-03，第四次换主轴：**表格，一行一人**）。
//
//  设计来源: `docs/P20-functional-design.html` §03「助理团队 · 纯展示」。
//
//  ## 这一页换过四次主轴
//
//    · 2026-11-25 泳道 = **队伍 × 状态**二维。非工作态四列空着 ⇒ 四条空跑道；
//      高度 = 队伍数 × 格高 ⇒ 四支队就吃掉整屏。
//    · 2026-11-27 卡片墙 = 一维平铺。空白没了，但同屏分不清谁在什么状态 ——
//      每张卡自成一体，跨卡扫视没有共同锚点。
//    · 2026-12-02 泳道回来，但只占一行（`TeamLaneBoard`）: 上面一行五列答"谁在什么状态"，
//      下面名单答"这个人是谁、在干什么、产出多少"。
//    · 2026-12-03 **表格**（boss: 更喜欢一行一人的表格）: 泳道那排撤掉，头像搬回行首，
//      角色（管理 / 执行）单独一列，读数改成上下两行。代价是全员状态分布只剩顶栏那两个
//      需要人管的数（在跑 / 等回执），以及窄窗口下第②列的职责半句会被整段让掉。
//
//  ## 这个文件的职责被砍到只剩三件
//
//    · **映射**: `ScheduledTask` + `TeamState` → `TeamLanePerson`（纯值）
//    · **取详情**: 点开某一行时去取那四段（职责说明 / 模型 / 最近五次 / 台账）
//    · **空态**: 一个助理都没有时说什么
//  版式一行都不在这里 —— 全在 `TeamLaneBoard`。那条分界的用处是探针能编译真源码出图
//  （`scripts/diag/team_lane_probe.py`），而探针里跑的就是 App 里跑的那一份。
//
//  ⚠️ **详情只在点开那一刻取一次**，不在 `body` 里查: `readHandoff` 是一次读盘 + `parse` 六遍，
//     `recentDelegations` 是一次 SQL，而 `teamStates` 每分钟都在变。与 `ScheduledView.refreshLedger`
//     同一条纪律（「界面读快照，不在 body 里查库」）。
//
//  这一页**不可编辑**（归属与职责都在定时任务页改）—— 它不是第二个入口，
//  是同一批数据的另一种看法: 列表页答"这个助理怎么配"，这里答"谁现在在干什么"。
//

import SwiftUI

struct TeamBoardView: View {
    @ObservedObject var store: ChatStore

    /// 展开的是谁。**唯一真源在这一层**（不是 `TeamLaneBoard` 里）——
    /// 面板那四段要靠它去取，而"取回来的是谁的"只有这一层知道。
    /// 板子那边只负责把这个值画出来，点哪一行就回报哪一行。
    @State private var expandedId: UUID?

    /// 展开那一行的四段。`nil` = 还没取回来 ⇒ 面板画三个点（不是画成"空"）。
    @State private var detail: TeamLaneDetail?

    var body: some View {
        Group {
            if allPeople.isEmpty {
                emptyBoard
            } else {
                TeamLaneBoard(sections: sections,
                              totalPeople: allPeople.count,
                              teamCount: mains.count,
                              now: Date(),
                              onExpand: { id in
                                  expandedId = id
                                  loadDetail(id)
                              },
                              onAction: perform)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.bgChat)
        // 这个人又跑过一轮 ⇒ 那四段（尤其"最近五次"与台账）已经过期了，重取一次。
        // ⚠️ 挂在 `lastRunAt` 而不是"每分钟": 没跑过的行不值得每秒读一次盘。
        .onChange(of: expandedTask?.lastRunAt) { _, _ in loadDetail(expandedId) }
        // 展开的那一行被停用 / 改了职责 ⇒ `scheduledTasks` 换了一份，同样重取。
        .onChange(of: expandedTask?.descriptionDetail) { _, _ in loadDetail(expandedId) }
    }

    // MARK: - 名单（全部纯计算，不查库）

    /// 这一页的**全体**：助理档，且不是只读归档。
    ///
    /// ⚠️ **Cron 档不进这一页**。它在存储上也是 `role == .main`（`TaskRole` 缺省值），
    /// 但它没有队伍这个概念 —— 派不了活、也没人会派它。混进来之后顶栏的"7 个助理"
    /// 与画面上的人数就对不上。数字对不上的界面，人第一眼就会怀疑整页是假的。
    private var allPeople: [ScheduledTask] {
        store.scheduler.scheduledTasks.filter { $0.isAssistant && !$0.isLegacyWaiting }
    }

    private var mains: [ScheduledTask] {
        allPeople.filter { $0.role == .main }
    }

    /// 未归属 = `parentId` 空着（老库）或指向一个已经不在名单里的 main（悬挂值）——
    /// 判据在 `TeamBoardText.people(.orphans:)`，本文件不再自己算一遍。
    private var orphans: [ScheduledTask] {
        TeamBoardText.people(.orphans, all: allPeople)
    }

    /// 每支队伍一个色，**整块板子算一次**（见 `TeamBoardText.tintIndexMap` 里那三条）。
    private var tintMap: [UUID: Int] {
        TeamBoardText.tintIndexMap(teamIds: mains.map(\.id))
    }

    /// 某个人的队伍色下标 —— `nil` = 没有队伍（悬挂的 `parentId` 也算），画中性灰。
    ///
    /// `parentIsAlive` 用的是"名字查得到"这一个判据 —— 与名单里那个「未归属」同源，
    /// 不能一处说"没队伍"、另一处还给它上队伍色。
    private func tintIndex(_ t: ScheduledTask, parentName: String?) -> Int? {
        TeamBoardText.cardTintIndex(t, parentIsAlive: parentName != nil, tintMap: tintMap)
    }

    private var expandedTask: ScheduledTask? {
        guard let id = expandedId else { return nil }
        return store.scheduler.scheduledTasks.first { $0.id == id }
    }

    // MARK: - 映射到展示值

    /// 分组次序 = 队伍建立次序（`mains` 就是 `scheduledTasks` 的顺序），未归属永远垫底。
    private var sections: [TeamLaneSection] {
        let states = store.scheduler.teamStates
        let now = Date()

        func lane(_ list: [ScheduledTask]) -> [TeamLanePerson] {
            // ⚠️ 头像必须在**组内**分配（不是全表）：它的用处是"这一屏里分得开谁是谁"，
            //    而两支队各有一只猫并不冲突 —— 它们本来就分在两支队伍下面。
            let glyphs = TeamAvatar.assign(list)
            return list.map { person($0, state: states[$0.id] ?? .idle(lastActive: $0.lastRunAt),
                                     glyph: glyphs[$0.id] ?? TeamAvatar.of($0), now: now) }
        }

        var out: [TeamLaneSection] = mains.map { m in
            let members = TeamBoardText.people(.team(m.id), all: allPeople)
            return TeamLaneSection(id: m.id.uuidString, name: m.name,
                                   people: lane(TeamBoardText.order(members, states: states)))
        }
        if !orphans.isEmpty {
            out.append(TeamLaneSection(id: "orphans", name: L("未归属"),
                                       people: lane(TeamBoardText.order(orphans, states: states))))
        }
        return out
    }

    private func person(_ t: ScheduledTask, state: TeamState, glyph: String, now: Date) -> TeamLanePerson {
        TeamLanePerson(
            id: t.id,
            name: t.name,
            glyph: glyph,
            tint: tintIndex(t, parentName: store.scheduler.parentName(of: t))
                .map { CodexTheme.teamTints[$0] },
            // ⚠️ 判据走 `TeamRowText.isTeamLead`，**不许简化成 `role == .main`** ——
            //    Cron 档也是 main，简化之后"发版检查"会被画成队长。
            isLead: TeamRowText.isTeamLead(t),
            // 角色列（2026-12-03 表格版）。这一页只收助理档 ⇒ 这里 `.main` 就是"管理"。
            // 与 `isLead` 并存的理由见 `TeamLanePerson.roleText` 的注释（竖条答位置、这列答身份）。
            roleText: t.role == .main ? L("管理") : L("执行"),
            stage: TeamStage.of(state),
            ageText: TeamBoardText.ageWord(state, now: now),
            // 「此刻在处理哪一件」—— 与上面那个 `state` **同一个快照**（`refreshTeamStates`
            // 同一个循环算的）。所以不会出现"胶囊说在跑、这一句说另一件事"。
            doing: store.scheduler.doingNow(of: t.id),
            duty: t.description,
            stat: store.scheduler.cardStat(of: t.id),
            stuck: TeamBoardText.isStuck(state, now: now, thresholdHours: Tune.teamLaneStuckHours),
            // 只给展开的那一行挂详情 —— 其余行是 `nil`，面板也不会画（它们没展开）。
            detail: t.id == expandedId ? detail : nil
        )
    }

    // MARK: - 展开面板的数据（写路径只有这一个函数）

    private func loadDetail(_ id: UUID?) {
        guard let id, let t = store.scheduler.scheduledTasks.first(where: { $0.id == id }) else {
            detail = nil
            return
        }
        let recent = store.recentDelegations(taskId: id, limit: 5).map { d in
            TeamLaneRun(id: d.id, at: stamp(d.createdAt),
                        goal: d.goal, word: runWord(d.status), tone: runTone(d.status))
        }
        let handoff = store.scheduler.readHandoff(for: t)
        let ledger = handoff.map { AssistantLedger.parse($0.content) } ?? .init()
        detail = TeamLaneDetail(
            dutyDetail: t.descriptionDetail,
            model: modelLabel(t),
            recent: recent,
            ledgerHead: ledgerLine(ledger),
            // 台账文件的 mtime —— "这份结论是什么时候的"。没有它就分不清
            // "它说全达成了"是十秒前还是三天前说的（三天前的结论可能早就不成立了）。
            ledgerAt: handoff?.updatedAt.map { String(format: L("更新于 %@"), stamp($0)) } ?? "",
            sessionAvailable: t.logSessionId != nil
        )
    }

    /// `11-30 07:12` —— 日期与时刻同一格。
    ///
    /// 为什么不像列表行那样只写 `HH:mm`: 那五行跨了好几天，只给时刻的话"07:12"分不清是今天还是上周。
    private func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }

    private func runWord(_ s: DelegationStatus) -> String {
        switch s {
        case .queued:    return L("已排上")
        case .running:   return L("在跑")
        case .done:      return L("已交活")
        case .failed:    return L("没干成")
        case .cancelled: return L("作废")
        }
    }

    private func runTone(_ s: DelegationStatus) -> TeamLaneRun.Tone {
        switch s {
        case .done:                 return .good
        case .failed:               return .bad
        case .queued, .running, .cancelled: return .plain
        }
    }

    private func modelLabel(_ t: ScheduledTask) -> String {
        guard let cfg = t.config else { return L("跟随默认") }
        return store.model.customLabel(provider: cfg.provider, modelId: cfg.modelId) ?? cfg.modelId
    }

    /// 台账的「完成状态」摘要 —— 只读 `AssistantLedger` 的派生量，**不用它的 `brief`**:
    /// 那个是注入面/对话轮的恒中文措辞（进 prompt 的字节不许跟界面语言走），
    /// 界面这一句必须能翻译（`L()`）。
    private func ledgerLine(_ ledger: AssistantLedger) -> String {
        guard ledger.hasContent else { return L("还没有账本") }
        var parts: [String] = []
        if ledger.items.isEmpty {
            parts.append(L("还没有列出验收项"))
        } else if ledger.isComplete {
            parts.append(String(format: L("验收 %lld 项全部达成"), ledger.items.count))
        } else {
            parts.append(String(format: L("验收 %lld 项 · 已达成 %lld"),
                               ledger.items.count, ledger.doneCount))
        }
        if ledger.blockedCount > 0 {
            parts.append(String(format: L("卡住 %lld"), ledger.blockedCount))
        }
        if !ledger.waiting.isEmpty {
            parts.append(String(format: L("等你决定 %lld 件"), ledger.waiting.count))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 动作

    /// 面板上那两个按钮 —— 都是**对这一行数据的下一步**。
    private func perform(_ id: UUID, _ action: TeamLaneAction) {
        guard let t = store.scheduler.scheduledTasks.first(where: { $0.id == id }) else { return }
        switch action {
        case .openEditor:
            store.focusTask(t.id)
        case .openSession:
            guard let sid = t.logSessionId else { return }
            store.selectConversation(sid)
        }
    }

    // MARK: - 空态

    private var emptyBoard: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2")
                .font(.system(size: 22))
                .foregroundStyle(CodexTheme.textMuted)
            Text(TeamBoardText.emptyBoardLine())
                .font(.system(size: 12))
                .foregroundStyle(CodexTheme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("去定时任务")) { store.toggleScheduledPanel() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(CodexTheme.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 40)
    }
}
