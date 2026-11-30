//
//  SoundSettings.swift
//  声音设置（2026-11-27 建，2026-11-28 扩成「语音服务 + 键盘音」两族）。
//  **默认全关** —— 这一条是产品判断，不是保守：
//  启动页改成「每次冷启动都播」（11-27 boss 定），启动音若默认开，
//  等于每次开 App 都在办公室/会议室里响一声。想听的人自己去设置里开。
//
//  落盘走 settings 表（与其它设置同一张表 ⇒ 备份能一起带走），
//  写法照 `ComputerSettings`：`@Published` + `didSet { persist() }` + `restore(...)`。
//
//  ── 为什么音量是**两档**（2026-11-28）────────────────────────────────────
//  人声要响到隔着桌子也听清，键盘音只是"陪伴"，不该盖过播客。共用一档必然一边不对：
//  调到人能听清，打字就吵；调到打字舒服，人声就听不见。所以两族各有一档，
//  在 `AVAudioPlayerNode.volume` 上分开设（mixer 恒 1.0，不再当总音量用）。
//

import Foundation
import Combine

final class SoundSettings: ObservableObject {

    static let shared = SoundSettings()

    // MARK: 落盘键
    //
    // ⚠️ **只增不删**。`bootEnabledKey` 已经没有对应的属性了，但仍然要读 ——
    //    它写进过老版本用户的库，删掉就等于"你开过的开关静默消失"（见 `restore` 的迁移）。

    static let keyEnabledKey   = "sound_key_enabled"     // "1" / 缺失 = 关
    static let axisKey         = "sound_axis"            // red / brown / blue / silent
    static let volumeKey       = "sound_volume"          // 键盘音量 0~100，缺失 = 30
    static let bootEnabledKey  = "sound_boot_enabled"    // **旧键，只读**：启动音开关
    static let voiceEnabledKey = "sound_voice_enabled"   // "1" / 缺失 = 关
    static let voiceCuesKey    = "sound_voice_cues"      // 逗号分隔的 cue；**缺失 = 全开**
    static let voiceVolumeKey  = "sound_voice_volume"    // 0~100，缺失 = 70
    static let launchSeenKey   = "sound_launch_seen"     // "1" = 以前打开过

    /// 一次读全（`restore` 的入参就是从这张表收出来的）。加键时**只改这一行**，
    /// 不用再去动 `ChatStore` 那一侧 —— 那个地方以前是逐个具名参数，加一个键要改三处。
    static let allKeys = [keyEnabledKey, axisKey, volumeKey, bootEnabledKey,
                          voiceEnabledKey, voiceCuesKey, voiceVolumeKey, launchSeenKey]

    // MARK: 键盘音

    /// 机械键盘音（按下 + 回弹两下）。
    @Published var keyEnabled: Bool = false { didSet { persist() } }

    /// 轴体。改它不动开关 —— 开关、轴体、音量是三个维度。
    @Published var axis: SfxAxis = .red { didSet { persist() } }

    /// 键盘音量 0~100。默认 30：键盘音是"陪伴"，不该盖过播客。
    /// （2026-11-27 实机：原来默认 40 + `Float(volume)` 被钳成满音量 ⇒ 一开局就吵。）
    @Published var volume: Double = 30 { didSet { persist() } }

    // MARK: 语音服务

    /// 语音服务**总闸**。关掉之后下面四个时刻一个都不响。
    @Published var voiceEnabled: Bool = false { didSet { persist() } }

    /// 勾选了哪些时刻。**缺失 = 全开** —— 打开总闸就该听见声音，
    /// 而不是"开了闸还要一项项去点"。用户想去掉某一项时才第一次写这个键。
    @Published var voiceCues: Set<VoiceCue> = Set(VoiceCue.allCases) { didSet { persist() } }

    /// 说话的音量 0~100。默认 70（比键盘音的 30 高得多，理由见文件头）。
    @Published var voiceVolume: Double = 70 { didSet { persist() } }

    /// 以前打开过 App 吗。**只由 `markLaunched()` 写** —— 这是产品事实，不是可调设置。
    @Published private(set) var launchSeen: Bool = false

    // MARK: 派生

    /// 键盘音的实际音量（0~1）。开关关着 = 0。
    var keyVolume: Double { keyEnabled ? Self.normalized(volume) : 0 }

    /// 语音的实际音量（0~1）。总闸关着 = 0。
    var speechVolume: Double { voiceEnabled ? Self.normalized(voiceVolume) : 0 }

    private static func normalized(_ v: Double) -> Double { max(0, min(1, v / 100)) }

    /// 这次启动页该说哪句。
    var bootCue: VoiceCue { launchSeen ? .bootBack : .bootFirst }

    /// 某一刻**该不该**响（只看开关，不看音量 —— 音量归 `Sfx` 判）。
    func allows(_ cue: VoiceCue) -> Bool { voiceEnabled && voiceCues.contains(cue) }

    // MARK: 落盘

