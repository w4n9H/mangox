//
//  ChatStore.swift
//  Centralized in-memory state driving the UI.
//  P3.0: Agent 生成/审批逻辑已下沉到 AgentTransport, 这里只做事件归并 + UI 状态。
//  P9.1a: 自 Mock/MockData.swift 物理迁移改名 (零代码改动)。
//

import Foundation
import SwiftUI
import AppKit
import Combine

/// P5.0.2: 主区底档 (TopBar 胶囊二选一)。
enum CapsuleMode: Hashable {
    case chat, trajectory
}

/// 一轮是**谁**叫起来的（2026-11-30）。
///
/// **唯一用途 = 跑完了要不要出声。** 不参与审批、围栏、记账中的任何判断。
///
/// ⚠️ 为什么在 `beginTurn` 记一笔，而不是等 `.streamEnded` 那一刻去推断：
///    收尾时各种 fire 的登记表其实还没清（`finish*` 在 `done` 之后才跑），靠推断也能得到
///    答案 —— 但那是**猜**。以后多一种 fire、或者哪种 fire 换了入口，推断就会静默改判，
///    而"多响了一句"这种错没人会去查。按**发起时的参数**记，是唯一有确定答案的地方。
enum TurnOrigin {
    /// 人在输入框回车（含截图热键、侧问 —— 都是人当场发起的）。
    case person
    /// 助理日志会话里的对话轮（人在这场会话里问的那一句）。
    case dialogue
    /// 巡检轮（P19 定时巡检）。
    case watch
    /// agent 自己约的那几条时刻（2026-11-23）。
    case followUp
    /// P15.3 dream 提案。
    case dream
    /// 执行助理（P19 S6）。
    case exec
    /// 兜底：没被任何入口认领的轮次。**当无人值守处理** —— 宁可少说一句。
    case background

    /// 跑完了要不要说「Boss, all done.」
    ///
    /// **只有"人亲手问的那一句"才报完成**（2026-11-30 boss 拍板收窄到这一步）：
    ///   · `person` 主对话 —— 你问了一句就去干别的了，这条是"回来收菜"的招呼；
    ///   · `dialogue` 对话轮 —— 同上，只是发生在助理日志会话里。
    ///
    /// 其余一律静。**不是"助理不重要"，而是它们不欠你一句汇报**：
    ///   · 巡检 / follow-up 是**定时或自主**跑起来的，不是你点的。巡检真有事要说，
    ///     走的是 `waiting`（「等你拍板」）—— 那是**事件**，跟谁点的无关，所以不归这里管。
    ///     巡检"这轮没发现事"更不值得把你叫过来。
    ///   · dream 只出提案（人在收件箱看到）；
    ///   · 执行助理走回写与回执；
    ///   · `background` 兜底 —— 连谁叫起来的都不知道。
    ///
    /// ⚠️ 这几类的 `case` **仍然留着**（不并进 `background`），两个原因：
    ///    ① 冒烟按**名字**断言，标签糊了红了看不出是哪一类出的问题；
    ///    ② 它们的"别的出口"本身就是该记住的知识（写在这里比写在文档里活得久）。
    var speaksWhenDone: Bool {
        switch self {
        case .person, .dialogue: true
        case .watch, .followUp, .dream, .exec, .background: false
        }
    }

    /// 由 `beginTurn` 的几个"只有 fire 才会传"的参数判定。抽成纯函数是为了能被冒烟直接断言
    /// —— 这条规则最容易在加新 fire 时被静默改掉，而它错了只有耳朵能发现。
    ///
    /// ⚠️ 这个顺序**现在不影响响不响**（除了 `person` / `dialogue`，其余全静）。
    ///    但它仍然要**准**：冒烟是按名字断言的，「执行轮=静」和「巡检轮=静」都得是真的，
    ///    否则红了看不出是哪一类塌了。执行轮**同时**带 `extraSystemPrompt`
    ///    （`WatchExecService.executionSystemPrompt`）和 `executionGuard`
    ///    ⇒ `exec` 必须排在 `watch` 之前认，否则执行轮会被贴上"巡检"的标签。
    static func resolve(dream: Bool, exec: Bool, followUp: Bool,
                        watch: Bool, dialogue: Bool) -> TurnOrigin {
        if dream { return .dream }
        if exec { return .exec }
        if followUp { return .followUp }
        if watch { return .watch }
        if dialogue { return .dialogue }
        return .person
    }

    /// 「干完了」到底响不响 —— **两个正交维度串联**（2026-11-30 boss 定）。
    ///
    /// ① **来源**（`speaksWhenDone`）：这一轮**值不值得报**。你亲手问的才报，
    ///    定时/自主轮跑起来的不欠你汇报。
    /// ② **在场**（`foreground`）：你**有没有别的通道**。App 在前台 = 你正看着那个窗口
    ///    = 屏幕上已经写着结论 ⇒ 说了是复述；不在前台 = 你在干别的/离开了
    ///    ⇒ 声音是唯一通道。
    ///
    /// 抽成纯函数是为了能被冒烟**两个分支都断言**：`appIsForeground` 在无 Bundle 的
    /// CLI 里恒 `false`（见它的 `guard`），判据要是直接写进调用处，"前台 ⇒ 不说"
    /// 那一半就**一次都跑不到** —— 又一道假门。
    ///
    /// ⚠️ 20 秒门槛仍然在：短问答人还盯着屏幕，说一声只是噪音。
    static func shouldSpeakDone(origin: TurnOrigin, elapsed: TimeInterval?,
                                foreground: Bool, remote: Bool,
                                alreadySaidWaiting: Bool) -> Bool {
        guard let elapsed, elapsed >= 20, origin.speaksWhenDone,
              !remote, !alreadySaidWaiting else { return false }
        return !foreground
    }
}

@MainActor
final class ChatStore: ObservableObject {

    /// 会话默认标题 —— **这是存储哨兵, 不是文案**。
    ///
    /// ⚠️ 三个身份叠在一起，所以**不得 `L()` 它**：
    ///   ① 新会话落库的初始值（库里已有大量 `title = 'New chat'` 的行，改值 = 老会话全变"未命名"）；
    ///   ② `autoTitleIfNeeded` 的判据（`item.title == 这个值` 才自动命名）；
    ///   ③ 界面显示文本。
    /// ①② 要求它**不随界面语言变**，③ 要求它随语言变 ⇒ 只能拆开: 存储用本常量,
    /// 显示走 `ConversationItem.displayTitle`（那里把哨兵映射成 `L("新对话")`）。
    /// 值本身住在 `ConversationTitle.defaultValue`（nonisolated —— `displayTitle` 在非隔离上下文里读它）。
    static let defaultConversationTitle = ConversationTitle.defaultValue

    /// P4.0.2 Transport 池: sessionId -> 实例 (每会话一个; 内部仍 per-turn 进程, spawn 即跑完即退)。
    private var transports: [UUID: any AgentTransport] = [:]
    /// 能力探测专用实例 (get_state/get_available_models, 不承载回合; 冒烟注入时复用注入实例)。
    private var capabilityProbe: (any AgentTransport)?
    /// 冒烟/测试注入的单实例: 注入时全会话共用 (串行语义, 保持回归基线)。
    private let injectedTransport: (any AgentTransport)?
    /// spawn 期配置快照: 新实例创建时与每次 send 前下发 (P3.7 注入 / P3.11 扩展)。
    private var currentExtensionPaths: [String] = []
    /// P4.0.2 会话化流式状态: 在途回合的会话集合 (并发数 = 集合大小; 上限治理在 P4.0.4)。
    @Published private(set) var runningTurns: Set<UUID> = [] {
        didSet {
            // 锁屏运行 (2026-10-27): 只有真的有回合在途才按住"别睡"的断言。
            // ⚠️ 这里**每次变动都会调**(并发任务进出很频繁) ⇒ `SleepGuard.apply` 必须幂等。
            SleepGuard.shared.apply(mode: lockScreenMode, busy: !runningTurns.isEmpty)
            // 2026-11-25: 五档状态的「在跑」判据读的就是这个集合 ⇒ 回合起落时**顺手重算一次**。
            // 为什么挂在这里而不是逐个改点加: 改点有四处（起跑 / 正常收口 / 停止 / 异常收口），
            // 漏一个的表现是"卡停在在跑上不动"或"已经跑完还显示在跑"—— 一分钟一跳才自己好。
            // 代价是每次进出各两条 SELECT，相对一次回合可以忽略。
            scheduler.refreshTeamStates()
        }
    }
    /// 兼容视图: 当前选中会话是否有回合在途。
    var isStreaming: Bool {
        selectedConversationId.map { runningTurns.contains($0) } ?? false
    }
    /// P8-T26: 审批阻塞会话集合 (会话级信号) —— awaitingApproval 事件置位,
    /// 审批响应 / streamEnded / 手动停止 / 会话删除清除。
    @Published private(set) var approvalBlocked: Set<UUID> = []
    // P9.1d: 备份域抽离至 BackupService, 同名 facade 转发 (冒烟/视图零改动)
    let backup = BackupService()
    var backupDirectory: String? {
        get { backup.backupDirectory }
        set { backup.backupDirectory = newValue }
    }
    var lastBackupSummary: String? {
        get { backup.lastBackupSummary }
        set { backup.lastBackupSummary = newValue }
    }
    var backupRunning: Bool { backup.backupRunning }
    var backupFailureMessage: String? {
        get { backup.backupFailureMessage }
        set { backup.backupFailureMessage = newValue }
    }
    /// P3.1: SQLite 持久化; 打不开时降级为纯内存 (原 mock 行为)。
    let persistence: PersistenceStore?   // P9.1b: internal — SchedulerService 定时域落库回调
    /// P7-M3: 模型 key 存储 (真源 Keychain; 冒烟注入内存实现)。
    let modelKeyStore: any ModelKeyStore
    /// P19 S7: 邮箱账号的凭据缝。**库里只有连接参数, 授权码住钥匙串** ——
    /// 走 `current` 而不是直接 `KeychainMailboxCredentialStore()`: 冒烟进程靠它整体换成内存实现,
    /// 否则读真钥匙串会弹授权框并挂死（同 `KeychainModelKeyStore.current` 那条坑）。
    let mailboxCredentials: any MailboxCredentialStore

    // Chat
    /// 消息变化版本 — 给滚动跟随用的**轻量触发值**。
    ///
    /// ⚠️ 不要在视图里 `onChange(of: store.messages)`：`ChatMessage` 的合成 `==`
    ///    会把历史正文、工具输出、思考文本全部深比一遍，流式每 chunk 一次 = 长会话累积平方级。
    ///    这里在**唯一写入口**（这个属性本身）记账，视图只比一个整数。
    private(set) var messagesRevision: UInt64 = 0
    @Published var messages: [ChatMessage] = [] {
        didSet { messagesRevision &+= 1 }
    }
    @Published var draft: String = ""
    /// P7-M6b: 图片附件暂存区 (随 draft 生命周期, 发送即清; ≤4 张)。
    @Published var pendingImages: [PendingImage] = []
    /// 引擎不可用 (pi CLI 缺失): Release 下不静默降级, UI 横幅明示 + 发送守卫。
    @Published var engineMissing: Bool = false
    /// P12.1a: 引擎**装着的但起不来**的诊断 (启动即退 / 启动后沉默)。
    /// 常驻 (不自清): 这是不可自愈的状态, 8s 横幅会让用户错过; 引擎真正跑通一轮后清空。
    @Published var engineDiagnosis: String? = nil

    // Sidebar (Codex: projects 嵌套 + chats 平铺)
    @Published var projects: [ProjectGroup] = SampleSession.projects
    @Published var chats: [ConversationItem] = SampleSession.chats
    @Published var selectedConversationId: UUID? = SampleSession.initialSelectedId {
        // P18: 切会话就重算一次工具面漂移 —— 这条提示必须**一进来就在**,
        // 而不是等发了第一条消息才冒出来(那时模型已经撞过墙了)。
        didSet {
            guard oldValue != selectedConversationId else { return }
            refreshToolFaceDrift()
        }
    }
    /// Composer 上方 "Choose project" 的当前选择 (nil = 未选项目)。
    @Published var selectedProjectId: UUID? = nil {
        didSet { syncWorkspaceContext() }   // 工作区上下文跟随显式选择的项目
    }
    /// Codex "Ask for approval": on = 工具调用走人工审批流 (per-session 实例各持策略, didSet 全池下发)。
    @Published var askApproval: Bool = true {
        didSet {
            injectedTransport?.updateApprovalPolicy(askApproval: askApproval)
            transports.values.forEach { $0.updateApprovalPolicy(askApproval: askApproval) }
            stampSessionConfig()   // P10.3: 写穿当前会话配置
        }
    }
    /// P7-M4 模式档位 (能力预设, 与审批开关正交; 按项目记忆, settings KV)。
    @Published var agentMode: AgentMode = .standard {
        didSet {
            guard oldValue != agentMode else { return }
            injectedTransport?.updateMode(agentMode)
            transports.values.forEach { $0.updateMode(agentMode) }
            saveAgentMode()
            stampSessionConfig()   // P10.3: 写穿当前会话配置
            // P18: 档位决定"模型看不看得见扩展工具"(--tools 裁不裁), 所以它一变,
            // 工具面漂移的结论就得重算 —— 否则从 minimal 切到 full 之后, 那行提示会
            // **一直挂着**(jsonl 一个字节都没变, mtime 缓存认为无事发生)。
            // 启动路径也需要这一句: 先恢复选中会话(:698), 再恢复会话配置里的档位(:701),
            // 第一次算的时候档位还是默认值。
            refreshToolFaceDrift()
        }
    }

    // MARK: - P4.0.4 并发上限 (在途回合数口径; settings 持久化, 默认 10)

    /// 同时运行回合数上限; 超限 = 用户发送拒绝+横幅提示, fire 落痕跳过 (v1 不排队)。
    @Published var maxConcurrentTurns: Int = 10 {
        didSet {
            let clamped = min(max(maxConcurrentTurns, 1), 20)   // 与 SettingsView Stepper 同域
            if clamped != maxConcurrentTurns { maxConcurrentTurns = clamped; return }   // 触发 didSet 二次进入
            persistence?.saveSetting(key: "max_concurrent_turns", value: clamped)
        }
    }

    // MARK: - 锁屏运行 (2026-10-27: 有回合在途时别让机器睡过去)

    /// 三档: 不保持唤醒 / 熄屏后保持唤醒 / 保持屏幕常亮。
    ///
    /// ⚠️ 它是"上限"不是"开关"：真正持有断言的只有 `runningTurns` 非空那段时间
    /// （见 `SleepGuard` 与 `runningTurns.didSet`）。
    /// ⚠️ 落库存 `rawValue`（小写标识），不存显示文案 —— 改文案不能丢设置。
    @Published var lockScreenMode: LockScreenMode = .dimming {
        didSet {
            guard lockScreenMode != oldValue else { return }
            persistence?.saveSettingText(key: "lock_screen_mode", value: lockScreenMode.rawValue)
            // 正有任务在跑时改设置要**立刻**生效, 不能等下一个回合。
            SleepGuard.shared.apply(mode: lockScreenMode, busy: !runningTurns.isEmpty)
        }
    }
    /// 超限拒绝横幅 (Composer 上方, 8s 自清; 与提炼横幅同语言)。
    @Published var turnLimitNotice: (text: String, isError: Bool)?
    private var turnLimitNoticeTask: Task<Void, Never>?

    /// 主区切换: true = 设置面板 (侧栏 gear 入口)。
    @Published var showSettingsPanel: Bool = false

    /// 「请把设置页切到某一栏」—— 由**别处的入口**放进去, 设置页取走并清空。
    ///
    /// ⚠️ 存 `rawValue` 而不是 `SettingsCategory` 本身: 那是 View 层的枚举, State 层不去
    ///    依赖视图类型 (本仓 `LockScreenMode` 反过来也是出于同一个边界)。
    ///
    /// 来历 (2026-10-28 boss): computer use 的开关原来只在设置页最下面, 被说「藏的太深了」。
    /// 现在输入框那一行的 pill 才是主入口, 它点"选择能读的应用…"时要能**直接落到那一栏** ——
    /// 否则"打开设置"之后还要用户自己在左列找一次, 等于把深度换了个地方。
    @Published var pendingSettingsCategory: String?

    // MARK: - P4.1 回合完成通知 + P4.2 迷你条计时

    /// 通知开关 (settings 持久化, 默认开; 前台不弹 — 触发判定在 streamEnded 路径)。
    @Published var completionNotificationsEnabled: Bool = true {
        didSet {
            persistence?.saveSetting(key: "completion_notifications",
                                     value: completionNotificationsEnabled ? 1 : 0)
        }
    }

    // MARK: - 诊断日志 (2026-11-05, boss: "后续复现了，你有现场")

    /// 结构日志开关（**默认开**；只记事件/数字/id，**不含对话正文**）。
    ///
    /// 为什么默认开：白屏这类问题"复现了才知道" —— 默认关等于复现那一刻没有现场。
    /// 体积代价：一次运行几百 KB 到几 MB，目录里最多留 10 份（`DiagnosticLog.keepFiles`）。
    @Published var diagLogEnabled: Bool = true {
        didSet {
            DiagnosticLog.shared.setEnabled(diagLogEnabled)
            persistence?.saveSetting(key: "diag_log", value: diagLogEnabled ? 1 : 0)
        }
    }

    /// 正文片段（**默认关**）：额外写入发送内容与回复开头 80 字。
    /// 单独一个开关的理由是隐私 —— 结构日志可以随手发给别人，这份不行。
    @Published var diagLogBodyRecording: Bool = false {
        didSet {
            DiagnosticLog.shared.setBodyRecording(diagLogBodyRecording)
            persistence?.saveSetting(key: "diag_log_body", value: diagLogBodyRecording ? 1 : 0)
        }
    }
    /// 在途回合起点 (耗时显示/完成通知; beginTurn 记, 结束/停止/删除时清)。
    private var turnStartAt: [UUID: Date] = [:]
    /// 在途回合是**谁叫起来的**（`beginTurn` 记，结束/停止时销）。只服务于"跑完了要不要出声"。
    private var turnOrigins: [UUID: TurnOrigin] = [:]
    /// 这一轮已经因为"巡检出方案"说过 `waiting`。收尾时据此**不再补一句** `done` ——
    /// 单节点 + `.interrupts`，后一句会把前一句掐掉半截（"Boss, all d—"）。
    private var spokenFindingWaiting: Set<UUID> = []
    /// 诊断日志: 本轮已到的 chunk 数 (每 20 条汇总一行, 见 `handleTurnEvent`)。
    private var chunkSinceLog = 0

    /// P4.2: 主窗口 mini 工具台形态 (true = 主窗口缩为任务台; 窗口尺寸切换在 ContentView)。
    @Published var miniMode: Bool = false
    /// P4.2: 最后完成的回合 (mini 台完成闪显用; 前台记录, 手动停止不记, 5s 自清)。
    @Published private(set) var lastCompleted: (sid: UUID, title: String, duration: String)?
    private var lastCompletedTask: Task<Void, Never>?

    /// P5.0.2: 主区底档 (胶囊二选一)。与 workspaceVisible (Work 右列开关) 正交, 互不影响。
    @Published var capsuleMode: CapsuleMode = .chat


