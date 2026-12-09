//
//  CaseCompactContext.swift —— 手动压缩上下文（2026-12-09）入口 / 状态机 / 错误文案 / 老库兼容
//
//  为什么单独一个 case（而不是塞进 CaseCompactionBudget）:
//  那一支测的是"pi **发来**压缩成功之后 UI 怎么消费"; 这一支测的是"用户**按下**入口之后
//  到 pi 回话之前的那一段" —— 两个方向，失败模式没有交集（前者是数据落库, 后者是入口守卫
//  与**永久锁死**的风险）。
//
//  ⚠️ 判据的共同前提: **状态先置、命令后发**（`compactContext` 为了消灭"点了没反应"的那一小段，
//     先 `markCompacting` 再下发 `compact`）。所以"`compactingSessions` 有值"**不能**证明
//     命令发出去了 —— 每条都要问 mock 要 `compactCalls` 才算数。
//

import Foundation

extension SmokeMain {
    @MainActor
    static func caseCompactContext() async {
        let dir = fixtureDir("compact")
        let mock = MockTransport()
        let store = ChatStore(transport: mock, dbPath: dir + "/c.db", managedExtensionsDir: dir + "/ext")
        store.newConversation()
        guard let sidA = store.selectedConversationId else {
            check(false, "T-COMPACT 建会话 A"); return
        }

        // ── ① 入口正常路径: 状态 + 命令都要真发生
        check(store.canCompact(sidA), "T-COMPACT ① 空闲会话可压缩")
        store.compactContext()
        check(mock.compactCalls.count == 1 && mock.compactCalls[0] == nil,
              "T-COMPACT ① 点了入口 → **命令真的发出去了** (不是只改了本地状态)")
        check(mock.boundSessionId == sidA,
              "T-COMPACT ① 发命令前先下发会话绑定 (per-turn 架构下不绑就是压 --no-session 空会话)")
        check(store.compactingSessions[sidA] == "manual",
              "T-COMPACT ① 主动入口先按 manual 记 (pi 的 compaction_start 还没到)")
        check(!store.canCompact(sidA), "T-COMPACT ① 压缩中不可再压 (canCompact 关掉)")

        // ── ② 压缩中禁发: 判据在 store 里, 不是"按钮灰了"
        let msgsBefore = store.messages.count
        store.draft = "压缩中还能发吗"
        store.sendDraft()
        check(store.messages.count == msgsBefore,
              "T-COMPACT ② 压缩中 sendDraft 被拦 (消息流不增)")
        check(store.extensionNotice?.text.contains("正在压缩上下文") == true,
              "T-COMPACT ② 拦截要有话说 (静默 return 长得跟按钮坏了没区别)")
        check(store.draft == "压缩中还能发吗",
              "T-COMPACT ② 草稿留着 (拦的是发送, 不是清空用户输入)")

        // ── ③ 按会话记: A 压着, B 照常能干活 (boss 2026-12-09 拍的前提)
        store.newConversation()
        guard let sidB = store.selectedConversationId else {
            check(false, "T-COMPACT 建会话 B"); return
        }
        check(store.compactingSessions[sidA] == "manual",
              "T-COMPACT ③ 切走会话后 A 的压缩态仍在 (按会话记, 不靠单值 runtimePhase)")
        check(store.compactingSessions[sidB] == nil && store.canCompact(sidB),
              "T-COMPACT ③ B 不受牵连, 可以正常压缩/发送")
        // 切回 A: 底栏胶囊要跟着恢复, 否则输入框锁着而底栏一片安静
        store.selectConversation(sidA)
        check(store.runtimePhase == .compacting(reason: "manual"),
              "T-COMPACT ③ 切回 A → runtimePhase 恢复成 compacting (输入框与底栏不会各说各话)")
        store.selectConversation(sidB)
        check(store.runtimePhase == .streaming || store.runtimePhase == .idle,
              "T-COMPACT ③ 切到 B → 底栏不再显示压缩中 (不串台)")

        // ── ④ 老库兼容: 0.4.11 写下的 compaction 行没有 firstKeptEntryID 键
        let msg = ChatMessage(role: .system,
                              content: .compaction(tokensBefore: 100, tokensAfter: 50,
                                                   reason: "manual", firstKeptEntryID: "7b95e443"),
                              timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                              isStreaming: false)
        let newData = (try? JSONEncoder().encode(msg)) ?? Data()
        var obj = (try? JSONSerialization.jsonObject(with: newData)) as? [String: Any] ?? [:]
        var content = obj["content"] as? [String: Any] ?? [:]
        var comp = content["compaction"] as? [String: Any] ?? [:]
        check(comp["firstKeptEntryID"] as? String == "7b95e443",
              "T-COMPACT ④ 新库确实写了切点键 (否则下面那条反例是在验一个不存在的键)")
        comp.removeValue(forKey: "firstKeptEntryID")
        content["compaction"] = comp
        obj["content"] = content
        let oldData = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        guard let decoded = try? JSONDecoder().decode(ChatMessage.self, from: oldData) else {
            check(false, "T-COMPACT ④ 旧行(缺切点键)整条解码失败 —— 老库会打不开"); return
        }
        if case .compaction(let b, let a, let r, let fid) = decoded.content {
            check(b == 100 && a == 50 && r == "manual" && fid == nil,
                  "T-COMPACT ④ 旧行解成 firstKeptEntryID = nil, 数字与 reason 一个不丢")
        } else {
            check(false, "T-COMPACT ④ 旧行解出来不是 compaction")
        }

        // ── ⑤ 收尾三条路: 成功标记 / 失败回执 / 超时兜底 —— 每一条都必须解锁
        store.selectConversation(sidA)
        store.transport(mock, didEmit: .contextCompacted(tokensBefore: 80_000, tokensAfter: 30_000,
                                                        reason: "manual", firstKeptEntryID: nil))
        check(store.compactingSessions[sidA] == nil,
              "T-COMPACT ⑤ 成功的 compression_end → 解锁")
        check(store.canCompact(sidA), "T-COMPACT ⑤ 解锁后可再压")

        store.markCompacting(sidA)
        store.transport(mock, didFailCompaction: "摘要用的模型额度不够了")
        check(store.compactingSessions[sidA] == nil,
              "T-COMPACT ⑤ 失败回执 → 解锁 (失败路径 compaction_end 不带 result ⇒ 不在这里清就永久锁死)")
        check(store.extensionNotice?.isError == true,
              "T-COMPACT ⑤ 失败要说人话且算错误 (不是 info)")

        // 超时兜底: 把 120s 压到毫秒级（`#if SMOKE` 的同一个常量, 生产恒 120）
        ChatStore.watchdogSecondsOverrideForSmoke = 0.05
        store.markCompacting(sidA, reason: "threshold")
        let cleared = await waitUntil({ store.compactingSessions[sidA] == nil }, timeout: 5)
        check(cleared, "T-COMPACT ⑤ 看门狗到点自动解锁 (防永久锁死: compaction_end 丢了, 用户不必重启 App)")
        check(store.extensionNotice?.text.contains("压缩超时") == true,
              "T-COMPACT ⑤ 超时也要说一句 (否则用户只看到输入框自己又能用了)")
        ChatStore.watchdogSecondsOverrideForSmoke = nil

        // 幂等 + 原因更新: 先 manual, 随后 pi 报 threshold ⇒ 文案要跟着真值走
        store.markCompacting(sidA, reason: "manual")
        store.markCompacting(sidA, reason: "threshold")
        check(store.compactingSessions[sidA] == "threshold",
              "T-COMPACT ⑤ 重复进入只更新原因 (不重置、不叠加)")
        store.clearCompacting(sidA)
        store.clearCompacting(sidA)
        check(store.compactingSessions[sidA] == nil, "T-COMPACT ⑤ clearCompacting 幂等")
        check(!store.canCompact(nil), "T-COMPACT ⑤ 没开会话时 canCompact = false (不是「能压」)")

        // ── ⑥ 错误文案: 实测到的三种真串 + 兜底截断
        // 三条原文都是 2026-12-09 在 /tmp 副本上跑出来的（不是编的）。
        check(PiRpcTransport.compactionErrorText("Compaction failed: Already compacted")
                .contains("刚压缩过"),
              "T-COMPACT ⑥ 'Already compacted' → 人话 (不是把 pi 的英文原样甩给用户)")
        check(PiRpcTransport.compactionErrorText("Nothing to compact (session too small)")
                .contains("还太短"),
              "T-COMPACT ⑥ 'Nothing to compact' → 人话")
        check(PiRpcTransport.compactionErrorText(
                #"Summarization failed: 402: {"error":{"type":"insufficient_balance_error"}}"#)
                .contains("额度"),
              "T-COMPACT ⑥ 402 / insufficient_balance → 指向「模型余额」（实测撞过）")
        let longRaw = String(repeating: "x", count: 500)
        check(PiRpcTransport.compactionErrorText(longRaw).count == 200,
              "T-COMPACT ⑥ 没见过的串截断到 200 字 (整段上游 JSON 不许灌进横幅)")
    }
}
