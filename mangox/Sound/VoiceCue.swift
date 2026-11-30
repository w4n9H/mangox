//
//  VoiceCue.swift
//  语音服务的「时刻」表（2026-11-28）。
//
//  一个 case = 一个时刻 = 打包里的若干 WAV。`rawValue` 同时是**文件名后缀**
//  （`voice-boot-first.wav` / `voice-done.wav` …），所以 App 侧只按 cue 名取文件。
//
//  ⚠️ 一个 cue 可以有多句变体：`voice-<rawValue>.wav` 是第一个，其余是
//     `voice-<rawValue>-2.wav`、`-3`…（**前缀必须带 `-`**，否则 `voice-boot` 会把
//     `boot-first` 和 `boot-back` 混成一组）。运行时随机挑、且排除上一次那句。
//
//  ⚠️ 加一句台词的完整动作是**两处**，缺一不可：
//     ① 把音频放进 `mangox/Resources/`，文件名 = `voice-<rawValue>.wav`
//        （48k / 单声道 / 16bit 最省事；别的采样率也能吃，运行时有一次转换）
//     ② 这里加一个 case，并在 `lines` 里写清它说的是哪几句
//     文件名对不上 ⇒ 运行时找不到、静默不响（日志里有一行 `sound-degrade voice-missing`）；
//     这里漏了 ⇒ 那句永远不会被播。
//     **`lines` 的条数必须与包里的文件数相等** —— 冒烟拿它核 `Resources/`，不等就红。
//
//  （2026-11-29：音频改由外部 TTS 生成、直接替换文件；本地合成脚本已移除。
//    2026-11-30：设置页那五行勾选砍掉之后，`label` / `hint` 就没有消费者了，一并删掉 ——
//      "什么时候响"改写在各自的调用点（`ChatStore` / `BootView`），一份事实一处。）
//
//  ⚠️ 台词是**内容不是文案**：这个文件里一个 `L()` 都没有，`lines` 不进本地化词表。
//     英文原文就是产品的一部分，翻了就不对了 —— 和键盘轴的音色同类。
//

import Foundation

enum VoiceCue: String, CaseIterable {

    /// 第一次打开 App 的启动页。
    case bootFirst = "boot-first"
    /// 之后每次冷启动的启动页。判据是"以前打开过"，见 `SoundSettings.launchSeen`。
    case bootBack = "boot-back"
    /// 一轮任务跑完（`ChatStore` 里那条 20 秒门槛）。
    case done
    /// 有活儿卡在等你拍板：工具要你批、巡检出的方案要你选。同一条 30 秒内只响一次。
    case waiting
    /// 助理给了方案，人把它否了 —— 有始有终，但这事没办成。
    case declined

    /// bundle 里的文件名（不含扩展名）。
    /// 变体按 `voice-<rawValue>-2.wav`、`-3` 排，见 `Sfx.loadVariants`。
    var resource: String { "voice-" + rawValue }

    /// 这个时刻能说的是哪几句（英文原文，不翻译）。
    ///
    /// 用途有两个，都是"必须和文件对上"的地方：
    ///   ① 冒烟核 `Resources/` 里的实际文件数（漏一个 wav = 那个变体永远听不到）；
    ///   ② 想知道"它到底会说什么"的人看这里就够了，不用去翻音频。
    var lines: [String] {
        switch self {
        case .bootFirst:
            // 一辈子只发生一次 ⇒ 不需要变体，腻不了
            ["Boss, welcome to Mango X."]
        case .bootBack:
            ["Boss, welcome back.",
             "Boss, back at it.",
             "Boss, ready when you are."]
        case .done:
            ["Boss, all done.",
             "Boss, that's wrapped.",
             "Boss, finished up."]
        case .waiting:
            ["Boss, waiting on you.",
             "Boss, your call.",
             "Boss, need a decision."]
        case .declined:
            ["Boss, that didn't work.",
             "Boss, dropped it.",
             "Boss, standing down."]
        }
    }
}
