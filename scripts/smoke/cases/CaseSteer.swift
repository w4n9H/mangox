//
//  CaseCompactContext 的姊妹篇：中途插话（pi `steer`）。
//
//  五个分支（都在 /tmp 探针里实测过，2026-12-09）：
//   ① 回合在跑时按回车 ⇒ 走 steer，不建新回合
//   ② 同一批连发两条 ⇒ 合并成一条（`clear_queue` 拿回旧的再拼）
//   ③ 投递回执（`message_start role=user`）⇒ 排队态转正
//   ④ 撤回 ⇒ 气泡与库里一起消失
//   ⑤ 竞态：回合已经结束 ⇒ clear_queue 之后当**正常发送**（不许直接重发，会双份）
//   ⑥ 带附件的既不合并也不给撤（`clear_queue` 不返还图片）
//
//  ⚠️ 「状态」永远不是证据：`pendingSteers` 有值只能说明我们记了，命令发没发要问 mock。
//  ⚠️ 断言一律**按文本/按 id 找**，不用 `messages.last` —— mock 逐字回包，队列尾部随时
//     可能是一条流式 assistant 消息，那不是被测对象。
//

import Foundation

extension SmokeMain {
    /// 某条用户消息（按正文找）。
    @MainActor
    private static func userMessage(_ store: ChatStore, text: String) -> ChatMessage? {
        store.messages.first { m in
            guard m.role == .user, case .text(let s) = m.content else { return false }
            return s == text
        }
    }

