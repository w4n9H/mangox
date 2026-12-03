//
//  ToolCall.swift
//

import Foundation
import SwiftUI

enum ToolKind: String, Hashable, Codable, CaseIterable {
    case bash
    case read
    case grep
    case find
    case ls
    case edit
    case write
    case fetch
    case image
    /// P21: **生图**（`generate_image`，把文字画成图、花钱、落盘、进会话附件目录）。
    ///
    /// ⚠️ **不许复用上面的 `.image`**。那个是**读图**（`view_image` 之类，返回 base64 块、
    ///    落 `imagePaths`）。判据与 P18 里 `computerRead` / `computerAct` 必须分成两个 case
    ///    是同一条：**标签是回看时唯一的"它干了什么"的痕迹** —— 读图和生图合成一个，
    ///    事后就分不清"它看了图"还是"它花了钱"。
    /// ⚠️ 落 `.other` 的后果同 codemode 那条：`toolHead` 对 `.other` 先一步 return，
    ///    卡头会变成 `OTHER · generate_image · prompt=…`，而"用了哪一档"（钱花在哪）消失。
    case imageGen
    /// 通用"搜索"档。**2026-12-03 起不再有生产方** —— 三个联网工具各自归到下面那三档。
    /// 保留它只为一件事: **解码旧事件**。已落库的 `kind` 是字符串 `"search"`,
    /// 删掉这个 case 会让历史会话里所有博查卡片退成 `OTHER`（`ToolKind(rawValue:)` 返 nil）。
    case search
    /// 2026-12-03: 三个联网工具**各自一档**（boss: 「工具卡调整成 .bocha_web_search
    /// .deepseek_web_search .deepseek_web_fetch」）。
    ///
    /// ⚠️ **rawValue 与工具名逐字相同是这个设计的支点**: `label` 取 `rawValue`, 所以卡上直接
    ///    写着 `deepseek_web_search`。加 DeepSeek 的目的就是**交叉比对信息源** —— 两张卡要是
    ///    都显示一个笼统的 `search`, 回看时分不出哪条来自哪个引擎, 这个能力就等于白加。
    /// ⚠️ 下划线命名在这里是**刻意的**, 与本文件其余驼峰 case 不一致。别"顺手规范掉":
    ///    改成 `.deepseekWebSearch` 之后 rawValue 会变成 `deepseekWebSearch`, 与工具名分岔,
    ///    卡头标签当场就错, 而且 `Codable` 落库的键也跟着变 —— 旧数据解不回来。
    case bocha_web_search
    case deepseek_web_search
    case deepseek_web_fetch
    /// 留位: pi 0.85.1 内置 8 个工具 (read/bash/edit/write/find/grep/ls/powershell) **无 delegate**,
    /// 全项目当前**零生产方** —— 保留是为了让"扩展给的子代理工具"有确定归处, 不落 `other`。
    case delegate
    /// P13: codemode —— 模型**唯一**被暴露的工具, 自己是一段 JS 脚本, 在沙箱里内层调用别的工具。
    ///
    /// ⚠️ 它是**独立的一档范式**(换的是"模型怎么调工具"), 不是 bash 的同义tool ⇒ 必须有自己的
    /// 标签; 落 `other` 的后果不止"标签难看": `toolHead` 对 `.other` 走的是"真名占 title + args
    /// 退居 command"的兜底路, 而 codemode 的真名恒为 `codemode` ⇒ 卡头会变成
    /// `OTHER · codemode · code=…`(boss 实测报"codemode 显示不对"就是这个)。
    case codemode
    /// 未知工具的中性归类。**存在的意义 = 不再谎报**: 旧版 `kindFor` 的 `default` 把任何
    /// 未登记的工具一律标成 `read` ⇒ 装了 subagents / mcp-adapter 这类扩展后, 标签与颜色
    /// **一起错**, 且落库的 `kind` 已失真、事后无法分辨。宁可是诚实的 `OTHER`。
    /// ⚠️ 自己扩展注册的工具**不该**住这儿 —— 按名归位才是终点（见 `.search` / `.codemode`）。
    case other
    /// P18: 读界面 (`computer_read`) / 动界面 (`computer_act`)。
    ///
    /// ⚠️ **两个 case 而不是一个 `.computer`**: 它们是两档权限, 一次读和一次点击在
    /// 回看时问的是两个问题("它看到了什么" / "它改了什么"), 合成一个标签就只能靠 title 猜。
    /// 落 `other` 的后果与 codemode 那条同族 —— 而且更糟: `toolHead` 对 `.other` 走
    /// "真名占 title + 首个标量参数退居 command" 的兜底, 名次列会被 `computer_act` 占满。
    case computerRead
    case computerAct
    /// P18 批 2d: 打开 App (`computer_open`)。
    ///
    /// ⚠️ **第三个 case, 不并进 `.computerAct`**: 它查的是**读面**那道门, act 查的是操作面 ——
    ///    卡片标签是这两档权限在回看时唯一的痕迹。并在 act 里, 事后就分不清"它只是打开了
    ///    一个 App"还是"它进去按了东西"(前者只需读权限, 后者要动权限)。
    case computerOpen
    /// 2026-11-23: computer 的第四~六档**各自一个 kind**（boss 实测截图：三档全落 `OTHER`）。
    ///
    /// ⚠️ 为什么不并进 `.computerAct`（它们确实同属操作面那道门）:
    ///   ① 标签是回看时**唯一**的"用的是哪一档"痕迹。并进 act 之后卡上只剩
    ///      `computerAct · 微信 · type: "…"` —— 那一行读起来像 act 也能写文本；
    ///   ② `computer_keys` 是唯一能**一手删掉整篇正文**的档（11-19 的 `Cmd+A` 事故），
    ///      它必须能在轨迹页被**单独数出来**，混在 act 里就再也数不出"这一轮它按了几个组合键"。
    /// ⚠️ 卡头**不需要**改：`toolHead` 早就为这三档写好了（`tap (x,y)` / `type: …` / `keys: …`），
    ///    但那三段一直没被执行过 —— `kindFor` 把它们判成 `.other`，而 `toolHead` 对 `.other`
    ///    先一步 return 了。**只改归位，那三段活过来。**
    case computerTap
    case computerType
    case computerKeys
    /// 2026-11-23: 我们**自己的扩展**注册的三个工具（同 `.search` / `.codemode` 那一条:
    /// 「按名归位才是终点」，`OTHER` 只留给"连参数含义都不可知"的第三方扩展）。
    case followUp
    case feishuAttach
    case noteProposal

