//
//  Sfx.swift
//  机械键盘音（四轴）+ 语音服务（五个时刻，见 `VoiceCue`）。2026-11-28。
//
//  ── 两族声音，两档音量 ────────────────────────────────────────────────
//  键盘音（`players` 池，12 个节点）与语音（`voiceNode`，1 个节点）**分开**：
//  人声要响到隔着桌子也听清，键盘音只是陪伴。共用一档必然一边不对（理由见 `SoundSettings` 文件头）。
//
//  ── 为什么不打包音频素材，而是**合成** ────────────────────────────────────
//  ① 零素材 = 零版权问题，也不用把 1~3MB 的 wav 塞进仓库和 App 包；
//  ② 参数表就是"音色"，调音 = 改数（boss 那五轮定稿全部只动了参数）；
//  ③ 每一下都能带 ±5% 音高 / ±12% 亮度的公差 —— 打包采样要靠轮播多个文件，
//     合成直接用噪声与随机相位，天然不重复。
//
//  ── 一次击键是**两个声音**（这是"像不像机械键盘"的一半）────────────────────
//  按下 = bottom-out（触底）+ 回弹 = top-out。红轴那种「咚…哒」就是这两下，
//  间隔等于你按住的时间。所以监听要 keyDown **和** keyUp 两个事件。
//
//  ── 四轴的区别是物理来源，不是 EQ ──────────────────────────────────────
//  | | 青 blue | 茶 brown | 红 red | 静音 silent |
//  | 段落 click（2.4~10kHz 窄带，4.5ms）| 1.10 | — | — | — |
//  | 中频 bump（0.9~3.2kHz）| 0.10 | 0.55 | — | — |
//  | 触底 thock | 225Hz | 200Hz | 205Hz | 150Hz |
//  | thock 衰减 | 7ms | 8ms | 8ms | 14ms |
//  | 高频（2~12kHz）占比 | 82% | — | 81% | — |
//  | 单键能量 90% 落在 | 3.1ms | — | 2.0ms | 11.9ms |
//
//  ⚠️ 定稿过程（别退回）：v1 低频占 90% ⇒ "敲木头"；v2 高频 43% 仍嫌闷；
//     v3 把 thock 从 20ms 收到 8ms、加双击瞬态 + high-shelf 才"脆"；
//     v4 加 8~14kHz 空气层定稿。**只靠提噪声上限会饱和，脆感来自边缘瞬态与高频延展。**
//

import AVFoundation
import AppKit

// MARK: - 轴体

enum SfxAxis: String, CaseIterable, Identifiable {
    case red, brown, blue, silent

    var id: String { rawValue }

    /// 显示名。**现算不缓存** —— `L()` 落进 `static let` 只取一次词（本地化第 ⑨ 条）。
    var label: String {
        switch self {
        case .red:    L("红轴")
        case .brown:  L("茶轴")
        case .blue:   L("青轴")
        case .silent: L("静音红")
        }
    }

    /// 一句话说清它听起来是什么（设置页那行小字）。
    var hint: String {
        switch self {
        case .red:    L("线性、闷而干净，两下（触底＋回弹）")
        case .brown:  L("轻微段落，中频「咔」，不脆")
        case .blue:   L("段落金属片那记清响，最脆")
        case .silent: L("最闷、尾音最长；办公室/录音时用")
        }
    }
}

// MARK: - 合成器（纯函数：不碰 IO、不碰音频设备，冒烟可直接断言）

enum SfxSynth {

    /// 一张参数表就是一把键盘。数值全部来自 2026-11-27 定稿的 v4。
    struct Profile {
        var burstMs: Double = 2.2, burstGain: Double = 1.00
        var edgeMs: Double = 1.8, edgeTau: Double = 0.0018, edgeGain: Double = 1.05
        var snapGain: Double = 0.85, snapSecond: Double = 0.70
        var sparkleGain: Double = 0.35
        var shellMs: Double = 7.0, shellTau: Double = 0.0032, shellGain: Double = 0.24
        var thockHz: Double = 205, thockTau: Double = 0.008, thockGain: Double = 0.18
        var clickGain: Double = 0        // 青轴的段落 click
        var bumpGain: Double = 0         // 茶轴的中频 bump
        var shelf: Double = 0.68         // 1.6kHz 以上提亮
        var upGain: Double = 0.46        // 回弹 top-out
    }