    @MainActor
    static func caseSteer() async {
        let dir = fixtureDir("steer")
        let mock = MockTransport()
        let store = ChatStore(transport: mock, dbPath: dir + "/s.db",
                              managedExtensionsDir: dir + "/ext")
        store.newConversation()
        guard let sid = store.selectedConversationId else {
            check(false, "T-STEER 建会话"); return
        }

        // 先让回合真的跑起来（mock 逐字回、18ms/字 ⇒ 同步断言时它一定还在跑）
        store.draft = "第一句：跑一下构建"
        store.sendDraft()
        check(store.runningTurns.contains(sid), "T-STEER 前置：回合在跑")
        check(mock.steerCalls.isEmpty, "T-STEER 前置：正常发送不走 steer")

        // ── ① 回合在跑时按回车 ⇒ 插一句，不建新回合
        store.draft = "补充一：只删 build"
        let turnsBefore = store.runningTurns.count
        store.sendDraft()
        check(mock.steerCalls.count == 1 && mock.steerCalls[0].text == "补充一：只删 build",
              "T-STEER ① 回合在跑 ⇒ 走 steer（不是丢掉、也不是开新回合）")
        check(store.runningTurns.count == turnsBefore && store.runningTurns.contains(sid),
              "T-STEER ① 插话不占新的回合名额")
        check(store.pendingSteers[sid]?.count == 1, "T-STEER ① 按会话记一条排队")
        check(userMessage(store, text: "补充一：只删 build")?.pendingDelivery == true,
              "T-STEER ① 气泡立刻落成「排队中」")
        check(store.draft.isEmpty, "T-STEER ① 发出去就清草稿")

        // ── ② 同一批再来一条 ⇒ 先 clear_queue，拿回旧的再合并重发
        store.draft = "补充二：顺便看下日志"
        store.sendDraft()
        check(mock.clearQueueCalls == 1, "T-STEER ② 合并要先 clear_queue（拿回旧文本）")
        check(mock.steerCalls.count == 1, "T-STEER ② 回执没回来之前不发命令（否则旧那句会被执行两遍）")
        // pi 的回执形状实测: {steering:["原文"], followUp:[]}
        store.transport(mock, didClearSteerQueue: ["补充一：只删 build"], followUp: [], ok: true)
        let merged = "补充一：只删 build\n\n补充二：顺便看下日志"
        check(mock.steerCalls.count == 2 && mock.steerCalls[1].text == merged,
              "T-STEER ② 合并成一条重发（不是两条并排）")
        check(userMessage(store, text: merged) != nil, "T-STEER ② 本地合成一条（正文 = 拼接结果）")
        check(userMessage(store, text: "补充二：顺便看下日志") == nil,
              "T-STEER ② 被合并掉的那条气泡不许留着")
        check(store.pendingSteers[sid]?.first?.text == merged, "T-STEER ② 排队里记的也是合并后的文本")
        let replayedAfterMerge = store.replayMessages(for: sid)
        check(replayedAfterMerge.filter { m in
            if case .text(let s) = m.content { return s == merged }
            return false
        }.count == 1, "T-STEER ② 落库也是**一条**合并文本")
        check(!replayedAfterMerge.contains { m in
            if case .text(let s) = m.content { return s == "补充二：顺便看下日志" }
            return false
        }, "T-STEER ② 库里也不许留尸")

        // ── ③ 投递回执 ⇒ 转正
        store.transport(mock, didEmit: .userMessageDelivered(text: merged))
        check(store.pendingSteers[sid] == nil, "T-STEER ③ 投递回执 → 排队态清掉")
        check(userMessage(store, text: merged)?.pendingDelivery == nil, "T-STEER ③ 气泡转正")
        let replayedDelivered = store.replayMessages(for: sid).first { m in
            if case .text(let s) = m.content { return s == merged }
            return false
        }
        check(replayedDelivered?.pendingDelivery == nil,
              "T-STEER ③ 库里的排队标记也清掉（重启后不会画成「没确认送到」）")

        // ── ④ 撤回 ⇒ 整条消失（内存 + 库）
        store.draft = "补充三：这句我要撤"
        store.sendDraft()
        guard let retractMsg = userMessage(store, text: "补充三：这句我要撤") else {
            check(false, "T-STEER ④ 拿到待撤那条"); return
        }
        check(store.canRetractSteer(retractMsg.id), "T-STEER ④ 无图的排队消息可撤")
        store.retractQueuedSteer(retractMsg.id)
        check(mock.clearQueueCalls == 2, "T-STEER ④ 撤走 clear_queue（不能只改本地状态）")
        store.transport(mock, didClearSteerQueue: ["补充三：这句我要撤"], followUp: [], ok: true)
        check(!store.messages.contains { $0.id == retractMsg.id }, "T-STEER ④ 撤回 = 整条消失（不留灰行）")
        check(!store.replayMessages(for: sid).contains { $0.id == retractMsg.id },
              "T-STEER ④ 库里也删掉 —— 它从没进过上下文")

        // ── ⑤ 来不及撤（已经被取走）⇒ 转正 + 说实话
        store.draft = "补充四：晚了一步"
        store.sendDraft()
        guard let lateMsg = userMessage(store, text: "补充四：晚了一步") else {
            check(false, "T-STEER ⑤ 拿到那条"); return
        }
        store.retractQueuedSteer(lateMsg.id)
        store.transport(mock, didClearSteerQueue: [], followUp: [], ok: true)   // 返回里没有 = 已经送走
        check(store.messages.contains { $0.id == lateMsg.id }, "T-STEER ⑤ 已投递的撤不掉（不能假装撤了）")
        check(store.messages.first(where: { $0.id == lateMsg.id })?.pendingDelivery == nil,
              "T-STEER ⑤ 撤不掉就转正")
        check(store.extensionNotice?.text.contains("撤不回来") == true, "T-STEER ⑤ 要说一句为什么")

        // ── ⑥ 竞态降级（独立 store：那条路径会自己起回合）
        let mock2 = MockTransport()
        let store2 = ChatStore(transport: mock2, dbPath: dir + "/s2.db",
                               managedExtensionsDir: dir + "/ext")
        store2.newConversation()
        guard let sid2 = store2.selectedConversationId else {
            check(false, "T-STEER ⑥ 建会话"); return
        }
        ChatStore.steerRaceCheckOverrideForSmoke = 0.02
        store2.queueSteer(sid: sid2, text: "降级这句", attachments: [], images: [])
        check(await waitUntil { mock2.clearQueueCalls == 1 },
              "T-STEER ⑥ 回合不在跑 ⇒ 先 clear_queue（直接重发会让 pi 把它抽走 ⇒ 执行两遍）")
        store2.transport(mock2, didClearSteerQueue: ["降级这句"], followUp: [], ok: true)
        check(await waitUntil { store2.runningTurns.contains(sid2) },
              "T-STEER ⑥ 拿回来之后当正常发送（自己起一个回合）")
        check(mock2.lastSentPrompt == "降级这句", "T-STEER ⑥ 发出去的正文就是那句")
        check(userMessage(store2, text: "降级这句")?.pendingDelivery == nil, "T-STEER ⑥ 气泡转正")
        ChatStore.steerRaceCheckOverrideForSmoke = nil
        _ = await waitUntil { store2.runningTurns.isEmpty }

        // ── ⑦ 带附件的：不合并、不给撤
        let mock3 = MockTransport()
        let store3 = ChatStore(transport: mock3, dbPath: dir + "/s3.db",
                               managedExtensionsDir: dir + "/ext")
        store3.newConversation()
        guard let sid3 = store3.selectedConversationId else {
            check(false, "T-STEER ⑦ 建会话"); return
        }
        store3.draft = "起一轮"
        store3.sendDraft()
        store3.queueSteer(sid: sid3, text: "带图补充", attachments: [],
                          images: [OutgoingImage(data: Data([1, 2, 3]), mimeType: "image/jpeg")])
        guard let imgMsg = userMessage(store3, text: "带图补充") else {
            check(false, "T-STEER ⑦ 拿到那条"); return
        }
        check(!store3.canRetractSteer(imgMsg.id),
              "T-STEER ⑦ 带附件的排队消息不给撤（clear_queue 只返还文本，撤了图就丢）")
        store3.queueSteer(sid: sid3, text: "再补一句", attachments: [], images: [])
        check(mock3.clearQueueCalls == 0, "T-STEER ⑦ 有附件 ⇒ 不合并")
        check(mock3.steerCalls.count == 2, "T-STEER ⑦ 两条各自排队（都能被执行，只是串行）")

        // ── ⑧ 老库兼容：0.4.12 及更早没有 pendingDelivery 键
        let msg = ChatMessage(role: .user, content: .text("老消息"), pendingDelivery: true)
        let data = (try? JSONEncoder().encode(msg)) ?? Data()
        var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        check(obj["pendingDelivery"] as? Bool == true,
              "T-STEER ⑧ 新库确实写这个键（否则下面那条在验一个不存在的键）")
        obj.removeValue(forKey: "pendingDelivery")
        let oldData = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        if let decoded = try? JSONDecoder().decode(ChatMessage.self, from: oldData) {
            check(decoded.pendingDelivery == nil, "T-STEER ⑧ 旧行解成 nil（老库照常打开）")
        } else {
            check(false, "T-STEER ⑧ 旧行解码失败 —— 老库会打不开")
        }
    }
}