    /// 由 `ChatStore` 注入。**nil = 不落盘**（冒烟里就是 nil）。
    var onPersist: ((String, String) -> Void)?

    private var loading = false

    private func persist() {
        guard !loading else { return }
        // ⚠️ 先**应用**再落盘：`onPersist` 还没接上（或冒烟里根本没有 persistence）时，
        //    拖滑杆也应当当场生效 —— 原来这两件事写在同一个 guard 后面，
        //    结果是"没落盘 ⇒ 也不应用"，滑杆看着动了、声音不变。
        Sfx.shared.applyVolumes()
        guard let onPersist else { return }
        onPersist(Self.keyEnabledKey, keyEnabled ? "1" : "0")
        onPersist(Self.axisKey, axis.rawValue)
        onPersist(Self.volumeKey, String(Int(volume.rounded())))
        onPersist(Self.voiceEnabledKey, voiceEnabled ? "1" : "0")
        onPersist(Self.voiceVolumeKey, String(Int(voiceVolume.rounded())))
        // cue 列表按 `allCases` 顺序写 —— 同样的勾选写出同样的字节，diff 才看得懂。
        onPersist(Self.voiceCuesKey,
                  VoiceCue.allCases.filter { voiceCues.contains($0) }
                      .map(\.rawValue).joined(separator: ","))
    }

    /// 载入。
    /// ⚠️ 在 `init` 里赋值不会触发 `didSet`（Swift 语义），所以 `loading` 只是双保险。
    func restore(_ raw: [String: String]) {
        loading = true
        keyEnabled = raw[Self.keyEnabledKey] == "1"                 // 缺失 = 关
        axis = raw[Self.axisKey].flatMap(SfxAxis.init(rawValue:)) ?? .red
        if let v = raw[Self.volumeKey].flatMap(Double.init) { volume = v }
        voiceEnabled = raw[Self.voiceEnabledKey] == "1"
        if let v = raw[Self.voiceVolumeKey].flatMap(Double.init) { voiceVolume = v }
        // ⚠️ 判的是**键在不在**，不是值空不空：空串的语义是"一项都不勾"（写进去过），
        //    而键缺失的语义是"从没碰过"（全开）。混为一谈的话，取消勾选会变成重新全勾。
        if let cues = raw[Self.voiceCuesKey] {
            voiceCues = Set(cues.split(separator: ",").compactMap { VoiceCue(rawValue: String($0)) })
        }
        launchSeen = raw[Self.launchSeenKey] == "1"
        // ── 迁移（2026-11-28）──────────────────────────────────────────────
        // 老版本只有一个 `sound_boot_enabled`（现在的 `bootEnabledKey`），它管启动音。
        // 现在启动页是语音服务下的两个 cue ⇒ 开过旧开关的人应当**直接听见启动音**，
        // 而不是"开关没了、声音也没了"。
        // 只在"新键从没写过"时生效 ⇒ 幂等；用户之后真去关掉语音，写进 "0" 就不再触发。
        //
        // ⚠️ 2026-11-30 改成**勾全集**，原来只勾启动两条。原因不是口味变了，是**没有出口**了：
        //    每个 cue 的勾选行已从设置页砍掉 ⇒ "部分勾选"变成一个改不回来的状态，
        //    老库升级上来会永远听不见「任务完成 / 等你拍板 / 方案被否」，而界面上找不到开关。
        //    和"缺失 = 全开"同一个判据：打开总闸就该听见声音。
        if raw[Self.voiceEnabledKey] == nil, raw[Self.bootEnabledKey] == "1" {
            voiceEnabled = true
            voiceCues = Set(VoiceCue.allCases)
        }
        loading = false
        Sfx.shared.applyVolumes()
    }

    /// 启动页走过一次。
    ///
    /// ⚠️ **不管语音开关开没开都要调**："第几次打开"是产品事实，不是音频的副作用。
    ///    不记的话，你关着开关用两天再打开，会听见「Boss, welcome to Mango X.」——
    ///    仿佛又第一次见面。
    func markLaunched() {
        guard !launchSeen else { return }
        launchSeen = true
        onPersist?(Self.launchSeenKey, "1")
    }

    /// 冒烟用：不经过 settings 表，直接给一份内存态。
    /// ⚠️ `launchSeen` 也要能重置 —— 「首次 / 再来」就是靠它，不给的话第二条断言只能接着上一条的状态跑。
    func restoreForSmoke(keyEnabled: Bool, axis: SfxAxis, volume: Double,
                         voiceEnabled: Bool = false,
                         voiceCues: Set<VoiceCue> = Set(VoiceCue.allCases),
                         voiceVolume: Double = 70,
                         launchSeen: Bool = false) {
        loading = true
        self.keyEnabled = keyEnabled
        self.axis = axis
        self.volume = volume
        self.voiceEnabled = voiceEnabled
        self.voiceCues = voiceCues
        self.voiceVolume = voiceVolume
        self.launchSeen = launchSeen
        loading = false
    }
}