    func setTurnLimitNotice(_ text: String, isError: Bool = true) {
        turnLimitNotice = (text, isError)
        // ⚠️ 这里**刻意不发声**（2026-11-28 定，语音服务里已经没有 `error` 这一条）。
        //    它看着像"任务失败"，其实 `isError` 默认 true、13 个调用点里绝大多数是**拦你的操作**：
        //    并发到上限、模型不支持图片、单条超 N 张图、侧问条件不满足 —— 人就在屏幕前，
        //    提示条也已经在写，再来一句"这事没成"纯属噪音（一次粘 6 张图就会听见）。
        //    "这一轮以失败告终"目前**没有信号**；要加得先补那个信号，别挂在这里。
        turnLimitNoticeTask?.cancel()
        turnLimitNoticeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { turnLimitNotice = nil }
        }
    }

    // P6.0②: 扩展 fire-and-forget 通知横幅 (pi extension notify; 同 8s 自清模式)。
    @Published var extensionNotice: (text: String, isError: Bool)?
    private var extensionNoticeTask: Task<Void, Never>?

    func setExtensionNotice(_ text: String, isError: Bool) {
        extensionNotice = (text, isError)
        extensionNoticeTask?.cancel()
        extensionNoticeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { extensionNotice = nil }
        }
    }

    /// 在途回合数是否已达上限。
    var atTurnLimit: Bool { runningTurns.count >= maxConcurrentTurns }

    // MARK: - Workspace (P3.4: 仅 project 会话可用)

    /// 当前生效的 project: 显式选择优先, 否则跟随选中会话的归属。
    var activeProject: ProjectGroup? {
        Self.resolveActiveProject(projects: projects,
                                  selectedProjectId: selectedProjectId,
                                  selectedConversationId: selectedConversationId)
    }

    /// 抽成纯函数是为了能被断言（`T-CCOMP`）。**它必须只有这一份**：
    /// ⚠️ 2026-11-26 实拍 —— 输入框上方那枚 pill 自己拼了 `projects.first { $0.id == selectedProjectId }`，
    ///    绕过了下面这条兜底 ⇒ 从侧栏点进一个项目会话时，pill 照样写「选择项目」。
    ///    （`activeProjectPath` 走的是这同一份逻辑，所以 pi 的 cwd 一直是对的 —— 只有显示错了。）
    ///
    /// ⚠️ **显式选择只在"它就是当前会话所在的项目"时才作数**（2026-11-26 第二次实拍：
    ///    boss 在侧栏切到任意会话，pill 一律写 `tihu-test`）。病根是 `selectedProjectId` 一旦被
    ///    菜单点过就再没人清 —— 而它和选中会话一样活到进程退出 ⇒ 之后每个会话都顶着它。
    ///    所以判据不能是"两个不同来源各说各话"，而要满足一条不变式：
    ///    **显式选择必须与当前会话的归属一致，否则以会话为准。**
    ///    - 会话在 A 项目里 ⇒ 显式选了 B 也不算（界面与 cwd 一起跟着会话，它们不会各走一边）
    ///    - 会话不在任何项目里（普通 / 助手会话）⇒ 没有"归属"可跟随，显式选择照旧生效 ——
    ///      那是新建项目时的真实用法（`addProject` 先选项目再开话题）
    ///    - 显式选择悬空（指向已删项目）⇒ nil，不回落到归属（语义不变）
    static func resolveActiveProject(projects: [ProjectGroup], selectedProjectId: UUID?,
                                     selectedConversationId: UUID?) -> ProjectGroup? {
        guard let pid = selectedProjectId else {
            return selectedConversationId.flatMap { cid in
                projects.first { $0.items.contains { $0.id == cid } }
            }
        }
        // 悬空 id（指向已删项目）⇒ nil。**必须先于下面是另一条**：落到"跟随归属"就等于
        // 把用户显式做的选择悄悄改义了（他选的是一个已经不存在的项目，不该被读成"没选过"）。
        guard let explicit = projects.first(where: { $0.id == pid }) else { return nil }
        if let owner = selectedConversationId.flatMap({ cid in
            projects.first { $0.items.contains { $0.id == cid } }
        }), owner.id != pid {
            return owner
        }
        return explicit
    }

    /// 当前工作目录 (nil = 无项目会话, Work 不可用)。
    var activeProjectPath: String? { activeProject?.path }

    /// Work 胶囊可用性: 仅绑定了目录的 project 会话可用 (§3.4 拍板)。
    var canUseWorkspace: Bool { activeProjectPath != nil }

    /// 第三栏工作区: 默认隐藏, Chat/Work 段控件切换 (对齐 Codex)。
    ///
    /// ⚠️ `willSet` 那个回调**不是可选项**：开面板要把窗口按缺口补宽，而补宽必须发生在
    ///    SwiftUI 按新状态布局**之前** —— 挂在 `.onChange` 上就已经晚了一版，会先按旧窗口宽
    ///    排一次（正文整条重排 200~800ms），补宽后又排一次。见 `WorkspaceWindowFit` 文件头 ②。
    @Published var workspaceVisible: Bool = false {
        willSet {
            if newValue != workspaceVisible { willSetWorkspaceVisible?(newValue) }
        }
        didSet {
            // 无工作目录时强制回 Chat (切换到普通 chat 会话的场景)
            if workspaceVisible, !canUseWorkspace { workspaceVisible = false }
        }
    }

    /// 工作区开关的**前置**回调（窗口层用，视图层装）。非 `@Published`：它不该引起重渲染。
    var willSetWorkspaceVisible: (@MainActor (Bool) -> Void)?

    /// P14: 菜单命令 → 工作区视图的一次性信号。**序号自增 = 新的一次请求**;
    /// 视图只观察变化、不回写清零 (清零会让「连按两次 ⌘R」退化成一 次)。
    /// 存在的理由: git 状态 / 语言构成是视图侧 `@State`, 命令层够不到 ⇒ 把命令转成视图能观察的事件。
    @Published var workspaceRefreshTick = 0
    @Published var workspaceFilterFocusTick = 0
    /// 同上一种信号 —— 「跳到工作区的改动 tab」。轮末账单的小弹窗里有入口。
    /// 同样用**自增**而不是布尔: 连点两次要生效两次。
    @Published private(set) var workspaceChangesTick = 0

    /// 从轮末账单的口子进工作区改动 tab。
    /// 无工作目录时**什么都不做**（也不要 `workspaceVisible = true` —— 那会被 didSet 打回来,
    /// 但先置真再被打回来会闪一下半截布局）。
    func openWorkspaceChanges() {
        guard canUseWorkspace else { return }
        workspaceVisible = true
        workspaceChangesTick &+= 1
    }

    /// 每轮**实测耗时** — sessionId → 该轮**末条正文**的消息 id → 秒。
    ///
    /// ⚠️ 只活在内存里, **不落库**: 重启后重放出来的历史轮次没有这个数, 轮末账单里那一格
    ///    就整段不显示。这是**有意的取舍**, 不是遗漏 —— 落库要么加一张表, 要么把
    ///    "开始流式"的时间戳当成"结束"(见 `TurnBill.elapsed` 的注释: 那会算出一个
    ///    看起来合理的错数, 比没有更糟)。
    @Published private(set) var turnElapsed: [UUID: [UUID: TimeInterval]] = [:]

    func turnElapsed(sid: UUID, messageId: UUID) -> TimeInterval? {
        turnElapsed[sid]?[messageId]
    }

    /// 今日已花的 token（按会话）。**快照**, 不在 `body` 里查库 —— 一次滚动会求值几十次，
    /// 与 `teamStates` / `sessionStats` 同一条纪律。刷新点只有两个: 一轮落定 + 切会话。
    @Published private(set) var turnTokensToday: [UUID: Int] = [:]

    /// 从库里重算某会话的今日累计。
    func refreshTurnTokensToday(sid: UUID) {
        guard let persistence else { return }
        let since = Calendar.current.startOfDay(for: Date())
        turnTokensToday[sid] = (try? persistence.sumTurnTokens(sessionId: sid, since: since)) ?? 0
    }

    /// 一轮的 token 数落痕（2026-11-26）。
    ///
    /// ⚠️ **口径与轮末账单同源**: 直接调 `TurnBillBuilder.bill(...)`，不在这里另写一遍
    /// `reduce`。两处各算一份的后果是——屏幕上那个数与库里那个数**各自都"对得上"**，
    /// 但彼此不等，而没有任何一处会报错（比只有一个数更糟）。
    ///
    /// 时间轴判据用 `turnStart` 而不是"这一轮的消息集合": 落定点手里只有 projection，
    /// 而 projection 是**整场会话**（同 `recordScheduledUsage` 的理由）。
    private func recordTurnTokens(sid: UUID, turnStart: Date?, projection: [ChatMessage]) {
        guard let turnStart, let persistence else { return }
        let group = projection.filter { $0.timestamp >= turnStart }
        guard !group.isEmpty else { return }
        let tokens = TurnBillBuilder.bill(group: group, elapsed: nil, root: nil).tokens
        guard tokens > 0 else { return }
        try? persistence.recordTurnTokens(sessionId: sid, startedAt: turnStart, tokens: tokens)
        refreshTurnTokensToday(sid: sid)
    }

    /// 落定点记一笔耗时。挂载点是「该轮最后一条 assistant 正文」——判据与视图侧**同源**
    /// （`ChatView.projectedChat` 里挑账单宿主用的是同一条件），否则账会挂在一条看不见的行上。
    private func noteTurnElapsed(sid: UUID, projection: [ChatMessage], seconds: TimeInterval) {
        guard let host = projection.last(where: { m in
            guard m.role == .assistant, case .text = m.content else { return false }
            return true
        }) else { return }
        turnElapsed[sid, default: [:]][host.id] = seconds
    }

    /// 全部会话（跨 projects + chats）。
    var allConversations: [ConversationItem] {
        projects.flatMap(\.items) + chats
    }

    /// 顶栏标题: 当前会话名, 无选中则默认标题。
    /// ⚠️ 走 `displayTitle` 而不是 `title` —— 默认标题是**存储哨兵**(`New chat`),
    ///    直接显示会让中文模式下的顶栏一直挂着英文（2026-10-19）。
    var selectedTitle: String {
        allConversations.first { $0.id == selectedConversationId }?.displayTitle ?? L("新对话")
    }

    // Workspace (第三栏, 文件树): 真实目录扫描 (P3.4), 无项目时为空
    @Published var fileTree: [FileNode] = []

    // P6.1.1: 当前选中会话的状态栏统计 (上下文/Token/缓存)。
    // 归并源: usageTick (流式期) + didReportSessionStats (spawn 期/settled 前的 get_session_stats)。
    @Published var sessionStats: SessionStats?
    /// P6.1.2: 当前选中会话的回合过程态 (phaseChanged 归并; 仅前台会话生效)。
    @Published var runtimePhase: RuntimePhase = .idle

    /// 2026-12-09: **正在手动压缩上下文的会话** → 触发原因（按会话记、**不守 `inView`**）。
    ///
    /// 为什么不是 `runtimePhase == .compacting` 一句话搞定：
    /// ① `runtimePhase` 只服务**当前选中**的会话，切走就重置 ⇒ 切回来时"还在压"这件事丢了，
    ///    用户会看到输入框解禁、发出消息（而 pi 那边正在重建 context）；
    /// ② 压缩最长实测 16s（159 条会话），期间切会话是完全正常的动作 ——
    ///    **A 在压，B 照样能干活**，这是设计的前提不是附带。压缩不占 `runningTurns` 名额，
    ///    每个会话各有一个 transport 实例，两边互不相干。
    /// 存 `reason` 而不只存 sid：切回 A 时底栏胶囊要能原样恢复（"手动"/"接近上限"/"溢出恢复"
    /// 三档文案不同），而这时的 `runtimePhase` 已经被 `selectConversation` 重置了。
    ///
    /// ⚠️ 这里有**一道永久锁死的风险**：如果 `compaction_end` 因故没到（进程被杀 / 上游断流），
    ///    这个字典永远不清 ⇒ 那个会话**再也不能发消息**。所以 `markCompacting` 一定带
    ///    超时兜底（`compactionWatchdogSeconds`），宁可早早解禁也不能锁死。
    @Published private(set) var compactingSessions: [UUID: String] = [:]
    /// 每个压缩态的看门狗（加入时起、收尾时取消）。
    private var compactionWatchdogs: [UUID: Task<Void, Never>] = [:]
    /// 压缩态的最长寿命。实测最慢 16s（159 条消息 / DeepSeek flash），留 6 倍余量：
    /// 慢模型 + 长会话可能到 60s，再往上就该当"它挂了"处理而不是继续锁着输入框。
    ///
    /// ⚠️ 写成 `static var` + 冒烟可调（`-D SMOKE`）**不是**给生产留后门：
    ///    这条兜底防的是"永久锁死"，而 120s 的等待在门禁里没人跑 ⇒ 不开口子就等于
    ///    **这行代码永远没有反例**（`clearCompacting` 只有正常收尾一条路被验证过）。
    ///    生产构建里 `#if SMOKE` 那段整个不存在，取值恒 120。
    static var compactionWatchdogSeconds: Double {
        #if SMOKE
        if let v = watchdogSecondsOverrideForSmoke { return v }
        #endif
        return 120
    }
    #if SMOKE
    static var watchdogSecondsOverrideForSmoke: Double?
    #endif
    /// P6.2.3: Trace HTML 导出——临时 transport + 超时兜底 + 在途开关。
    private var exportTransport: (any AgentTransport)?
    private var exportTimeout: Task<Void, Never>?
    @Published var isExportingHTML = false

    // P6.3.1: 侧问会话
    /// 当前选中会话的快照信息 (提示条数据源; selectConversation 刷新, 普通会话 nil)。
    @Published private(set) var activeSideChat: SideChatInfo?
    /// 在途回合的 fork 临时快照 (sid → 截断快照文件; 回读后清理磁盘)。
    private var pendingForkTemp: [UUID: String] = [:]

    /// P6.1.2: 状态栏"当前会话 N 轮" = 视图内 user 消息数。
    var currentTurnCount: Int { messages.filter { $0.role == .user }.count }

    // P9.1c: 模型域抽离至 ModelStore, 同名 facade 转发 (冒烟/视图零改动)
    let model = ModelStore()
    var availableModels: [AgentModelInfo] {
        get { model.availableModels }
        set { model.availableModels = newValue }
    }
    var managedModels: [ManagedModel] {
        get { model.managedModels }
        set { model.managedModels = newValue }
    }
    var currentProvider: String {
        get { model.currentProvider }
        set { model.currentProvider = newValue }
    }
    var currentModelId: String {
        get { model.currentModelId }
        set { model.currentModelId = newValue }
    }
    var thinkingLevel: ThinkingLevel {
        get { model.thinkingLevel }
        set { model.thinkingLevel = newValue }
    }
    var userThinkingLevelPinned: Bool {
        get { model.userThinkingLevelPinned }
        set { model.userThinkingLevelPinned = newValue }
    }
    var currentModelSupportsImages: Bool { model.currentModelSupportsImages }

    // P9.1c: 知识域抽离至 KnowledgeStore, 同名 facade 转发
    let knowledge = KnowledgeStore()
    var knowledgeItems: [KnowledgeItem] {
        get { knowledge.knowledgeItems }
        set { knowledge.knowledgeItems = newValue }
    }
    var showKnowledgePanel: Bool {
        get { knowledge.showKnowledgePanel }
        set { knowledge.showKnowledgePanel = newValue }
    }
    var distillRunning: Bool {
        get { knowledge.distillRunning }
        set { knowledge.distillRunning = newValue }
    }
    var distillOutcome: (text: String, isError: Bool)? {
        get { knowledge.distillOutcome }
        set { knowledge.distillOutcome = newValue }
    }
    /// 知识有改动但引擎尚未重启 (注入块仍旧, 需 Composer pill "重启引擎生效")。
    /// 留守 ChatStore: 与 extensionsDirty 同在 restartEngine 清零 (P9.1c)。
    @Published var knowledgeDirty: Bool = false

    private var bashWhitelist: Set<String> = []

    // P9.1b: 定时任务域抽离至 SchedulerService, 同名 facade 转发 (冒烟/视图零改动)
    let scheduler = SchedulerService()
    /// 启动序列的进度真源（启动页的数据来源，见 `BootTrace` 文件头三条判据）。
    /// ⚠️ **不转发进本类的 `objectWillChange`** —— 理由写在 `BootTrace` 的类型注释里。
    let boot = BootTrace()
    /// P19.2 S15: 飞书对话通道。**入口**（人在飞书里说话）而非触达 ——
    /// 它收到的东西最终投进某场会话，与 S7 那个只发不收的 sink 是两件事。
    let remote = RemoteChannelService()
    /// P19 助理结论（收件箱数据源）。收件箱**默认只显 `open`**，其余折叠 —— 判据在 `FindingStatus`。
    /// 它留在 ChatStore 而不是 SchedulerService: 观察者是视图, 而视图看的是 ChatStore。
    @Published var findings: [AgentFinding] = []
    /// P19 S6: 执行落痕（`agent_finding_actions` 全量；行数 = 步骤数 × 结论数，很小）。
    /// 全量读而不是"按展开的那条读"：收件箱里可以同时展开好几条，而读一次库比按行回调便宜。
    @Published var findingActions: [FindingAction] = []

    /// P19 S7: 通知点击要落到的那条结论。
    ///
    /// 为什么是 ChatStore 的状态而不是给通知 delegate 一个闭包让它自己找视图:
    /// 「打开定时页 + 展开那一条」是**两件事**: 前者是 store 的状态（`showScheduledPanel`），
    /// 后者是视图的局部 `@State`。中间必须有人拿一下 —— 视图并不存在（可能还没建），
    /// 也不能建。所以把"要展开谁"记在 store 上，视图出现/变化时消费掉（一次性）。
    @Published var pendingFindingFocus: UUID? = nil

    /// P20 P5: 团队页检查器里那个「打开编辑器」要落到谁。
    ///
    /// 与 `pendingFindingFocus` **同一个理由**（那条注释说的就是这件事）: "打开定时页"是 store
    /// 的状态，"展开哪一条"是 `ScheduledView` 的局部 `@State` —— 视图可能还没建，中间必须有人
    /// 拿一下。于是记在 store 上，`ScheduledView` 出现/变化时消费掉（一次性）。
    ///
    /// ⚠️ 不复用 `pendingFindingFocus`: 那个是"收件箱里的一条结论"（`finding_actions` 的行），
    /// 这个是"任务本身"。合用一个字段的话，两个消费者会互相把对方的值解读成自己的 id ——
    /// 两者都是 UUID，编译期一点提示都没有。
    @Published var pendingTaskFocus: UUID? = nil

    /// P19 S7: 邮箱账号（连接参数）。授权码在 `mailboxCredentials`（Keychain）。
    /// 本版只服务触达的邮件 sink —— 收信是 P19.1 的事。
    @Published var mailboxAccounts: [MailboxAccount] = []
    /// P19.2 S15b: 飞书机器人（一个自建应用 = 一个身份）。**绑定挂在机器人上**
    /// （`RemoteBot.assistantId`），不挂在助理上 —— 一个机器人只归一个助理由列形状保证。
    @Published var remoteBots: [RemoteBot] = []
    var scheduledTasks: [ScheduledTask] {
        get { scheduler.scheduledTasks }
        set { scheduler.scheduledTasks = newValue }
    }
    var showScheduledPanel: Bool {
        get { scheduler.showScheduledPanel }
        set { scheduler.showScheduledPanel = newValue }
    }
    /// P20 P5: 助理团队页的开关（同样只是转发 —— 真源在 `SchedulerService`）。
    var showTeamPanel: Bool {
        get { scheduler.showTeamPanel }
        set { scheduler.showTeamPanel = newValue }
    }
    /// 子 store 变更转发 (视图仍只订阅 ChatStore)
    private var schedulerCancellable: AnyCancellable?
    private var knowledgeCancellable: AnyCancellable?
    private var modelCancellable: AnyCancellable?
    private var captureCancellable: AnyCancellable?
    private var backupCancellable: AnyCancellable?
    /// P21: MiniMax 两个开关的**派生量**（`imageEnabled ∧ hasKey`）一变就重扫扩展。
    private var miniMaxCancellable: AnyCancellable?
    private var miniMaxGateCancellable: AnyCancellable?

    // P19: 收件档（邮箱哨兵）整套删除 —— 域逻辑与门面一起走。
    // 留下的只有底层邮件通道（`MailTransport` / `CurlMailTransport` / `MailboxCredentialStore`）,
    // 它服务 P19 的邮件 sink 与 P19.1 的邮件通道, 与"来信驱动 agent"无关。

    // MARK: - P3.11 扩展管理
    @Published var extensions: [ExtensionItem] = []
    @Published var showExtensionsPanel = false
    @Published var extensionsDirty = false   // 启停后未重启引擎
    private var disabledExtensionPaths: Set<String> = []
    /// smoke 注入: 托管扩展目录 (默认 ~/.mangox/extensions)
    private let managedExtensionsDir: String

    /// P10.1b: 博查 API Key 的 Keychain 账号名。与模型 key **共用同一个 store**
    /// （口径 = 服务名, 与"account = provider 名"那条约定同族）。
    /// 三处要用它（扫掠闸门 / 下发 transport / 设置页存取）⇒ 不许写死三次。
    static let bochaKeyAccount = "bocha"

    /// 当前配的博查 key（空串/缺失都算"没配"）。**唯一读数口** —— 面板闸门、下发 transport、
    /// 设置页回显全走它, 免得三处各写一次 `?? ""` 并各自漏掉空串那半边。
    var bochaKey: String? {
        let key = modelKeyStore.key(account: Self.bochaKeyAccount) ?? ""
        return key.isEmpty ? nil : key
    }

    /// P10.1b: 存/清博查 key 的**唯一写口**。`nil` 或空串 = 清除。
    ///
    /// ⚠️ 写完之后**必须**跑一次 `scanExtensions()` —— 这一个动作同时翻三样东西: 面板那一行的
    /// 挂不上胶囊、进入"可挂载"的启用列表、以及把 key 下发到各 transport。漏掉它, 设置页
    /// 会显示"已保存"而插件面板毫无变化（两条真源各说各话, **零红灯**）。
    func setBochaKey(_ key: String?) {
        let trimmed = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? modelKeyStore.deleteKey(account: Self.bochaKeyAccount)
        } else {
            try? modelKeyStore.setKey(trimmed, account: Self.bochaKeyAccount)
        }
        scanExtensions()
    }

    // MARK: - 2026-12-03 DeepSeek 联网 (第二把搜索 Key)

    /// DeepSeek 搜索 Key 的 Keychain 账号名 —— 与 `bochaKeyAccount` **同一套口径**（account = 服务名）。
    static let deepSeekWebKeyAccount = "deepseek-web"

    /// 当前配的 DeepSeek 搜索 key（空串/缺失都算"没配"）。唯一读数口，同 `bochaKey`。
    ///
    /// ⚠️ account 用 `"deepseek-web"` 而不是 `"deepseek"`: 后者是**模型** key 的账号名
    /// （`ModelMaterializer` 物化 auth.json 时按 provider 名取）。混用会让"改了搜索 key"
    /// 顺手把模型的 key 改掉 —— 那是两个完全不同的东西（boss 定：不复用）。
    var deepSeekWebKey: String? {
        let key = modelKeyStore.key(account: Self.deepSeekWebKeyAccount) ?? ""
        return key.isEmpty ? nil : key
    }

    /// 存/清 DeepSeek 搜索 key 的唯一写口。`nil` 或空串 = 清除。
    /// 写完必须跑 `scanExtensions()` —— 理由与 `setBochaKey` 逐条相同（三样东西一起翻）。
    func setDeepSeekWebKey(_ key: String?) {
        let trimmed = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? modelKeyStore.deleteKey(account: Self.deepSeekWebKeyAccount)
        } else {
            try? modelKeyStore.setKey(trimmed, account: Self.deepSeekWebKeyAccount)
        }
        scanExtensions()
    }

    /// 扫描三区扩展并叠加启停状态 (spawn 带 --no-extensions, 自动发现区在 MangoX 内不生效)
    func scanExtensions() {
        let fm = FileManager.default
        var items: [ExtensionItem] = []
        let scanDir = { (dir: String) -> [String] in
            (try? fm.contentsOfDirectory(atPath: dir))?.sorted() ?? []
        }
        // P10.1b: 博查 key 是自建搜索扩展的**挂载条件**, 每次重扫现读一次 ——
        // 用户在设置里存/清 key 之后, 就是靠这里把状态翻过来的。
        let searchKey = bochaKey
        // 2026-12-03: DeepSeek 那把 key 是**第二个**挂载条件 —— 两个引擎各配各的，
        // 只配一家时另一家不挂（不是"挂了但回未启用"）。
        let deepSeekKey = deepSeekWebKey
        // P10.1b: 搜索扩展**无条件落地** —— 与 approval 同判据（都是"我们自带的、不可删的"）。
        //
        // ⚠️ 早先写成"有 key 才落地"是错的, 两个理由:
        //   ① 没配 key 的**新用户**在插件面板里根本看不到这一项 ⇒ 找不到"去设置填 Key"这条线索
        //      （`BlockedReason.needsBochaKey` 那颗胶囊与它的 help 文案就成了够不着的死代码）。
        //   ② "有 key 才写"并不能防打地鼠 —— 恰恰相反: 它让文件在**有 key 时**每次重扫都被写回来,
        //      于是"删除"变成点一下又回来。真正的根因是"自动维护的文件不许删", 已在
        //      `ExtensionItem.builtInNames` 里解决（web-search 归自带 ⇒ 删除按钮根本不给）。
        _ = PiRpcTransport.ensureWebSearchExtensionFile(dir: managedExtensionsDir)
        // 2026-12-03: DeepSeek 扩展同款"无条件落地"（同上面两条理由: 面板才有一行可看,
        // 也才有一颗"去设置里补 key"的胶囊挂得上）。真正挡它挂载的是下面的 `deepSeekBlocked`。
        _ = PiRpcTransport.ensureDeepSeekWebExtensionFile(dir: managedExtensionsDir)
        // P21 批 3: 生图扩展**同样无条件落地**（同 webSearch 那两条理由: 面板才有一行可看,
        // 也才有一颗"去设置里补 key"的胶囊挂得上）。真正挡它挂载的是下面的 `imageBlocked`。
        _ = PiRpcTransport.ensureImageExtensionFile(dir: managedExtensionsDir)
        // 没配 key ⇒ 挂不上（原因见 `ExtensionItem.BlockedReason.needsBochaKey`）。
        let searchBlocked: ExtensionItem.BlockedReason? = searchKey == nil ? .needsBochaKey : nil
        let deepSeekBlocked: ExtensionItem.BlockedReason? =
            deepSeekKey == nil ? .needsDeepSeekWebKey : nil
        // P21: 生图有两个"挂不上"的原因，且它们指向**不同的下一步动作** —— 所以是两个 case。
        //
        // ⚠️ 判据用 `MiniMaxClient.isConfigured`（现读钥匙串）而**不是** `MiniMaxSettings.hasKey`
        //    那个 `@Published` 缓存: 后者要靠 `refreshHasKey()` 才更新，而扫掠会被很多路径触发
        //    （切面板 / spawn 前 / 导入扩展），任何一次跑在缓存刷新之前就会显示"未配置 Key"。
        //    同 `bochaKey` 那条: 每次扫掠过一遍真源，标记不许比事实说得多。
        let imageBlocked: ExtensionItem.BlockedReason? =
            !MiniMaxSettings.shared.imageEnabled ? .imageGenOff
            : (MiniMaxClient.isConfigured ? nil : .needsMiniMaxKey)
        // 托管区
        for f in scanDir(managedExtensionsDir) where f.hasSuffix(".ts") || f.hasSuffix(".js") {
            // ⚠️ 判据是**文件名**, 不是"这个托管项注册了工具": 后者会把用户自己导入的第三方
            //    扩展一起卷进"缺 key 就不给开关"里 —— 别人家的扩展不归我们的 key 管。
            let blocked: ExtensionItem.BlockedReason? =
                (f == PiRpcTransport.webSearchExtensionFileName) ? searchBlocked
                : (f == PiRpcTransport.deepSeekWebExtensionFileName) ? deepSeekBlocked
                : (f == PiRpcTransport.imageExtensionFileName) ? imageBlocked
                : nil
            items.append(managedItem(name: (f as NSString).deletingPathExtension,
                                     path: managedExtensionsDir + "/" + f,
                                     blockedReason: blocked))
        }
        // P15.7: dream **投影**成一条 —— 它的 `.ts` 只在 dream 那次 fire 才落盘 (双闸门的第一道),
        // 平时磁盘上根本没有这个文件 ⇒ 纯扫描永远列不出它, 于是 `note_proposal` 在哪都没人找得到。
        //
        // ⚠️ **判重不能省**: dream 刚跑过时文件是真在磁盘上的, 上面那个循环已经收了一条,
        //    这里再加就是两条同名项 (一个能点开源码、一个不能 —— 用户只会当成坏了)。
        //    判据在冒烟: 磁盘上有真文件时**不许**重复, 没有时才补这一条。
        // ⚠️ 这是**全列表唯一**「面板有、`ls` 没有」的项, 详情源码走常量 (见 `extensionSource`)。
        if !items.contains(where: { $0.name == "mangox-dream" }) {
            var dream = managedItem(name: "mangox-dream",
                                    path: managedExtensionsDir + "/mangox-dream.ts")
            dream.isSynthetic = true
            items.append(dream)
        }
        // pi 全局自动发现区 (仅终端 pi 生效, 展示 + 可导入托管)
        let globalDir = NSHomeDirectory() + "/.pi/agent/extensions"
        for f in scanDir(globalDir) where f.hasSuffix(".ts") || f.hasSuffix(".js") {
            let path = globalDir + "/" + f
            items.append(ExtensionItem(name: (f as NSString).deletingPathExtension,
                                       path: path, source: .global, enabled: false, isBuiltIn: false))
        }
        // pi 项目自动发现区
        if let root = activeProjectPath {
            let projDir = root + "/.pi/extensions"
            for f in scanDir(projDir) where f.hasSuffix(".ts") || f.hasSuffix(".js") {
                let path = projDir + "/" + f
                items.append(ExtensionItem(name: (f as NSString).deletingPathExtension,
                                           path: path, source: .project, enabled: false, isBuiltIn: false))
            }
        }
        extensions = items
        // 下发 spawn 加载列表 (P4.0.2: 快照 + 池内已有实例同步刷新; 新实例由 transportFor 补发)
        let enabled = items.filter { $0.source == .managed && $0.enabled }.map(\.path)
        currentExtensionPaths = enabled
        // ⚠️ **注入实例（冒烟单实例）也必须收到** —— 它**不在 `transports` 池里**
        // （`transportFor` 对它 early-return）⇒ 只推 `transports.values` 的话,
        // 冒烟里 `MockTransport.lastDesiredExtensions` / `lastWebSearchKey` 永远是 nil,
        // "配置有没有真的推下去"那几条断言就变成**恒假绿**。
        // 同族: `askApproval` / `agentMode` 的 didSet 都推了注入实例, 这里早先漏了。
        injectedTransport?.updateExtensions(enabled)
        transports.values.forEach { $0.updateExtensions(enabled) }
        // P10.1b: key 与扩展列表**同源下发**。只推列表会让 transport 停在旧 key 上,
        // 而 key 是"下次 spawn 才生效"的参数 —— 它得先到 transport, 才谈得上生效。
        // 清 key 时下发 nil（`MockTransport` 会记下来, 冒烟据此断言"清掉不是留旧值"）。
        injectedTransport?.updateWebSearchKey(searchKey)
        transports.values.forEach { $0.updateWebSearchKey(searchKey) }
        // 2026-12-03: 第二把搜索 key 与列表**同源下发**（同上面那条，含注入实例那一半）。
        injectedTransport?.updateDeepSeekWebKey(deepSeekKey)
        transports.values.forEach { $0.updateDeepSeekWebKey(deepSeekKey) }
    }

    /// 构造一条**托管**扩展项 —— 磁盘扫描与 dream 投影走**同一个入口** (P15.7)。
    ///
    /// ⚠️ 为什么必须共用: 「内置的挂载策略与工具名」只能有**一处**赋值。分头写的话, dream 刚跑过
    /// （磁盘上真有那个 `.ts`）会走扫描分支 ⇒ 面板里那一项**从"按需胶囊"变回"恒开开关"**,
    /// 同一个东西两种说法 —— 而且换脸前后**都是绿的**, 冒烟抓不到。
    private func managedItem(name: String, path: String,
                             blockedReason: ExtensionItem.BlockedReason? = nil) -> ExtensionItem {
        let builtIn = ExtensionItem.builtInNames.contains(name)
        // "不给开关"是**另一个**集合（见 `unswitchableNames`）—— web-search 归自带（不可删）
        // 但**可停用** ⇒ 它必须尊重用户的静音选择。
        let noSwitch = ExtensionItem.unswitchableNames.contains(name)
        // ⚠️ 条件不满足时**必须压成 false**: 否则面板会显示"这一项开着"而它其实挂不上 ——
        //    开关比事实说得多（同 P15.6b「在说谎」那条, 只是方向反过来）。
        let on = blockedReason == nil && (noSwitch || !disabledExtensionPaths.contains(path))
        return ExtensionItem(name: name, path: path, source: .managed,
                             enabled: on,
                             isBuiltIn: builtIn,
                             toolNames: ExtensionItem.builtInToolNames[name] ?? [],
                             isSynthetic: false,
                             isOnDemand: ExtensionItem.builtInOnDemand.contains(name),
                             blockedReason: blockedReason)
    }

    /// 启停托管扩展 (生效需重启引擎)
    ///
    /// ⚠️ 守卫用 `unswitchableNames`（**不给开关**）而**不是** `isBuiltIn`（**不可删除**）——
    /// 后者会把 web-search 一起挡住, 而它本来就该能静音（那两个名字分家见 `ExtensionItem`）。
    func toggleExtension(_ item: ExtensionItem) {
        guard item.source == .managed,
              !ExtensionItem.unswitchableNames.contains(item.name) else { return }
        if item.enabled {
            disabledExtensionPaths.insert(item.path)
        } else {
            disabledExtensionPaths.remove(item.path)
        }
        persistence?.saveDisabledExtensions(disabledExtensionPaths)
        extensionsDirty = true
        scanExtensions()
    }

    /// 导入文件/目录到托管区 (拷贝, 默认停用)
    func importExtension(at url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: managedExtensionsDir, withIntermediateDirectories: true)
        let dest = managedExtensionsDir + "/" + url.lastPathComponent
        try? fm.removeItem(atPath: dest)
        try? fm.copyItem(at: url, to: URL(fileURLWithPath: dest))
        disabledExtensionPaths.insert(dest)
        persistence?.saveDisabledExtensions(disabledExtensionPaths)
        scanExtensions()
    }

    /// 删除托管扩展 —— **内置（MangoX 自带）除外**。
    ///
    /// ⚠️ 守卫是 `isBuiltIn`（= 名字在 `builtInNames` 里, 意思是**不可删除**）: 自带的那几个
    /// 每次重扫 / spawn 都会被重新写回磁盘, 允许删就只是"点一下又回来"。**这与"能不能停用"是两件事**
    /// —— web-search 不可删、但可停用（见 `toggleExtension`）。
    func deleteExtension(_ item: ExtensionItem) {
        guard item.source == .managed, !item.isBuiltIn else { return }
        try? FileManager.default.removeItem(atPath: item.path)
        disabledExtensionPaths.remove(item.path)
        persistence?.saveDisabledExtensions(disabledExtensionPaths)
        extensionsDirty = true
        scanExtensions()
    }

    /// 读取扩展源码 (详情预览)
    func extensionSource(_ item: ExtensionItem) -> String {
        // P15.7: 投影项在磁盘上没有文件 —— 源码从常量取。**不是图省事**: 去读文件只会拿到
        // "无法读取源码", 而面板要显示的正是那份**真会被写出去**的字节 (同一个真源)。
        if item.isSynthetic { return PiRpcTransport.dreamExtensionSource }
        return (try? String(contentsOfFile: item.path, encoding: .utf8)) ?? L("// 无法读取源码")
    }

    func toggleExtensionsPanel() {
        showExtensionsPanel.toggle()
        // 与另外两个 toggle 同一形态 (先 toggle 再在"打开"分支清场) —— 三条对称,
        // 后来者照抄任一条都不会漏掉第三个 flag。
        if showExtensionsPanel {
            showKnowledgePanel = false
            showScheduledPanel = false
            showTeamPanel = false
            scanExtensions()
        }
    }

    /// 侧栏面板互斥不变量: 主区四块面板 (知识 / 定时 / 团队 / 插件) **至多一个**为真。
    /// ⚠️ **不含 `showSettingsPanel`** —— P14 起设置是独立窗口, 本来就能与任一主区面板并存。
    /// 由冒烟守卫 (P14): 任何 toggle 之后都必须成立。
    var panelsExclusive: Bool {
        [showKnowledgePanel, showScheduledPanel, showTeamPanel, showExtensionsPanel]
            .filter { $0 }.count <= 1
    }

    // Layout
    @Published var sidebarCollapsed: Bool = false

    init(transport: (any AgentTransport)? = nil, dbPath: String? = nil,
         managedExtensionsDir: String? = nil, modelKeyStore: (any ModelKeyStore)? = nil,
         mailboxCredentials: (any MailboxCredentialStore)? = nil) {
        // 默认参数表达式是非隔离上下文, transport 的创建放进来。
        // P3.2: 检测到 pi 二进制 → 真引擎; 缺失时 Release 下不再静默降级 Mock
        // (假数据演戏是发布事故), 置 engineMissing 由 UI 报错; DEBUG 保留 mock 回归基线。
        // P4.0.2: 单实例 → 池。注入实例仅供冒烟/测试 (全会话共用, 串行回归基线);
        // 常规路径只建能力探测实例, 会话实例在首次 send 时按需拉起。
        let probe = transport ?? Self.makeTransport()
        capabilityProbe = probe
        let engineGone = probe is PiRpcTransport && !PiRpcTransport.available()
        engineMissing = engineGone
        // 无默认值的 let 需最先初始化 (两阶段: 赋值前不可访问 self)
        self.injectedTransport = transport
        self.managedExtensionsDir = managedExtensionsDir ?? (NSHomeDirectory() + "/.mangox/extensions")
        // ⚠️ 走 `current`（不是直接 `KeychainModelKeyStore()`）: 冒烟进程靠它整体换成内存实现 ——
        //    否则 `init` 尾部那次 `scanExtensions()` 会去读用户**真实**钥匙串（条目存在时弹窗 +
        //    `SecItemCopyMatching` 一直等答复 ⇒ 冒烟挂死）。见 `KeychainModelKeyStore.current`。
        self.modelKeyStore = modelKeyStore ?? KeychainModelKeyStore.current
        self.mailboxCredentials = mailboxCredentials ?? KeychainMailboxCredentialStore.current

        // 启动页第 1 行: 没装 pi ⇒ 这一步**根本没有发生**, 如实留空 (既不算失败, 也不算做完)。
        // 装了的话这里**不**打勾 —— "引擎起来了"的判据是 pi 真的答了话 (`Process.run` 返回
        // 只说明 fork 成功, 起完立刻死的 pi 一样会返回), 见 `didUpdateModelState`。
        // ⚠️ 必须排在上面那几个 `self.xxx =` **之后**: 两阶段初始化里, 存储属性没填满之前
        //    连读都不能读, `boot.skip()` 这种"访问 self 属性"的调用会直接编译不过。
        if engineGone { boot.skip(.engine) }

        // P3.1: 首启播种 SampleSession, 之后全部从 SQLite 加载; 打不开库则回退纯 mock
        // dbPath: smoke 注入独立库文件用 (默认 ~/.mangox/mangox.db)
        let store = dbPath.flatMap { try? PersistenceStore(path: $0) } ?? (try? PersistenceStore())
        persistence = store
        if let store {
            try? store.migrate()
            if !store.isSeeded() {
                try? store.seed(projects: SampleSession.projects,
                                chats: SampleSession.chats,
                                initialSessionId: UUID(),
                                messages: [])   // mock 演示数据已移除, 首启即空库
            }
            projects = (try? store.loadProjects()) ?? []
            boot.finish(.workspace, n: projects.count)   // 启动页第 3 行
            chats = (try? store.loadChats()) ?? []
            knowledgeItems = (try? store.loadKnowledge()) ?? []
            // P11.4: 知识库挂载记录 (用户挂的那批)。固定根(两个笔记根)不落库、由笔记目录现算。
            knowledge.knowledgeBases = (try? store.loadKnowledgeBases()) ?? []
            scheduledTasks = (try? store.loadScheduled()) ?? []
            // 2026-11-20: 日志会话的配置行**对齐到任务**（幂等，正常启动零写入）。
            //
            // 为什么要在启动时治一次：加这条规则之前，那一行会被"用户拨 pill"写穿，老库里
            // 可能留着别人的模型（实测: 一个助理日志会话里躺着与 `app_default_config`
            // 逐字段相同的 `deepseek-v4-pro`，而任务配的是 minimax）。启动恢复
            // （下面 `loadLastSession` 那一支）仍然按行恢复 ⇒ 不治的话一开机就显示假值。
            // 这是**一次性迁移**, 不是常规路径: 现在没有任何路径会把全局写进这一行
            // （`stampSessionConfig` 对日志会话直接返回），所以正常情况一次都不写。
            for t in scheduledTasks {
                guard let logId = t.logSessionId, let cfg = t.config else { continue }
                if store.loadSessionConfig(id: logId) != cfg {
                    store.saveSessionConfig(id: logId, config: cfg)
                }
            }
            // P19: 助理结论。启动即读 —— 收件箱是"待处理事项", 不能等打开定时页才加载。
            findings = (try? store.loadFindings()) ?? []
            findingActions = (try? store.loadFindingActions()) ?? []
            mailboxAccounts = (try? store.loadMailboxAccounts()) ?? []
            // P19.2 S15b: 飞书机器人。**必须在 `remote.attach(self)` 之前**（788 行）——
            // 服务要在接线那一刻就知道"该连哪几个"。
            remoteBots = (try? store.loadRemoteBots()) ?? []
            // P19 S6: 上一进程中断的执行收回原状（`running` + 不常驻 = 永久卡死）
            scheduler.recoverInterruptedExecutions()
            // P7-M3: custom_models 一次性迁入 models 表 (幂等), 再加载自管真源
            // (P5.1 的自定义模型内存层已于 2026-09-23 删除; 表保留以兼容旧版本库)
            _ = (try? store.migrateLegacyCustomModels()) ?? 0
            managedModels = (try? store.loadManagedModels()) ?? []
            // P10.3v2: 启动恢复 — 先载 App 默认 KV; 选中会话存过配置用自己的,
            // 否则回落 App 默认 (独立于会话, 不吃别的会话的劫持); 首次运行退 last_session_config。
            appDefaultConfig = store.loadAppDefaultConfig()
            if let last = store.loadLastSession(),
               allConversations.contains(where: { $0.id == last }) {
                selectedConversationId = last
                messages = replayMessages(for: last)
                // 2026-11-26: 启动时把今日 token 快照读一次 —— 不读的话状态栏那格会在
                // 第一轮之前一直显示 0（而它明明有钱已经花出去了）。
                refreshTurnTokensToday(sid: last)
                if let cfg = store.loadSessionConfig(id: last) {
                    applySessionConfig(cfg)
                } else if let def = appDefaultConfig {
                    applySessionConfig(def)
                } else if let lastCfg = store.loadLastSessionConfig() {
                    applySessionConfig(lastCfg)
                }
            } else if let def = appDefaultConfig {
                // 无选中会话也恢复默认期望 (重启后新建会话免重选)
                applySessionConfig(def)
            } else if let lastCfg = store.loadLastSessionConfig() {
                applySessionConfig(lastCfg)
            } else {
                selectedConversationId = nil
                messages = []
            }
        } else {
            messages = []   // 库不可用降级: 空态 (mock 演示数据已移除)
        }

        // delegate 挂接必须在全部存储属性初始化之后 (两阶段初始化)
        probe.delegate = self
        if let store {
            bashWhitelist = store.loadBashWhitelist()   // P3.10: 学习白名单恢复
            disabledExtensionPaths = store.loadDisabledExtensions()   // P3.11: 扩展启停恢复
            maxConcurrentTurns = store.loadSetting(key: "max_concurrent_turns", defaultValue: 10)   // P4.0.4
            completionNotificationsEnabled =
                store.loadSetting(key: "completion_notifications", defaultValue: 1) == 1   // P4.1
            backupDirectory = store.loadSettingText(key: "backup_dir")   // P8-T28
            lastBackupSummary = store.loadSettingText(key: "backup_last")
            lockScreenMode = LockScreenMode.resolve(store.loadSettingText(key: "lock_screen_mode"))   // 锁屏运行
            // 诊断日志的两个开关 (2026-11-05)。⚠️ 走 settings 表而不是 UserDefaults ——
            // 仓里所有设置都住这张表 (能被备份一起带走), 多一个真源就多一处会漂。
            diagLogEnabled = store.loadSetting(key: "diag_log", defaultValue: 1) == 1
            diagLogBodyRecording = store.loadSetting(key: "diag_log_body", defaultValue: 0) == 1
            // ⚠️ 这两行**不能**省, 也**不能**指望上面两个赋值触发 `didSet`:
            //    在 `init` 体内给存储属性赋值**不调属性观察器**(Swift 语义) ⇒ 单例里的开关
            //    会停在默认值上, 表现是"设置页明明关着、日志照写", 而且没有任何红灯。
            DiagnosticLog.shared.setEnabled(diagLogEnabled)
            DiagnosticLog.shared.setBodyRecording(diagLogBodyRecording)
            // P18: computer use 的开关与作用域 —— 与其它设置同一张表(能被备份一起带走)。
            // ⚠️ 落盘口子在这里接: 单例自己不持有 persistence, 冒烟里它是 nil ⇒ 只测纯函数。
            ComputerSettings.shared.restore(
                enabledRaw: store.loadSettingText(key: ComputerSettings.enabledKey),
                bundlesRaw: store.loadSettingText(key: ComputerSettings.bundlesKey),
                actRaw: store.loadSettingText(key: ComputerSettings.actBundlesKey),
                imageRaw: store.loadSettingText(key: ComputerSettings.imageBundlesKey),
                takeoverRaw: store.loadSettingText(key: ComputerSettings.takeoverKey),
                tapRaw: store.loadSettingText(key: ComputerSettings.tapKey),
                typeRaw: store.loadSettingText(key: ComputerSettings.typeKey),
                keysRaw: store.loadSettingText(key: ComputerSettings.keysKey))
            ComputerSettings.shared.onPersist = { [weak self] key, value in
                self?.persistence?.saveSettingText(key: key, value: value)
            }
            // 声音（2026-11-27 建 / 11-28 扩成语音 + 键盘两族）。与上面同一张表、同一套落盘口子。
            // ⚠️ 默认全关见 `SoundSettings` 文件头：启动页改成每次都播之后，
            //    启动音默认开 = 每次开 App 都在办公室里响一声。
            // 键清单只有 `SoundSettings.allKeys` 一份 —— 以后加一个键不用动这里。
            SoundSettings.shared.restore(
                Dictionary(SoundSettings.allKeys.compactMap { k in
                    store.loadSettingText(key: k).map { (k, $0) }
                }, uniquingKeysWith: { first, _ in first }))
            SoundSettings.shared.onPersist = { [weak self] key, value in
                self?.persistence?.saveSettingText(key: key, value: value)
            }
            // P21 批 1: MiniMax 能力（语音识别 + 生图）的开关与档位。同一张表、同一套口子。
            // ⚠️ 默认是**开**（与上面的声音正好相反，理由见 `MiniMaxSettings` 文件头）——
            //    真正挡误用的不是开关，是 key 没填（没 key 时按钮置灰、工具不挂载）。
            MiniMaxSettings.shared.restore(
                Dictionary(MiniMaxSettings.allKeys.compactMap { k in
                    store.loadSettingText(key: k).map { (k, $0) }
                }, uniquingKeysWith: { first, _ in first }))
            MiniMaxSettings.shared.onPersist = { [weak self] key, value in
                self?.persistence?.saveSettingText(key: key, value: value)
            }
            // key 有没有变 —— `@Published` 观察不到钥匙串，得在这里同步一次初值。
            MiniMaxSettings.shared.refreshHasKey()
            // ⚠️ 这两行的**顺序**不能换:
            //    ① `pruneUnsupported` 会把"不在支持列表里"的旧勾选摘掉（2026-11-06 起只有手册
            //       覆盖的那几个 App 能勾, 见 `ComputerSettings.supported(installed:)`）—— 它靠 `didSet` 落库,
            //       所以**必须在 `onPersist` 接上之后**跑, 否则摘掉的值只活在内存里、库里躺着旧的;
            //    ② `refresh` 把 `options` 填上。它原来靠设置页的 `onAppear` 触发, 而审批桥
            //       (`resolveBundle`) 在没有 `options` 时会退回"此刻正在跑的所有 App" ——
            //       那会把一个目录外的 App 认出来、再写一句"去设置里勾上"（而设置里根本没有它）。
            //       现在列表是固定白名单、刷新是毫秒级 ⇒ 启动就填好。
            ComputerSettings.shared.pruneUnsupported(installed: ComputerSettings.installedThirdParty())
            ComputerSettings.shared.refresh()
            capture.restore(CaptureHotkey.load(persistence: store))   // P8-T27 (P9.1d: 状态随 CaptureService)
        }
        // P9.1b/c/d: 子 store 挂接 + objectWillChange 转发 (两阶段初始化完成后才可引用 self)
        scheduler.attach(self)
        knowledge.attach(self)
        model.attach(self)
        capture.attach(self)
        backup.attach(self)
        remote.attach(self)
        schedulerCancellable = scheduler.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        knowledgeCancellable = knowledge.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        modelCancellable = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        captureCancellable = capture.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        backupCancellable = backup.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // P21: 设置页那两个开关与那把 key 变了 ⇒ 插件面板那行要跟着翻（"未配置 Key" / "已关闭"
        // ↔ 正常）。
        //
        // ⚠️ 判据取的是**派生量**（`imageEnabled ∧ hasKey`，即 `allowsImageTool` 的等价），
        //    不是三个 `@Published` 各发一次: 只切语言 / 只调档位也会触发 `objectWillChange`，
        //    拿它去重扫等于每动一下下拉框就重写一遍 `.ts` 文件。
        // ⚠️ `removeDuplicates` 必须在 `dropFirst` **之前**: 反过来的话"初值 X → 第一个真变化
        //    也是 X"会被当成变化放行（`refreshHasKey()` 在 `onAppear` 里每次都跑）。
        // ⚠️ `scanExtensions()` 是**幂等**的（文件内容相等就不写），所以这里不用防抖。
        miniMaxCancellable = MiniMaxSettings.shared.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        miniMaxGateCancellable = Publishers.CombineLatest(MiniMaxSettings.shared.$imageEnabled,
                                                         MiniMaxSettings.shared.$hasKey)
            .map { $0 && $1 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.scanExtensions() }
        // P15.3: 预置那条 dream 任务 (**默认关**)。放在 attach 之后是因为它要读 `scheduledTasks`
        // (上一行 492 已经载完) 与 settings KV; 摆在 attach 外面是**刻意的** ——
        // `attach` 是纯接线, 种数据不该藏在接线里（同"一件事只有一个地方做"那条）。
        scheduler.seedDreamTaskIfNeeded()
        // 启动页第 4 行。刻意排在 `seedDreamTaskIfNeeded()` **之后** ——
        // dream 那条预置任务也是"定时任务表"的一部分, 先打勾再种数据就是谎报。
        // 读数取的是**助理**（`kind == .assistant`）而不是任务总数: 那一行写的是
        // 「助理与定时」, 拿一堆 cron 任务去充"助理"是另一回事。
        boot.finish(.assistants, n: scheduledTasks.filter(\.isAssistant).count)
        knowledge.reloadProposals()   // P15.3: 提案列表的首屏数据 (收口处会再刷)
        // 侧问快照的孤儿回收: 开机扫一次 —— 判据是"有没有主"而不是"放了几天" (见函数注释)。
        // ⚠️ 必须在**任何新侧问**之前跑: 此刻 `pendingForkTemp` 恒空, 所以还躺着的
        //   `side-snapshot-*` 全是上一个进程留下的遗腹子, 没有被误删的可能。
        pruneOrphanSideSnapshots()
        scanExtensions()   // P3.11: 扫描 + 快照托管扩展列表 (池实例 spawn 期加载)
        syncWorkspaceContext()   // 文件树扫描 (P3.4); cwd 在每次 send 前按实例下发
        // P3.7: 注入块快照 (池实例 spawn 期消费)
        knowledge.refreshSnapshot()
        // P7-M3: 物化产物先于探测拉目录 — probe 首次 spawn 带上 PI_CODING_AGENT_DIR,
        // get_available_models 只报自管模型 (顺序反了会先拉到全量目录)
        refreshPIConfig()
        // 启动页第 2 行。放在这里而不是更早: 凭据是**物化配置时**才真去钥匙串读的
        // (`refreshPIConfig` → `ModelMaterializer`), 上一行跑完才有那个读数。
        boot.finish(.model, n: SecretVault.vaultReadCount)
        // 引擎那一行从这一刻起算"在跑": 下面那句才会真去 spawn。放得更早（比如 init 开头）
        // 就是拿"还没开始"装作"正在进行" —— 而那 150ms 恰恰是 sqlite 在干活的时候。
        boot.begin(.engine)
        probe.refreshCapabilities()   // P3.5: 模型/effort 上报 (pi 拉起 + get_state/models)
        scheduler.startScheduler()   // P3.6: 每秒 tick, 分钟对齐检查到期任务
        // P19.2 S15: 飞书通道。**排在调度器之后** —— 它收到的一句话要投进某个助理的会话，
        // 而那场会话由 `scheduler.ensureLogSession` 建出来（调度器没就位就没有会话可投）。
        remote.autostart()

        // 启动页第 5 行。**这一行是启动页存在的理由** —— 它等的是"上次那场会话回放完
        // 并且真的贴到底", 实测 1023 条会话从这一刻到贴底还有 ~2.4s, 而那 2.4s 正是
        // 用户会看见"窗口在、画面还在跳"的那段。判据不放这里: 落底是**视图**事实
        // (只有 `ChatView` 知道文档多高), 由它那一拍的读数回报 (`ChatView.logBeat`)。
        // 没有要回放的会话 ⇒ 没什么可等, 当场收。
        if messages.isEmpty || selectedConversationId == nil {
            boot.finish(.sessions, n: chats.count)
        } else {
            boot.begin(.sessions)
        }

        // WAL 落盘 + 杀在途 pi: 强杀/exit 不跑 deinit, 数据滞留 -wal 会在下次清库时全丢;
        // 在途回合的 pi 若不终止会变孤儿进程继续烧 LLM token
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPersistence()
                self?.capabilityProbe?.shutdown()
                self?.transports.values.forEach { $0.shutdown() }
                self?.scheduler.stopScheduler()   // P17: 停 tick + 交还防 App Nap 的断言
                self?.remote.stop()               // P19.2 S15: 关 stdin ⇒ 桥自己退（不留孤儿 node）
            }
        }
    }

    /// SQLite WAL → 主文件落盘 (供退出钩子与冒烟测试调用)。
    func flushPersistence() {
        persistence?.checkpoint()
    }

    // MARK: - P8-T28 手动备份 (P9.1d 起逻辑在 BackupService, 此处仅转发)

    /// 记忆备份目录 (Settings 选择时调用)。
    func setBackupDirectory(_ path: String) {
        backup.setBackupDirectory(path)
    }

    /// 手动备份同步版 (冒烟 T28 直测; UI 走 performManualBackupInBackground)。
    @discardableResult
    func performManualBackup(destRoot: String, now: Date = .now) -> BackupOutcome {
        backup.performManualBackup(destRoot: destRoot, now: now)
    }

    /// P9-#11: UI 入口 — checkpoint 后在后台线程拷贝, 大附件库不再冻结主线程。
    func performManualBackupInBackground(destRoot: String, now: Date = .now) {
        backup.performManualBackupInBackground(destRoot: destRoot, now: now)
    }

    /// 冒烟: 持久层直访 (persistence 私有; T18 需直写 session_file 行模拟"有记忆")。
    var persistenceDebug: PersistenceStore? { persistence }

    /// 记录"上一次作业会话" (启动恢复用)。选中会话变化的所有入口都要调。
    private func markLastSession() {
        if let sid = selectedConversationId {
            try? persistence?.saveLastSession(id: sid)
        }
    }

    // MARK: - P8-T27 快速捕获 (P9.1d 起逻辑在 CaptureService, 此处仅转发)

    /// P8-T27: 捕获目标 —— 新会话(归项目) 或 追加到既有会话。
    typealias CaptureTarget = CaptureService.CaptureTarget

    let capture = CaptureService()
    var captureHotkey: CaptureHotkey { capture.captureHotkey }

    /// P8-T27: 改键 (Settings 录制后调用; 重注册由 Settings 层调 Controller)。
    func setCaptureHotkey(_ hk: CaptureHotkey) {
        capture.setCaptureHotkey(hk)
    }

    /// P8-T27: 上次捕获目标 (pill 记忆; KV 文本)。
    var captureMemo: String? { capture.captureMemo }

    func setCaptureMemo(_ raw: String?) {
        capture.setCaptureMemo(raw)
    }

    /// 捕获条发送: 即发即跑 (无人值守关审批)。
    /// 返回目标会话 id; nil = 拒绝 (空文本/引擎缺失/并发满/目标无效, 原因走横幅)。
    @discardableResult
    func submitCapture(text: String, target: CaptureTarget) -> UUID? {
        capture.submitCapture(text: text, target: target)
    }

    // MARK: - Sidebar interactions

    /// Codex 式新建会话：插入 Chats 平铺区顶部并选中, 消息清空。
    func newConversation() {
        let item = ConversationItem(title: Self.defaultConversationTitle)
        chats.insert(item, at: 0)
        selectedConversationId = item.id
        messages = []
        showKnowledgePanel = false   // 从面板发起新会话 → 回会话视图
        showScheduledPanel = false
        showTeamPanel = false
        showExtensionsPanel = false
        try? persistence?.insertChatSession(item)
        markLastSession()
        stampSessionConfig()   // P10.3: 新会话落生即快照当前配置 (重启恢复有据)
        syncWorkspaceContext()   // 新 chat 无项目 → 工作区清空, Work 回 Chat
    }

    /// 重命名会话（保留 id, 刷新 updatedAt）。
    ///
    /// ⚠️ **落库那一行必须排在两个内存分支之后** —— 2026-10-19 修的一处长期缺陷:
    /// 项目分支原来是 `return` 出函数, 把下面的 `renameSession` 一起跳过了 ⇒
    /// **项目下的会话从来没落过标题**（重启回读仍是 `New chat`, 再发一条消息又"自动命名"一次,
    /// 标题于是每次都跟着最新那条消息漂）。平铺 `chats` 分支没有 `return`, 所以缺陷只在项目区出现;
    /// 而 T20 的断言只看 `store.chats` ⇒ 全程绿灯。现在两个分支都只**改内存**, 落库统一在出口。
    func renameConversation(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let pidx = projects.firstIndex(where: { $0.items.contains { $0.id == id } }),
           let iidx = projects[pidx].items.firstIndex(where: { $0.id == id }) {
            let old = projects[pidx].items[iidx]
            projects[pidx].items[iidx] = ConversationItem(
                id: old.id, title: trimmed,
                updatedAt: .now,
                unreadCount: old.unreadCount,
                sideOf: old.sideOf)   // P6.3.1: 侧问标记保留 (重建构造防丢)
        }
        if let idx = chats.firstIndex(where: { $0.id == id }) {
            let old = chats[idx]
            chats[idx] = ConversationItem(id: old.id, title: trimmed,
                                          updatedAt: .now,
                                          unreadCount: old.unreadCount,
                                          sideOf: old.sideOf)
        }
        try? persistence?.renameSession(id: id, title: trimmed, updatedAt: .now)
    }

    /// 会话在磁盘上留了什么 —— **先探后删**的前一半。
    ///
    /// ⚠️ **必须在删库行之前调**: 侧问的 transcript 路径存在 `sessions.session_file`、
    /// "有没有附件"要从 `events` 解出来 —— 行一删这两样都读不到了。
    private struct SessionDiskFootprint {
        let explicitTranscript: String?
        /// 侧问的 fork 源（可能是源会话的 transcript，也可能是我们自己截的快照）。
        let forkSource: String?
        let hasAttachments: Bool
    }

    private func diskFootprint(of id: UUID) -> SessionDiskFootprint {
        SessionDiskFootprint(
            explicitTranscript: persistence?.loadSessionFile(id: id),
            forkSource: persistence?.sideChatInfo(id: id)?.sourceFile,
            // ⚠️ 判据 = **磁盘上有没有这个目录**，不是"消息里有没有 attachments"（2026-12-01 修）。
            //    原来只看 `message.attachments`（用户**上传**的图），而 `generate_image` 生成的图
            //    记在 `ToolCall.imagePaths`、**不在那一列** ⇒ 只生过图的会话永远判 false ⇒
            //    删会话时整个附件目录留下。实测已有 4 个**已删除会话**的目录还在（36 个文件）。
            //    判"要不要删"和"删的是谁"必须指向同一个对象 —— `removeSessionAttachments`
            //    删的就是这个目录，那就直接问它还在不在。
            hasAttachments: Self.attachmentsExistOnDisk(id))
    }

    /// 会话的附件目录是否真的在磁盘上。
    ///
    /// ⚠️ 抽成 `static` 是为了冒烟能直接打：这条判据的旧版（读 `message.attachments`）
    ///    在"只生成过图"的会话上恒为 false，而**没有任何红灯** —— 属于"删的判据和谁持有
    ///    该文件不同源"那一类（少认一列 = 该删的没删）。
    static func attachmentsExistOnDisk(_ id: UUID) -> Bool {
        FileManager.default.fileExists(
            atPath: ImagePipeline.attachmentsDirectory(sessionID: id).path)
    }

    /// 后一半: 真去 unlink。**半径只有这一处定义**（删会话 / 删项目共用 —— 同一个动作不该有两种半径）。
    ///
    /// - **图片附件恒删**（2026-10-13 boss 拍板）: 消息行一没它就是孤儿, 谁也引用不到。
    ///   刻意**不给它开关**: 二次确认里那句"保留 AI 记忆文件"说的是 transcript, 不是附件。
    /// - **transcript 按 `deleteTranscript`**: 它是 agent 的对话记忆, 误删不可恢复 ⇒
    ///   留给用户在二次确认里选（P15.8b 之后仍然如此）。
    private func removeSessionFiles(_ id: UUID, _ fp: SessionDiskFootprint, deleteTranscript: Bool) {
        if deleteTranscript {
            if let explicit = fp.explicitTranscript {
                PiRpcTransport.removeSessionFile(atPath: explicit)   // fork 产物 (文件名不可派生)
            } else {
                PiRpcTransport.removeSessionFile(for: id)            // pi 持久 transcript (派生路径)
            }
        }
        // **侧问快照恒删** —— 与上面的开关无关: `deleteTranscript` 说的是 agent 的记忆
        // (会话 transcript), 而快照是我们自己截的一份副本, **唯一的消费者就是这场侧问**。
        // 会话行一没, 它就成了谁也认领不到的孤儿（实测 238 个就是这么攒下来的）。
        // 判据用前缀: `turns == nil` 的整文件入口把 `fork_source_file` 直接指向源会话的
        // transcript, 那份**是** agent 的记忆, 归上面的开关管 ⇒ 这里绝不能碰。
        if let fork = fp.forkSource,
           (fork as NSString).lastPathComponent.hasPrefix("side-snapshot-") {
            PiRpcTransport.removeSessionFile(atPath: fork)
        }
        if fp.hasAttachments {
            ImagePipeline.removeSessionAttachments(sessionID: id)
        }
    }

    /// 删除会话；删的是当前会话则顺延选中第一个, 全空则回到空态。
    /// deleteTranscript = 连带删除 pi 持久 transcript (<uuid>.jsonl)。
    /// 默认保留: 文件是 agent 的对话记忆, 误删不可恢复 (UI 二次确认里让用户选)。
    /// 这场会话属于哪个助理（P19.2 S15 前置）。`nil` = 普通会话，或 Cron 的日志会话。
    ///
    /// 删除确认要靠它换文案：删助理的会话与删普通会话**后果不同**（前者会让助理忘掉
    /// 与你的对话），而"后果不同的两个动作共用一句危险提示"正是让人点错的原因。
    func assistantName(forSession sid: UUID) -> String? {
        scheduler.scheduledTasks.first { $0.isAssistant && $0.logSessionId == sid }?.name
    }

    func deleteConversation(_ id: UUID, deleteTranscript: Bool = false) {
        // P19.2 S15 前置: 这场会话若属于某个助理 ⇒ 把那一列清成 nil（不留悬空指针）。
        // 方向是**单向的**: 这里只清列、不删任务 —— 删任务那一侧才删会话，两边都回头就成环。
        scheduler.detachAssistantSession(id)
        evictTransport(id)   // P4.0.2: 逐出池实例 (终止在途 pi + 清回合状态), 无论是否当前选中
        let fp = diskFootprint(of: id)                  // ① 先探 (必须在删行前)
        try? persistence?.deleteSession(id: id)         // ② 删行 (连带清 events)
        removeSessionFiles(id, fp, deleteTranscript: deleteTranscript)   // ③ 再删文件
        for g in projects.indices {
            projects[g].items.removeAll { $0.id == id }
        }
        chats.removeAll { $0.id == id }
        if selectedConversationId == id {
            if let first = allConversations.first {
                selectedConversationId = first.id
                messages = replayMessages(for: first.id)
                markLastSession()
            } else {
                selectedConversationId = nil
                messages = []
            }
            syncWorkspaceContext()   // 选中会话变化 → 工作区上下文跟随
        }
    }

    /// 从 SQLite 重放事件流; 库不可用时降级空态 (mock 演示数据已移除)。
    func replayMessages(for id: UUID) -> [ChatMessage] {   // P9.1b: internal — SchedulerService 交接文件重建
        guard let persistence else { return [] }
        return (try? persistence.loadMessages(sessionId: id)) ?? []
    }

    // MARK: - P10.5: 先切再渲染 (切换零阻塞)

    /// 重放代数: 每次冷切递增, 后台 decode 落地时校验防串台 (X→Y→X 快速反弹丢弃过期结果)。
    private var replayGen = 0

    /// P10.5: 先切再渲染 — 缓存命中同步上屏 (亚毫秒); 未命中先空态 + 在途镜像上屏,
    /// 全量重放挪后台 (只读连接 SELECT + 纯函数投影), 落地校验选中未变再替换。
    private func loadMessagesForSwitch(_ id: UUID) {
        guard let p = persistence else {
            messages = []
            return
        }
        if p.isReplayCached(id) {
            messages = replayMessages(for: id)
            mergeInflightIfRunning(id)
            return
        }
        messages = []
        mergeInflightIfRunning(id)   // 在途产出先上屏, 不等后台 decode
        replayGen += 1
        let gen = replayGen
        Task.detached(priority: .userInitiated) { [weak self] in
            let decoded = p.replayMessagesInBackground(sessionId: id)
            await MainActor.run { [weak self] in
                guard let self, self.selectedConversationId == id, gen == self.replayGen else { return }
                // 落地合并: decoded 之后追加 decode 期间新增的 (用户新发/在途流式, 整体保留在尾部)
                let known = Set(decoded.map(\.id))
                let extras = self.messages.filter { !known.contains($0.id) }
                self.messages = decoded + extras
                self.mergeInflightIfRunning(id)
            }
        }
    }

    /// 会话回合在途 → 合并实时镜像 (库快照 + 在途产出), 切回不缺半截;
    /// 已落库的 finalized 块 replay 已含 → 按 id 去重。
    private func mergeInflightIfRunning(_ id: UUID) {
        guard runningTurns.contains(id), let live = liveTurns[id] else { return }
        let known = Set(messages.map(\.id))
        messages.append(contentsOf: live.filter { !known.contains($0.id) })
        liveTurns[id] = nil   // 后续事件直接进 messages (已选中)
    }

    /// P10.5: 流式宿主判定 (视图或镜像中存在该消息) —— 通行则丢弃迟到 chunk。
    private func hasStreamingHost(_ id: UUID, sid: UUID) -> Bool {
        if messages.contains(where: { $0.id == id }) { return true }
        return (liveTurns[sid] ?? []).contains { $0.id == id }
    }

    // MARK: - Workspace (P3.4: 文件树扫描 + 项目目录管理)

    /// 重扫文件树 (cwd 在每次 send 前按会话实例下发, P4.0.2 池化)。
    /// P10.5: 根目录未变即跳过 — 消除每次切会话的重复文件系统扫描。
    private var lastSyncedWorkspaceRoot: String?
    private var syncedNilWorkspaceRoot = false
    private func syncWorkspaceContext() {
        let root = activeProjectPath
        if let root {
            guard root != lastSyncedWorkspaceRoot else { return }
            lastSyncedWorkspaceRoot = root
        } else {
            guard !syncedNilWorkspaceRoot else { return }
            syncedNilWorkspaceRoot = true
        }
        if let root {
            fileTree = WorkspaceScanner.scanShallow(root: root)   // lazy: 只扫一层, 展开时按需加载
        } else {
            fileTree = []
        }
        // P3.11: 项目区扩展跟随 cwd, 目录变了重扫 (托管/全局区结果不变, 幂等)
        scanExtensions()
        // P7-M4: 档位按项目记忆, 切项目即恢复该项目档位 (默认 standard)
        restoreAgentMode()
    }

    // MARK: - P7-M4 模式档位持久化 (settings KV, 存 AgentMode.rawValue)
    // ⚠️ P13 之前这里存的是 `allCases` **序号** —— "位置即存储键"。加 codemode 时若沿用,
    //    老库里的 0/1/2 会整体改义 (老用户的 full 静默变 standard, 零红灯)。
    //    现改存 rawValue; 老库的序号值由 `AgentMode.init(storageValue:)` 按**冻结的旧顺序表**反解,
    //    所以不需要一次性数据迁移 (读时反解, 写回时自动变成新形态)。

    /// ⚠️ internal (不是 private): 冒烟要按**真实 key** 往 KV 里种老形态的序号值来验迁移 ——
    ///    在判据里手拼一遍 `"agent_mode.\(pid.uuidString)"` 会让判据**自证** (拼错照样绿)。
    var agentModeKey: String {
        if let pid = selectedProjectId { return "agent_mode.\(pid.uuidString)" }
        return "agent_mode"
    }

    private func saveAgentMode() {
        persistence?.saveSettingText(key: agentModeKey, value: agentMode.storageValue)
    }

    func restoreAgentMode() {
        suppressConfigStamp = true   // P10.3: 项目级档位恢复是程序性写值, 不写穿会话快照
        defer { suppressConfigStamp = false }
        let raw = persistence?.loadSettingText(key: agentModeKey)
            ?? AgentMode.standard.storageValue
        agentMode = AgentMode(storageValue: raw)
    }

    // MARK: - P18 会话工具面漂移 ("这个会话看不到本次该有的工具")

    /// 本会话**看不到**的工具名（空 = 不缺）。
    ///
    /// 为什么要有: pi 把工具清单钉在会话首轮的 system message 里（见 `ToolFaceDrift` 文件头），
    /// 于是**扩展新增的工具只对新会话生效** —— 老会话里模型会说"我没被授予这个工具",
    /// 而那看起来与"功能没做"一模一样。
    @Published private(set) var toolFaceMissing: [String] = []

    /// 用户关掉提示的会话。**只在内存** —— 重启后再提示一次是有意的:
    /// 那时他多半已经忘了, 而这条提示的代价只是一行字。
    private var toolFaceDismissed: Set<UUID> = []

    /// 每个会话上次算出来的结果 + 当时的文件 mtime + **算的时候那一档看不看得见扩展工具**。
    /// mtime 没变就不重读。
    /// ⚠️ 长会话的 jsonl 是几 MB ⇒ 每次发消息都全量解析会把"发送"变成可感知的卡顿。
    /// ⚠️ `exposes` 必须一起进缓存键: 用户把档位从 full 切到 minimal 时文件**一个字节都没变**,
    ///    只看 mtime 就会拿着旧结论继续报"缺两个工具"。
    private var toolFaceCache: [UUID: (mtime: Date?, exposes: Bool, missing: [String])] = [:]

    /// 重算当前会话的工具面漂移。调用点: **选中会话**（立即上屏）与**发送前**（勾选可能刚改过）。
    func refreshToolFaceDrift() {
        guard let sid = selectedConversationId, !toolFaceDismissed.contains(sid) else {
            toolFaceMissing = []
            return
        }
        let path = PiRpcTransport.sessionFilePath(for: sid)
        guard FileManager.default.fileExists(atPath: path) else {
            // 还没跑过第一轮 = 还没有被钉住的东西 ⇒ 首轮会按当前工具集重新钉一遍, 不存在"缺"。
            toolFaceCache[sid] = (nil, agentMode.exposesExtensionTools, [])
            toolFaceMissing = []
            return
        }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        let exposes = agentMode.exposesExtensionTools
        if let cached = toolFaceCache[sid], cached.mtime == mtime, cached.exposes == exposes {
            toolFaceMissing = cached.missing
            return
        }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            // 读不出来就**不乱报**: 静默当成"不缺"（宁可少说一句, 不能凭空指着一个会话说它坏了）。
            toolFaceMissing = []
            return
        }
        let pinned = ToolFaceDrift.pinnedToolNames(jsonl: text)
        // 与 spawn 的实际条件同源, 两条都要:
        //   ① 作用域为空 ⇒ 不起 helper ⇒ 扩展不挂;
        //   ② 档位把扩展工具裁掉时(minimal 的 allowlist / codemode 只剩一个工具), 对方世界里
        //      根本没有这几个名字 ⇒ 不算"缺"。**挂载不看档位**(2026-10-29 定案), 但"看得见"
        //      看 `--tools` —— 少判②就会给每一个 minimal 会话报一条永远修不好的假警报。
        //   ① 作用域为空 ⇒ 不起 helper ⇒ 扩展不挂（判据用 `activeAllowedBundles`,
        //      与 `PiRpcTransport` 那一处**同源**: 只勾视觉的 App 也会让助手起来,
        //      拿读面判会让一个挂着扩展的会话被误报"工具缺失"）。
        let expected = ToolFaceDrift.expectedToolNames(
            computerMounted: !ComputerSettings.shared.activeAllowedBundles.isEmpty,
            exposesExtensionTools: exposes)
        let miss = ToolFaceDrift.missing(pinned: pinned, expected: expected)
        toolFaceCache[sid] = (mtime, exposes, miss)
        toolFaceMissing = miss
    }

    /// 关掉提示（不落库）。用户已经知道这件事时, 反复提醒只会变成噪音。
    func dismissToolFaceDrift() {
        guard let sid = selectedConversationId else { return }
        toolFaceDismissed.insert(sid)
        toolFaceMissing = []
    }

    // MARK: - P10.3 会话级配置 (sessions.config 快照 + 跟随选中恢复)

    /// 程序性写值期间抑制 stamp (恢复/应用路径的 didSet 不回写, 防快照被启动默认值污染)。
    private var suppressConfigStamp = false
    /// P10.3v2: App 默认配置 (probe 上报的 pi settings 默认, 独立于任何会话)。
    /// NULL 会话 (无自己的 config 行) 选中时显示它, 不跟随被会话 apply 污染的可变全局。
    private(set) var appDefaultConfig: SessionConfig?

    /// probe 上报 pi settings 默认 → 捕获/刷新 App 默认配置 (每次启动覆盖, 跟踪 pi 默认);
    /// 当前选中会话若无自己的配置, 立即把显示切到默认 (防启动回落值滞留)。
    func captureAppDefault(provider: String, modelId: String, thinkingLevel: String) {
        guard !provider.isEmpty, !modelId.isEmpty else { return }
        let cfg = SessionConfig(provider: provider, modelId: modelId,
                                thinkingLevel: thinkingLevel,
                                agentMode: agentMode.rawValue, askApproval: askApproval)
        appDefaultConfig = cfg
        persistence?.saveAppDefaultConfig(cfg)
        backfillNullSessionConfigs(with: cfg)
        if let sid = selectedConversationId, persistence?.loadSessionConfig(id: sid) == nil {
            applySessionConfig(cfg)   // suppress 在 apply 内, 不写行
        }
    }

    /// 历史会话一次性回填: 无 config 行的统一落 App 默认 (用户拍板: 未正式使用, 模型取默认即可)。
    /// 幂等 — 已有配置的行不动; 回填后改动隔离语义对所有会话生效。
    private func backfillNullSessionConfigs(with cfg: SessionConfig) {
        for item in chats where persistence?.loadSessionConfig(id: item.id) == nil {
            persistence?.saveSessionConfig(id: item.id, config: cfg)
        }
    }

    /// 配置快照写穿: 写当前选中会话行 + last_session_config。调用点 = 用户动作入口
    /// (selectModel / askApproval didSet / agentMode didSet / newConversation 落生)。
    /// 被动浏览 (selectConversation) 永不写行 — 防 NULL 会话被当前全局固化。
    /// ⚠️ 例外 = **任务拥有的日志会话**: 那一行归任务, 这里直接返回（见下面那条）。
    func stampSessionConfig() {
        guard !suppressConfigStamp else { return }
        guard let target = selectedConversationId else { return }
        guard !currentProvider.isEmpty else { return }   // 探测未回填前无有效快照可记
        // ⚠️ 2026-11-20 boss 定: **日志会话的执行配置由任务单向拥有** ⇒ 日志会话这一行**不由这里写**。
        //    那一行的所有权全在 `SchedulerService`: 建会话时写 (`ensureLogSession`)、任务改配置时
        //    同步 (`updateScheduled`)，外加 `ChatStore` 启动时对齐一次（治老库）。在这里再写一遍是
        //    **同一个值的第四条写路径** —— 它不改变结果, 只让"谁拥有这一行"变模糊
        //    （本次事故的一半就是写路径太多）。`last_session_config` 也不动: 那是"人最后的选择"。
        if scheduler.owningTask(for: target) != nil { return }
        let cfg = SessionConfig(provider: currentProvider, modelId: currentModelId,
                                thinkingLevel: userThinkingLevelPinned ? thinkingLevel.rawValue : nil,
                                agentMode: agentMode.rawValue, askApproval: askApproval)
        persistence?.saveSessionConfig(id: target, config: cfg)
        persistence?.saveLastSessionConfig(cfg)
    }

    /// 会话配置应用到全局期望。didSet 副作用会同步 transport 池 (v1 全池收敛语义, 与手动拨开关一致);
    /// 模型已不在菜单 (自管删除) → 保留当前模型, 仅恢复其余项。
    func applySessionConfig(_ cfg: SessionConfig) {
        // P10.5: 等值短路 — 同配置会话间切换零 @Published 写/零 didSet/零落库 (渲染减负)
        let sameLevel = cfg.thinkingLevel == nil || cfg.thinkingLevel == thinkingLevel.rawValue
        if currentProvider == cfg.provider, currentModelId == cfg.modelId,
           sameLevel, agentMode.rawValue == cfg.agentMode, askApproval == cfg.askApproval {
            return
        }
        suppressConfigStamp = true
        defer { suppressConfigStamp = false }
        let known = isKnownModel(provider: cfg.provider, modelId: cfg.modelId)
        if known {
            currentProvider = cfg.provider
            currentModelId = cfg.modelId
        }
        if let raw = cfg.thinkingLevel, let level = ThinkingLevel(rawValue: raw) {
            thinkingLevel = level
            userThinkingLevelPinned = true   // 会话存过级别 = 用户钉死, 探测上报不再回写
        }
        if let mode = AgentMode(rawValue: cfg.agentMode) { agentMode = mode }
        askApproval = cfg.askApproval
        // 已存在的实例补推模型期望 (新实例 spawn 经 transportFor 快照, 不主动拉起进程)
        if let sid = selectedConversationId, let t = transports[sid] {
            if known, !currentProvider.isEmpty {
                t.setModel(provider: currentProvider, modelId: currentModelId)
            }
            if let raw = cfg.thinkingLevel { t.setThinkingLevel(raw) }
        }
    }

    /// 工作区列刷新入口 (手动刷新按钮与菜单 ⌘R 共用): 重扫顶层 + **每个已加载过的目录**,
    /// 再与旧树按「同级 + 同名 + 同类型」合并 (不动 cwd 绑定与扩展)。
    ///
    /// ⚠️ **不许整体替换**: `FileNode.id` 是现生成的 `UUID()` (WorkspaceModels.swift:12),
    /// 一棵新树 = 一组新视图身份 ⇒ 用户展开的目录会被收起来。合并把旧节点的 id 与展开态搬过来。
    func refreshFileTree() {
        guard let root = activeProjectPath else { return }
        fileTree = Self.mergeRescan(root: root, old: fileTree)
    }

    /// 菜单 ⌘R: 重扫文件树 + 给工作区视图发一次「重载 git / 语言统计」的信号。
    func refreshWorkspace() {
        refreshFileTree()
        workspaceRefreshTick &+= 1
    }

    /// 菜单 ⌘F: 把焦点送进工作区的文件过滤框。
    /// 口径: MangoX **没有全局搜索** (全仓无 search 实现) ⇒ 对齐 macOS「在当前视图里查找」的惯例,
    /// 不假装是"搜索整个 App"。
    func focusWorkspaceFilter() {
        guard canUseWorkspace else { return }
        workspaceVisible = true
        workspaceFilterFocusTick &+= 1
    }

    /// 重扫并与旧树合并 (递归到所有已加载过的目录)。
    static func mergeRescan(root: String, old: [FileNode]) -> [FileNode] {
        mergeLevel(fresh: WorkspaceScanner.scanShallow(root: root), old: old, relPath: "", root: root)
    }

    /// 逐层合并。匹配键 = **同级 + 同名 + 同类型** —— `isFolder` 也进判据,
    /// 否则同名的目录与文件会互相顶替 (拿到错的身份 = 展开态张冠李戴)。
    private static func mergeLevel(fresh: [FileNode], old: [FileNode],
                                   relPath: String, root: String) -> [FileNode] {
        fresh.map { node in
            guard let match = old.first(where: { $0.name == node.name && $0.isFolder == node.isFolder })
            else { return node }   // 新增节点: 用新身份, 与谁都不冲突
            let childRel = relPath.isEmpty ? node.name : "\(relPath)/\(node.name)"
            var children = node.children
            var loaded = node.childrenLoaded
            if node.isFolder, match.childrenLoaded {
                let dir = URL(fileURLWithPath: root).appendingPathComponent(childRel).path
                children = mergeLevel(fresh: WorkspaceScanner.scanDirectory(dir, depth: node.depth + 1),
                                      old: match.children, relPath: childRel, root: root)
                loaded = true
            }
            return FileNode(id: match.id, name: node.name, isFolder: node.isFolder, depth: node.depth,
                            isExpanded: match.isExpanded, childrenLoaded: loaded, children: children)
        }
    }

    /// lazy 展开: 后台扫描目标目录一层, 回主线程原位插入树 (保留节点 id, 展开态不跳)。
    func loadDirectory(relPath: String) {
        guard let root = activeProjectPath else { return }
        let dir = root + "/" + relPath
        let childDepth = relPath.components(separatedBy: "/").count
        Task.detached {
            let kids = WorkspaceScanner.scanDirectory(dir, depth: childDepth)
            await MainActor.run {
                self.fileTree = Self.inserting(kids, at: relPath, into: self.fileTree)
            }
        }
    }

    /// 按 relPath 定位目录节点, 原位替换 children (保留原 id → ForEach 身份稳定)。
    private static func inserting(_ children: [FileNode], at relPath: String, into nodes: [FileNode]) -> [FileNode] {
        var comps = relPath.components(separatedBy: "/")
        return insertHelper(nodes, &comps, children)
    }

    private static func insertHelper(_ nodes: [FileNode], _ comps: inout [String], _ children: [FileNode]) -> [FileNode] {
        guard let target = comps.first else { return nodes }
        var out: [FileNode] = []
        for node in nodes {
            var n = node
            if n.isFolder && n.name == target {
                if comps.count == 1 {
                    n = FileNode(id: n.id, name: n.name, isFolder: true, depth: n.depth,
                                 isExpanded: true, childrenLoaded: true, children: children)
                } else {
                    comps.removeFirst()
                    n = FileNode(id: n.id, name: n.name, isFolder: true, depth: n.depth,
                                 isExpanded: true, childrenLoaded: n.childrenLoaded,
                                 children: insertHelper(n.children, &comps, children))
                }
            }
            out.append(n)
        }
        return out
    }

    /// 新建 project 并绑定工作目录 (composer "新建项目" 入口)。
    /// Codex 流程: 项目与会话共生——建项目立即在其下开一个新会话并选中。
    func addProject(title: String, path: String) {
        let group = ProjectGroup(title: title, path: path, items: [])
        projects.append(group)
        try? persistence?.insertProject(group, position: Int64(projects.count))
        selectedProjectId = group.id          // 触发工作区扫描 + cwd 绑定
        createSession(in: group.id)
    }

    /// 在指定项目下新建会话并选中 (项目行 "..." 菜单 / 新建项目共用)。
    func createSession(in projectId: UUID) {
        guard projects.contains(where: { $0.id == projectId }) else { return }
        let item = ConversationItem(title: Self.defaultConversationTitle)
        if let g = projects.firstIndex(where: { $0.id == projectId }) {
            projects[g].items.insert(item, at: 0)
        }
        try? persistence?.insertChatSession(item, projectId: projectId)
        selectedProjectId = projectId
        selectedConversationId = item.id
        messages = []
        showKnowledgePanel = false
        showExtensionsPanel = false
        showScheduledPanel = false
        showTeamPanel = false
        markLastSession()
        syncWorkspaceContext()
    }

    /// 删除项目 (侧栏 "..." → 二次确认后调用): 连带其下所有会话与消息。
    ///
    /// **半径与删会话一致**（2026-10-13 boss: "删项目, 要连带项目下的所有会话都要删除, 所以 db, 或者文件, 也要删除"）:
    /// 行恒删 · 附件恒删 · transcript 按 `deleteTranscript`（由二次确认的两个按钮决定）。
    /// 走的是与 `deleteConversation` **同一对** `diskFootprint` / `removeSessionFiles`,
    /// 而不是在这里再抄一遍清理 —— 抄一遍就又有两个半径, 而"两种半径"正是这次要修的缺陷本身。
    ///
    /// ⚠️ 刻意**不逐会话调 `deleteConversation`**: 那个函数每删一个会话就重选一次,
    /// 一个 10 会话的项目会让侧栏选中项跳 10 次。这里逐会话只清内存态与文件,
    /// 选中项在末尾**统一**处理一次（与改动前同一语义）。
    func deleteProject(_ id: UUID, deleteTranscript: Bool = false) {
        guard let g = projects.firstIndex(where: { $0.id == id }) else { return }
        let removed = projects.remove(at: g)
        // ① 先探全部会话 (必须在删行前; 逐会话读一次库, 项目删除是低频动作, N 小)
        let footprints = removed.items.map { ($0.id, diskFootprint(of: $0.id)) }
        // ② 逐出实例 + 删行 (persistence.deleteProject 连带清其下 sessions / events)
        removed.items.forEach { evictTransport($0.id) }   // P4.0.2: 其下会话实例全部逐出
        try? persistence?.deleteProject(id: id)
        // ③ 再删文件
        for (sid, fp) in footprints {
            removeSessionFiles(sid, fp, deleteTranscript: deleteTranscript)
        }
        if selectedProjectId == id { selectedProjectId = nil }
        // 当前会话在被删项目下 → 回欢迎空态
        if let sid = selectedConversationId,
           removed.items.contains(where: { $0.id == sid }) {
            selectedConversationId = nil
            messages = []
        }
        syncWorkspaceContext()
    }

    /// 为已有 project 设置/更换工作目录 (pill "设置目录" 入口)。
    func setProjectPath(_ id: UUID, to path: String) {
        guard let g = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[g].path = path
        try? persistence?.updateProjectPath(id: id, path: path)
        syncWorkspaceContext()
    }

    /// 工作区文件树扁平化（@ 引用候选）。
    func flattenedFiles() -> [(id: UUID, name: String, path: String)] {
        var out: [(UUID, String, String)] = []
        func walk(_ nodes: [FileNode], prefix: String) {
            for node in nodes {
                let path = prefix.isEmpty ? node.name : "\(prefix)/\(node.name)"
                if node.isFolder {
                    walk(node.children, prefix: path)
                } else {
                    out.append((node.id, node.name, path))
                }
            }
        }
        walk(fileTree, prefix: "")
        return out.map { (id: $0.0, name: $0.1, path: $0.2) }
    }

    // MARK: - P4.0.2 Transport 池 (每会话一个实例; 实例内部仍 per-turn 进程)

    /// 在途回合的实时投影镜像 (sid -> 消息块): 后台会话的事件先进镜像,
    /// 用户切回时 replay(库) + 镜像合并上屏; 回合结束即弃 (库为准)。
    private var liveTurns: [UUID: [ChatMessage]] = [:]
    /// 冒烟注入实例的当前回合归属 (注入单实例共用, 无法按实例路由 → send 时定格)。
    private var injectedTurnSid: UUID?

    /// 取会话实例 (get-or-create): 新实例补发全套 spawn 期配置快照
    /// (审批策略/白名单/扩展/注入块/模型期望)。
    func transportFor(_ sid: UUID) -> any AgentTransport {   // P9.1c: internal — ModelStore.selectModel 回调
        if let injectedTransport { return injectedTransport }   // 冒烟: 全会话共用单实例 (串行基线)
        if let t = transports[sid] { return t }
        let t = Self.makeTransport()
        t.delegate = self
        t.updateApprovalPolicy(askApproval: askApproval)
        t.updateBashWhitelist(bashWhitelist)
        t.updateExtensions(currentExtensionPaths)
        t.updateKnowledgeContext(knowledge.currentKnowledgeBlock)
        t.updateMode(agentMode)   // P7-M4: 档位快照 (新实例补发)
        t.updatePIConfig(model.currentPIConfig)   // P7-M3: 物化产物快照 (缺失 = 会话 spawn 读 ~/.pi/agent → 全量目录泄漏)
        t.updateWebSearchKey(bochaKey)            // P10.1b: 搜索 key 快照 (env 只在 spawn 期定格)
        // 2026-12-03: 第二把搜索 key 同样在**建实例时**推一次 —— 两个引擎各一份配置投影。
        t.updateDeepSeekWebKey(deepSeekWebKey)
        if !currentProvider.isEmpty {
            t.setModel(provider: currentProvider, modelId: currentModelId)
            t.setThinkingLevel(thinkingLevel.rawValue)
        }
        transports[sid] = t
        return t
    }

    /// 逐出池实例 (会话删除): 终止在途 pi + 清理该会话全部回合状态。
    private func evictTransport(_ sid: UUID) {
        transports[sid]?.shutdown()
        transports[sid] = nil
        runningTurns.remove(sid)
        liveTurns[sid] = nil
        turnStartAt[sid] = nil
        approvalBlocked.remove(sid)   // P8-T26: 会话删除即清
        pendingSteers[sid] = nil      // 2026-12-09: 排队中的补充随会话一起走
        steerWatchdogs[sid]?.cancel()
        steerWatchdogs[sid] = nil
        steerClearIntent[sid] = nil
    }

    /// P9.1c: 物化产物全池下发 (ModelStore.refreshPIConfig 回调)。
    func pushPIConfig(_ output: ModelMaterializer.Output?) {
        injectedTransport?.updatePIConfig(output)
        capabilityProbe?.updatePIConfig(output)
        transports.values.forEach { $0.updatePIConfig(output) }
    }

    /// P9.1c: 注入块全池下发 (KnowledgeStore.applyKnowledgeChange 回调)。
    func pushKnowledgeContext(_ block: String?) {
        transports.values.forEach { $0.updateKnowledgeContext(block) }
    }

    #if DEBUG
    private static func makeTransport() -> any AgentTransport {
        PiRpcTransport.available() ? PiRpcTransport() : MockTransport()
    }
    #else
    private static func makeTransport() -> any AgentTransport { PiRpcTransport() }
    #endif

    func selectConversation(_ id: UUID?) {
        let previous = selectedConversationId
        selectedConversationId = id
        showKnowledgePanel = false   // 点选会话 → 回会话视图
        showScheduledPanel = false
        showTeamPanel = false
        showExtensionsPanel = false
        // P4.0.2: 切走在途回合会话 → 未落库的流式块/非终态工具卡搬进镜像, 后续事件续投镜像
        if let previous, runningTurns.contains(previous) {
            let inflight = messages.filter { msg in
                if msg.isStreaming { return true }
                if case .tool(let t) = msg.content {
                    switch t.phase {
                    case .done, .error: return false
                    default: return true   // queued/running/awaitingApproval 均未落库
                    }
                }
                return false
            }
            if !inflight.isEmpty {
                var live = liveTurns[previous] ?? []
                for m in inflight where !live.contains(where: { $0.id == m.id }) {
                    live.append(m)
                }
                liveTurns[previous] = live
            }
        }
        guard let id else {
            activeSideChat = nil   // P6.3.1: 空选中清提示条
            return
        }
        loadMessagesForSwitch(id)
        markLastSession()
        refreshTurnTokensToday(sid: id)   // 2026-11-26: 状态栏那格跟着会话走
        syncWorkspaceContext()   // 选中会话变化 → 工作区上下文跟随 (P3.4)
        // P6.1.2: 过程态跟随选中会话 (在途 = streaming 粗粒度; 精细相位仅前台会话事件归并)
        // 2026-12-09: 切回一个**正在压缩**的会话时，胶囊要原样恢复。
        //
        // `runtimePhase` 是单值、只服务当前选中会话，切会话就被重置；而压缩态是按会话记的
        // （`compactingSessions`，含 reason）。漏了这句的症状：A 在压 → 切到 B → 切回 A
        // ⇒ 输入框锁着（那条判据看的是 `compactingSessions`）、底栏却一片安静，
        // 用户会以为"输入框坏了"。
        runtimePhase = compactingSessions[id].map { .compacting(reason: $0) }
            ?? (runningTurns.contains(id) ? .streaming : .idle)
        refreshSideChatBanner(for: id)
        // P10.3v2: 会话配置跟随选中 — 存过 = 应用自己的; 没存过 = 应用 App 默认
        // (不跟随可变全局, 不写行; 被动浏览零写入)
        // ⚠️ 2026-11-20: **任务拥有的会话排在最前** —— 那是日志会话，执行配置归任务。
        // 排不到前面就会去读会话行，而那一行不是真源：老库里可能留着被写穿的假值，
        // 现场读它 = 显示一个从不生效的模型（同一场会话两轮模型不一致就是这么暴露的）。
        if scheduler.owningTask(for: id) != nil {
            // config == nil（只剩 dream 与"老库、还没重新保存过"这两种）⇒ 不动全局，也不读残留行
            if let owned = scheduler.owningConfig(for: id) { applySessionConfig(owned) }
        } else if let cfg = persistence?.loadSessionConfig(id: id) {
            applySessionConfig(cfg)
        } else if let def = appDefaultConfig {
            applySessionConfig(def)
        }
    }

    // MARK: - Side chat (P6.3.1 侧问会话)

    /// 提示条数据刷新 (选中会话变化时调用; 普通会话/空选中清 nil)。
    private func refreshSideChatBanner(for id: UUID?) {
        guard let id, let info = persistence?.sideChatInfo(id: id) else {
            activeSideChat = nil
            return
        }
        let parentTitle = allConversations.first { $0.id == info.sideOf }?.displayTitle ?? L("已删除的会话")
        activeSideChat = SideChatInfo(parent: info.sideOf, parentTitle: parentTitle,
                                      turns: info.turns, at: info.at)
    }

    /// 侧问入口可用性 (按会话): 非侧问自身 (不嵌套 fork) 且有持久 transcript。
    func canStartSideChat(for sid: UUID) -> Bool {
        guard let item = allConversations.first(where: { $0.id == sid }),
              item.sideOf == nil else { return false }
        return hasSessionFile(for: sid)
    }

    /// 侧问入口可用性 (当前选中会话; 顶栏按钮置灰判定)。
    var canStartSideChat: Bool {
        selectedConversationId.map { canStartSideChat(for: $0) } ?? false
    }

    /// 会话是否有 pi 持久 transcript (显式绑定优先, 否则查派生路径文件)。
    func hasSessionFile(for sid: UUID) -> Bool {
        if let f = persistence?.loadSessionFile(id: sid), !f.isEmpty { return true }
        return FileManager.default.fileExists(atPath: PiRpcTransport.sessionFilePath(for: sid))
    }

    /// 侧问选点的候选（P6.3.3）—— **点了菜单才查**，侧栏悬停/展开不碰它。
    ///
    /// 走 `replayMessages` 而不是库里的聚合: 这一屏要的是**每一轮的首句**（人靠它认哪一轮），
    /// 而首句只存在于消息内容里。代价可接受: 一次点击读一场会话, 与"每次悬停都读"是两件事
    /// （P15.9 的 `由此 Dream` 当初就是栽在后者上）。
    func sideChatTurns(for sid: UUID) -> [SideChatTurn] {
        SideChatTurns.build(from: replayMessages(for: sid))
    }

    /// 派生绑定动作 (beginTurn 下发 + 冒烟断言): 侧问首回合 fork → 后续回合显式文件 → 普通派生。
    enum SideChatBinding: Equatable {
        case fork(sourceFile: String)
        case explicitFile(path: String)
        case derived
    }

    /// 会话绑定决策 (纯逻辑, 冒烟直测): session_file 已回读 = fork 已完成, 后续走显式文件。
    func sideChatBinding(for sid: UUID) -> SideChatBinding {
        guard let info = persistence?.sideChatInfo(id: sid) else { return .derived }
        if let f = persistence?.loadSessionFile(id: sid), !f.isEmpty {
            return .explicitFile(path: f)
        }
        return .fork(sourceFile: info.sourceFile)
    }

    /// 发起侧问: 快照 fork 源会话 (turns = nil 整文件最新态; 指定 = 截断到该轮)。
    /// 新会话进入侧栏 (与源同容器), 首回合 send 时才真正 spawn --fork (per-turn 惯例)。
    func startSideChat(from sourceId: UUID, upTo turns: Int? = nil) {
        guard let item = allConversations.first(where: { $0.id == sourceId }),
              item.sideOf == nil else {
            setTurnLimitNotice(L("无法侧问：源会话无效或已是侧问会话"))
            return
        }
        guard !runningTurns.contains(sourceId) else {
            setTurnLimitNotice(L("源会话回合进行中，结束后再发起侧问"))
            return
        }
        guard let sourceFile = sideChatSourceFile(for: sourceId) else {
            setTurnLimitNotice(L("无法侧问：该会话没有持久记忆文件 (如临时任务会话)"))
            return
        }
        // 截断快照 (轮级入口); 整文件入口直接用源文件, 零拷贝
        var tempSnapshot: String?
        let forkSource: String
        if let turns {
            guard let snap = Self.prepareForkSnapshot(sourcePath: sourceFile, turns: turns) else {
                setTurnLimitNotice(L("侧问快照创建失败：无法读取源会话记忆文件"))
                return
            }
            tempSnapshot = snap
            forkSource = snap
        } else {
            forkSource = sourceFile
        }
        // fork 时源会话的轮数 (提示条 "含 N 轮源会话上下文")
        let sourceTurns = turns ?? replayMessages(for: sourceId).filter { $0.role == .user }.count
        // 新会话进源会话所在容器 (project 组 or Chats 平铺区)
        let side = ConversationItem(title: String(format: L("侧问 · %@"), item.title), sideOf: sourceId)
        var inProject: UUID?
        if let g = projects.firstIndex(where: { $0.items.contains(where: { $0.id == sourceId }) }) {
            projects[g].items.insert(side, at: 0)
            inProject = projects[g].id
        } else {
            chats.insert(side, at: 0)
        }
        try? persistence?.insertChatSession(side, projectId: inProject)
        try? persistence?.markSideChat(id: side.id, sideOf: sourceId,
                                       sourceFile: forkSource, turns: sourceTurns, at: .now)
        if let tempSnapshot { pendingForkTemp[side.id] = tempSnapshot }
        selectConversation(side.id)
    }

    /// 侧问源文件: 显式绑定 (历史侧问做源的场景禁了, 这里兜底) → 派生路径存在性校验。
    private func sideChatSourceFile(for sid: UUID) -> String? {
        if let f = persistence?.loadSessionFile(id: sid), !f.isEmpty { return f }
        let derived = PiRpcTransport.sessionFilePath(for: sid)
        return FileManager.default.fileExists(atPath: derived) ? derived : nil
    }

    // MARK: - 定向 dream (P15.9 `由此 Dream`)

    /// 菜单项可用性 —— **规则在 `SchedulerService.canTargetDream`**, 这里只喂当前状态。
    /// 侧栏也走同一个静态函数（那边喂的是 `SidebarModel` 的投影）, 于是两处不会漂。
    func canTargetDream(for sid: UUID) -> Bool {
        SchedulerService.canTargetDream(sid: sid, running: runningTurns,
                                        tasks: scheduler.scheduledTasks)
    }

    /// 二次确认弹窗的数据。**点了才查**（一条聚合, 不解码事件流）；
    /// 侧栏悬停/展开不碰它 —— 那是 boss 2026-10-21 明确否掉的做法。
    func dreamPreview(from sid: UUID) -> DreamPreview? {
        guard let item = allConversations.first(where: { $0.id == sid }),
              let stats = persistence?.dreamMaterialStats(id: sid) else { return nil }
        let label = SchedulerService.sessionRootLabels(store: self)[sid]
            ?? KnowledgeBase.noteGlobalLabel
        return DreamPreview(id: sid, title: item.displayTitle,
                            materialChars: stats.chars, turns: stats.turns, lines: stats.lines,
                            rootLabel: label, budget: Tune.dreamTargetedMaxChars)
    }

    /// 真正 fire 一次定向 dream。四种结果的**每一种都有话说** —— 静默返回是这里最坏的反馈。
    func startTargetedDream(from sid: UUID) {
        guard let item = allConversations.first(where: { $0.id == sid }) else { return }
        let stats = persistence?.dreamMaterialStats(id: sid) ?? (chars: 0, turns: 0, lines: 0)
        switch scheduler.runTargetedDream(item, stats: stats) {
        case .started:
            setExtensionNotice(String(format: L("已开始 dream：%@"), item.displayTitle), isError: false)
        case .busy:
            setExtensionNotice(L("上一场 dream 还在跑，等它结束再试"), isError: true)
        case .empty:
            setExtensionNotice(L("这一场没有可提炼的正文（只有工具输出）"), isError: true)
        case .noTask:
            setExtensionNotice(L("找不到 dream 任务，去定时页看看"), isError: true)
        }
    }

    /// 定向 dream 收口 —— 由 `SchedulerService.finishDreamFireIfNeeded` 调。
    /// 文案在**这里**成型: `SchedulerService` 在 L10n 的 `EXCLUDE_FILES` 里（恒中文只适用于
    /// 落库的日志时间线），而横幅是界面文案, 必须过词表。
    func notifyTargetedDreamFinished(targetId: UUID, kept: Int) {
        let title = allConversations.first { $0.id == targetId }?.displayTitle ?? L("已删除的会话")
        // 一个字符串只放一个占位符（本仓 L10n 硬规矩）: 拆两段再拼, 语序不由译文决定。
        let head = String(format: L("dream 完成：%lld 条提案待审"), kept)
        setExtensionNotice(head + " · " + title, isError: false)
    }

    /// 从源 session 文件截取前 N 轮快照, 写入临时文件供 --fork。
    /// N = nil 直接返回源路径 (零拷贝); 失败 (源不可读) 返回 nil。
    static func prepareForkSnapshot(sourcePath: String, turns: Int) -> String? {
        guard let lines = try? String(contentsOfFile: sourcePath, encoding: .utf8)
            .components(separatedBy: .newlines) else { return nil }
        // 过滤末尾空行 (components 按分隔符拆分会产生尾空串)
        let content = lines.filter { !$0.isEmpty }
        let prefix = snapshotLinePrefix(content, turns: turns)
        let out = content.prefix(prefix).joined(separator: "\n") + "\n"
        let dir = PiRpcTransport.sessionDirectory
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = dir + "/side-snapshot-" + UUID().uuidString + ".jsonl"
        guard FileManager.default.createFile(atPath: path, contents: out.data(using: .utf8)) else {
            return nil
        }
        return path
    }

    /// 截断点计算 (纯函数, 冒烟直测): 保留到第 turns 轮结束 = 丢弃第 turns+1 条 user 消息起的所有行。
    /// user 消息判定: type=message 且 message.role=user (pi JSONL 语义)。
    /// 注意: 线性前缀截断, 分支树的旁支条目随前缀丢弃 (parentIds 仍自洽)。
    static func snapshotLinePrefix(_ lines: [String], turns: Int) -> Int {
        var userSeen = 0
        for (i, line) in lines.enumerated() {
            if Self.isUserEntry(line) {
                if userSeen == turns { return i }   // 第 turns+1 条 user 起 = 下一轮, 从这里截断
                userSeen += 1
            }
        }
        return lines.count   // turns ≥ 源轮数: 整文件
    }

    private static func isUserEntry(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["type"] as? String == "message",
              let msg = obj["message"] as? [String: Any] else { return false }
        return msg["role"] as? String == "user"
    }

    /// fork 回读收尾 (成功/失败共用): 临时快照清理。
    private func cleanupForkTemp(sid: UUID) {
        if let tmp = pendingForkTemp.removeValue(forKey: sid) {
            try? FileManager.default.removeItem(atPath: tmp)
        }
    }

    // MARK: - 侧问快照的孤儿回收

    /// 纯函数: 从"目录里现有的文件名"里挑出**没人认领**的侧问快照。
    ///
    /// 判据两条: ① 名字是快照 (`side-snapshot-` 前缀) ② 没有任何持有者指向它。
    ///
    /// ⚠️ 只比**文件名**不比整条路径: `session_file` 那一侧是 pi 回读出来的, 可能已被
    ///   规范化 (实测 macOS 上 `/var` ↔ `/private/var` 这类符号链接解析)—— 比整条路径会把
    ///   **还在用**的快照判成孤儿然后删掉, 而删除是不可逆的（侧问的上文直接断层）。
    ///   快照名里带 UUID, 跨目录重名实际上不存在 ⇒ 退一档比文件名是安全的。
    static func orphanSideSnapshots(files: [String], referenced: [String]) -> [String] {
        let owned = Set(referenced.map { ($0 as NSString).lastPathComponent })
        return files.filter {
            let name = ($0 as NSString).lastPathComponent
            return name.hasPrefix("side-snapshot-") && !owned.contains(name)
        }
    }

    /// 回收没有主人的快照 —— `prepareForkSnapshot` 造出来的那批。
    ///
    /// **泄漏是怎么发生的**: 快照原来的唯一删除点是 `didReadSessionFile` 的 `defer`, 而"待删
    /// 清单" (`pendingForkTemp`) **只活在内存**。真正把它留成孤儿的是**删会话那条路**:
    /// `diskFootprint` 只认 `session_file`, 而没走完首回合的侧问那儿是 NULL ⇒
    /// `deleteConversation` 删完行、文件原样躺着, 再没人知道它存在（实测 241 个 transcript
    /// 里 238 个是这种东西, 而库里 `session_file` / `fork_source_file` 各 0 条）。
    /// 那条路已经在 `removeSessionFiles` 里补上了（删除时立刻带走）; 这个开机扫描是**兜底**:
    /// 历史遗留、以及任何绕过删除路径的情形（库被恢复 / 删行与 unlink 之间崩了）。
    ///
    /// **为什么判据是"有没有主"而不是"几天没动"**: 这两件事互不等价, 而只有前者是对的。
    /// - 清早了 = 一个**还在侧栏里**的侧问被抽掉上下文（比不回收更坏, 且零信号）;
    /// - 清晚了 = 磁盘多躺几个文件（可回收, 不致命）;
    /// - mtime 根本不回答这个问题: 一个还活着的侧问完全可以躺在后台几小时不动。
    ///
    /// ⚠️ **"有主"必须两列都算**: 侧问在首回合落定之前 `session_file` 是 NULL, 唯一的指向是
    ///   `fork_source_file`。只看 `session_file` ⇒ "开了侧问、没发消息"的那个快照在下次开机
    ///   被删掉 —— 而那场侧问还在侧栏里, 首回合 `--fork` 一个不存在的文件。
    ///
    /// **为什么开机是安全时点**: `pendingForkTemp` 是内存态, 重启即失联 ⇒ 此刻任何还躺着的
    /// `side-snapshot-*` 都不可能有会话在等它回读。调用期间仍然把内存里那一批算作"有主",
    /// 所以这个函数在运行中被调用也不会误删正在等回读的快照。
    @discardableResult
    func pruneOrphanSideSnapshots() -> Int {
        guard let persistence else { return 0 }
        let dir = PiRpcTransport.sessionDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        // 有主 = 落库的两列 (`session_file` ∪ `fork_source_file`) ∪ 内存里正等着回读的那批。
        let referenced = persistence.allSessionFileRefs() + Array(pendingForkTemp.values)
        let orphans = Self.orphanSideSnapshots(files: names, referenced: referenced)
        for name in orphans {
            try? FileManager.default.removeItem(atPath: dir + "/" + name)
        }
        if !orphans.isEmpty {
            Log.send("snapshot-prune", ["removed": "\(orphans.count)"])
        }
        return orphans.count
    }

    // MARK: - Send (只做入参整理, 生成逻辑在 transport)

    func sendDraft(ephemeral: Bool = false) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // 诊断日志 (2026-11-05): 回车链的第一行。只有这一行能回答"我那一下回车到底进没进来"
        // —— 早退的五条分支在后面各留一行 `blocked`, 缺哪一条都能一眼看出来。
        Log.send("enter", ["chars": "\(trimmed.count)", "imgs": "\(pendingImages.count)",
                           "eph": ephemeral ? "1" : "0",
                           "sid": String((selectedConversationId?.uuidString ?? "none").prefix(8))])
        guard !trimmed.isEmpty || !pendingImages.isEmpty else {
            Log.send("blocked", "reason", "empty")
            return
        }
        // 引擎缺失: 不发请求, 本地给一条说明 (engineMissing 横幅常驻在聊天顶部)
        if engineMissing {
            Log.send("blocked", "reason", "engine-missing")
            messages.append(ChatMessage(role: .assistant,
                                        content: .text(L("⚠️ 未找到 pi CLI, 无法发送。请确认已安装 pi 并重启 MangoX (或检查 pi 安装路径)。"))))
            return
        }
        ensureConversationForSend() // 无选中会话时隐式建会话, 消息才有归属
        guard let sid = selectedConversationId else {
            Log.send("blocked", "reason", "no-session")
            return
        }
        // 2026-12-09: **压缩中禁发**（与上面那条是两件事，不能合并）。
        // 压缩不在 `runningTurns` 里 —— 它不是"回合"，它是引擎在重建 context。
        // 漏了这条，用户能在一个正在被改写上下文的会话里发消息，而"发出去的 prompt
        // 落在半重建的 context 上会怎样"没人验过（实测表里没有这一格）。
        // 视图侧也会把发送按钮禁掉，但**按钮灰了 ≠ 发不出去**（回车、外部驱动、定时任务
        // 都绕得过按钮）⇒ 判据必须在这里。
        if compactingSessions[sid] != nil {
            Log.send("blocked", "reason", "compacting")
            setExtensionNotice(L("正在压缩上下文，等它完成再发 —— 草稿给你留着"), isError: false)
            return
        }
        // P7-M6b 门控: 附件随时可挂, 发送时才拦 (模型不支持图片 → 提示换模型, 附件不白挂)
        //
        // ⚠️ 2026-12-09: 这一段**必须排在"回合在跑"那道分支之前** —— 中途补充也可以带图
        //    （pi 的 `steer` 收同一个 images 数组，实测）。排在后面的话，补图会被静默丢掉。
        var attachments: [Attachment] = []
        var outgoing: [OutgoingImage] = []
        if !pendingImages.isEmpty {
            guard currentModelSupportsImages else {
                setTurnLimitNotice(L("当前模型不支持图片输入, 请在设置中改用多模态模型后再发"))
                Log.send("blocked", "reason", "text-only-model")
                return
            }
            for p in pendingImages {
                guard let saved = try? ImagePipeline.saveOriginal(p.data, fileExtension: p.fileExtension,
                                                                  sessionID: sid) else { continue }
                attachments.append(Attachment(path: saved.path, pixelWidth: p.pixelWidth,
                                              pixelHeight: p.pixelHeight, mimeType: p.mimeType,
                                              byteSize: saved.byteSize))
                // 发送字节: png/gif/webp 未超限透传 (保动图), 其余压 JPEG 副本
                if let payload = ImagePipeline.outgoingPayload(data: p.data, ext: p.fileExtension,
                                                               pixelWidth: p.pixelWidth,
                                                               pixelHeight: p.pixelHeight) {
                    outgoing.append(OutgoingImage(data: payload.data, mimeType: payload.mimeType))
                }
            }
        }
        // 2026-12-09: 回合在跑 ⇒ **插一句**（pi `steer`），不再像以前那样直接丢掉。
        // 语义: 这句排在"当前 assistant 这轮工具跑完"之后、下一次 LLM 调用之前。
        // ⚠️ 它不是回合: 不进 `runningTurns`、不占并发名额、不改会话标题。
        if runningTurns.contains(sid) {
            Log.send("steer", ["chars": "\(trimmed.count)", "imgs": "\(outgoing.count)",
                               "sid": String(sid.uuidString.prefix(8))])
            queueSteer(sid: sid, text: trimmed, attachments: attachments, images: outgoing)
            draft = ""
            pendingImages = []
            return
        }
        // P18: 发送前再算一次 —— 用户可能刚在设置里勾了「可操作」, 而会话的工具面是老早钉的。
        refreshToolFaceDrift()
        // P4.0.4: 并发上限 —— 拒绝 + 横幅提示 (v1 不排队)
        if atTurnLimit {
            draft = trimmed
            setTurnLimitNotice(String(format: L("并发已达上限 (%lld), 请等待任务结束或在设置中调高"), maxConcurrentTurns))
            Log.send("blocked", ["reason": "turn-limit", "max": "\(maxConcurrentTurns)"])
            return
        }
        let msg = ChatMessage(role: .user, content: .text(trimmed),
                              attachments: attachments.isEmpty ? nil : attachments)
        messages.append(msg)
        // 这一行 + 随后的 `beginTurn` 是白屏引信的前半段: 内容在同一拍里多出一条用户消息,
        // 高度变了、`messagesRevision` 变了, 于是视图立刻滚一次 —— 而此刻 `isStreaming` 还是 false。
        Log.send("append", ["msgs": "\(messages.count)", "rev": "\(messagesRevision)",
                            "sid": String(sid.uuidString.prefix(8))])
        DiagnosticLog.shared.body(.send, "text", trimmed)
        draft = ""
        pendingImages = []
        persistMessage(msg, sid: sid)
        autoTitleIfNeeded(sid: sid, text: trimmed)   // P6.4: 默认标题会话按首条消息自动命名
        // `ephemeral` 由调用方给（Cron fire 仍 true；2026-11-18 起助理 fire 是 false —— 见
        // `SchedulerService.beginTurn` 那段注释：定时轮与对话轮走同一场会话）。
        beginTurn(sid: sid, prompt: trimmed.isEmpty ? L("请看图") : trimmed, ephemeral: ephemeral,
                  cwd: activeProjectPath, unattended: false, images: outgoing)
    }

    // MARK: - P19.2 S15 外部通道入口

    /// 从**外部通道**（飞书）把一个回合投进**指定会话**并开跑。
    ///
    /// 与 `sendDraft` 的差别只有"投给谁"：这里不吃 `selectedConversationId`（人在飞书那头，
    /// 屏幕上选中的可能是别的会话），也不碰草稿。三条守门与 UI 那条路**同款**
    /// （引擎缺失 / 该会话在途 / 并发上限）—— 它们是"这一轮能不能开始"的同一组条件，
    /// 抄一遍就会在两处各漂一点。
    ///
    /// ⚠️ **只有当前选中的会话才写 `messages`**。后台会话的正文靠 `liveTurns` 镜像，
    /// 切回来时随迁移并入 —— 直接往 `messages` 里塞会让那句话说进另一个会话里。
    /// 这条路与巡检轮"只落库、不动 UI"（`appendTimeline`）是同一条纪律的另一半：
    /// 后台会话的用户消息**必须落库**（不然重放看不到这个人说过什么）。
    @discardableResult
    func sendExternal(sid: UUID, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !engineMissing else {
            remote.reportDeliveryFailure(sid: sid, L("引擎没起来（找不到 pi CLI），这句没跑。"))
            return false
        }
        // ⚠️ 这个 `false` 必须传出去: 调用方（飞书通道）在投递前刚把 `sid -> chat_id` 记下来，
        // 这里若悄悄不退，那条记录会挂在别人的回合上 —— 等那个回合落定，它会把**别人**的回复
        // 发到飞书去。竞态窗口很小（检查与开跑之间），但它是"说错话"而不是"不说话"。
        guard !runningTurns.contains(sid) else { return false }
        guard !atTurnLimit else {
            remote.reportDeliveryFailure(
                sid: sid,
                String(format: L("同时在跑的回合已达上限（%lld），这句没跑。"), maxConcurrentTurns))
            return false
        }
        let msg = ChatMessage(role: .user, content: .text(trimmed))
        persistMessage(msg, sid: sid)
        if selectedConversationId == sid { messages.append(msg) }
        // cwd 取这场会话所属项目的路径（助理通常是项目型；无项目 = 平铺会话，用 home 之外的
        // 默认值交给 `beginTurn` 里的 `cwd` 参数 —— 与 fire 那条路一致）。
        let cwd = projects.first { $0.items.contains { $0.id == sid } }?.path
        beginTurn(sid: sid, prompt: trimmed, ephemeral: false, cwd: cwd, unattended: false)
        return true
    }

    /// 这场会话**最后一条 assistant 文本**。`nil` 空串 = 这一轮什么也没说。
    ///
    /// ⚠️ 判据两处易错，抄在这里一次说清: 只看 `role == .assistant`（工具卡不是文本）、
    /// 只取**最后一条**（前面可能是上一轮的）。`SchedulerService` 的巡检收口也用它。
    func lastAssistantText(sid: UUID) -> String {
        replayMessages(for: sid).compactMap { msg -> String? in
            guard msg.role == .assistant, case .text(let s) = msg.content, !s.isEmpty else { return nil }
            return s
        }.last ?? ""
    }

    // MARK: - P7-M6b 图片附件暂存 (三入口: 附件按钮/⌘V/拖拽)

    func addPendingImage(_ data: Data, suggestedExtension ext: String) {
        guard ImagePipeline.isImageExtension(ext) || ext.isEmpty else { return }
        guard pendingImages.count < ImagePipeline.maxPerMessage else {
            setTurnLimitNotice(String(format: L("单条消息最多 %lld 张图片, 超出请拆条发送"), ImagePipeline.maxPerMessage))
            return
        }
        guard let size = ImagePipeline.pixelSize(of: data) else {
            setTurnLimitNotice(L("无法识别的图片数据"))
            return
        }
        pendingImages.append(PendingImage(id: UUID(), data: data,
                                          fileExtension: ext.isEmpty ? "png" : ext.lowercased(),
                                          pixelWidth: size.width, pixelHeight: size.height))
    }

    func addPendingImage(at url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            setTurnLimitNotice(L("无法读取图片文件"))
            return
        }
        addPendingImage(data, suggestedExtension: url.pathExtension)
    }

    func removePendingImage(_ id: UUID) {
        pendingImages.removeAll { $0.id == id }
    }

    /// 首条消息自动命名: 仍是默认标题 → 取首行前 10 字符 (一次性, 之后用户可随意重命名)。
    func autoTitleIfNeeded(sid: UUID, text: String) {   // P9.1d: internal — CaptureService 回调
        guard let item = allConversations.first(where: { $0.id == sid }),
              item.title == Self.defaultConversationTitle else { return }
        let firstLine = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").first.map(String.init) ?? ""
        guard !firstLine.isEmpty else { return }
        renameConversation(sid, to: String(firstLine.prefix(10)))
    }

    /// 这一轮该不该挂「发附件」（`feishu_attach`）。**P20 根不变量的落点**:
    /// 外发的唯一出口属于 main —— 让 worker 能发飞书, 等于派出去的那条活可以越过 main
    /// 直接对人说话, 而人群里认的只有 main 这一个身份。
    ///
    /// 为什么单独成一个函数（而不是内联那个三元）: 这一条是**结构性**的删除, 不是配置项,
    /// 所以它必须有一格门禁直接指着它。内联时"worker 那一支被删掉"在冒烟里**观测不到** ——
    /// 非飞书轮本来就拿到 nil, 两边一样的绿。
    static func attachSpoolAllowed(role: TaskRole?) -> Bool { role != .worker }

    /// P4.0.2: 回合启动公共路径 (用户会话与定时 fire 共用)。
    /// spawn 期配置在 send 前逐实例下发 (会话绑定/cwd/审批策略)。
    /// modeOverride (P8-T27): 捕获轮强制 Minimal —— 只覆盖该会话实例,
    /// 全局 agentMode 不动 (主窗口其余会话档位不受污染)。
    func beginTurn(sid: UUID, prompt: String, ephemeral: Bool,   // P9.1b: internal — SchedulerService fire 回调
                   cwd: String?, unattended: Bool, images: [OutgoingImage] = [],
                   modeOverride: AgentMode? = nil,
                   approvalOverride: ApprovalMode? = nil,   // P10.2a-0: 邮箱哨兵 = .autoJudge
                   modelOverride: (provider: String, modelId: String, thinking: String?)? = nil,
                   dreamSpool: String? = nil,   // P15.3: 仅 dream fire 非 nil
                   extraSystemPrompt: String? = nil,   // P19: 巡检轮的观察 / 契约 / 交接文件
                   executionGuard: ExecutionGuard? = nil,   // P19 S6: 仅执行轮非 nil
                   followUpOwner: ScheduledTask? = nil) {   // 2026-11-23: 巡检轮显式带任务过来
        let t = transportFor(sid)
        Log.send("turn-begin", ["sid": String(sid.uuidString.prefix(8)),
                                "eph": ephemeral ? "1" : "0",
                                "cwd": (cwd as NSString?)?.lastPathComponent ?? "none",
                                "unattended": unattended ? "1" : "0"])
        if ephemeral {
            t.updateSessionBinding(nil)   // nil = --no-session (fire 轮次, P3.9 拍板)
        } else {
            t.updateSessionBinding(sid)
            // P6.3.1: 侧问绑定 (决策见 sideChatBinding; 普通会话 = derived, 无额外下发)
            switch sideChatBinding(for: sid) {
            case .fork(let src):          t.startForkSession(sourceFile: src)
            case .explicitFile(let path): t.updateSessionFilePath(path)
            case .derived:                break
            }
        }
        t.updateWorkingDirectory(cwd)
        // P15.3: dream spool 是**实例级 per-turn** 的 —— 与 `modeOverride` 同一层,
        // **不是**档位也不是全局。⚠️ 这是**无条件赋值**（不是 `if let`）: 普通回合要把它清回 nil,
        // 否则任务日志会话里手动说一句话之后, 那份 transport 会一直挂着 dream 扩展与 env。
        t.updateDreamSpool(dreamSpool)
        // S15c: 飞书轮才挂「发附件」工具 —— 判据在 `RemoteChannelService`（那个 sid 在不在
        // `remoteTurns` / `execReplies` 里, 那两张表只有飞书真的来了话才写入）。
        // ⚠️ 同样是**无条件赋值**: 飞书轮之后同一个 transport 还会跑人的手动回合,
        //    不清的话那一轮也能调 `feishu_attach` —— 而它写的 spool 没有任何轮次会去读,
        //    表现是"助理说发了、人什么都没收到"。
        // P20: 这一轮**归谁**（main / worker / 不归任务）—— 提前算一次，下面三条 per-turn
        // 工具面都按它分叉。判据只有一处（`owningTask` 反查），免得三处各算一遍走岔。
        let turnOwner = followUpOwner ?? scheduler.owningTask(for: sid)
        // P20: **worker 那一轮结构上没有「发附件」**。这是"外发唯一出口属于 main"的落点 ——
        // 让 worker 能发飞书, 等于派出去的那条活可以越过 main 直接对人说话, 而人群里认的
        // 只有 main 这一个身份。与下面两条同一个纪律: 在结构上删掉, 不靠提示词劝。
        t.updateAttachSpool(Self.attachSpoolAllowed(role: turnOwner?.role)
                            ? remote.attachSpoolForTurn(sid: sid) : nil)
        // 2026-11-23: follow-up 工具**只给"归某个任务的那一轮"** —— 判据只有一处
        // （`SchedulerService.beginFollowUpTurn`）: fire 轮把任务显式带过来，对话轮 / 执行轮
        // 靠 `logSessionId` 反查。普通会话两边都落空 ⇒ 不给 spool ⇒ 不挂扩展 ⇒
        // "聊着天给自己约个会"这件事在**结构上**做不到（不是靠提示词劝）。
        // ⚠️ 与上面两条同一个纪律: **无条件赋值**。这个工具只要粘在实例上一次，之后每一轮
        //    都能约 —— 而它写的 spool 只有"归任务的那一轮"收口时会读，表现是
        //    "它说约好了，到点没人叫它"。
        t.updateFollowUpSpool(scheduler.beginFollowUpTurn(sid: sid, owner: turnOwner))
        // P20: 派活工具**只给"手上有队伍的那个 main"** —— 判据全在
        // `SchedulerService.beginDelegationTurn`（role == main ∧ 助理 ∧ 非过期待迁移 ∧ 日配额 > 0）。
        // ⚠️ 同一个纪律: **无条件赋值**。粘在实例上一次, 之后人的手动回合也能派活,
        //    而它写的 spool 只有 main 那一轮收口时会读 ⇒ "它说派出去了, 那个活从没开始"。
        // ⚠️ 七条业务判据（名单 / 忙闲 / 配额 / 时间）**一律不在扩展里** —— 名单与
        //    「谁手上有活」是库里的瞬时事实, 塞进子进程 env 会随进程复用**冻结**成旧值。
        //    代价: 模型**下一轮**才知道被拒, 时间线里落那几行「派活没成」。
        t.updateDelegateSpool(scheduler.beginDelegationTurn(sid: sid, owner: turnOwner))
        // P19: 注入段是 per-turn，**无条件赋值**。
        // 巡检轮之后, 同一个 transport 上还会跑人的手动回合; 只用 `if let` 赋值的话,
        // 那次手动回合会**继承巡检注入段**: 表现是"我在会话里问一句, 它却按巡检契约
        // 答 NO_FINDING" —— 与 dream spool 泄漏是同一类事故。
        // P19 对话轮: 在**助理任务的日志会话**里手动说话 ⇒ 带助理上下文。
        // 判据是 `ephemeral == false`（真加载历史 ⇒「那个再查查」才指代得上）加上
        // "这个会话是某助理的 logSessionId"。巡检轮不走这里（它显式传了注入段）。
        //
        // ⚠️ 2026-11-18: 这里原来还有一支 `turnReadOnly = true`（对话轮只读面）。
        //    连同整个只读分析面一起删了 —— 工具面现在只有一条来源 = 档位。
        var turnExtra = extraSystemPrompt
        var isDialogueTurn = false
        if !ephemeral, turnExtra == nil,
           let chat = scheduler.beginDialogueTurn(sid: sid) {
            turnExtra = chat.prompt
            isDialogueTurn = true   // 判定即登记，别在收尾时再猜一遍（见 `TurnOrigin`）
        }
        t.updateExtraSystemPrompt(turnExtra)
        // P19 S6: 执行守卫 —— **同一条纪律，无条件赋值**。不清它的后果比上面两个更隐蔽:
        // 只读面漏了会看得出来（"它怎么不写文件"），而守卫漏了只表现为"某些命令莫名被拒"，
        // 而人根本不会想到"上一轮执行留下的红线还在"。
        t.updateExecutionGuard(executionGuard)
        // 无人值守 fire 关审批 (弹卡 = 任务死锁); 其余跟随全局开关。
        // P10.2a-0: approvalOverride 优先 —— 邮箱哨兵走 .autoJudge (白名单放行 + 危险命令拒且不阻塞),
        // 它是 per-turn 下发, 会被全局 askApproval 开关覆盖, 故每回合 send 前重设。
        if let approvalOverride {
            t.updateApprovalMode(approvalOverride)
        } else {
            // 助理这条线**恒不弹卡**（2026-11-18 boss 定）：巡检轮本来 `unattended` ⇒ false，
            // 对话轮 / 执行轮靠这一句。判据是"这场会话是某个助理的日志会话"，不是配置项 ——
            // 否则人在输入框一开审批流，飞书那边的对话轮就开始追问，而助理根本没有人坐在旁边。
            // 边界改成人那一侧的两级审批：方案级（采纳并执行）+ 重要操作级（写进方案）。
            let assistantSession = scheduler.isAssistantLogSession(sid)
            t.updateApprovalPolicy(askApproval: (unattended || assistantSession) ? false : askApproval)
        }
        // P10.4: 任务级模型期望 (transport 实例级, 全局零污染; spawn 快照在本轮生效)
        //
        // ⚠️ 2026-11-20 boss 定: **日志会话的执行配置由任务单向拥有** —— 巡检轮与对话轮必须同一个。
        //    fire 自己带着 `modelOverride` 过来；人在这场会话里说话**不带** ⇒ 从前它用的是
        //    会话行 / 全局，于是同一场会话里机器跑 A、人问 B（实测: 巡检 `minimax`、对话
        //    `deepseek-v4-pro`）。这里补的就是这条路：没显式给就取任务配置。
        //    优先级只有两级：**显式 override（巡检轮）> 任务配置（对话轮 / 执行轮）**；
        //    都不存在（普通会话）= 一个字都不动，沿用现有期望。
        let ownedCfg = modelOverride == nil ? scheduler.owningConfig(for: sid) : nil
        if let modeOverride {
            t.updateMode(modeOverride)
        } else if let raw = ownedCfg?.agentMode, let mode = AgentMode(rawValue: raw) {
            t.updateMode(mode)
        }
        if let m = modelOverride ?? ownedCfg.map({
            (provider: $0.provider, modelId: $0.modelId, thinking: $0.thinkingLevel)
        }) {
            t.setModel(provider: m.provider, modelId: m.modelId)
            if let thinking = m.thinking { t.setThinkingLevel(thinking) }
        }
        liveTurns[sid] = liveTurns[sid] ?? []   // 镜像容器就位 (视图会话事件直进 messages)
        // ⚠️ 起点必须在 `insert` **之前**落：`runningTurns.didSet` 会就地重算团队页状态，
        // 而「在跑」的起点读的就是这一格 —— 顺序反了那一拍算出来是"没在跑"（= 卡片不动），
        // 而下一次刷新要等到收口，整轮都停在空闲上（2026-11-25 实测）。
        //
        // 同一处记"谁叫起来的"（`TurnOrigin`）：都是 per-turn 的元数据，收尾时成对消费。
        turnOrigins[sid] = .resolve(dream: dreamSpool != nil,
                                    exec: executionGuard != nil,
                                    followUp: followUpOwner != nil,
                                    watch: extraSystemPrompt != nil,
                                    dialogue: isDialogueTurn)
        turnStartAt[sid] = Date()   // P4.1: 回合计时起点
        runningTurns.insert(sid)
        // ⚠️ 这一行是整个白屏链条的**转折点**: 它让 `store.isStreaming` 变 true, 而它跑在
        // `ChatView` 那次 `onChange(messagesRevision)` 的 `main.async` **之前** ⇒ 视图滚第一拍时
        // 读到的已经是"流式中"(先锚指示器、不量尾块)。日志里 `stream=1` 与 `mat=0` 同时出现就是它。
        Log.send("running", ["stream": isStreaming ? "1" : "0", "running": "\(runningTurns.count)"])
        if injectedTransport != nil { injectedTurnSid = sid }   // 注入实例: 记录串行回合归属
        t.send(prompt: prompt, images: images)
    }

    /// 无选中会话时隐式创建 (持久化要求每条消息都有 session 归属)。
    /// 选了 project 则新会话归入该 project (工作区/cwd 绑定的前提)。
    private func ensureConversationForSend() {
        guard selectedConversationId == nil else { return }
        let item = ConversationItem(title: Self.defaultConversationTitle)
        if let pid = selectedProjectId,
           let g = projects.firstIndex(where: { $0.id == pid }) {
            projects[g].items.insert(item, at: 0)
            try? persistence?.insertChatSession(item, projectId: pid)
        } else {
            chats.insert(item, at: 0)
            try? persistence?.insertChatSession(item)
        }
        selectedConversationId = item.id
        markLastSession()
    }

    /// P9-#16: 核心数据路径统一落库入口 — 失败打日志 + 一次性横幅 (原 try? 全静默:
    /// 磁盘满/库损坏时消息"只活到下次重放"而无任何信号)。其余 try? 调用点随 P9.1 拆分收敛。
    func persistOrNotify(_ op: String, _ body: () throws -> Void) {   // P9.1d: internal — CaptureService 落库回调
        do { try body() } catch {
            print("[Persistence] \(op) 失败: \(error)")
            setTurnLimitNotice(String(format: L("⚠️ 本地库写入失败 (%@), 数据可能未保存"), op), isError: true)
        }
    }

    /// 落库: 显式 sid 优先 (回合归属), 缺省回落当前选中会话。
    func persistMessage(_ m: ChatMessage, sid: UUID? = nil) {   // P9.1b: internal — SchedulerService fire 落库
        guard let sid = sid ?? selectedConversationId else { return }
        persistOrNotify(L("消息落库")) { try persistence?.appendMessageEvent(sessionId: sid, m) }
        touchConversation(sid)   // P8.0: 消息落库即刷新侧栏活跃时间
    }

    /// P8.0: 会话活跃 → 侧栏 updatedAt 同步刷新 (日分组/排序/相对时间的数据源)。
    /// 旧实现只在创建/重命名时定格, 日分组把陈旧值暴露成"昨天"误显; db 同刷保重启后仍准。
    private func touchConversation(_ sid: UUID, at date: Date = .now) {
        if let idx = chats.firstIndex(where: { $0.id == sid }) {
            let old = chats[idx]
            chats[idx] = ConversationItem(id: sid, title: old.title, updatedAt: date,
                                          unreadCount: old.unreadCount, sideOf: old.sideOf)
        }
        if let pidx = projects.firstIndex(where: { $0.items.contains { $0.id == sid } }),
           let iidx = projects[pidx].items.firstIndex(where: { $0.id == sid }) {
            let old = projects[pidx].items[iidx]
            projects[pidx].items[iidx] = ConversationItem(id: sid, title: old.title, updatedAt: date,
                                                          unreadCount: old.unreadCount, sideOf: old.sideOf)
        }
        try? persistence?.touchSession(id: sid, updatedAt: date)
    }

    /// 停止选中会话的在途回合 (Composer 停止按钮入口)。
    func stopStreaming() {
        guard let sid = selectedConversationId else { return }
        stopTurn(sid)
    }

    // MARK: - 2026-12-09: 手动压缩上下文

    /// 入口的唯一实现（视图只负责把按钮接上来）。
    ///
    /// ⚠️ **回合在跑时不许压**（boss 2026-12-09 拍的决定）。这不只是"体验问题"：
    ///    pi 的 `session.compact()` 第一句就是 `await this.abort()`（`agent-session.js:2336`）
    ///    ⇒ 按下去会**掐掉正在跑的那一轮**。UI 侧会把入口置灰，这里再守一道，
    ///    因为"按钮灰了"和"发不出去"是两件事（键盘快捷键、外部驱动都绕得过按钮）。
    /// ⚠️ 拒绝时**要说一句**：静默 return 在用户那边长得跟"按钮坏了"一模一样。
    func compactContext(customInstructions: String? = nil) {
        guard let sid = selectedConversationId else {
            setExtensionNotice(L("先打开一个会话再压缩"), isError: false)
            return
        }
        guard !runningTurns.contains(sid) else {
            setExtensionNotice(L("这一轮还在跑，等它结束再压缩 —— 压缩会打断它"), isError: true)
            return
        }
        guard compactingSessions[sid] == nil else {
            setExtensionNotice(L("已经在压缩了，等它完成"), isError: false)
            return
        }
        guard !engineMissing else {
            setExtensionNotice(L("没找到 pi，压缩要连上引擎才能跑"), isError: true)
            return
        }
        // 侧问会话（fork / 显式文件）不给压：它是临时分支产物，压了等于改一个马上要丢的东西；
        // 而且 `startForkSession` 的语义是"下回合 spawn 带 --fork"，压缩走它会串台。
        guard case .derived = sideChatBinding(for: sid) else {
            setExtensionNotice(L("侧问会话不用压缩 —— 它本来就是一次性的"), isError: false)
            return
        }
        // ⚠️ 绑定必须在发命令**之前**下发：压缩不经过 `beginTurn`（那里才有
        //    `updateSessionBinding`），而 per-turn 架构下回合结束就拆了进程 ⇒
        //    这里拿到的很可能是一个**新实例**。不绑就是 --no-session 的临时进程，
        //    压的是一个空会话 ⇒ 只会得到 "Nothing to compact"，白跑一趟还吓人一跳。
        let t = transportFor(sid)
        t.updateSessionBinding(sid)
        t.updateWorkingDirectory(activeProjectPath)
        // 先上状态再去发命令：pi 的 `compaction_start` 要等它真跑起来才发，
        // 而"点了没反应"那一小段（进程冷启动）正是最难受的。状态先到，坏处只是
        // 命令发失败时状态多闪一下 —— 失败路径会立刻 `clearCompacting`。
        markCompacting(sid)
        Log.event("compact", ["sid": String(sid.uuidString.prefix(8)), "msgs": "\(messages.count)"])
        t.compactContext(customInstructions: customInstructions)
    }

    /// 进入压缩态 + 起超时兜底。
    ///
    /// ⚠️ 兜底不是"防御性编程"的摆设，它防的是**永久锁死**：`compaction_end` 若因进程被杀
    ///    而没到，这个会话就再也发不出消息（`sendDraft` 里那道守卫恒 false），而界面上
    ///    只有一个"压缩中"永远转着 —— 用户唯一的出路是重启 App。
    /// - Parameter reason: pi 的原值（`manual` / `threshold` / `overflow`）。主动入口进来的
    ///   那一刻 pi 还没发 `compaction_start`，先按 `manual` 记；等事件到了会以真实值覆盖。
    func markCompacting(_ sid: UUID, reason: String = "manual") {
        // 已在这条路上就只更新原因（主动入口先记 manual，随后 pi 的 compaction_start 可能带
        // threshold/overflow —— 那是"它自己决定的压缩恰好撞上"，文案该跟着真值走）。
        let already = compactingSessions[sid] != nil
        compactingSessions[sid] = reason
        guard !already else { return }
        compactionWatchdogs[sid]?.cancel()
        let seconds = Self.compactionWatchdogSeconds
        compactionWatchdogs[sid] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.compactingSessions[sid] != nil else { return }
            Log.event("compact", ["sid": String(sid.uuidString.prefix(8)), "timeout": "\(Int(seconds))"])
            self.clearCompacting(sid)
            self.setExtensionNotice(L("压缩超时了，可能是引擎那边卡住 —— 可以重试一次"), isError: true)
        }
    }

    /// 退出压缩态（幂等）。
    func clearCompacting(_ sid: UUID) {
        compactionWatchdogs[sid]?.cancel()
        compactionWatchdogs[sid] = nil
        compactingSessions.removeValue(forKey: sid)
    }

    /// 这个会话现在能不能压缩（视图侧判据 —— 与 `compactContext` 里的守卫**同源**）。
    /// nil 为 true 的写法会让"没开会话"和"能压"混在一起，所以显式列条件。
    func canCompact(_ sid: UUID?) -> Bool {
        guard let sid else { return false }
        return !runningTurns.contains(sid) && compactingSessions[sid] == nil
    }

    // MARK: - 2026-12-09: 中途插话（pi steer）

    /// 一条"已经发出去、还没被 pi 投递"的补充。
    ///
    /// `images` 留着是因为降级（回合已经结束、pi 永远不会取它）时要**原样重发**，
    /// 而那一步不能回头去读磁盘上的附件 —— 用户在排队期间可能已经把文件删了。
    struct PendingSteer: Equatable {
        var messageID: UUID
        var text: String
        var images: [OutgoingImage]
        var hasImages: Bool { !images.isEmpty }
    }

    /// 按会话记，**FIFO**。同一会话可以有多条排队（pi 默认 `one-at-a-time` 会一条一条送，
    /// 实测两条都会被执行，只是各占一次 LLM 往返）。
    @Published private(set) var pendingSteers: [UUID: [PendingSteer]] = [:]

    /// `clear_queue` 的用途。pi 只有一个"清空并返回原文"的接口，三种意图共用它。
    private enum SteerClearIntent {
        /// 合并: 把队里旧的那条拿回来，和新的一句拼成一条重发
        case merge(old: PendingSteer, newMessageID: UUID, newText: String)
        /// 撤回: 拿回来确认在，然后从消息流与库里一起删掉
        case retract(PendingSteer)
        /// 竞态降级: 回合已经结束 ⇒ 拿回来当一次**正常发送**（否则 pi 会在下一次任意
        /// prompt 时偷偷把它塞进去，顺序还是倒置的 —— 实测）
        case downgrade(PendingSteer)
    }
    private var steerClearIntent: [UUID: SteerClearIntent] = [:]
    private var steerWatchdogs: [UUID: Task<Void, Never>] = [:]
    /// 竞态检查的等待时长（`#if SMOKE` 可调，理由同 `compactionWatchdogSeconds`）。
    static var steerRaceCheckSeconds: Double {
        #if SMOKE
        if let v = steerRaceCheckOverrideForSmoke { return v }
        #endif
        return 1.5
    }
    #if SMOKE
    static var steerRaceCheckOverrideForSmoke: Double?
    #endif

    /// 回合在跑时按下回车 → 走这里（`sendDraft` 的分支）。
    ///
    /// 三件事按顺序：① 气泡与库**立刻**落（用户要马上看见自己的话）② 判断能不能合并
    /// ③ 发 `steer`。合并走 `clear_queue`（拿回旧文本再拼一条重发），因此是**异步**的 ——
    /// 那一路此时**还没发出去**，等 `didClearSteerQueue` 回来才发。
    func queueSteer(sid: UUID, text: String, attachments: [Attachment], images: [OutgoingImage]) {
        let msg = ChatMessage(role: .user, content: .text(text),
                              attachments: attachments.isEmpty ? nil : attachments,
                              pendingDelivery: true)
        messages.append(msg)
        persistMessage(msg, sid: sid)
        let entry = PendingSteer(messageID: msg.id, text: text, images: images)
        var list = pendingSteers[sid] ?? []
        // 合并的判据（boss 2026-12-09 拍）：同一批 = 旧那条**还没被投递**。
        // ⚠️ 不是时间窗 —— 派生的窗口由"工具跑多久"决定，实测从 0.2s 到几分钟都见过。
        // ⚠️ 带图的不合并：`clear_queue` 只返还文本，图片拿不回来（实测）。
        if list.count == 1, let old = list.first, !old.hasImages, images.isEmpty {
            steerClearIntent[sid] = .merge(old: old, newMessageID: msg.id, newText: text)
            transportFor(sid).clearSteerQueue()
            return
        }
        list.append(entry)
        pendingSteers[sid] = list
        transportFor(sid).steer(text: text, images: images)
        startSteerRaceCheck(sid: sid)
    }

    /// 撤回一条还在排队、**尚未被投递**的补充。
    ///
    /// 判据是事实不是时间：pi 队列里还留着它（`clear_queue` 会把它原样还回来）才撤得掉。
    /// ⚠️ 带附件的**不给撤**：`clear_queue` 不返还图片，撤了等于连图一起丢 —— 那种情况
    ///    按钮在视图层就不显示（显示一个点了没反应的按钮比不显示坏得多）。
    func retractQueuedSteer(_ messageID: UUID) {
        guard let sid = pendingSteers.first(where: { $0.value.contains { $0.messageID == messageID } })?.key,
              let entry = pendingSteers[sid]?.first(where: { $0.messageID == messageID }) else {
            setExtensionNotice(L("这句已经送进去了，撤不回来"), isError: false)
            return
        }
        guard !entry.hasImages else {
            setExtensionNotice(L("这句带附件，撤回会把图一起丢掉 —— 所以不提供撤销"), isError: false)
            return
        }
        steerClearIntent[sid] = .retract(entry)
        transportFor(sid).clearSteerQueue()
    }

    /// 排队里的那句**被投递了**（`.userMessageDelivered`）—— 气泡转正、库里的标记清掉。
    ///
    /// 配对靠**原文**：pi 只回文本。重复文本（手抖连打两条"继续"）按 FIFO 认第一条，
    /// 与 pi 自己按顺序送的行为一致。
    private func markSteerDelivered(sid: UUID, text: String) {
        guard var list = pendingSteers[sid], !list.isEmpty,
              let idx = list.firstIndex(where: { $0.text == text }) else { return }
        let entry = list.remove(at: idx)
        pendingSteers[sid] = list.isEmpty ? nil : list
        guard let i = messages.firstIndex(where: { $0.id == entry.messageID }) else { return }
        messages[i].pendingDelivery = nil
        let updated = messages[i]
        persistOrNotify(L("消息落库")) { try persistence?.updateMessageEvent(sessionId: sid, updated) }
    }

    /// 回合已经结束、pi 永远不会来取的那些补充 ⇒ 当场降级成一次正常发送。
    ///
    /// 触发点两处：① 1.5s 竞态检查（用户按下回车那一刻回合正在收尾）
    /// ② `.streamEnded`（回合跑完了但队列里还挂着 —— 比如被 abort）。
    /// ⚠️ 顺序必须是 **clear_queue → 再发**：直接重发会让 pi 在下一次 prompt 时把旧的那条
    ///    也抽走 ⇒ 同一句话执行两遍（实测确认过这个行为）。
    private func downgradeOrphanedSteers(sid: UUID) {
        guard let entry = pendingSteers[sid]?.first else { return }
        guard steerClearIntent[sid] == nil else { return }   // 已有一条 clear 在途
        Log.event("steer", ["sid": String(sid.uuidString.prefix(8)), "downgrade": "1"])
        steerClearIntent[sid] = .downgrade(entry)
        transportFor(sid).clearSteerQueue()
    }

    private func startSteerRaceCheck(sid: UUID) {
        steerWatchdogs[sid]?.cancel()
        let seconds = Self.steerRaceCheckSeconds
        steerWatchdogs[sid] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            // 还在跑 ⇒ 排队正常，什么都不做（pi 会在工具跑完那个边界取走它）
            guard self.pendingSteers[sid]?.isEmpty == false,
                  !self.runningTurns.contains(sid) else { return }
            self.downgradeOrphanedSteers(sid: sid)
        }
    }

    /// 从消息流 + 库里一起抹掉一条还没进上下文的补充。
    private func dropPendingMessage(_ id: UUID, sid: UUID) {
        if let i = messages.firstIndex(where: { $0.id == id }) { messages.remove(at: i) }
        persistOrNotify(L("消息落库")) { try persistence?.deleteMessageEvent(sessionId: sid, messageId: id) }
    }

    /// 这条消息现在是否"排在 pi 队列里"（视图判据）。
    func isQueuedSteer(_ messageID: UUID) -> Bool {
        pendingSteers.values.contains { $0.contains { $0.messageID == messageID } }
    }

    /// 这条消息能不能撤回（视图判据，与 `retractQueuedSteer` 的守卫**同源**）。
    /// 带附件的**不给撤** —— `clear_queue` 不返还图片，撤了会把图一起丢掉。
    func canRetractSteer(_ messageID: UUID) -> Bool {
        pendingSteers.values.contains { list in
            list.contains { $0.messageID == messageID && !$0.hasImages }
        }
    }

    /// 审批卡上要显示的那句"排队中的补充"：**恰好一条**时才显示。
    ///
    /// 多条排队时卡上不写（写哪一条都是撒谎），用户去气泡那边看 —— 那边一条一个开关。
    var queuedSupplement: PendingSteer? {
        guard let sid = selectedConversationId, let list = pendingSteers[sid],
              list.count == 1 else { return nil }
        return list[0]
    }

    // MARK: - P4.2: 停止

    /// 停止指定会话的在途回合 (P4.2 迷你条 [■] 停止按钮也走这里):
    /// 先 abort, 再兜底收尾 (半截回复落库 + 回合状态清理)。
    /// pi abort 后进程退出会再发 streamEnded —— 幂等, 不双写 (finalize 翻转沿防重)。
    /// 手动停止不发完成通知/闪显 (用户自己停的; turnStartAt 先清即可)。
    func stopTurn(_ sid: UUID) {
        guard runningTurns.contains(sid) else { return }
        transportFor(sid).cancel()
        if sid == selectedConversationId,
           let idx = messages.lastIndex(where: { $0.isStreaming }) {
            messages[idx].isStreaming = false
            persistMessage(messages[idx], sid: sid)
        }
        runningTurns.remove(sid)
        liveTurns[sid] = nil
        turnStartAt[sid] = nil
        turnOrigins[sid] = nil          // 手动停 ⇒ 这一轮不会走到 `.streamEnded`，账要在这里销
        spokenFindingWaiting.remove(sid)
        approvalBlocked.remove(sid)   // P8-T26: 手动停 → 在途审批一并死掉
        if injectedTurnSid == sid { injectedTurnSid = nil }
        // P15.3: dream 的收口 —— "这次 fire 到此为止"的落点之一。
        // 手动停（本处）也要收: 「跑不完不算失败」, 已经产出的提案照样进表。
        scheduler.finishDreamFireIfNeeded(sid: sid)
        // P19: 助理巡检的收口同一条路 —— 手动停也要收（已经说出来的结论照样落库）。
        scheduler.finishWatchFireIfNeeded(sid: sid)
        // P19 S6: 执行轮的收口。两处 `finish*` 的顺序无关（它们按各自的上下文 map 认领，
        // 一场会话只会在其中一张表里）—— 但**必须都调**: 执行轮与巡检轮是同一场日志会话。
        scheduler.finishExecFireIfNeeded(sid: sid)
        // P19.2 S12: 对话轮的收口 —— 只认领"这一轮真的是对话轮"的那张表。
        // 手动停也要收: 人已经说出口的「提议」不该因为按了停止而丢掉。
        scheduler.finishDialogueTurnIfNeeded(sid: sid)
        // 2026-11-23: follow-up 的收口。同一条纪律 —— 跑到一半被停也要**收**:
        // "半小时后再看"是这一轮唯一的产出，丢掉它等于让人白等一场。
        scheduler.finishFollowUpIfNeeded(sid: sid)
        // P20: 派活的收口。两件事分开:
        // ① `finishDelegateTurn` 把这一轮**派出去的那几条**落库（被拒的也留痕）；
        // ② `finishDelegationFireIfNeeded` 只在"这一轮是**替某条派活跑**的"时候认领 ——
        //    手动停掉的 worker 轮, 已经说出来的东西照样算它的产出, 一条活不该白跑。
        scheduler.finishDelegateTurn(sid: sid)
        scheduler.finishDelegationFireIfNeeded(sid: sid)
        // P19.2 S15: 被手动停掉的飞书回合也要回一句 —— 那边的人看到的是"消息发出去了、
        // 然后什么都没有"，而这里的"停"是他自己按的，飞书那头看不见这个动作。
        remote.finishRemoteTurn(sid: sid)
        // 这一轮到此为止 ⇒ 把这场会话在**今天**的流水刷新一次。
        // 放在 dream 收口之后（那之后 spool 已变成提案，流水里那一行才说得出"几轮"）。
        // 节流在 `TimelineJournal` 里（3 秒），所以同一轮漏出的多个落定事件不会重写三遍。
        TimelineJournal.recordSession(store: self, sessionId: sid)
    }

    /// 重新生成: 截断最后一条 user 消息之后的内容并重放流式回复。
    func regenerate() {
        guard let sid = selectedConversationId,
              !runningTurns.contains(sid) else { return }
        if atTurnLimit {
            setTurnLimitNotice(String(format: L("并发已达上限 (%lld), 请等待任务结束或在设置中调高"), maxConcurrentTurns))
            return
        }
        guard let lastUserIdx = messages.lastIndex(where: { $0.role == .user }) else { return }
        if messages.count > lastUserIdx + 1 {
            messages.removeSubrange((lastUserIdx + 1)...)
        }
        guard case .text(let prompt) = messages[lastUserIdx].content else { return }
        // P9-#2: 库侧同步截断 — 只删内存不删 events, 重启重放后旧回复会复活并与新回复并存
        _ = try? persistence?.deleteEventsAfterLastUser(sessionId: sid)   // 返回 Int, 显式弃 (消 unused warning)
        beginTurn(sid: sid, prompt: prompt, ephemeral: false,
                  cwd: activeProjectPath, unattended: false)
    }

    // MARK: - Model / effort (P9.1c: 状态/菜单/物化在 ModelStore, 此处仅转发)

    /// 菜单全集 (自管优先, 回落 pi 上报目录; 纯模型列表 —— 级别的笛卡尔积展开已删)。
    var menuModels: [AgentModelInfo] { model.menuModels }

    /// 「这个 provider/id 还在不在模型清单里」—— **判据只此一处**, 两个消费点:
    ///   ① `applySessionConfig` —— 会话恢复时模型已被删 ⇒ 只恢复其余项, 不动当前模型;
    ///   ② `SchedulerService.runScheduledFire` —— fire 前拦下已经下线的 pinned 模型。
    ///
    /// **清单为空 = 无从判断 ⇒ 一律放行**: 探针还没回报时把所有定时任务一起拦掉,
    /// 是比"放过去"更坏的 bug（拦了不 fire, 用户还不知道为什么）。
    func isKnownModel(provider: String, modelId: String) -> Bool {
        let known = model.menuModels
        return known.isEmpty || known.contains { $0.provider == provider && $0.id == modelId }
    }

    /// 当前选中组合 (composer 药丸初值)。
    var currentChoice: ModelChoice { model.currentChoice }

    /// 条目显示名 (自管条目优先; 含 legacy 迁移条目)。
    func customLabel(provider: String, modelId: String) -> String? {
        model.customLabel(provider: provider, modelId: modelId)
    }

    /// 当前选中模型的显示名: 自管 label 优先, 回落 id 末段。
    var currentModelDisplayName: String { model.currentModelDisplayName }

    /// 物化产物下发 (探测实例 + 注入实例 + 全部会话实例; 模型变更/启动时调用)。
    func refreshPIConfig() {
        model.refreshPIConfig()
    }

    /// 新增/更新自管模型 (落库 + 刷物化)。
    func upsertManagedModel(_ m: ManagedModel) {
        model.upsertManagedModel(m)
    }

    /// 删除自管模型 (落库 + 刷物化)。
    func deleteManagedModel(_ m: ManagedModel) {
        model.deleteManagedModel(m)
    }

    /// 启停开关 (enabled 决定进不进物化清单)。
    func setManagedModelEnabled(_ id: String, _ enabled: Bool) {
        model.setManagedModelEnabled(id, enabled)
    }

    /// provider 级 key 存取 (Keychain; account = provider, 物化进 auth.json)。
    func setProviderKey(_ key: String, provider: String) {
        model.setProviderKey(key, provider: provider)
    }

    func providerKey(provider: String) -> String? {
        model.providerKey(provider: provider)
    }

    /// 选中自管模型 (settings 行"启用"; 级别收敛到该模型支持的档位)。
    func selectManagedModel(_ m: ManagedModel) {
        model.selectManagedModel(m)
    }

    /// 选中组合 (整体写入; 级别由 `ModelPicker` 收敛为合法停靠点):
    /// 全局期望更新 (新实例由 transportFor 补发) + 选中会话实例即时下发。
    func selectModel(_ pick: ModelChoice) {
        model.selectModel(pick)
    }

    // MARK: - Knowledge (P3.7; P9.1c 起状态与逻辑在 KnowledgeStore, 此处仅转发)

    /// 当前生效条数 (Composer pill 显示用)。
    var activeKnowledgeCount: Int { knowledge.activeKnowledgeCount }

    /// 提炼候选 (待审核)。
    var pendingKnowledge: [KnowledgeItem] { knowledge.pendingKnowledge }

    /// 组装注入块 (nil = 无可注入内容)。
    func buildKnowledgeBlock() -> String? {
        knowledge.buildKnowledgeBlock()
    }

    /// 左列「自定义」区 (2026-09-22 起按**来源**分区, 不再是按层分区):
    /// 已审核 + 生效作用域的 DB 条目, **含被关掉的**(可见 ≠ 会被注入, 见 `KnowledgeStore.customKnowledge`)。
    var customKnowledge: [KnowledgeItem] { knowledge.customKnowledge }
    /// P15.3 起是 dream 提案的**只读快照**; P15.4 起可拍板 —— 但写入口只有
    /// `knowledge.adoptProposal` / `discardProposal` 两个（View 直接调 `store.knowledge.*`,
    /// 与 `saveNote` / `createNote` 同一条路, 不在这里再包一层转发）。
    var noteProposals: [NoteProposal] { knowledge.noteProposals }
    /// 笔记区的**唯一根列表**（笔记根在前、历史挂载库在后）。
    /// ⚠️ P15.5 起它不再有"折算后"这个说法 —— P11.4 的内置 L1 库已退休，两表合一。
    var allKnowledgeBases: [KnowledgeBase] { knowledge.allKnowledgeBases }
    func knowledgeBase(id: String) -> KnowledgeBase? { knowledge.knowledgeBase(id: id) }
    /// 挂载 / 改描述 / 启停 / 摘库 —— 返回 nil = 成功; 非 nil = 拒绝原因(**数据**, 文案在 View 侧拼)。
    @discardableResult
    func addKnowledgeBase(path: String, description: String) -> KnowledgeBaseRejection? {
        knowledge.addKnowledgeBase(path: path, description: description)
    }
    @discardableResult
    func updateKnowledgeBase(id: String, description: String? = nil,
                             enabled: Bool? = nil) -> KnowledgeBaseRejection? {
        knowledge.updateKnowledgeBase(id: id, description: description, enabled: enabled)
    }
    func toggleKnowledgeBase(id: String) { knowledge.toggleKnowledgeBase(id: id) }
    func deleteKnowledgeBase(id: String) { knowledge.deleteKnowledgeBase(id: id) }
    /// 载荷条 (P11.1 A 块) 所需: 最近一次组装结果 + 告警 (**数据**; 文案在 View 侧拼)。
    var lastInjection: KnowledgeStore.KnowledgeInjection { knowledge.lastInjection }
    var injectionWarnings: [KnowledgeStore.KnowledgeWarning] { knowledge.injectionWarnings }
    /// persona pack 目录。key 保留集合不再对外转发 —— 它的唯一消费者是编辑器的 key 输入口,
    /// 而那个口已在 P11.2c 撤下 (见 `KnowledgeStore` 里同位置的说明)。
    var personaPackDir: String { knowledge.personaPackDir }
    /// persona pack 全文 (P11.2a: 只读展示 + 组装第一段)。
    var personaPack: PersonaPack { knowledge.personaPack }
    /// App 外改了人格文件后重建快照 (磁盘为准, 但不指望用户重启 App)。
    func reloadPersonaPackAndRefresh() { knowledge.reloadPersonaPackAndRefresh() }

    /// 返回 nil = 成功; 非 nil = 拒绝原因 (**数据**; 文案在 View 侧拼, 见 `KeyRejection`)。
    /// 缺省值必须与 `KnowledgeStore.addKnowledge` **逐字一致** (这里是纯转发) ——
    /// 包括 `layer = .always` (P11.2d: 新建即生效), 否则 facade 与实现会给出两套缺省。
    @discardableResult
    func addKnowledge(title: String, content: String, scope: KnowledgeScope, projectId: UUID?,
                      kind: KnowledgeKind = .fact, layer: KnowledgeLayer = .always,
                      priority: Int = 0, key: String? = nil,
                      trigger: String? = nil, counterfactual: String? = nil) -> KnowledgeStore.KeyRejection? {
        knowledge.addKnowledge(title: title, content: content, scope: scope, projectId: projectId,
                               kind: kind, layer: layer, priority: priority, key: key,
                               trigger: trigger, counterfactual: counterfactual)
    }

    @discardableResult
    func updateKnowledge(_ item: KnowledgeItem) -> KnowledgeStore.KeyRejection? {
        knowledge.updateKnowledge(item)
    }

    func deleteKnowledge(id: UUID) {
        knowledge.deleteKnowledge(id: id)
    }

    func toggleKnowledge(id: UUID) {
        knowledge.toggleKnowledge(id: id)
    }

    /// 会话内"保存为记忆": 文本沉淀为全局知识条目, 带 origin_session_id 溯源。
    func saveAsMemory(_ text: String, sessionId: UUID?) {
        knowledge.saveAsMemory(text, sessionId: sessionId)
    }

    func setDistillOutcome(_ text: String, isError: Bool) {
        knowledge.setDistillOutcome(text, isError: isError)
    }

    /// 手动触发: 提炼当前会话 → 候选落 pending (审核在知识面板)。
    func distillMemoryFromCurrentSession() {
        knowledge.distillMemoryFromCurrentSession()
    }

    /// 审核采纳: pending → active。返回 nil = 成功; 非 nil = 拒绝原因 (**数据**)。
    @discardableResult
    func adoptKnowledge(id: UUID) -> KnowledgeStore.KeyRejection? {
        knowledge.adoptKnowledge(id: id)
    }

    /// 审核丢弃。
    func discardKnowledge(id: UUID) {
        knowledge.discardKnowledge(id: id)
    }

    /// 打开知识面板 (面板互斥, 与 toggle 同语言但强制打开)。
    func openKnowledgePanel() {
        showKnowledgePanel = true
        showScheduledPanel = false
        showTeamPanel = false
        showExtensionsPanel = false
    }

    /// Composer pill "重启引擎生效": 重启池内全部实例使最新注入块生效 (丢进程内对话记忆, 用户显式触发)。
    func restartEngine() {
        transports.values.forEach { $0.restartEngine() }
        capabilityProbe?.restartEngine()
        knowledgeDirty = false
        extensionsDirty = false
    }

    /// 面板互斥: 打开一个关另外两个 (主区同一时刻只显示一个面板)。
    ///
    /// ⚠️ **2026-10-10 修**: 原先这里只清 `showScheduledPanel` (下面那条只清 `showKnowledgePanel`)
    /// —— **两个 toggle 谁都没清 `showExtensionsPanel`**。于是"开过 Plugins 再点 Knowledge"
    /// 会留下两个 true, 而主区只显示一个: 侧栏的 Plugins 行一直亮着, 却点不出已开的面板。
    /// 当时看不出来 (高亮只是把图标染个色); P14 给导航行加了选中胶囊后, 同一个状态错
    /// 直接表现成**两颗胶囊同时亮** —— 状态错被 UI 放大成"有两个当前项"。
    /// 不变量由 `panelsExclusive` + 冒烟守住 (别再往这里加"只清一个"的分支)。
    func toggleKnowledgePanel() {
        showKnowledgePanel.toggle()
        if showKnowledgePanel {
            showScheduledPanel = false
            showTeamPanel = false
            showExtensionsPanel = false
        }
    }

    // MARK: - Settings (P14: 设置已是**独立窗口**, 开关归 SettingsWindowController)

    /// `showSettingsPanel` 现在只是**独立设置窗的可见性镜像** —— 唯一的写入方是
    /// SettingsWindowController(开窗置 true / 关窗置 false)。它**不再参与主区面板互斥**:
    /// 窗口可以和主窗口里任何一个面板并存。侧栏高亮与其它消费点读的就是这个 flag。

    // MARK: - Scheduled (P3.6 本地定时任务)

    func toggleScheduledPanel() {
        showScheduledPanel.toggle()
        if showScheduledPanel {
            showKnowledgePanel = false
            showTeamPanel = false
            showExtensionsPanel = false
        }
    }

    /// P20 P5: 打开/收起团队页。**与 `toggleScheduledPanel` 逐条对称** ——
    /// 差异只有"toggle 的是哪一个"，清场那三行一模一样（少清一个 = 两颗胶囊同时亮）。
    func toggleTeamPanel() {
        showTeamPanel.toggle()
        if showTeamPanel {
            showKnowledgePanel = false
            showScheduledPanel = false
            showExtensionsPanel = false
            // 进来看的第一眼必须是**当下**的状态: 快照的刷新点是"数据变了"与"每分钟一跳"，
            // 而这个页面是纯展示，人点进来的那一刻值得重算一次（两条 SQL，不是热路径）。
            scheduler.refreshTeamStates()
        }
    }

    /// P20 P5: 团队页检查器 →「打开编辑器」。打开定时页并把那条任务挂上聚焦请求。
    func focusTask(_ id: UUID) {
        showScheduledPanel = true
        showKnowledgePanel = false
        showTeamPanel = false
        showExtensionsPanel = false
        pendingTaskFocus = id
    }

    /// 视图消费掉聚焦请求（一次性 —— 不清的话每次重进定时页都会重新展开那一条）。
    /// ⚠️ 清空延到下一轮 runloop，理由与 `consumeFindingFocus` **逐字相同**
    /// （在视图更新里改 `@Published` 会报 "Publishing changes from within view updates"，
    /// 而那个警告只在控制台里 —— 界面上什么都看不出来）。
    func consumeTaskFocus() -> UUID? {
        guard let id = pendingTaskFocus else { return nil }
        DispatchQueue.main.async { [weak self] in self?.pendingTaskFocus = nil }
        return id
    }

    // MARK: - Scheduled (P3.6 本地定时任务; P9.1b 起由 SchedulerService 承载, 此处仅转发)

    /// P20: `role` / `parentId` / 两段职责 —— 全部带缺省值，老调用点零改动。
    /// 返回值 = 域层是否接受（`false` = 违反 `TeamRule`，库里没长出新行）。
    @discardableResult
    func addScheduled(name: String, prompt: String, cron: String,
                      projectId: UUID?, continuous: Bool = false,
                      kind: TaskKind = .execute,
                      sources: [WatchSourceSpec] = [],
                      role: TaskRole = .main, parentId: UUID? = nil,
                      description: String = "", descriptionDetail: String = "") -> Bool {
        scheduler.addScheduled(name: name, prompt: prompt, cron: cron,
                               projectId: projectId, continuous: continuous,
                               kind: kind, sources: sources,
                               role: role, parentId: parentId,
                               description: description, descriptionDetail: descriptionDetail)
    }

    @discardableResult
    func updateScheduled(_ t: ScheduledTask) -> Bool {
        scheduler.updateScheduled(t)
    }

    /// P19: 重读 findings（收尾落库 / 忽略 / 执行回写之后都走它）。
    func reloadFindings() {
        findings = (try? persistence?.loadFindings()) ?? []
    }

    /// 2026-11-23:「已发消息」预览（助理编辑器那张卡）。
    ///
    /// ⚠️ **只读一次，不在 `body` 里读**：这张卡长在编辑器里，而编辑器的每个字段都是
    /// `@State` ⇒ 每敲一个字求值一次 body。账本卡就是这么踩过一次的（见
    /// `ScheduledView.ledgerParsed` 的注释）。调用方负责把它存进 `@State`。
    func recentSent(taskId: UUID, limit: Int = SentLimit.previewCount) -> [SentMessage] {
        let all = (try? persistence?.loadSent(taskId: taskId, limit: limit * 2)) ?? []
        // `queued` 不上界面：它的意思是"回执还没来"（桥可能已经崩了）—— 显示成"已发"是撒谎，
        // 显示成"发送中"是一句永远不结束的话。
        return Array(all.filter { $0.status.isVisible }.prefix(limit))
    }

    /// P20 P5: 团队页检查器的「最近五次执行」。
    ///
    /// 与 `recentSent` 同一个位置与同一个理由: 视图不直接摸 `persistence`，
    /// 而且**查库不许发生在 `body` 里** —— 检查器是"选中谁就换一次内容"的栏，
    /// 在 body 里查就是"每 tick 查一次"。
    func recentDelegations(taskId: UUID, limit: Int = 5) -> [Delegation] {
        (try? persistence?.recentDelegations(toTask: taskId, limit: limit)) ?? []
    }

    /// P19 S6: 重读执行落痕（执行收尾 / 回滚之后）。
    func reloadFindingActions() {
        findingActions = (try? persistence?.loadFindingActions()) ?? []
    }

    // MARK: - P19 S7 触达：收件箱直达 + 邮箱账号

    /// 通知点击 → 打开定时页并展开那条结论（验收 ⑫「点通知落到收件箱」）。
    ///
    /// **面板互斥照旧**：这里和 `toggleScheduledPanel` 一样要把另外两个面板关掉 ——
    /// 少关一个就会留下"两个胶囊同时亮"（2026-10-10 那个 bug 的形状）。
    /// 找不到那条结论（被忽略/删了）时仍然打开收件箱: 通知是几分钟前的, 人点进来看到
    /// "这里现在是空的"比"什么都没发生"诚实。
    func focusFinding(_ findingId: UUID) {
        showScheduledPanel = true
        showKnowledgePanel = false
        showTeamPanel = false
        showExtensionsPanel = false
        pendingFindingFocus = findingId
    }

    /// 视图消费掉聚焦请求（一次性 —— 不清的话每次重进定时页都会把它重新展开）。
    ///
    /// ⚠️ 清空必须**延到下一轮 runloop**: 调用点是 `onAppear` / `onChange`，都在视图更新里，
    ///    在那里改 `@Published` 会报 "Publishing changes from within view updates"，
    ///    而那个警告只在控制台里 —— 界面上什么都看不出来（同 `consumePendingCategory` 那条坑）。
    func consumeFindingFocus() -> UUID? {
        guard let id = pendingFindingFocus else { return nil }
        DispatchQueue.main.async { [weak self] in self?.pendingFindingFocus = nil }
        return id
    }

    /// 某个账号的授权码（真源在 Keychain）。
    func mailboxAuth(_ accountId: UUID) -> String? {
        mailboxCredentials.accountAuth(accountId: accountId)
    }

    func hasMailboxAccountAuth(_ accountId: UUID) -> Bool {
        (mailboxAuth(accountId)?.isEmpty == false)
    }

    /// 新增 / 修改账号**同一个入口**（`upsert` 语义）。
    ///
    /// ⚠️ 2026-11-18 review: 原来这里是 `addMailboxAccount` + `updateMailboxAccount` 两个函数，
    /// 而后者**零调用** —— 于是"改一台已有的邮箱"在界面上根本不存在（只能删了重建），
    /// 而持久化那一句两边一模一样（都是 `upsertMailboxAccount`）。合成一个之后，
    /// 将来加编辑入口不需要先想起"原来还有个 update"。
    func saveMailboxAccount(_ account: MailboxAccount) {
        if let idx = mailboxAccounts.firstIndex(where: { $0.id == account.id }) {
            mailboxAccounts[idx] = account
        } else {
            mailboxAccounts.append(account)
        }
        try? persistence?.upsertMailboxAccount(account)
    }

    /// 删账号 **连带清钥匙串**：留着那条授权码就是一份"没有主人的凭据"，
    /// 下次同 UUID 撞上就变成静默复用别人的授权码（几乎不可能，但不是不可能）。
    func removeMailboxAccount(_ id: UUID) {
        mailboxAccounts.removeAll { $0.id == id }
        try? persistence?.deleteMailboxAccount(id: id)
        try? mailboxCredentials.setAccountAuth(nil, accountId: id)
    }

    func setMailboxAuth(_ value: String?, accountId: UUID) {
        try? mailboxCredentials.setAccountAuth(value, accountId: accountId)
        objectWillChange.send()   // "授权码已设置/缺授权码"那行要跟着变
    }

    /// 发件账号 = **第一个能发的**（有 SMTP 主机 + 钥匙串里有授权码）。
    /// 让人在每条任务上再选一次发件人只会多一个会错的字段。
    ///
    /// ⚠️ 当前**没有真正的调用者**（结论的邮件通道 2026-11-18 删了；设置页只用它标
    ///    「发件账号」那枚徽章）。留着是给将来的 `send_mail` 工具（boss 2026-12-03）——
    ///    别按"没人用"把它连同 `mailbox_accounts` 一起清掉。
    func firstSendableMailboxAccount() -> MailboxAccount? {
        mailboxAccounts.first { a in
            !a.smtpHost.trimmingCharacters(in: .whitespaces).isEmpty && hasMailboxAccountAuth(a.id)
        }
    }

    /// 这条任务今天已经烧了多少 token（编辑器里显示"今日已用"）。
    func tokenSpentToday(_ taskId: UUID) -> Int {
        scheduler.tokenSpentToday(taskId)
    }

    /// 2026-11-23: 某任务今天约了几条回看（编辑器那一行「今日已约 N 次」）。
    func followUpsToday(_ taskId: UUID) -> Int {
        scheduler.followUpsToday(taskId)
    }

    /// 某条结论的执行痕迹（视图按行展开时用）。
    func actions(for findingId: UUID) -> [FindingAction] {
        findingActions.filter { $0.findingId == findingId }
    }

    /// P19 S6: 人在收件箱里点了「采纳并执行」。
    /// **返回 nil = 起手了**；否则是人话的拒绝原因（横幅那一行）。
    ///
    /// 这里只做转发与横幅：闸门、快照、开回合全在 `SchedulerService`（任务语义归它）。
    func startFindingExecution(_ findingId: UUID) -> String? {
        switch scheduler.startExecution(findingId: findingId) {
        case .started:
            return nil
        case .rejected(let why):
            setTurnLimitNotice(why, isError: true)
            return why
        }
    }

    /// P19 S6: 整轮回滚。**异步**（解压 tar 不占主线程，见 `SchedulerService.rollbackFinding`）。
    /// 结果走横幅：失败说人话，成功说"已回滚"。没有返回值 —— 调用方（收件箱那个按钮）
    /// 不需要同步等一个几十秒的 I/O。
    func rollbackFinding(_ findingId: UUID) {
        scheduler.rollbackFinding(findingId) { [weak self] why in
            guard let self else { return }
            if let why { self.setTurnLimitNotice(why, isError: true) }
            else { self.setTurnLimitNotice(L("已回滚到执行前的快照"), isError: false) }
        }
    }

    /// P19: 人拍板（忽略 / 采纳）。`decided_at` 只在**人**这一侧写 —— 模型自己改状态不算决定。
    func setFindingStatus(_ id: UUID, status: FindingStatus) {
        // ⚠️ 必须在 `reloadFindings()` **之前**读 `findings` —— 之后读到的已经是新状态，
        //    就永远分不清"人有没有否掉一个带了方案的结论"。
        // 判据是「**有方案**且被忽略」：只有结论的日报（`plan` 为空）每忽略一条都会误报一次。
        let declined = status == .dismissed
            && findings.first(where: { $0.id == id }).map { !$0.plan.isEmpty } == true
        try? persistence?.setFindingStatus(id: id, status: status, at: Date())
        reloadFindings()
        // 「助理给了方案、人把它否了」= 有始有终但这事没办成 —— 语音服务里唯一的这类时刻。
        if declined { Sfx.shared.speak(.declined) }
    }

    // MARK: - P19.2 S15b 飞书机器人

    /// 新增机器人。**不自动归给任何助理** —— 先让它连上（设置页能看到灯变绿、能收到消息），
    /// 再去助理那边勾它。顺序反过来会让人先面对一个"配了却不工作的东西"。
    func addRemoteBot(_ bot: RemoteBot) {
        remoteBots.append(bot)
        try? persistence?.upsertRemoteBot(bot)
        remote.syncBots(remoteBots)
    }

    /// 改机器人（名字 / app_id / 归属都走这里）。**没有开关** —— 机器人没有自己的开关
    /// （2026-11-18），它连不连看归属的助理开没开。
    ///
    /// 归属变化的落地判据只在这一个函数里: **一个机器人只归一个助理**是列形状给的，
    /// 所以"改归"就是写这个字段，没有"先摘掉别人"的第二步（那一步正是 S15 静默失败的来源）。
    func updateRemoteBot(_ bot: RemoteBot) {
        guard let idx = remoteBots.firstIndex(where: { $0.id == bot.id }) else { return }
        remoteBots[idx] = bot
        try? persistence?.upsertRemoteBot(bot)
        remote.syncBots(remoteBots)
    }

    /// 删机器人 = **连带清桥上的客户端 + 连带清钥匙串那条 secret**。
    ///
    /// 留着 secret 就是一份"没有主人的凭据"（同删邮箱账号那条判据）。绑定不用单独清 ——
    /// 绑定就长在被删的这一行上。
    func removeRemoteBot(_ id: UUID) {
        remoteBots.removeAll { $0.id == id }
        try? persistence?.deleteRemoteBot(id: id)
        remote.forgetSecret(for: id)
        remote.syncBots(remoteBots)
    }

    /// 把机器人归给某个助理（`nil` = 解绑）。
    ///
    /// ⚠️ **一个助理名下只能有一个机器人**（2026-11-17 boss 定，与"一个机器人只归一个助理"
    /// 是同一条关系的两端）。这条在这里落地而**不是只靠界面单选** —— 界面上是单选，
    /// 库里手改一下就能长出两个，而两个机器人的话会进同一场会话，界面上看不出问题。
    func assignRemoteBot(_ botId: UUID, to assistantId: UUID?) {
        var touched = false
        if let i = remoteBots.firstIndex(where: { $0.id == botId }),
           remoteBots[i].assistantId != assistantId {
            remoteBots[i].assistantId = assistantId
            try? persistence?.upsertRemoteBot(remoteBots[i])
            touched = true
        }
        // 顶掉同名的另一个（只在"归"的时候要顶；解绑不牵连别人）。
        if let assistantId {
            for j in 0..<remoteBots.count
            where remoteBots[j].id != botId && remoteBots[j].assistantId == assistantId {
                remoteBots[j].assistantId = nil
                try? persistence?.upsertRemoteBot(remoteBots[j])
                touched = true
            }
        }
        // ⚠️ 2026-11-18 起归属**进了**连接判据（`isLive` = 归给的助理存在且开着），
        // 所以这一步可能重起桥：改归到一个开着的助理 ⇒ 它开始连；改归 nil ⇒ 断开。
        // 签名重算只在真变了的时候发生（`syncBots` 自己比签名）。
        if touched { remote.syncBots(remoteBots) }
    }

    /// 助理被删时，把归它的机器人全部解绑（**成对删除**的同一条判据: 指针不能悬空）。
    /// 机器人本身留着 —— 凭据和身份还在，重新归给另一个助理就能用。
    func unassignRemoteBots(from assistantId: UUID) {
        for bot in remoteBots where bot.assistantId == assistantId {
            assignRemoteBot(bot.id, to: nil)
        }
    }

    /// 记一笔"这个机器人最近被谁找过"（诊断）。**每次收到消息都要写** —— 它就是
    /// "机器人到底通不通"的唯一证据。
    ///
    /// 它还是**结论推送的落点**（`lastChatId` = 推给谁）。所以写完必须把值同步给
    /// `RemoteChannelService` 那份副本 —— 否则"人刚跟它说完一句、这一轮的结论要推回去"
    /// 会撞上「还没有人跟它说过话」：**刚说过话却推不出去**，零信号。
    /// 但走的是 `noteChat` 而不是 `syncBots`：后者要重算签名（每个机器人一次钥匙串读），
    /// 而这条路径每条消息都会经过。分工见 `RemoteChannelService.noteChat` 的注释。
    func touchRemoteBotChat(_ botId: UUID, chatId: String) {
        guard let idx = remoteBots.firstIndex(where: { $0.id == botId }) else { return }
        remoteBots[idx].lastChatId = chatId
        remoteBots[idx].lastChatAt = Date()
        try? persistence?.upsertRemoteBot(remoteBots[idx])
        // ⚠️ 不走 `syncBots`：那条要重算签名（每个机器人一次钥匙串读），而每收一条消息都会
        // 走到这里。`lastChatId` 既不影响"连不连"也不在签名里 —— 它只决定**结论往哪推**。
        // 但**必须**同步给 service 那份副本：`pushFinding` 读的是它（漏同步 ⇒ 人刚说完话，
        // 结论却报「还没有人跟它说过话」）。两条路的分工见 `noteChat` 的注释。
        remote.noteChat(botId: botId, chatId: chatId)
    }

    /// 某个机器人的 secret 在不在钥匙串里（**只判存在，不读出来** —— 读出来就等于
    /// 把它摆进界面与截图的射程，同 webhook 那条）。
    func hasRemoteBotSecret(_ botId: UUID) -> Bool {
        remote.hasSecret(for: botId)
    }

    func setRemoteBotSecret(_ secret: String?, for botId: UUID) -> Bool {
        let ok = remote.setSecret(secret, for: botId)
        if ok { remote.syncBots(remoteBots) }
        return ok
    }

    /// 删除任务; deleteSessions = 连带删除日志会话 (开放问题 12: 默认保留, 用户可选删)。
    func deleteScheduled(id: UUID, deleteSessions: Bool = false) {
        scheduler.deleteScheduled(id: id, deleteSessions: deleteSessions)
        // 归给这个助理的机器人全部解绑（指针不能悬空）。放在 scheduler 之后:
        // 那一步才是"任务真的被删掉了"的判据（dream 受保护时会提前 return）。
        if !scheduledTasks.contains(where: { $0.id == id }) { unassignRemoteBots(from: id) }
    }

    /// 任务/助理的开关。
    ///
    /// ⚠️ 助理这一个开关**同时管它的飞书入口**（2026-11-18 boss: 设置里那个机器人开关是多余的）。
    /// 所以拨完必须 `syncBots`：签名按"谁真能跑"算，助理一关，它的机器人就从清单里消失 ⇒
    /// 整条桥按新清单重起（全关了就停）。⚠️ 代价: 飞书那边**输入框会变灰**，
    /// 不再有"先打开我"那句 —— 那句的前提本来是"连接照旧连着"。
    /// ⚠️ 2026-11-18：助理这盏开关现在**同时也管机器人**（`RemoteBot.enabled` 已删）。
    /// 连接判据 = 它归给的助理存在且 `enabled` ⇒ 关助理必须重起桥，所以这里要 syncBots。
    /// 代价：助理关掉时长连接会断 ⇒ 飞书那边输入框变灰（不再有"先打开我"那句，
    /// 那句的前提正是"连接照旧连着"）。
    /// ⚠️ 只在**这条专门入口**同步，不进 `updateScheduled` —— 后者在回合路径上会被高频
    /// 调用（落 logSessionId / lastRunAt），而每个机器人一次签名重算 = 一次钥匙串读。
    func toggleScheduled(id: UUID) {
        scheduler.toggleScheduled(id: id)
        remote.syncBots(remoteBots)
    }

    /// 到点投递 (P3.9): 全链路在 SchedulerService, ChatStore 转发 (冒烟直访入口)。
    /// 2026-11-23: `followUp` 非 nil = 这一轮是 agent 自己约的回看（冒烟用它造反例）。
    func runScheduledFire(_ task: ScheduledTask, at now: Date = Date(),
                          followUp: FollowUp? = nil) {
        scheduler.runScheduledFire(task, at: now, followUp: followUp)
    }

    /// P17: 漏跑清单 (视图经 facade 读; 冒烟直访 SchedulerService)。
    var missedFires: [SchedulerService.MissedFire] { scheduler.missedFires }

    /// P17: 补跑最近一次 / 认账忽略 (视图经 facade 调)。
    func catchUpMissedFire(_ taskId: UUID) { scheduler.catchUpMissedFire(taskId) }
    func ignoreMissedFire(_ taskId: UUID) { scheduler.ignoreMissedFire(taskId) }

    /// 2026-11-23: 这个任务下一条要回看的时刻（nil = 没约）。视图只在任务卡上显示一行。
    func nextFollowUp(for taskId: UUID) -> FollowUp? { scheduler.nextFollowUp(for: taskId) }

    /// P15.3: dream 的 spool 落点 (冒烟直访; 视图侧不用它 —— 谁跑 dream 由任务 id 认)。
    static func dreamSpoolPath(taskId: UUID) -> String {
        PiRpcTransport.dreamSpoolPath(taskId: taskId)
    }

    /// 交接文件路径 (ScheduledView 经 facade 访问)。
    func handoffPath(for task: ScheduledTask) -> String {
        scheduler.handoffPath(for: task)
    }

    /// 读交接文件 (ScheduledView 经 facade 访问)。
    func readHandoff(for task: ScheduledTask) -> (content: String, updatedAt: Date?)? {
        scheduler.readHandoff(for: task)
    }

    /// 写交接文件 (ScheduledView 经 facade 访问)。
    @discardableResult
    func saveHandoff(for task: ScheduledTask, content: String) -> Bool {
        scheduler.saveHandoff(for: task, content: content)
    }

    /// P3.10: 侧栏任务日志会话标志 (定时任务 clock / 哨兵任务雷达)。
    func scheduledBadge(for sessionId: UUID) -> String? {
        scheduler.scheduledBadge(for: sessionId)
    }

    // MARK: - Tool approval (转发给 transport)

    /// Commands the user chose to always allow (persisted only for this run).
    @Published var alwaysAllowedToolIds: Set<UUID> = []

    /// 审批决策的**本地痕迹**（P16，瞬态、**不落库**）。
    ///
    /// ⚠️ 为什么需要它：`routeToolDecision` 只做两件事 —— 转发 transport + 清
    /// `approvalBlocked`。**`phase` 原地不动**（要等 agent 回事件才流转）⇒ 用户点完「允许」
    /// 之后，卡片上那行会继续写「待审批」，而三个按钮已经消失 —— 自相矛盾。
    /// 有了这一笔，行右立刻兑现成「已允许 / 已拒绝 / 已允许（始终）」。
    ///
    /// ⚠️ 有意**不写进 `ToolCall`**：那个模型是 Codable、会进 DB，碰它就撞「DB 列只增不删」
    /// （已发版 tag ⇒ 旧版打开新库即崩）；何况这是纯 UI 瞬态，本来就不该落库。
    @Published var toolDecisions: [UUID: PermissionDecision] = [:]

    func approveTool(_ toolId: UUID) {
        routeToolDecision(toolId, .allow)
    }

    func denyTool(_ toolId: UUID) {
        routeToolDecision(toolId, .deny)
    }

    func alwaysAllowTool(_ toolId: UUID) {
        // P3.10: bash "始终允许" → 学习各段首 token 到持久白名单 (跨会话生效)
        if let card = currentToolCard(toolId), card.kind == .bash {
            let cmd = card.command ?? card.title
            let tokens = BashRiskEvaluator.learnTokens(command: cmd)
            if !tokens.isEmpty {
                bashWhitelist.formUnion(tokens)
                persistence?.saveBashWhitelist(bashWhitelist)
                transports.values.forEach { $0.updateBashWhitelist(bashWhitelist) }
            }
        }
        alwaysAllowedToolIds.insert(toolId)
        routeToolDecision(toolId, .alwaysAllow)
    }

    /// 审批路由 (P4.0.2): 卡片只可能出现在当前视图的会话中 (后台回合不弹卡),
    /// 按选中会话取池实例转发; 冒烟注入态由 transportFor 回落注入实例。
    private func routeToolDecision(_ toolId: UUID, _ decision: PermissionDecision) {
        guard let sid = selectedConversationId else { return }
        transportFor(sid).respondToPermission(toolId: toolId, decision: decision)
        approvalBlocked.remove(sid)   // P8-T26: 审批已响应, phase 流转即清
        // P16: 记一笔本地痕迹 —— phase 要等 agent 回事件才动, 卡片得先自己兑现"已决策"。
        toolDecisions[toolId] = decision
    }

    private func currentToolCard(_ toolId: UUID) -> ToolCall? {
        for msg in messages {
            if case .tool(let t) = msg.content, t.id == toolId { return t }
        }
        return nil
    }

    /// Locate a message whose `.tool` content matches `toolId` and swap its phase.
    private func setToolPhase(_ toolId: UUID, _ phase: ToolPhase) {
        for i in messages.indices {
            if case .tool(let tool) = messages[i].content, tool.id == toolId {
                messages[i].content = .tool(tool.withPhase(phase))
                return
            }
        }
    }
}

