//
//  AgentTransport.swift
//  P3.0: UI 与 Agent 引擎的边界。
//  ChatStore 只消费事件做状态归并, 不关心对端是 mock 还是真实 ACP 进程。
//

import Foundation

/// UI 对审批卡的决定 (Approval footer 三按钮)。
enum PermissionDecision {
    case allow
    case deny
    case alwaysAllow
}

/// Agent → UI 的单向事件流 (呈现投影, 与 pi RPC / ACP 的事件语义一一对应)。
enum AgentEvent {
    case streamStarted
    /// 追加文本增量; messageID 首次出现时由 Store 自动建 assistant 块。
    case textChunk(messageID: UUID, delta: String)
    /// 追加思考增量; messageID 首次出现时由 Store 自动建 think 块。
    case thoughtChunk(messageID: UUID, delta: String)
    /// 某条流式消息落定 (isStreaming = false); usage = 该次 LLM 调用用量 (P5.0.1,
    /// 挂在边界最后一个落定块上; nil = 无上报)。
    case messageFinalized(messageID: UUID, usage: MessageUsage?)
    /// 工具卡相位变化, Store 按 toolId 定位消息并应用 (P3.2 ACP 换整对象 upsert)。
    case toolPhaseChanged(toolId: UUID, phase: ToolPhase)
    /// 工具卡整对象 upsert (按 ToolCall.id): 无则新建, 有则整体替换。
    case toolUpdated(ToolCall)
    /// P6.0②: 扩展 fire-and-forget 通知 (pi extension_ui_request / notify)。
    /// type = notifyType (info/warning/error)。
    case extensionNotify(type: String, message: String)
    /// P6.1.1: 流式期用量 tick (message_update 顶层累计 usage, 500ms 节流)。
    case usageTick(SessionStats)
    /// P6.1.2: 回合过程态 (agent_start/auto_retry/compaction/queue/summarization 驱动)。
    case phaseChanged(RuntimePhase)
    /// 2026-12-09: pi 把一条 **user 消息真的送进了上下文**（`message_start` 且 `role == "user"`）。
    ///
    /// 这是"中途补充已投递"的**唯一权威判据**（实测 2026-12-09，`/tmp/pi-steer-test`）：
    /// 顺序恒为 `queue_update` 清空 → 本事件 → 下一条 assistant。
    /// ⚠️ 为什么不用 `queue_update.steering` 的条数/原文判断"我那句被取走了":
    ///    用户可能连打两条一样的（"继续" / "继续"）⇒ 按原文比会把"取走一条"看成"还在"，
    ///    按条数比又分不清是哪一条。只有这条回执是"一条一次"的。
    case userMessageDelivered(text: String)
    /// 上下文压缩**成功** (pi `compaction_end` 带 result)。
    ///
    /// 与 `.extensionNotify` 那条一次性横幅**并存**, 两者管的是不同的事:
    /// 横幅说"刚刚发生了什么"(8s 后消失), 这个事件让 Store 在消息流里落一条**常驻**标记,
    /// 并在当场改写上下文统计 (pi 压缩后 `contextUsage.tokens/percent` 报 null,
    /// 不接管的话底栏会一直挂着**压缩前**的旧百分比)。
    /// ⚠️ 中止/失败**不发**这个事件 —— 什么都没变, 只留横幅 (与 `.compaction` case 的立场一致)。
    /// `reason` = pi 原值 (`manual` / `threshold` / `overflow`)。
    /// **刻意是 String 不是枚举**: 这是第三方契约值, pi 加第四种原因时, 枚举要么 decode 失败
    /// 把整条事实丢掉, 要么得写自定义容错; 而 UI 只需要分辨「用户手动」与「引擎自动」两档 ——
    /// 把判据放在渲染期, 不认识的原因也能照实保留下来。
    /// `firstKeptEntryID` = pi 的**切点**（`firstKeptEntryId`，8 位短 id，指向保留段的起点）。
    /// 2026-12-09 实测：压缩后 `get_messages` 的 projection 从 159 条掉到 50 条，第 [1] 条
    /// `role` 变成 `compactionSummary` —— 而 MangoX 本地历史**一条不少**。
    /// ⇒ 存它不是为了现在画图（现在按时间画就够），是为了**以后能把界面上的分界线对齐到
    /// 真实切点**、并据此回 JSONL 里捞出那条 summary（`summary` 刻意不存，见 `MessageModels`）。
    /// 老数据/老引擎给不出时为 nil，渲染侧要能容忍。
    case contextCompacted(tokensBefore: Int, tokensAfter: Int, reason: String,
                          firstKeptEntryID: String?)
    /// 引擎**正常收尾却一个字节都没产出** —— 一整个回合没有正文 / 思考 / 工具卡。
    ///
    /// 2026-10-21 实测（不是推断）: 定时任务 pin 的模型已从模型表下线 ⇒ pi 只 warn 一句
    /// `Using custom model id` 照旧把请求发出去 ⇒ API 回 `404 page not found` ⇒ pi 把这个
    /// 错误**吃成一个空回合**（`agent_start` → 一条 content 为空的 assistant `message_end`
    /// → `agent_settled(aborted:false)`）。进程不退出、不报错、`sawAnyRPC` 为真 ⇒
    /// 启动失败那条判据（`reportEngineSilence`）**完全管不着**。用户看到的就是"点了没反应"。
    ///
    /// 判据为什么在传输层而不是 Store 层: "这一回合产出过什么"**只有引擎侧知道** ——
    /// 会话被切走之后，已落定的块不会搬进 `liveTurns` 镜像（`selectConversation` 只搬
    /// 未落定的流式块 / 非终态工具卡），所以 Store 侧无论数 `messages` 还是数镜像，
    /// 都会把"有产出但用户不在场"误判成空回合。
    ///
    /// `model` = 本回合真正下发给 pi 的 `provider/modelId`（nil = 没下发过，用的是 pi 自带缺省）。
    case emptyTurn(model: String?)
    case streamEnded
}

