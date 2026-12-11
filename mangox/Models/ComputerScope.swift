//
//  ComputerScope.swift
//  P18 批 1: computer use 的**作用域**判据 —— 纯函数, 不 import ApplicationServices。
//
//  两层模型 (P18 §03 改动四; 2026-10-28 boss 拍板):
//    · **App 面** = 谁能进 —— **默认全给**, 用户逐个排除 (落库只存"改过的那些");
//    · **动作面** = 进去能做什么 —— read / act / none, 由 App 类别给默认值。
//
//  ⚠️ 为什么类别**不决定准入**: 拿 App 类别去代理"危险", 挡的是名字不是行为 ——
//     改个名的同类 App 照样过, 被挡住的却是"帮我把那个密码填进去"这种高频正事。
//     所以类别只影响**默认面**; "不能替你按付款"那条靠动作面, 不靠名单 (见 §03 改动七)。
//

import Foundation

/// 动作面。`none` = 连读都不碰; `read` = 只看不动; `act` = 可读可动。
///
/// `rawValue` 小写: 它是**落库串**(`computer_scope_overrides.face`), 改名要有数据迁移。
enum ComputerFace: String, Codable, CaseIterable {
    case none
    case read
    case act
}

/// App 的分类 —— **只用来给默认面**, 不做准入。
///
/// ⚠️ 判据是"这个 App 里的值一旦进上下文就不可挽回", 不是"这个 App 危不危险":
///   密码管理器/钥匙串的值、钱包/支付窗口的余额与卡号, 漏一次就是漏了;
///   至于"能不能在它里面点按钮", 那是动作面的事。
enum ComputerAppClass: String, Codable, CaseIterable {
    case normal
    case credential
}

// ⚠️ 本文件与 `AXSnapshot.swift` / `ComputerRedline.swift` **同时编进 App 与 helper 两个
//    target** ⇒ 只许 `import Foundation`, 不许出现 `L()` / SwiftUI / AppKit。
//    展示文案归展示层: `displayName` 这类属性要放在 UI 那一侧。
//    (实测: 这里写 `L()` 会让 helper target 直接编不过 —— 它不编译 `AppLanguage.swift`。)

/// 用户对某个 App 的面覆盖。
///
/// 落库**只存改过的行**(没出现的 App 走类别默认) ⇒ 以后新增 App 不需要迁移,
/// 也不会出现"库里躺着一堆去年生成、现在没人认的默认值"。
struct ComputerScopeOverride: Equatable, Codable {
    var bundleId: String
    var face: ComputerFace
    /// 把 `credential` 类的面**提到 act** 必须显式置真。
    ///
    /// 默认关的原因不是"不许", 是**默认值要说实话**: 设置页里那一栏长什么样,
    /// 用户没动过它, 它就该表现得像没动过 —— 而不是"你昨天点开过这个 App 就永久开了"。
    var explicitCredentialAct: Bool = false
}

/// 作用域的**唯一**判据入口。调用点不许再写一遍 `face == .act`。
enum ComputerScope {

    /// 类别默认面。`credential` ⇒ 只读; 其余 ⇒ 可动。
    static func defaultFace(for cls: ComputerAppClass) -> ComputerFace {
        switch cls {
        case .credential: return .read
        case .normal:     return .act
        }
    }

    /// 解析某个 App 最终的面。
    ///
    /// 顺序: 类别默认 → 同 `bundleId` 的**最后一条**覆盖(后写覆盖前写, 与"设置页改一次写一行"一致)。
    ///
    /// ⚠️ **这一行就是"act 面恒关"的全部实现**: `credential` 类即使写了 `face = .act`,
    ///   没带 `explicitCredentialAct` 也按默认面算。别在调用点再写一遍 —— 两处判就是两处会漂。
    static func resolvedFace(bundleId: String,
                             appClass: ComputerAppClass,
                             overrides: [ComputerScopeOverride]) -> ComputerFace {
        let base = defaultFace(for: appClass)
        guard let o = overrides.last(where: { $0.bundleId == bundleId }) else { return base }
        if appClass == .credential, o.face == .act, !o.explicitCredentialAct { return base }
        return o.face
    }

    /// 读得到吗(`read` 与 `act` 都能读)。
    static func allowsRead(_ face: ComputerFace) -> Bool { face != .none }

    /// 能动吗。
    static func allowsAct(_ face: ComputerFace) -> Bool { face == .act }
}

// MARK: - 会话作用域（P1, 2026-12-12）

