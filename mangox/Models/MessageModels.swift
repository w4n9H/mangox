//
//  MessageModels.swift
//

import Foundation

enum MessageRole: String, Codable, Hashable {
    case user, assistant, system
}

/// Message content variants.
/// - text       : plain assistant text
/// - think      : collapsible "思考过程" card (amber left rail)
/// - tool       : tool call card (colored left rail + label)
/// - plan       : plan question card with options
/// - compaction : 上下文压缩的**常驻**系统标记 (见该 case 的注释)
enum MessageContent: Hashable, Codable {
    case text(String)
    case think(String)
    case tool(ToolCall)
    case plan(PlanQuestion)
    /// 上下文压缩成功的**常驻**标记 (role 恒 `.system`)。
    ///
    /// 为什么必须有它: pi 压缩后**原始条目仍在磁盘**(消息列表看起来没变短), 但模型侧
    /// 只剩摘要 + 最近 `keepRecentTokens` —— 于是 UI 上最可信的那块(往上翻到的原文)
    /// 恰好是模型已经看不见的部分, 而底栏那两条提示(胶囊 / 横幅)**都会飘走**。
    ///
    /// 为什么存结构化字段而不是拼好的一句话:
    /// ① 文案要在**渲染期**取词 (存字符串 = 切语言后这条永远停在旧语言);
    /// ② 数字是**证据** —— 存下来才能在回看时知道这次压缩付出了多少。
    ///
    /// `reason` = pi 的原值 (`manual` / `threshold` / `overflow`), **刻意是 String**:
    /// 第三方契约值, 不认识的原因也要照实存下来 (枚举 decode 失败会让整条事实消失)。
    /// 它是"谁触发的"这一维 —— 回看时"我自己压的"和"它自己压的"是两件事。
    ///
    /// ⚠️ 只有**成功**压缩才落这个 case。中止/失败仍走 8s 横幅 —— 什么都没变,
    ///    不值得在历史里留一行(失败信息归 Trace, 常驻行只记"事实发生过的改变")。
    ///
    /// `firstKeptEntryID` = pi 的**切点**（现场实测是 8 位短 id，如 `7b95e443`）。
    /// 存它不为了现在画图（界面上那条线按时间画就够），是为了两件以后一定会要的事：
    /// ① 把分界线对齐到**真实**切点，而不是"压缩发生的那一刻"；
    /// ② 拿它回 pi 的 JSONL 里捞那条 summary —— **summary 刻意不存**：它 4~6KB/次，
    ///    存进消息就等于进 `replayMessages` 每次切会话的全量解码热路径，而它一年看不了
    ///    两次。索引（几十字节）进库，内容留在原处，这是这两件事唯一说得通的边界。
    /// ⚠️ **可选**，且必须是可选：0.4.11 及更早写下的库里没有这个键，合成 Codable 会
    ///    解成 nil ⇒ 老库照常打开（冒烟 `T-COMPACT ④` 拿一条旧 JSON 钉住这件事）。
    ///    反过来新库被老版本打开时，多余的键会被忽略，也安全。
    case compaction(tokensBefore: Int, tokensAfter: Int, reason: String,
                    firstKeptEntryID: String?)
}

/// P5.0.1: 单次 LLM 调用的用量 (pi message_end 捕获; 轨迹视图/将来成本计算的数据源)。
struct MessageUsage: Hashable, Codable {
    var input: Int = 0
    var output: Int = 0
    var cacheRead: Int = 0
    var cacheWrite: Int = 0
    var reasoning: Int = 0
    var totalTokens: Int = 0
    /// P6.0③: pi 按 model registry 单价算好的本次调用成本 (USD); nil = 无上报/旧数据。
    var costUSD: Double?
    /// 消息级模型 (中途切模型不串)。
    var model: String?
    /// 本次调用的 call id (pi responseId)。
    var responseId: String?

    /// **单次调用**的缓存命中率 (%), 口径与 `SessionStats.cachePercent` 完全一致:
    /// `cacheRead / (input + cacheRead)`。
    /// ⚠️ 分母**不含 output/reasoning** —— 缓存只影响输入侧; 拿 totalTokens 当分母会把
    /// 输出也算进去, 长回答的命中率会被稀释成看起来"缓存没生效"。
    /// `nil` = 分子分母都是 0 (没走缓存也没输入, 或旧数据), UI 该整段不显示而不是报 0%。
    var cachePercent: Double? {
        let denom = input + cacheRead
        guard denom > 0 else { return nil }
        return Double(cacheRead) / Double(denom) * 100
    }
}

struct ChatMessage: Identifiable, Hashable, Codable {
    let id: UUID
    let role: MessageRole
    var content: MessageContent
    let timestamp: Date
    var isStreaming: Bool
    /// 该消息产出的 LLM 用量 (assistant 专属; nil = 未上报/旧数据)。
    var usage: MessageUsage?
    /// P7-M6: 用户消息图片附件 (路径+尺寸+mime, 磁盘存原图; nil = 无/旧数据)。
    var attachments: [Attachment]?
    /// 2026-12-09: 这条用户消息**还在 pi 的 steering 队列里**，尚未被投递进上下文。
    ///
    /// 只有 `true` 有含义（`nil` = 正常消息 / 老数据）。**刻意用可选**：0.4.12 及更早写下的
    /// 库里没有这个键，合成 Codable 会把它解成 nil ⇒ 老库照常打开（同 `firstKeptEntryID` 那族，
    /// 冒烟 `T-COMPACT ④` 是同一个先例）。
    ///
    /// 它必须**落库**，不能只活在内存里：排队窗口最长能到"当前这轮工具跑完"（实测几分钟），
    /// 期间用户完全可能切走再切回、或者 App 崩掉。不落库就会出现两种谎：
    /// ① 切回来那句凭空消失（而 pi 里还挂着，过一会儿突然贴上来）；
    /// ② 崩溃后重放看不出"这句可能没送到"，跟真送出去的正文长得一模一样。
    var pendingDelivery: Bool?

    init(id: UUID = UUID(),
         role: MessageRole,
         content: MessageContent,
         timestamp: Date = .now,
         isStreaming: Bool = false,
         usage: MessageUsage? = nil,
         attachments: [Attachment]? = nil,
         pendingDelivery: Bool? = nil) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.isStreaming = isStreaming
        self.usage = usage
        self.attachments = attachments
        self.pendingDelivery = pendingDelivery
    }
}