/// P7-M6b: 随 prompt 发送的图片 (原始字节 + mime; pi 侧 RPC 编码 base64)。
struct OutgoingImage: Hashable {
    let data: Data
    let mimeType: String
}

@MainActor
protocol AgentTransport: AnyObject {
    var delegate: (any AgentTransportDelegate)? { get set }
    /// 发送一轮 prompt (regenerate 复用同一入口; images = P7-M6b 图片附件, 编码进 RPC images 数组)。
    func send(prompt: String, images: [OutgoingImage])
    /// 取消在途生成。
    func cancel()
    /// 对审批卡作出决定。
    func respondToPermission(toolId: UUID, decision: PermissionDecision)
    /// 同步审批策略 (askApproval 开关即时生效; pi 侧由客户端自动应答实现)。
    /// true = 交互弹卡, false = 全放行。
    func updateApprovalPolicy(askApproval: Bool)
    /// P10.2a-0: 直接指定裁决档 (邮箱哨兵 = .autoJudge: 危险命令 deny 且不阻塞)。
    func updateApprovalMode(_ mode: ApprovalMode)
    /// 同步工作目录 (P3.4: project 会话绑定 pi 的 cwd; nil = 无项目, 用 home)。
    func updateWorkingDirectory(_ path: String?)
    /// P3.5: 拉取对端能力上报 (当前模型/思考级别 + 可用模型清单)。spawn 后自动触发。
    func refreshCapabilities()
    /// P3.5: 运行时切换模型 (pi: set_model {provider, modelId})。
    func setModel(provider: String, modelId: String)
    /// P3.5: 运行时切换思考级别 (pi: set_thinking_level {level})。
    func setThinkingLevel(_ level: String)
    /// P3.7: 下发知识注入块 (spawn 期 system prompt)。nil = 无知识。
    /// 注意: 只影响下次引擎拉起, 变更后需 restartEngine() 立即生效。
    func updateKnowledgeContext(_ text: String?)
    /// P3.7: 重启引擎进程 (使最新注入块生效; 丢进程内对话记忆)。
    func restartEngine()
    /// P3.10: 下发 bash 学习白名单 (弹卡"始终允许"沉淀的首 token 集)。
    func updateBashWhitelist(_ tokens: Set<String>)
    /// P3.11: 下发托管扩展加载列表 (spawn 期 --extension, 变更需重启引擎生效)。
    func updateExtensions(_ paths: [String])
    /// 会话绑定: UI 会话 ↔ 引擎侧对话记忆。nil = ephemeral (fire 轮次, 不持久化);
    /// 非 nil = 绑定该 UI 会话的持久 transcript (pi: --session <file>, 重启自动恢复,
    /// 进程重启/切项目/App 重启都不再失忆)。变更时引擎需重载。
    func updateSessionBinding(_ sessionId: UUID?)
    /// App 退出时调用: 终止在途引擎进程 (per-turn 架构下孤儿 pi 会继续烧 token 跑完回合)。
    func shutdown()
    /// P6.2.3: 导出会话 HTML (pi export_html; 进程不活则临时拉起)。
    /// 完成后经 delegate didFinishExportHTMLPath 上报 (path nil = 失败)。
    func exportHTML(outputPath: String)
    /// 2026-12-09: 手动压缩上下文 (pi `compact`)。
    ///
    /// ⚠️ pi 收到它**第一件事是 abort 当前回合**（`agent-session.js:2336`）⇒ 调用方必须在
    ///    回合在跑时把入口禁掉。Store 侧另有一道守卫（`ChatStore.compactContext`）——
    ///    两道都要："按钮灰了"和"发不出去"是两件事。
    /// 失败经 delegate `didFailCompaction` 上报；成功什么都不发 —— `compaction_end`
    /// 事件自己会把常驻分界线、横幅、底栏百分比全部带出来。
    /// - Parameter customInstructions: v1 恒 nil（pi 支持一句"重点保留什么"，先留口子）。
    func compactContext(customInstructions: String?)
    /// 2026-12-09: 回合进行中**插一句**（pi `steer`）。
    ///
    /// 语义（pi 1.7.0 `rpc-commands.md:46`）: 这句不在当前 LLM 调用里生效，而是等**当前
    /// assistant 这轮的工具体跑完、下一次 LLM 调用之前**插进上下文。不 abort、不改写已发出的回复。
    /// 实测（`/tmp/pi-steer-test`）: 回执 0.00s 返回 `disposition:"queued"`，随后立刻发
    /// `queue_update`；真正投递时先清队列，再发 `message_start(role=user)`。
    ///
    /// ⚠️ 回合已经结束的竞态下 pi **照样回 success**，然后把它挂在队列里**永不执行**，
    ///    并且会在**下一次任意 prompt 时**被一起抽走（顺序还会倒置）。调用方必须自己兜底
    ///    （`ChatStore` 的 1.5s 检查 → `clearSteerQueue` → 正常发送）。
    /// 失败经 `didFailSteer` 上报；成功什么都不发 —— 投递由 `.userMessageDelivered` 说话。
    func steer(text: String, images: [OutgoingImage])
    /// 2026-12-09: 清空 pi 侧的 steering / followUp 队列，**并把原文返回**（pi `clear_queue`）。
    ///
    /// 实测返回形状 `{"steering":["…"],"followUp":[]}` —— 纯文本，**图片不返还**。
    /// 两个用途共用它: ① 撤回（把排在队里那句拿回来）② 合并（拿回旧的那句，拼上新的一句重发）。
    /// 结果经 `didClearSteerQueue` 上报。
    func clearSteerQueue()
    /// P6.3.1: 显式会话文件路径绑定 (优先于 UUID 派生路径; 侧问 fork 产物专用,
    /// 产物文件名 = <时间戳>_<uuid>.jsonl, 无法派生, 只能回读)。
    func updateSessionFilePath(_ path: String?)
    /// P6.3.1: 下一回合 spawn 带 --fork <sourceFile> (--session 互斥, 不可同传)。
    /// spawn 后经 get_state.sessionFile 回读产物路径, 走 delegate didReadSessionFile。
    func startForkSession(sourceFile: String)
    /// P7-M3: 下发自管模型物化产物 (nil = 无自管模型; spawn 注 PI_CODING_AGENT_DIR + 落盘)。
    func updatePIConfig(_ output: ModelMaterializer.Output?)
    /// P7-M4: 下发模式档位 (spawn 期 --tools / 扩展挂载矩阵; per-turn 语义, 下回合生效)。
    func updateMode(_ mode: AgentMode)
    /// P15.3: 下发 dream 的 spool 落点 (nil = 这一回合不是 dream)。
    ///
    /// **per-turn 实例级**, 与 `updateMode` 同一层 —— 刻意不做成档位（那会出现在用户能选的
    /// 档位菜单里 ⇒ 主会话也能挂上 dream 扩展）也不做成全局（那会污染别的会话）。
    /// 它同时是 dream 的**第二道闸门**: 只有这一份 transport 知道 spool 在哪。
    func updateDreamSpool(_ spool: String?)
    /// S15c: 下发「飞书发附件」的 spool 落点 (nil = 这一回合不是飞书轮)。
    ///
    /// **per-turn 实例级**, 与 `updateDreamSpool` 同一层但**不是同一件事**: 那个是任务语义,
    /// 这个是"人是从飞书私聊发起的"。判据在 `RemoteChannelService`（那个 sid 在不在
    /// `remoteTurns` / `execReplies` 里）, 所以定时巡检 / fire 永远拿不到它。
    func updateAttachSpool(_ spool: String?)
    /// 2026-11-23: 下发 follow-up 的 spool 落点 (nil = 这一回合不归任何任务)。
    ///
    /// **per-turn 实例级**, 与前两个同一层但又是第三件事: dream 是"跑一次提炼", attach 是
    /// "人从飞书来的", 这个是"这一轮属于某个任务" —— 合成一个变量会让三重闸门互相摘掉对方。
    /// 判据在 `SchedulerService.beginFollowUpTurn`（任务反查）, 所以普通会话永远拿不到它。
    func updateFollowUpSpool(_ spool: String?)
    /// 2026-11-24 (P20): 派活的 spool 下发 (nil = 这一轮不是 main 在派活)。
    ///
    /// **per-turn 实例级**, 与前面四个同一层但又是另一件事。判据在
    /// `SchedulerService.beginDelegationTurn`（role == .main 且配额 > 0）——
    /// worker 与普通会话永远拿不到它, 所以"worker 再往下派"在结构上不成立。
    func updateDelegateSpool(_ spool: String?)
    /// P19: 这一回合的 system 注入段（nil = 不注入）。走 `--append-system-prompt`，
    /// **不进 user prompt**（实测: 落成 `role=system` 的 addendum 段，下次 spawn 被替换、
    /// 不累积 —— 见 docs/P19 §02）。spawn 期定格 ⇒ `spawnedExtraSystem` 变了要重启进程。
    func updateExtraSystemPrompt(_ text: String?)
    /// P19: 执行回合的守卫（nil = 这一回合不是执行轮）。审批桥据此在**弹卡之前**过红线 ——
    /// 红线恒拒，任何授权都不放行，所以它必须发生在"问人"之前。
    func updateExecutionGuard(_ guardValue: ExecutionGuard?)
    /// P10.1b: 下发博查 API Key (nil = 未配置; spawn 期注入 `MANGOX_BOCHA_KEY` env)。
    ///
    /// **实例级**, 与 `updateDreamSpool` 同一层 —— 但语义不同: 那个是**任务**语义（只有 dream
    /// 的那次 fire 有值）, 这个是**配置**投影（本机配没配联网搜索）。变更后需重启引擎才生效。
    func updateWebSearchKey(_ key: String?)
    /// 2026-12-03: 下发 DeepSeek 搜索 API Key (nil = 未配置; spawn 期注入 `MANGOX_DEEPSEEK_KEY`)。
    ///
    /// 与 `updateWebSearchKey` **同层同语义, 只是另一把钥匙**: 两个引擎各自一份配置，
    /// 合成一个字段就只能"要么都配、要么都不配"。变更后同样需重启引擎才生效。
    func updateDeepSeekWebKey(_ key: String?)
    /// P10.2b: 本回合 `autoJudge` 档拦下的命令 (回执写"卡在哪"的数据来源; 空 = 无拦截)。
    /// 语义: 调用时机在回合**落定后**、下一次 `send` 前 (send 时清零)。
    var autoJudgeBlocks: [AutoJudgeBlock] { get }
    /// P19 S6: 执行轮的过闸落痕（按步骤号归并，`send` 时清零）。空 = 这一回合没有执行守卫。
    ///
    /// 收尾时按它写 `agent_finding_actions` —— 与 `autoJudgeBlocks` 同一层、同一时机，
    /// 所以"回合落定后读"这件事两边不会漂。
    var execActions: [Int: ExecAction] { get }
}

