//
//  CaseAgentTeam.swift
//  P20 多助理协作 —— P1 数据与域 + **P2 派活闭环**（2026-11-24）。
//
//  这一段判的是"没有一行界面也要成立"的那一半：
//    · **① 分级**: 角色缺省恒 main、未知值不降级；worker 与 Cron 档拿不到派活配额；
//      四条域不变量（main 无 parent / worker 必须有 parent / 深度恒 1 / worker 名字唯一）
//      各自能把坏行**拦在库外**（不是"存进去再提示"）。
//    · **①b 数据面**: 六个列三处（SELECT / 构造 / INSERT）真的同步了；派活单能存能读，
//      两个读法各自只取该取的那些行；长文本落库前被截到上限。
//    · **⑦ 连带的域层半边**: 删 main 只停用 worker（parent 留成悬挂值 ⇒ 未归属）、
//      停/启 main 只恢复 `disabledByParent` 的那些、删 worker 把它名下的单子作废**但留着行**
//      （P3 那句"这个活没了"就靠这一行活着）。
//    · **⑫~㉑ = P2 的结束判据**（对照文档 §06: ③拒绝 / ④到期 / ⑥回叫 / ⑧工具面 / ⑩顺延）:
//      七条拒绝理由各自说得出、名单只列自己人且状态三档、到点真起跑、被闸挡住只顺延
//      （不按次数判死）、过了 `due_by` 才作废并回执、交活给 main 一条 0 分钟唤醒且**不占配额**、
//      worker 那一轮没有 `delegate` / `feishu_attach`、main 在跑时派活**顺延**。
//    · **㉒~㉚ = P3 的结束判据**（②名单 / ⑤回执消费 / ⑨两个只读工具）:
//      【你的队伍】12 行 / ≤700 字 / 职责原文照搬 / 说明不进段、状态五档各自说得清、
//      回执**成功收尾才标**（空回合不标）、一次最多念 5 条、`list_workers` 缺口分两级、
//      `read_worker_ledger` 超长时**砍验收项保尾巴**、三个工具名与源码同源。
//    · **㉛~㉝ = P4 的结束判据**（列表页 · 建与改）: 视图层没有门，所以判的是被抽出来的
//      那三件**纯函数** —— 职责必填**在域层也拦**（不只是保存按钮）、列表行平铺时认得出
//      谁是队长 / 谁是谁的人（worker 不写周期、孤儿写「未归属」）、五档状态各自说得清。
//      ⚠️ 界面本身（竖条画在哪、输入框摆在哪）只归眼睛 —— 见文档 §06 P4 那一行「亮/暗各看一次」。
//
//  ⚠️ 每条判据都同时问**两件事**: 纯判据（`TeamRule` / `DelegationRule` / `TeamPrompt`）给出的
//  **理由与字数**，与真链路（`addScheduled` / `updateScheduled` / `fireDueDelegations` /
//  `beginTurn` / 收口）**真的挡住了 / 真的起跑了 / 真的标了**。只判前者不知道门有没有接上
//  （假门），只判后者分不出是被哪个理由拒的（"拒了"不等于"拒对了"）。
//
//  反例（只写**实测过**的，不编数字）:
//    · `applyTeamCascade` 的 `.disabled` 分支去掉 `guard w.enabled else { return false }`
//      ⇒ ⑧ **实测 1 红**: 手动停掉的那个 worker 会被"启 main"拉起来。
//    · `DelegationRule.check` 去掉 `busy` 那道判（"他手上有活"）⇒ **实测 1 红**: ⑭
//      （实测输出里 `busyReason` 是空串 = 那条单被收下了，正是要抓的那件事）。
//    · `markReceiptsReported` 去掉 `produced` 那道判（空回合也标）⇒ **实测 1 红**: ㉕
//      （读数里 `reported_at` 变成非空 = 那条回执被静默吞了）。
//    · `TeamRule.violation` 去掉 `workerWithoutDuty` 那道判 ⇒ **实测 1 红**: ㉛
//      （读数里 `ok=true` = 空职责的 worker 被建出来了，而它在名单里选不出来）。
//
//  ⚠️ 这一段**不碰**真实目录: 库走 `dbPath`，与 `CaseFollowUp` 同款（`fixtureDir` + 显式注入）。
//

import Foundation