    static func profile(_ a: SfxAxis) -> Profile {
        switch a {
        case .red:
            return Profile()
        case .brown:
            return Profile(edgeGain: 0.80, snapGain: 0.70, snapSecond: 0.55, sparkleGain: 0.30,
                           shellGain: 0.24, thockHz: 200, thockGain: 0.18,
                           bumpGain: 0.55, shelf: 0.62, upGain: 0.48)
        case .blue:
            return Profile(burstMs: 1.8, burstGain: 0.90,
                           edgeMs: 1.6, edgeTau: 0.0016, edgeGain: 0.65,
                           snapGain: 0.70, snapSecond: 0.55, sparkleGain: 0.40,
                           shellMs: 6.0, shellTau: 0.0030, shellGain: 0.18,
                           thockHz: 225, thockTau: 0.007, thockGain: 0.14,
                           clickGain: 1.10, bumpGain: 0.10, shelf: 0.72, upGain: 0.60)
        case .silent:
            return Profile(burstGain: 0.72,
                           edgeTau: 0.0024, edgeGain: 0.42,
                           snapGain: 0.35, snapSecond: 0.30, sparkleGain: 0.15,
                           shellMs: 9.0, shellTau: 0.0045,
                           thockHz: 150, thockTau: 0.014, thockGain: 0.30,
                           shelf: 0.34, upGain: 0.28)
        }
    }

    // MARK: 基础件（一阶 IIR：低通 / 带通 / 包络）

    private static func lowpass(_ x: [Float], _ a: Float) -> [Float] {
        var y: Float = 0
        var out = [Float](repeating: 0, count: x.count)
        for i in 0 ..< x.count {
            y = a * y + (1 - a) * x[i]
            out[i] = y
        }
        return out
    }

    private static func lpAt(_ x: [Float], _ fc: Double, _ sr: Double) -> [Float] {
        lowpass(x, Float(exp(-2 * Double.pi * fc / sr)))
    }

    /// 生成 `n` 个白噪声样本再做带通。**一次成型**，不要在循环里重算（那是平方级）。
    private static func bandNoise(_ n: Int, _ lo: Double, _ hi: Double, _ sr: Double) -> [Float] {
        guard n > 0 else { return [] }
        var x = [Float](repeating: 0, count: n)
        for i in 0 ..< n { x[i] = Float.random(in: -1 ... 1) }
        var hiLp = lpAt(x, hi, sr)
        let loLp = lpAt(x, lo, sr)
        for i in 0 ..< n { hiLp[i] -= loLp[i] }
        return hiLp
    }

    private static func env(_ n: Int, tau: Double, sr: Double, attack: Double = 0.0002) -> [Float] {
        let na = max(1, Int(attack * sr))
        var e = [Float](repeating: 0, count: n)
        let k = Float(1.0 / (tau * sr))
        for i in 0 ..< n {
            let a = min(1, Float(i) / Float(na))
            e[i] = a * exp(-Float(i) * k)
        }
        return e
    }

    private static func add(_ dst: inout [Float], _ src: [Float], at second: Double, sr: Double, gain: Double) {
        let off = Int(second * sr)
        let g = Float(gain)
        for i in 0 ..< src.count {
            let j = off + i
            if j >= 0 && j < dst.count { dst[j] += src[i] * g }
        }
    }

    private static func shelf(_ x: [Float], _ amt: Double, _ sr: Double, fc: Double = 1600) -> [Float] {
        let l = lpAt(x, fc, sr)
        var out = x
        let a = Float(amt)
        for i in 0 ..< x.count { out[i] = x[i] + a * (x[i] - l[i]) }
        return out
    }

    /// 温和软限幅：0.8 以下原样通过，之上用 tanh 收。
    /// 两声恰好叠在同一个节点上时，硬削顶会"啪"一下，软限幅不会。
    private static func softClip(_ v: Float) -> Float {
        let a = abs(v)
        if a <= 0.8 { return v }
        let y = 0.8 + 0.2 * tanh((a - 0.8) / 0.2)
        return v < 0 ? -y : y
    }

    /// 按 **RMS** 归一化，不是按峰值。
    /// ⚠️ 2026-11-27 实机「音量忽大忽小」的根因就是按峰值归一：两下的峰值一样（0.45），
    ///    但能量差很多 —— 瞬态短的那下 RMS 低，听感就"轻"；反之"重"。
    ///    换成 RMS 对齐之后，每下响度一致，差异只剩音色（那才是我们要的随机）。
    private static func normalizeRMS(_ x: [Float], rms target: Float, peak cap: Float = 0.80) -> [Float] {
        var s: Float = 0
        for v in x { s += v * v }
        let rms = (s / Float(max(1, x.count))).squareRoot()
        guard rms > 1e-6 else { return x }
        var m: Float = 1e-6
        for v in x { m = max(m, abs(v)) }
        var g = target / rms
        if m * g > cap { g = cap / m }
        return x.map { softClip($0 * g) }
    }

    // MARK: 一次击键