/// P3.5: 对端上报的可用模型 (pi modelRegistry 条目的保守投影)。
struct AgentModelInfo: Hashable {
    let provider: String
    let id: String
    /// 显示名 (pi 侧 name 字段, 如 "DeepSeek V4 Flash"); 空则回落 id。
    var name: String = ""
    /// 模型支持的思考级别 (按 pi getSupportedThinkingLevels 语义计算:
    /// reasoning=false → 仅 off; reasoning=true → off..high 默认支持 (显式 null 才剔除),
    /// xhigh / max 仅在 thinkingLevelMap 显式给出时支持); 空 = 单条菜单。
    var supportedLevels: [ThinkingLevel] = []
    var label: String { name.isEmpty ? id : name }
}

/// P3.5: pi 支持的思考级别全集 (--thinking 文档与 set_thinking_level 一致)。
/// ⚠️ **顺序 = 滑轨停靠顺序**, 且与 pi 侧规范序 `EXTENDED_THINKING_LEVELS` 逐字一致
/// (`pi-ai` dist/models.js) ⇒ **新档位只能追加在末尾** (插中间会挪位; 档位落库落的是
/// `rawValue` 文本而非序号, 故追加无迁移风险)。
enum ThinkingLevel: String, CaseIterable, Identifiable {
    // P12.2: 补 `max`。0.83.0 起 `--thinking` 就有这档, MangoX 自 P3.5 起一直缺
    // ⇒ `ProviderPresets` 给 DeepSeek 写的 `{"max":"max"}` 是**死数据** (UI 上永远出不来)。
    case off, minimal, low, medium, high, xhigh, max
    var id: String { rawValue }

