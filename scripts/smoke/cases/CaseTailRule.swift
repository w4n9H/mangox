//
//  CaseTailRule.swift
//  轮末**尾巴**的位置（2026-12-02 boss 截图）。
//
//  症状：一轮里要了 5 张图、成了 3 张，5 个 `imageGen` 行全排在
//  「复制 / 分享 / 记忆 / 重新生成 · 00:40 · 5 次调用」**下面** —— 操作栏夹在整轮中间。
//
//  根因：图卡 / html 卡 / 操作栏 + 账单都挂在"组内最后一段 assistant 正文"下面，而
//  **那一段未必是组末那一条**。这一轮是"正文 → 5 次工具调用"就结束了（模型在工具之后
//  再没说话），于是尾巴全插到了工具行**前面**。
//
//  ⚠️ 触发条件跟额度**无关**：任何"工具收尾"的轮都这样。额度用完只是让模型没能再开口的
//     常见原因 —— 所以别把这条判据写成"额度不够时……"。
//
//  ⚠️ 反例要点：把 `shouldMoveTail` 里 `guard hostId != lastId` 去掉 ⇒ "正文收尾不挪"
//     那条变红，且**每一轮**都会挪（最常见的形态被改坏，比原来那个 bug 影响面更大）。
//

import Foundation

extension SmokeMain {
    @MainActor
    static func caseTailRule() async {
        print("== T-TAIL 轮末尾巴的位置（组末是工具卡时要挪到组末） ==")

        let host = UUID()
        let toolRow = UUID()

        // ① 这一轮以工具卡收尾 ⇒ 挪。这就是那张截图的形状。
        check(ChatTailRule.shouldMoveTail(hostId: host, lastId: toolRow,
                                          isLastGroup: true, turnRunning: false),
              "T-TAIL 组末是工具卡 ⇒ 尾巴挪到组末（不挪: 5 次 imageGen 排到账单下面）")

        // ② 组末就是那段正文 ⇒ 原地不动。**绝大多数轮是这个形状**，形态必须与改前逐像素一致。
        check(!ChatTailRule.shouldMoveTail(hostId: host, lastId: host,
                                           isLastGroup: true, turnRunning: false),
              "T-TAIL 正文收尾 ⇒ 不挪（这是常态, 动了就是给每一轮都加一次重排）")

        // ③ 还没落定 ⇒ 先别动。流式期间挪，操作栏会在正文与工具行之间来回跳。
        check(!ChatTailRule.shouldMoveTail(hostId: host, lastId: toolRow,
                                           isLastGroup: true, turnRunning: true),
              "T-TAIL 最后一组还在跑 ⇒ 不挪（挪了会在正文与工具行之间来回跳）")

        // ④ 历史组不受"在跑"影响（那个开关只对最后一组说话）；
        //    没有正文 ⇒ 没有尾巴可挪（别凭空造一个宿主）。
        check(ChatTailRule.shouldMoveTail(hostId: host, lastId: toolRow,
                                          isLastGroup: false, turnRunning: true)
                && !ChatTailRule.shouldMoveTail(hostId: nil, lastId: toolRow,
                                                isLastGroup: true, turnRunning: false),
              "T-TAIL 历史组照挪 / 没有正文就没有尾巴")
    }
}