    /// 展示用名 = **原样工具名**（`rawValue`，小写；多词名自然成驼峰，如 `searchTools`）。
    ///
    /// ⚠️ **2026-10-09 boss 翻案**：原先这里是 `rawValue.uppercased()`（全大写），出自 2026-09-21
    /// 那条「trace 那里, 统一全大写英文」—— **该决定已废**, 不要再按它把这里改回大写。
    /// 改成原样的理由：标签与 pi 上报的工具名**逐字一致**，可以照着直接 grep 日志/会话文件；
    /// 全大写是"转写"，多一次映射就多一处对不上的可能。
    /// ⚠️ 范围：**只改工具标签**。轨迹页的 `USER` / `ASSISTANT` / `LLM` 是硬编码字符串
    /// （`TrajectoryView.swift:427/468/492/679`），**不吃这个属性**，仍是全大写（boss 同批拍板）。
    ///
    /// 四个消费点都吃这个属性：轨迹工具名 chip / 「`bash` × 5」折叠行 / 工具卡片的 kind tag
    /// (Chat + 轨迹**同源**) / `scripts/diag/toolcard_preview.py`。
    ///
    /// ⚠️ **只动展示, 不动 `rawValue`** —— 小写的 rawValue 既作 `Codable` 编解码键,
    /// 又是 pi 上报的工具名 (比对/派发都用它), 改它会同时打坏落库数据与工具识别。
    var label: String { rawValue }

    /// Default phase color (overridable per card via `phase`).
    ///
    /// ⚠️ 只在**轨迹页**用（卡片的 kind 标签色恒为中性，见 `ToolCallCardView.kindColor`）⇒
    /// 这里分组错了的后果是"轨迹里两类东西被涂成同一个色"，不是卡片变花。
    var defaultColor: Color {
        switch self {
        // 执行族: 真的动了手 / 把东西发出去了
        case .bash, .delegate, .codemode, .computerAct, .computerOpen,
             .computerTap, .computerType, .computerKeys, .feishuAttach:
            return CodexTheme.accent
        case .read, .grep, .find, .ls, .fetch, .search, .computerRead,
             .bocha_web_search, .deepseek_web_search, .deepseek_web_fetch:
            return CodexTheme.info
        case .edit, .write: return CodexTheme.toolDone
        // 「还没落地的产出」: 图还没回来 / 约定还没到点 / 提案还没被采纳。
        // ⚠️ `noteProposal` **不许**用 `toolDone` —— 那支绿的语义是"已经改了"，
        //    而提案在被人点采纳之前，笔记一个字节都没动。
        // ⚠️ `imageGen` 与 `.image` **同色**是有意的: 它们确实同族（都关于"图"），
        //    要区分的是**标签**（生图 vs 读图），不是颜色 —— 给它单开一支颜色只会让
        //    轨迹页多一个"这个色是什么意思"的问题。
        case .image, .imageGen, .followUp, .noteProposal: return CodexTheme.thinking
        case .other: return CodexTheme.textSecondary
        }
    }
}

