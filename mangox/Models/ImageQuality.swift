//
//  ImageQuality.swift
//  P21 批 1 建 / 批 4 拆出来 / 批 6 加回档位与「接口」这一维（2026-12-01）。
//
//  ── 为什么单独一个文件 ──────────────────────────────────────────────────────
//  它是"档位 → 模型"的**唯一映射**，消费者横跨三层：设置页（选档位）、网络层
//  （`MiniMaxImage.body` 取 `modelName` 与 `wire`）、对话区（`ImageCardItem` 画卡头）。
//  原来它住在 `MiniMaxSettings.swift` 里，而那个文件一被引用就会拖出 `MiniMaxClient`
//  → `MMError` → `ProviderPresets` → 整个 App。`scripts/diag/imagecard_probe.py`
//  要离屏渲染真网格，只想拿这一个枚举 —— 拆分是为了**不把一个枚举和 Keychain 绑在一起**。
//
//  ── ⚠️ 批 6 撤回批 5 的「砍成一档」（2026-12-01，boss 否掉）──────────────────
//  批 5 砍档位的**前提是假的**：当时把服务端的 `2013 unsupported model: MiniMax-H3-Image`
//  读成"这个模型下线了"。真因是我们把 H3 的模型名发给了 **image-01 的端点**
//  （`/v1/image_generation`，那个接口的 `model` 是 enum，只有 `image-01` 一个值）。
//  H3 有自己的一整套接口：`POST /v1/images/generations`（复数），请求体 / 响应体 / 错误体
//  三样**全都不一样**。所以"档位"不只是换个模型名 —— 它是**换一个接口**。
//
//  教训写在这里，别重犯：**`unsupported model` 说的是"这个口不认这个名"，不是"模型没了"。**
//  要从一句错误里做删除决定，先去把**那个端点的 model enum** 找出来核对。
//

import Foundation

// MARK: - 生图档位

/// **两档，不是模型名**。模型名会变，"最好 / 最快"不会。
/// 档位 → 模型、档位 → 接口的映射只写在这里一处。
enum ImageQuality: String, CaseIterable, Identifiable {
    case best
    case fast

    var id: String { rawValue }

    var label: String {
        switch self {
        case .best: return L("最好")
        case .fast: return L("最快")
        }
    }

    /// 卡头小字里的单价 —— `best · ¥0.143` 后半截。
    ///
    /// ⚠️ **价钱只写在这一处**。`PiRpcTransport.toolHead`（工具卡那行）与
    ///    `ImageCardTarget.headerTier`（图卡卡头）都取它：同一个数字抄两遍，
    ///    改价那天必有一处忘改，而那不是红灯 —— 是显示一个错的钱数。
    var unitPrice: String {
        switch self {
        case .best: return "¥0.143"
        case .fast: return "¥0.025"
        }
    }

    /// 设置页的完整说明（含模型名 + 单位）。
    ///
    /// ⚠️ 与 `unitPrice` 是**同一笔钱的两种说法**（"¥0.143" / "0.143 元/张 · H3 · 1K"）——
    ///    单位位置不同（中文在后），拼不出来，所以分别写；改价时两处一起改。
    ///    出处：`platform.minimax.cn/docs/pricing/overview` 的「单张生成费用参考」。
    var priceNote: String {
        switch self {
        case .best: return L("0.143 元/张 · H3 · 1K")
        case .fast: return L("0.025 元/张 · image-01")
        }
    }

    /// 真正发给 MiniMax 的模型名。⚠️ 只在这一个文件与 `MiniMaxImage` 里用，
    /// 别外泄到卡头文案（卡头显示档位小字，不是模型名 —— 模型名对人没有意义）。
    var modelName: String {
        switch self {
        case .best: return "MiniMax-H3-Image"
        case .fast: return "image-01"
        }
    }

    // MARK: 接口

    /// 落到哪个接口上。
    ///
    /// ⚠️ 这不是"参数不同"，是**两个不同的 API**，三样都不一样：
    ///    · 请求体：H3 用 `size`/`aspect_ratio`+`area`/`b64_json`；image-01 用
    ///      `aspect_ratio`/`width`+`height`/`base64`，**没有 `area` 这个字段**；
    ///    · 响应体：H3 是 `data[]` 对象数组（每张一项，带 `error`）；image-01 是
    ///      `data.image_base64[]` 一个字典；
    ///    · 错误体：H3 走**真 HTTP 码**（401/402/422/500）且**没有 `base_resp`**；
    ///      image-01 走 HTTP 200 + `base_resp.status_code`。
    ///    ⇒ 把 `model` 换掉而不换接口，得到的永远是 `2013`。
    enum Wire {
        case h3
        case image01

        /// 两个墙钟上限。**名字里带用途是为了让门禁抓得到** —— `run.sh` ③w2 拿它和扩展里
        /// 那个 `IMAGE_WAIT_MS` 比大小（扩展等得比这边短 ⇒ 模型看到"故障"⇒ 重试 ⇒ 再花一次钱）。
        /// ⚠️ 改名 = 那条门报"取不到"并当场 FAIL（不是静默通过），所以改了必须一起改 awk。
        static let h3Wait: TimeInterval = 600
        static let legacyWait: TimeInterval = 120

        /// 挂在 preset 的 `/v1` 下面的路径。
        /// ⚠️ 差一个字母就是 404 或 2013 —— `image_generation`（单）vs `images/generations`（复）。
        var path: String {
            switch self {
            case .h3:      return "images/generations"
            case .image01: return "image_generation"
            }
        }

        /// 一次请求的墙钟上限。
        ///
        /// ⚠️ H3 的 600 s **不是余量，是下限**：文档明写服务端最长等 600 s，而且**不支持
        ///    幂等** —— 客户端超时/断开，服务端照样画完、照样计费。把客户端超时收短不会省钱，
        ///    只会变成"钱花了、图丢了"。image-01 十几秒必然回来，120 s 是宽容值。
        var timeout: TimeInterval {
            switch self {
            case .h3:      return Self.h3Wait
            case .image01: return Self.legacyWait
            }
        }
    }

    var wire: Wire {
        switch self {
        case .best: return .h3
        case .fast: return .image01
        }
    }

    /// 存在 settings 表里的值。未知值回落 `.best`（**默认 = 质量优先**，2026-12-01 boss 定）。
    ///
    /// ⚠️ 批 5 删过这个键、也删过这个函数；加回来时**沿用同一个键名与同一个 rawValue**，
    ///    因为语义和原来**一字不差**（0.4.1 存量用户选过 `fast` 的就该继续是 `fast`）。
    ///    别学我上一版那样为了"别复用键名"换个新键 —— 那会让老选择静默失效。
    static func resolve(_ raw: String?) -> ImageQuality {
        raw.flatMap(ImageQuality.init(rawValue:)) ?? .best
    }
}
