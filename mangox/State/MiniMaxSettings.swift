//
//  MiniMaxSettings.swift
//  P21 批 1: 「设置 → 音频」里那三块的开关与档位（2026-11-30）。
//
//  ── 落盘 ────────────────────────────────────────────────────────────────────
//  走 settings 表（与其它设置同一张表 ⇒ 备份一起带走），写法照 `SoundSettings`：
//  `@Published` + `didSet { persist() }` + `restore(...)`，由 `ChatStore` 注入 `onPersist`。
//
//  ── ⚠️ 默认是「开」，和 `SoundSettings` **正好相反** ──────────────────────────
//  声音默认关是因为"启动页每次都响"会在办公室里响一声，代价确定、收益靠人自己发现。
//  能力这两个开关不是发声：一个是"要不要多一个麦克风按钮"，一个是"要不要允许模型画图"。
//  默认开才符合"装好就能用"，而**真正挡住误用的不是开关，是 key 没填**（没 key 时
//  按钮置灰、工具不挂载）。所以「缺失 = 开」这条别照抄成「缺失 = 关」。
//
//  ── 键只增不删 ──────────────────────────────────────────────────────────────
//  同 `SoundSettings` 的纪律：写进过用户库的键永远要能读，改语义就只能换新键 + 迁移。
//

import Foundation
import Combine

// MARK: - 识别语言

/// ASR 的 `language`。⚠️ 它是 **HTTP header（BCP-47）**，不是 multipart 字段 ——
/// 实测塞进表单会**静默无效**（不报错，只是不生效）。
enum ASRLanguage: String, CaseIterable, Identifiable {
    case auto
    case zh
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return L("自动检测")
        case .zh:   return L("中文")
        case .en:   return L("英文")
        }
    }

    /// `nil` = 不传 header，让服务端自己判断（中英混说靠它）。
    var headerValue: String? {
        switch self {
        case .auto: return nil
        case .zh:   return "zh-CN"
        case .en:   return "en-US"
        }
    }

    /// 存在 settings 表里的值。未知值回落 `.auto`（别让一个新枚举把老库读崩）。
    static func resolve(_ raw: String?) -> ASRLanguage {
        raw.flatMap(ASRLanguage.init(rawValue:)) ?? .auto
    }
}

// MARK: - 设置本体

final class MiniMaxSettings: ObservableObject {

    static let shared = MiniMaxSettings()

    // MARK: 落盘键

    static let asrEnabledKey   = "minimax_asr_enabled"     // "1" / 缺失 = 开
    static let asrLanguageKey  = "minimax_asr_language"    // auto / zh / en，缺失 = auto
    static let imageEnabledKey = "minimax_image_enabled"   // "1" / 缺失 = 开
    /// `best` / `fast`，缺失 = `best`。
    ///
    /// ⚠️ 这个键**被删过一次又原样加回来**（批 5 → 批 6）。加回来时**故意沿用同名同值**：
    ///    语义一字不差（`best`=H3 / `fast`=image-01），所以 0.4.1 里选过 `fast` 的人
    ///    应当继续是 `fast`。换个新键名只会让那个选择**静默失效**。
    static let imageQualityKey = "minimax_image_quality"

    /// 一次读全。加键时**只改这一行**（`ChatStore` 那边按这张表取，不用逐个具名参数）。
    static let allKeys = [asrEnabledKey, asrLanguageKey, imageEnabledKey, imageQualityKey]

    // MARK: 状态

    /// 关掉之后麦克风按钮**不出现**（不是置灰 —— 用户自己不要的功能不该占位置）。
    @Published var asrEnabled: Bool = true { didSet { persist() } }
    @Published var asrLanguage: ASRLanguage = .auto { didSet { persist() } }

    /// 关掉之后 `generate_image` **不出现在工具列表里**（判据 §09 #13）。
    @Published var imageEnabled: Bool = true { didSet { persist() } }