extension ToolKind {
    /// 未知 rawValue → `.other`。**不让一个陌生 kind 把整条事件载荷解码搞崩**,
    /// 口径与 `kindFor` 的 `default` 一致 (宁可中性, 不可谎报 / 不可丢整条)。
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ToolKind(rawValue: raw) ?? .other
    }
}

struct ToolDetail: Hashable, Codable {
    let key: String
    let value: String

    init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }
}

struct ToolCall: Identifiable, Hashable, Codable {
    /// ⚠️ **只有 id 是 `let`, 其余一律 `var` + 就地改** —— 手写拷贝构造漏字段就是
    /// "某条路径上字段静默丢", 本文件已经踩过一次 (旧的 `withDetails` 漏掉 diffText)。
    /// 就地改没有这个失效模式; 值语义下每次改的都是副本, 不共享可变状态。
    let id: UUID
    var kind: ToolKind          // 唯一标识; 只有 `toolcall_end` 会用权威工具名升级 queued 卡
    var title: String           // path / target / file name
    var command: String?        // optional inline command shown in header
    /// Optional key/value rows rendered beneath the header (e.g. path / 输出).
    var details: [ToolDetail]
    var phase: ToolPhase
    var durationMs: Int?
    /// edit/write 审批时的 diff 预览文本 (行前缀 -/+；扩展侧生成, title 通道透传)。
    var diffText: String?
    /// 工具**产出**的图片在本机的路径 (pi 工具结果是 `AgentToolResult`, 其 `content[]` 里
    /// 可带 base64 `image` 块 —— 读图工具走的就是这条)。**存路径不存 base64**:
    /// 整个 `ToolCall` 会被 JSON 编进事件载荷落库, 内嵌 base64 会让 payload 膨胀到 MB 级。
    var imagePaths: [String]
    /// 父工具卡的 id —— **只有嵌套调用有**（codemode 脚本里的 `tools.bash(...)`）。
    ///
    /// pi 的 `tool_execution_*` 事件带 `parentToolCallId`（= 父调用的 callId，形如 `<父>/<n>`）。
    /// 子调用**不出自己的行**：渲染在父卡里面（与 pi 官方 TUI 同一口径 ——
    /// `interactive-mode.js` 里 `if (event.parentToolCallId) break;`）。
    /// `nil` = 模型直接调的工具 = 顶层行。
    ///
    /// ⚠️ 存的是**父卡的 UUID**（不是 pi 的 callId 字符串）：callId 只在进程内有效、不落库,
    ///    而这条字段要跟着卡片一起进 `events` 表, 重放时才认得回自己的父。
    var parentId: UUID?

    init(id: UUID = UUID(),
         kind: ToolKind,
         title: String,
         command: String? = nil,
         details: [ToolDetail] = [],
         phase: ToolPhase = .queued,
         durationMs: Int? = nil,
         diffText: String? = nil,
         imagePaths: [String] = [],
         parentId: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.command = command
        self.details = details
        self.phase = phase
        self.durationMs = durationMs
        self.diffText = diffText
        self.imagePaths = imagePaths
        self.parentId = parentId
    }

    /// Copy with a new phase (used when the user approves / denies a request).
    func withPhase(_ newPhase: ToolPhase) -> ToolCall {
        var c = self; c.phase = newPhase; return c
    }

    /// Attach diff preview (edit/write 审批时由 transport 解析 title 通道后挂上)。
    func withDiffText(_ text: String?) -> ToolCall {
        var c = self; c.diffText = text; return c
    }

    func withDetails(_ newDetails: [ToolDetail]) -> ToolCall {
        var c = self; c.details = newDetails; return c
    }

    /// 完成态三件事一起落 (details + 图片 + 时长) —— 拆成三次拷贝会让中间态短暂丢字段。
    func finalized(details: [ToolDetail], imagePaths: [String], durationMs: Int?) -> ToolCall {
        var c = self
        c.details = details
        c.imagePaths = imagePaths
        c.durationMs = durationMs
        c.phase = .done
        return c
    }
}

extension ToolCall {
    /// 旧事件数据无 diffText / imagePaths 字段 → 宽松解码。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(ToolKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        details = try c.decode([ToolDetail].self, forKey: .details)
        phase = try c.decode(ToolPhase.self, forKey: .phase)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        diffText = try c.decodeIfPresent(String.self, forKey: .diffText)
        imagePaths = try c.decodeIfPresent([String].self, forKey: .imagePaths) ?? []
        // 旧事件数据没有这一列（嵌套调用的父子关系是 2026-10-26 才落库的）⇒ 缺省 nil = 顶层行,
        // 老会话原样重放, 不会被"猜"成某个别条的子行。
        parentId = try c.decodeIfPresent(UUID.self, forKey: .parentId)
    }
}