/// 一次会话的**全部**授权面：读 / 操作 / 图像三条名单 + 四个开关。
///
/// ⚠️ 为什么它得是一个值、而不是 helper 启动时读死的七个字段（P1 的根因）：
///    helper 从"每会话一份进程"改成**全 App 一份常驻**之后，作用域就不再是"进程的属性"了
///    —— N 个会话共用一条 socket，各自的作用域只能**随请求带过来**（令牌 → 作用域）。
///    当年"每会话一份"正是为了让作用域能按会话不同（`takeover` 取档位），
///    而代价是 N 份进程、N 次 TCC、每改一次设置重启一次。令牌把这两件事拆开了。
///
/// ⚠️ 字段名就是**线上键名**（`Codable` 自动合成）：`session_open` 的 JSON 里写的是
///    `{"read":[…],"act":[…],"image":[…],"takeover":false,…}`。改字段名 = 两端一起改。
struct ComputerSessionScope: Codable, Equatable, Sendable {
    /// **碰面**：允许碰的 bundle id —— 也就是"这个 App 我能不能碰"。
    ///
    /// ⚠️ 名字叫 `read` 是历史（它原来是 `MANGOX_COMPUTE_BUNDLES` 那个 env 键），而它的值
    ///    是 **可读 ∪ 视觉**（App 侧传 `ComputerSettings.activeAllowedBundles`），**不是**
    ///    纯"可读"那一档（`activeBundles`）。为什么不能收窄成纯读面 —— 有硬理由：
    ///      · `open` 查的就是这一档（"打开一个 App" 不动 App 里的东西，只勾视觉的人也该能开）;
    ///      · 只勾视觉的 App（微信 AX 恒空）要能 `tap`：tap 的前提是**有一份快照**，
    ///        而快照只能由 `read` 建立 ⇒ 收窄了它连"点一下"都做不到。
    ///    ⇒ 所以别再叫它"读面"（2026-12-11 review 更名）: 判据上的区别是
    ///      **能不能碰**（这一档）与 **能不能动**（`act`）。
    ///    ⚠️ 空 = 一个都不碰（**不是"都碰"**）。
    var read: [String]
    /// 操作面：允许动的 bundle id。空 = 一个都不动。
    var act: [String]
    /// 图像面：允许截图的 bundle id。
    ///
    /// ⚠️ 与 helper 旧口径一致：判据只走 `ComputerShotRule.allowed(bundle:raw:)`，
    ///    而那个函数收的是**原始串**（逗号分隔）—— 这里存数组，拼接在
    ///    `imageRaw` 里现算，两处解析仍然只有一处（见 `ComputerShotRule.allowed`）。
    var image: [String]
    /// "人在动键鼠就让路"。⚠️ 它现在只是"**要就装**"：装上的事件监听不能卸，
    ///    所以是单向的（详见 helper 侧 `session_open` 那段）。
    var takeover: Bool
    /// 允许"认不出元素时按坐标点"。
    var tap: Bool
    /// 允许"往当前焦点写一段字"。
    var type: Bool
    /// 允许"按一串键"。⚠️ 与 `type` 分开，理由见 `ComputerKeysRule` 文件头。
    var keys: Bool

    init(read: [String], act: [String], image: [String] = [], takeover: Bool = false,
         tap: Bool = false, type: Bool = false, keys: Bool = false) {
        // 排序后存 ⇒ 同一批勾选换个顺序就是**同一个作用域**（比较不会假红）。
        self.read = read.sorted()
        self.act = act.sorted()
        self.image = image.sorted()
        self.takeover = takeover
        self.tap = tap
        self.type = type
        self.keys = keys
    }

    /// 空作用域：什么都没开放。**不是"全都行"** —— 与 `read` 的缺省语义同一条纪律。
    static let empty = ComputerSessionScope(read: [], act: [])

    var readSet: Set<String> { Set(read) }
    var actSet: Set<String> { Set(act) }
    /// 图像面的**原始串**（helper 那边 `ComputerShotRule.allowed` 认这个形状）。
    var imageRaw: String { image.joined(separator: ",") }

    /// 碰面 ∪ 图像面 —— 最宽的"能碰"。
    ///
    /// ⚠️ 今天它与 `readSet` **相等**（App 侧传进来的 `read` 已经是并集），所以它是"冗余"的
    ///    —— 但留着它是有意的: 它把"哪一档算碰"这件事写成了**一个可读的名字**，
    ///    将来真要收窄 `read`（只装纯可读），`open` / 候选表这两处**不用跟着改**。
    ///    ⚠️ 反过来说: 谁要用它做"读 AX 文本"的判据，先想清楚 —— 它比 `readSet` 宽。
    var readableOrVisible: Set<String> { readSet.union(image) }
}

