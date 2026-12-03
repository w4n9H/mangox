//
//  ExtensionModels.swift
//  P3.11: pi 扩展 (插件) 的扫描投影。无新表——列表 = 目录扫描派生,
//  启停状态持久化在 settings (extensions_disabled, 按 path 记)。
//

import Foundation

enum ExtensionSource: String {
    case managed   // ~/.mangox/extensions/ — MangoX 托管, 完整管理 (spawn 期 --extension 按启用列表加载)
    case global    // ~/.pi/agent/extensions/ — pi 全局自动发现, 只读
    case project   // cwd/.pi/extensions/ — pi 项目自动发现, 只读

    var label: String {
        switch self {
        case .managed: L("托管")
        case .global: L("全局")
        case .project: L("项目")
        }
    }
}

struct ExtensionItem: Identifiable {
    let name: String
    let path: String
    let source: ExtensionSource
    let enabled: Bool
    /// MangoX **自带**（源码内嵌在 App 里, 见 `builtInNames`）⇒ **不可删除**。
    ///
    /// ⚠️ **它不等于"不可停用"** —— 那是 `unswitchableNames`, 两者在 `mangox-web-search` 上分家:
    /// 它归我们维护（不许删）, 但用户**应该**能把它静音。历史上的坑正是把这两件事挤进这一个字段。
    let isBuiltIn: Bool
    var id: String { path }

    /// 该扩展注册出来的工具名 —— 面板在那一行下面缩进展开 (空 = 不展开)。
    var toolNames: [String] = []

    /// **投影项** (P15.7): 磁盘上没有这个文件, 列表里的条目由 App 合成。
    ///
    /// 只有 dream 是这种 —— 它的 `.ts` 只在 dream 那次 fire 才落盘 (双闸门的第一道),
    /// 所以平时 `ls ~/.mangox/extensions` 是看不到它的。详情页的源码预览因此走
    /// `PiRpcTransport.dreamExtensionSource` 常量, **不读文件**。
    /// ⚠️ 「列表有、磁盘没有」是**设计本身**, 不是 bug —— 别顺手把这条投影删掉。
    var isSynthetic: Bool = false

    /// **按需挂载** —— true = 这一项不是恒挂的, 只在那次需要它的运行里挂上。
    ///
    /// ⚠️ 判据是**挂载策略**, 不是 `isBuiltIn`: approval 与 dream 都是内置, 但 approval
    /// **四档恒挂**(给它挂"按需"就是说谎), dream **只在那次 fire 挂**。两者必须分开表达
    /// —— 否则那颗胶囊会比事实说得多 (P15.6b「在说谎」的同一条)。
    ///
    /// 出数据不出文案: 面板据此**不给启停开关**、改挂一颗说明胶囊 (文案在 View 侧)。
    var isOnDemand: Bool = false

    /// **MangoX 自带**扩展名单（源码内嵌在 App 里, 由我们负责落地与维护）⇒ **不可删除**:
    /// 删掉也会在下次重扫 / spawn 时被写回来, 只会变成"打地鼠"（点删除 → 确认 → 它又回来了）。
    ///
    /// ⚠️ **"不可删除" ≠ "不可停用"** —— 见 `unswitchableNames`。这是**两件事**,
    /// 早先挤在 `isBuiltIn` 一个名字里同时当"删除守卫"与"开关守卫", 加 web-search 时才必须拆开:
    /// 它归我们维护（不许删）, 但用户**应该**能把它静音。
    /// ⚠️ **判据是「MangoX 自己会往托管目录写哪些 `.ts`」**, 不是"谁看起来像我们写的" ——
    /// 凡 `PiRpcTransport` 里会出现 `mangox-*.ts` 的那些, 都必须在这里登记。
    /// 漏一个的后果: 面板给它**删除按钮**(点一下又回来 = 打地鼠), 而且它还会拿到一个按不动的
    /// 启停开关(见 `unswitchableNames`)。门禁在 `run.sh` ③x: 拿那份字面量逐条对账,
    /// 加第 6 个自管扩展时不用记得手动登记。
    static let builtInNames: Set<String> = ["mangox-approval", "mangox-codemode", "mangox-dream",
                                           "mangox-web-search", "mangox-computer",
                                           // 2026-11-23 补两条（加 follow-up 时才对上账）:
                                           // 这两个 .ts 一直由本仓自动落盘，却从没登记过 —— 面板里
                                           // 它们带着**删除按钮**（点一下下次 spawn 又回来 = 打地鼠）。
                                           // 漏登记零红灯: 门禁 ③x 只认引号紧贴 `mangox-` 的字面量，
                                           // 而这两处写的是 `dir + "/mangox-x.ts"`（那个斜杠把它漏掉了，
                                           // 同一条判据已修）。
                                           "mangox-feishu-attach", "mangox-followup",
                                           // P20 (2026-11-24): 派活。同族坑: 漏登记零红灯,
                                           // 后果是面板给它一个**删除按钮**（点一下下次 spawn 又回来）。
                                           "mangox-delegate",
                                           // P21 (2026-12-01): 生图。同族坑同上 —— 漏登记就带
                                           // 删除按钮，点一下下次重扫又回来（打地鼠）。
                                           "mangox-image",
                                           // 2026-12-03: DeepSeek 联网（search + fetch）。同族坑同上。
                                           "mangox-deepseek-web"]

