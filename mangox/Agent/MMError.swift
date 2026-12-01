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

    // ── 服务端码（10 个，逐个对着文档 §07 的翻译表）──────────────────────────
    /// `2013` 参数不对（实测踩过: `sample_rate=48000`）。**我们的 bug**。
    case invalidParams(field: String?)
    /// `2049` invalid api key（老口）/ `1004`（新口，同一个意思两个码）。
    case invalidKey
    /// `2061` 套餐不支持该模型/能力（实测: 声音克隆六个模型全拒）。
    case planNotSupported(detail: String?)
    /// `2153` API 级下架（实测: 音乐生成 + 歌词生成，配 `HTTP 410 Gone`）。
    case apiRetired(api: String?)
    /// `2038` 未实名认证。
    case notRealName
    /// `1008` 账户**余额**不足 / `HTTP 402`。
    ///
    /// ⚠️ 单列的理由与 `2061` 同理：**用户的下一步动作完全不同** —— 套餐问题是换套餐，
    ///    余额问题就是充钱。合成一句"服务不可用"会让人跑去重填 key。
    ///    生图这条路上它是**常态**（每张都花钱），不是罕见分支。
    case insufficientBalance
    /// `2056` **Token Plan 用量上限**（套餐额度用完），实测两种表现都见过：
    ///   · 老口（`image-01`）：`HTTP 200` + `base_resp.status_code: 2056`
    ///   · 新口（H3）：`HTTP 429` + `{"error":{"type":"rate_limit_error","message":"… (2056)"}}`
    ///
    /// ⚠️ **它必须和 `insufficientBalance` 分开，这是本 case 存在的全部理由。**
    ///    两者长得都像"钱不够了"，但下一步是**两个不同的动作**：
    ///    余额不足 ⇒ 去充值；套餐额度用完 ⇒ 升套餐 / 买积分补充用量。
    ///    **给账户充值不会让 2056 恢复** —— 说错这一句，人会往余额里充钱然后继续失败。
    /// ⚠️ 它比 `1008` 更常出现：生图每张都扣额度，一小时能撞十几次。
    ///    （2026-12-01 实测：修完 H3 端点后第一次真跑就撞上它。）
    case quotaExhausted
    /// `1006` / `1026` 输入涉敏 / `1027` 输出未过审 / `HTTP 422`。
    case contentRejected(detail: String?)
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
        case .insufficientBalance: return 1008
        case .quotaExhausted:   return 2056
        case .contentRejected:  return 1026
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
            // ⚠️ 2013 **必须把 `status_msg` 带出去**（2026-12-01 实测踩过）：服务端原话是
            //    `unsupported model: MiniMax-H3-Image`，扔掉之后就只剩「请求参数不对」——
            //    用户会去怀疑自己的 key / 配置，而真因是**我们的模型名过期了**。
            //    同函数里 `.planNotSupported` / `.apiRetired` 早就留着了，这里是个漏。
            case 2013: return .invalidParams(field: message)
            case 2049: return .invalidKey
            // 1004 = 新接口（H3 系）的鉴权失败。同一个"key 不对"，两套接口给它两个码 ——
            // 只登记 2049 会让新接口上每次 key 写错都显示成"连不上 MiniMax / login fail"。
            case 1004: return .invalidKey
            case 2061: return .planNotSupported(detail: message)
            case 2153: return .apiRetired(api: message)
            case 2038: return .notRealName
            case 1008: return .insufficientBalance
            // 2056 = Token Plan 用量上限。⚠️ 它必须落在**自己**的 case 上，不能并进 1008 ——
            // 两个都是"钱"，但一个去充值、一个去升套餐/买积分。
            case 2056: return .quotaExhausted
            case 1006, 1026, 1027: return .contentRejected(detail: message)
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
            // 新接口把这两件事放进了 HTTP 码里（文档：全部因余额不足失败 402、全部未过审 422）。
            // ⚠️ 不接住就会变成「连不上 MiniMax · HTTP 402」—— 一句把"去充值"说成"网络问题"的话。
            if httpStatus == 402 { return .insufficientBalance }
            if httpStatus == 422 { return .contentRejected(detail: message) }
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
        case .insufficientBalance:
            return Face(title: L("MiniMax 账户余额不够了"),
                        detail: L("去开放平台充值后再试 —— 这一张没有扣钱，重试也不会重复扣"),
                        action: .openURL("https://platform.minimaxi.com/"))
        case .quotaExhausted:
            // ⚠️ detail 的后半句是这条最重要的信息：**充余额救不了它**。
            //    不说这一句，用户会往账户里充钱 —— 然后继续失败，把账记在 App 头上。
            return Face(title: L("MiniMax 的额度用完了"),
                        detail: L("这个月的 Token Plan 用量到顶了 —— 升套餐或买积分才能继续；给账户充值不会让它恢复"),
                        action: .openURL("https://platform.minimaxi.com/"))
        case .contentRejected(let detail):
            return Face(title: L("这张没画出来：内容没过审核"),
                        detail: detail ?? L("换一种描述再试。这张不计费"),
                        action: .none)
        case .rateLimited:
            // ⚠️ 这里的 detail 必须留一个"额度"的出口（2026-12-01）。H3 那个口在额度耗尽时
            //    返回的是 **HTTP 429**，业务码藏在 message 尾巴的 `(2056)` 里。正常情况我们
            //    能从尾巴抠出 2056 走 `.quotaExhausted`；但**万一哪天它只给 429 不给码**，
            //    就会落到这里 —— 而「稍等几秒再试」对额度耗尽是一句会让人白等半小时的话。
            //    不加这句，两种原因就彻底分不开了。
            return Face(title: L("请求太频繁"),
                        detail: L("稍等几秒再试。要是每次都这样，去开放平台看套餐额度是不是用完了"),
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
