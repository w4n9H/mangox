//
//  CaseSound.swift
//  机械键盘音 + 语音服务的**判定**（2026-11-27 建 / 11-28 扩）。
//
//  为什么它能进冒烟：`SfxSynth` 是**纯函数**（不碰引擎、不碰输出设备），
//  `VoiceCue` / `SoundSettings` 的判定也是纯的 —— 所以在没有声卡的机器上
//  也能断言"四个轴是不是真的四把键盘""这五句是不是在对的时刻响"。
//
//  ⚠️ 本段证明不了的：**听起来对不对**，以及**WAV 到底在不在包里**。
//     亮度/拖音只是代理量 —— v1 那版代理量全绿、耳朵一票否决（低频占 90% ⇒ "敲木头"）。
//     而音频文件走 bundle，CLI 直编时读不到，只能靠实机听 + 看包内容。
//
//  五条 check 的分法（一条 = 一个独立失败模式）：
//    ① 四轴退化成同一把键盘（参数抄错 / 只改音量不改音色）
//    ② 一次击键只剩一下（少了 keyUp 那一记 —— 红轴「咚…哒」的「哒」）
//    ③ 启动页永远说同一句（首次/再来的判据失效：装熟，或用一年还在"欢迎你"）
//    ④ "该不该响"判错（漏总闸 = 关了还响；漏勾选 = 开了不响，后者用户会以为文件丢了）
//    ⑤ 老库的启动音开关在升级后静默消失
//    ⑥ 变体轮播退化（只有一个文件时说不出话 / 每次同一句 / 一组混进另一组）
//    ⑦ 台词清单与包里的音频对不上（漏文件 = 某个变体永远听不到；多文件 = 白占包体）
//

import Foundation

extension SmokeMain {