    /// 自带扩展里**连启停开关都不给**的那些 —— approval 四档恒挂、codemode 由**档位轴**决定、
    /// dream 只在那次 fire 挂、computer 由**作用域开关**决定。
    /// 集差 = **可停用**的自带扩展, 目前只有 `mangox-web-search`（它的挂载由"有没有配 Key"决定,
    /// 但用户仍可主动静音）。
    ///
    /// ⚠️ **开关相关的判据一律用它, 别再用 `isBuiltIn`** —— 后者现在是"不可删除"的意思,
    /// 拿它当开关守卫会把 web-search 变成"不可停用", 而那是**标记比事实说得多**（说谎）。
    ///
    /// ⚠️ `mangox-computer` / `mangox-codemode` 为什么在这里（2026-11-10 补）：它们的挂载走
    /// `PiRpcTransport.extensionArguments(computerExtensionPath:codemodeExtensionPath:)` 那两条
    /// **独立参数**（外加 `businessExtensionPaths` 把它们从业务列表里滤掉）⇒ 面板那个开关对它们
    /// **完全无效**。给一个按不动的开关就是"开关在说谎"。它们真正的开关是:
    /// computer → 设置 › 集成 › 电脑操作 的作用域; codemode → 档位。
    static let unswitchableNames: Set<String> = ["mangox-approval", "mangox-codemode",
                                                 "mangox-dream", "mangox-computer",
                                                 // 同样是**per-turn 轴**（飞书轮 / 归某个任务的一轮），
                                                 // 面板那个 enabled 开关碰不到它们 ⇒ 给开关就是说谎。
                                                 "mangox-feishu-attach", "mangox-followup",
                                                 // P20: 派活同族 —— per-turn 轴（只挂 main 那一轮）,
                                                 // 面板那个 enabled 开关碰不到它。
                                                 "mangox-delegate",
                                                 // P21: 生图。它真正的开关在 **设置 → 音频**
                                                 // （`MiniMaxSettings.imageEnabled` + key 有没有填）,
                                                 // 面板这个开关碰不到它 ⇒ 给开关就是说谎。
                                                 "mangox-image"]