/// 令牌 → 作用域 的登记表。**纯数据 + 纯判据**：helper 持一份（外面加锁），冒烟能一条条断言。
///
/// ⚠️ 为什么要这一层而不是 helper 里一个 `[String: Scope]`: 判据（未登记就拒 / 空令牌就拒 /
///    上限到了就拒）是**安全边界**，它们必须能在冒烟里造出反例 —— 而 `ComputerServer`
///    整个文件不参与冒烟编译（见 `run.sh` 的 `SRC`）。
struct ComputerSessionRegistry {
    /// 同时在册的会话上限。
    ///
    /// ⚠️ 有上限而不是无限长：helper 现在是**常驻**的（App 退出才收），而会话令牌是
    ///    App 每 spawn 一次生成一个。漏一个 `close` 就会攒一条到 App 退出 —— 那时
    ///    这份表就成了"一堆已经没人用的旧作用域"，而它是**授权**表，留着比丢了危险。
    ///    满了**拒新的**，不挤掉旧的：挤掉一个还在跑的会话，等于它下一次调用突然全拒。
    static let maxSessions = 24

    private(set) var scopes: [String: ComputerSessionScope] = [:]

    var count: Int { scopes.count }

    /// 登记（或**更新**）一个令牌的作用域。`false` = 拒（空令牌 / 表满）。
    ///
    /// ⚠️ 同一令牌再登记 = **更新**，不是"新增一个"。这正是"改设置不必重启 helper"的落点：
    ///    作用域不再是进程启动时定死的，换一份就是一次 `session_open`。
    @discardableResult
    mutating func open(token: String, scope: ComputerSessionScope) -> Bool {
        let t = key(token)
        guard !t.isEmpty else { return false }
        if scopes[t] == nil, scopes.count >= Self.maxSessions { return false }
        scopes[t] = scope
        return true
    }

    /// 注销。幂等 —— 没登记过也算成功（会话收尾时不该还要先问"我在不在册"）。
    mutating func close(token: String) {
        scopes.removeValue(forKey: key(token))
    }

    /// 取作用域。**`nil` = 这个令牌没登记过 ⇒ 调用方一律拒**（永不回落到"某个全局作用域"）。
    ///
    /// ⚠️ 这条 `nil` 是 P1 的安全边界：helper 常驻之后，"哪个进程在跟它说话"不再能推出
    ///    "它该看到什么"。唯一的答案就在这张表里，取不到就没有授权。
    func scope(for token: String) -> ComputerSessionScope? {
        scopes[key(token)]
    }

    /// 令牌的**唯一**归一化口子。
    ///
    /// ⚠️ 三处必须走同一个（2026-12-11 review）: 只归一化 `open` 的话，一条带空白/换行的
    ///    令牌会呈现出"登记进去了、取不到（fail closed，安全）、**也撤不掉**"——
    ///    最后那条会往 `maxSessions` 里漏一条到 App 退出，而它是授权表。
    ///    今天令牌是 `s-<UUID>`，撞不上；但这属于"结构上必然漏一个"，不该靠运气。
    private func key(_ token: String) -> String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `computer_read(app: …)` 里那个"app"怎么落到**某个进程**上 —— 纯函数, 候选表由调用方给
/// (helper 侧传"作用域内正在跑的那些", 所以选不中的那一半根本不出现在表里)。
///
/// ⚠️ 为什么不让模型直接给 pid: 它给不出。pid 是本机此刻的事实, 模型只知道 App 名字,
///    让它先问一遍进程表再来 ⇒ 多一轮往返, 而且问到的答案**立刻过期**。
///    分工 = **指认归模型(它知道要读谁), 定位归本机(它知道谁在跑)**。
enum ComputerTarget {

    struct Candidate: Equatable {
        let bundle: String
        let name: String
        let pid: Int32
    }

    /// 系统报的"这个 App 正在跑" —— 只留判据要用的三样。
    ///
    /// ⚠️ 为什么要这个中间类型: "谁在跑"是**本机事实**, 取它的那几个 API 有坑(见
    ///    `ComputerServer.runningApp` 的注释: `NSWorkspace.runningApplications` 在没有
    ///    run loop 的进程里会定格在首次查询那一刻)。把它挡在入参上, 剩下的筛选/排序/认名
    ///    就是纯函数, 冒烟能一条条断言, 不用连系统。
    struct Running: Equatable {
        let bundle: String
        let name: String
        let pid: Int32
    }