    /// `up == true` 是回弹（top-out），否则是触底。
    static func renderKey(_ p: Profile, sampleRate sr: Double,
                          up: Bool = false, pitch: Double = 1, bright: Double = 1) -> [Float] {
        if up {
            let n = Int(0.045 * sr)
            var out = [Float](repeating: 0, count: n)
            add(&out, bandNoise(Int(0.0016 * sr), 3000, 14000, sr), at: 0, sr: sr, gain: p.upGain * pitch)
            if p.clickGain > 0 {
                let m = Int(0.012 * sr)
                add(&out, zip(bandNoise(m, 2400, 10000, sr), env(m, tau: 0.0025, sr: sr)).map { $0.0 * $0.1 },
                    at: 0, sr: sr, gain: p.clickGain * 0.5)
            }
            return normalizeRMS(shelf(out, p.shelf * 0.6, sr), rms: 0.030)
        }

        let n = Int(0.09 * sr)
        var out = [Float](repeating: 0, count: n)

        // ① burst：到底砸了一下
        add(&out, bandNoise(Int(p.burstMs / 1000 * sr), 900, 14000, sr), at: 0, sr: sr, gain: p.burstGain * bright)

        // ② edge：键帽塑料的「嗒」——清脆感主要来自这层
        let en = Int(p.edgeMs / 1000 * sr)
        add(&out, zip(bandNoise(en, 2000, 12000, sr), env(en, tau: p.edgeTau, sr: sr)).map { $0.0 * $0.1 },
            at: 0, sr: sr, gain: p.edgeGain * bright * pitch)

        // ③ snap：两击（键帽 → 壳体）。第二击晚 1.5ms，这一下才有"塑料咔"的质感
        for (delay, g) in [(0.0, 1.0), (0.0015, p.snapSecond)] {
            let m = Int(0.0026 * sr)
            add(&out, zip(bandNoise(m, 4000, 14000, sr), env(m, tau: 0.0009, sr: sr)).map { $0.0 * $0.1 },
                at: delay, sr: sr, gain: p.snapGain * g * bright)
        }

        // ④ sparkle：8~14kHz 空气层。提脆而不刺耳就靠它（拉中高频会变"鼠标点击"）
        if p.sparkleGain > 0 {
            let m = Int(0.0018 * sr)
            add(&out, zip(bandNoise(m, 8000, 15000, sr), env(m, tau: 0.0012, sr: sr)).map { $0.0 * $0.1 },
                at: 0, sr: sr, gain: p.sparkleGain * bright)
        }

        // ⑤ shell：外壳/定位板的壳声（没有它声音发"空"）
        let sm = Int(p.shellMs / 1000 * sr)
        add(&out, zip(bandNoise(sm, 700, 2600, sr), env(sm, tau: p.shellTau, sr: sr)).map { $0.0 * $0.1 },
            at: 0, sr: sr, gain: p.shellGain)

        // ⑥ thock：只垫底（v1 把它当主角 ⇒ 敲木头）
        let w = 2 * Double.pi * p.thockHz * pitch / sr
        let e = env(n, tau: p.thockTau, sr: sr)
        for i in 0 ..< n { out[i] += Float(sin(w * Double(i))) * e[i] * Float(p.thockGain) }

        // ⑦ 段落层
        if p.clickGain > 0 {
            let m = Int(0.020 * sr)
            add(&out, zip(bandNoise(m, 2400, 10000, sr), env(m, tau: 0.0045, sr: sr)).map { $0.0 * $0.1 },
                at: 0, sr: sr, gain: p.clickGain * bright)
        }
        if p.bumpGain > 0 {
            let m = Int(0.020 * sr)
            add(&out, zip(bandNoise(m, 900, 3200, sr), env(m, tau: 0.005, sr: sr)).map { $0.0 * $0.1 },
                at: 0, sr: sr, gain: p.bumpGain)
        }

        return normalizeRMS(shelf(out, p.shelf, sr), rms: 0.055)
    }

    // MARK: 语音服务

    // 语音 = 五句**离线合成**的人声（2026-11-28），这里**没有合成器** ——
    // 每个时刻是一份 48k 单声道 WAV（`mangox/Resources/voice-*.wav`），
    // 哪一个时刻说哪句话写在 `VoiceCue` 里（`rawValue` 就是文件名的后缀）。
    //
    // 音频是**外部生成**的（2026-11-29 起 = MiniMax TTS 的成品），直接放进 Resources。
    // 换音色 / 改台词 = 重新生成一遍文件替换，这里一行不动。
    //
    // ⚠️ 为什么是**离线文件**而不是运行时 TTS：这几句是常量，为它们背一个 TTS 引擎、
    //    多几十毫秒首帧延迟不划算。真要在运行时合成，改的就是 `speak(_:)` 里取 buffer 那一行。
}

// MARK: - 播放（引擎 / 节点池 / 降级）
//
// ⚠️ 这里**不标 `@MainActor`**：调用方是 `NSEvent` 本地监听与 `DispatchQueue` 回调，
//    全都是非隔离上下文；标了就会在每次调用处生成"跨 actor 调用"警告，
//    而本仓 swiftc 警告是硬门。实际所有入口都在主线程（事件、按钮、启动页），
//    规则就一条：**只从主线程碰这个类**。
//
// ⚠️ **唯一的例外是 `prepare()` 的那次建引擎**（2026-11-30）。理由见它自己的注释：
//    本机实测首次触碰 CoreAudio 要 **264 ms**，那是 HAL 初始化，不是我们的代码慢。
//    它原先同步跑在 `ContentView` 第一帧之后 0.1 秒 —— 正好压在启动页动画中间。
//    现在整段在 `buildQueue` 上跑，**跑完才回主线程置 `started`**：
//    也就是说主线程看到 `started == true` 时，那些节点/sr/池子已经写完了（dispatch 做同步）。
//    在 `preparing` 这段窗口里，主线程只允许做一件事：把要说的那句记进 `pendingVoice`。

