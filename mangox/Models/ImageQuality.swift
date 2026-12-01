//
//  ImageQuality.swift
//  P21 批 1 建 / 批 4 拆出来（2026-12-01）。
//
//  ── 为什么单独一个文件 ──────────────────────────────────────────────────────
//  它是"档位 → 模型"的**唯一映射**，消费者横跨三层：设置页（选档位）、网络层
//  （`MiniMaxImage.body` 取 `modelName`）、对话区（`ImageCardItem` 画卡头）。
//  原来它住在 `MiniMaxSettings.swift` 里，而那个文件一被引用就会拖出 `MiniMaxClient`
//  → `MMError` → `ProviderPresets` → 整个 App。`scripts/diag/imagecard_probe.py`
//  要离屏渲染真网格，只想拿这一个枚举 —— 拆分是为了**不把一个枚举和 Keychain 绑在一起**。
//
//  ⚠️ **两档，不是模型名**。模型名会变（`image-01` 已经是"历史模型仍在售"），
//  "最好 / 最快"不会。档位 → 模型的映射只写在这里一处。
//

import Foundation

// MARK: - 生图档位

/// **两档，不是模型名**。模型名会变（`image-01` 已经是"历史模型仍在售"），"最好 / 最快"不会。
/// 档位 → 模型的映射只写在这里一处。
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
    var priceNote: String {
        switch self {
        case .best: return L("0.143 元/张 · H3 · 1K")
        case .fast: return L("0.025 元/张 · image-01")
        }
    }

    /// 真正发给 MiniMax 的模型名。⚠️ 只在 `MiniMaxImage` 里用，别外泄到卡头文案
    /// （卡头显示档位小字，不是模型名 —— 模型名对人没有意义）。
    var modelName: String {
        switch self {
        case .best: return "MiniMax-H3-Image"
        case .fast: return "image-01"
        }
    }

    static func resolve(_ raw: String?) -> ImageQuality {
        raw.flatMap(ImageQuality.init(rawValue:)) ?? .best
    }
}