    /// 作用域内的候选表: **名单 ∩ 正在跑**。
    ///
    /// 按 `bundle` 排序 ⇒ 回执里"能读的: A / B"这个顺序是稳定的(不随进程表顺序漂)。
    /// `pid <= 0` 的丢弃 —— App 已退出但还留在列表里时 pid 是 -1, 那个 pid 读不到任何东西。
    static func candidates(inScope bundles: Set<String>, running: [Running]) -> [Candidate] {
        guard !bundles.isEmpty else { return [] }
        return bundles.sorted().compactMap { bundle in
            guard let r = running.first(where: { $0.bundle == bundle }), r.pid > 0 else { return nil }
            return Candidate(bundle: r.bundle, name: r.name, pid: r.pid)
        }
    }

    /// `computer_open` 该走哪条路 —— 判据在这里, 执行在 helper。
    enum OpenPlan: Equatable {
        /// 已经在跑 ⇒ **只切前台**(有些 App 被再 launch 会开出第二个窗口)。
        case activate(Candidate)
        /// 名单里有、包也在, 但没在跑 ⇒ 启动它。
        case launch(Candidate)
        /// 名单里没有(或本机没装)。
        case notInScope
    }

    /// 三个分支的判据。`installed` = 名单里装了的那份(**不管在不在跑**), `running` = 在跑的。
    ///
    /// ⚠️ 为什么不把"在不在跑"写在这里查: 见 `Running` 上那段 —— 取得对那一步必须
    ///    现问系统, 而"问对了之后怎么判"是纯的。
    static func openPlan(query: String,
                         installed: [Candidate],
                         running: [Running]) -> OpenPlan {
        guard let hit = pick(query: query, in: installed) else { return .notInScope }
        guard let r = running.first(where: { $0.bundle == hit.bundle }) else { return .launch(hit) }
        return .activate(Candidate(bundle: hit.bundle, name: hit.name, pid: r.pid))
    }

    /// 从候选里挑出 `query` 指的那一个。
    ///
    /// ⚠️ **空 query ⇒ nil**(不是"随便挑一个")。空表示"当前前台", 而前台是谁
    /// **不是候选表能回答的问题** —— 它取决于此刻谁在最前面, 由调用方用
    /// `NSWorkspace.frontmostApplication` 解决。在这里猜 ⇒ 模型以为读到了它要的那个。
    ///
    /// 优先级: bundle 全等 › bundle 忽略大小写 › **bundle 末段全等** › 名字全等(忽略大小写)
    ///         › 名字包含。
    /// ⚠️ "包含"必须放最后: `Safari` 也命中 `Safari Technology Preview`, 只有没有精确
    ///    匹配时才退到它 —— 否则 `Mail` 会先撞上 `MailMate`, 读错还零报错。
    ///
    /// ⚠️ **bundle 末段**(`com.apple.calculator` → `calculator`)这一档是 2026-10-29 补的:
    ///    系统 App 的**显示名是本地化的**, 中文机器上叫「计算器」/「访达」/「邮件」, 而模型
    ///    手里最稳的那个名字是英文(bundle id 的末段)。少了这一档, 模型给 `Calculator` 在中文
    ///    机器上**一个都选不中**, 回执还说"它没在跑, 或者不在名单里"(2026-10-29 实测)。
    ///    排序放在**名字全等之前**: bundle id 是不随语言变的标识, 显示名会被本地化 ——
    ///    两个都命中时, 认标识比认标签可靠。
    static func pick(query: String, in candidates: [Candidate]) -> Candidate? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let lower = q.lowercased()
        if let hit = candidates.first(where: { $0.bundle == q }) { return hit }
        if let hit = candidates.first(where: { $0.bundle.lowercased() == lower }) { return hit }
        if let hit = candidates.first(where: { lastSegment(of: $0.bundle).lowercased() == lower }) {
            return hit
        }
        if let hit = candidates.first(where: { $0.name.lowercased() == lower }) { return hit }
        return candidates.first(where: { $0.name.lowercased().contains(lower) })
    }

    /// bundle id 的末段 —— `com.apple.calculator` → `calculator`。没有点 ⇒ 原样返回。
    ///
    /// ⚠️ 只切**最后一个点**: 用它去认 App 时(`pick`), 前几段是反写域名, 对不上用户说的名字。
    static func lastSegment(of bundle: String) -> String {
        guard let dot = bundle.lastIndex(of: ".") else { return bundle }
        return String(bundle[bundle.index(after: dot)...])
    }
}