    /// 内置扩展**注册出来的工具名**, 按扩展名查 —— 面板在那一行下面展开它们。
    ///
    /// ⚠️ **真源跟着源码走**: 这些名字定义在 `PiRpcTransport` 里那段扩展 TS 的**旁边**
    /// (`dreamToolNames` / `webSearchToolNames`), 这里只是"按名字查"的入口。加第二个内置扩展时,
    /// 在那边加常量、在这里登记一行 —— 漏登记 ⇒ 它跑过一次(磁盘有文件)后就不再展开工具名, 且**零红灯**。
    ///
    /// ⚠️ 这里的"builtIn"说的是**源码内嵌在 App 里**（相对于用户导入的第三方扩展）——
    /// 与 `builtInNames`（不可删除）一致, 但**与 `unswitchableNames`（不可停用）无关**:
    /// `mangox-web-search` 在两张名单里的位置**故意不同**（可删除=否, 可停用=是）。
    static let builtInToolNames: [String: [String]] = [
        "mangox-dream": PiRpcTransport.dreamToolNames,
        "mangox-web-search": PiRpcTransport.webSearchToolNames,
        // computer 那四个名字由 helper 侧的执行面决定 (`computerToolNames`), 与内嵌 TS 同源同改;
        // 漏登记只有一处后果 —— 它跑过一次(磁盘有文件)之后那一行不再展开工具名, **零红灯**。
        "mangox-computer": PiRpcTransport.computerToolNames,
        "mangox-feishu-attach": PiRpcTransport.attachToolNames,
        "mangox-followup": PiRpcTransport.followUpToolNames,
        // P20 (2026-11-24): 派活 —— 只有 main 的那一轮挂（worker 结构上没有这个工具）。
        "mangox-delegate": PiRpcTransport.delegateToolNames,
        // P21 (2026-12-01): 生图 —— 只有一个工具，名字由 `imageToolNames` 定死。
        "mangox-image": PiRpcTransport.imageToolNames,
    ]

    /// 内置扩展里**按需挂载**的那几个。不在这张名单里的内置 = **恒挂**（approval 就是）。
    ///
    /// 判据 = "挂不挂由**这一轮是什么轮**决定"（dream 的 fire / 飞书轮 / 归任务的一轮），
    /// 与 computer 那种"由设置页作用域决定"不同类（它的挂载期限是几个小时，不是一轮）。
    static let builtInOnDemand: Set<String> = ["mangox-dream", "mangox-feishu-attach",
                                              "mangox-followup", "mangox-delegate"]

    /// 这一项当前**挂不上**的原因（nil = 正常）。判据必须是**产品能回答的**问题 ——
    /// 用户的选择（"我就是不想开"）走停用态, 不在这里。
    ///
    /// ⚠️ 有值时面板 **不给启停开关**（给了就是"你能开", 而那是个谎）, 改挂一颗说明胶囊、
    /// 文案在 View 侧（出数据不出文案）。加第二档时 `ExtensionsView.trailingBadge` 那个
    /// 分支必须跟着长 —— 漏掉不会有红灯（`switch` 之外还有 `else`）。
    enum BlockedReason: String {
        /// P10.1b: 自建联网搜索扩展没配博查 API Key。挂上它也**必然每次调用都回"未启用"**,
        /// 所以干脆不挂 —— 这是"能由产品回答的问题不要拿去问用户"那条的正面应用。
        case needsBochaKey

        /// 2026-12-03: DeepSeek 联网扩展没配 DeepSeek 搜索 Key。与 `.needsBochaKey` 同一条判据,
        /// 但**是另一把钥匙**（两条独立的配置）⇒ 必须是独立一档: 合成一个"未配置 Key"
        /// 会让配了博查的人看到"你去补博查"，而真正缺的是 DeepSeek 那一条。
        case needsDeepSeekWebKey

        /// P21: 生图扩展没配 MiniMax 能力 key。与 `.needsBochaKey` 同一条判据，
        /// 但**去的地方不同**（设置 → 音频），所以必须是独立一档：合成一个
        /// "未配置 Key" 会让用户去错的页面里找。
        case needsMiniMaxKey

        /// P21: 用户在**设置 → 音频**里把「图像生成」关掉了。
        ///
        /// ⚠️ 与上面两档的区别：那两档是"你还缺一步"，这一档是"你自己说不要"。
        /// 分成独立 case 是为了胶囊能说对话 —— 关掉的人不需要被告知"去补 Key"。
        /// ⚠️ 它是 `BlockedReason` 而不是"停用态"（`disabledExtensionPaths`）:
        ///    真正的开关不在这张面板上（见 `unswitchableNames`），用停用态表达就等于
        ///    "面板说关着、设置页说开着"，两个真源。
        case imageGenOff
    }

    /// 非 nil = 这一项挂不上（原因见 `BlockedReason`）⇒ `enabled` 会被强制压成 false。
    var blockedReason: BlockedReason? = nil
}