// MARK: - AgentTransportDelegate (事件归并: AgentEvent → messages 状态)

extension ChatStore: AgentTransportDelegate {
    /// P4.0.2: 事件归属路由 —— transport 实例即会话身份 (回调首参数)。
    /// 注入实例 (冒烟) 全会话共用 → 归属 send 时刻定格的回合会话 (无则在途选中会话)。
    private func sessionOf(_ transport: any AgentTransport) -> UUID? {
        if let injectedTransport, transport === injectedTransport {
            return injectedTurnSid ?? selectedConversationId
        }
        for (sid, t) in transports where t === transport { return sid }
        return nil
    }

    func transport(_ transport: any AgentTransport, didEmit event: AgentEvent) {
        // 探测实例/已逐出实例的事件 (能力探测进程偶发上行) → 无归属, 丢弃
        guard let sid = sessionOf(transport) else { return }
        handleTurnEvent(event, sid: sid)
    }

    /// 回合事件归并 (带归属会话): 视图会话写 messages, 后台会话写 liveTurns 镜像。
    /// 两容器同构处理 —— 切换会话时由 selectConversation 负责迁移/合并。
    private func handleTurnEvent(_ event: AgentEvent, sid: UUID) {
        let inView = sid == selectedConversationId

        switch event {
        case .streamStarted:
            // runningTurns 在 beginTurn 即插入 (这里仅确认, 不重复维护)。
            // P12.1a: 引擎真跑起来了一条流 ⇒ 清掉上次的启动失败诊断 (判据用"能开工",
            // 不用"进程在"—— 半死的进程照样在)。
            engineDiagnosis = nil
            chunkSinceLog = 0
            Log.event("started", "sid", String(sid.uuidString.prefix(8)))

        case .textChunk(let id, let delta):
            // P10.5: 无宿主 chunk 丢弃 —— 回合已落定 (或被替换) 后的迟到 chunk 若新建消息会成单字残块
            guard runningTurns.contains(sid) || hasStreamingHost(id, sid: sid) else { break }
            if inView {
                upsertStreaming(in: &messages, id: id, delta: delta, think: false)
            } else {
                upsertStreaming(in: &liveTurns[sid, default: []], id: id, delta: delta, think: false)
            }
            // ⚠️ 不许逐条打点: 一个长回复几千个 chunk, 日志会涨成几十 MB 而且把主线程拖住。
            // 每 20 条汇总一行 —— 只回答"流有没有在动、视图里现在几条消息"。
            chunkSinceLog += 1
            if chunkSinceLog % 20 == 0 {
                Log.event("chunks", ["n": "\(chunkSinceLog)", "inview": inView ? "1" : "0",
                                     "msgs": "\(inView ? messages.count : (liveTurns[sid]?.count ?? 0))"])
            }

        case .thoughtChunk(let id, let delta):
            guard runningTurns.contains(sid) || hasStreamingHost(id, sid: sid) else { break }   // P10.5 同上
            if inView {
                upsertStreaming(in: &messages, id: id, delta: delta, think: true)
            } else {
                upsertStreaming(in: &liveTurns[sid, default: []], id: id, delta: delta, think: true)
            }

        case .toolUpdated(let tool):
            var terminal = false
            if case .done = tool.phase { terminal = true }
            if case .error = tool.phase { terminal = true }
            let msg = ChatMessage(role: .assistant, content: .tool(tool))
            if inView {
                upsertTool(in: &messages, tool: tool)
            } else {
                upsertTool(in: &liveTurns[sid, default: []], tool: tool)
            }
            if terminal {
                persistMessage(msg, sid: sid)   // 终态落库 (trajectory 只存终态事件)
            }
            if case .awaitingApproval = tool.phase { approvalBlocked.insert(sid) }   // P8-T26
            // 只记终态与待审批 (工具在跑时 `toolUpdated` 会高频来, 逐条记会把日志淹掉)
            var awaiting = false
            if case .awaitingApproval = tool.phase { awaiting = true }
            if terminal || awaiting {
                Log.event("tool", ["inview": inView ? "1" : "0",
                                   "msgs": "\(inView ? messages.count : (liveTurns[sid]?.count ?? 0))"])
            }

        case .messageFinalized(let id, let usage):
            if inView {
                finalizeBlock(in: &messages, id: id, sid: sid, usage: usage)
            } else {
                finalizeBlock(in: &liveTurns[sid, default: []], id: id, sid: sid, usage: usage)
            }

        case .toolPhaseChanged(let toolId, let phase):
            if inView {
                setToolPhase(toolId, phase)
            } else {
                setToolPhaseIn(&liveTurns[sid, default: []], toolId, phase)
            }
            persistOrNotify(L("工具相位落库")) { try persistence?.appendToolUpdateEvent(sessionId: sid, toolId: toolId, phase: phase) }
            if case .awaitingApproval = phase {
                approvalBlocked.insert(sid)   // P8-T26
                // 语音（2026-11-28）：回合**卡在这一步等你** —— 最货真价实的一种"等你"，
                // 而且人往往已经走开了（等它跑完去泡了杯茶）。
                // 频控在 `Sfx.cooled`（30 秒）：一次能连弹十几张卡，不去重就是连环报。
                Sfx.shared.speak(.waiting)
            }

        case .extensionNotify(let type, let message):
            // P6.0②: 扩展 fire-and-forget 通知 → 底栏横幅 (8s 自清; error/warning 用错误样式)。
            setExtensionNotice(message, isError: type == "error" || type == "warning")

        case .userMessageDelivered(let text):
            // 2026-12-09: pi 把一条 user 消息送进上下文了。开头的 prompt 也会走这里 ——
            // 配不上任何"排队中的补充"就直接丢掉（`markSteerDelivered` 自己 guard）。
            markSteerDelivered(sid: sid, text: text)

        case .contextCompacted(let before, let after, let reason, let firstKeptEntryID):
            // A: 常驻标记 —— 与一次性横幅**同时**存在, 一个管"此刻", 一个管"回看"。
            // 视图/后台同构处理 (后台会话写 liveTurns 镜像, 切回来时随迁移并入 messages)。
            // ⚠️ 这条**不过 `inView` 守卫**: 后台会话压缩完, 用户切回来时必须看到它发生过
            //    (横幅那条会挂到别的会话上, 见 .extensionNotify 缺 inView 的已知偏差)。
            let marker = ChatMessage(role: .system,
                                     content: .compaction(tokensBefore: before,
                                                          tokensAfter: after,
                                                          reason: reason,
                                                          firstKeptEntryID: firstKeptEntryID))
            if inView {
                messages.append(marker)
            } else {
                liveTurns[sid, default: []].append(marker)
            }
            persistMessage(marker, sid: sid)   // 重启重放要能重建这条事实
            // B: 当场改写上下文统计 (仅当前选中会话 —— sessionStats 只服务它)
            if inView { applyCompactionTokens(after) }
            // C: 压缩态收尾 —— **三条路都会到这里**（pi 成功/失败/中止都发 compaction_end，
            //    见实测表）。所以清标记放在这里最省事：失败那一刻用户也立刻能再发消息，
            //    不至于因为一次失败把输入框锁死。
            clearCompacting(sid)

        case .usageTick(let stats):
            // P6.1.1: 流式期用量 tick (仅前台会话; context% 缺省沿用最近一次上报)
            guard inView else { break }
            applySessionStats(stats)

        case .phaseChanged(let phase):
            // P6.1.2: 过程态胶囊 (仅前台会话; 切会话由 selectConversation 重置)
            //
            // 2026-12-09: **压缩态是这条的例外 —— 它不守 `inView`**（理由见 `compactingSessions`）。
            // 收尾判据用 `streaming` / `idle` 而不是"除了 compacting 都算完"：压缩过程里还会有
            // `summarizing`（摘要重试），拿"非 compacting"当收尾会提前解锁。
            // pi 在**任何一条** `compaction_end` 之后都会发 `phaseChanged(.streaming)`
            // （成功/失败/中止三条路，2026-12-09 实测）⇒ 这条能把三条路一起收掉。
            switch phase {
            case .compacting(let reason): markCompacting(sid, reason: reason)
            case .streaming, .idle:       clearCompacting(sid)
            default:                      break
            }
            guard inView else { break }
            runtimePhase = phase

        case .emptyTurn(let model):
            // 2026-10-21 (空回合): 引擎正常收尾却零产出 —— 生产上这曾经**完全静默**（实测:
            // 模型下线 ⇒ API 404 ⇒ pi 把它吃成空回合）。这里落一条**持久化**的事实行:
            // 这条会话回看时必须看得见"这一回合跑过、什么都没回"，否则它就等于没发生过。
            //
            // ⚠️ 文案取词在**写入时**（同 `setTurnLimitNotice`），不另造 `MessageContent` case:
            //    这是一条诊断记录，不是用户要拿来对账的字段（对照 P6 的压缩标记 —— 那个存的是
            //    tokensBefore/After 这类**证据数字**，所以它必须结构化）。
            let text = model.map {
                String(format: L("引擎返回了空回合 · 模型 %@ 可能不存在或已下线"), $0)
            } ?? L("引擎返回了空回合 · 引擎没有返回任何内容, 请检查模型与凭据")
            Log.event("empty-turn", "model", model ?? "none")
            let msg = ChatMessage(role: .system, content: .text(text))
            if inView {
                messages.append(msg)
            } else {
                liveTurns[sid, default: []].append(msg)   // 后台会话: 随镜像迁移并入 (库为准)
            }
            persistMessage(msg, sid: sid)

        case .streamEnded:
            runningTurns.remove(sid)
            approvalBlocked.remove(sid)   // P8-T26: 回合落定兜底清 (防审批泄漏常亮)
            // 2026-12-09: 回合结束了，队列里还挂着的补充**没人会来取**（pi 只在"下一次
            // LLM 调用前"取）。不处理的话，它会在下一次任意 prompt 时被偷偷塞进去（实测）。
            downgradeOrphanedSteers(sid: sid)
            Log.event("ended", ["sid": String(sid.uuidString.prefix(8)),
                                "msgs": "\(inView ? messages.count : (liveTurns[sid]?.count ?? 0))",
                                "elapsed": turnStartAt[sid].map { String(format: "%.1f", Date().timeIntervalSince($0)) } ?? "nil"])
            if inView {
                // 安全网: 收尾视图内所有在途流式块 (text + think 可能同时各有一条)
                for i in messages.indices where messages[i].isStreaming {
                    messages[i].isStreaming = false
                }
            }
            // P4.1/P4.2: 回合完成 —— 前台闪显迷你条完成卡 / 非前台发系统通知。
            // elapsed 取自 turnStartAt 且只能取一次 (手动停过的回合已被清 → 不通知)。
            let turnStart = turnStartAt[sid]   // P19 S7: 下面记 token 账要它（移除前先留一份）
            let elapsed = turnStartAt.removeValue(forKey: sid).map { Date().timeIntervalSince($0) }
            // 这两格都**必须现在取**，下面那些 `finish*` 会把它们的来源清掉：
            //   · `turnOrigins` 是本函数自己在收尾时销的账；
            //   · `remote.isRemoteTurn` 读的是 `remoteTurns`，而 `finishRemoteTurn(sid:)` 会删它。
            let origin: TurnOrigin = turnOrigins.removeValue(forKey: sid) ?? .background
            let wasRemoteTurn = remote.isRemoteTurn(sid)
            // P20 P3: 这一轮"到底说出话了没有" —— 回执能不能标掉的判据。
            // 只在 `elapsed != nil`（自然收尾）时才可能为真: 手动停那条路 `turnStartAt` 已被清，
            // 而"按了停止"不是成功收尾。
            var receiptsProduced = false
            if let elapsed {
                // 回复预览须在镜像清除前取
                let proj = sid == selectedConversationId ? messages : (liveTurns[sid] ?? [])
                // P20 P3: 判据 = **这一轮最后一条是它说的话**。工具卡收尾 / 空回合都不算 ——
                // 方向只能是"下一轮再念一遍"：重复一句的代价远小于"那件活出了事，我永远不知道"。
                receiptsProduced = proj.last.map { m in
                    guard m.role == .assistant, case .text(let s) = m.content else { return false }
                    return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                } ?? false
                // 轮末账单的耗时记账 —— 必须赶在 `liveTurns[sid] = nil` 之前（下面几行就地清镜像）。
                // 只记实测值；手动停止那条路 `elapsed` 是 nil（turnStartAt 已被清）⇒ 不记，账单少一格。
                noteTurnElapsed(sid: sid, projection: proj, seconds: elapsed)
                // 2026-11-26: 这一轮花了多少 —— 落痕（状态栏那格与"回看"都读它）。
                recordTurnTokens(sid: sid, turnStart: turnStart, projection: proj)
                // P19 S7: 日预算的事实来源。放在这里而不另找落定点: 同一份 projection、
                // 同一个"镜像还没清"的窗口 —— 下面几行就把 `liveTurns[sid]` 清掉了。
                scheduler.recordScheduledUsage(sid: sid, turnStart: turnStart, projection: proj)
                if elapsed >= 1 {
                    let title = allConversations.first { $0.id == sid }?.displayTitle ?? L("任务")
                    let mins = Int(elapsed) / 60, secs = Int(elapsed) % 60
                    if appIsForeground {
                        // P4.2: mini 台完成闪显数据 (显示 5s 后自清, mini 窗口保持不自动还原)
                        lastCompleted = (sid, title, String(format: L("✓ 完成 · 耗时 %02d:%02d"), mins, secs))
                        lastCompletedTask?.cancel()
                        lastCompletedTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            if !Task.isCancelled { lastCompleted = nil }
                        }
                    } else if completionNotificationsEnabled {
                        notifyCompletion(sid: sid, title: title, elapsed: elapsed, projection: proj)
                    }
                }
                // 语音 **不在这里**（2026-11-30 挪走）—— 它要排在下面所有 `finish*` 之后，
                // 见那段注释。这里只留"耗时 ≥ 1 秒"的界面/通知那条线（两者门槛本来就不同）。
            }
            liveTurns[sid] = nil   // 产出已落库, 镜像即弃 (库为准)
            if injectedTurnSid == sid { injectedTurnSid = nil }
            scheduler.finishDreamFireIfNeeded(sid: sid)   // P15.3: 正常落定的那条路
            scheduler.finishWatchFireIfNeeded(sid: sid)   // P19: 助理结论的落定点
            scheduler.finishExecFireIfNeeded(sid: sid)   // P19 S6: 执行结果的回写点
            scheduler.finishDialogueTurnIfNeeded(sid: sid)   // P19.2 S12: 对话轮「提议」的落定点
            scheduler.finishFollowUpIfNeeded(sid: sid)   // 2026-11-23: agent 自己约的那几条时刻
            // P20: 派活的落定点（与 `stopTurn` 那处同一对）。
            scheduler.finishDelegateTurn(sid: sid)
            scheduler.finishDelegationFireIfNeeded(sid: sid)
            // P20 P3: 回执的消费点 —— **只在成功收尾**。`markReceiptsReported` 自己判 `produced`
            // 为空时只清账不落库（那一轮没念给人听，标掉就等于吞了）。
            scheduler.markReceiptsReported(sid: sid, produced: receiptsProduced)
            // P19.2 S15: 从飞书发起的那一轮，把回复发回去。**认领即删**（`remoteTurns`），
            // 所以同一场会话里你在电脑上说的下一轮不会回响到飞书。
            remote.finishRemoteTurn(sid: sid)
            // 同上（`stopTurn` 那处也有一份）—— 两个落定点记的是同一件事。
            // 分两处而不是抽一个"回合结束"统一入口: 现在没有这样一个入口, 而造一个
            // 要动整条事件分发的形状（那远超"记一行流水"该动的范围）。
            TimelineJournal.recordSession(store: self, sessionId: sid)

            // ── 语音：报一声「干完了」（2026-11-30 boss 定的边界）──────────────────
            //
            // **只有"人亲手问的那一句"出声**（判据在 `TurnOrigin.speaksWhenDone`）：
            //   主对话 · 对话轮
            // 巡检 / follow-up / dream / 执行助理一律静 —— 它们不是你点的，不欠你一句汇报。
            // 巡检真有事要说走的是 `waiting`（在 `notifyWatchFinding` 里发），那是**事件**。
            //
            // ⚠️ 位置必须在**所有 `finish*` 之后**。巡检这一轮如果出了要你拍板的方案，
            //    `finishWatchFireIfNeeded` → `notifyWatchFinding` 会说「waiting on you」，
            //    而语音只有**一个**节点 + `.interrupts`：后一句把前一句当场掐掉半截
            //    （"Boss, all d—"）。所以先让"等你"说，它说过了就不再补"干完了"。
            //
            // ⚠️ `askingYou` 现在是**双保险**：巡检的 `done` 因为 `speaksWhenDone` 已经是静，
            //    这一条件本身挡得住。但将来若恢复哪一类助理轮的 `done`，它就是唯一挡住
            //    "半句话"的东西 —— 别因为"看起来永远为 false"删掉它。
            //
            // **判前台**（2026-11-30 boss 定，推翻了 11-28 的"你在不在都该说"）：
            //    收尾这一刻 App 在前台 = 你正看着那个窗口 = 屏幕上已经写着结论 ⇒ 不说；
            //    不在前台 = 你在干别的 / 离开了 ⇒ 声音是唯一通道 ⇒ 说。
            //    ⚠️ 11-28 当初不判前台的真实理由是"不然设置里的开关在前台永远试不出效果" ——
            //    那个理由已经消失（`previewSpeech` 与逐条「试听」在 11-30 撤掉了，
            //    音量仍可用启动页那句验证）。
            //    判据全在 `TurnOrigin.shouldSpeakDone`（纯函数，冒烟两个分支都断言）。
            let askingYou = spokenFindingWaiting.remove(sid) != nil
            if TurnOrigin.shouldSpeakDone(origin: origin, elapsed: elapsed,
                                          foreground: appIsForeground,
                                          remote: wasRemoteTurn,
                                          alreadySaidWaiting: askingYou) {
                Sfx.shared.speak(.done)
            }
        }
    }

    // MARK: - NSApp 活跃判定
    // **两条路径**：① 通知 / mini 台闪显（"提醒你在别处"）② 语音「干完了」的在场闸门
    // （"屏幕上有没有"）。两者读法相同 —— "人在不在这个窗口前"。
    //    P9-#15 曾把两个双胞胎(`appIsForeground` / `appIsActive`, 冒烟兜底方向相反)合并成带
    //    参数的单一实现 —— 因为"在场判定"(离开摘要)与"前台判定"(通知)是同一句读法的两种兜底。
    //    离开摘要撤下后参数与双兜底一起去掉；2026-11-30 语音成为第二个消费者，
    //    **复用这一个属性、不要新写一份**。
    //
    // ⚠️ 语义边界：它判的是「App 是不是活跃 App」，**不是**「窗口看不看得见」。
    //    已知偏差：App 在副屏可见但不是活跃 ⇒ 判成"不在前台" ⇒ 语音多响一句
    //    （少数派布局，且那时你已经知道跑完了，听见只是确认）。要更准得上
    //    `NSWindow.occlusionState`，那要拿主窗口引用 —— 不值得为副屏派加这个依赖。

    /// App 是否前台激活 (通知 / mini 台闪显 / 语音在场闸门; 冒烟与 CLI 无 Bundle.main ⇒ 视为非前台)。
    /// ⚠️ 那个 `false` 兜底对语音的含义是"当作你不在看 ⇒ 该响"，方向是对的；
    ///    但它同时意味着判据的**前台分支在冒烟里永远走不到** ⇒ 所以判定逻辑必须留在
    ///    `TurnOrigin.shouldSpeakDone` 这个纯函数里被直接断言，别在这里写条件。
    private var appIsForeground: Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return NSApp.isActive
    }

    /// P4.1: 组装完成通知 (标题 = 会话/任务名, 正文 = 耗时 + 回复首行 60 字)。
    private func notifyCompletion(sid: UUID, title: String, elapsed: TimeInterval,
                                  projection: [ChatMessage]) {
        let preview = Self.assistantPreviewLine(projection)
        let mins = Int(elapsed) / 60, secs = Int(elapsed) % 60
        let body = preview.isEmpty
            ? String(format: L("回合完成 · 耗时 %02d:%02d"), mins, secs)
            : String(format: L("回合完成 · 耗时 %02d:%02d\n%@"), mins, secs, preview)
        Task { await CompletionNotifier.shared.post(sessionId: sid, title: title, body: body) }
    }

    /// P19: 助理结论的系统通知。
    ///
    /// ⚠️ **只带标题 + 任务名**（§04 脱敏）: 正文与证据留在 App 内，通知栏是锁屏也看得见的地方。
    /// 频控（同指纹不重发 / 同任务 30 分钟）**不在这里判** —— 判据在 `WatchFindingService.plan`，
    /// 到这里就是"决定已经是要发"。
    func notifyWatchFinding(_ f: AgentFinding, taskName: String) {
        // 语音（2026-11-28）：**只有真需要你拍板时才说话**。
        // `plan` 为空 = "只有结论"，那不需要你做什么，报一句"等你"是假警报。
        // ⚠️ 放在 `completionNotificationsEnabled` 之前：那个开关管的是**系统通知**，
        //    语音有自己的一套（`voiceEnabled` + 勾选），两件事不该互相牵连。
        // ⚠️ 记一笔 `spokenFindingWaiting`：这一轮收尾时**不许再补**「干完了」——
        //    单节点 + `.interrupts`，补的那句会把「等你拍板」掐掉（"Boss, all d—"）。
        if !f.plan.isEmpty {
            Sfx.shared.speak(.waiting)
            spokenFindingWaiting.insert(f.sessionId)
        }
        guard completionNotificationsEnabled else { return }
        let tail = f.plan.isEmpty ? L("只有结论") : String(format: L("方案 %lld 步"), f.plan.count)
        Task { await CompletionNotifier.shared.postFinding(
            findingId: f.id, sessionId: f.sessionId,
            title: f.title, body: taskName + " · " + tail) }
    }

    /// 投影里最后一条 assistant 文本的首行前 60 字 (P4.1 通知与 P6.3.2 摘要共用)。
    static func assistantPreviewLine(_ proj: [ChatMessage]) -> String {
        proj.reversed().compactMap { msg -> String? in
            guard msg.role == .assistant, case .text(let s) = msg.content, !s.isEmpty else { return nil }
            return s
        }.first.map { line -> String in
            let first = line.split(separator: "\n").first.map(String.init) ?? line
            return first.count > 60 ? String(first.prefix(60)) + "…" : first
        } ?? ""
    }

    // MARK: - P4.2 迷你条数据投影

    /// 迷你条 L1: 会话名 / 任务名。
    func turnTitle(_ sid: UUID) -> String {
        allConversations.first { $0.id == sid }?.displayTitle ?? L("任务")
    }

    /// 这一场会话**这一轮的起跑时刻**（`nil` = 没在跑）。
    ///
    /// 团队页「在跑」那一档用它当起点 —— 起跑只有一个地方（`beginTurn` 里那一行），
    /// 所以这里也就是**唯一的事实源**：定时轮 / 回看轮 / 派活轮 / 飞书轮 / 人手动点，
    /// 五条入口最后都落到 `beginTurn`，拿到的都是同一份时刻，不用各路口自己记一份。
    /// 收口那三条路（自然收尾 / 手动停 / 异常）都会把它清掉 ⇒ 它只要非 nil 就是真的在跑。
    func turnStartedAt(sessionId sid: UUID) -> Date? { turnStartAt[sid] }

    /// 迷你条 L1: 回合计时 (mm:ss)。
    func turnElapsedText(_ sid: UUID) -> String {
        guard let start = turnStartAt[sid] else { return "--:--" }
        let t = Int(Date().timeIntervalSince(start))
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    /// 迷你条 L2 摘要: 在途工具卡 title → 流式文本尾部 60 字 → "思考中…" → "运行中…"。
    func miniSummary(_ sid: UUID) -> String {
        let proj = sid == selectedConversationId ? messages : (liveTurns[sid] ?? [])
        for msg in proj.reversed() {
            if case .tool(let t) = msg.content {
                switch t.phase {
                case .done, .error: continue   // 终态卡不是"当前活动"
                default: return t.title
                }
            }
            if msg.isStreaming, case .text(let s) = msg.content {
                return "…" + String(s.suffix(60))
            }
            if msg.isStreaming, case .think = msg.content {
                return L("思考中…")
            }
        }
        return L("运行中…")
    }

    /// 流式块 upsert: 有则追加 delta (光标保持), 无则建块 (归属路由保证内容不断头)。
    private func upsertStreaming(in list: inout [ChatMessage], id: UUID, delta: String, think: Bool) {
        if let idx = list.lastIndex(where: { $0.id == id }) {
            if think, case .think(let existing) = list[idx].content {
                list[idx].content = .think(existing + delta)
            } else if !think, case .text(let existing) = list[idx].content {
                list[idx].content = .text(existing + delta)
            }
            list[idx].isStreaming = true
        } else {
            list.append(ChatMessage(id: id, role: .assistant,
                                    content: think ? .think(delta) : .text(delta),
                                    isStreaming: true))
        }
    }

    /// 工具卡整对象 upsert (按 ToolCall.id 定位, 无则新建)。
    private func upsertTool(in list: inout [ChatMessage], tool: ToolCall) {
        if let idx = list.lastIndex(where: {
            if case .tool(let t) = $0.content { return t.id == tool.id }
            return false
        }) {
            list[idx].content = .tool(tool)
        } else {
            list.append(ChatMessage(role: .assistant, content: .tool(tool)))
        }
    }

    /// 相变原位应用 (镜像容器版本, 与 setToolPhase 同构)。
    private func setToolPhaseIn(_ list: inout [ChatMessage], _ toolId: UUID, _ phase: ToolPhase) {
        for i in list.indices {
            if case .tool(let tool) = list[i].content, tool.id == toolId {
                list[i].content = .tool(tool.withPhase(phase))
                return
            }
        }
    }

    /// 流式块收尾: 摘光标 + 落库 (+ usage 挂载 P5.0.1)。
    /// 仅在 streaming→false 的翻转沿落库 (防 stopStreaming 兜底与事件收尾双写)。
    private func finalizeBlock(in list: inout [ChatMessage], id: UUID, sid: UUID, usage: MessageUsage? = nil) {
        guard let idx = list.lastIndex(where: { $0.id == id }) else { return }
        let wasStreaming = list[idx].isStreaming
        list[idx].isStreaming = false
        if let usage { list[idx].usage = usage }
        if wasStreaming { persistMessage(list[idx], sid: sid) }
    }

    // MARK: - P3.5: 能力上报归并

    /// 能力上报只接受探测实例 (池实例 spawn 也会上报 get_state, 不覆盖全局状态)。
    /// 上报值仅作首次初始化 (字段为空时): 探测实例 spawn 不带 --model, 报的是 pi 的
    /// settings.json 默认——若持续回写, 会把用户刚选的模型打回默认 (已实证)。
    func transport(_ transport: any AgentTransport,
                   didUpdateModelState provider: String, modelId: String, thinkingLevel: String) {
        guard transport === capabilityProbe else { return }
        // 启动页第 1 行: 探测实例**答了话**才算"引擎起来了"。
        // 只认探测实例 (`guard` 上面那道): 会话实例的上报要等到用户真发一句话, 拿它当判据
        // 会让启动页永远等不到。
        boot.finish(.engine, n: 1)
        captureAppDefault(provider: provider, modelId: modelId, thinkingLevel: thinkingLevel)
        if currentProvider.isEmpty { currentProvider = provider }
        if currentModelId.isEmpty { currentModelId = modelId }
        if let level = ThinkingLevel(rawValue: thinkingLevel), !userThinkingLevelPinned {
            self.thinkingLevel = level
        }
    }

    func transport(_ transport: any AgentTransport, didReportModels: [AgentModelInfo]) {
        guard transport === capabilityProbe else { return }
        availableModels = didReportModels
    }

    /// P6.1.1: get_session_stats 上报 (spawn 期 / settled 拆进程前)。仅当前选中会话生效
    /// (探测实例无归属 → sessionOf 为 nil, 天然丢弃其空统计)。
    func transport(_ transport: any AgentTransport, didReportSessionStats stats: SessionStats) {
        guard let sid = sessionOf(transport), sid == selectedConversationId else { return }
        applySessionStats(stats)
    }

    /// P12.1a: 引擎启动失败诊断 —— **有意不设 `sessionOf` 守卫**: 起不来是全局事实,
    /// 探测实例上的失败同样必须让用户看见 (原实现丢 stderr ⇒ 这就是那条静默失败的终点)。
    func transport(_ transport: any AgentTransport, didFailEngineWithDiagnosis diagnosis: String) {
        engineDiagnosis = diagnosis
    }

    private func applySessionStats(_ s: SessionStats) {
        var merged = s
        if merged.contextPercent == nil { merged.contextPercent = sessionStats?.contextPercent }
        sessionStats = merged
    }

    /// B: 压缩成功后**立刻**用 pi 的 `estimatedTokensAfter` 改写上下文统计。
    ///
    /// 为什么必须做: pi 压缩后把 `contextUsage.tokens/percent` 报成 **null**
    /// (`rpc-commands.md`: "null immediately after compaction until a fresh
    /// post-compaction assistant response provides valid usage data"), 而
    /// `applySessionStats` 遇到 null 是**沿用上次的值** ⇒ 底栏会一直挂着**压缩前**
    /// 那个百分比, 直到下一次 settled 上报。数字是错的, 但看不出错 —— 这正是 B 要堵的洞。
    ///
    /// 改写的是 pi 自己给的估算值, 下一次完整上报到达后自然被真值覆盖; 窗口未知时
    /// 百分比留 nil (UI 显示 "--"), 不猜一个分母。
    private func applyCompactionTokens(_ tokens: Int) {
        var s = sessionStats ?? SessionStats()
        s.contextTokens = tokens
        s.contextPercent = s.contextWindow > 0
            ? Double(tokens) / Double(s.contextWindow) * 100
            : nil
        sessionStats = s
    }

    // MARK: - P6.2.3: Trace HTML 导出
    // (存储属性 exportTransport/exportTimeout/isExportingHTML 在类体; 此处只放编排方法)

    /// 导出文件路径: ~/.mangox/exports/<sessionId>-<yyyyMMdd-HHmmss>.html (internal 供冒烟)。
    static func exportHTMLPath(sessionId: UUID, now: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        return NSHomeDirectory() + "/.mangox/exports/"
            + sessionId.uuidString + "-" + df.string(from: now) + ".html"
    }

    /// Trace 头导出按钮 → 临时拉起会话绑定进程 → export_html → Finder reveal。
    func exportTraceHTML() {
        guard let sid = selectedConversationId, exportTransport == nil else { return }
        let path = Self.exportHTMLPath(sessionId: sid)
        try? FileManager.default.createDirectory(
            atPath: NSHomeDirectory() + "/.mangox/exports", withIntermediateDirectories: true)
        // 注入实例优先 (冒烟: MockTransport 回 nil 走失败分支, 验证 delegate 链路不弹 Finder);
        // 生产 injectedTransport 恒 nil → 临时 transport 原行为
        let t = injectedTransport ?? Self.makeTransport()
        t.delegate = self   // P9-#1: 导出结果只经 delegate 回调上报, 缺挂 = 永远走 20s 超时兜底
        t.updateWorkingDirectory(activeProjectPath)
        t.updateSessionBinding(sid)   // pi 载入该会话 transcript 再导出
        exportTransport = t
        isExportingHTML = true
        exportTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.exportTransport === t else { return }
            self.finishExport(transport: t, path: nil, timeout: true)
        }
        t.exportHTML(outputPath: path)
    }

    private func finishExport(transport t: any AgentTransport, path: String?, timeout: Bool = false) {
        exportTimeout?.cancel()
        exportTimeout = nil
        exportTransport = nil
        isExportingHTML = false
        t.shutdown()
        if let path {
            setExtensionNotice(L("HTML 已导出 · 已在 Finder 显示"), isError: false)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            setExtensionNotice(timeout ? L("导出超时") : L("导出失败"), isError: true)
        }
    }

    func transport(_ transport: any AgentTransport, didFinishExportHTMLPath path: String?) {
        guard exportTransport === transport else { return }
        finishExport(transport: transport, path: path)
    }

    /// 2026-12-09: 手动压缩**失败** ⇒ 立刻解禁 + 一句人话。
    ///
    /// `text` 已经在 `PiRpcTransport.compactionErrorText` 里翻好了（剥前缀 / 认得出的给中文 /
    /// 认不出的截断保留原样），这里直接上屏，别再包"压缩失败：" —— 那就是三层前缀。
    /// ⚠️ 解禁必须在这里也做一次：失败路径的 `compaction_end` 不带 result ⇒
    ///    `emitCompactionMarker` 直接 return ⇒ `.contextCompacted` 不发 ⇒
    ///    只靠那条路收尾的话，失败之后输入框会被永久锁住。
    func transport(_ transport: any AgentTransport, didFailCompaction text: String) {
        guard let sid = sessionOf(transport) else { return }
        clearCompacting(sid)
        setExtensionNotice(text, isError: true)
    }

    /// 2026-12-09: `clear_queue` 的回执 —— **合并 / 撤回 / 降级**三条路共用。
    ///
    /// ⚠️ 关键纪律：不能假定"我调了清空所以队列就空了"。用户那句可能**刚刚**被 pi 取走
    ///    （窗口只有一瞬），所以每条路都要拿返回的原文核对自己那条还在不在，
    ///    核对不上就走各自的"来不及了"分支。
    func transport(_ transport: any AgentTransport,
                   didClearSteerQueue steering: [String], followUp: [String], ok: Bool) {
        guard let sid = sessionOf(transport) else { return }
        guard let intent = steerClearIntent.removeValue(forKey: sid) else { return }
        switch intent {
        case .merge(let old, let newMessageID, let newText):
            guard ok, steering.contains(old.text) else {
                // 旧的已经被取走（或清空失败）⇒ 不合并，新的单独排队
                pendingSteers[sid]?.removeAll { $0.messageID == newMessageID }
                let entry = PendingSteer(messageID: newMessageID, text: newText, images: [])
                pendingSteers[sid, default: []].append(entry)
                setExtensionNotice(L("上一条已经开始执行了，这句单独排在它后面"), isError: false)
                transport.steer(text: newText, images: [])
                startSteerRaceCheck(sid: sid)
                return
            }
            let merged = old.text + "\n\n" + newText
            // 本地也合成**一条**：否则库里两条、模型看到一条 —— 和"压缩后 DB 与真实上下文
            // 不一致"是同一个坑换了个入口。
            if let i = messages.firstIndex(where: { $0.id == old.messageID }) {
                messages[i].content = .text(merged)
                messages[i].pendingDelivery = true
                let updated = messages[i]
                persistOrNotify(L("消息落库")) { try persistence?.updateMessageEvent(sessionId: sid, updated) }
            }
            dropPendingMessage(newMessageID, sid: sid)
            if var list = pendingSteers[sid],
               let i = list.firstIndex(where: { $0.messageID == old.messageID }) {
                list[i].text = merged
                pendingSteers[sid] = list
            }
            Log.event("steer", ["sid": String(sid.uuidString.prefix(8)), "merge": "\(merged.count)"])
            transport.steer(text: merged, images: [])
            startSteerRaceCheck(sid: sid)

        case .retract(let entry):
            guard ok, steering.contains(entry.text) else {
                // 已经投递出去了：气泡转正，别再说"已撤回"
                markSteerDelivered(sid: sid, text: entry.text)
                setExtensionNotice(L("这句已经送进去了，撤不回来"), isError: false)
                return
            }
            pendingSteers[sid]?.removeAll { $0.messageID == entry.messageID }
            if pendingSteers[sid]?.isEmpty == true { pendingSteers[sid] = nil }
            dropPendingMessage(entry.messageID, sid: sid)
            Log.event("steer", ["sid": String(sid.uuidString.prefix(8)), "retract": "1"])

        case .downgrade(let entry):
            guard ok, steering.contains(entry.text) else { return }   // 已被投递: 什么都不用做
            pendingSteers[sid]?.removeAll { $0.messageID == entry.messageID }
            if pendingSteers[sid]?.isEmpty == true { pendingSteers[sid] = nil }
            if let i = messages.firstIndex(where: { $0.id == entry.messageID }) {
                messages[i].pendingDelivery = nil
                let updated = messages[i]
                persistOrNotify(L("消息落库")) { try persistence?.updateMessageEvent(sessionId: sid, updated) }
            }
            // 走**正常发送**：这一轮已经结束了，那句得自己起一个回合
            beginTurn(sid: sid, prompt: entry.text, ephemeral: false,
                      cwd: activeProjectPath, unattended: false, images: entry.images)
        }
    }

    /// 2026-12-09: `steer` 被引擎拒了 —— 气泡撤掉、草稿还回去（用户敲的字不能凭空消失）。
    func transport(_ transport: any AgentTransport, didFailSteer text: String) {
        guard let sid = sessionOf(transport) else { return }
        if var list = pendingSteers[sid], let entry = list.popLast() {
            pendingSteers[sid] = list.isEmpty ? nil : list
            dropPendingMessage(entry.messageID, sid: sid)
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = entry.text }
        }
        setExtensionNotice(text, isError: true)
    }

    // MARK: - P6.3.1: fork 产物回读归并

    /// 成功: 产物路径落库 (后续回合 --session 显式绑定) + 临时快照清理。
    /// 失败: 首回合已失败 (孤儿快照语义) → 删除空的侧问会话 + 横幅。
    func transport(_ transport: any AgentTransport, didReadSessionFile path: String?) {
        guard let sid = sessionOf(transport) else { return }
        defer { cleanupForkTemp(sid: sid) }
        if let path {
            try? persistence?.setSessionFile(id: sid, path: path)
            transport.updateSessionFilePath(path)
        } else {
            setExtensionNotice(L("侧问创建失败：快照回读未完成 (回合未成功)"), isError: true)
            deleteConversation(sid)
        }
    }
}