    @MainActor
    static func caseSound() async {
        print("== T-SOUND 键盘音四轴 + 语音时刻 ==")

        let sr = 48000.0
        func zcr(_ x: [Float]) -> Double {          // 亮度代理：过零率
            guard x.count > 1 else { return 0 }
            var c = 0
            for i in 1 ..< x.count where (x[i - 1] < 0) != (x[i] < 0) { c += 1 }
            return Double(c) / (Double(x.count) / sr)
        }
        func tail(_ x: [Float]) -> Double {         // 拖音：能量 90% 落在多少 ms
            let e = x.map { Double($0 * $0) }
            let tot = e.reduce(0, +)
            guard tot > 0 else { return 0 }
            var acc = 0.0
            for (i, v) in e.enumerated() {
                acc += v
                if acc >= 0.9 * tot { return Double(i) / sr * 1000 }
            }
            return Double(x.count) / sr * 1000
        }

        // ① 四轴 = 四把键盘：青最亮、静音红最暗、静音红尾最长。
        //    这三条都是**物理判据**（click 在 2.4~10kHz / thock 衰减 7ms vs 14ms），
        //    不是"调参调出来的口味"，所以能当断言。
        let red = SfxSynth.renderKey(SfxSynth.profile(.red), sampleRate: sr)
        let blue = SfxSynth.renderKey(SfxSynth.profile(.blue), sampleRate: sr)
        let silent = SfxSynth.renderKey(SfxSynth.profile(.silent), sampleRate: sr)
        let bRed = zcr(red), bBlue = zcr(blue), bSilent = zcr(silent)
        let tRed = tail(red), tSilent = tail(silent)
        check(bBlue > bRed && bRed > bSilent && tSilent > tRed,
              "四轴是四把键盘：亮度 青/红/静音 = "
              + String(format: "%.0f/%.0f/%.0f Hz", bBlue, bRed, bSilent)
              + "（须 青>红>静音）, 拖音 静音/红 = "
              + String(format: "%.1f/%.1f ms", tSilent, tRed) + "（须 静音>红）")

        // ② 一次击键两下：触底 90ms / 回弹 45ms，回弹更轻（峰值 0.30 vs 0.45）。
        //    少了任何一半，红轴就不再是「咚…哒」。
        let p = SfxSynth.profile(.red)
        let down = SfxSynth.renderKey(p, sampleRate: sr)
        let up = SfxSynth.renderKey(p, sampleRate: sr, up: true)
        let pkDown = down.map { abs($0) }.max() ?? 0
        let pkUp = up.map { abs($0) }.max() ?? 0
        check(down.count > up.count && pkDown > pkUp && pkDown > 0.4 && pkUp > 0.2,
              "击键是两个声音：触底 \(down.count) 采样·峰值 "
              + String(format: "%.2f", pkDown) + " / 回弹 \(up.count) 采样·峰值 "
              + String(format: "%.2f", pkUp) + "（须 down 更长更响）")

        // ── 以下是语音（2026-11-28）。判的**不是**声音，是"哪一句会在什么时候响"。
        //
        // ⚠️ 为什么这些能进冒烟、而"声音好不好听"不能：它们是**纯判定**，
        //    不碰引擎、不碰 bundle（WAV 在包外，CLI 里读不到 —— 那部分只剩耳朵）。
        let s = SoundSettings.shared

        // ③ 首次 / 再来：`bootCue` 只看 `launchSeen` 一件事。
        //    失败模式：第一次见面就说"欢迎回来"（装熟），或者永远在"欢迎你"（用一年还在欢迎）。
        s.restoreForSmoke(keyEnabled: false, axis: .red, volume: 30, launchSeen: false)
        let wasFirst = s.bootCue == .bootFirst
        s.markLaunched()
        let nowBack = s.bootCue == .bootBack
        check(wasFirst && nowBack,
              "启动页按「第几次」选台词：launchSeen=false ⇒ "
              + (wasFirst ? "first" : "NOT first") + "，markLaunched 后 ⇒ "
              + (nowBack ? "back" : "STILL first"))

        // ④ 开关矩阵：`allows` 必须 = 总闸 ∧ 该 cue 勾选。
        //    漏掉任何一半就是「关了还响」或「开了不响」，而后者更难发现 —— 用户会以为文件丢了。
        s.restoreForSmoke(keyEnabled: false, axis: .red, volume: 30,
                          voiceEnabled: false, voiceCues: [.done], voiceVolume: 70)
        let gateClosed = !s.allows(.done)          // 总闸关 ⇒ 不响（哪怕这条是勾着的）
        s.restoreForSmoke(keyEnabled: false, axis: .red, volume: 30,
                          voiceEnabled: true, voiceCues: [.done], voiceVolume: 70)
        let picked = s.allows(.done)               // 总闸开 + 勾着 ⇒ 响
        let notPicked = !s.allows(.waiting)        // 总闸开但没勾 ⇒ 不响
        check(gateClosed && picked && notPicked,
              "语音开关是「总闸 ∧ 勾选」：总闸关=\(gateClosed ? "静" : "响了!") / "
              + "开了且勾着=\(picked ? "响" : "静了!") / 开了没勾=\(notPicked ? "静" : "响了!")")

        // ⑤ 迁移：老库只有一个 `sound_boot_enabled`（那时它管启动音，没有"语音服务"这回事）。
        //    升级后应当**直接听见启动音**，而不是「开关没了、声音也没了」。
        //    同时新用户（两个键都没有）不许被迁移成"开"—— 默认全关是产品判断。
        //
        //    ⚠️ 2026-11-30：迁移必须是**勾全集**。设置页那五行勾选砍掉之后，"部分勾选"
        //    是个改不回来的状态 —— 只勾启动两条的话，老用户永远听不见 完成/等你/被否，
        //    而界面上找不到能改回来的地方。这条断言就是钉这个：
        s.restore([SoundSettings.bootEnabledKey: "1"])
        let migrated = s.voiceEnabled && VoiceCue.allCases.allSatisfy { s.voiceCues.contains($0) }
        let migratedCount = VoiceCue.allCases.filter { s.voiceCues.contains($0) }.count
        s.restore([:])
        let freshStaysOff = !s.voiceEnabled
        check(migrated && freshStaysOff,
              "旧开关迁移：boot_enabled=1 ⇒ 语音开且**全部时刻**都勾上 = "
              + "\(migratedCount)/\(VoiceCue.allCases.count)（须相等）；全新库 ⇒ 仍默认关 = "
              + (freshStaysOff ? "是" : "否"))

        // ⑥ 变体轮播。三条性质，一条 check —— 它们是同一个函数的三个面，红在哪一面
        //    文案里直接看得出。
        //    `boot-first` 天然只有一个文件（一辈子只响一次），所以"只有一个时必须仍返回它"
        //    不是边界情况而是**主路径**：写成"要避开上次 ⇒ 返回 nil"会让那句永远不响。
        let one = Sfx.pickName(["voice-boot-first"], avoiding: "voice-boot-first")
        let avoid = Sfx.pickName(["voice-done", "voice-done-2"], avoiding: "voice-done")
        let empty = Sfx.pickName([], avoiding: nil)
        check(one == "voice-boot-first" && avoid == "voice-done-2" && empty == nil,
              "变体轮播：单变体也要响 = " + (one ?? "nil")
              + "（须仍是它）, 两个时避开上次 = " + (avoid ?? "nil")
              + "（须是 -2）, 空组 = " + (empty == nil ? "nil" : "有值!"))

        // ⑦ 台词清单 ↔ 包里的音频，一一对得上。
        //    漏一个 wav ⇒ 那个变体静默不响（只有日志里一行 `sound-degrade`），
        //    而多写一句台词 ⇒ 界面承诺了它永远说不出的话。
        //    路径从 `#filePath` 反推仓库根，**不依赖 cwd**（CI 与本机跑法不同）。
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let resDir = repo.appendingPathComponent("mangox/Resources")
        let wavs = ((try? FileManager.default.contentsOfDirectory(atPath: resDir.path)) ?? [])
            .filter { $0.hasPrefix("voice-") && $0.hasSuffix(".wav") }
            .map { String($0.dropLast(4)) }
        let pairs = VoiceCue.allCases.map { cue -> (String, Int, Int) in
            // 前缀必须带 `-`：只按 `voice-boot` 匹配会把 boot-first / boot-back 混成一组
            let files = wavs.filter { $0 == cue.resource || $0.hasPrefix(cue.resource + "-") }
            return (cue.rawValue, files.count, cue.lines.count)
        }
        let matched = !wavs.isEmpty && pairs.allSatisfy { $0.1 == $0.2 && $0.1 > 0 }
        check(matched,
              "台词清单 = 包里音频："
              + pairs.map { "\($0.0) \($0.1)/\($0.2)" }.joined(separator: " · ")
              + "（格式 文件数/台词数，须相等且 > 0；共 \(wavs.count) 个 wav）")

        // 收尾：把单例还原成默认（全关），免得后面的 case 读到"语音开着"的残留态。
        s.restoreForSmoke(keyEnabled: false, axis: .red, volume: 30)
    }
}