    /// 生图档位 —— **唯一的真源**。
    ///
    /// ⚠️ 2026-12-01 修：它原来是"模型没传 `quality` 时的兜底"。而模型**几乎总是传**
    ///    （tool description 在教它草稿时用 `fast`），于是用户选了「最好」、实际走 `fast`、
    ///    卡头也忠实地写 `fast · ¥0.025` —— 三方都对，只有用户的选择被静默忽略。
    ///    ⇒ 档位不再进工具协议（`generate_image` 只剩 `prompt`），改由这里决定。
    ///    理由：档位决定 5.7 倍的钱，这个决定不该交给一个没有成本概念的组件。
    @Published var imageQuality: ImageQuality = .best {
        didSet {
            // 先写快照再落盘：`persist` 读的是 `imageQuality` 这个新值，而快照要给后台线程看。
            imageQualityLock.lock()
            imageQualityBox = imageQuality
            imageQualityLock.unlock()
            persist()
        }
    }

    /// 后台线程读档位用的快照。
    ///
    /// ⚠️ 为什么需要它：`ImageGenServer.handleLine` 跑在自己的 `acceptQueue` 上（不是主线程 ——
    ///    文件头写了"这段代码永远不许搬到 @MainActor"），而 `@Published` 不是线程安全的。
    ///    ⇒ 只在 `didSet` 里写、只在锁里读，读到的永远是**上一次设置生效后的值**。
    var imageQualitySnapshot: ImageQuality {
        imageQualityLock.lock()
        defer { imageQualityLock.unlock() }
        return imageQualityBox
    }

    private let imageQualityLock = NSLock()
    private var imageQualityBox: ImageQuality = .best

    /// 由 `ChatStore` 注入。**nil = 不落盘**（冒烟里就是 nil）。
    var onPersist: ((String, String) -> Void)?

    /// key 的**变更通知**（不是第二真源 —— 真源永远是 `SecretVault`）。
    ///
    /// 为什么需要它: `MiniMaxClient.isConfigured` 读钥匙串，`@Published` 观察不到钥匙串的变化。
    /// 没有这一份的话，"刚填完 key"和"工具该不该挂给模型"之间就少了一次刷新
    /// （表现为: 填了 key，麦克风按钮还是灰的，得重启才认）。
    /// ⚠️ 只在**写完 / 删完 key** 之后调 `refreshHasKey()`，别在别处猜。
    @Published private(set) var hasKey: Bool = false

    func refreshHasKey() { hasKey = MiniMaxClient.isConfigured }

    private var loading = false

    // MARK: 派生

    /// 麦克风按钮该不该出现在输入框里。**两个条件**：开关开着 **且** 有 key。
    /// 没 key 时按钮置灰而不是消失 —— 主动关掉和还没配是两件事（§08）。
    var showsMic: Bool { asrEnabled }

    /// `generate_image` 该不该挂给模型。没 key 时也不挂（挂上去就只会回"未启用"）。
    var allowsImageTool: Bool { imageEnabled && hasKey }

    // MARK: 落盘

    private func persist() {
        guard !loading else { return }
        guard let onPersist else { return }
        onPersist(Self.asrEnabledKey, asrEnabled ? "1" : "0")
        onPersist(Self.asrLanguageKey, asrLanguage.rawValue)
        onPersist(Self.imageEnabledKey, imageEnabled ? "1" : "0")
        onPersist(Self.imageQualityKey, imageQuality.rawValue)
    }

    /// 载入。⚠️ 在 `init` 里赋值不会触发 `didSet`（Swift 语义），`loading` 只是双保险。
    func restore(_ raw: [String: String]) {
        loading = true
        // **缺失 = 开**（本文件头部那条）。只有明确写过 "0" 才算关。
        asrEnabled = raw[Self.asrEnabledKey] != "0"
        imageEnabled = raw[Self.imageEnabledKey] != "0"
        asrLanguage = ASRLanguage.resolve(raw[Self.asrLanguageKey])
        imageQuality = ImageQuality.resolve(raw[Self.imageQualityKey])
        loading = false
    }
}