final class Sfx {

    static let shared = Sfx()

    /// 建引擎专用。**串行**，且只有 `prepare()` 一个人用 —— 引擎的 attach/connect/start
    /// 不能和别处并发，串行队列就是那条"一次只有一个线程"的保证。
    private static let buildQueue = DispatchQueue(label: "app.mangox.sfx-build", qos: .userInitiated)

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    /// 说话的那一个节点。**只有一个**，后到的覆盖先到的 ——
    /// 两句话叠在一起谁也听不清，而"最新那句"永远比"上一句"更该被听见。
    private var voiceNode: AVAudioPlayerNode?
    private var rr = 0
    /// 每个播放节点"预计空闲"的时刻（ns）。见 `play` 里为什么不能用 `isPlaying`。
    private var busyUntil: [UInt64] = []
    /// 上次尝试恢复引擎的时刻（防抖：一秒只试一次）。
    private var lastRecoverAt: TimeInterval = 0
    private var started = false
    /// 正在后台建引擎（还没 `started`）。见 `speak` 里的 `pendingVoice`。
    private var preparing = false
    /// 预热还没完成时被要求说的那一句。**补播一次** —— 否则启动页那句会丢：
    /// 它触发的时刻恰好落在 `prepare()` 的 250 ms 里（`BootView.appear` 就在那附近）。
    private var pendingVoice: VoiceCue?
    /// 起不来就**永久**静音：不重试、不崩、不拖慢启动（CI / 无输出设备都会走到这里）。
    private var dead = false
    private var sr: Double = 48000
    private var observing = false
    /// 台词缓存：cue → 该 cue 的**全部变体**。
    ///
    /// 一个 cue 可以有多个变体（`voice-done.wav` / `voice-done-2.wav` / `voice-done-3.wav`），
    /// 播的时候随机挑、且排除上一次那句 —— 同一件事重复发生时不该听起来一模一样。
    private var voiceCache: [VoiceCue: [VoiceClip]] = [:]
    /// 已经确认读不到的 cue。**记下来别每次重试** —— 缺一个文件会变成每次触发都碰一遍磁盘。
    private var voiceMissed: Set<VoiceCue> = []
    /// 每个 cue 上一次播的是哪个变体（文件名），用于"不连着两次说同一句"。
    private var lastVariant: [VoiceCue: String] = [:]
    /// 冷却记账，见 `cooled(_:)`。
    private var lastSpoken: [VoiceCue: Date] = [:]

    /// 一句台词的一个变体：文件名（用来排重）+ 转好格式的 buffer。
    private struct VoiceClip {
        let name: String
        let buffer: AVAudioPCMBuffer
    }

    // 生成好的变体池：每轴 6 个 down + 4 个 up，音高/亮度在生成时就烘焙进 buffer
    private var downPool: [SfxAxis: [AVAudioPCMBuffer]] = [:]
    private var upPool: [SfxAxis: [AVAudioPCMBuffer]] = [:]

    private init() {}

    // MARK: 生命周期

    /// 预热：建引擎 + 起节点 + 把四轴变体合成好。**立刻返回**，真正的活都在后台。
    ///
    /// ⚠️ 2026-11-30 实测：这一整段在本机首次要 **264 ms**（其中建 + 连 13 个节点 113、
    ///    `engine.start()` 13.5、其余是 HAL 查询），而**同一个进程里第二次只要 ~7 ms**。
    ///    也就是说这 250 多毫秒是 **CoreAudio 的进程首次初始化**，不是我们的代码。
    ///    原来它同步跑在 `ContentView` 第一帧之后 0.1 秒 —— 启动页正在动，
    ///    那一顿就是这么来的（旧注释写的"几十毫秒"低估了 5 倍）。
    ///
    /// ⚠️ 必须**先出第一帧再预热**：现在虽然不卡主线程了，但这个时机仍然对 ——
    ///    引擎一起来就会开始跟 HAL 打交道，越早开始越好，但别在首帧之前。
    func prepare() {
        guard !started, !dead, !preparing else { return }
        preparing = true
        Self.buildQueue.async { [weak self] in self?.buildEngine() }
    }