    /// 界面标签。⚠️ 2026-10-19 口径变更: 原注释写「英文常量, 不走 `L()`（档位名保持单一写法）」,
    /// boss 拍板推翻 —— 中文模式下的模型 pill 会显示 `High`, 与旁边中文界面对不上。
    /// ⚠️ `rawValue` 是**契约 token** (spawn 的 `--thinking` 与 `set_thinking_level` 逐字使用),
    /// 任何显示都不得回写它; 本地化只在这层。计算属性 ⇒ 切语言即时跟随。
    var displayName: String {
        switch self {
        case .off: L("关")
        case .minimal: L("极简")
        case .low: L("低")
        case .medium: L("中")
        case .high: L("高")
        case .xhigh: L("超高")
        case .max: L("最高")
        }
    }

    /// pi `getSupportedThinkingLevels` 语义的**唯一实现**。
    /// (2026-09-23 合并: 此前 `ManagedModel` 与 `PiRpcTransport` 各抄一份, 靠注释维持同步 ——
    ///  两份实现在 map **缺键**时结果不同, 已经漂移。)
    ///
    /// - `reasoning == false` → 仅 `.off`
    /// - `reasoning == true`  → `off..high` **默认支持**, map 中显式 `null` 剔除
    /// - `xhigh` / `max` 例外: 仅在 map **显式给出该键**时支持
    ///   (P12.2 读 `pi-ai` dist/models.js 实证: `if (level === "xhigh" || level === "max")
    ///    return mapped !== undefined;` —— **两档同规则**, 原先只写 `xhigh` 是照抄来的猜测)
    /// - ⚠️ **map 缺键 = 未提及 = 默认支持** —— 这是黑名单语义, 不是"只列出的才支持"
    static func supported(reasoning: Bool, map: [String: Any]) -> [ThinkingLevel] {
        guard reasoning else { return [.off] }
        return allCases.filter { lv in
            let mapped = map[lv.rawValue]
            if let v = mapped, v is NSNull { return false }
            if (lv == .xhigh || lv == .max) && mapped == nil { return false }
            return true
        }
    }
}