extension SmokeMain {
    @MainActor
    static func caseAgentTeam() async {
        print("== T-TEAM P1 助理团队: 分级 / 四条不变量 / 连带 ==")

        let dir = fixtureDir("p20team")
        let mock = MockTransport()
        let store = ChatStore(transport: mock, dbPath: dir + "/team.db",
                              managedExtensionsDir: dir + "/ext")
        store.scheduler.stopScheduler()
        let projId = UUID()
        store.projects.append(ProjectGroup(id: projId, title: "仓库运维", path: dir, items: []))
        guard let p = store.persistence else {
            check(false, "T-TEAM ①前置: 库就位")
            return
        }

        func task(_ id: UUID) -> ScheduledTask? { store.scheduledTasks.first { $0.id == id } }
        func idOf(_ name: String) -> UUID {
            store.scheduledTasks.first(where: { $0.name == name })?.id ?? UUID()
        }
        @discardableResult
        func addMain(_ name: String) -> UUID {
            store.addScheduled(name: name, prompt: "盯着这摊事", cron: "0 3 * * *",
                               projectId: projId, kind: .assistant)
            return idOf(name)
        }
        /// 建一个 worker，返回 `(域层收下了没, 纯判据给出的理由)`。
        @discardableResult
        func addWorker(_ name: String, under main: UUID?, duty: String = "查发票与月度报表",
                       detail: String = "", perDay: Int? = nil) -> (ok: Bool, why: TeamViolation?) {
            // 探针与真写入用**同一个形状**（只差 id，而 `TeamRule` 自己按 id 摘自己）。
            var probe = ScheduledTask(id: UUID(), name: name, prompt: "按派活单干",
                                      cron: "0 3 * * *", projectId: projId, continuous: false)
            probe.kind = .assistant
            probe.role = .worker
            probe.parentId = main
            probe.description = duty
            probe.descriptionDetail = detail
            let why = TeamRule.violation(probe, among: store.scheduledTasks)
            let ok = store.addScheduled(name: name, prompt: "按派活单干", cron: "0 3 * * *",
                                        projectId: projId, kind: .assistant,
                                        role: .worker, parentId: main,
                                        description: duty, descriptionDetail: detail)
            if ok, let perDay, let i = store.scheduledTasks.firstIndex(where: { $0.name == name }) {
                store.scheduledTasks[i].delegatesPerDay = perDay
                store.updateScheduled(store.scheduledTasks[i])
            }
            return (ok, why)
        }
        func delegate(from: UUID, to: UUID, minutes: Double = 10) -> Delegation {
            Delegation(id: UUID(), fromTask: from, toTask: to,
                       goal: "对一遍 11 月发票", acceptance: "差异列单号与金额",
                       context: nil, dueAt: Date().addingTimeInterval(minutes * 60), dueBy: nil,
                       status: .queued, attempts: 0, note: nil, summary: nil,
                       reportedAt: nil, createdAt: Date(), startedAt: nil, finishedAt: nil)
        }

        // ══ ① 分级 ═══════════════════════════════════════════════════════════
        // 缺省与未知都必须落到 main：老库的行、所有 Cron 行都从这个口进来。
        // 三件事同源（"没有角色这一说的话，它就是队长"）⇒ 并成一条，分开写只是把一行红变三行。
        let mainId = addMain("仓库队长")
        let decodeOk = TaskRole.decode(nil) == .main && TaskRole.decode("") == .main
            && TaskRole.decode("main") == .main && TaskRole.decode("worker") == .worker
            && TaskRole.decode("supervisor") == .main
        check(decodeOk && task(mainId)?.role == .main && task(mainId)?.parentId == nil,
              "T-TEAM ①角色缺省恒 main: 空 / NULL / 认不出的值都落在 main(把 main 降级成 worker 是"
              + "看不见的能力损失); 新建的任务就是 main 且没有上级"
              + " (实测 decode=\(decodeOk) role=\(task(mainId)?.role.rawValue ?? "?")"
              + " parent=\(String(describing: task(mainId)?.parentId)))")

        // ══ ①b 六个列的落库往返 ══════════════════════════════════════════════
        // 三处（SELECT 列表 / 构造 / INSERT 列与 VALUES）漏任何一处, 这一条就红 —— 它就是这个用途。
        _ = addWorker("财务会计", under: mainId, duty: "查发票与月度报表",
                      detail: "差异要列单号与金额，别只给总数。", perDay: 3)
        let wId = idOf("财务会计")
        let back = ((try? p.loadScheduled()) ?? []).first { $0.id == wId }
        check(back?.role == .worker && back?.parentId == mainId
              && back?.description == "查发票与月度报表"
              && back?.descriptionDetail == "差异要列单号与金额，别只给总数。"
              && back?.delegatesPerDay == 3 && back?.disabledByParent == false,
              "T-TEAM ①b 六列(role/parent_id/description/description_detail/delegate_per_day/"
              + "disabled_by_parent)落库往返一致 (读回 role=\(back?.role.rawValue ?? "?")"
              + " parent=\(back?.parentId.map { String($0.uuidString.prefix(8)) } ?? "-")"
              + " 职责=\(back?.description.count ?? -1)字 说明=\(back?.descriptionDetail.count ?? -1)字"
              + " 配额=\(String(describing: back?.delegatesPerDay)))")

        // ══ ③ 派活配额三态（纯读数口）═══════════════════════════════════════
        // 与 follow-up 同一族的坑: 塌成两态就分不开"他没看过"与"他关掉了"。
        // worker / Cron 恒 0 —— 工具面里根本没有 delegate, 给一个每次都被挡的工具只会让它反复试。
        let workerZero = task(wId)!.effectiveDelegatesPerDay
        var q = task(mainId)!
        let mainFactory = q.effectiveDelegatesPerDay
        q.delegatesPerDay = 0
        let mainOff = q.effectiveDelegatesPerDay
        q.delegatesPerDay = 4
        let mainFour = q.effectiveDelegatesPerDay
        q.kind = .execute
        q.delegatesPerDay = nil
        let cronZero = q.effectiveDelegatesPerDay
        check(workerZero == 0 && mainFactory == ScheduledTask.factoryDelegatesPerDay
              && mainOff == 0 && mainFour == 4 && cronZero == 0,
              "T-TEAM ③配额: worker 恒 0 / main 没配过 ⇒ 出厂 \(ScheduledTask.factoryDelegatesPerDay)"
              + " / 明确关掉 ⇒ 0(不回落出厂) / 配 4 ⇒ 4 / Cron 档恒 0"
              + " (实测 \(workerZero) / \(mainFactory) / \(mainOff) / \(mainFour) / \(cronZero))")

        // ══ ④ 域不变量: main 无上级 / worker 有上级 ═══════════════════════════
        // 一条 check = "角色决定 parent 的有无"这一个事实的两侧。两条都被拒**且库里没长出行**。
        var badMain = task(mainId)!
        badMain.parentId = mainId
        let mainWhy = TeamRule.violation(badMain, among: store.scheduledTasks)
        let mainWithParentRejected = store.updateScheduled(badMain) == false
        let before = store.scheduledTasks.count
        let orphan = addWorker("野生 worker", under: nil)
        check(mainWhy == .mainHasParent && mainWithParentRejected
              && orphan.ok == false && orphan.why == .workerWithoutParent
              && store.scheduledTasks.count == before,
              "T-TEAM ④main 挂上级被拒, worker 没有上级也被拒, 且都**没在库里长出行**"
              + " (实测 \(String(describing: mainWhy)) / \(String(describing: orphan.why))"
              + " 行数 \(before)→\(store.scheduledTasks.count))")

        // ══ ⑤ 深度恒 1 ═══════════════════════════════════════════════════════
        let nested = addWorker("二级 worker", under: wId)
        check(nested.ok == false && nested.why == .parentIsWorker,
              "T-TEAM ⑤worker 下面再挂 worker 被拒 —— 递归硬限 1 级 (实测 \(String(describing: nested.why)))")

        // ══ ⑥ 名字唯一 ═══════════════════════════════════════════════════════
        // 派活单里只写名字 ⇒ 重名等于"两个人叫这个", 而派错的那次从回执上看不出来。
        // 后半句: 同一行不改名再存一次**必须成功**（唯一性判据把自己算进去是极易漏的一侧）。
        let dup = addWorker("财务会计", under: mainId)
        let selfSaveOk = store.updateScheduled(task(wId)!)
        check(dup.ok == false && dup.why == .duplicateName("财务会计") && selfSaveOk,
              "T-TEAM ⑥同名 worker 被拒, 但**同一行不改名再存一次能过**(唯一性不许把自己算成重名)"
              + " (实测 \(String(describing: dup.why)) / 自存 \(selfSaveOk))")

        // ══ ⑦ 连带: 删 main ══════════════════════════════════════════════════
        // 前提: 先派一张单, 才能验证"删 main ⇒ 单子作废但行还在"。
        let d1 = delegate(from: mainId, to: wId)
        try? p.insertDelegation(d1)
        store.deleteScheduled(id: mainId)
        let wAfter = task(wId)
        let dAfter = ((try? p.loadDelegations(fromTask: mainId)) ?? []).first { $0.id == d1.id }
        check(wAfter != nil && wAfter?.enabled == false && wAfter?.parentId == mainId
              && wAfter.map { TeamRule.isOrphan($0, among: store.scheduledTasks) } == true,
              "T-TEAM ⑦删 main: 名下的 worker **只停用不删**, parent 留成悬挂值(落进「未归属」)"
              + " (实测 还在=\(wAfter != nil) enabled=\(String(describing: wAfter?.enabled))"
              + " 孤儿=\(wAfter.map { TeamRule.isOrphan($0, among: store.scheduledTasks) } ?? false))")
        check(dAfter?.status == .cancelled && dAfter?.note == "main 已删除",
              "T-TEAM ⑦删 main: 它派出去的单子作废**但行留着**(P3 那句「这个活没了」就靠这一行,"
              + " 删了就永远到不了) (实测 \(String(describing: dAfter?.status))"
              + " / \(String(describing: dAfter?.note)))")

        // ══ ⑧ 连带: 停 / 启 main 只恢复 disabledByParent 的那些 ═══════════════
        // 整个连带逻辑里**最贵**的一条: 没有它, 启一次 main 会把人自己关掉的 worker 也拉起,
        // 而那种事发生一次, 人就不敢再用那个开关。
        let m2 = addMain("第二支队")
        _ = addWorker("跟着停的", under: m2)
        _ = addWorker("我自己关的", under: m2)
        let followId = idOf("跟着停的")
        let manualId = idOf("我自己关的")
        store.scheduler.setEnabled(manualId, false)          // 人手动关掉一个
        store.scheduler.setEnabled(m2, false)                // 再关整个 main
        let stopped = task(followId)?.enabled == false && task(followId)?.disabledByParent == true
            && task(manualId)?.enabled == false && task(manualId)?.disabledByParent == false
        store.scheduler.setEnabled(m2, true)                 // 打开 main
        let after = task(followId)?.enabled == true && task(followId)?.disabledByParent == false
            && task(manualId)?.enabled == false
        // 落库那一份也要跟着（否则重启之后"启 main"会再拉起那个手动关掉的）
        let persisted = ((try? p.loadScheduled()) ?? []).first { $0.id == manualId }
        check(stopped && after && persisted?.enabled == false && persisted?.disabledByParent == false,
              "T-TEAM ⑧停 main ⇒ 全停(手动关的那个**不打标记**); 启 main ⇒ 只恢复打标记的,"
              + " 手动关的保持关 (实测 停后=\(stopped) 启后=\(after) 库里手动那个"
              + " enabled=\(String(describing: persisted?.enabled)))")

        // ══ ⑨ 连带: 删 worker ════════════════════════════════════════════════
        let m3 = addMain("第三支队")
        _ = addWorker("干完就删的", under: m3)
        let w9 = idOf("干完就删的")
        let d9 = delegate(from: m3, to: w9)
        try? p.insertDelegation(d9)
        store.deleteScheduled(id: w9)
        let d9After = ((try? p.loadDelegations(toTask: w9)) ?? []).first { $0.id == d9.id }
        check(d9After?.status == .cancelled && d9After?.note == "worker 已删除",
              "T-TEAM ⑨删 worker: 名下的单子作废, note 说得清是被删了(不是「没跑」)"
              + " (实测 \(String(describing: d9After?.status)) / \(String(describing: d9After?.note)))")

        // ══ ⑩ 派活单数据面: 往返 + 落库前截断 ═══════════════════════════════
        let m4 = addMain("第四支队")
        _ = addWorker("记账的", under: m4)
        let w10 = idOf("记账的")
        var long = delegate(from: m4, to: w10)
        long.goal = String(repeating: "长", count: DelegationLimit.maxGoalChars + 100)
        try? p.insertDelegation(long)
        let backD = ((try? p.loadDelegations(toTask: w10)) ?? []).first { $0.id == long.id }
        check(backD != nil && backD?.goal.count == DelegationLimit.maxGoalChars + 1
              && backD?.acceptance == "差异列单号与金额" && backD?.fromTask == m4
              && backD?.context == nil && backD?.dueBy == nil,
              "T-TEAM ⑩派活单往返一致, 超长 goal 落库前截到 \(DelegationLimit.maxGoalChars) 字"
              + "(这一段会逐字进 worker 的 prompt ⇒ 没有上限就是没有围栏的注入面)"
              + " (实测 \(backD?.goal.count ?? -1) 字)")

        // ══ ⑪ 三个读法各自只取该取的行 ═══════════════════════════════════════
        // `openDelegations` = "它手上有没有活"（派活前那道硬拒读它，不是读计数）;
        // `dueDelegations` = tick 那一跳（只 queued 且到点 —— running 的不许再被叫一次）。
        let past = delegate(from: m4, to: w10, minutes: -1)     // 已到点
        let future = delegate(from: m4, to: w10, minutes: 120)  // 还没到
        try? p.insertDelegation(past)
        try? p.insertDelegation(future)
        let openNow = (try? p.openDelegations(to: w10)) ?? []
        try? p.startDelegation(id: past.id, at: Date())         // 已到点，但正在跑
        let dueAfterStart = (try? p.dueDelegations(now: Date())) ?? []
        try? p.settleDelegation(id: past.id, status: .done, summary: "3 处差异", note: nil, at: Date())
        let openAfterSettle = (try? p.openDelegations(to: w10)) ?? []
        check(openNow.count == 3 && !dueAfterStart.contains { $0.id == past.id }
              && openAfterSettle.map(\.id) == [long.id, future.id],
              "T-TEAM ⑪未落定的都算「手上有活」(\(openNow.count) 张); 起跑之后**不再被 tick 叫**;"
              + " 落定之后只剩没落定的 (实测 open=\(openAfterSettle.count) 张,"
              + " 到期清单含已起跑那张=\(dueAfterStart.contains { $0.id == past.id }))")

        // ══════════════════════ P2 派活闭环（2026-11-24）══════════════════════
        // 本文件的 ⑫~㉑ 对上文档 §06 的结束判据:
        //   ⑫⑬⑭⑮ = ③拒绝 · ⑯⑰ = ④到期 · ⑱ = ⑥回叫 · ⑲⑳ = ⑧工具面 · ㉑ = ⑩顺延
        //
        // ⚠️ 这一段的判据**全落在 `DelegationRule` / `fireDueDelegations` 上**（纯判据 + 真链路
        // 各一半）。只判纯判据 ⇒ 不知道门有没有接上（假门）; 只判链路 ⇒ 分不出是被哪一条拒的。

        let m5 = addMain("第五支队")
        _ = addWorker("对账的", under: m5)
        let w5 = idOf("对账的")
        let m5Task = task(m5)!
        func ask(_ name: String, after: Int = 10, dueIn: Int? = nil) -> DelegationAsk {
            DelegationAsk(id: UUID(), worker: name, goal: "对一遍 11 月发票",
                          acceptance: "差异列单号与金额", afterMinutes: after,
                          dueInMinutes: dueIn, context: nil)
        }
        /// 纯判据给出的拒绝理由（`nil` = 这一单会被收下）。
        func refusal(_ name: String, busy: [UUID: Delegation] = [:],
                     usedToday: Int = 0, usedThisTurn: Int = 0) -> DelegationRefusal? {
            if case .failure(let w) = DelegationRule.check(ask(name), from: m5Task,
                                                           roster: store.scheduledTasks,
                                                           busy: busy, usedToday: usedToday,
                                                           usedThisTurn: usedThisTurn) {
                return w
            }
            return nil
        }

        // ══ ⑫ 派给谁: 没这个人 / 它自己是队长 / 它被停用 ═══════════════════════
        let rUnknown = refusal("查账的")
        let rIsMain = refusal("第五支队")
        store.scheduler.setEnabled(w5, false)
        let rDisabled = refusal("对账的")
        store.scheduler.setEnabled(w5, true)
        check(rUnknown == .unknownWorker("查账的") && rIsMain == .workerIsMain("第五支队")
              && rDisabled == .workerDisabled("对账的"),
              "T-TEAM ⑫派给谁: 没这个人 / 它自己是队长 / 它被停用 —— 三条各自拒, 且理由里带着**名字**"
              + " (下一轮改得对; 只回一句「不能派」它只能再猜一次)"
              + " (实测 \(String(describing: rUnknown)) / \(String(describing: rIsMain))"
              + " / \(String(describing: rDisabled)))")

        // ══ ⑬ 拒绝时附的那句名单 ═════════════════════════════════════════════
        // 三件事同源（"回给它的名单得能直接用来改"）⇒ 并成一条: 只列**自己名下**的、
        // 不列队长自己、且状态三档各自说得出（空闲 / 已排上几点 / 已停用）。
        let idleLine = DelegationRule.rosterLine(m5Task, roster: store.scheduledTasks, busy: [:])
        var held5 = delegate(from: m5, to: w5)
        held5.startedAt = Date()
        let busyLine = DelegationRule.rosterLine(m5Task, roster: store.scheduledTasks,
                                                 busy: [w5: held5])
        store.scheduler.setEnabled(w5, false)
        let offLine = DelegationRule.rosterLine(m5Task, roster: store.scheduledTasks, busy: [:])
        store.scheduler.setEnabled(w5, true)
        check(idleLine.contains("对账的(空闲)") && busyLine.contains("对账的(已排上 ")
              && offLine.contains("对账的(已停用)")
              && !idleLine.contains("第五支队") && !idleLine.contains("记账的"),
              "T-TEAM ⑬拒绝附的名单: 只列**这个 main 名下**的 worker(别人的队伍列出来等于让它去派"
              + "一个派不了的人), 且状态三档说得清 —— 空闲 / 已排上几点 / 已停用"
              + " (实测「\(idleLine)」「\(busyLine)」「\(offLine)」)")

        // ══ ⑭ 他有空吗 ═══════════════════════════════════════════════════════
        // 硬拒不排队: 一个 worker 同时只做一张单。拒的理由必须带**手上那张是什么、什么时候起的**
        // —— 否则下一轮它还会再派一次（"它忙"不是它能自己推出来的事）。
        // 后半句是反方向: 那张单落定之后同一个人**必须能再派** —— 否则"忙"一次就永久粘住。
        let rBusy = refusal("对账的", busy: [w5: held5])
        let busyReason = rBusy?.reason ?? ""
        let busyOK: Bool
        if case .workerBusy(let n, let g, let st)? = rBusy {
            busyOK = n == "对账的" && g == held5.goal && st == held5.startedAt
                && busyReason.contains(DelegationRefusal.hhmm(held5.startedAt!))
                && busyReason.contains("不会排队")
        } else {
            busyOK = false
        }
        check(busyOK && refusal("对账的") == nil,
              "T-TEAM ⑭手上有活 ⇒ 硬拒不排队, 理由里带**起跑时刻**与它在干什么; 那张单落定之后"
              + "同一个人能再派(判据读的是未落定清单, 不是「派过几次」)"
              + " (实测 \(busyReason)｜落定后 \(String(describing: refusal("对账的"))))")

        // ══ ⑮ 三道额度, 且顺序是「先事实、后额度」 ═══════════════════════════
        // 反例方向: 把额度判据挪到"派给谁"之前 ⇒ 额度用尽时派错人也会报"额度用完",
        // 模型于是以为"等明天就能派成"。
        let rTurn = refusal("对账的", usedThisTurn: DelegationLimit.maxPerTurn)
        let quota = m5Task.effectiveDelegatesPerDay
        let rDay = refusal("对账的", usedToday: quota)
        let rOrder = refusal("查账的", usedToday: 99, usedThisTurn: 99)
        check(rTurn == .turnLimit(DelegationLimit.maxPerTurn)
              && rDay == .dailyLimit(used: quota, quota: quota)
              && rOrder == .unknownWorker("查账的"),
              "T-TEAM ⑮额度三道: 每轮 \(DelegationLimit.maxPerTurn) 条 / 每天 \(quota) 条各自拒得出;"
              + " 而**额度用尽 + 派错人**时报的是派错人(先事实后额度 —— 报额度会让它以为等一天就能成)"
              + " (实测 \(String(describing: rTurn)) / \(String(describing: rDay))"
              + " / \(String(describing: rOrder)))")

        // ══ ⑯ 到点起跑 ═══════════════════════════════════════════════════════
        let m6 = addMain("第六支队")
        _ = addWorker("跑腿的", under: m6)
        let w6 = idOf("跑腿的")
        let d6 = delegate(from: m6, to: w6, minutes: -1)          // 已到点
        try? p.insertDelegation(d6)
        store.scheduler.fireDueDelegations()
        let d6Running = ((try? p.loadDelegations(toTask: w6)) ?? []).first { $0.id == d6.id }
        var sep6 = false
        if let log6 = task(w6)?.logSessionId {
            sep6 = hasText(store.replayMessages(for: log6), "派活 · ")
        }
        check(d6Running?.status == .running && d6Running?.startedAt != nil && sep6,
              "T-TEAM ⑯到点的单真的起跑(`running` + `started_at`), 且日志会话第一行是"
              + "「派活 · 「目标」」—— 与 cron 运行长得一样的话, 人会以为这个 worker 自己跑了一次"
              + " (实测 \(String(describing: d6Running?.status)) / 分隔行=\(sep6))")

        // ══ ⑱ 交活 ⇒ 0 分钟回叫, 不占配额 ═══════════════════════════════════
        // 回执的投递借用 follow-up 的到期机制（`dueAt = now` ⇒ 下一跳就叫），
        // 但 `kind = callBack` ⇒ **不占** main 的回看配额。占的话: 带 5 个 worker 的 main
        // 一天就把配额耗光, 而人会说「我没约过这么多次」。
        _ = await waitUntil { store.runningTurns.isEmpty }
        let d6Done = ((try? p.loadDelegations(toTask: w6)) ?? []).first { $0.id == d6.id }
        let backs = ((try? p.loadFollowUps(taskId: m6, status: .pending)) ?? [])
            .filter { $0.kind == .callBack }
        let quota6 = (try? p.followUpCountSince(
            taskId: m6, since: Calendar.current.startOfDay(for: Date()))) ?? -1
        check(d6Done?.status == .done && d6Done?.summary?.isEmpty == false
              && backs.count == 1 && backs.first!.dueAt <= Date().addingTimeInterval(1)
              && quota6 == 0,
              "T-TEAM ⑱交活 ⇒ 那张单落成 `done`+`summary`, main 拿到的是一条**0 分钟**唤醒"
              + "(`dueAt` 就是现在, 下一跳就叫), 而它**不进**配额口径"
              + " (实测 \(String(describing: d6Done?.status)) / 回叫 \(backs.count) 条"
              + " / 配额口径记 \(quota6) 条)")

        // ══ ⑰ 被闸挡住 ⇒ 顺延（不按次数判死）; 过了 due_by 才作废 ═══════════
        let m7 = addMain("第七支队")
        _ = addWorker("休假的", under: m7)
        let w7 = idOf("休假的")
        let d7 = delegate(from: m7, to: w7, minutes: -1)
        try? p.insertDelegation(d7)
        store.scheduler.setEnabled(w7, false)
        let fired7 = Date()
        store.scheduler.fireDueDelegations(now: fired7)
        let d7After = ((try? p.loadDelegations(toTask: w7)) ?? []).first { $0.id == d7.id }
        let moved = (d7After?.dueAt.timeIntervalSince(fired7) ?? -1)
        check(d7After?.status == .queued && d7After?.attempts == 1
              && moved > 60 && moved < Double(FollowUpLimit.retryStepMinutes) * 60 + 5
              && (d7After?.note ?? "").contains("停着"),
              "T-TEAM ⑰被闸挡住 ⇒ **仍在排队**、`due_at` 往后挪一个步长、`attempts+1`, 理由写清"
              + " (不按次数判死: worker 忙四十分钟是正常的, 判 `failed` 等于把一条活扔掉)"
              + " (实测 \(String(describing: d7After?.status)) / attempts=\(d7After?.attempts ?? -1)"
              + " / 挪了 \(Int(moved))s / \(String(describing: d7After?.note)))")
        // 过了期限才作废 —— 而且**要留一条回执**: 「这个活没了」得送得到 main 面前。
        var d7b = delegate(from: m7, to: w7, minutes: -1)
        d7b.dueBy = Date().addingTimeInterval(-60)
        try? p.insertDelegation(d7b)
        store.scheduler.fireDueDelegations()
        let d7bAfter = ((try? p.loadDelegations(toTask: w7)) ?? []).first { $0.id == d7b.id }
        let d7bBack = ((try? p.loadFollowUps(taskId: m7, status: .pending)) ?? [])
            .filter { $0.kind == .callBack }
        check(d7bAfter?.status == .cancelled && (d7bAfter?.note ?? "").contains("期限")
              && d7bBack.count == 1,
              "T-TEAM ⑰`due_by` 过了 ⇒ 才作废, 且照样给 main 一条回执(作废不等于没人管)"
              + " (实测 \(String(describing: d7bAfter?.status))"
              + " / \(String(describing: d7bAfter?.note)) / 回执 \(d7bBack.count) 条)")

        // ══ ⑲ worker 那一轮的工具面 ═══════════════════════════════════════════
        // 根不变量的落点: worker 没有 `delegate`（递归扇出在结构上不成立）、
        // 没有 `feishu_attach`（外发唯一出口属于 main）、但有 `follow_up`（给自己约个回看是合理的）。
        let m8 = addMain("第八支队")
        _ = addWorker("跑单的", under: m8)
        let w8 = idOf("跑单的")
        let sidW = UUID()
        let convW = ConversationItem(id: sidW, title: "跑单的")
        store.chats.append(convW)
        try? p.insertChatSession(convW)
        if let i = store.scheduledTasks.firstIndex(where: { $0.id == w8 }) {
            store.scheduledTasks[i].logSessionId = sidW
            store.updateScheduled(store.scheduledTasks[i])
        }
        store.beginTurn(sid: sidW, prompt: "干这一单", ephemeral: false, cwd: nil, unattended: false)
        check(mock.lastDelegateSpool == nil && mock.delegateSpoolUpdates > 0
              && mock.lastAttachSpool == nil && mock.lastFollowUpSpool != nil
              && !ChatStore.attachSpoolAllowed(role: .worker)
              && ChatStore.attachSpoolAllowed(role: .main)
              && ChatStore.attachSpoolAllowed(role: nil),
              "T-TEAM ⑲worker 那一轮: 没有 delegate(递归扇出结构上不成立) / 没有 feishu_attach"
              + "(让人收到一条他无法归属的消息, 审批粒度就散了) / 但有 follow_up;"
              + " 附件那条判据**在结构上**为假(`attachSpoolAllowed(.worker) == false`),"
              + " 不是靠飞书轮碰巧没挂 (实测 delegate=\(String(describing: mock.lastDelegateSpool))"
              + " attach=\(String(describing: mock.lastAttachSpool))"
              + " followUp=\(mock.lastFollowUpSpool != nil))")
        _ = await waitUntil { store.runningTurns.isEmpty }

        // ══ ⑳ main 那一轮有 delegate; 之后的手动回合清回 nil ═════════════════
        let sidM = UUID()
        let convM = ConversationItem(id: sidM, title: "第八支队")
        store.chats.append(convM)
        try? p.insertChatSession(convM)
        if let i = store.scheduledTasks.firstIndex(where: { $0.id == m8 }) {
            store.scheduledTasks[i].logSessionId = sidM
            store.updateScheduled(store.scheduledTasks[i])
        }
        store.beginTurn(sid: sidM, prompt: "安排一下今天", ephemeral: false, cwd: nil,
                        unattended: false)
        let mainHasDelegate = mock.lastDelegateSpool != nil
        let mainRunning = store.runningTurns.contains(sidM)

        // ══ ㉑ main 那一场还在跑 ⇒ 派活顺延 ═══════════════════════════════════
        // `ComputerHost` 一个进程一个 scope ⇒ 两场同时要助手会互相 `stop()` 重启,
        // 现象是"微信点了一半助手消失了"。代价明写: 伪实时退化成"main 跑完立刻起"。
        let d8 = delegate(from: m8, to: w8, minutes: -1)
        try? p.insertDelegation(d8)
        let fired8 = Date()
        store.scheduler.fireDueDelegations(now: fired8)
        let d8After = ((try? p.loadDelegations(toTask: w8)) ?? []).first { $0.id == d8.id }
        check(mainRunning && d8After?.status == .queued && d8After?.attempts == 1
              && (d8After?.note ?? "").contains("main"),
              "T-TEAM ㉑main 那一场还在跑 ⇒ 这一单**不顺延起跑**, 只往后挪并说清是等 main"
              + " (判据是 `runningTurns`, 不是猜 -- 实测 main 在跑=\(mainRunning)"
              + " / \(String(describing: d8After?.status))"
              + " / \(String(describing: d8After?.note)))")

        _ = await waitUntil { store.runningTurns.isEmpty }
        let plainSid = UUID()
        let convP = ConversationItem(id: plainSid, title: "普通会话")
        store.chats.append(convP)
        try? p.insertChatSession(convP)
        store.beginTurn(sid: plainSid, prompt: "在吗", ephemeral: false, cwd: nil,
                        unattended: false)
        check(mainHasDelegate && mock.lastDelegateSpool == nil,
              "T-TEAM ⑳`delegate` 只挂在**手上有队伍的 main** 那一轮; 之后的手动回合清回 nil"
              + " (挂着不清 = 普通聊天里也能派活, 而那个 spool 没有任何一轮会去读 ⇒"
              + " 「它说派出去了, 那个活从没开始」) (实测 main 那一轮=\(mainHasDelegate)"
              + " 之后=\(String(describing: mock.lastDelegateSpool)))")
        _ = await waitUntil { store.runningTurns.isEmpty }

        // ══════════════════════ P3 注入与只读工具（2026-11-24）══════════════════
        // 本文件的 ㉒~㉚ 对上文档 §06 的结束判据: ㉒㉓ = ②名单 · ㉔㉕㉖ = ⑤回执消费 ·
        // ㉗㉘㉙㉚ = ⑨两个只读工具（+ 工具名与源码同源）。
        //
        // ⚠️ 这一段的判据**全落在纯函数上**（`TeamPrompt`）**加上一条真链路**（回执的
        // 消费点）—— 前者的正文进上下文、必须能断言字数与措辞；后者是"标在哪一刻"，
        // 而标错一格的后果是回执被静默吞掉。

        // ══ ㉒（doc ②）【你的队伍】: 12 行 / 段长 ≤ 700 / 职责原文照搬 / 不含说明 ═══
        let m9 = addMain("第九支队")
        let fullDuty = String(repeating: "查", count: DelegationLimit.maxDescriptionChars)
        let dutyDetail = String(repeating: "细", count: 60)
        for i in 0..<DelegationLimit.maxTeamRows {
            // **12 个都是满格职责 + 60 字说明** —— 这样"说明泄漏进来"会直接把段长顶过 700，
            // 预算那条判据才有牙（半格职责时 12 个人也到不了上限，泄漏也照样绿）。
            _ = addWorker("兵\(i)", under: m9, duty: fullDuty, detail: dutyDetail)
        }
        let roster9 = TeamPrompt.rosterBlock(main: task(m9)!, roster: store.scheduledTasks,
                                            busy: [:], now: Date()) ?? ""
        check(roster9.split(separator: "\n").count == DelegationLimit.maxTeamRows + 1
              && roster9.count <= 700 && roster9.contains(fullDuty)
              && !roster9.contains(dutyDetail),
              "T-TEAM ㉒(doc②)【你的队伍】12 个人 12 行、整段 ≤ 700 字、职责**原文照搬不截断**"
              + "(40 字满格也在)，而职责说明**一个字都不进来** —— 进来的话每轮要多付 "
              + "12×240 = 2880 字，等于每轮先读一篇文档再干活"
              + " (实测 \(roster9.count) 字 / \(roster9.split(separator: "\n").count) 行)")

        // ══ ㉓（doc ②）状态五档各自说得出来 ═══════════════════════════════════
        // 同一份 `stateWord` 三处用（队伍段 / list_workers / 以后的画板）⇒ 只判它一处。
        // 五档不能合并: "已排上 09:31"与"在跑 3 分钟"对模型的含义完全不同（能不能现在派）。
        let wIdle = idOf("兵1"), wRun = idOf("兵2"), wQueued = idOf("兵3"), wOff = idOf("兵4")
        var busy9: [UUID: Delegation] = [:]
        var running9 = delegate(from: m9, to: wRun)
        running9.status = .running
        running9.startedAt = Date().addingTimeInterval(-180)
        busy9[wRun] = running9
        busy9[wQueued] = delegate(from: m9, to: wQueued)
        store.scheduler.setEnabled(wOff, false)
        if let i = store.scheduledTasks.firstIndex(where: { $0.id == wIdle }) {
            store.scheduledTasks[i].lastRunAt = Date().addingTimeInterval(-3 * 86_400)
        }
        let now9 = Date()
        let wordIdleDays = TeamPrompt.stateWord(task(wIdle)!, busy: busy9, now: now9)
        let wordRunning = TeamPrompt.stateWord(task(wRun)!, busy: busy9, now: now9)
        let wordQueued = TeamPrompt.stateWord(task(wQueued)!, busy: busy9, now: now9)
        let wordOff = TeamPrompt.stateWord(task(wOff)!, busy: busy9, now: now9)
        store.scheduler.setEnabled(wOff, true)
        check(wordIdleDays == "空闲 3 天" && wordRunning == "在跑 3 分钟"
              && wordQueued.hasPrefix("已排上 ") && wordOff == "已停用",
              "T-TEAM ㉓(doc②)状态五档: 空闲 N 天(三天没派过活的人要被看见) / 在跑 N 分钟 /"
              + " 已排上 HH:mm / 已停用 —— 四档各自说得清, 且短的优先(停用 ⇒ 在跑 ⇒ 已排上 ⇒ 空闲)"
              + " (实测 \(wordIdleDays) / \(wordRunning) / \(wordQueued) / \(wordOff))")

        // ══ ㉔（doc ⑤）回执: 注入 ⇒ 那一轮**成功收尾**才标 ═════════════════════
        let m10 = addMain("第十支队")
        _ = addWorker("交活的", under: m10)
        let w10b = idOf("交活的")
        let sid10 = UUID()
        let conv10 = ConversationItem(id: sid10, title: "第十支队")
        store.chats.append(conv10)
        try? p.insertChatSession(conv10)
        if let i = store.scheduledTasks.firstIndex(where: { $0.id == m10 }) {
            store.scheduledTasks[i].logSessionId = sid10
            store.updateScheduled(store.scheduledTasks[i])
        }
        var done10 = delegate(from: m10, to: w10b)
        done10.status = .done
        done10.summary = "3 处差异，见台账"
        done10.finishedAt = Date()
        try? p.insertDelegation(done10)
        store.beginTurn(sid: sid10, prompt: "对账有下文吗", ephemeral: false, cwd: nil,
                        unattended: false)
        let injected = mock.lastExtraSystemPrompt ?? ""
        _ = await waitUntil { store.runningTurns.isEmpty }
        let after10 = ((try? p.loadDelegations(toTask: w10b)) ?? []).first { $0.id == done10.id }
        check(!injected.isEmpty && injected.contains("【派活回执】")
              && injected.contains("3 处差异，见台账")
              && after10?.reportedAt != nil,
              "T-TEAM ㉔(doc⑤)回执: 有下文 ⇒ 注入段里有【派活回执】+ 那一行结论;"
              + " 这一轮成功收尾之后才标 `reported_at`(标在注入时, 那一轮崩了回执就永久丢了)"
              + " (实测 注入=\(injected.contains("【派活回执】"))"
              + " 已汇报=\(after10?.reportedAt != nil))")

        // ══ ㉕（doc ⑤）没说出话的那一轮 ⇒ **不标** ═══════════════════════════
        // 丢了回执比重复念一遍坏得多: 空回合那一轮人什么都没看见，标掉等于把这条回执吞了。
        var done10b = delegate(from: m10, to: w10b)
        done10b.status = .done
        done10b.summary = "第二件也完了"
        done10b.finishedAt = Date()
        try? p.insertDelegation(done10b)
        mock.scriptedReply = { _ in "" }          // 空回合
        store.beginTurn(sid: sid10, prompt: "还有吗", ephemeral: false, cwd: nil,
                        unattended: false)
        _ = await waitUntil { store.runningTurns.isEmpty }
        let after10b = ((try? p.loadDelegations(toTask: w10b)) ?? []).first { $0.id == done10b.id }
        check(after10b?.reportedAt == nil,
              "T-TEAM ㉕(doc⑤)空回合(一句话都没说) ⇒ 回执**不标**, 下一轮接着念"
              + " (实测 reported_at=\(String(describing: after10b?.reportedAt)))")
        mock.scriptedReply = { _ in "我看了一眼。" }

        // ══ ㉖（doc ⑤）一次最多念 5 条 —— 没念到的不丢 ═══════════════════════
        let m12 = addMain("第十二支队")
        _ = addWorker("攒活的", under: m12)
        let w12 = idOf("攒活的")
        for i in 0..<(DelegationLimit.maxReceipts + 1) {
            var d = delegate(from: m12, to: w12)
            d.status = .failed
            d.note = "第 \(i) 次没干成"
            d.finishedAt = Date().addingTimeInterval(Double(i))
            try? p.insertDelegation(d)
        }
        let rows12 = store.scheduler.unreportedReceipts(from: m12)
        let block12 = TeamPrompt.receiptBlock(rows12, workers: store.scheduledTasks
            .reduce(into: [UUID: ScheduledTask]()) { $0[$1.id] = $1 }, now: Date()) ?? ""
        check(rows12.count == DelegationLimit.maxReceipts
              && block12.split(separator: "\n").count == DelegationLimit.maxReceipts + 1,
              "T-TEAM ㉖(doc⑤)回执一次最多念 \(DelegationLimit.maxReceipts) 条(最新的在前);"
              + " 第 \(DelegationLimit.maxReceipts + 1) 条**不丢**, 只是排到下一轮"
              + " (实测取到 \(rows12.count) 条 / \(block12.split(separator: "\n").count) 行)")

        // ══ ㉗（doc ⑨）list_workers: 必带状态 + 缺口**分两级**说出来 ═════════════
        // ⚠️ P4 起「没写职责的 worker」**建不出来**了（`TeamViolation.workerWithoutDuty`，
        // 见 ㉛）—— 而这条缺口提示是给**存量坏行**留的（P4 之前建的、手改的配置）。
        // 所以夹具直接构造一行、不经 `addScheduled`：那个写路径现在正是要拒它的地方。
        let m11 = addMain("第十一支队")
        _ = addWorker("有职责没说明的", under: m11, duty: "查发票")
        var bare27 = ScheduledTask(id: UUID(), name: "只有名字的", prompt: "按派活单干",
                                   cron: "0 3 * * *", projectId: projId, continuous: false)
        bare27.kind = .assistant
        bare27.role = .worker
        bare27.parentId = m11
        bare27.description = ""
        let dossier11 = TeamPrompt.dossierBlock(main: task(m11)!, roster: store.scheduledTasks + [bare27],
                                                busy: [:], lastDone: [:], now: Date())
        check(dossier11.contains("（**没有写职责** —— 你只能从名字判断。）")
              && dossier11.contains("（只有一句职责，没有说明。）")
              && dossier11.contains("职责：查发票") && dossier11.contains("| 空闲 |"),
              "T-TEAM ㉗(doc⑨)list_workers: 每行必带状态; 两档缺口**分开说**(没有职责是异常态、"
              + "有职责没说明是信息少) —— 留白会让它把两者都读成「这人没什么特别的」,"
              + "而它们都是可行动的缺口(改派 / 先问人)")

        // ══ ㉘（doc ⑨）read_worker_ledger: 含完成状态 + 最近 20 行 + 1500 字截断 ═══
        // ⚠️ 夹具必须是**长成这样的**台账: 只有"最近 20 行"的短台账根本顶不到 1500 字，
        // 那条上限就成了恒真（第一次写这一格时实测只有 482 字，正是这个坑）。
        // 顶上去的是「完成状态」那一节 —— 它是唯一会随验收项线性变长的一节。
        var items28: [String] = ["- [!] 缺 3 月"]
        for i in 0..<80 { items28.append("- [x] 验收项 \(i) 的原文说明说明说明") }
        let ledgerLong = "## 目标\n对一遍 11 月发票\n\n## 完成状态\n"
            + items28.joined(separator: "\n") + "\n\n## 在跟踪\n- 等财务回信\n"
        let block28 = TeamPrompt.ledgerBlock(workerName: "有职责没说明的", ledger: ledgerLong)
        check(block28.count <= DelegationLimit.maxLedgerChars
              && block28.contains("完成状态") && block28.contains("[!] 缺 3 月")
              && block28.contains("最近 \(DelegationLimit.maxLedgerLines) 行")
              && block28.contains("等财务回信") && block28.contains("…还有"),
              "T-TEAM ㉘(doc⑨)read_worker_ledger: 目标 + 「完成状态」原文(带 [!] 这类标记) +"
              + " 最近 \(DelegationLimit.maxLedgerLines) 行, 总长 ≤ "
              + "\(DelegationLimit.maxLedgerChars) 字; 超长时**砍验收项、保尾巴**"
              + "(从尾部硬截会把最新那条动线藏起来 —— 第一版就是这么错的)"
              + " (实测 \(block28.count) 字 / 尾巴还在=\(block28.contains("等财务回信"))"
              + " / 说了还有几项=\(block28.contains("…还有")))")

        // ══ ㉙（doc ⑨）没台账 ⇒ 直说没有, 不编一份出来 ═══════════════════════
        let empty29 = TeamPrompt.ledgerBlock(workerName: "只有名字的", ledger: nil)
        check(empty29.contains("还没有台账"),
              "T-TEAM ㉙(doc⑨)没台账 ⇒ 说「还没有台账」; 编一份空模板会让 main 以为它跑过、"
              + "什么都没干 (实测「\(empty29)」)")

        // ══ ㉚ 三个工具名与扩展源码同源; dossier 文件名后缀两处同源 ═════════════
        // 前半: 面板那一行会展开工具名, 名字对不上 = 面板说谎。
        // 后半: Swift 写 `<spool>.team.json`、TS 读同一个公式 —— 漂了就是"工具在、数据读不到",
        // 而那种失败**零信号**(工具会回一句"这一轮没有队伍数据")。
        let extSrc = PiRpcTransport.delegateExtensionSource
        check(PiRpcTransport.delegateToolNames.allSatisfy { extSrc.contains("name: \"\($0)\"") }
              && extSrc.contains("const TEAM_SUFFIX = \"" + SchedulerService.teamDossierSuffix + "\""),
              "T-TEAM ㉚\(PiRpcTransport.delegateToolNames.count) 个工具名都能在扩展源码里找到"
              + " `name: \"…\"`; dossier 后缀两处同源(\(SchedulerService.teamDossierSuffix))")

        // ══ ㉛（doc P4）worker 职责必填 —— **域层也拦**，不只是保存按钮 ═══════════
        // 文档 §04: 「worker 必填（域层与保存都拦）」。只在表单拦的代价是 `addScheduled`
        // 这条公开写路径（将来的导入 / 批量编辑 / 飞书指令）能造出一个**选不出来**的人 ——
        // 而"选不出来"在主模型那一侧不报错，它看起来像"这个 worker 什么都能干"。
        let m13 = addMain("第十三支队")
        let bare13 = addWorker("没写职责的", under: m13, duty: "")
        let filled13 = addWorker("写清楚了的", under: m13, duty: "查发票与月度报表")
        check(bare13.ok == false && bare13.why == .workerWithoutDuty
              && !store.scheduledTasks.contains { $0.name == "没写职责的" }
              && filled13.ok && filled13.why == nil
              && store.scheduledTasks.contains { $0.name == "第十三支队" },
              "T-TEAM ㉛(doc P4)worker 职责必填: 没填**域层就拒**、库里没长出行(只在表单拦 ="
              + " 导入与批量编辑能造出一个选不出来的人); 补上就过; 队长选填"
              + " (实测 why=\(String(describing: bare13.why)) ok=\(bare13.ok)"
              + " / 补齐后=\(filled13.ok))")

        // ══ ㉜（doc P4）列表行: 平铺成一行时认得出谁是队长、谁是谁的人 ═══════════
        // 这是 P4 唯一能自动验的那一半（视图层没有门）: 措辞被抽成 `TeamRowText` 的纯函数,
        // 于是"worker 不写周期""孤儿写未归属""竖条只给队长"三件事都点得到。
        let lead13 = task(m13)!
        let worker13 = store.scheduledTasks.first { $0.name == "写清楚了的" }!
        var orphan13 = worker13
        orphan13.parentId = UUID()                    // main 被删之后留下的悬挂值
        var cron13 = lead13
        cron13.kind = .execute                        // 同一条任务换个档, 只借字段
        let lineLead = TeamRowText.identityLine(lead13,
                                                workers: store.scheduler.workerCount(of: lead13.id),
                                                parentName: nil)
        let lineWorker = TeamRowText.identityLine(worker13, workers: 0, parentName: lead13.name)
        let lineOrphan = TeamRowText.identityLine(orphan13, workers: 0, parentName: nil)
        // ⚠️ 人数只判"有这一格"，不判具体几: 具体那个数归 `workerCount`（列表直接用它），
        // 在这里把数字写死会让本条的红色**依赖 ㉛ 的夹具**（实测过: 职责那道判一去掉，
        // 多长出来的那个 worker 会把这里一起染红，而它本身没有错）。
        // ⚠️ 界面词（2026-11-25 boss 定）: `管理` / `执行` 是两个身份在列表行上的短形式。
        // 这里判的是"认得出谁是队长、谁是谁的人"，所以只认这两枚**短标记**，不认完整名字
        // （`助理（管理）`那是菜单与身份胶囊的写法，240pt 的行里放不下）。
        check(lineLead.contains("管理") && lineLead.contains(" 个助理")
              && lineWorker.hasPrefix("执行") && lineWorker.contains("归 \(lead13.name)")
              // worker 在 tick / 漏跑 / 补跑三处都被排除了 ⇒ cron 对它是占位值,
              // 写出来就是承诺一件永远不会发生的事。
              && !lineWorker.contains("每天")
              && lineOrphan.contains("未归属")
              && TeamRowText.isTeamLead(lead13)
              && !TeamRowText.isTeamLead(worker13)
              // Cron 档在存储上也是 main, 但它在队伍系统外面 —— 竖条给它就等于把
              // "这里有个队长"说给每一条 Cron 任务听。
              && !TeamRowText.isTeamLead(cron13),
              "T-TEAM ㉜(doc P4)列表行: 执行助理独立一行, 靠「归 X」认人(没有归属就写「未归属」);"
              + " 执行助理不写周期; 3px 竖条只给管理助理(\(lineLead) / \(lineWorker) / \(lineOrphan))")

        // ══ ㉝（doc P4）五档状态: 界面版四档各自说得清，「等回执」**不折叠** ═══════
        // 注入面把 `.awaiting` 说成"空闲"（能不能派的角度它确实闲着）; 界面上它必须说出来,
        // 否则"有一张单等我处理"只能靠翻回执才知道。
        let now33 = Date()
        let sRun33 = TeamRowText.stateWord(.running(since: now33.addingTimeInterval(-3 * 60)), now: now33)
        let sQueue33 = TeamRowText.stateWord(.queued(at: now33.addingTimeInterval(600)), now: now33)
        let sAwait33 = TeamRowText.stateWord(.awaiting(since: now33.addingTimeInterval(-5 * 60)), now: now33)
        let sIdle33 = TeamRowText.stateWord(.idle(lastActive: now33.addingTimeInterval(-3 * 86_400)), now: now33)
        check(sRun33 == "在跑 3 分钟" && sQueue33.hasPrefix("已排上 ")
              && sAwait33 == "等回执 5 分钟" && sIdle33 == "空闲 3 天"
              && TeamRowText.stateWord(.idle(lastActive: nil), now: now33) == "空闲"
              && TeamRowText.stateWord(.disabled, now: now33) == "已停用",
              "T-TEAM ㉝(doc P4)五档状态(界面版): 在跑 N 分钟 / 已排上 HH:mm / 等回执 N 分钟 /"
              + " 空闲 [N 天] / 已停用 —— 与注入面**同一判据**(`TeamState.of`)、措辞各写各的"
              + " (\(sRun33) / \(sQueue33) / \(sAwait33) / \(sIdle33))")

        // ══ ㉞（doc P5）团队页的范围: 全部 / 一支队 / 未归属 ═══════════════════
        // 泳道按状态分列之后，"这个人属于哪个范围"就只剩入口那道过滤在管 —— 三条各有独立的坏法:
        // 全部漏人（有的行哪一列都不进）/ 一支队不含队长本人（左侧写「4」而泳道里只有 3 张卡）/
        // 未归属把正常 worker 也吞进去（残队吞掉整队，而队长还在，于是"他手下没人"）。
        var orphan34 = ScheduledTask(id: UUID(), name: "孤儿", prompt: "按派活单干",
                                     cron: "0 3 * * *", projectId: projId, continuous: false)
        orphan34.kind = .assistant
        orphan34.role = .worker
        orphan34.parentId = UUID()               // main 被删之后留下的悬挂值
        orphan34.description = "查发票"
        let roster34 = [lead13, worker13, orphan34]
        let pAll34 = TeamBoardText.people(.all, all: roster34)
        let pTeam34 = TeamBoardText.people(.team(lead13.id), all: roster34)
        let pOrph34 = TeamBoardText.people(.orphans, all: roster34)
        check(pAll34.count == roster34.count
              && pTeam34.contains { $0.id == lead13.id }
              && pTeam34.contains { $0.id == worker13.id }
              && !pTeam34.contains { $0.id == orphan34.id }
              && pOrph34.map(\.id) == [orphan34.id],
              "T-TEAM ㉞(doc P5)团队页范围: 全部不漏人; 一支队**含队长本人**"
              + "(少了它, 左侧写「4」而泳道里只有 3 张卡); 未归属只装 parent 悬空/为空的 worker"
              + " (实测 全部 \(pAll34.count) / 本队 \(pTeam34.count) / 未归属 \(pOrph34.count))")

        // ══ ㉟（doc P5）列内排序: 不是按名字, 是按「最该被我看见的」 ════════════
        // 五档的键各不相同（起跑/到点/交活/最后动过），但都指向同一句人话。这条塌了的后果
        // 不是"顺序难看": 「三天没派过活」这条信息**只靠排序露面**，顺序一错它就沉底了。
        let now35 = Date()
        func person35(_ name: String, age: TimeInterval) -> ScheduledTask {
            var t = ScheduledTask(id: UUID(), name: name, prompt: "p", cron: "0 3 * * *",
                                  projectId: projId, continuous: false)
            t.kind = .assistant
            t.role = .worker
            t.description = "d"
            t.createdAt = now35.addingTimeInterval(age)   // 同键时的 tiebreaker
            return t
        }
        let rA35 = person35("A", age: -60), rB35 = person35("B", age: -120), rC35 = person35("C", age: -180)
        let runOrder35 = TeamBoardText.order([rA35, rB35, rC35], states: [
            rA35.id: .running(since: now35.addingTimeInterval(-5 * 60)),
            rB35.id: .running(since: now35.addingTimeInterval(-1 * 60)),
            rC35.id: .running(since: now35.addingTimeInterval(-30 * 60)),
        ])
        let qA35 = person35("Q1", age: -60), qB35 = person35("Q2", age: -120)
        let queuedOrder35 = TeamBoardText.order([qA35, qB35], states: [
            qA35.id: .queued(at: now35.addingTimeInterval(600)),
            qB35.id: .queued(at: now35.addingTimeInterval(120)),
        ])
        let aA35 = person35("W1", age: -60), aB35 = person35("W2", age: -120)
        let awaitOrder35 = TeamBoardText.order([aA35, aB35], states: [
            aA35.id: .awaiting(since: now35.addingTimeInterval(-2 * 60)),
            aB35.id: .awaiting(since: now35.addingTimeInterval(-20 * 60)),
        ])
        let iA35 = person35("I1", age: -60), iB35 = person35("I2", age: -120)
        let iC35 = person35("I3", age: -180)
        let idleOrder35 = TeamBoardText.order([iA35, iB35, iC35], states: [
            iA35.id: .idle(lastActive: now35.addingTimeInterval(-3_600)),
            iB35.id: .idle(lastActive: now35.addingTimeInterval(-10 * 86_400)),
            iC35.id: .idle(lastActive: nil),          // 从没跑过 = 最久没动 ⇒ 排最前
        ])
        let dA35 = person35("D1", age: -60), dB35 = person35("D2", age: -120)
        let offOrder35 = TeamBoardText.order([dA35, dB35], states: [
            dA35.id: .disabled, dB35.id: .disabled,
        ])
        // **档位是第一级键**（2026-11-27 泳道退役后新加的）: 混着喂进去，出来的次序必须是
        // 在跑 → 已排上 → 等回执 → 空闲 → 停用。泳道时代这件事由"人站在哪一列"物理保证，
        // 现在列没了，只能靠排序 —— 所以这条必须单独钉，否则同一组里"停用的排在在跑的前面"
        // 也没有任何东西会红。
        var all35: [UUID: TeamState] = [:]
        all35[rA35.id] = .running(since: now35.addingTimeInterval(-5 * 60))
        all35[qA35.id] = .queued(at: now35.addingTimeInterval(600))
        all35[aA35.id] = .awaiting(since: now35.addingTimeInterval(-2 * 60))
        all35[iA35.id] = .idle(lastActive: now35.addingTimeInterval(-3_600))
        all35[dA35.id] = .disabled
        let mixed35 = TeamBoardText.order([dA35, iA35, aA35, qA35, rA35], states: all35)
        check(runOrder35.map(\.name) == ["C", "A", "B"]        // 跑得久的浮上来
              && queuedOrder35.map(\.name) == ["Q2", "Q1"]      // 最快起跑的在上
              && awaitOrder35.map(\.name) == ["W2", "W1"]       // 等最久的在上
              && idleOrder35.map(\.name) == ["I3", "I2", "I1"]  // 最久没动的在上（nil = 从没跑过 ⇒ 最前）
              && offOrder35.map(\.name) == ["D2", "D1"]         // 停用没有停用时刻 ⇒ 按建人顺序（D2 建得早）
              // 混排: 喂进去的次序是 停用/空闲/等回执/已排上/在跑（故意的倒序），
              // 出来必须正过来 —— 这一条要是只靠"各档内部自己排"，永远会绿。
              && mixed35.map(\.name) == ["A", "Q1", "W1", "I1", "D1"],
              "T-TEAM ㉟(P5 定稿)组内排序=最该被看见的在上: **档位是第一级键**"
              + "(在跑→已排上→等回执→空闲→停用, 泳道退役后由排序保证, 原来由列位置保证);"
              + " 同档内: 在跑(跑得久)/已排上(到点早)/等回执(等得久)/空闲(最久没动, `nil` 最前)"
              + "/停用(无停用时刻 ⇒ 按建人顺序); 同键按 createdAt(tiebreaker 一漏, 同键两张卡每 tick 换位)"
              + " (实测 \(runOrder35.map(\.name)) / \(queuedOrder35.map(\.name))"
              + " / \(awaitOrder35.map(\.name)) / \(idleOrder35.map(\.name))"
              + " / 混排 \(mixed35.map(\.name)))")

        // ══ ㊱（2026-12-02）**已删**: 原来钉"一行摆几张 200pt 的卡"（`cardColumns`）══
        // 卡片墙随 2026-12-02 的单行泳道一起退役，那个函数也删了 —— 留着这条断言就是
        // 本仓明确点过名的「只有冒烟在守的死代码: 断言恒绿，界面根本没画」。
        // 现在的版式没有"摆几张"这回事: 泳道是固定 4×2 个坑，名单是一行一个人。

        // ══ ㊶（P5 定稿）卡片三格数字与台账的退役 ══════════════════════════════
        // 2026-11-27 boss:「台账计算有点麻烦，能不能换成别的可以从 db 获取的指标」
        // ⇒ 第三格从「台账 · 验收 7/9」换成「交活」（`agent_delegations` 里 status='done' 的条数）。
        // 这条钉的是**格式化档位**（一个独立失败模式: 换档位写错，数字就从小变大或从大变小）:
        // 卡宽只有 200，三格并排每格约 58pt ⇒ 七位数会撑破格子并把邻格挤歪。
        // ⚠️ `0 → "—"` 与 `done → "—"` 是**同一条判据的另一面**（没发生过 ≠ 结果是 0），并在这里。
        let tokLabel = [TeamBoardText.tokenLabel(0), TeamBoardText.tokenLabel(860),
                        TeamBoardText.tokenLabel(1_200), TeamBoardText.tokenLabel(41_200),
                        TeamBoardText.tokenLabel(1_500_000)]
        var doneStat = TeamCardStat()
        let doneZero = doneStat.doneLabel
        doneStat.doneDelegations = 7
        check(tokLabel == ["—", "860", "1.20k", "41.2k", "1.5m"]
              && doneZero == "—" && doneStat.doneLabel == "7",
              "T-TEAM ㊶(P5 定稿)卡片三格: token 按量级换档(0⇒—, 860⇒860, 1200⇒1.20k,"
              + " 41200⇒41.2k, 1500000⇒1.5m)、交活 0⇒— / 7⇒7;"
              + " **第三格已从「台账」换成「交活」**（台账要每人读一次交接文件 + parse，"
              + " 是这一页唯一碰文件系统的地方 ⇒ 三格现在全是 db 聚合）"
              + " (实测 \(tokLabel) / \(doneZero) / \(doneStat.doneLabel))")

        // ══ ㊷（2026-11-27）头像：内置 10 个 emoji，显式优先、组内不重复、与数组顺序无关 ══
        // boss 现场: 助理全叫「助理 X」⇒ 名字首字恒是"助"，三张卡长得一模一样。
        // ⚠️ 这一组判的是**分配算法**（`TeamAvatar.assign`），不是"画出来了没有" ——
        //    算法错了的症状很轻（两张一样的脸），但根因是"某个键用了容器里的位置"或
        //    "用了 hashValue"，两者都不会崩、不会报错，只会静默换脸。
        func person(_ name: String, _ at: TimeInterval, avatar: String? = nil) -> ScheduledTask {
            var t = ScheduledTask(id: UUID(), name: name, prompt: "", cron: "0 9 * * *",
                                  projectId: nil, continuous: false)
            t.createdAt = Date(timeIntervalSince1970: at)
            t.avatar = avatar
            return t
        }
        let ten = (0..<10).map { person("助理\($0)", Double($0)) }
        let tenMap = TeamAvatar.assign(ten)
        let tenFaces = ten.compactMap { tenMap[$0.id] }
        check(TeamAvatar.all.count == 10 && Set(TeamAvatar.all).count == 10
              && tenFaces.count == 10 && Set(tenFaces).count == 10,
              "T-TEAM ㊷头像: 内置正好 10 个且互不相同; **10 个人的组内头像两两不同**"
              + " (越界就顺延而不是撞在一起) (实测 \(tenFaces))")

        // 显式设置优先，且自动的让路 —— 否则"我亲手选了 🐧，它却显示成别的"。
        //
        // ⚠️ **人数必须 ≤ 9**（表只有 10 张脸，钉住一张就剩 9 张）。第一版拿 `ten`（10 个）
        //    再钉一个 ⇒ 11 个人抢 10 张脸，**必然有一张重脸**，断言时红时绿 ——
        //    UUID 是随机的，撞不撞全看运气（2026-11-27 实测翻红：🐧 出现 2 次）。
        //    那是判据写错了，不是算法错了：`assign` 的契约本来就只保证 ≤ 张数时互不相同。
        let six = Array(ten.prefix(6))
        let pinned = person("钉住的", 99, avatar: "🐧")
        let pinnedMap = TeamAvatar.assign(six + [pinned])
        let pinnedAutos = six.compactMap { pinnedMap[$0.id] }
        check(pinnedMap[pinned.id] == "🐧"
              && pinnedMap.values.filter { $0 == "🐧" }.count == 1
              && pinnedAutos.count == 6 && Set(pinnedAutos).count == 6
              // 单张那条路（检查器 / 不在组里）也要认显式值，否则"卡片上是企鹅、检查器里是别的"。
              && TeamAvatar.of(pinned) == "🐧",
              "T-TEAM ㊷头像: 显式设置的那张必须归它, 且自动分配的**不许再撞上去**"
              + " (实测 \(pinnedMap[pinned.id] ?? "nil"), 🐧 出现 "
              + "\(pinnedMap.values.filter { $0 == "🐧" }.count) 次 / 自动 \(pinnedAutos))")

        // 与**数组顺序**无关 —— 团队页那份 `order(_:)` 是按状态排的：
        // 拿它分配的话，"谁在跑"会改变"谁是猫"，而人靠图案认人，图案不许跟着状态跑。
        //
        // ⚠️ 这条**测不出**"用了 hashValue"：Hashable 的随机种子是**每进程一次**的，
        //    同进程内 `hashValue` 稳定，所以单次冒烟永远绿。那半全靠 `TeamAvatar.seed`
        //    上的注释禁止 + 代码评审 —— 别在这里假装守住它。
        //    能守的是"输入顺序不许影响结果"，以及 seed 落在合法区间（防越界崩溃）。
        let reversedMap = TeamAvatar.assign(ten.reversed())
        check(ten.allSatisfy { tenMap[$0.id] == reversedMap[$0.id] }
              && ten.allSatisfy { (0..<TeamAvatar.all.count).contains(TeamAvatar.seed(for: $0.id)) },
              "T-TEAM ㊷头像: 换输入顺序不许换脸 "
              + "(分配只许读任务自己的 id, 不许读它在数组里排第几), seed 必须落在表内")

        // 脏值（老库手改 / 以后删掉某个图案）⇒ 当没设过、回落自动，**不许崩也不许留空**。
        let dirty = person("脏的", 50, avatar: "🦄")
        let dirtyFace = TeamAvatar.assign([dirty])[dirty.id]
        check(dirtyFace != nil && TeamAvatar.isBuiltIn(dirtyFace ?? "")
              && !TeamAvatar.isBuiltIn("🦄"),
              "T-TEAM ㊷头像: 库里存了不认识的图案(🦄)时回落自动分配, 不崩、不留空"
              + " (实测 \(dirtyFace ?? "nil"))")


        // ══ ㊲（2026-12-02）名单第②栏: 切法 + 时长 + 「卡住」 ══════════════════════
        // boss: 「正在干嘛和职责要设置显示的长度上限，超过了就是 xxxx……」⇒ 最初按 14 / 20 个字。
        //
        // ⚠️ 2026-12-02 第三轮改成**按宽度**（`doingDutyLine`）: 字数与可用宽度无关，
        //    于是宽窗口下白白浪费、窄窗口下又得靠 `lineLimit` 二次截；而且同样 279pt，
        //    中文放得下 24 个字、`Web Search, Compute` 放得下 40 多。字数上限**只剩首帧兜底**
        //    （`in: nil`，还没量到内容宽），所以那两条断言守的是"兜底不许是空、也不许是无穷"。
        //
        // 四个点四个独立的失败模式，缺一个就有一条能悄悄坏的路径:
        //   ① **恰好等于上限** ⇒ 不许截（判据是 `>` 而不是 `>=`，写反了每行末尾都多一个 …）
        //   ② **超一个字** ⇒ 截到 max-1 再补 …（**可见长度仍是 max**，不是 max+1）
        //   ③ **按 `Character` 数** ⇒ emoji 算一个字（按 utf8/utf16 数会把一个 🐱 算成四五个）
        //   ④ **`max <= 1`** ⇒ 只留一个 …（返回空串会让那一格读成"这个人没有数据"）
        let capDoing = Tune.teamLaneDoingMaxChars
        let clipExact = TeamBoardText.clipped(String(repeating: "字", count: capDoing), max: capDoing)
        let clipOver = TeamBoardText.clipped(String(repeating: "字", count: capDoing + 1), max: capDoing)
        let clipEmoji = TeamBoardText.clipped(String(repeating: "🐱", count: capDoing + 1), max: capDoing)
        let clipEmpty = TeamBoardText.clipped("", max: capDoing)
        let clipTiny = TeamBoardText.clipped("很长的一句话", max: 1)
        // 时长的**进位点**是整跨 60 分 / 24 时 —— 59 分要写「59 分钟」，写「1 小时」会让人
        // 以为已经过了一个整点（与「59.9 秒不许提前跳 1:00」同族的判据）。
        // 「一天以内的空闲」不报时长: "空闲 0 天"是噪音（这条与 `stateWord` 同源）。
        let ageRun59 = TeamBoardText.ageWord(.running(since: now35.addingTimeInterval(-59 * 60)), now: now35)
        let ageRun60 = TeamBoardText.ageWord(.running(since: now35.addingTimeInterval(-60 * 60)), now: now35)
        let ageRun23h = TeamBoardText.ageWord(.running(since: now35.addingTimeInterval(-23 * 3600)), now: now35)
        let ageQueued = TeamBoardText.ageWord(.queued(at: now35), now: now35)
        let ageOff = TeamBoardText.ageWord(.disabled, now: now35)
        let ageIdleShort = TeamBoardText.ageWord(.idle(lastActive: now35.addingTimeInterval(-23 * 3600)), now: now35)
        let ageIdleLong = TeamBoardText.ageWord(.idle(lastActive: now35.addingTimeInterval(-25 * 3600)), now: now35)
        let ageRunUnknown = TeamBoardText.ageWord(.running(since: nil), now: now35)
        // 「卡住」= 等回执**且**等过阈值。在跑五天也不算 —— 那是慢，不是事故。
        let stuck23 = TeamBoardText.isStuck(.awaiting(since: now35.addingTimeInterval(-23 * 3600)),
                                            now: now35, thresholdHours: Tune.teamLaneStuckHours)
        let stuck25 = TeamBoardText.isStuck(.awaiting(since: now35.addingTimeInterval(-25 * 3600)),
                                            now: now35, thresholdHours: Tune.teamLaneStuckHours)
        let stuckRunning = TeamBoardText.isStuck(.running(since: now35.addingTimeInterval(-5 * 86_400)),
                                                 now: now35, thresholdHours: Tune.teamLaneStuckHours)
        // ⑤ 第②栏的**切法**：按**宽度**分，一行最多一个省略号（2026-12-02 第三轮）。
        //
        // 判据用**真宽度账**（内容 797 = 窗 1053 − 侧栏 256）与**真文案**: 同一句话在窄档
        // 只留「正在干」、在宽档两段都在 —— 两档结论必须不同，否则这个函数是恒真的（假门）。
        //
        // ⭐ 第三条（`idle`）是 boss 截图那个 bug 的判据: 「正在干」为空时职责**按宽度吃满整列**。
        //    改前它被 `teamLaneDutyMaxChars = 20` 砍死，487pt 的列里只写 255pt，
        //    右边空着 232pt —— 用户看到的就是"这行断了、后面一片空白"。
        //    现在整段 34 个字在 506pt 里**一个省略号都没有**，而旧上限 20 会砍掉 14 个字。
        // ⚠️ 这里喂的是**固定列宽**，不从 `columnTwoWidth` 推 —— 后者随布局变
        //    （2026-12-03 名单行加了行首头像与角色列，窄档从 279 掉到 209pt），而这一格测的是
        //    `doingDutyLine` 的**切法**，不是"某个窗口下第②列有多宽"。两者混在一起的话，
        //    每次调版式都要回来改这一格，而改的却是别人的判据。
        //
        // ⚠️ 但**窄档不能写死 pt 数** —— 它和字号是一对。2026-12-07 撞的正是这个:
        //    `teamLaneBodySize` 11.5 → 11 之后，那 25 个字实测只有 **281pt**，只比写死的
        //    280 多 1pt ⇒ 「必须截」变成「差 1pt 没截」⇒ 红在"改字号"上，报出来的却是这一格。
        //    ⇒ 窄档由**当前字号量出来**再砍两个字: 那一段自己就装不下，"整段放行"不成立。
        //       宽档仍留固定 560 —— 34 字 + 8 字 + 分隔约 480pt，还剩 80pt 富余，字号再降也够。
        let colWide: CGFloat = 560
        // 第②列**随内容宽线性变化**（其余各项都是定宽）—— 这一条管的是 `columnTwoWidth`
        // 本身：公式里一旦混进"按内容宽的比例"，或者漏减了某一列（常量的加减不影响差值，
        // 漏掉一个**跟随 contentWidth 的项**才会），差值就不再是 227。
        let colDelta = TeamBoardText.columnTwoWidth(contentWidth: 1024,
                                                    nameColumnWidth: Tune.teamLaneNameMinWidth)
            - TeamBoardText.columnTwoWidth(contentWidth: 797,
                                           nameColumnWidth: Tune.teamLaneNameMinWidth)
        let rainDoing = "要你定：配色对不上怎么办，是先改设计稿还是先改代码"
        let zheDoing = "改登录页的空态文案"
        let dutyShort = "配色与暗色两套板"
        // 窄档 = 「正在干」那一段整宽再砍两个字（按当前字号量，不是写死的 pt）。
        let colNarrow = TeamBoardText.lineWidth(rainDoing) - Tune.teamLaneBodySize * 2
        let narrow = TeamBoardText.doingDutyLine(doing: rainDoing, duty: dutyShort, in: colNarrow)
        let wide = TeamBoardText.doingDutyLine(doing: rainDoing, duty: dutyShort, in: colWide)
        let short = TeamBoardText.doingDutyLine(doing: zheDoing, duty: dutyShort, in: colNarrow)
        let idleDuty = "管理助理，负责合理调度手下的执行助理干活，并汇总每日结论交给老板过目"
        let idle = TeamBoardText.doingDutyLine(doing: "", duty: idleDuty, in: colWide)
        // 短「正在干」+ 长职责 ⇒ 只截职责那一段（这是"一行最多一个省略号"的另一半）
        let shortLong = TeamBoardText.doingDutyLine(doing: zheDoing, duty: idleDuty, in: colNarrow)
        let zeroCol = TeamBoardText.doingDutyLine(doing: rainDoing, duty: dutyShort, in: 0)
        // 首帧（还没量到内容宽）: 退回**字数上限**。两条都要 —— 短职责**原样通过**（不许加 …），
        // 长职责**被砍到 20 字并补 …**。只断言后者会漏掉"上限变成了恒截"。
        let noWidth = TeamBoardText.doingDutyLine(doing: rainDoing, duty: dutyShort, in: nil)
        let noWidthLong = TeamBoardText.doingDutyLine(doing: rainDoing, duty: idleDuty, in: nil)
        check(clipExact.count == capDoing && !clipExact.hasSuffix("…")
              && clipOver.count == capDoing && clipOver.hasSuffix("…")
              && clipEmoji.count == capDoing && clipEmoji.hasSuffix("…")
              && clipEmpty.isEmpty && clipTiny == "…"
              && ageRun59 == "59 分钟" && ageRun60 == "1 小时" && ageRun23h == "23 小时"
              && ageQueued == nil && ageOff == nil && ageIdleShort == nil
              && ageIdleLong == "1 天" && ageRunUnknown == nil
              && !stuck23 && stuck25 && !stuckRunning
              && Tune.teamLaneDoingMaxChars == 14 && Tune.teamLaneDutyMaxChars == 20
              && colDelta == 227
              // 窄档: 「正在干」自己就超宽 ⇒ 只截它，职责让位（一个省略号）
              && narrow.doing.hasSuffix("…") && narrow.duty.isEmpty
              // 宽档: 两段都放得下 ⇒ 都不带省略号
              && wide.doing == rainDoing && wide.duty == dutyShort
              // 窄档但两段都短 ⇒ 一个字都不许截（"按宽度"不等于"一律截一点"）
              && short.doing == zheDoing && short.duty == dutyShort
              // 窄档 + 短「正在干」+ 长职责 ⇒ 只截职责，而且只有一个省略号
              && shortLong.doing == zheDoing && shortLong.duty.hasSuffix("…")
              && shortLong.duty.count < idleDuty.count && !shortLong.doing.hasSuffix("…")
              // ⭐ 截图那个 bug: 没有「正在干」时职责吃满整列（34 字全画，旧上限 20 会砍掉 14 个）
              && idle.duty == idleDuty && idle.duty.count > Tune.teamLaneDutyMaxChars
              && zeroCol.duty.isEmpty
              // 首帧兜底: 字数是上限而不是恒截 —— 短的照原样、长的砍到 20 补 …
              && noWidth.doing.count == capDoing && noWidth.duty == dutyShort
              && noWidthLong.doing.count == capDoing
              && noWidthLong.duty.count == Tune.teamLaneDutyMaxChars
              && noWidthLong.duty.hasSuffix("…"),
              "T-TEAM ㊲(2026-12-02)名单第②栏: 首帧兜底 \(capDoing)/\(Tune.teamLaneDutyMaxChars) 字,"
              + " 量到宽之后按宽度分"
              + " (恰好等于上限不截 / 超一个字截到 max-1 补 … / 按 Character 数所以 🐱 算一个字"
              + " / max≤1 只留 …) — 实测 \(clipExact.count) / \(clipOver.count) / \(clipEmoji.count)"
              + " / \(clipEmpty.isEmpty ? "空" : clipEmpty) / \(clipTiny);"
              + " 时长进位点=整跨 60 分·24 时(59 分不写「1 小时」), 一天内的空闲不报时长;"
              + " 卡住只判等回执(23h 不算 / 25h 算 / 在跑 5 天不算)"
              + " (实测 \(ageRun59 ?? "nil") / \(ageRun60 ?? "nil") / \(ageRun23h ?? "nil")"
              + " / \(ageQueued ?? "nil") / \(ageIdleLong ?? "nil")"
              + " / 卡住 \(stuck23)/\(stuck25)/\(stuckRunning));"
              + " 第②列窄档 \(Int(colNarrow))pt 宽档 \(Int(colWide))pt, 一行最多一个省略号:"
              + " 窄档只截「正在干」\(narrow.doing.count)/\(narrow.duty.count)、宽档两段都在"
              + " \(wide.doing.count)/\(wide.duty.count)、两段都短就都不截"
              + " \(short.doing.count)/\(short.duty.count)、只截职责那一段"
              + " \(shortLong.doing.count)/\(shortLong.duty.count)、"
              + " 空闲时职责整段画出来 \(idle.duty.count) 字(旧上限 \(Tune.teamLaneDutyMaxChars) 会砍掉"
              + " \(max(0, idle.duty.count - Tune.teamLaneDutyMaxChars)) 个)、"
              + " 零宽 \(zeroCol.duty.count)、首帧短的照原样 \(noWidth.doing.count)/\(noWidth.duty.count)、"
              + "首帧长的砍到 \(noWidthLong.doing.count)/\(noWidthLong.duty.count)")

        // ══ ㊳（2026-11-25）"自己起的那一轮"也算在跑 —— 补的是**没有派活单**的那条路 ══════
        // boss 实机对比: worker 走满 已排上 → 在跑 → 等回执 → 空闲，而 main 的卡一动不动。
        // 根因: 五档判据只读派活单，而 main 永远不会成为单据的 `to`（域层不许派给 main）。
        // 但事实系统里是有的 —— 它那场日志会话在 `runningTurns` 里（派活闸门用的同一个判据）。
        // 真链路那一半（下面最后一条）判的是**起点落库的顺序**: 起点写在 `runningTurns.insert`
        // 之后的话，`didSet` 那一拍算出来是空闲，而下一次刷新要等到收口 ⇒ 整轮都停在空闲上。
        let liveAt38 = now35.addingTimeInterval(-7 * 60)
        var dRun38 = delegate(from: lead13.id, to: worker13.id)
        dRun38.status = .running
        dRun38.startedAt = liveAt38
        var off38 = lead13
        off38.enabled = false
        // 真链路: 一场助理日志会话起跑 ⇒ 团队页这一刻就该翻到「在跑」（不等收口）
        let log38 = UUID()
        store.scheduler.bindLogSession(taskId: lead13.id, logId: log38)
        store.beginTurn(sid: log38, prompt: "安排一下今天", ephemeral: false, cwd: nil,
                        unattended: false)
        let start38 = store.turnStartedAt(sessionId: log38)
        let wired38 = store.scheduler.teamState(of: lead13.id)
        check(TeamState.of(lead13, busy: [:], awaiting: nil, live: liveAt38)
                == .running(since: liveAt38)
              // 单据优先: worker 被派活时"单据在跑"与"它的会话在跑"同时成立 ⇒ 取单据那个准时刻
              // （`started_at` 从认领那一刻算，`live` 只是"这一轮什么时候起的"）。
              && TeamState.of(worker13, busy: [worker13.id: dRun38], awaiting: nil, live: now35)
                == .running(since: liveAt38)
              // 停用压过一切 —— 它就是「派了会被拒」那一档
              && TeamState.of(off38, busy: [:], awaiting: nil, live: liveAt38) == .disabled
              // 没在自己跑 ⇒ 还是空闲（守"别把 live 写成恒真"那一面）
              && TeamState.of(lead13, busy: [:], awaiting: nil, live: nil)
                == .idle(lastActive: lead13.lastRunAt)
              // 真链路(起跑 ⇒ 刷新 ⇒ 翻档), 起点就是 `beginTurn` 记的那个
              && start38 != nil && wired38 == .running(since: start38!),
              "T-TEAM ㊳(2026-11-25)自己那一轮也算在跑: 无派活单 + 会话在跑 ⇒ 在跑(起点 = 起跑时刻);"
              + " 单据在跑时取单据的时刻; 停用压过在跑; 没跑仍是空闲;"
              + " 真起跑一场 ⇒ 团队页当场翻档(实测 \(wired38))")

        // ══ ㊴（2026-11-25）队伍色: 同队同色 / 没有队伍就没色 / **同屏的队两两不同色** ══════
        // boss: 「不同的团队，应该有颜色区分」。判据里**刻意不含**"某队等于某个色" ——
        // 那是配色不是判据，写进去以后加一个颜色就全红。
        // 第一版按 uuid 哈希取模，六色两支队伍有 1/6 概率撞成同色 ⇒ 改成"同屏排位"，
        // 于是"互不相同"本身可以当判据（撞了就是用户提的那件事没做到）。
        let teamIds39 = (0..<5).map { _ in UUID() }
        let ids39 = [lead13.id] + teamIds39
        let map39 = TeamBoardText.tintIndexMap(teamIds: ids39)
        // 六支（色板也是六）⇒ 六个下标两两不同；超过六支才回绕
        let map39Full = TeamBoardText.tintIndexMap(teamIds: (0..<CodexTheme.teamTints.count).map { _ in UUID() })
        let map39More = TeamBoardText.tintIndexMap(
            teamIds: (0..<(CodexTheme.teamTints.count + 3)).map { _ in UUID() })
        check(TeamBoardText.cardTintIndex(worker13, parentIsAlive: true, tintMap: map39)
                == map39[lead13.id]
              && TeamBoardText.cardTintIndex(lead13, parentIsAlive: false, tintMap: map39)
                == map39[lead13.id]
              // 悬挂的 parentId（main 被删）⇒ 没色，与卡片第二行的「未归属」同一个判据
              && TeamBoardText.cardTintIndex(orphan13, parentIsAlive: false, tintMap: map39) == nil
              // **互不相同**: 队伍数没超色板就该一张脸一个色（守"退化成恒 0 / 撞色"两种改法）
              && Set(map39.values).count == min(ids39.count, CodexTheme.teamTints.count)
              && Set(map39Full.values).count == CodexTheme.teamTints.count
              && map39More.values.allSatisfy { (0..<CodexTheme.teamTints.count).contains($0) }
              // 与**传入顺序**无关（看板按创建序排 `mains`，新建一支不该让别人换色）
              && TeamBoardText.tintIndexMap(teamIds: ids39.reversed()) == map39,
              "T-TEAM ㊴(2026-11-25)队伍色: 下属与队长同色、孤儿无色、"
              + " \(ids39.count) 支队伍 \(Set(map39.values).count) 个互不相同的色"
              + "（色板 \(CodexTheme.teamTints.count) 个）、与传入顺序无关")

        // ══ ㊵（2026-11-25）列表行序 + 分组: 队长在前 / 它的人紧跟 / 孤儿原地不动 ══════════
        // boss 实机: 「助理 Main」被它自己的两个 worker 压在下面。源顺序是
        // `created_at DESC`（新的在上），而 **worker 一定比它的队长晚建** ⇒ 必然排在队长上面，
        // 而它头顶那个 `↳` 说的是"我属于上面那个人" ⇒ 读起来是"归上一个队的最后一行"。
        // 与 ㉜（行**措辞**）/ ㉝ 不同: 这条判的是"谁挨着谁"，措辞一个字都不改。
        // 后来又补了第二半（同一件事）: **只排序不画边界**等于瞎认亲 —— 排完之后队尾那条 cron
        // 紧贴着队员，看起来就是这支队的第三个人（boss:「一个 cron 为什么会在客户回访的 team 里面」）。
        // 所以判据落在**组**上: 组边界才是那 3px 竖条能画出来的东西。
        let raw40 = [worker13, orphan13, lead13]      // 源顺序: 两个 worker 都在队长上面
        let ord40 = TeamRowText.listOrder(raw40)
        let groups40 = TeamRowText.listGroups(raw40)
        check(ord40.map(\.id) == [orphan13.id, lead13.id, worker13.id]
              // 不丢不增: 输出必须是输入的**一个排列**（这条守的是"重排顺手吃掉了行"）
              && Set(ord40.map(\.id)) == Set(raw40.map(\.id)) && ord40.count == raw40.count
              // 空表 / 单行不炸（列表空态与只有一个队长时走同一个 ForEach）
              && TeamRowText.listOrder([]).isEmpty
              && TeamRowText.listOrder([lead13]).map(\.id) == [lead13.id]
              // 组: 第一个恒是队长，除非这一组就它自己一行（独行侠 / cron / 孤儿）
              && groups40.allSatisfy { g in !g.isEmpty && (g.count == 1 || TeamRowText.isTeamLead(g[0])) }
              // 队长的组里**只有他自己的人**，且都在他后面 —— 竖条画的就是这一段
              && groups40.contains { $0.first?.id == lead13.id && $0.dropFirst().map(\.id) == [worker13.id] }
              // 平铺回来必须与 `listOrder` 逐位相同（两个入口、一份判据，不许分叉）
              && groups40.flatMap { $0 }.map(\.id) == ord40.map(\.id),
              "T-TEAM ㊵(2026-11-25)列表行序: 队长在前、它的人紧跟其后、孤儿原地不动;"
              + " 分组: 组首是队长、组尾到此为止（实测 \(ord40.map(\.name).joined(separator: " / "))"
              + " · \(groups40.map { $0.count }.map(String.init).joined(separator: "+")) 行/组）")

        // ══ ㊶（2026-12-04）名册折叠: **谁该在折叠态下也露出来** ══════════════════════════
        // boss 定: 名册默认收起，但「等回执 / 卡住 / 没干成」的组必须自己露出来，
        // 而且**只露那几行**。这三条判据以前只活在视图的私有方法里 ⇒ 一条都断言不到，
        // 而"折叠"是这一版最大的行为变化（藏错了 = 该看见的人看不见）。
        //
        // 反例最要紧的是 `.idle` 三否 —— 少这一条，"只要不是空闲就露"也能让上面全绿，
        // 而那等于折叠压根没生效（全组都露 = 没折）。
        func lanePerson(_ name: String, _ stage: TeamStage, _ state: TeamState,
                        stuck: Bool = false, lastFailed: Bool = false) -> TeamLanePerson {
            TeamLanePerson(id: UUID(), name: name, glyph: "🐱", tint: nil, isLead: false,
                           roleText: L("执行"), stage: stage,
                           ageText: TeamBoardText.ageWord(state, now: now35),
                           doing: "", duty: "",
                           stat: TeamCardStat(lastFailed: lastFailed), stuck: stuck)
        }
        let attAwait = TeamAttention.needed(stage: .awaiting, stuck: false, lastFailed: false)
        let attRun = TeamAttention.needed(stage: .running, stuck: false, lastFailed: false)
        let attRunFailed = TeamAttention.needed(stage: .running, stuck: false, lastFailed: true)
        let attIdleStuck = TeamAttention.needed(stage: .idle, stuck: true, lastFailed: false)
        let attIdle = TeamAttention.needed(stage: .idle, stuck: false, lastFailed: false)
        let attOff = TeamAttention.needed(stage: .disabled, stuck: false, lastFailed: false)
        check(attAwait && !attRun && attRunFailed && attIdleStuck && !attIdle && !attOff,
              "T-TEAM ㊶(2026-12-04)折叠判据: 等回执恒露(不必卡住)、在跑不露、"
              + " 上次没干成的在跑要露、卡住的空闲要露、**没在等也没失败的空闲/停用不露**"
              + "（实测 \(attAwait)/\(attRun)/\(attRunFailed)/\(attIdleStuck)/\(attIdle)/\(attOff)"
              + " —— 最后那个 false 是「折叠真的折了」的唯一证据）")

        // ══ ㊷（同学）`visible` / `foldHint`: 挑谁 + 组头说哪句 ══════════════════════════
        let foldGroup = [lanePerson("在跑甲", .running, .running(since: nil)),
                         lanePerson("等我乙", .awaiting, .awaiting(since: now35)),
                         lanePerson("空闲丙", .idle, .idle(lastActive: nil)),
                         lanePerson("失败丁", .running, .running(since: nil), lastFailed: true),
                         lanePerson("停用戊", .disabled, .disabled)]
        let foldClosed = TeamAttention.visible(foldGroup, open: false)
        let foldOpen = TeamAttention.visible(foldGroup, open: true)
        let foldQuiet = TeamAttention.visible([foldGroup[0], foldGroup[2], foldGroup[4]], open: false)
        let hintOpen = TeamAttention.foldHint(open: true, hidden: 3)
        let hintHidden = TeamAttention.foldHint(open: false, hidden: 3)
        let hintNone = TeamAttention.foldHint(open: false, hidden: 0)
        check(foldOpen.map(\.id) == foldGroup.map(\.id)          // 手动展开 ⇒ 原样全给
              // 折叠 ⇒ **原序**只留那两个（顺序不许跟着挑，否则一有状态变化行就跳）
              && foldClosed.map(\.name) == ["等我乙", "失败丁"]
              // 一个都不需要管 ⇒ 空（组头一句「另 N 人」就是它唯一的痕迹）
              && foldQuiet.isEmpty
              && hintOpen == L("收起")
              && hintHidden == String(format: L("另 %lld 人"), 3)
              // 没藏着东西 ⇒ **不画**（写了就是请人去点一个空动作）
              && hintNone.isEmpty,
              "T-TEAM ㊷(2026-12-04)折叠挑行: 展开给全组 \(foldOpen.count) 行、"
              + " 折叠只留 \(foldClosed.map(\.name).joined(separator: "/"))、"
              + " 全都不需要管时 \(foldQuiet.count) 行; 组头三种话「\(hintOpen)」「\(hintHidden)」"
              + " 与空串（\(hintNone.isEmpty ? "空" : hintNone)）")

        // ══ ㊸（2026-12-04）活动流首句: **ASCII 句点不是句末** ═══════════════════════════
        // boss 那张图上的派活单长这样: "跑一遍全量冒烟，重点看团队页与 CLI 两段；跑完把失败项列出来"。
        // 一段话里同时有中文句读与版本号，切法一旦按"任意点号/任意标点"就会把 `0.4.2` 劈成
        // "跑 0" 那种 —— 而流里一行只有这句话，切错了就是那一行的全部内容没了。
        let fsVersion = TeamBoardText.firstSentence("跑 0.4.2 全量冒烟")
        let fsFull = TeamBoardText.firstSentence("跑一遍全量冒烟，重点看团队页；跑完把失败项列出来")
        let fsCn = TeamBoardText.firstSentence("v1.0 发版。然后跑冒烟")
        let fsEn = TeamBoardText.firstSentence("check the build. then ship it")
        let fsComma = TeamBoardText.firstSentence("跑冒烟，重点看团队页")
        let fsLead = TeamBoardText.firstSentence("；以分号开头的一句话")
        let fsLines = TeamBoardText.firstSentence("第一行\n第二行")
        let fsBlank = TeamBoardText.firstSentence("   ")
        check(fsVersion == "跑 0.4.2 全量冒烟"            // ⭐ 版本号里的点不许切
              && fsFull == "跑一遍全量冒烟，重点看团队页"    // 切在「；」，中文逗号不切
              && fsCn == "v1.0 发版"                     // 「。」切、`v1.0` 不切
              && fsEn == "check the build"               // 英文句点 + 空格才切
              && fsComma == "跑冒烟，重点看团队页"          // 只有中文逗号 ⇒ 整句留下
              && fsLead == "；以分号开头的一句话"           // 开头就是分隔符 ⇒ **不许返回空**
              && fsLines == "第一行 第二行"                // 换行压成空格（不留空行）
              && fsBlank.isEmpty,
              "T-TEAM ㊸(2026-12-04)活动流首句: 认 「。」「；」与「. 」, 不认 ASCII 句点/中文逗号"
              + " —— 实测「\(fsVersion)」「\(fsFull)」「\(fsCn)」「\(fsEn)」「\(fsComma)」"
              + "「\(fsLead)」「\(fsLines)」")

        // ══ ㊹（2026-12-04）组头汇总里的「卡住」: 删了顶栏那行之后它必须还在 ══════════════
        // boss: 「删掉…这行后，"卡住"的概念肯定要保留的」。它现在住在组头的 summary 里，
        // 紧跟"等回执 N"（读作子集）。这条守两件事: 有卡住时要写出来、没卡住时**不许**写。
        let secStuck = TeamLaneSection(id: "s1", name: L("组"), people: [
            lanePerson("甲", .awaiting, .awaiting(since: now35), stuck: true),
            lanePerson("乙", .awaiting, .awaiting(since: now35)),
            lanePerson("丙", .idle, .idle(lastActive: nil)),
        ])
        let secCalm = TeamLaneSection(id: "s2", name: L("组"), people: [
            lanePerson("丁", .running, .running(since: nil)),
        ])
        check(secStuck.summary.contains("3 人")
              && secStuck.summary.contains("2 等回执")
              // ⚠️ 是「卡住 1」不是「1 卡住」: 前五档是"N 个哪一档"（计数的分母是五档），
              // 而卡住是**等回执里等过头的那些**（子集），措辞跟着 `AssistantLedger` /
              // 展开面板的台账那两处走（都是「卡住 N」）。写成「1 卡住」会被读成第六档。
              && secStuck.summary.contains("卡住 1")
              && secStuck.summary.contains("1 空闲")
              // 顺序: 「等回执」在「卡住」前面（卡住是它的子集，不许被排到别处去）
              && (secStuck.summary.range(of: "等回执")?.lowerBound ?? secStuck.summary.endIndex)
                 < (secStuck.summary.range(of: "卡住")?.lowerBound ?? secStuck.summary.startIndex)
              && !secCalm.summary.contains("卡住"),      // 没人卡住就一个字都不许出现
              "T-TEAM ㊹(2026-12-04)组头汇总保留「卡住」: 「\(secStuck.summary)」;"
              + " 没人卡住时「\(secCalm.summary)」")

        // ══ ㊺（2026-12-04）折叠状态**要记住**（boss: 「手动展开过的组要记住」）════════════
        // 存的是**展开集**不是折叠集: 存折叠集的话，新加一支队伍会被默认展开，
        // 而这一页的默认是收起。这条守三件: 空集默认全折叠、往返不丢、写盘是排序过的。
        let foldSuite = "mangox.smoke.teamFold"
        if let foldDefaults = UserDefaults(suiteName: foldSuite) {
            foldDefaults.removePersistentDomain(forName: foldSuite)
            let loadEmpty = TeamFoldStore.load(foldDefaults)
            TeamFoldStore.save(["t2", "t1"], foldDefaults)
            let loadBack = TeamFoldStore.load(foldDefaults)
            let written = foldDefaults.stringArray(forKey: TeamFoldStore.key) ?? []
            TeamFoldStore.save(loadBack.subtracting(["t1"]), foldDefaults)
            let loadAfterRemove = TeamFoldStore.load(foldDefaults)
            foldDefaults.removePersistentDomain(forName: foldSuite)
            check(loadEmpty.isEmpty                     // 没存过 ⇒ 全折叠（不是全展开）
                  && loadBack == ["t1", "t2"]
                  && written == ["t1", "t2"]            // 写盘排序过（否则 defaults read 一直在跳）
                  && loadAfterRemove == ["t2"],          // 收起来的那一组真的掉出去了
                  "T-TEAM ㊺(2026-12-04)折叠记住: 初始 \(loadEmpty.count) 组、"
                  + " 存两个读回 \(loadBack.sorted().joined(separator: "+"))、"
                  + " 落盘顺序 \(written.joined(separator: "+"))、收起一组后剩 \(loadAfterRemove.sorted().joined(separator: "+"))")
        } else {
            noteSkip("T-TEAM ㊺ 折叠记住", "这台机器上造不出 UserDefaults suite")
        }

        // ══ ㊻（2026-12-04）泳道画不画头像 —— 只有**停用**不画 ══════════════════════════
        // boss: 「如果空闲状态，一个头像都没有会很奇怪…空闲也显示头像吧，就停用显示数字」。
        // 判据落在 `TeamLaneStyle` 而不是视图私有方法里，就是为了这一格能断言 ——
        // 探针报"每组画几个"用的也是它，两处同源。
        let draws = TeamStage.allCases.map(TeamLaneStyle.drawsAvatars)
        let drawsText = TeamStage.allCases
            .map { "\(TeamBoardText.stageTitle($0))=\(TeamLaneStyle.drawsAvatars($0))" }
            .joined(separator: " ")
        check(draws == [true, true, true, true, false]
              // `allCases` 的顺序就是泳道里从左到右的顺序（视图直接 ForEach 它，没有另一份
              // 顺序表）—— 上面那句数组**按位置**断言，也就是"只有最后一档不画"这件事本身。
              && TeamStage.allCases.count == 5
              // 上限 6（画不下的补 `+N`）。⚠️ 别再断言"几行 / 坑高"—— 2026-12-04 改成
              // 自然流之后没有"行"也没有"坑"了，那两个数已经删掉（留着会变成没人读的常量）。
              && Tune.teamLaneAvatarCap == 6,
              "T-TEAM ㊻(2026-12-04)泳道头像: \(drawsText),"
              + " 每组最多 \(Tune.teamLaneAvatarCap) 个；只有停用只留数字")

        // ══ ㊼（2026-12-04 第三版）事件轴附注: 两种来源各说各的 ═══════════════════════
        // 一行 = 时刻/头像/名字/竖条/标题/**附注**/胶囊（附注与标题同一行，`·` 分隔）。
        // 附注是这一版存在的理由（"为什么没干成 / 这一单干成了什么"）。
        // ⚠️ 只用 `agent_delegations` **已经存着的**两个字段（note / summary）——
        //    「验收 N 项 · 达成 M」要落库快照，boss 2026-12-04 明确这批不做。
        //    这条判据同时守着"别再偷偷把它加回来": 附注里出现「验收」两个字就该红。
        // ⚠️ 也守着"别把判决再补回来"（boss 2026-12-04:「把那个冗余去掉」）:
        //    收成一行之后胶囊就在同一行写着「✕ 没干成」，附注里再补一句「—— 这一件没干成」
        //    就是同一句话说两遍。**这一面由下面的等值断言守**（附注必须`恰好等于` note），
        //    不再另加一条 —— 同一件事实并进一条（run.sh 头 ①）。
        func act(_ kind: TeamActivity.Kind, note: String? = nil,
                 summary: String? = nil) -> TeamActivity {
            TeamActivity(id: UUID(), at: "10:30", whoId: UUID(), who: "甲", goal: "跑全量冒烟",
                         kind: kind, note: note, summary: summary)
        }
        let subFail = TeamActivity.subtitle(act(.failed, note: "模型超时，未重派"))
        let subFailBare = TeamActivity.subtitle(act(.failed))
        let subCancel = TeamActivity.subtitle(act(.cancelled, note: "口径没定，先作废"))
        let subCancelBare = TeamActivity.subtitle(act(.cancelled))
        let subDone = TeamActivity.subtitle(act(.delivered, summary: "三处差异已列明。细节见台账"))
        // 等回执与已交活走**同一条**来源（差别只在胶囊上），所以这里断言两者相等 ——
        // 有人给它俩分叉出两套文案时，这一格会红。
        let subWait = TeamActivity.subtitle(act(.awaiting, summary: "三处差异已列明。细节见台账"))
        let subNothing = TeamActivity.subtitle(act(.delivered))
        let subs = [subFail, subFailBare, subCancel, subCancelBare, subDone, subWait, subNothing]
        check(subFail == "模型超时，未重派"
              // 没留下 note ⇒ **空串**，不硬造"没有留下原因"（胶囊已经说明结局）
              && subFailBare.isEmpty
              // 作废同族: 原文照搬，也不补尾句
              && subCancel == "口径没定，先作废"
              && subCancelBare.isEmpty
              // 已交活 ⇒ 交活时那句结论的**首句**（英文句点后跟空格才算句末，`0.4.2` 不算）
              && subDone == "三处差异已列明"
              && subWait == subDone
              // 什么都没有 ⇒ 空串（不画 `·`、不画空行、也不画占位破折号）
              && subNothing.isEmpty
              // ⭐ 守"别再偷偷把快照加回来": 任何一条都不许出现「验收」
              && !subs.contains { $0.contains(L("验收")) },
              "T-TEAM ㊼(2026-12-04)事件轴附注: 失败「\(subFail)」/ 作废「\(subCancel)」"
              + " / 已交活「\(subDone)」/ 空「\(subNothing.isEmpty ? "空" : subNothing)」"
              + " —— 只用 note/summary, 不碰验收快照（boss: 这批不做）, 也不补判决")

        // ══ ㊽（2026-12-04）【你的长期口径】= 职责说明，投给**助理自己那一轮** ═══════════
        // boss 2026-12-04: 「职责和职责说明有相当多的重复部分，助理自己那一轮其实只需要
        // 带职责说明就好」。所以这一格守三件事:
        //   · 240 字说明真的进了自己那一轮（巡检 / 派活共用 `watchSystemPrompt`，
        //     对话轮是另一条路 `dialoguePrompt`，两条都要到 —— 只到一条就是半个功能）；
        //   · 空说明**整段不出现**（写「（没写说明）」是噪音，还会被读成一份可读的约束）；
        //   · 那 40 字职责**不重复注入**（两段人写的文字本来就重叠，同时给等于让它猜哪份算数）。
        let dutyText = "对账口径"
        let detailText = "差异要列单号与金额；回填先 dim_* 再 fact_*。"
        let dotBlock = SchedulerService.dutyDetailBlock(detailText) ?? ""
        let emptyBlocks = [SchedulerService.dutyDetailBlock(nil),
                           SchedulerService.dutyDetailBlock(""),
                           SchedulerService.dutyDetailBlock("  \n ")].compactMap { $0 }
        let snap3 = WatchSnapshot(outcomes: [])
        let sysWith = SchedulerService.watchSystemPrompt(
            project: nil, goal: "盯着 CI", dutyDetail: detailText, handoff: nil,
            snapshot: snap3, ledgerPath: "/tmp/ledger-p5.md")
        let sysBare = SchedulerService.watchSystemPrompt(
            project: nil, goal: "盯着 CI", handoff: nil,
            snapshot: snap3, ledgerPath: "/tmp/ledger-p5.md")
        // 位置: 排在「上一轮的记忆」之前 —— 它与"我是谁"同层，属于这一轮的判断输入。
        let opsAt = sysWith.range(of: "【你的长期口径】")?.lowerBound
        let handoffAt = sysWith.range(of: "【上一轮留下的工作日志】")?.lowerBound
        // 对话轮（另一条路，同一个身份 ⇒ 同一份措辞）。
        let svc = SchedulerService()
        let chatSid = UUID()
        var probeW = ScheduledTask(id: UUID(), name: "兵", prompt: "", cron: "",
                                   projectId: nil, continuous: false)
        probeW.kind = .assistant
        probeW.role = .worker
        probeW.parentId = UUID()
        probeW.logSessionId = chatSid
        probeW.description = dutyText
        probeW.descriptionDetail = detailText
        svc.scheduledTasks = [probeW]
        let chatPrompt = svc.assistantChatTurn(for: chatSid)?.prompt ?? ""
        check(emptyBlocks.isEmpty
              && dotBlock.contains("【你的长期口径】") && dotBlock.contains(detailText)
              // 冲突规则必须在段内 —— 没有它，模型拿到验收与口径两份约束只能猜
              && dotBlock.contains("以这一轮的具体要求为准")
              && sysWith.contains(detailText)
              && opsAt != nil && handoffAt != nil && opsAt! < handoffAt!
              // 反向: 不传就没有（守"别改成无条件出现"）
              && !sysBare.contains("【你的长期口径】")
              // 反向: 40 字职责不重复注入
              && !sysWith.contains(dutyText)
              // 对话轮同一条接线
              && chatPrompt.contains("【你的长期口径】") && chatPrompt.contains(detailText),
              "T-TEAM ㊽(2026-12-04)长期口径: 说明进自己那一轮（巡检 \(sysWith.contains(detailText))"
              + " / 对话 \(chatPrompt.contains(detailText))）、空说明不出段 "
              + "\(emptyBlocks.count) 条残留、位置在记忆之前 "
              + "\(opsAt != nil && handoffAt != nil && opsAt! < handoffAt!)、"
              + "40 字职责不重复 \(!sysWith.contains(dutyText))")

        // ══ ㊾（2026-12-07）名册空节合并: **谁进"另外 N 组"那一行** ══════════════════
        // boss 看过 1053 的图: 「名册还是不够紧凑」。量出来组头 129pt、数据行只有 60pt ——
        // 4 个组头里 2 个下面一行都没有（`visible` 只露需要管的，而组头是每节无条件画的）。
        // 判据落在 `rosterPlan`（纯函数）就是为了这一格能断言: 藏错了要么"该看的看不见"，
        // 要么"合并了却打不开"。
        // ⚠️ 三态各守一面，缺一条就漏:
        //    · 需要管的节 ⇒ 留在 rows（否则合并把该看的人一起折走）；
        //    · 一个可见行都没有但**里面有人** ⇒ 进 folded（否则它又变回一个空组头）；
        //    · **一个人都没有**的节 ⇒ 两边都不进（画个空组头只是让页面更长）；
        //    · 手动展开过 ⇒ folded 清空（组头就是唯一的开关，合并后必须还能打开）。
        let secNeeds = TeamLaneSection(id: "need", name: L("组"), people: [
            lanePerson("等我", .awaiting, .awaiting(since: now35)),
            lanePerson("闲人", .idle, .idle(lastActive: nil)),
        ])
        let secQuiet = TeamLaneSection(id: "quiet", name: L("组"), people: [
            lanePerson("在跑甲", .running, .running(since: nil)),
            lanePerson("空闲乙", .idle, .idle(lastActive: nil)),
        ])
        let secVacant = TeamLaneSection(id: "vacant", name: L("组"), people: [])
        let planClosed = TeamBoardText.rosterPlan(sections: [secNeeds, secQuiet, secVacant],
                                                  open: [])
        let planOpened = TeamBoardText.rosterPlan(sections: [secNeeds, secQuiet, secVacant],
                                                  open: ["quiet"])
        let vacantWord = secVacant.people.isEmpty ? "两边都不进" : "漏进来了"
        check(planClosed.rows.map(\.id) == ["need"]
              && planClosed.folded.map(\.id) == ["quiet"]
              // 空组不进任何一边 —— 这是"别再造空组头"的那一半
              && !planClosed.rows.contains { $0.id == "vacant" }
              && !planClosed.folded.contains { $0.id == "vacant" }
              // 展开之后它回到 rows，folded 清空
              && planOpened.rows.map(\.id) == ["need", "quiet"] && planOpened.folded.isEmpty,
              "T-TEAM ㊾(2026-12-07)名册空节合并: 有可见行的 \(planClosed.rows.map(\.id)) / "
              + "折成一行提示的 \(planClosed.folded.map(\.id)) / 空节 \(vacantWord);"
              + " 展开后 rows \(planOpened.rows.map(\.id))、folded \(planOpened.folded.count)")

        // ══ ㊿（2026-12-07）第②列**封顶** —— 同样的宽度账，视图与判据必须同源 ══════════
        // 1680 那张图的问题不是"行太宽"，是**只有中间一块弹性**: 富余全落在它身上，
        // 于是行读成"左边一簇 + 右边一簇，中间一大片"。⇒ 封顶 520，多余的留在行尾。
        // 这条同时守着"封顶有没有把窄窗也一起削掉": 窄窗（797 内容）下 520 根本够不着，
        // 必须**原样**放行 —— 否则 1053 那一档会凭空多出一截截断。
        let capWide = TeamBoardText.columnTwoWidth(contentWidth: 1424, nameColumnWidth: 48)
        let capNarrow = TeamBoardText.columnTwoWidth(contentWidth: 797, nameColumnWidth: 48)
        let rowBlock1 = Tune.teamRowAvatarSize + Tune.teamLaneNameGap + Tune.teamRowRoleWidth
            + Tune.teamLaneNameGap + 48 + Tune.teamLaneNameGap + Tune.teamLanePillWidth
        let capRowWide = rowBlock1 + Tune.teamLaneBlockGap * 2
            + Tune.teamLaneReadoutWidth + capWide
        let availWide = 1424 - Tune.teamBoardHPadding * 2
        check(capWide == Tune.teamLaneColumnTwoMax
              && capNarrow < Tune.teamLaneColumnTwoMax
              // 封顶之后宽窗里整行的内容宽仍然**小于**可用宽 ⇒ 差额留在行尾（不是被吃掉）
              && capRowWide < availWide,
              "T-TEAM ㊿(2026-12-07)第②列封顶 \(Tune.teamLaneColumnTwoMax)pt: "
              + "1680 实测 \(Int(capWide))pt（未封顶时是 830）、1053 实测 \(Int(capNarrow))pt 不受影响;"
              + " 宽窗整行内容 \(Int(capRowWide))pt < 可用 \(Int(availWide))pt"
              + " ⇒ 差额 \(Int(availWide - capRowWide))pt 留在行尾")
    }
}