    /// `prepare()` 的本体，**只在 `buildQueue` 上跑**。
    /// 走之前不碰主线程会读的那些状态：成功/失败都只在最后那一跳里写。
    private func buildEngine() {
        let t0 = Date()
        var failure: (String, String)?

        let hwSR = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if hwSR <= 0 {
            failure = ("no-output-device", "")
        } else if let fmt = AVAudioFormat(standardFormatWithSampleRate: hwSR, channels: 2) {
            sr = hwSR
            for _ in 0 ..< 12 {
                let p = AVAudioPlayerNode()
                engine.attach(p)
                engine.connect(p, to: engine.mainMixerNode, format: fmt)
                players.append(p)
            }
            busyUntil = Array(repeating: 0, count: players.count)
            let b = AVAudioPlayerNode()
            engine.attach(b)
            engine.connect(b, to: engine.mainMixerNode, format: fmt)
            voiceNode = b

            // ⚠️ mixer 恒 1.0 —— **不再拿它当总音量**。音量分两族（键盘 / 语音），
            //    设在各自的节点上（`applyVolumes`）。原来这里写 `Float(effectiveVolume)`：
            //    一个滑杆同时管两族，调到人能听清打字就吵，调到打字舒服人声就没了。
            engine.mainMixerNode.outputVolume = 1.0
            do { try engine.start() } catch {
                // ⚠️ 这条日志是"没声音"这件事**唯一**的归因依据：静默降级之后
                //    `play` 一律早退，什么都不会说。看到它就别再怀疑开关了。
                failure = ("start-failed", error.localizedDescription)
            }
        } else {
            failure = ("no-format", "")
        }

        let elapsed = Int(Date().timeIntervalSince(t0) * 1000)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.preparing = false
            if let failure {
                self.dead = true
                // 起不来的话那句也不可能再播了，顺手清掉，别留一个"待播"的假象。
                self.pendingVoice = nil
                var f = ["why": failure.0]
                if !failure.1.isEmpty { f["err"] = failure.1 }
                Log.view("sound-degrade", f)
                return
            }
            self.players.forEach { $0.play() }
            self.voiceNode?.play()
            self.started = true
            self.applyVolumes()
            // `ms` 是建引擎本身花的时间 —— 有了它，"启动卡一下"就不用再靠猜。
            Log.view("sound-ready", ["sr": "\(Int(self.sr))", "ms": "\(elapsed)",
                                     "axis": SoundSettings.shared.axis.rawValue,
                                     "key": SoundSettings.shared.keyEnabled ? "1" : "0",
                                     "voice": SoundSettings.shared.voiceEnabled ? "1" : "0",
                                     "cues": "\(SoundSettings.shared.voiceCues.count)"])

            self.observeConfigurationChange()
            self.synthesizePools()
            // 预热期间攒下的那一句（通常是启动页那句）现在补上。
            if let cue = self.pendingVoice {
                self.pendingVoice = nil
                self.speak(cue)
            }
        }
    }

    /// 蓝牙耳机插拔 / 换输出设备 ⇒ 引擎会被系统停掉。不重建的话之后**全程没声**。
    private func observeConfigurationChange() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.restartAfterDeviceChange() }
        }
    }

    private func restartAfterDeviceChange() {
        guard !dead else { return }
        Log.view("sound-config-change", [:])
        let newSR = engine.outputNode.outputFormat(forBus: 0).sampleRate
        players.forEach { $0.stop() }
        // ⚠️ 台词的 buffer 也绑在**旧采样率**上，换设备必须一起丢 —— 只清键盘那两份的话，
        //    44.1k 设备上会喂一个 48k buffer 给已按 44.1k 连好的节点（直接抛异常）。
        downPool.removeAll(); upPool.removeAll(); voiceCache.removeAll()
        busyUntil = Array(repeating: 0, count: players.count)
        started = false; rr = 0
        guard newSR > 0 else {
            Log.view("sound-degrade", ["why": "config-change-no-device"])
            return                      // 不置 dead：插回来时 `ensureRunning` 会重新起
        }
        sr = newSR
        do { try engine.start() } catch {
            Log.view("sound-degrade", ["why": "config-change-start", "err": "\(error.localizedDescription)"])
            return                      // 同上：留给下一次按键去恢复
        }
        players.forEach { $0.play() }
        voiceNode?.play()
        started = true
        applyVolumes()
        synthesizePools()
    }

    private func synthesizePools() {
        let sr = self.sr
        Task.detached(priority: .utility) {
            var downs: [SfxAxis: [[Float]]] = [:]
            var ups: [SfxAxis: [[Float]]] = [:]
            for axis in SfxAxis.allCases {
                let p = SfxSynth.profile(axis)
                downs[axis] = (0 ..< 6).map { i in
                    let pitch = 1 + Double((i * 37) % 11 - 5) / 100      // ±5%
                    let bright = 1 + Double((i * 53) % 25 - 12) / 100    // ±12%
                    return SfxSynth.renderKey(p, sampleRate: sr, pitch: pitch, bright: bright)
                }
                ups[axis] = (0 ..< 4).map { i in
                    SfxSynth.renderKey(p, sampleRate: sr, up: true,
                                       pitch: 1 + Double((i * 29) % 9 - 4) / 100)
                }
            }
            // ⚠️ 必须先绑定成 `let` 再跨进主线程：直接捕获 `var` 会报
            //    "reference to captured var in concurrently-executing code"（Swift 6 里是错误）。
            let doneDowns = downs, doneUps = ups
            await MainActor.run { Sfx.shared.install(downs: doneDowns, ups: doneUps) }
        }
    }
    private func install(downs: [SfxAxis: [[Float]]], ups: [SfxAxis: [[Float]]]) {
        guard started else { return }
        for (axis, list) in downs { downPool[axis] = list.compactMap { buffer($0) } }
        for (axis, list) in ups { upPool[axis] = list.compactMap { buffer($0) } }
    }

    private func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))
        else { return nil }
        buf.frameLength = AVAudioFrameCount(samples.count)
        guard let ch = buf.floatChannelData else { return nil }
        for c in 0 ..< Int(fmt.channelCount) {
            for i in 0 ..< samples.count { ch[c][i] = samples[i] }
        }
        return buf
    }

    /// 从 bundle 读一句台词，并**转成引擎节点的格式**。
    ///
    /// ⚠️ 必须转：`AVAudioPlayerNode` **不做格式转换**，喂一个采样率/声道数不同的 buffer
    ///    给已经按 `fmt` 连好的节点，是直接抛异常（不是静默失败，但一样放不出声）。
    ///    文件是 48k 单声道，硬件可能是 44.1k —— 这个差就是 8.8% 的变调。
    private func resourceBuffer(_ name: String) -> AVAudioPCMBuffer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav"),
              let file = try? AVAudioFile(forReading: url) else {
            Log.view("sound-degrade", ["why": "voice-missing", "name": name])
            return nil
        }
        let src = file.processingFormat
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: src,
                                           frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: inBuf)) != nil else { return nil }
        guard let outFmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else { return nil }
        if src.sampleRate == outFmt.sampleRate && src.channelCount == outFmt.channelCount {
            return inBuf
        }
        guard let conv = AVAudioConverter(from: src, to: outFmt) else { return nil }
        let cap = AVAudioFrameCount(Double(inBuf.frameLength) * outFmt.sampleRate / src.sampleRate) + 2048
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return inBuf
        }
        if let err {
            Log.view("sound-degrade", ["why": "voice-convert", "err": "\(err.localizedDescription)"])
            return nil
        }
        return outBuf
    }

    /// 挑一个变体名，**排除上一次那个**。
    ///
    /// ⚠️ 只有一个变体时**必须返回它** —— 不能因为"要避开上次"就返回 nil，
    ///    那会让 `voice-boot-first`（一次性那句，天然只有一个文件）永远不响。
    ///    抽成静态纯函数就是为了这条能被冒烟直接断言（它是最容易写错、又最难听出来的一处）。
    static func pickName(_ names: [String], avoiding last: String?) -> String? {
        guard !names.isEmpty else { return nil }
        let pool = names.count > 1 ? names.filter { $0 != last } : names
        return pool.randomElement() ?? names.randomElement()
    }

    /// 扫出某个 cue 的全部变体文件。
    /// 命名约定：`voice-<rawValue>.wav` 是第一个，其余是 `voice-<rawValue>-2.wav`、`-3`…
    /// ⚠️ 前缀必须带 `-`：只按 `voice-boot` 匹配会把 `voice-boot-first` 和 `voice-boot-back`
    ///    混进同一组（两个 cue 共用一个词根）。
    private func loadVariants(_ cue: VoiceCue) -> [VoiceClip] {
        let all = Bundle.main.urls(forResourcesWithExtension: "wav", subdirectory: nil) ?? []
        let names = all.map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0 == cue.resource || $0.hasPrefix(cue.resource + "-") }
            .sorted()          // `voice-done` < `voice-done-2` < `voice-done-3`（空串 < "-"）
        if names.isEmpty {
            Log.view("sound-degrade", ["why": "voice-missing", "cue": cue.rawValue])
            return []
        }
        let clips = names.compactMap { name in
            resourceBuffer(name).map { VoiceClip(name: name, buffer: $0) }
        }
        Log.view("sound-variants", ["cue": cue.rawValue, "found": "\(names.count)",
                                    "loaded": "\(clips.count)"])
        return clips
    }

    /// 取一句台词（含变体挑选）。第一次用到才从 bundle 扫 + 读 + 转格式。
    /// ⚠️ 读不到也**记账** —— 否则缺一个文件会变成"每次触发都碰一遍磁盘再失败"。
    private func voiceClip(_ cue: VoiceCue) -> VoiceClip? {
        if voiceCache[cue] == nil {
            guard !voiceMissed.contains(cue) else { return nil }
            let list = loadVariants(cue)
            guard !list.isEmpty else {
                voiceMissed.insert(cue)
                return nil
            }
            voiceCache[cue] = list
        }
        guard let list = voiceCache[cue],
              let name = Self.pickName(list.map(\.name), avoiding: lastVariant[cue]) else {
            return nil
        }
        lastVariant[cue] = name
        return list.first { $0.name == name }
    }

    // MARK: 播

    /// 引擎被系统停掉（换输出设备 / 睡眠唤醒 / 蓝牙断连）之后**必须自己回来**。
    /// 2026-11-27 实机「测了一会儿没声了」就是它：引擎停了以后 `scheduleBuffer` 照排，
    /// 但没人放，而且**一句日志都没有** —— 只能靠猜。
    private func ensureRunning() {
        guard !dead else { return }
        if started && engine.isRunning { return }
        let now = Date().timeIntervalSince1970
        if now - lastRecoverAt < 1.0 { return }   // 一秒只试一次，别在按键里反复起引擎
        lastRecoverAt = now
        do {
            try engine.start()
            players.forEach { $0.play() }
            voiceNode?.play()
            started = true
            applyVolumes()
            Log.view("sound-recover", ["players": "\(players.count)"])
        } catch {
            Log.view("sound-degrade", ["why": "recover-failed", "err": "\(error.localizedDescription)"])
            // 不置 dead：下次按键再试 —— 拔掉耳机那一刻起不来是正常的，插回去就该回来
        }
    }

    private func play(_ buf: AVAudioPCMBuffer?) {
        // ⚠️ 这里**不看开关** —— 开关由 `keyDown` / `keyUp` 判。
        //    混进来的话，设置页那个「试听」在开关关着时就永远没声音（点了没反应）。
        guard !dead, let buf else { return }
        ensureRunning()
        guard started else { return }
        // 轮转 + 记账：`isPlaying` 不能当"忙闲"判据（播完队列空了它仍是 true），
        // 所以每个节点记一个"预计空闲时刻"。
        // ⚠️ 全都忙时**丢掉这一声**，绝不 `stop()` —— 那会把前一声切断，听起来像卡了一下。
        let now = DispatchTime.now().uptimeNanoseconds
        let dur = Double(buf.frameLength) / sr
        for k in 0 ..< players.count {
            let i = (rr + k) % players.count
            if busyUntil[i] <= now {
                rr = i + 1
                let node = players[i]
                if !node.isPlaying { node.play() }
                node.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
                busyUntil[i] = now + UInt64(dur * 1_000_000_000)
                return
            }
        }
    }

    /// 懒预热：第一次真要发声时才建引擎（设置里现开开关也能立刻响）。
    private func ensure() {
        if !started && !dead { prepare() }
    }

    func keyDown() {
        guard SoundSettings.shared.keyEnabled else { return }
        ensure()
        play(pool(downPool, SoundSettings.shared.axis))
    }

    func keyUp() {
        guard SoundSettings.shared.keyEnabled else { return }
        ensure()
        play(pool(upPool, SoundSettings.shared.axis))
    }

    private func pool(_ map: [SfxAxis: [AVAudioPCMBuffer]], _ axis: SfxAxis) -> AVAudioPCMBuffer? {
        guard let list = map[axis], !list.isEmpty else { return nil }
        return list[Int.random(in: 0 ..< list.count)]
    }

    // MARK: 语音服务

    /// 说一句。**这是全 App 唯一的语音入口** —— 事件点上只写 `Sfx.shared.speak(.done)`。
    ///
    /// 开关 / 该 cue 的勾选 / 冷却，任一不满足就静默早退。音量也在这里判：
    /// 滑杆拖到 0 时 `speechVolume` = 0，排进队列也只是静静的 buffer，不如不排。
    func speak(_ cue: VoiceCue) {
        guard SoundSettings.shared.allows(cue) else { return }
        ensure()
        // ⚠️ 预热还在后台跑：这时出不了声，但**别把这一句丢了**。
        //    启动页那句正好落在这 ~250 ms 的窗口里（`BootView.appear` 就在那附近），
        //    丢了就等于"首次启动永远不打招呼"。预热收尾时会补播（见 `buildEngine`）。
        //    只留最后一句 —— 和节点"后到覆盖先到"同一个语义。
        guard !preparing else { pendingVoice = cue; return }
        // ⚠️ `ensure()` 只管"第一次建引擎"，**不管引擎被系统停掉之后自己回来**
        //    （换输出设备 / 睡眠唤醒 / 蓝牙断连）。少了这一行，那之后所有语音都静默丢失，
        //    而键盘音照常 —— 是一种最难归因的"半死"。
        ensureRunning()
        // ⚠️ 顺序：先取 clip（含变体挑选、会把 `lastVariant` 推进一步），再判冷却。
        //    反过来的话被冷却挡掉的那次已经把 `lastVariant` 换了，下次听起来像"随机跳了一句"。
        guard started, let node = voiceNode, let clip = voiceClip(cue) else { return }
        // 冷却记账放在**确认能播之后**：先记账再失败，等于这 30 秒白白哑掉。
        guard cooled(cue) else { return }
        node.volume = Float(SoundSettings.shared.speechVolume)
        // 后到覆盖先到：两句话叠在一起谁也听不清，而"最新那句"永远比"上一句"更该被听见。
        //
        // ⚠️ 这里**不许**写成 `node.stop(); node.play(); scheduleBuffer(...)`（2026-11-30）。
        //    实测那一串在 48k 上一律吃 **10.66 ms**，正好是 512 帧 = 一个音频渲染周期 ——
        //    节点被 `stop()` 拆下来之后，要等下一个周期边界才重新开始渲染，这一等就是整段。
        //    而单看 `stop()` 只有 0.44 ms、`play()` 0 毫秒，是"合起来"才付这笔钱。
        //    `.interrupts` 的语义完全一样（打断正在播的那句、立刻放新的），实测 **0.001 ms**。
        if !node.isPlaying { node.play() }
        node.scheduleBuffer(clip.buffer, at: nil, options: .interrupts, completionHandler: nil)
    }

    /// 同一条台词的冷却。
    ///
    /// `waiting` 会**成串**来（一次弹一屏审批、巡检连着出几条），不去重就是连环报
    /// —— 那是"语音"最快被关掉的方式，而关掉之后连"任务完成了"也一起没了。
    /// 其余不需要：`done` 有 20 秒门槛（见 `ChatStore`），启动一轮只有一次。
    ///
    /// ⚠️ 加新 cue 时在这里想一下"它会不会连出三条"。
    private func cooled(_ cue: VoiceCue) -> Bool {
        let cooldown: TimeInterval = (cue == .waiting) ? 30 : 0
        guard cooldown > 0 else { return true }
        let now = Date()
        if let t = lastSpoken[cue], now.timeIntervalSince(t) < cooldown { return false }
        lastSpoken[cue] = now
        return true
    }

    // MARK: 启动页

    /// 启动页那句。**首次 / 再来**由 `SoundSettings.bootCue` 决定（判据是"以前打开过"）。
    func bootStart() { speak(SoundSettings.shared.bootCue) }

    /// 光标落进输入框：**用红轴那一下** —— 收场的最后一声就是"你第一次敲键盘"。
    /// ⚠️ 这一声**归键盘音管**（`keyEnabled`），不归启动页语音：你关了键盘音就不该有它。
    func bootLand() {
        guard SoundSettings.shared.keyEnabled else { return }
        ensure()
        guard started else { return }
        play(buffer(SfxSynth.renderKey(SfxSynth.profile(.red), sampleRate: sr)))
    }

    /// 任意键鼠跳过 / 立刻消失：**当场静音**，不许页面没了还在响。
    func bootStop() {
        voiceNode?.stop()
        players.forEach { $0.stop(); $0.play() }
    }

    // MARK: 试听（设置页那个按钮）
    //
    // ⚠️ 试听**不看开关** —— 点「试听」就是在说"我想听"。但看滑杆（拖到 0 就该没声）。
    //    做法：临时按滑杆值给节点设音量，响完 `applyVolumes()` 收回"按开关算"的那个值。
    //
    // 语音那侧原来也有一个 `previewSpeech(_:)`（语音行右边那个「试听」）。2026-11-30
    // 语音行整体砍掉之后就没人调它了 ⇒ 一起删掉。**别凭印象恢复它**：它靠"绕开
    // `allows(cue)`"工作，而语音行已经不存在，留着只会是一段没人走的分支。

    func previewKey(_ axis: SfxAxis) {
        ensure()
        guard started else { return }
        players.forEach { $0.volume = Self.slider(SoundSettings.shared.volume) }
        play(buffer(SfxSynth.renderKey(SfxSynth.profile(axis), sampleRate: sr)))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            play(buffer(SfxSynth.renderKey(SfxSynth.profile(axis), sampleRate: sr, up: true)))
            try? await Task.sleep(nanoseconds: 400_000_000)
            applyVolumes()
        }
    }

    private static func slider(_ v: Double) -> Float { Float(max(0, min(1, v / 100))) }

    /// 把两族的音量落到各自的节点上（mixer 恒 1.0，见 `prepare`）。
    /// 开关关着 = 0 —— 那意味着"不会出声"，而不是"小声"。
    func applyVolumes() {
        guard started else { return }
        let k = Float(SoundSettings.shared.keyVolume)
        for p in players { p.volume = k }
        voiceNode?.volume = Float(SoundSettings.shared.speechVolume)
    }
}

// MARK: - 按键监听

enum KeyboardSound {
    private static var monitor: Any?
    /// 已按下还没抬起的键。keyUp 只对配对过的响 —— 否则（比如 Cmd+Tab 切走再回来）
    /// 会冒出一声没有触底的回弹。
    private static var held: Set<UInt16> = []

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            // 物理正确性：按住不放时系统会连发 keyDown，但**轴只响一次** ⇒ 跳过重复。
            if event.type == .keyDown {
                if !event.isARepeat {
                    held.insert(event.keyCode)
                    Sfx.shared.keyDown()
                }
            } else if held.remove(event.keyCode) != nil {
                Sfx.shared.keyUp()
            }
            return event        // 不吞：打字/快捷键一个都不许受影响
        }
    }
}