@MainActor
protocol AgentTransportDelegate: AnyObject {
    func transport(_ transport: any AgentTransport, didEmit event: AgentEvent)
    /// P3.5: 当前模型/思考级别上报 (get_state)。
    func transport(_ transport: any AgentTransport,
                   didUpdateModelState provider: String, modelId: String, thinkingLevel: String)
    /// P3.5: 可用模型清单上报 (get_available_models)。
    func transport(_ transport: any AgentTransport, didReportModels: [AgentModelInfo])
    /// P6.1.1: 会话统计上报 (get_session_stats; spawn 期 + settled 拆进程前各拉一次)。
    func transport(_ transport: any AgentTransport, didReportSessionStats stats: SessionStats)
    /// P6.2.3: HTML 导出完成上报。path = 产物路径 (nil = 失败/超时)。
    func transport(_ transport: any AgentTransport, didFinishExportHTMLPath path: String?)
    /// P6.3.1: fork 产物路径回读 (get_state.sessionFile)。nil = 回读失败 (进程退出前未拿到)。
    func transport(_ transport: any AgentTransport, didReadSessionFile path: String?)
    /// 2026-12-09: 手动压缩上下文**失败**（`compact` 的 response.success == false）。
    ///
    /// 成功**不走这里** —— 那是 `AgentEvent.contextCompacted` 的活（它同时落常驻分界线
    /// 与底栏百分比）。分成两条是因为它们的消费者不同：成功要改会话数据，失败只要一句话。
    /// text 已经过 `PiRpcTransport.compactionErrorText` 翻译（剥前缀 / 认得出的给中文 /
    /// 认不出的截断保留原样），UI 直接上屏，别再包一层"压缩失败："。
    func transport(_ transport: any AgentTransport, didFailCompaction text: String)
    /// 2026-12-09: `steer` 被引擎拒了（`success == false`）。
    func transport(_ transport: any AgentTransport, didFailSteer text: String)
    /// 2026-12-09: `clear_queue` 的结果（撤回 / 合并两条路共用）。
    /// **返回的是 pi 队列里真实剩下的原文** —— 调用方必须拿它核对自己那条在不在，
    /// 不能假定"我调了清空所以就清掉了"（那句可能已经被投递出去了）。
    func transport(_ transport: any AgentTransport,
                   didClearSteerQueue steering: [String], followUp: [String], ok: Bool)
    /// P12.1a: 引擎启动失败 (spawn 后一直无上行, 或启动即退出)。
    /// **非会话归属** —— 引擎能不能起来是全局事实, 探测实例与池实例都会走这里;
    /// diagnosis 已拼好 (退出码 / stderr 尾部 / 找过的二进制路径), 供 UI 原样展示。
    func transport(_ transport: any AgentTransport, didFailEngineWithDiagnosis diagnosis: String)
}

