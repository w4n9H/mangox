//
//  MMError.swift
//  P21 批 1: MiniMax 的错误码 → **人话**（2026-11-30）。
//
//  ── 为什么单独一个文件 ────────────────────────────────────────────────────────
//  文档 §07 的一句话: 服务端的错误码是给开发者的，不是给人看的。用户看到 `2061`
//  什么也做不了；看到「这个套餐不支持该能力」才知道该去换套餐而不是重填 key。
//
//  ── 三条硬判据（踩过的都在这里）──────────────────────────────────────────────
//  ① **HTTP 200 也可能是失败**。实测 `2013` / `2049` / `2061` 全都回 200，错误藏在
//     `base_resp.status_code` 里。所以 `from(...)` 的入参是**两个**状态：HTTP 与业务码。
//  ② **`2061` 和 `2153` 不许合并**。前者换套餐有机会，后者是 API 级下架（`HTTP 410`），
//     换什么都没用。合成一句"服务不可用" ⇒ 用户会一直以为自己配错了。
//  ③ **`2013` 是我们的 bug**，不是用户的错。它必须能被辨认出来（`.diagnostic`），
//     否则每次参数写错都表现成"MiniMax 挂了"。
//
//  ⚠️ `face` 必须是**计算属性**。`L()` 是运行时取词（吃 `UserDefaults` 里的语言），
//     落进 `static let` 就只取一次 —— 切语言之后错误提示还是旧语言（词表那边的老坑）。
//

import Foundation

enum MMError: Error, Equatable {

    // ── 服务端码（8 个，逐个对着文档 §07 的翻译表）──────────────────────────
    /// `2013` 参数不对（实测踩过: `sample_rate=48000`）。**我们的 bug**。
    case invalidParams(field: String?)
    /// `2049` invalid api key。
    case invalidKey
    /// `2061` 套餐不支持该模型/能力（实测: 声音克隆六个模型全拒）。
    case planNotSupported(detail: String?)
    /// `2153` API 级下架（实测: 音乐生成 + 歌词生成，配 `HTTP 410 Gone`）。
    case apiRetired(api: String?)
    /// `2038` 未实名认证。
    case notRealName
    /// `1002` 限流。
    case rateLimited
    /// `400` / `413` 音频超长或超大。
    case payloadTooLarge

    // ── 本地失败（没有服务端码，但用户看到的是同一张脸）──────────────────────
    /// 连不上 / 超时 / TLS 失败。`detail` 放原始描述（给人看的那句由 `face` 拼）。
    case transport(String)
    /// 响应拿回来了但解不开（base64 坏了、业务字段空）。
    case badPayload(String)

    // MARK: - 码

    /// 服务端业务码。本地失败返回 nil。
    var code: Int? {
        switch self {
        case .invalidParams:    return 2013
        case .invalidKey:       return 2049
        case .planNotSupported: return 2061
        case .apiRetired:       return 2153
        case .notRealName:      return 2038
        case .rateLimited:      return 1002
        case .payloadTooLarge:  return 413
        case .transport, .badPayload: return nil
        }
    }

    /// 值得原样重试一次吗（限流 / 网络抖），还是重试也没用（key / 套餐 / 下架）。
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .transport: return true
        default: return false
        }
    }

    // MARK: - 造

    /// 从一次真实响应造错误。**成功返回 nil** —— 判据是 `status_code == 0` 且 HTTP 2xx，
    /// 两个条件都要（文档 §07 那条 warn）。
    static func from(httpStatus: Int, statusCode: Int?, message: String? = nil) -> MMError? {
        // 业务码优先: 它是 MiniMax 的真判据，HTTP 只是搬运层。
        if let sc = statusCode, sc != 0 {
            switch sc {
            case 2013: return .invalidParams(field: nil)
            case 2049: return .invalidKey
            case 2061: return .planNotSupported(detail: message)
            case 2153: return .apiRetired(api: message)
            case 2038: return .notRealName
            case 1002: return .rateLimited
            case 400, 413: return .payloadTooLarge
            // 没登记过的码: 仍按"服务端说了不行"处理，但把原话带出去（别吞掉）。
            default: return .transport(message ?? "status_code \(sc)")
            }
        }
        if !(200 ..< 300).contains(httpStatus) {
            if httpStatus == 410 { return .apiRetired(api: message) }   // 下架也可能是纯 HTTP 层
            if httpStatus == 429 { return .rateLimited }
            if httpStatus == 413 { return .payloadTooLarge }
            return .transport("HTTP \(httpStatus)")
        }
        return nil
    }

    // MARK: - 给人看

    struct Face {
        let title: String
        let detail: String
        let action: Action
    }

    enum Action: Equatable {
        case none
        /// 打开「设置 → 音频」那一页 —— 能力的 key 只住那儿（判据 §09 #14）。
        case openSettings
        /// 稍后自己重试一次；再失败才报。
        case retryLater
        /// 打开网页（套餐 / 实名认证 / 下架后的替代入口）。
        case openURL(String)
        /// 我们自己的 bug：把原始信息带上，别让它伪装成"服务端挂了"。
        case diagnostic
    }

    /// ⚠️ 计算属性，不是 `static let` —— `L()` 是运行时取词，冻结了切语言就不生效。
    var face: Face {
        switch self {
        case .invalidParams(let field):
            return Face(title: L("请求参数不对"),
                        detail: field.map { L("这是 MangoX 的问题，不是你的配置：") + $0 }
                            ?? L("这是 MangoX 的问题，不是你的配置"),
                        action: .diagnostic)
        case .invalidKey:
            return Face(title: L("MiniMax 的 key 无效"),
                        detail: L("去「设置 → 音频」检查那把 key。它和对话模型那把是分开的两把"),
                        action: .openSettings)
        case .planNotSupported(let detail):
            return Face(title: L("这个套餐不支持该能力"),
                        detail: detail ?? L("重填 key 没有用 —— 是套餐的问题，不是 key 的问题"),
                        action: .openURL("https://platform.minimaxi.com/"))
        case .apiRetired:
            return Face(title: L("MiniMax 已关闭这个接口"),
                        detail: L("不是你的配置问题，换套餐也没用"),
                        action: .openURL("https://platform.minimaxi.com/"))
        case .notRealName:
            return Face(title: L("需要先完成实名认证"),
                        detail: L("MiniMax 要求实名后才能调用这个接口"),
                        action: .openURL("https://platform.minimaxi.com/"))
        case .rateLimited:
            return Face(title: L("请求太频繁"),
                        detail: L("稍等几秒再试"),
                        action: .retryLater)
        case .payloadTooLarge:
            return Face(title: L("这段音频太长或太大"),
                        detail: L("60 秒以内、单声道，正常走不到这里"),
                        action: .none)
        case .transport(let raw):
            return Face(title: L("连不上 MiniMax"),
                        detail: raw,
                        action: .retryLater)
        case .badPayload(let raw):
            return Face(title: L("回来了，但拿不回来"),
                        detail: raw,
                        action: .diagnostic)
        }
    }
}