extension AgentTransportDelegate {
    // 默认空实现: Mock 等不关心能力上报的 delegate 少写样板。
    func transport(_ transport: any AgentTransport,
                   didUpdateModelState provider: String, modelId: String, thinkingLevel: String) {}
    func transport(_ transport: any AgentTransport, didReportModels: [AgentModelInfo]) {}
    func transport(_ transport: any AgentTransport, didReportSessionStats stats: SessionStats) {}
    func transport(_ transport: any AgentTransport, didFinishExportHTMLPath path: String?) {}
    /// 2026-12-09: 手动压缩失败（Mock 无进程 ⇒ 默认空实现）。
    func transport(_ transport: any AgentTransport, didFailCompaction text: String) {}
    /// 2026-12-09: steer 失败（Mock 无队列 ⇒ 默认空实现）。
    func transport(_ transport: any AgentTransport, didFailSteer text: String) {}
    /// 2026-12-09: clear_queue 结果（Mock 无队列 ⇒ 默认空实现）。
    func transport(_ transport: any AgentTransport,
                   didClearSteerQueue steering: [String], followUp: [String], ok: Bool) {}
    func transport(_ transport: any AgentTransport, didReadSessionFile path: String?) {}
    func transport(_ transport: any AgentTransport, didFailEngineWithDiagnosis diagnosis: String) {}
}

extension AgentTransport {
    // 默认空实现: Mock 无进程/注入概念, 零样板。
    func updateKnowledgeContext(_ text: String?) {}
    func restartEngine() {}
    /// P3.10: 下发 bash 学习白名单 (弹卡"始终允许"沉淀的首 token 集)。
    func updateBashWhitelist(_ tokens: Set<String>) {}
    /// P3.11: 下发托管扩展加载列表 (spawn 期 --extension, 变更需重启引擎生效)。
    func updateExtensions(_ paths: [String]) {}
    /// 会话绑定 (Mock 无进程, 空实现)。
    func updateSessionBinding(_ sessionId: UUID?) {}
    /// 退出清理 (Mock 无进程, 空实现)。
    func shutdown() {}
    /// HTML 导出 (Mock 无进程, 空实现; 真实路径由 PiRpcTransport 实现)。
    func exportHTML(outputPath: String) {}
    /// 2026-12-09: 手动压缩 (Mock 无进程, 空实现; 冒烟用 MockTransport 覆盖并记录)。
    func compactContext(customInstructions: String?) {}
    /// 2026-12-09: 中途插话 (Mock 无队列 ⇒ 默认空实现; MockTransport 覆盖并记录)。
    func steer(text: String, images: [OutgoingImage]) {}
    /// 2026-12-09: 清空 steering 队列 (Mock 无队列 ⇒ 默认空实现; MockTransport 覆盖并记录)。
    func clearSteerQueue() {}
    /// P6.3.1: 显式会话文件绑定 (Mock 无进程, 空实现)。
    func updateSessionFilePath(_ path: String?) {}
    /// P6.3.1: fork 会话 (Mock 无进程, 空实现)。
    func startForkSession(sourceFile: String) {}
    /// P7-M3: 物化产物下发 (Mock 无进程, 空实现)。
    func updatePIConfig(_ output: ModelMaterializer.Output?) {}
    /// P7-M4: 模式档位下发 (Mock 无进程, 空实现)。
    func updateMode(_ mode: AgentMode) {}
    /// P15.3: dream spool 下发 (Mock 无进程 ⇒ 不落盘的实现看不见它)。
    ///
    /// ⚠️ MockTransport **覆盖**了它并记下最后一次的值 —— 空实现会让"普通回合有没有把它清回 nil"
    /// 变成不可断言的一件事, 而那正是 `ChatStore.beginTurn` 里那个无条件赋值要防的错。
    func updateDreamSpool(_ spool: String?) {}
    /// S15c: 飞书附件 spool 下发 (Mock 无进程 ⇒ 默认空实现; MockTransport 覆盖并记录)。
    func updateAttachSpool(_ spool: String?) {}
    /// 2026-11-23: follow-up spool 下发 (同 `updateDreamSpool` —— MockTransport 覆盖并记录,
    /// 空实现会让"普通回合有没有把它清回 nil"变成不可断言的一件事)。
    func updateFollowUpSpool(_ spool: String?) {}
    /// 2026-11-24: 派活 spool 下发 (同 `updateFollowUpSpool` —— MockTransport 覆盖并记录)。
    func updateDelegateSpool(_ spool: String?) {}
    /// P10.2a-0: 裁决档下发 (Mock 无审批桥, 空实现)。
    func updateApprovalMode(_ mode: ApprovalMode) {}
    /// P10.2b: 拦截记录 (Mock 无审批桥 → 恒空; 冒烟用 MockTransport.autoJudgeBlocks 注入)。
    var autoJudgeBlocks: [AutoJudgeBlock] { [] }
    /// P19 S6: 执行落痕 (Mock 无审批桥 → 恒空; 冒烟用 MockTransport.execActions 注入)。
    var execActions: [Int: ExecAction] { [:] }
}
