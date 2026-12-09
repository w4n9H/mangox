//
//  ChatView.swift
//  Middle column: scrolling message list + composer.
//

import SwiftUI

// MARK: - P9-#9 滚动探针 key (内容底距视口底 <140pt = 跟随区, 上滑阅读不拽回)

private struct ChatContentBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - 「滚到底」的节拍计划

/// 「滚到底」的**节拍**（秒，相对提交那一拍）—— 第一拍立刻落，后面几拍是**复核**。
///
/// 为什么必须多于一拍（2026-10-21 实测，`/tmp/blank-probe`：真 `ChatView` + 794 事件的真实会话 +
/// 一个"收到 prompt 就沉默"的 transport，逐帧取 `CGWindowListCreateImage` 的像素分布）：
///
/// - `scrollTo(anchor: .bottom)` 的目标位置是按 `LazyVStack` 的**估算**文档高算的。同一份数据
///   实测读出过 **32,547** 和 **68,924**（≈2 倍）两种值，**6 次里 5 次是翻倍那个**。
/// - 翻倍那几次，跟随落地的那几帧视口**什么都没画**：像素 **100% 纯底色 / 0% 墨迹**（整片白），
///   而滚动条在轨道底 —— 正是 boss 报的「回车后整个对话区白掉」（10-20 他那张截图的实测
///   底色 247 / 最暗 224 也是同一件事，当时被我读成"这块视图一帧都没画"）。
/// - 紧跟一拍（哪怕还是同一个 `scrollTo`）就会重排一遍，内容立刻回来
///   （实测 +0.05s 全白 → +0.08s 恢复）。⇒ **"落一次就算完" 是错的，落完必须复核**。
///   0.1.27 只补了一拍、而且挂在补间结束回调上（那时布局还没落定），所以白屏照旧。
///
/// ⚠️ 别退回 `withAnimation`：补间的中间态按**动画插值**的布局算，实测落点差 100~260pt，
///    且"动画结束"≠"布局落定"（复核等于白做）。瞬移 + 复核实测落点误差 **0.0pt**（改前 118~189pt）。
///
/// ⚠️ 独立成类型是为了**能被冒烟断言**（`CaseFollowBeats`）：退回 `[0]` 就是白屏会一直亮着。
enum ChatFollowBeats {
    static let plan: [Double] = [0, 0.04, 0.12, 0.30]
}

/// 跟随的**看门狗**：四拍打完还不贴底，就按退避把同一个动作再发几次（2026-11-25）。
///
/// ── 为什么需要它 ─────────────────────────────────────────────────────────────
/// `ChatFollowBeats` 到 **0.30 秒**就收手，而现场那三段空白正好落在"读数不可信"的窗口里：
/// `~/.mangox/log/mangox-20261125-155126.log` 里 `doc` 被量成 **158 / 453 / 1892**
/// （40 条消息的会话真实高度是 8000+），随后要 **7.4 / 13.6 / 22.6 秒**才出现可信读数。
/// 0.30 秒的节拍必然在那个窗口里放弃 ⇒ 视口停在空白，**自己不会好**。
///
/// 关键证据：那两次都是**外力**救回来的 —— 切会话走 `switch-conv`、滚轮强制真实布局；
/// 而 `switch-conv` 与 `follow` 走的是**同一条 `scrollToTail`**。
/// ⇒ 所以这里补的**不是新动作**，是"把同一个动作晚一点再发几次"。
///
/// ⚠️ 判据必须能分辨"真的短"和"塌了"：短会话（3 条消息装不满一屏）`doc < vp` 是**正常**的，
///    拿 `doc < vp` 直接判会把每个新会话都追一遍。所以用**本会话见过的最高一档**当基准（`peak`）。
///
/// ── 2026-11-26 复核: 对话区的 html 预览卡会不会把这个修复拆掉 ──────────────────
/// boss 问的。结论：**不会**, 而且三条判据刚好各接住卡带来的一个跳变 —— 但要说清代价与那处窄窗口:
///
/// ① **卡插进来**（这一轮的产物出现在正文下面）: 行高 +430, 而上一拍的 `scrollToTail` 已经落定
///    ⇒ `gap` 又变成 ~400 > 240 ⇒ **② 欠冲**接住, 0.6 秒后补一拍到底。所以"每轮出卡必多一次
///    retry"是设计内行为（`Tune.htmlPreviewCardHeight` 上的注释也写了）。健康态实测 gap p90=172,
///    400 是它的两倍多, 不可能是误判。
/// ② **卡降级**（下一轮来时, 上一轮的卡从 430 塌成 30 的行头）: 文档矮 400, 而 `peak` 不清零
///    ⇒ ① 的比值判据会**变敏感**。量化: 降幅固定 ~400, 要 `doc < peak/2` 才误判 ⇒ 得
///    `doc_before < 800pt` 才发生 —— 也就是"刚出第一张卡、正文很短"的那种会话。**后果无害**:
///    那一刻用户刚按回车, 本来就该贴底; 多追一拍的落点就是底。**故意不修**: 要修就得让
///    `peak` 感知"这个下降是有来源的", 然后把卡的账也算进基准 —— 那会削弱①对真塌陷的灵敏度,
///    拿一条救命的判据换一次无害的多余追拍, 不划算。
/// ③ **`peak` 被抬高 400** ⇒ ① 的阈值跟着抬 200 ⇒ 方向是**更不敏感**（会漏报、不会误报）。
///    真塌陷的量级是 453 vs 2162（差 4.7 倍）, 抬 200 不影响它触发。
/// ④ **LazyVStack 的估算失真**——白屏真正的根因（见 `ChatFoldRule` 注释里 `32,389 → 93,333`
///    那份实测）—— **被卡的高度写死挡在门外**。行高确定, 估算就不会失真。这条是本轮评估里
///    唯一"一旦破了就会复发"的点, 所以 `Tune.htmlPreviewCardHeight` 上写死"不许自适应"。
enum ChatFollowWatchdog {
    /// 退避节拍（秒）。首拍 0.6 起 —— 四拍已铺到 0.30，别和它们叠在一起。
    static let retryPlan: [Double] = [0.6, 1.2, 2.4, 4.0, 6.0]

    /// 健康跟随的欠冲上限。实测 p50 = **98** / p90 = **172**（同一份日志）。
    ///
    /// ⚠️ 这个数与**两张产物卡的高度**之间的关系是**有意**的: 卡插进来时那一下的 `gap`
    ///    约等于卡高，`gap > healthyGap` 才会被「欠冲」那条接住并补一拍到底。
    ///    ⇒ 要求 `min(htmlPreviewCardHeight, imageCardHeight) > healthyGap`。
    ///    2026-12-01: 图片卡从 400 降到 **240**（视觉太大），原来 240 的阈值正好卡在边界上
    ///    （`240 > 240` 是假 ⇒ 不再接住），所以这里同步降到 **200**。
    ///    200 仍高于实测 p90 的 172，留 28pt 余量；健康态不会误触发。
    ///    ⚠️ 改任何一张卡的高度，都要先看这一条。
    static let healthyGap: CGFloat = 200

    /// 读一次数，回答"要不要再追"。
    /// - Parameters:
    ///   - `peak`: 本会话见过的最高 `doc`（换会话 / 消息变少时清零）。
    static func needsRetry(doc: CGFloat, vp: CGFloat, gap: CGFloat,
                           bottom: CGFloat, probeAgeMs: Double?, peak: CGFloat) -> Bool {
        guard vp > 0, doc > 0 else { return false }
        // ① 文档塌陷：比本会话见过的最高一档还矮一半 ⇒ 行在重新实例化，这个 `doc` 不可信。
        //    （2026-11-25 实测 453 vs peak 2162、158 vs peak 8000+；`bottom` 也跟着缩到一行高，
        //      所以内容底探针**也**不能用来反驳它 —— 两个读数一起错。）
        if peak > vp, doc < peak * 0.5 { return true }
        // ② 欠冲超过半屏。流式期正常 lag 不会到 240（p90 = 172），到了就是没贴住。
        if gap > healthyGap { return true }
        // ③ 越界：文档比视口长，而**新鲜**的探针说内容底落在视口上半截。
        //    实测那一拍 `bottom=438 / vp=754`（健康态 666）⇒ 视口底部 316pt 没有内容。
        if doc > vp, let age = probeAgeMs, age < 1500, bottom > 0, bottom < vp * 0.75 { return true }
        // ④ 探针**一次都没报过**（`probeAgeMs == nil`），而文档明明比视口长
        //    ⇒ 视口整个落在懒栈还没实例化的那一段（内容底探针根本不在渲染范围里）。
        //
        // 2026-11-27 现场（`mangox-20261127-092811.log`，1023 条消息的开屏）：
        //   `msgs=1023 mat=1` → 四拍全 `bottom=0 age=na` → `retry step=0 gap=3107` →
        //   重试滚到 `gap=0` → `.settle gap=0` **判绿收手**，而屏幕整块是底色。
        //   ①②③ 全部接不住它：
        //     ① `doc == peak`（40192），不塌；
        //     ② `gap` 确实一度 3107 > 240 触发过，但重试落到的是**估算文档的底**，
        //        于是 `gap` 归零 —— 一个拿自己算出来的数证明自己贴底的闭环；
        //     ③ 的前置就是 `bottom > 0`，恰好把"从没报过"排除在外。
        //   ⇒ 结果是"永不自我纠正"，用户只能靠切会话/滚轮那种外力救回来。
        //
        // ⚠️ 判"从没报过"用 `probeAgeMs == nil`，**不用 `bottom == 0`**。
        //    两者在今天等价（`handleContentBottom` 对 `bottomY <= 0` 直接 return ⇒ 0 从不记账，
        //    所以 `bottom == 0` 只可能是初值），但等价是**巧合**不是契约：`0` 是"没写过"的
        //    副作用值，而 `nil` 是明写的"从没报过"。哪天初值换个数、或者允许记 0，
        //    `bottom == 0` 就悄悄变成另一个意思，这条判据跟着哑掉且没有任何红灯。
        // ⚠️ 别把它并进 ③ —— ③ 要求探针**新鲜**，这里要求探针**不存在**，前提正好相反；
        //    合并就得在 ③ 里开一个 `age == nil` 的岔路，读的人会以为它们是同一件事。
        if doc > vp, probeAgeMs == nil { return true }
        return false
    }
}

/// 尾块实体化的**账本** —— 只记录“真的已经滚过去量过”的那个块。
///
/// ⚠️ 候选与消费必须拆成两步：`candidate` 只回答“这一拍该不该先锚真实行”，
///    `confirm` 才记账。写成一件事（先记账再问 veto）就会出现：
///    用户上滑时跟随被否决，账上却已记“量过” ⇒ 之后点「回到最新」跳过实体化，
///    重新落进 `LazyVStack` 的估算高度 = 白屏。
/// ⚠️ 必须是**引用类型**：账本只在滚动闭包里读写，body 从不读它。
///    写成 `@State struct` 时每次记账都会让整个 ChatView 失效一次（B 批要消掉的就是这笔）。
final class ChatTailLedger {
    private(set) var lastMaterialized: AnyHashable?

    func candidate(_ target: AnyHashable?, allowed: Bool) -> AnyHashable? {
        guard allowed, let target, target != lastMaterialized else { return nil }
        return target
    }

    func confirm(_ target: AnyHashable) {
        lastMaterialized = target
    }
}

// MARK: - 折叠时机

/// 一组的工具行**什么时候**折成一行收据 —— 纯函数，判据只住这里。
///
/// 折叠的触发本来是"后面又出现了一组"，也就是**用户回车的那一刻**。0.1.28 起把这一拍
/// 让开：最后一组还是**光秃秃一条用户消息**（首 token 还没回来）时，上一组先保持展开。
/// 两个理由（实测见 `/tmp/blank-probe`，`--w=760 --noforce`）：
///
/// ① 体感：折叠 = 把用户刚读完的那份答案当场收走，而他一回车正要拿新问题和旧答案对照。
/// ② 白屏：折叠与"插入一条新用户消息"落在**同一拍**时，内容高度骤降，而同一拍的
///    `scrollTo(anchor: .bottom)` 正拿 `LazyVStack` 的**估算**文档高定位 —— 估算当场放大
///    到 3 倍（实测 `documentView` 32,389 → 93,333），视口落到内容之外，整屏只剩底色
///    （像素：主色 #EEEEEE 95~100%、暗像素 0.00%、底空 538.5pt = 整个视口）。窄栏下不复原。
///    把折叠推迟到"第一段正文回来"那一拍，同样的滚动就落得稳（实测 10 次 0 白屏，
///    旧行为 4 次里 2 次白）。
///
/// ⚠️ 独立成类型是为了**能被冒烟断言**（`CaseFoldRule`）：判据散在 `projectedBlocks` 里
///    就只能靠像素探针守，而探针不进仓库。
enum ChatFoldRule {
    /// - Parameters:
    ///   - index: 组下标（0 起）
    ///   - count: 组总数
    ///   - tailIsLoneUserRow: 最后一组是不是**只有一条** `.user` 消息（还没长出任何回答）
    static func keepOpen(index: Int, count: Int, tailIsLoneUserRow: Bool) -> Bool {
        if index == count - 1 { return true }                       // 最后一组永不折叠
        if tailIsLoneUserRow && index == count - 2 { return true }  // 等回答那一拍：上一组也先原样
        return false
    }
}

/// 这一轮的**尾巴**（图卡 / html 卡 / 操作栏 + 账单）该不该从正文下面挪到组末 —— 纯函数，
/// 判据只住这里（同 `ChatFoldRule` 的理由：散在投影里就只能靠像素探针守，而探针不进仓库）。
///
/// 触发条件（2026-12-02 boss 截图）：**这一轮以工具卡收尾** —— 模型在最后一次工具调用之后
/// 再没说过一句话。额度用完、回合被掐断都长这样，但它跟额度**无关**：任何"工具收尾"的轮
/// 都会中招（那天只是额度用完让它没能再开口）。
///
/// 中招时的样子：正文在中间，而尾巴全挂在"最后一段正文"下面 ⇒ 5 次 `imageGen` 排在
/// 「复制/分享 · 00:40 · 5 次调用」**下面**，操作栏夹在整轮中间 —— 读起来像"答案讲完了，
/// 然后又冒出东西"。
enum ChatTailRule {
    /// - Parameters:
    ///   - hostId: 尾巴的宿主（组内最后一段 assistant 正文）；nil = 这一组没有正文 ⇒ 没有尾巴
    ///   - lastId: 组内**最后一条**消息
    ///   - 后两个参数与账单同一套判据（`isLastGroup` / `store.isStreaming`）
    static func shouldMoveTail(hostId: UUID?, lastId: UUID?,
                               isLastGroup: Bool, turnRunning: Bool) -> Bool {
        guard let hostId, let lastId else { return false }
        // 组末就是那段正文 ⇒ 原地不动（这是绝大多数轮：正文收尾 —— 形态必须与改前一致）
        guard hostId != lastId else { return false }
        // 还没落定 ⇒ 先别动。流式期间挪，操作栏会在正文与工具行之间来回跳，
        // 而收尾正文一到它又跳回去 —— 那比错位更难读。
        if isLastGroup && turnRunning { return false }
        return true
    }
}

/// 内容底读数的**引用盒子** —— 语义见 `ChatView.lastBottomY` 上那段注释。
///
/// 判据: 改这里的字段**不许**让视图失效 ⇒ 必须是 class（引用语义）。
/// 换成 struct 也行不通: `@State` 存 struct 时改字段走的是 `wrappedValue` 的 setter,
/// 照样每帧标记失效 —— 那正是要被修掉的那件事。
final class BottomYBox {
    var value: CGFloat = 0
}

/// 非视觉标量的通用引用盒子 —— 同 `BottomYBox` 的判据：body 不读、只给闭包读写，
/// 就不该用 `@State` 的 struct 去做（一次赋值 = 一次全量 body 失效）。
final class RefBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

struct ChatView: View {
    @ObservedObject var store: ChatStore
    @State private var viewportHeight: CGFloat = 0
    /// 最近一次内容底读数 —— 视口高**后到**时靠它重判（见 `refreshViewport`），否则判据会停在错的档上。
    ///
    /// ⚠️ **它必须是引用盒子，不能是 `@State CGFloat`**（2026-10-29 boss「读 safari 的那个会话
    ///    往上拉卡顿严重」）。理由是 `contentBottomY` 的定义：**内容底相对视口顶**的 y ——
    ///    滚动时它**每帧都在变**，而 `onPreferenceChange` 每帧都会调 `handleContentBottom`。
    ///    写成 `@State` ⇒ 每滚一帧就写一次状态 ⇒ SwiftUI 每帧重算整个 body
    ///    （`projectedChat` 单独计时 < 5ms，再加全部可见行重建）⇒ 内容越重掉帧越狠。
    ///    而它**只在 `refreshViewport` 里被读一次**，body 从不读 ⇒ 完全不需要参与重绘。
    ///    盒子改的是引用内部的字段，不动 `@State` 本身 ⇒ 值一模一样，但视图不再失效。
    @State private var lastBottomY = BottomYBox()
    @State private var nearBottom = true   // 初始视为在底部 (初屏定位 = scrollContent 的 onAppear)
    /// 自动滚动同帧合并标记: 流式期同帧多个 chunk 只调度一次滚动 (防 "update multiple times per frame")。
    ///
    /// ⚠️ 引用盒子：每次 chunk 翻转两次，写成 `@State Bool` 就是**每个 chunk 多两次全量 body**。
    @State private var scrollScheduled = RefBox(false)

    /// 「这一拍跟随」的代号 —— 只为一件事：**复核拍判断有没有更新的一次跟随插进来**。
    /// 同样只给闭包读写 ⇒ 引用盒子；`@State` 只负责持有对象生命周期。
    @State private var followEpoch = RefBox(0)

    /// 上一次看到的尾消息 id（只为了判断"刚提交了一条用户消息"）。
    ///
    /// ⚠️ 以前这个判断直接比较 `old/new: [ChatMessage]`，流式每 chunk 深比全部历史。
    ///    现在由 `messagesRevision` 触发，这里只留一个 UUID ⇒ 与历史长度无关。
    @State private var lastTailID = RefBox<UUID?>(nil)

    /// **上一次真的滚过去量过的尾块** —— 判据是"尾块 id 变了没有"，不是"要不要量"的开关。
    ///
    /// ⚠️ 0.1.30 第一版把「先锚最后一块」写成**每一拍无条件**：流式期每来一个 token 都走一次
    ///    跟随 ⇒ 每 token 先锚**最后一行**（落点离真底差 `chatVPadding 18 + 块距 10` = 28pt）、
    ///    再锚哨兵 ⇒ 内容在两个位置之间来回弹 ⇒ **整片对话区在闪**（boss：「模型回复的时候刷屏」）。
    /// ⚠️ 第二版改成"只在初屏 / 换会话时量一次"的布尔开关 ⇒ **回车后白屏**（boss 当天报）：
    ///    提交那一刻尾块换了（多了一条用户消息），文档高又变成估的了，可开关早就 false
    ///    ⇒ 只锚哨兵 ⇒ 落进"估算出来的空尾"。
    /// ⇒ 判据只能是**尾块身份**：静止态下 id 变了就量一次（初屏 / 换会话 / 回车），
    ///    id 没变就直接锚哨兵。流式期另走一支（锚 `streamingAnchor`，见那里）——
    ///    因为流式期尾行本身在长高、懒栈不肯量它，锚哨兵吃的是总量估算（实测虚高 9018pt = 白屏）。
    ///
    /// ⚠️ **记账必须发生在滚动真正执行之后**（见 `ChatTailLedger`）：2026-11-04 评审发现
    ///    旧写法在 veto 之前就记账 ⇒ 用户上滑时那一拍被拒，之后「回到最新」反而跳过实体化。
    /// ⚠️ 类型本身是 class ⇒ 记账不再触发 body；`@State` 只负责持有它。
    @State private var tailLedger = ChatTailLedger()

    /// 底层滚动量（`contentOffset.y` / 文档高 / 视口高）—— **白屏定案的唯一硬数据**。
    ///
    /// 为什么非要它：`nearBottom` 和内容底探针都在"**估算的**文档高"上照样成立 ——
    /// 0.1.30 那次实测过 `gap=0` 而画面 0 墨迹（估算 22263 / 真实 13245）。
    /// 只有 `contentOffset + contentSize + visibleRect` 这三个数能分清过冲和欠冲。
    @State private var scrollMetrics = ChatScrollMetrics()

    /// 诊断日志: "被 `nearBottom` 拦掉"这件事每次只记一行 —— 一段不跟随只算一次，
    /// 直到 `nearBottom` 重新变 true（否则流式期每个 chunk 都会记一行）。
    @State private var vetoLogged = false

    /// 内容底探针**最后一次报数**的时刻。与 `lastBottomY` 配对，用来读"这个读数有多旧"：
    /// 视口落到内容之外时探针会**不再实例化**（那正是白屏的样子），此时 `bottomY` 停在旧值，
    /// 光看数值分不出"贴底"和"根本听不到" ⇒ 必须有年龄。
    /// ⚠️ 初值是 `nil`（"从没报过"）而不是 `Date.distantPast`：后者算出来的 age 是 2027 年那种
    ///    天文数字，而第一拍恰恰还没量到 —— 那会让 `void` 在**每一次初屏**都谎报一次白屏。
    @State private var lastBottomAt = RefBox<Date?>(nil)

    /// 本会话见过的**最高一档**文档高（看门狗的基准，见 `ChatFollowWatchdog`）。
    /// 换会话、消息变少（压缩 / 清空）时清零 —— 否则"切到一个短会话"会被判成文档塌陷。
    /// ⚠️ 引用盒子：它只在滚动闭包里读写，进 `@State` 本体就会让每次读数都失效一次 body。
    @State private var docPeak = RefBox<CGFloat>(0)

    /// **这一趟跟随什么时候开始的** —— 判"探针有没有在这一趟里报过数"的唯一基准。
    ///
    /// 为什么需要它：`lastBottomAt` 只回答"读数有多旧"，而"旧"在静止态是**正常**的
    /// （没有布局变化，探针本来就不吭声）。真正要分辨的是"这个读数是**上一趟**留下的" ——
    /// 2026-12-08 白屏现场就是它：切换后 `bottom=712` 是前一个会话的内容底，
    /// `age=714ms` 看着"还算新"，四条老判据全被它骗过去。
    /// ⇒ 跟随时序是**事实**（`Date`），不是阈值，别拿 age 猜。
    @State private var followStartedAt = RefBox<Date?>(nil)
    /// 上一次看到的 `messages.count`（只为"变少"那一判定，见上）。
    @State private var lastMsgCount = RefBox(0)

    /// 同帧合并的跟随调度：正在排队的那一次的**意图**（见 `requestFollow`）。
    @State private var pendingOrigin = RefBox("")

    /// 已展开的**工具段**（键 = 段首工具消息 id，见 `ToolRun.id`）。
    ///
    /// ⚠️ 折叠态必须住在这里，**不许住行内 `@State`**：段里每来一条新工具，
    ///    收据那一行的 identity 就变（它的 id 是段首消息 id 之外的成员变化），
    ///    行内 state 会跟着重建 ⇒ 表现为"点开又自己收起"。
    /// ⚠️ 只活在这个视图实例里，**不入库**：换个会话回来一律回到收起态，
    ///    与 `UserMessageFold` / `ThinkingCardView` 的取舍一致（"上次点开过"不该变全局默认）。
    @State private var expandedRuns: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            if let side = store.activeSideChat {
                SideChatBanner(info: side,
                               canJump: store.allConversations.contains { $0.id == side.parent }) {
                    store.selectConversation(side.parent)
                }
            }
            messageList
            ChatBottomBar(store: store)   // P5.0.3: 横幅 + 输入区抽共享组件 (轨迹视图同用)
        }
    }

    // MARK: - P9-#9 滚动判据

    /// 「是否已贴底」的**唯一判据** —— 抽成纯函数是为了**可断言**（冒烟 T-UI 守着它）。
    ///
    /// `contentBottomY` = 内容底相对**视口顶**的 y（`messageBlocks` 末尾那枚探针报的数）。
    /// 2026-10-16 实测它的三个取值（一次性探针，读数见当日 log）：长内容滚到顶 = **内容高**、
    /// 滚到底 = **视口高**、内容不满一屏 = **内容高**。据此「距视口底」= `contentBottomY - viewportHeight`，
    /// 落进 140pt 内才算跟随区。
    ///
    /// ⚠️ **原式 `contentBottomY > viewportHeight - 140` 是写反的**（`>` 应为 `<`、`-140` 应为 `+140`）：
    ///    它对**任何**超出一屏的内容恒为 `true` ⇒ `guard nearBottom` 形同虚设 ⇒ P9-#9 那条
    ///    「上滑阅读不拽回」**一直没有真正生效**（同一处还让"不满一屏"被误判成 `false`）。
    ///    症状是静默的（自动跟随照跑），所以只靠读代码看不出来 —— 这条断言就是为了不让它再翻回去。
    /// ⚠️ `viewportHeight == 0` 的兜底**不是**判"在底部"，是判"还没量到"（首帧）。它曾经是个
    ///    长期谎言：探针挂错位置 ⇒ 视口高恒 0 ⇒ 这一支永远命中 ⇒ `nearBottom` 恒 true。
    ///    现在视口高由 `messageList` 外层 `GeometryReader` 直接赋值，这一支只在首帧成立。
    static func isNearBottom(contentBottomY: CGFloat, viewportHeight: CGFloat) -> Bool {
        viewportHeight == 0 ? true : contentBottomY < viewportHeight + 140
    }

    /// 内容底进入视口底 140pt 内 = 跟随区 (Bool 去重, 不随滚动帧重渲染)。
    private func handleContentBottom(_ bottomY: CGFloat) {
        // ⚠️ 2026-10-19 **这条 guard 是「回到最新」按钮三次不出现的真因**。
        //    探针住在 `messageBlocks` 的 LazyVStack 末尾, 而 LazyVStack 只实例化**可见**行 ——
        //    探针滚出可见区时, 它的 GeometryReader 报 **0**, 不是"内容底在顶部"。
        //    真机日志 (每对都这样, 无一例外):
        //        near=0 bottom=831.4 viewport=642.0   ← 判对了
        //        near=1 bottom=0.0   viewport=642.0   ← 被 0 当场翻回去
        //    前两次修的是判据公式和视口高来源 (方向都对), 全被这个 0 盖掉了。
        //    0 一律当"这一拍没量到", 保留上一次的有效读数 —— 绝不能当坐标用。
        guard bottomY > 0 else { return }
        lastBottomY.value = bottomY
        lastBottomAt.value = Date()   // 诊断日志: 这个读数有多新（见 `logBeat` 的 `age`）
        let v = ChatView.isNearBottom(contentBottomY: bottomY, viewportHeight: viewportHeight)
        if nearBottom != v {
            nearBottom = v   // 等值不写, 防 PreferenceKey 高频触发失效性更新
            if v { vetoLogged = false }
            // 翻转沿才记（探针在滚动时高频触发，逐次记等于把日志写成滚动轨迹）
            Log.scroll("near", ["v": v ? "1" : "0",
                                "bottom": String(format: "%.0f", bottomY),
                                "vp": String(format: "%.0f", viewportHeight)])
        }
    }

    /// 视口高度变了就**用已知的内容底重判一次**。
    ///
    /// ⚠️ 少了这一步就有一个真实的错窗：内容底偏好可能**先于**视口高到达 —— 那时
    ///    `viewportHeight` 还是 0、判据走 `== 0 ? true` 兜底（判"在底部"）。视口高稍后到达，
    ///    但若用户没动、内容也没变，`handleContentBottom` 不会再被触发 ⇒ `nearBottom` 就停在
    ///    那个错的 `true` 上，直到下一次滚动才纠正（症状：「明明在上头看历史，新消息还是把
    ///    你拽回底部」——正是 P9-#9 要禁止的那件事）。
    private func refreshViewport(_ h: CGFloat) {
        guard viewportHeight != h else { return }
        viewportHeight = h
        // 诊断日志: 视口高变化 = 窗口缩放 **或输入卡塌高**（回车后 `draft` 清空会让它矮回去）。
        // 那一下和滚动落在同一帧，是白屏链条里第三个高度突变的来源。
        Log.scroll("viewport", "h", String(format: "%.0f", h))
        if lastBottomY.value > 0 { handleContentBottom(lastBottomY.value) }
    }

    /// ⚠️ 外面这层 `GeometryReader` 是**视口高度的唯一真源**（2026-10-16 上机实测定的）。
    ///    原来把它做成一枚 `.background(...)` 里的 preference 探针：实测 `GeometryReader`
    ///    内部读数**完全正确**（视口高 642/670、内容底 24141 且随滚动变化），但**传到父层恒为 0**
    ///    —— `.background()` / `.overlay()` 是装饰层，其 preference 不并入被装饰视图的 primary
    ///    preference ⇒ `onPreferenceChange` 只收到 `defaultValue`。后果是 `isNearBottom` 一直走
    ///    `viewportHeight == 0 ? true` 的兜底 ⇒ `nearBottom` **恒 true** ⇒ ① 「回到最新」永不出现
    ///    ② P9-#9「上滑阅读不拽回」其实从未生效（0.1.22 只改了判据方向，输入是 0 等于没修）。
    ///    ⇒ 这里**直接赋值、不走 preference**；`ChatViewportHeightKey` 随之整条删掉。
    private var messageList: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                scrollColumn(proxy)
            }
            .onAppear { refreshViewport(outer.size.height) }
            .onChange(of: outer.size.height) { _, h in refreshViewport(h) }
        }
    }

    /// 滚动锚点 —— **自动跟随 / 初屏定位 / "回到最新"按钮共用同一个目标**：
    /// **内容末尾那枚恒实例化的哨兵**（见 `tailAnchor`）。
    ///
    /// ⚠️ 2026-10-23 之前这里取的是「投影后最后一块的 id」（流式期则是 `streaming-tail`），
    ///    那是个**静默失效**的锚点：`LazyVStack` 只实例化**可见**行 ⇒ 初屏时最后一块
    ///    **根本不在视图树里** ⇒ `scrollTo` 只能按**估算**的文档高落点，而且**重复调用不再
    ///    重新锚定**（同一 id 再点一次什么都不发生）。
    ///    实测（真 `ChatView` + 1014 条消息 + 1280×800 窗口，AppKit 侧读 `documentVisibleRect`）：
    ///    落点距真底 **240 / 1947 / 2701 / 2898pt** 不等（同一份代码不同次跑就不一样 ——
    ///    因为文档高在 1.1s 内还在长：39730 → 40503，长的速度取决于哪几行先被实例化），
    ///    而 0.04/0.12/0.30 这三拍**一次都没把它推到底**。
    ///    连锁症状正是 boss 报的那两条：① 打开不在最底 ② 没有「回到最新」按钮 ——
    ///    内容底探针住在最后一块**下面**（末尾 `chatVPadding 18 + 块距 10`），视口够不到它
    ///    就永不实例化 ⇒ 永远不报数 ⇒ `nearBottom` 停在初始的 `true`（那是"还没量到"的兜底）。
    /// ⇒ 现在锚 `tailAnchor`：`scrollContent` 里紧贴内容末尾的 0 高哨兵，**非 lazy ⇒ 恒实例化**。
    ///    同样条件实测 **gap = 0.0pt**（`doc - y - viewport`），探针 0.6s 内即报数。
    ///    教训一句话：**滚到底要锚在一个"此刻一定存在"的视图上**，不能锚在懒加载行的 id 上。
    /// ⚠️ 别把它当成「白屏」（0.1.27，见 `ChatFollowBeats`）的修复 —— 那条是**过冲**（估算翻倍
    ///    ⇒ 视口落到内容之外 ⇒ 整屏纯底色），这条是**欠冲**（估算偏小 ⇒ 差几百到两千多 pt 到底）。
    ///    同源不同向。A/B 实测（真 ChatView + 1014 条消息 + 1280×800，折叠 + 流式 + 再折叠，85 帧）：
    ///    贴底帧 **0 → 80**、最终 gap **264 → 0.0pt**；而越界帧**两边都是 0** ⇒ 白屏这条**没有**被证实治好。
    private var scrollTarget: AnyHashable { Self.tailAnchor }

    /// 内容末尾哨兵的 id —— ⚠️ 必须挂在**恒实例化**的视图上（理由见 `scrollTarget`）。
    static let tailAnchor = "chat-tail-anchor"

    /// 流式指示器（`生成中…`）的 id —— **流式期专用锚点**。
    ///
    /// ⚠️ 它和 `tailAnchor` 不是一回事，也不能互相替代：指示器是 `LazyVStack` 的**孩子**
    ///    （`scrollTo` 会为了它把前面的行实例化出来，落点是真的），哨兵是它的**兄弟**
    ///    （锚它只能吃整条懒栈的总高估算）。实测差 **9018pt**（估算 22263 / 真实 13245）。
    static let streamingAnchor = "chat-streaming-tail"

    /// **先把尾块量出来**的那个锚点 = 投影后最后一块（真实行）。
    ///
    /// ⚠️ 为什么需要两个锚点（2026-10-23 实测，真 `ChatView` + 1014 条消息 + 1280×872，
    ///    `dream → 模型部署测试` 切换后**逐帧取画面**判白）：
    ///    **只锚末尾哨兵会在切换后落进空洞**。因为 `LazyVStack` 只量过可见行，切过来的下一秒
    ///    文档高是**估的**：同一会话实测出现过 **39695 / 49203 / 50599 / 51437** 四种值，
    ///    最大值比真实内容底多了约 **840pt**（≈ 一屏高），而「锚到末尾哨兵」按那个虚高值落点
    ///    ⇒ 视口停真实内容**之下**的空白区 ⇒ **整片白**（画面实测：侧栏正常、消息列 0 墨迹，
    ///    而几何判据 gap=0 竟然成立 —— 所以在虚高文档上 `gap=0` 不代表在白处）。
    ///    ⇒ 顺序换成「**先锚最后一块，再锚哨兵**」：锚一个真实行会把它实例化、把真实高度量出来，
    ///    之后的各拍锚哨兵就落在真底（实测同一个白屏场景：`y=50719 白` → `y=49881 有内容`）。
    private var materializeTarget: AnyHashable? {
        projectedChat.blocks.last.map { AnyHashable($0.id) }
    }

    /// 回到最新 (2026-10-16 boss: "往上翻了记录, 还要再往下翻才能到最底部")。
    /// 出现条件复用 P9-#9 的 `nearBottom`（**修好后的**那个, 见 `isNearBottom`）—— 不另起一套判定,
    /// 两套判定迟早不一致, 会得到"在跟随区里却显示按钮"这种自相矛盾的状态。
    /// ⚠️ 它**只响应点击, 绝不自动滚**: "上滑阅读不拽回"是 P9-#9 立的规矩, 别让这个按钮
    ///    变成第二个自动跟随。
    private func jumpToLatestButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            scrollToTail(proxy, origin: "jump-latest")
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CodexTheme.textSecondary)
                .frame(width: Tune.jumpToLatestSize, height: Tune.jumpToLatestSize)
                .background(Circle().fill(CodexTheme.bgElevated))
                .overlay(Circle().strokeBorder(CodexTheme.border, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .help(Copy.jumpToLatest)
        .padding(.bottom, Tune.jumpToLatestInset)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    /// 「滚到底」的**节拍** —— 第一拍立刻落，后面几拍是**复核**（实测依据见 `ChatFollowBeats`）。
    private static var followBeats: [Double] { ChatFollowBeats.plan }

    /// 一拍该锚哪个点。抽成纯函数，好让"**回车那一拍不许锚指示器**"这条能被断言（`T-CSCROLL`）。
    ///
    /// ⚠️ 流式期锚**流式指示器**（`LazyVStack` 的**孩子** ⇒ `scrollTo` 会为了它把前面的行量出来），
    ///    静止态锚**末尾哨兵**（孩子外面那枚 0 高兄弟 ⇒ 恒实例化，落点是真底）。
    ///    **提交那一拍是例外：不许锚指示器**（2026-11-09 现场实证，`mangox-20261109-142845.log`）。
    ///
    /// 那次现场（1015 条消息的长会话，回车 → 白屏 → 滚轮才恢复）:
    ///   `14:29:02.754 call o=send stream=1` ⇒ 第 1~4 拍全锚指示器，落点读回 `doc=38797`；
    ///   而 8 秒后同一份文档被量成 `doc=182609`（**4.7 倍**）—— 那时 `msgs` 一直是 1015，
    ///   即回车后**一个 chunk 都还没来**，指示器下面根本没有内容可锚。
    ///   ⇒ `scrollTo` 只能吃整条懒栈的**估算**总高，视口落进**懒栈还没实例化**的那一段：
    ///     屏幕上什么都没有，而几何判据**全都正常**（`gap=326` 不是负数、`void=0` 因为 `bottom`
    ///     是 12.9 秒前的旧读数、`doc` 与 `gap` 还是同一次估算算出来的 ⇒ 自己证明自己）。
    ///   首 token 前那 8 秒没有任何 `messagesRevision` 变化 ⇒ 没有 `follow` ⇒ 不会重新布局，
    ///   所以白屏一直停着；滚一下滚轮强制真实布局（`doc` 被量成 182609）⇒ 下一拍落到真底。
    ///
    /// ⇒ 提交那一刻走**静止态那一套**（先量尾块、再锚哨兵）。⚠️ 11-06 那次只修了**候选**
    ///   （`mat=1`，日志里确实生效了），`target` 这一行没动 —— 这条就是它的另一半。
    static func followTarget(origin: String, isStreaming: Bool) -> String {
        if isStreaming && origin != "send" { return streamingAnchor }
        return tailAnchor
    }

    /// **「滚到底」的唯一实现** —— 初屏定位 / 换会话 / 提交跟随 / 回到最新 全走这里。
    ///
    /// ⚠️ 别在入口处各写一遍 `scrollTo`: 分头写就会分头漏掉复核（这个 bug 已经这样活了两个版本）。
    /// - Parameter veto: 每一拍落之前问一句"还要不要落"。`followEpoch` 变化（有更新的一次跟随）
    ///   永远是否决项；调用方再按语义追加：流式跟随要追加 `nearBottom`（P9-#9 上滑阅读不拽回），
    ///   提交那一拍**不加**（我发了消息就要看它和回答，见 `onChange(of: store.messagesRevision)`）。
    /// - Parameter preferRealAnchor: 每一拍都锚**真实尾块**，不锚末尾哨兵。
    ///   只有看门狗重试用它 —— 理由见 `needsRetry` 判据 ⑤：哨兵在 `LazyVStack` **外面**，
    ///   锚它只能吃整栈的高度估算，而估算偏大时落点就在内容**之外**（那片空白里没有任何行
    ///   会被实例化 ⇒ 读数永远不自我纠正）。锚真实块走的是"把这一块实例化再定位"，不吃估算。
    private func scrollToTail(_ proxy: ScrollViewProxy, origin: String,
                              preferRealAnchor: Bool = false,
                              veto: @escaping () -> Bool = { true }) {
        followEpoch.value += 1
        let epoch = followEpoch.value
        // "这一趟从哪一刻开始" —— 探针新鲜度的基准（见 `followStartedAt`）。
        followStartedAt.value = Date()
        // 流式期尾行在长高，懒栈不肯量它 ⇒ 实体化那一支不适用，锚点见 `followTarget`。
        //
        // ⚠️ **提交那一拍是例外**（2026-11-06 现场实证，`mangox-20261106-084658.log`）：
        //    回车时 `beginTurn` 抢在视图这次滚动之前把 `isStreaming` 置了 true，
        //    日志里三次提交全是 `o=send mat=0 stream=1` —— 也就是说"先量尾块"这道保护
        //    在**最需要它的那一拍**恒不生效（它只在初屏/换会话这些静止态才生效）。
        //    那一刻的尾块是刚 append 的用户消息：**已经定型、量它是安全的**，
        //    所以提交拍的候选取真尾块，第 0 拍先锚它把高度量出来，后面几拍再锚指示器。
        //    （其余流式拍保持"不量" —— 量一行正在长高的文本会来回弹，见 0.1.30。）
        let materializeCandidate: AnyHashable? = origin == "send" ? materializeTarget
            : (store.isStreaming ? nil : materializeTarget)
        // 诊断日志: 一次跟随的入口行 —— 谁触发的、当时是什么态。
        // ⚠️ `mat` 是"这一次有没有打算先量尾块"。回车那一刻如果记到 `mat=0 stream=1`,
        //    说明 `beginTurn` 抢在视图滚动之前把 `isStreaming` 置了 true（这就是那道保护失效的证据）。
        // 诊断（2026-12-08 第三次）：把"正文是不是空的"和"解析出来几个块"分开。
        // `len` = 第一条 .text 消息的字符数；`md` = 它解析出来的块数。
        // len>0 而 md=0 ⇒ 解析器/缓存坏了；len=0 ⇒ 正文在加载阶段就丢了。
        //
        // ⚠️ 只在**非流式跟随**的拍上算：`projectedChat` 是一次全量分组遍历，
        //    而 `follow` 每个 chunk 都走这里（长回复几百次）⇒ 挂在热路径上等于给流式
        //    白加一份 O(消息数) 的工作。`follow` 拍记 `-`。
        let diagHere = origin != "follow"
        var mdDiag = "-"
        if diagHere,
           let m = store.messages.first(where: { if case .text = $0.content { return true }; return false }),
           case .text(let s) = m.content {
            mdDiag = "len=\(s.count)/md=\(MarkdownParser.parseCached(s).count)"
        }
        Log.scroll("call", ["o": origin, "stream": store.isStreaming ? "1" : "0",
                            "mat": materializeCandidate == nil ? "0" : "1",
                            "msgs": "\(store.messages.count)",
                            // 2026-12-08 诊断：`msgs` 与 `blocks` 拉开就能二分出问题在哪一半 ——
                            // 24 条消息只出 2 个块 = 折叠把正文吃了；块数正常而 doc 矮 = 渲染失败。
                            "blocks": diagHere ? "\(projectedChat.blocks.count)" : "-",
                            "md": mdDiag,
                            "near": nearBottom ? "1" : "0",
                            "vp": String(format: "%.0f", viewportHeight)])
        // ⚠️ 这里**试过**在初屏第一拍之前先 `nudgeForRealLayout()`（为了省掉下面那次
        //    0.6 秒后的"跳一下"），实测**不可行**：无论同步还是甩到 `DispatchQueue.main.async`，
        //    都可能撞上 SwiftUI 正在进行的布局 ⇒ 重入 `layoutSubtreeIfNeeded` ⇒ **启动卡死**
        //    （2026-11-27，五次冷启里两次只剩 `view log-enabled` 两行，模型进程都没起）。
        //    偶发卡死比"晚 0.6 秒落准"坏得多 ⇒ 只保留看门狗那条路（它在 `asyncAfter` 里跑，
        //    五次冷启五次干净）。要真正去掉那一下跳，得换掉"锚哨兵"这套机制本身。
        for (i, delay) in Self.followBeats.enumerated() {
            // 第一拍**先试**把最后一块量出来，其余各拍按 `followTarget` 选锚点。
            // ⚠️ 这里只是候选：真正记账在 `tap` 里、veto 之后（见 `ChatTailLedger`）。
            //
            // `preferRealAnchor`（看门狗重试）时**每一拍都锚真实尾块** —— 锚哨兵吃整栈估算，
            // 估算偏大就落在内容之外；锚真实块会把那一块实例化再定位，不吃估算。
            let realTail = preferRealAnchor ? materializeTarget : nil
            let target: AnyHashable = realTail
                ?? AnyHashable(Self.followTarget(origin: origin, isStreaming: store.isStreaming))
            // 同一次调用里的每一拍是**同一件事**，所以只认 epoch 与本拍的 veto
            let tap = {
                guard epoch == followEpoch.value, veto() else { return }
                // 重试那一趟不受账本约束：账本记的是"这个块量过"，而重试要的正是**再量一次**
                // —— 上一次量出来的位置是错的，跳过它就等于跳过唯一的纠正机会。
                let candidate = preferRealAnchor ? materializeTarget
                    : (i == 0 ? materializeCandidate : nil)
                let materialize = preferRealAnchor ? candidate
                    : tailLedger.candidate(candidate, allowed: true)
                // 静止态（初屏 / 换会话 / 回合落定）：先锚真实行把高度量出来，
                // 其余各拍锚哨兵落到真底。顺序反了 = 白屏（0.1.30 实测 y=50719 纯白）。
                proxy.scrollTo(materialize ?? target, anchor: .bottom)
                // ⚠️ 只在**真的滚过**之后记账；veto 在上面的 guard 已经拦掉拒绝的那一拍。
                if let materialize { tailLedger.confirm(materialize) }
                // 落点读回。必须推到下一拍（布局还没落定就量 = 读到的是上一帧的位置）。
                let anchorName = materialize != nil ? "mat"
                    : (target == AnyHashable(Self.streamingAnchor) ? "stream" : "tail")
                DispatchQueue.main.async { logBeat(origin, i, anchorName) }
            }
            if delay == 0 { tap() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: tap) }
        }
        // 0.6s 之后再回读一次 —— 回答"四拍打完，最后到底贴没贴底"。
        // 白屏最狠的那一半是**永不自我纠正**（就停在错的位置，切会话才好）：
        // 那一帧的特征是 `gap` 是一笔**再也不动的数**，所以要有这一行才能和"慢慢追上"区分开。
        if origin != "follow" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [origin] in
                guard epoch == followEpoch.value else { return }   // 期间又有新的跟随 ⇒ 这一拍作废
                logBeat(origin + ".settle", Self.followBeats.count, "-")
            }
        }
        // 四拍打完 + 读数仍然不可信 ⇒ 继续追（见 `ChatFollowWatchdog`）。
        // ⚠️ `retry` 自己**不许**再铺一条看门狗链，否则每次重试都开一条新的，指数级。
        if origin != "retry" { armRetry(proxy, step: 0, veto: veto) }
    }

    /// 看门狗的一步：到点 → 读一次数 → 仍然不可信就**把同一个 `scrollToTail` 再发一次**，然后排下一步。
    ///
    /// ⚠️ 为什么复用 `scrollToTail` 而不是自己 `proxy.scrollTo`：
    ///    现场那两次恢复（切会话、滚轮）走的就是这条路径，**动作本身没问题，是时机问题**
    ///    （`switch-conv` 在 16:30:04 一次就落对，而 `follow` 在 16:29:56 落了 7.4 秒都没落对）。
    ///    自己另写一套 = 又一份没人验证过的滚动逻辑。
    private func armRetry(_ proxy: ScrollViewProxy, step: Int, veto: @escaping () -> Bool) {
        let plan = ChatFollowWatchdog.retryPlan
        guard step < plan.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + plan[step]) {
            guard veto() else { return }                  // 用户上滑了 ⇒ 不许拽回（P9-#9 红线）
            guard let s = scrollMetrics.snapshot() else { return }
            let gap = s.doc - s.y - s.vp
            let bottom = lastBottomY.value
            let age: Double? = lastBottomAt.value.map { Date().timeIntervalSince($0) * 1000 }
            // `fresh` 只进日志、**不进判据**（2026-12-08 教训：健康态下探针位置没变就不报数，
            // 所以"这一趟没报过"在健康屏上也遍地都是 —— 拿它定罪会制造重试风暴，比原来更糟）。
            let startedAt = followStartedAt.value
            let fresh = lastBottomAt.value.map { at in startedAt.map { at >= $0 } ?? false } ?? false
            guard ChatFollowWatchdog.needsRetry(doc: s.doc, vp: s.vp, gap: gap,
                                                bottom: bottom, probeAgeMs: age,
                                                peak: docPeak.value) else { return }
            Log.scroll("retry", ["step": "\(step)",
                                 "doc": String(format: "%.0f", s.doc),
                                 "gap": String(format: "%.0f", gap),
                                 "band": String(format: "%.0f", s.vp - bottom),
                                 "fresh": fresh ? "1" : "0",
                                 "peak": String(format: "%.0f", docPeak.value)])
            // 白屏 / 欠冲（内容底探针**这一趟没报过数**）⇒ 再走 `scrollToTail` 是白跑：落点没变，
            // 位移不变 ⇒ 不触发布局 ⇒ 没有任何行被实例化（2026-11-27 实测：五拍 `y` 恒为
            // 104453）。这种形态下先补一次**真滚动**（`nudgeForRealLayout`，就是"滚一下滚轮"
            // 那件事），把视口**挪开**再落。
            //
            // ⚠️ 2026-12-08 把条件从 `age == nil` 放宽到 `!fresh`：那次现场探针**报过**，
            //    只是报的是切换前那个会话的 712（`age` 才 714ms，看着"还算新"）⇒ 老条件
            //    一次都没成立，视口就钉在 23680 的空白里。`fresh` 认的是"这一趟量的"，
            //    静止态那些"旧但正常"的读数不会被它误伤（它们 age 大、但 fresh 真假无关 ——
            //    这里只在**已经判了要重试**之后才补这一下，不会自己把健康的屏拽一下）。
            // ⚠️ 别用 `doc0 == doc1` 判"这一下没用"—— 实测（11:51 那次）`doc0 == doc1 == 40192`
            //    而紧接着的 `scrollToTail` 一把把文档高量成 137922 并落到真底。挪开的那几屏
            //    已经让行实例化了，只是**当帧还没回写**。所以这里只记数、不判断、不提前 return。
            if age == nil, let hit = scrollMetrics.nudgeForRealLayout() {
                Log.scroll("retry-forced", ["step": "\(step)",
                                            "doc0": String(format: "%.0f", hit.before),
                                            "doc1": String(format: "%.0f", hit.after)])
            }
            // 重试这一趟**只锚真实尾块** —— 上一次落进空白，就是因为哨兵吃的是整栈估算；
            // 再锚一次哨兵等于把同一个错数算第二遍（2026-12-08 现场：五拍全锚哨兵，
            // `y` 一路 2074 → 4459 → 23680，每一步都踩在估算上）。
            scrollToTail(proxy, origin: "retry", preferRealAnchor: true, veto: veto)
            armRetry(proxy, step: step + 1, veto: veto)
        }
    }

    /// 同帧合并的跟随请求口 —— **一次换会话只允许产生一次 `scrollToTail`**。
    ///
    /// 为什么要有（2026-11-06 现场实证，`~/.mangox/log/mangox-20261106-084658.log`）：
    /// 换会话时 `onChange(selectedConversationId)` 与 `onChange(messagesRevision)` 各发一次请求
    /// （replay 会改 `messages` ⇒ revision 也变），实测相隔 **1~24 ms**。后一次 `followEpoch += 1`
    /// 把前一次还没到点的**复核拍（i=1/2/3）全部作废** —— 六次换会话，**六次都只落了第一拍**。
    /// 而 0.1.27 治白屏靠的正是复核拍 ⇒「换会话」这条路上白屏**从来没被真正覆盖过**。
    ///
    /// 合并规则：同帧只排一次；后来的只**升级意图**（换会话 / 提交 > 普通跟随），不再排第二次。
    /// ⚠️ 吃不吃 `nearBottom` 守卫只看**最终意图**是不是普通跟随 —— 换会话与提交必须滚到底，
    ///    否则"在上一个会话里往上翻着"会连带把新会话的定位拦住（那是另一条 bug）。
    private func requestFollow(_ proxy: ScrollViewProxy, origin: String) {
        DispatchQueue.main.async {
            if scrollScheduled.value {
                // 已有一拍在排队：不排第二次（排了就是互相拍死），只升级意图
                pendingOrigin.value = Self.mergeFollowOrigin(pending: pendingOrigin.value,
                                                             incoming: origin)
                return
            }
            scrollScheduled.value = true
            pendingOrigin.value = origin
            DispatchQueue.main.async {
                let o = pendingOrigin.value
                pendingOrigin.value = ""
                if o == "follow" {
                    scrollToTail(proxy, origin: o, veto: { nearBottom })
                } else {
                    scrollToTail(proxy, origin: o)
                }
                // ⚠️ 复位推到最后：同一帧后来的请求必须看到 true 才会被合并掉。
                DispatchQueue.main.async { scrollScheduled.value = false }
            }
        }
    }

    /// "更响亮的意图"排前面：换会话 / 初屏 / 提交 / 回到最新都必须滚，只有普通跟随吃守卫。
    static func followRank(_ origin: String) -> Int { origin == "follow" ? 1 : 2 }

    /// 同帧合并时留下哪个意图 —— 抽成纯函数，好让"更响亮的留下"这条能**被断言**（见 T-CSCROLL）。
    /// 空字符串 = 还没有排队的请求。
    static func mergeFollowOrigin(pending: String, incoming: String) -> String {
        pending.isEmpty ? incoming : (followRank(incoming) > followRank(pending) ? incoming : pending)
    }

    /// 一拍落点的读回（诊断日志，2026-11-05）。
    ///
    /// `gap = doc - y - vp`：**0 = 贴底**、正数 = 欠冲（内容还在视口下面）、
    /// 负数 = 过冲（视口停在内容之外 = 整片白）。
    ///
    /// ⚠️ 流式跟随（`origin == "follow"`）是**最高频**的一条路（每个 chunk 一次、每次四拍）——
    ///    它只在**没贴住**时记一行（容差 60pt ≈ 底部留白 + 一行）。健康的那几拍不占日志，
    ///    否则一个长回合能把文件写满、把真正重要的那几行挤掉。
    private func logBeat(_ origin: String, _ i: Int, _ anchor: String) {
        let bottom = lastBottomY.value
        let age: Double? = lastBottomAt.value.map { Date().timeIntervalSince($0) * 1000 }
        var f: [String: String] = ["o": origin, "i": "\(i)", "a": anchor,
                                   "bottom": String(format: "%.0f", bottom),
                                   "age": age.map { String(format: "%.0f", $0) } ?? "na"]
        if let s = scrollMetrics.snapshot() {
            let gap = s.doc - s.y - s.vp
            f["y"] = String(format: "%.0f", s.y)
            f["doc"] = String(format: "%.0f", s.doc)
            f["vp"] = String(format: "%.0f", s.vp)
            f["gap"] = String(format: "%.0f", gap)
            // 看门狗的基准（2026-11-25）：**必须在下面那道"健康拍不记"的过滤之前记** ——
            // 健康拍才是"文档真的有多高"的样本，过滤之后再记就只剩塌陷值了。
            if s.doc > docPeak.value { docPeak.value = s.doc }
            // 视口底部那条**空带**有多高（`vp - bottom`）。健康态实测 88（底部留白）。
            // 加这一格是因为 `void` 只抓"整片白"（`bottom <= 0`），抓不到
            // "内容底落在视口上半截、下面空出 316pt"这种半白（2026-11-25 实测 `bottom=438`）。
            if bottom > 0 { f["band"] = String(format: "%.0f", s.vp - bottom) }
            // 白屏判据（2026-11-06 补）: 视口是 `[y, y+vp]`，而 `bottom` 是**内容底距视口顶**的 y。
            // `bottom <= 0` ⇒ 内容底已经在视口之上 ⇒ 视口里一个像素内容都没有 = **整片白**。
            // ⚠️ 三种取值，别压成两种:
            //    `0`  = 最后一次读数说内容底还在视口里；
            //    `1`  = 内容底不在视口里, 且探针**已经很久没报数**（>400ms）= 真的听不到 ⇒ 白；
            //    `na` = 压根还没量过（初屏第一拍）—— 这时判 1 会在每次打开会话时谎报一次。
            if bottom > 0 {
                f["void"] = "0"
            } else {
                f["void"] = (age ?? -1) > 400 ? "1" : "na"
            }
            // 这一趟跟随里探针报过数没有 —— 与 `void` 正交的一条：`void=0` 也可能是
            // **上一趟**留下的正数（2026-12-08 白屏现场正是 `void=0` + `bottom=712`）。
            let startedAt = followStartedAt.value
            f["fresh"] = (lastBottomAt.value.map { at in startedAt.map { at >= $0 } ?? false } ?? false)
                ? "1" : "0"
            // 启动页第 5 行（对话记录）的完成判据 = **这一屏真的贴底、而且有内容**。
            //
            // ⚠️ 复用看门狗那两个读数（`gap` + `void`），不另起一套"窗口出现就算好"：
            //    42.349 那一拍实测 `gap=0` 而 `bottom=0`（`bottom` 是 12.9 秒前的旧读数、
            //    `doc` 与 `gap` 还是同一次估算算出来的）—— 单看 gap 会判绿，屏幕整块是底色。
            //    `void == "0"` 那一条恰好就是"最后读数说内容底还在视口里"。
            if store.boot.phase(.sessions) == .running,
               f["void"] == "0", gap <= 60 {
                store.boot.finish(.sessions, n: store.chats.count)
            }
            // ⚠️ 流式跟随只在"没贴住"时记，但**末拍永远记**（`i == count-1` 与 settle）：
            //    末拍是"这次跟随最终落在哪"的唯一证据。11-06 的现场就是被这条过滤吞掉的。
            if origin == "follow", abs(gap) <= 60, i < Self.followBeats.count - 1 { return }
        } else {
            // 捞不到底层 NSScrollView（私有层级，见 `ChatScrollBridge`）—— 如实记 na，
            // 别拿探针的估算数冒充，那正是这个 bug 骗了四轮的地方。
            f["probe"] = "na"
        }
        Log.scroll("beat", f)
        // 诊断（2026-12-08）：每次换会话的末拍把文档树数量一遍 ——
        // 白屏到底是"视口里没视图"还是"有视图没画"，只有这一条能分。
        if origin.hasPrefix("switch-conv"), anchor == "-" {
            scrollMetrics.dumpDocumentTree(origin)
        }
    }

    /// 滚动列 = ScrollView (拆子表达式, 防 type-check 超时)。
    private func scrollColumn(_ proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            scrollContent(proxy)
                // 回到最新: 浮层挂在 ScrollView 上 (不占布局流, 不与内容互相挤压)
                // ⚠️ `!store.messages.isEmpty` 不只是"没消息就没得回" —— 空态**根本不挂**
                //    内容底探针（它住在 `messageBlocks` 的 LazyVStack 末尾，见那里注释），
                //    此时 `bottomY` 会停在旧值或偏好默认 `0`, 靠它单个判据会得到幽灵按钮。
                // ⚠️ `.animation(value:)` 必须挂在 `if` 的**父层**（挂在条件分支自己身上,
                //    insertion / removal 的 transition 不会动）; 但父层要选**只罩住按钮**的那一层 ——
                //    挂到 `scrollContent` 上就等于把动画广播进整个 ScrollView 子树(消息/滚动都在里头)。
                .overlay(alignment: .bottom) {
                    ZStack {
                        if !store.messages.isEmpty, !nearBottom {
                            jumpToLatestButton(proxy)
                        }
                    }
                    .animation(CodexTheme.animFast, value: nearBottom)
                }
        }
    }

    /// ScrollView + 探针/锚底/滚动响应 (P9-#9)。
    private func scrollContent(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            if store.messages.isEmpty {
                if store.activeSideChat != nil {
                    sideEmptyState
                } else {
                    WelcomeView()
                        // ⚠️ 2026-10-20 boss「位置可以试试居中」：原来是 `padding(.top, 160)` ——
                        //    欢迎块钉在距顶 160pt，下面到输入卡之间空出 400pt 以上，整页像"两块
                        //    互不相干的东西"。改成在**滚动区里垂直居中**，它和输入卡才是一个整体。
                        // ⚠️ 用 `containerRelativeFrame` 而不是 `frame(minHeight: viewportHeight)`：
                        //    后者的输入来自 `onAppear` 才赋值的 state ⇒ 首帧是 0、第二帧才跳到
                        //    中间（可见的跳动）。这个取的是滚动容器自身的尺寸，没有时序问题。
                        // ⚠️ 横向的居中住在 `WelcomeView` 自己体内（`frame(maxWidth: .infinity)`），
                        //    别在这里再加一条 —— 一处负责一个轴。
                        .containerRelativeFrame(.vertical, alignment: .center)
                }
            } else {
                messageBlocks
                    // ⚠️ 2026-10-19: 探针的 preference **只在这一层收**。
                    //    它必须与探针待在**同一个布局容器**里（探针住在 `messageBlocks` 的
                    //    LazyVStack 末尾）；挂到外层 `ScrollView` 上就是跨了一条布局边界 ——
                    //    症状正是这条判据的历史病: 读数永远收不到 ⇒ `contentBottomY` 停在
                    //    默认值 ⇒ 判"贴底"恒真 ⇒ **「回到最新」按钮永不出现**（boss 报了三次）。
                    //    坐标空间 `.named("chatScroll")` 仍在 ScrollView 上，探针照样读得到。
                    .onPreferenceChange(ChatContentBottomKey.self) { handleContentBottom($0) }
                // 内容**末尾哨兵** —— 「滚到底」的唯一锚点（见 `scrollTarget` 的实测记录）。
                // ⚠️ 三条约束，缺一条就退回到"初屏落短几千 pt + 按钮永不出现"：
                //    ① 必须**在这一层**（`ScrollView` 的直接内容里）：`LazyVStack` **内部**的行
                //       只有可见时才会被实例化 ⇒ 锚在那些 id 上等于锚在一个不存在的视图上。
                //    ② 必须**紧贴内容末尾**（`messageBlocks` 之后、没有任何额外间距）：它下面
                //       多一档留白，落点就离真底远那一档。
                //    ③ 必须 `height: 0`：它是锚点不是留白 —— 底部 18pt 是 `chatVPadding` 给的。
                Color.clear.frame(height: 0).id(Self.tailAnchor)
                    // 0 尺寸的真实 NSView，只为把底下的 `NSScrollView` 捞出来（见 `ChatScrollBridge`）。
                    // 挂在这里而不是内容里：这里是 `ScrollView` 的直接内容，只会建一次。
                    .background(ChatScrollBridge(metrics: scrollMetrics).frame(width: 0, height: 0))
            }
        }
        .coordinateSpace(name: "chatScroll")
        // ⚠️ 这里**不能**用锚底 (`defaultScrollAnchor(.bottom)`) —— 它会在**内容尺寸变化时重新
        //    锚底**: 展开任意一行, 整列都跳一下, 体感"点了 A 打开了 B"(与 TrajectoryView:153
        //    同一个坑, 那次只修了 Trace, 漏了这里)。改 onAppear 定位; 流式跟随由下面
        //    onChange(of: store.messagesRevision) 管。
        .onAppear {
            requestFollow(proxy, origin: "appear")
        }
        .onChange(of: store.selectedConversationId) { _, _ in
            // 换会话: replay 内容整批替换, 兜底滚到最新 (首帧 onAppear 之外的双保险)
            // ⚠️ 这里**不用**手工置位"要量"—— 尾块 id 变了，`scrollToTail` 自己会认（见 `ChatTailLedger`）
            // ⚠️ 走 `requestFollow` 而不是直接调：紧随其后的 `messagesRevision` 那次会把
            //    这里的复核拍作废（2026-11-06 实证），两条必须合并成一拍。
            // 看门狗基准必须跟着换：新会话往往比旧会话短 ⇒ 留着旧峰值会把"短"判成"塌了"。
            docPeak.value = 0
            // ⭐ 探针读数**也必须作废** —— 它是**上一个会话**的内容底（2026-12-08 定案）。
            //
            // 不清的话，`lastBottomY/lastBottomAt` 就把"上一个会话底在哪"当成"这个会话底在哪"：
            //   · 判据 ④ 的前置 `probeAgeMs == nil` 永远不成立（探针报过，只是替别人报的）；
            //   · 判据 ③ 要求 `bottom < 0.75 × vp`，而旧值常常正好落在 0.75 之上
            //     （现场 712 / 825 = 0.86）；
            //   ⇒ 四条判据被同一个旧数一起躲开 ⇒ **永不自我纠正**。
            //
            // 现场（`mangox-20261208-101900.log`）：切到 24 条消息那个会话后
            // `bottom=712` 一路不动、`age` 从 88 涨到 714，而 `doc` 被估成 24481
            // （真实 ~6346）⇒ `y=23680` 处整片底色。当时屏幕侧栏/输入框全正常，只有消息区空。
            //
            // ⚠️ 清成 `nil` 而不是 `0`：`0` 是"量到 0"的副作用值，`nil` 是明写的"没有有效读数"
            //    （同 `lastBottomAt` 初值的注释）。清完之后若新会话真滚到底，探针会**重新**
            //    实例化并报一次数 ⇒ ④ 自动收手，不需要额外的判据。
            lastBottomY.value = 0
            lastBottomAt.value = nil
            requestFollow(proxy, origin: "switch-conv")
        }
        // ⭐ 2026-12-08：内容**落地**那一刻再定位一次。
        //
        // `loadMessagesForSwitch` 未命中缓存时先把 `messages` 置空、后台 decode 完再整批替换
        // （P10.5 先切再渲染）⇒ 换会话那拍 `scrollToTail` 跑在**空态**上，落点是空态的底、
        // 懒栈也还没有行。等内容到位，树换了身份（见 `messageBlocks` 的 `.id`）⇒ 滚动位置
        // 一起没了。这里补一次，让"落地之后"那一棵树重新落底 —— 否则它会停在顶部。
        //
        // ⚠️ 只在**空 → 非空**这一沿动作。非空 → 非空（流式追加 / 工具行）归 `messagesRevision`
        //    那条，这里再发一次就是抢它的 epoch。
        .onChange(of: store.messages.isEmpty) { _, isEmpty in
            guard !isEmpty else { return }
            // 与换会话同理：新内容 ⇒ 旧峰值 / 旧探针读数全部作废。
            docPeak.value = 0
            lastBottomY.value = 0
            lastBottomAt.value = nil
            requestFollow(proxy, origin: "content-landed")
        }
        .onChange(of: store.messagesRevision) { _, _ in
            // 流式 chunk 高频到达, 同帧多次触发会报 "update multiple times per frame";
            // scrollScheduled 同帧合并为一次滚动调度, 双跳异步复位 (滚动执行完的下一拍才放行)。
            // P9-#9: 用户上滑阅读历史时不再强制拽回 (距视口底 <140pt 才跟随)
            //
            // ⚠️ 触发值只用 `messagesRevision`，不要换回 `store.messages` —— 后者每 chunk
            //    深比全部历史（`ChatMessage` 的合成 `==` 含正文 / 工具输出 / 思考）。
            //    判断“刚提交”也只看尾 id，不再拿 old/new 两个完整数组。
            //
            // ⚠️ 2026-10-20 **"用户刚提交"是这条守卫唯一的例外**（boss 报「回车后整个界面白掉，
            //    直到 llm 有返回才正常」理由另有一条，见 `scrollToTail` 的实测注释：落点会落进
            //    "什么都没画"的区域）。`nearBottom` 是**几何判据**，它分不出「高度变了」和
            //    「用户上滑了」—— 在这一拍它读到什么都可能，可**语义是确定的**：我刚发了消息，
            //    就要看它和回答。⇒ 提交这一拍不吃守卫，其余每一拍（流式 / 工具 / 压缩标记…）照旧吃。
            let newLast = store.messages.last
            let previousID = lastTailID.value
            lastTailID.value = newLast?.id
            // 消息变少 = 压缩 / 清空 / replay ⇒ 文档该变矮，旧的峰值不再能当基准。
            if store.messages.count < lastMsgCount.value { docPeak.value = 0 }
            lastMsgCount.value = store.messages.count
            let justSent = newLast?.role == .user && previousID != newLast?.id
            // 诊断日志: 提交那一拍必记（白屏就发生在它之后）；"被拦掉"只记一次（见 `vetoLogged`）。
            if justSent {
                Log.scroll("revision", ["msgs": "\(store.messages.count)",
                                        "stream": store.isStreaming ? "1" : "0",
                                        "near": nearBottom ? "1" : "0"])
            } else if !nearBottom && !vetoLogged {
                vetoLogged = true
                Log.scroll("veto", ["msgs": "\(store.messages.count)",
                                    "stream": store.isStreaming ? "1" : "0"])
            }
            // ⚠️ 2026-10-19 起这里**不再做补间**（原先连发时降级瞬移、慢工具走 0.25s 补间）。
            //    两个理由，都是实测：① 补间的中间态按**动画插值**的布局算 ⇒ 落点差 100~260pt；
            //    ② 带补间的落点**没法复核**（复核那一拍会打断补间）。现在统一走 `scrollToTail`
            //    的"瞬移 + 复核"，高频位移下人眼分辨不出补间丢失的那点顺滑。
            // ⚠️ 2026-11-06: 调度收口到 `requestFollow` —— 这里原来是自己那一套
            //    `guard !scrollScheduled` 闸，只合并 revision 内部，合不住与
            //    `selectedConversationId` 那条的竞争（换会话时两条相隔 1~24ms，后一条把前一条
            //    的复核拍作废）。现在两条走同一个口。
            requestFollow(proxy, origin: justSent ? "send" : "follow")
        }
        // 诊断日志（只观察，不改行为）: 「生成中」出现/消失的那一刻 —— `isStreaming` 决定
        // `scrollToTail` 锚流式指示器还是锚真实行，所以这个翻转沿本身就是白屏的嫌疑点。
        .onChange(of: store.isStreaming) { _, v in
            Log.scroll("streaming", "v", v ? "1" : "0")
        }
    }

    /// 消息块列 (空态分流在 scrollContent)。
    /// P10.6a: LazyVStack — 原 VStack 会为全部消息实例化 MessageBlockView (每条内含
    /// MarkdownView 的块解析 + 文本布局), 长会话首帧同步主线程构建数千视图。
    /// P16 修正 (0.1.18 的回归): 块间距是**两件事** —— 回合内(同 role 连续)该紧, 回合之间该松。
    /// `LazyVStack` 只有一档 spacing, 所以把差值补到**回合首条**的 `.padding(.top)` 上。
    private struct MessageRow: Identifiable {
        let message: ChatMessage
        /// 补间距用 —— **首条为 false**（会话顶部已有 `chatVPadding`, 再加一次就是双倍顶白）。
        let isTurnStart: Bool
        /// 画作者小标用 —— **首条也为 true**（第一段也是"某个人说的", 不能因为它顶在最上面就没作者）。
        let isAuthorHead: Bool
        var id: UUID { message.id }
    }

    /// 回合边界 = **role 变化处**。同一回合的连续输出(思考 / 工具行 / 正文)各是一条独立
    /// message、role 都是 .assistant ⇒ 「同 role 连续」正好等价于「属于同一回合」。
    /// ⚠️ 上面两个标记在这个判据上**只差第一条**（`prev == nil`）—— 故意不合并:
    ///    间距与作者是两件事, 合并会让第一条消息凭空多顶 14pt。
    /// ⚠️ 上下文压缩标记 (role `.system`) 是**分界线**, 不是"谁说的": 它自己既不画作者小标,
    ///    也不吃回合首行那档加宽间距 (细线上下都该跟着走)。但它**会**把 `prev` 变成 `.system`
    ///    ⇒ 紧跟其后的 assistant 重新成为"回合首行" —— 这正是压缩点该有的观感
    ///    (压缩只发生在回合边界, 所以这条不会把某个回合从中间劈开)。
    private var messageRows: [MessageRow] {
        var out: [MessageRow] = []
        out.reserveCapacity(store.messages.count)
        var prev: MessageRole?
        for m in store.messages {
            let isMarker = m.role == .system
            out.append(MessageRow(message: m,
                                  isTurnStart: !isMarker && prev != nil && prev != m.role,
                                  isAuthorHead: !isMarker && prev != m.role))
            prev = m.role
        }
        return out
    }

    // MARK: - 投影: 已完成组里「两段正文之间」的工具行 → 一行收据

    /// 一组的**完成**判据 = 后面还有一组（下一句用户消息 / 一个压缩标记），**且后面那组已经长出行来**
    /// （0.1.28: 只剩一句孤零零的用户消息不算"完成"，那一拍先不折 —— 理由见 `projectedBlocks` 里
    /// `awaitingReply` 的注释：体感 + 白屏引信）。
    ///
    /// ⇒ **最后一组永不折叠**。它要么正在跑、要么刚答完还没被下一句顶走 ——
    ///   折它有两个病：① 答案刚读完、工具行就地收掉的跳动；
    ///   ② 要盯的("是不是在刷同一个命令")正是这一组，折了等于把证据收起来。
    /// `ForEach` 的 id 空间**按块类型分开**。
    ///
    /// ⚠️ 必须这样，因为收据的 id 就是**段首消息 id**（`ToolRun.id`），而展开后段首那一行
    ///    **也会被画出来** ⇒ 用裸 UUID 当 id 会**撞车**（同一 id 两个块）。重复 id 在 SwiftUI 里
    ///    是**未定义行为**，实测（探针复现）是：段首那条被顶掉、收据画两遍、点击也串在一起
    ///    （"展开了收不回去"、中间一片空白、收据说 2 段思考却只看见 1 段）。三者同一个根因。
    /// ⇒ 让撞车在**类型层面**不可能发生，而不是靠"记得别撞"。
    private enum ChatBlockID: Hashable {
        case row(UUID)
        case receipt(UUID)
    }

    /// `headTaken` = 这一行的**作者小标 / 回合首间距已被收据接管**，渲染时不许再画一次。
    ///
    /// ⚠️ 收据是"平移"不是"插入"：它替段首那行挂上 `MangoX` 小标与回合首间距。
    /// 折叠时那行藏起来了，没问题；**一旦展开**，那行原样回来、又挂一次 ⇒ 同一个 head 画两遍
    /// （2026-10-20 boss 真机截图：收据上方一个 `MangoX`，展开的 Reasoning 行又一个）。
    /// ⇒ 展开还原时**只对段首那一行**置 `true`。判据不是"是不是段首"，而是"收据有没有替它画"。
    ///
    /// ⚠️ `tail` = 这一块末尾要替**别人**画的尾巴（图卡 / html 卡 / 操作栏 + 账单）。
    ///    2026-12-02 第四轮：它原来是**第三种块**（`.turnTail`），结果 `ForEach` 的分支从
    ///    两路变三路 —— 长会话（1023 条）切过去之后 `documentView` 从 **4 万**涨到 **9.8~36.8 万**，
    ///    视口停在估算出来的底（`gap=0` 而那底下没有内容）⇒ 整片白。块数一旦与消息数同阶
    ///    就没事，多出来的那一路把懒栈的估算带飞了。**尾巴只能挂在已有块上，不许新增块。**
    private enum ChatBlock: Identifiable {
        case row(MessageRow, headTaken: Bool, tail: ChatMessage?)
        case receipt(ToolRun, authorHead: Bool, turnStart: Bool, isExpanded: Bool,
                     tail: ChatMessage?)
        var id: ChatBlockID {
            switch self {
            case .row(let r, _, _): return .row(r.message.id)
            case .receipt(let run, _, _, _, _): return .receipt(run.id)
            }
        }
    }

    /// 一次投影的产物：**行** + **轮末账单**。
    ///
    /// ⚠️ 两者必须是**同一次分组**的两个产物。账单要回答"这一轮改了哪些文件"，判据就是
    ///    「这一组有哪些消息」—— 若在别处再写一遍"怎么分组"，两份判据迟早漂移，
    ///    表现是"账单说 5 个文件、收据说 4 个工具"，而两边都不报错。
    private struct ProjectedChat {
        let blocks: [ChatBlock]
        /// 宿主消息 id（该轮**末条 assistant 正文**）→ 那一轮的账。
        let bills: [UUID: TurnBill]
        /// 父工具卡 id → 它的**嵌套调用**（codemode 脚本里的 `tools.bash(...)`）。
        ///
        /// ⚠️ 子卡**不出顶层行**，由父卡在自己的展开区里画（与 pi 官方 TUI 同一口径）。
        ///    它们仍住在 `store.messages` 里 —— 审批、落库、轮末账单都要看到它们。
        let children: [UUID: [ToolCall]]
        /// 宿主消息 id → 这一轮的 html 产物（2026-11-26）。
        ///
        /// 与账单同一个宿主、同一份 `touched` 口径（`AgentTouched.paths`，工作区也在用它）。
        /// **键是宿主消息而不是轮**: 消息跟着行住，换会话 / 懒加载都不用额外索引。
        let htmlPreviews: [UUID: HtmlPreviewHint]
        /// 宿主消息 id → 这一轮**所有**画完了的图（P21 批 4）。与 `htmlPreviews` 同一个宿主。
        ///
        /// ⚠️ 与 html 那项的差别是"一个" vs "一组" —— 每张图都是一次独立的调用、独立的一笔钱，
        ///    只显示最后一张等于把另外两张的钱画掉了却让人看不见。
        let imageCards: [UUID: ImageCardHint]
        /// 这一轮的尾巴要**挪到组末**的宿主（正文）消息 id。
        ///
        /// 触发条件（2026-12-02 boss 截图）：**这一轮以工具卡收尾** —— 模型在工具之后再没
        /// 说过一句话（额度用完、回合被掐断都长这样）。此时"最后一段正文"在中间，而图卡 /
        /// html 卡 / 操作栏 + 账单全挂在它下面 ⇒ 5 次 `imageGen` 排到了账单**后面**，
        /// 操作栏夹在整轮中间，读起来像"答案讲完了，然后又冒出东西"。
        ///
        /// ⚠️ 与额度无关，任何"工具收尾"的轮都这样；额度不够只是让模型没能再开口的常见原因。
        /// ⚠️ 只在**这一轮已落定**时才挪（同账单的判据）：流式期间挪来挪去会让操作栏
        ///    在正文与工具行之间来回跳，而收尾正文一到它又跳回去。
        let tailMoved: Set<UUID>

        static let empty = ProjectedChat(blocks: [], bills: [:], children: [:],
                                        htmlPreviews: [:], imageCards: [:], tailMoved: [])
    }

    private var projectedChat: ProjectedChat {
        let rows = messageRows
        guard !rows.isEmpty else { return .empty }

        // 嵌套调用（父卡 → 子卡）。**先建这张表**，后面遍历要靠它认"这一行是不是子行"。
        // ⚠️ 键是**父卡那条消息的 id**，不是 `ToolCall.parentId` 里存的工具 id ——
        //    两者不是一个东西，混用的症状是子卡**凭空消失**（2026-10-26 boss 截图：
        //    5 次内层 bash 一次都没出现，而编译/冒烟/构建全绿）。翻译只许走 `ToolNesting`。
        // ⚠️ `children` 与 `attached` **出自同一次扫描**（`ToolNesting.Index`）：它们是同一个
        //    事实的两面，分成两次算就允许它们各自为政 —— 一处判"摘掉"、另一处判"没人挂"，
        //    子卡就既不在顶层、也不在父卡里。派生关系由类型保证，不靠"记得两处一起改"。
        let nesting = ToolNesting.index(in: store.messages)
        let children = nesting.children
        // 只有**真挂上了**的子卡才允许被摘掉顶层行（挂不上的要露出来，见 `Index.attached`）。
        let attached = nesting.attached

        // 组边界 = `.user` 开新组；`.system`（压缩标记）自成一组 —— 它本来就不属于任何发言。
        var groups: [[MessageRow]] = []
        for row in rows {
            let role = row.message.role
            if groups.isEmpty || role == .user || role == .system {
                groups.append([row])
            } else {
                groups[groups.count - 1].append(row)
            }
        }

        // 最后一组是不是**光秃秃一条用户消息**（刚回车、首 token 还没回来）——
        // 是的话，上一组这一拍先别折（判据与实测理由都在 `ChatFoldRule`）。
        // ⚠️ 只认"最后一组没有属于它自己的行", 不认 `isStreaming`: 后者要等 `beginTurn` 才为真，
        //    而 `streamStarted` 之前那一小段同样是"只有一句新话"。残缺状态（回合失败 / 中断）下
        //    这一组会一直停在"一条用户消息", 上一组也就一直展开 —— 宁可多露一段答案, 也不白屏。
        let tail = groups[groups.count - 1]
        let awaitingReply = groups.count > 1 && tail.count == 1 && tail[0].message.role == .user

        var out: [ChatBlock] = []
        out.reserveCapacity(rows.count)

        let lastGroup = groups.count - 1

        // 轮末产物的宿主 = 组内**最后一段 assistant 正文**（图卡 / html 卡 / 操作栏 + 账单
        // 都挂在它上面：它们只画在有正文的消息里，所以宿主不可能是工具卡）。
        //
        // ⚠️ 它**未必是组末那一条**：这一轮以工具卡收尾时（模型在工具之后再没说话），
        //    正文在中间 ⇒ 尾巴全插到了工具行**前面**。2026-12-02 boss 截图就是这个：
        //    5 次 `imageGen` 排在「复制/分享 · 00:40 · 5 次调用」**下面**，操作栏夹在整轮
        //    中间。⇒ 这种组把尾巴挪到组末（`tailMoved`）。
        var hostByGroup: [Int: ChatMessage] = [:]
        for (gi, group) in groups.enumerated() {
            for row in group.reversed() where row.message.role == .assistant {
                if case .text = row.message.content { hostByGroup[gi] = row.message; break }
            }
        }
        var tailMoved: Set<UUID> = []

        for (gi, group) in groups.enumerated() {
            let keepOpen = ChatFoldRule.keepOpen(index: gi, count: groups.count,
                                                 tailIsLoneUserRow: awaitingReply)
            // 尾巴该不该挪到组末 —— 判据在 `ChatTailRule`（纯函数, 冒烟能变红）。
            let movedHost: ChatMessage? = {
                let host = hostByGroup[gi]
                guard ChatTailRule.shouldMoveTail(hostId: host?.id,
                                                  lastId: group.last?.message.id,
                                                  isLastGroup: gi == lastGroup,
                                                  turnRunning: store.isStreaming)
                else { return nil }
                return host
            }()
            if let movedHost { tailMoved.insert(movedHost.id) }
            // 这一组从哪一格开始 —— 尾巴只能挂在**本组**产出的最后一块上（见下面 `attachTail`）。
            let groupStart = out.count
            // 嵌套调用（codemode 的 `tools.bash(...)`）在本层**没有自己的行** —— 它们画在父卡
            // 的展开区里。⚠️ 判据是 `attached`（真挂上了父卡），**不是** `parentId != nil`：
            // 按后者判，一处挂错就是那一行从界面上消失；按前者判，挂不上就照常露出来。
            let isNested: (Int) -> Bool = { idx in
                if case .tool(let t) = group[idx].message.content { return attached.contains(t.id) }
                return false
            }
            guard !keepOpen else {
                out.append(contentsOf: group.enumerated()
                    .filter { !isNested($0.offset) }
                    .map { ChatBlock.row($0.element, headTaken: false, tail: nil) })
                Self.attachTail(movedHost, toLastBlockSince: groupStart, in: &out)
                continue
            }
            var runAt: [Int: ToolRun] = [:]
            // ⚠️ 只登记 `foldable` 的段。不可折的段（1 条 / 含 error 等）走普通行路径,
            //    于是它们连"收据"都不出现 —— 形态与改前完全一致。
            // 键用**段首在组内的下标**（不是消息 id）: 遍历是按位置走的, 用位置索引才不会错位。
            // 2026-10-26: 含内层行的段**照样登记**。可折性交给 `ToolRun.foldable` 按**可见行数**判
            // （内层不出顶层行 ⇒ 不进计数）—— 这里再按 `span` 排除一次，会连带把
            // 「codemode + 3 条 bash」这种真的值得折的段也挡住（一个 codemode 就把整段焊死摊开）。
            // ⚠️ `attached` 传**会话级**那份（与上面 `isNested` 同一个 Set）：让 builder 自己按
            // 本组消息现算，跨组挂载的子卡会被它当成"看得见的一行"，与 `isNested` 的结论分家。
            let runs = ToolRunBuilder.runs(in: group.map(\.message), attached: attached)
            for run in runs where run.foldable {
                runAt[run.span.lowerBound] = run
            }

            var i = 0
            while i < group.count {
                if isNested(i) { i += 1; continue }
                if let run = runAt[i] {
                    let row = group[i]
                    let isExpanded = expandedRuns.contains(run.id)
                    out.append(.receipt(run,
                                        authorHead: row.isAuthorHead,
                                        turnStart: row.isTurnStart,
                                        isExpanded: isExpanded,
                                        tail: nil))
                    if isExpanded {
                        // 还原 = 把这段**真实占的那几行**原样放回去（含中间那条 `.think`）。
                        // 段首那行的 head 收据已经画过了 ⇒ `headTaken: true`，否则 `MangoX` 出现两次。
                        // ⚠️ 内层行仍要跳过（它们画在父卡的展开区里）—— 放回来 = 同一张卡出现两次。
                        for k in run.span where !isNested(k) {
                            out.append(.row(group[k], headTaken: k == run.span.lowerBound, tail: nil))
                        }
                    }
                    // ⚠️ 按 `span` 前进, **不是** `memberIds.count` —— 段中间可能夹着 `.think`
                    //    （它不是边界），成员在组内**不连续**。按条数跳会跳少一格, 于是最后
                    //    一条工具"既算进收据、又单独画一行"（2026-10-20 boss 截图实测）。
                    i = run.span.upperBound
                } else {
                    out.append(.row(group[i], headTaken: false, tail: nil))
                    i += 1
                }
            }
            // 尾巴挂**这一组的最后一个块**（不新增块）—— 组末是工具卡时它才真正落在整轮末尾。
            // 组末本来就是那段正文时 `movedHost` 是 nil，尾巴照旧画在正文下面（形态不变）。
            Self.attachTail(movedHost, toLastBlockSince: groupStart, in: &out)
        }

        // ── 轮末的账 ───────────────────────────────────────────────
        // 宿主 = 该组**最后一条 assistant 正文**（不是"最后一条消息"）：账单要贴在
        // "讲完的那段话"下面，而那段话才是 footer 工具条的主人。
        // 组末若是工具卡（模型崩在工具后面、没有收尾正文）⇒ 尾巴**挪到组末**（见 `tailMoved`），
        // 而不是像原来那样原地留在中间、把账单顶到 5 条工具行上面。
        var bills: [UUID: TurnBill] = [:]
        // 2026-11-26: 这一轮写过 html ⇒ 在宿主下面挂一张预览卡。**只有最后一轮真渲染**
        // （`isLive`）—— 理由见 `HtmlPreview.swift` 文件头 ①：LazyVStack 会销毁屏外行，
        // 每张活卡都挂一个 WKWebView 会让滚动变成反复重载。
        var htmlPreviews: [UUID: HtmlPreviewHint] = [:]
        // P21 批 4: 这一轮画出来的图 —— 与 html 同一个宿主、同一套"轮末才上屏"判据。
        var imageCards: [UUID: ImageCardHint] = [:]
        let sid = store.selectedConversationId
        for (gi, group) in groups.enumerated() {
            guard let host = group.last(where: { row in
                guard row.message.role == .assistant,
                      case .text = row.message.content else { return false }
                return true
            }) else { continue }
            // 还在流式的那段不结账；**整个会话在跑时最后一组也不结** ——
            // 工具在跑的间隙里没有正文在流（`isStreaming` 是假的），只看上一条会把半轮当成讲完了。
            if host.message.isStreaming { continue }
            if gi == lastGroup && store.isStreaming { continue }
            let elapsed = sid.flatMap { store.turnElapsed(sid: $0, messageId: host.message.id) }
            let bill = TurnBillBuilder.bill(group: group.map(\.message),
                                            elapsed: elapsed,
                                            root: store.activeProjectPath)
            if !bill.isEmpty { bills[host.message.id] = bill }
            if let hint = HtmlPreviewTarget.hint(
                isLastGroup: gi == lastGroup,
                turnRunning: store.isStreaming,
                pick: HtmlPreviewTarget.pick(in: group.map(\.message),
                                             root: store.activeProjectPath)) {
                htmlPreviews[host.message.id] = hint
            }
            if let hint = ImageCardTarget.hint(
                isLastGroup: gi == lastGroup,
                turnRunning: store.isStreaming,
                items: ImageCardTarget.pick(in: group.map(\.message),
                                            root: store.activeProjectPath)) {
                imageCards[host.message.id] = hint
            }
        }
        return ProjectedChat(blocks: out, bills: bills, children: children,
                             htmlPreviews: htmlPreviews, imageCards: imageCards,
                             tailMoved: tailMoved)
    }

    /// 把这一轮的尾巴挂到**本组产出的最后一块**上 —— **绝不新增块**。
    ///
    /// 为什么不新增（2026-12-02 白屏的教训，`mangox-20261202-162601.log`）：
    /// 上一版把尾巴做成独立的 `.turnTail` 块，`ForEach` 的分支从两路变三路。结果 1023 条消息那个
    /// 会话切过去之后 `documentView` 被估成 **98 944 / 170 490 / 307 776 / 368 534**（同一个会话、
    /// 同一份内容，切三次三个数，还在一次访问里自己往上涨），而 0.4.3 十二次切过去都稳定在
    /// **38 878 ~ 40 467**。视口于是停在"估算出来的底"，那底下没有内容 ⇒ 整片白，
    /// 而 `gap=0` 还成立（它拿估出来的数自证）。
    /// ⇒ **块数与消息数必须同阶**。尾巴是内容的一部分，挂在已有的块里，不另起一格。
    ///
    /// `since` = 本组开始往前的格数。挂不上（这一组一个块都没有）就什么都不做 ——
    /// 这时尾巴本来也无处可挂（没有正文就没有图卡 / 账单可画）。
    private static func attachTail(_ tail: ChatMessage?, toLastBlockSince since: Int,
                                  in out: inout [ChatBlock]) {
        guard let tail, out.count > since else { return }
        switch out[out.count - 1] {
        case .row(let row, let headTaken, _):
            out[out.count - 1] = .row(row, headTaken: headTaken, tail: tail)
        case .receipt(let run, let head, let turnStart, let expanded, _):
            out[out.count - 1] = .receipt(run, authorHead: head, turnStart: turnStart,
                                          isExpanded: expanded, tail: tail)
        }
    }

    /// `You` / `MangoX` 是**角色标签, 原样保留英文**（与 Chat / Trace 同族，见 `Tune.authorLabelSpacing`）。
    private func authorLabel(isUser: Bool) -> some View {
        Text(isUser ? "You" : "MangoX")
            .font(CodexTheme.fontAuthor)
            .tracking(0.3)
            // 两个作者两支队色（2026-12-04 EVA）：MangoX = 荧光绿（品牌/机器这边），You = 次级紫。
            // 亮/暗两档这里**不变**（还是 textTertiary）—— 颜色只在 EVA 档承担"谁在说"。
            .foregroundStyle(AppAppearance.isEVA
                             ? (isUser ? CodexTheme.textSecondary : CodexTheme.accent)
                             : CodexTheme.textTertiary)
    }

    /// 这一轮的尾巴（图卡 / html 卡 / 操作栏 + 账单）—— 只画尾巴，正文由宿主那一行画过。
    ///
    /// ⚠️ 它是**块里的内容**，不是一个块（见 `attachTail`）：块数一旦多出来，长会话的白屏就回来。
    /// ⚠️ 不挂 `authorLabel`、不加回合首间距：它属于宿主那段话，不是新的一轮。
    private func tailBlock(_ host: ChatMessage, proj: ProjectedChat) -> some View {
        MessageBlockView(message: host, store: store,
                         bill: proj.bills[host.id],
                         htmlPreview: proj.htmlPreviews[host.id],
                         imageHint: proj.imageCards[host.id],
                         tailOnly: true)
    }

    private var messageBlocks: some View {
        // 投影**只算一次**：行与轮末账单是它同一趟分组的两个产物（见 `ProjectedChat`）。
        let proj = projectedChat
        return LazyVStack(alignment: .leading, spacing: Tune.chatBlockSpacing) {
            ForEach(proj.blocks) { block in
                switch block {
                case .row(let row, let headTaken, let tailHost):
                    // 这一轮的尾巴被挪到组末了 ⇒ 正文这边**不许再画一遍**
                    // （否则操作栏出现两次、账单算两次）。
                    let tailHere = !proj.tailMoved.contains(row.message.id)
                    VStack(alignment: .leading, spacing: Tune.authorLabelSpacing) {
                        // P16 §03 改动六 · 2026-10-14 boss 拍板: 回合**首行**的作者锚点。
                        // 参考图的解法正是「每回合一枚小标 + 用户消息一个整栏浅灰块」—— 少了小标,
                        // 长用户消息下"谁说的"只能靠位置猜（参考图的那条规则在长消息下会失效）。
                        // ⚠️ `headTaken` 时**不画**：收据已经替这行挂过小标了。
                        if row.isAuthorHead && !headTaken { authorLabel(isUser: row.message.role == .user) }
                        // 正文与尾巴住同一个 `VStack(spacing: 3)`：尾巴挪位前后**间距一模一样**
                        // （外面那层是 5，是给小标用的）。
                        VStack(alignment: .leading, spacing: 3) {
                            MessageBlockView(message: row.message, store: store,
                                             bill: tailHere ? proj.bills[row.message.id] : nil,
                                             children: proj.children[row.message.id] ?? [],
                                             htmlPreview: tailHere ? proj.htmlPreviews[row.message.id] : nil,
                                             imageHint: tailHere ? proj.imageCards[row.message.id] : nil,
                                             showsTail: tailHere)
                            if let tailHost { tailBlock(tailHost, proj: proj) }
                        }
                    }
                    // 回合首间距同理：收据那一步已经加过了，这里再加就是双份。
                    .padding(.top, (row.isTurnStart && !headTaken)
                             ? Tune.chatMessageSpacing - Tune.chatBlockSpacing : 0)
                    .id(block.id)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))

                case .receipt(let run, let head, let turnStart, let isExpanded, let tailHost):
                    // 收据**接管**这一段的作者小标（段首工具行原本挂着它）——
                    // 是"平移"不是"插入"：后面正文的 isAuthorHead/isTurnStart 全不用改。
                    VStack(alignment: .leading, spacing: Tune.authorLabelSpacing) {
                        if head { authorLabel(isUser: false) }
                        VStack(alignment: .leading, spacing: 3) {
                            ToolRunReceiptRow(run: run, isExpanded: isExpanded) {
                                withAnimation(CodexTheme.animFast) {
                                    if isExpanded { expandedRuns.remove(run.id) }
                                    else { expandedRuns.insert(run.id) }
                                }
                            }
                            if let tailHost { tailBlock(tailHost, proj: proj) }
                        }
                    }
                    .padding(.top, turnStart ? Tune.chatMessageSpacing - Tune.chatBlockSpacing : 0)
                    .id(block.id)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }

            if store.isStreaming {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                        .tint(CodexTheme.accent)
                    Text(Copy.streamingIndicator)
                        .font(CodexTheme.fontSmall)
                        .foregroundStyle(CodexTheme.textTertiary)
                }
                .padding(.leading, 4)
                // ⚠️ 流式期的**唯一锚点**。它是 `LazyVStack` 的**孩子** ⇒ `scrollTo` 会为了它
                //    把前面的行实例化出来，落点用的是**量出来的**高度；而末尾哨兵是 `LazyVStack`
                //    的**兄弟**，锚它只能吃"整条懒栈的总高估算" —— 估算偏大时视口停到内容之下 = 白屏。
                //    实测（真机、长回复、2026-10-23）：流式期估算 **22263pt**，落定后真实 **13245pt**，
                //    差 9018pt ⇒ 整片空白，且因为视口下方没有行被实例化，这个估算**永远不会自我纠正**
                //    （boss 报「回车后白屏，连对话完成后都不显示」，切一次会话才好）。
                .id(Self.streamingAnchor)
            }

            // P9-#9: 内容底部探针。⚠️ 必须是**内容树里的真实子视图** —— 它原来挂在
            // `messageBlocks.background(...)` 上，而 `.background` / `.overlay` 的 preference
            // **不向父层传播**（上机实测：内部算得全对、父层恒收 0）⇒ 判据永远是兜底值。
            // `frame(height: 0)` 让它不占高度；`.padding(.top, -spacing)` 抵掉 LazyVStack
            // 在它前面插的那一档块距，否则内容底凭空多 10pt、底部留白从 18 变 28。
            GeometryReader { g in
                Color.clear.preference(key: ChatContentBottomKey.self,
                                       value: g.frame(in: .named("chatScroll")).maxY)
            }
            .frame(height: 0)
            .padding(.top, -Tune.chatBlockSpacing)
        }
        .padding(.horizontal, Tune.chatHPadding)
        .padding(.vertical, Tune.chatVPadding)
        .frame(maxWidth: Tune.chatColumnWidth, alignment: .leading)  // 内容 + 2×水平内边距, 与 Composer 内容宽同源 (Tune.chatContentWidth)
        .frame(maxWidth: .infinity, alignment: .center)
        // ⭐ 2026-12-08：内容树的身份 = **哪个会话** × **内容在不在**。
        //
        // 治的是 `LazyVStack` 的**低估**：它对未实例化的行只能给估算高，而我们落底是
        // `scrollTo` **直接跳过去**的 ⇒ 中间那些行一辈子不被实例化 ⇒ 估算永不自我纠正。
        // 现场（`mangox-20261208-121913.log`，24 条消息 = 6 正文 8500 字 + 8 思考 + 10 工具，
        // 投影出 18 块）：`doc=1142`、`y=317`（= 上限，滚轮滚不动）、而**只有末尾那块
        // 「📁 新目录」被实例化**（它自己就 ~1100pt）—— 1142 ≈ 那一块 + 块距，其余 17 块
        // 按 0 算。`gap=0` / `void=0` 那些判据在低估的文档上照样成立，于是四条一起假绿。
        // ⚠️ `nudgeForRealLayout` 救不了这种：内容被判定比视口还矮 ⇒ **没有可滚的行程** ⇒
        //    挪不动 ⇒ 一行都实例化不出来（现场 `retry-forced doc0=1142 doc1=1142`，五拍一样）。
        //
        // 唯一的解法是**换一层身份、让懒栈从零重量一遍**，而且要在**内容真的到位之后**那一下
        // 才量 —— 光靠会话 id 不够：replay 未命中时 `loadMessagesForSwitch` 先把 `messages`
        // 置空（P10.5 先切再渲染），身份在**空态**就建好了，内容随后才落地 ⇒ 量得太早。
        // ⇒ 把"空 / 非空"编进身份：空态建一次、落地再建一次，第二次才带着 18 块量。
        // 这也解释了"切走再切回就好"—— 那一次恰好赶在内容到位之后（或是缓存命中，没有空态那一段）。
        //
        // ⚠️ 身份只许编「会话 id」和「空/非空」这两件，**不许绑 `messages.count`** ——
        //    绑了就是流式每追加一条把整棵树重建一遍（每 chunk 141ms 起）。
        .id("\(store.selectedConversationId?.uuidString ?? "nil")#\(store.messages.isEmpty ? "e" : "n")")
        .animation(CodexTheme.animMessage, value: store.messages.count)
    }
}

// MARK: - 底层滚动量（诊断日志用，2026-11-05）

/// 底层 `NSScrollView` 的三个真实数字。`weak` 持有 —— 它归 SwiftUI 的滚动容器所有。
///
/// 存在的唯一目的：白屏到底是**过冲**还是**欠冲**，只有这三个数能回答。
/// `gap = doc - y - vp` ⇒ `0` 贴底 / 正数欠冲 / 负数过冲。
final class ChatScrollMetrics {
    weak var scrollView: NSScrollView?

    func snapshot() -> (y: CGFloat, doc: CGFloat, vp: CGFloat)? {
        guard let sv = scrollView, let doc = sv.documentView else { return nil }
        return (sv.contentView.bounds.origin.y, doc.frame.height, sv.contentView.bounds.height)
    }

    /// **诊断专用**（2026-12-08）：把文档视图树"视口里有多少东西"数出来。
    ///
    /// 为什么需要它：白屏时 `doc` 有高度（1142pt）、`gap` 也不为 0，但屏幕是白的 ——
    /// 几何读数分不出「内容真的不在」和「内容在但没画」。这一条数的是**视图**：
    ///   · `inView = 0` ⇒ 视口里一个子视图都没有 = 真的空；
    ///   · `inView > 0` 但有内容看不见 ⇒ 画了不显（颜色/裁切/不透明度）。
    /// ⚠️ 递归只走 4 层：SwiftUI 的中间层很深，全走会把日志写成树。
    func dumpDocumentTree(_ tag: String) {
        guard let sv = scrollView, let doc = sv.documentView else { return }
        let visible = sv.contentView.bounds
        var total = 0, inView = 0
        func walk(_ v: NSView, _ depth: Int) {
            total += 1
            let r = v.convert(v.bounds, to: doc)
            if r.intersects(visible), r.width > 1, r.height > 1 { inView += 1 }
            guard depth < 4 else { return }
            for s in v.subviews { walk(s, depth + 1) }
        }
        for s in doc.subviews { walk(s, 1) }
        Log.scroll("tree", ["tag": tag,
                            "docH": String(format: "%.0f", doc.frame.height),
                            "sub": "\(doc.subviews.count)",
                            "views": "\(total)",
                            "inView": "\(inView)",
                            "clipY": String(format: "%.0f", visible.origin.y),
                            "clipH": String(format: "%.0f", visible.height)])
    }

    /// 白屏的**唯一有效动作**: 替用户滚一下（就是档案里那个"滚轮救回来"的外力）。
    ///
    /// ── 现场读数（2026-11-27 第二次，`mangox-20261127-113732.log`，1023 条）──
    /// | 拍 | 锚 | doc | y | 说明 |
    /// |----|----|-----|---|------|
    /// | i=0 | `mat` | 39547 | 34684 | 锚真实行 ⇒ 内容**是**实例化了、量到了 |
    /// | i=1~3 | `tail` | 105207 | 38793 | 换成锚哨兵，文档高当场涨到 105207 |
    /// | settle | — | 105207 | **104453** | 0.24 秒后视口被推到虚高底，下面一行都没有 |
    /// | retry ×5 | `tail` | 105207 | **104453** | 五拍同一个数，`bottom=0 age=na` 一直到底 |
    ///
    /// 两个结论：
    /// ① **不是"内容没实例化"** —— i=0 那一拍成功量过（39547）。是**后来**被推到虚高底，
    ///    而那个位置没有任何行 ⇒ `LazyVStack` 没有理由去重算，于是它**永不自我纠正**。
    /// ② 所以"再 `scrollTo` 一次"必然无效：落点还是 104453，**位移没变**。位移不变 ⇒ 没有
    ///    滚动事件 ⇒ 没有布局 ⇒ 没有实例化。五拍重试就是这么变成五个空动作的。
    ///
    /// ⇒ 唯一有效的动作 = **先真的滚开一屏，再落到（此刻量出来的）底**。滚开会强迫
    ///   `LazyVStack` 把新视口里的行实例化、把文档高重量一遍；那之后落底才落在真内容上。
    ///   这也解释了"切会话 / 滚轮能救"：它们都是**位移真的变了**的那一下。
    ///
    /// ⚠️ 拿不到 `scrollView`（SwiftUI 私有层级变了）时返回 nil，调用方照旧走 `scrollToTail`
    ///    —— 退化成今天的行为，不会更糟。
    /// ⚠️ 上滚 3 次而不是 1 次: 一次滚动只让**新滚进视口**的那一段实例化，高度是一段一段长出来的。
    /// ⚠️ 返回值只用来**记账**，别拿 `after == before` 判"没用"：实测 11:51 那一拍两笔都是
    ///    40192，紧接着的落底却把文档高量成 137922 —— 挪开的效果要下一帧才回写。
    /// ⚠️ 它只是**前置动作**，落底仍归 `scrollToTail`（一处实现，别在这儿再写第二份落底逻辑）。
    @discardableResult
    func nudgeForRealLayout() -> (before: CGFloat, after: CGFloat)? {
        guard let sv = scrollView, let doc = sv.documentView else { return nil }
        let clip = sv.contentView
        let vh = max(1, clip.bounds.height)
        let before = doc.frame.height
        // ⚠️ 3 次是**实测**选的，不是随手写的：同一份 1023 条会话各冷启 4 次，
        //    3 次落在 `band=88`（健康），改 5 次反而出现 `band=244` —— 挪得越远，
        //    懒栈重算出来的文档高涨得越离谱（实测 40817 → 213775），落点跟着漂。
        for _ in 0..<3 {
            let y = clip.bounds.origin.y
            // 已在顶（滚不动）时改往下 —— 目的只是"位移必须变"，方向无所谓。
            let step = y > vh ? y - vh * 0.9 : min(before - vh, y + vh * 0.9)
            clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: max(0, step)))
            sv.reflectScrolledClipView(clip)
            doc.layoutSubtreeIfNeeded()
        }
        clip.scroll(to: CGPoint(x: clip.bounds.origin.x,
                                y: max(0, doc.frame.height - vh)))
        sv.reflectScrolledClipView(clip)
        doc.layoutSubtreeIfNeeded()
        return (before, doc.frame.height)
    }
}

/// 把 SwiftUI `ScrollView` 底下的 `NSScrollView` 捞出来：塞一个 0 尺寸的**真实 NSView**，
/// 再 `enclosingScrollView` 往上走。
///
/// ⚠️ 这是 SwiftUI 的私有实现层级。**拿不到就保持 nil**（日志记 `probe=na`），
///    **不许**改成"遍历子视图树找 NSScrollView" —— 版本一变就是崩，而它只是一条诊断日志。
///    拿不到时的退路：用内容底探针（`ChatContentBottomKey`）的读数判方向，精度差一截。
private struct ChatScrollBridge: NSViewRepresentable {
    let metrics: ChatScrollMetrics

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        attach(v)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { attach(v) }

    /// 挂上来这一刻`enclosingScrollView` 往往还是 nil（滚动容器尚未把它收进文档视图），
    /// 所以补两次重试 —— 三次都没拿到就认了（`probe=na`）。
    private func attach(_ v: NSView) {
        for delay in [0.0, 0.15, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak v, weak metrics] in
                guard let v, let metrics, metrics.scrollView == nil else { return }
                metrics.scrollView = v.enclosingScrollView
            }
        }
    }
}

// MARK: - Side chat (P6.3.1)

/// 快照提示条: 侧问会话常驻顶部 — 中性 chrome 条 (非告警样式), 右端唯一 accent = 跳回源会话。
struct SideChatBanner: View {
    let info: SideChatInfo
    var canJump: Bool
    var onJump: () -> Void
    @State private var hovering = false

    /// fork 时刻紧凑格式: 今天只报时间, 跨天报 M/d HH:mm。
    ///
    /// ⚠️ 格式器**只建一次**：`DateFormatter()` 的构造要读 locale / calendar / 时区，
    ///    是毫秒级的；而 `timeText` 每次 body 重算都会求值（流式期这条横幅跟着每 chunk 走）。
    ///    贵的是**建实例**，改 `dateFormat` 不贵 —— 所以是两个定格式器，不是每次改一个。
    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let mdhmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    private var timeText: String {
        let f = Calendar.current.isDateInToday(info.at) ? Self.hmFormatter : Self.mdhmFormatter
        return f.string(from: info.at)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(CodexTheme.textMuted)
            Text("源会话快照 · 含 \(info.turns) 轮上下文 · \(timeText) fork · 主线新消息不同步")
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            Button(action: onJump) {
                Text("前往源会话")
                    .font(.system(size: 11, weight: canJump ? .medium : .regular))
                    .foregroundStyle(hovering && canJump ? CodexTheme.accent : CodexTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .disabled(!canJump)
            .opacity(canJump ? 1 : 0.4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(CodexTheme.bgSidebar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(CodexTheme.divider).frame(height: 1)
        }
    }
}

extension ChatView {
    /// 侧问空态 (DB 空消息起步 — 模型有记忆, 界面无历史): 引导文案替代 WelcomeView。
    var sideEmptyState: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(CodexTheme.bgElevated)
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(CodexTheme.textSecondary)
            }
            .frame(width: 46, height: 46)
            Text("直接提问，模型已了解源会话上下文")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CodexTheme.textPrimary)
            if let side = store.activeSideChat {
                Text("来自「\(side.parentTitle)」的快照 · 含 \(side.turns) 轮上下文")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textMuted)
            }
        }
        .padding(.top, Tune.welcomeTopPadding + 40)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - Block renderer

struct MessageBlockView: View {
    let message: ChatMessage
    @ObservedObject var store: ChatStore
    /// 这一轮的账 —— **只在该轮末条正文上非 nil**（见 `ChatView.projectedChat`）。
    /// 账号宿主是消息而不是轮，所以它跟着这一行走：换会话 / 重排 / 懒加载都不需要额外的账本。
    var bill: TurnBill? = nil
    /// 这张工具卡的**嵌套调用**（codemode 脚本里的 `tools.bash(...)`）—— 由 `ChatView.projectedChat`
    /// 按 `ToolCall.parentId` 归组进来。它们不出顶层行, 在这一行的展开区里画。
    var children: [ToolCall] = []
    /// 这一轮写过的 html（2026-11-26）—— 与 `bill` 同一个宿主，理由也同一个：跟着行走。
    var htmlPreview: HtmlPreviewHint? = nil
    /// 这一轮画出来的图（P21 批 4）—— 同宿主。**它排在 html 前面渲染**（见 body 里那条注释）。
    var imageHint: ImageCardHint? = nil
    /// 要不要画尾巴（图卡 / html 卡 / 操作栏 + 账单）。`false` = 尾巴被挪到组末去了，
    /// 由那一块末尾的 `tailBlock(...)` 画 —— 不关掉的话尾巴会出现两次、账单算两次。
    var showsTail: Bool = true
    /// 只画尾巴、不画正文。`tailBlock(...)` 用它：正文已经在宿主那行画过了。
    var tailOnly: Bool = false
    @State private var hovering: Bool = false
    /// P7-M6c: 大图预览 (sheet, 不开独立 NSWindow — P4.2 尺寸控制坑)。
    @State private var previewAttachment: Attachment?
    /// 用户消息的展开态 —— 长消息折叠 (判据在 `UserMessageFold`)。**只活在这个视图实例里**:
    /// 滚出屏再滚回来、或换会话, 都回到折叠态。有意如此 —— 同 `ThinkingCardView` 的取舍,
    /// "上次点开过"不该变成全局默认。
    @State private var userExpanded = false
    /// 「分享」按钮的五态 —— 点了立刻回报, **失败不许静默** (失败是一个词, 不是没反应)。
    /// `rendering` 是 2026-11-26 加的: 这一轮带网页产物时要先离屏截一张图（异步，几百毫秒），
    /// 中间**必须**有个反馈 —— 否则点下去几百毫秒什么都不变，用户会以为没点上再点一次。
    private enum ShareState { case idle, rendering, copied, tooLong, failed }
    @State private var shareState: ShareState = .idle
    /// 分享图的配色跟随当前外观 (`adaptive()` 是动态色, 离屏渲染必须显式给环境)。
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !tailOnly {
                // ⚠️ P16 §03 改动三：用户消息的附件挪进了整栏块**内**（见 `userBubble`）——
                //    这里只留给非用户消息（助手消息理论上不带附件，但这条通用路径保持原样）。
                if message.role != .user, let atts = message.attachments, !atts.isEmpty {
                    attachmentRow(atts)
                }
                content
            }
            if tailOnly || showsTail { tail }
        }
        .onHover { hovering = $0 }
        .sheet(item: $previewAttachment) { att in
            attachmentPreview(att)
        }
    }

    /// 这一轮的**尾巴**：图卡 → html 卡 → 「复制 / 分享 / 记忆 / 重新生成」+ 账单。
    ///
    /// ⚠️ 单独抽出来是因为它**未必贴在正文下面**：这一轮以工具卡收尾时，尾巴要排到组末、
    ///    工具行之后（见 `ChatView.projectedChat` 的 `tailMoved`）。原来它硬编码在 body 里，
    ///    于是 5 次 `imageGen` 全排到了账单下面（2026-12-02 boss 截图）。
    ///    拆成"正文"与"尾巴"两块之后，位置由投影决定，渲染这边不掺和。
    @ViewBuilder private var tail: some View {
        // P21 批 4: 这一轮画出来的图 —— **排在 html 上面**，顺序写死。
        //
        // 理由（§06）: **视觉先于阅读**，而且固定顺序让人记得住位置。按产生时间排会让
        // 位置每次都变，"我上次看到的那张图在这儿"就再也不成立了。
        if let imageHint {
            ImageCard(hint: imageHint, store: store)
                .padding(.top, 10)
                .padding(.bottom, 6)
        }
        // 这一轮的 html 产物（2026-11-26）—— **夹在正文和账单之间**。
        //
        // 位置是 boss 定的（第一版放在最末、账单下面，被否）: 正文讲的是"我做了什么"，
        // 卡就是那件事**本身**，两者要连着看；而账单（footer 右侧那个 chip）是"花了多少"，
        // 属于收尾信息。卡放到账单后面会被那行小字隔开，读起来像附注。
        if let htmlPreview, let root = store.activeProjectPath, !root.isEmpty {
            HtmlPreviewCard(hint: htmlPreview, root: root)
                .padding(.top, 10)
                .padding(.bottom, 6)
        }
        if let raw = rawText {
                // 这一行**同时**装两样东西 —— 左：「复制 / 分享 / 记忆 / 重新生成」（hover 才现）,
                // 右：这一轮的账（常驻）。
                //
                // 为什么不给账另起一行（2026-10-22 贴截图拍下的）: 另起一行会让两排小字
                // 同基线 / 同字号 / 同灰度, 读起来像同一组东西的下半截 —— 分不出哪排是动作。
                // 而**本行的高度本来就在文档流里常驻**（`footerToolbar` 的注释）, 于是塞进去
                // 一分版面都不多占, 悬停长按钮时右侧也不动。
                HStack(spacing: 8) {
                    if message.role == .user { Spacer(minLength: 0) }
                    footerToolbar(raw: raw)
                        // 0.5 → 0 (2026-10-14 review): 常驻半亮的按钮从第二条消息起就成第二层噪点,
                        // 与正文抢注意力。改 hover 才现。
                        // ⚠️ `opacity(0)` **不摘除命中测试** ⇒ 必须同时关 hitTest, 否则成了
                        //    "看不见但能点到" —— 在消息下方那片空白里点一下就会复制/重新生成。
                        //    用 `opacity` 而非 `.hidden()` / 条件渲染: 18pt 高度照留, hover 时不跳。
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                        .animation(.easeInOut(duration: 0.15), value: hovering)
                    if let bill {
                        Spacer(minLength: 8)
                        TurnBillChip(bill: bill, root: store.activeProjectPath, store: store)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
    }

    // MARK: - 附件 (P7-M6c: 缩略图行 + 大图预览; replay 从 events 同源渲染)

    private func attachmentRow(_ atts: [Attachment]) -> some View {
        HStack(spacing: 6) {
            ForEach(atts) { att in
                thumbnail(att)
                    .onTapGesture { previewAttachment = att }
            }
            // P16 §03 改动三：前导 `Spacer()` 改成**后置** —— 附件跟随左对齐，不再被推到右缘。
            // 原来的 `.padding(.bottom, 2)` 一并去掉：块内那个间距由容器的 `spacing: 10` 管。
            Spacer(minLength: 0)
        }
    }

    /// 88×66 圆角缩略 (scaledToFill 裁切; 点击开大图)。
    private func thumbnail(_ att: Attachment) -> some View {
        Group {
            // P9-#12: 解码结果按路径缓存, 滚动/流式重算不再重复 IO
            // ⚠️ 走**缩略**那条 (88pt × 2x = 176px): 这里要的是"塞进 88×66 的样子",
            //    拿原图来 `scaledToFill` 等于每次重绘都从全尺寸位图重采样一次。
            //    大图 sheet / 正文图另有通路 —— 它们要原图像素（说明行读的就是 `pixelsWide`）。
            if let img = ImagePipeline.cachedThumbnail(atPath: att.path, maxPixels: 176) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(CodexTheme.bgSidebar)
                    .overlay(Image(systemName: "photo")
                        .foregroundStyle(CodexTheme.textMuted))
            }
        }
        .frame(width: 88, height: 66)
        .clipped()
        .cornerRadius(6)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(CodexTheme.border.opacity(0.4), lineWidth: 1))
        .contentShape(Rectangle())
        .help("点击查看大图")
    }

    /// 大图 sheet: 原图 scaledToFit + 点击背景/Esc/按钮关闭 (Esc 为 sheet 默认)。
    private func attachmentPreview(_ att: Attachment) -> some View {
        VStack(spacing: 10) {
            if let img = ImagePipeline.cachedImage(atPath: att.path) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 900, maxHeight: 620)
            } else {
                Text("图片已不存在 (附件文件被移动或删除)")
                    .font(CodexTheme.fontSmall)
                    .foregroundStyle(CodexTheme.textMuted)
                    .padding(40)
            }
            Text("\(att.fileName) · \(att.pixelWidth)×\(att.pixelHeight)")
                .font(CodexTheme.fontTiny)
                .foregroundStyle(CodexTheme.textMuted)
            Button("关闭") { previewAttachment = nil }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(CodexTheme.bgBase)
        .contentShape(Rectangle())
        .onTapGesture { previewAttachment = nil }
    }

    @ViewBuilder
    private var content: some View {
        switch message.content {
        case .text(let s):
            if message.role == .user {
                userBubble(s, attachments: message.attachments ?? [])
            } else {
                MarkdownView(text: s, isStreaming: message.isStreaming,
                             basePath: store.activeProjectPath)
            }
        case .think(let s):
            ThinkingCardView(text: s, id: message.id, isStreaming: message.isStreaming)
        case .tool(let tool):
            // 嵌套调用（codemode 的 `tools.bash(...)`）带着**自己的**审批状态与回调进来 ——
            // 父卡的 decision 不能替子卡表态（那是两次独立的批准）。
            ToolCallCardView(tool: tool,
                             decision: store.toolDecisions[tool.id],
                             onApprove: { store.approveTool(tool.id) },
                             onDeny: { store.denyTool(tool.id) },
                             onAlwaysAllow: { store.alwaysAllowTool(tool.id) },
                             children: children.map { c in
                                 ToolCallCardView.Nested(
                                     tool: c,
                                     decision: store.toolDecisions[c.id],
                                     onApprove: { store.approveTool(c.id) },
                                     onDeny: { store.denyTool(c.id) },
                                     onAlwaysAllow: { store.alwaysAllowTool(c.id) })
                             },
                             // 2026-12-09: 等审批期间用户补的那句（恰好一条时才给）
                             queuedSupplement: store.queuedSupplement?.text,
                             onRetractQueued: retractQueuedCallback(store.queuedSupplement))
        case .plan(let q):
            PlanQuestionCardView(question: q)
        case .compaction(let before, let after, let reason, _):
            // 第 4 位（`firstKeptEntryID`）**渲染侧暂时不用** —— 分界线还是按时间画。
            // 它存在的意义是以后把线对齐到真实切点、并回 JSONL 捞 summary（见 MessageModels）。
            // ⚠️ 别顺手把它删成 `_` 之外的写法：`_` 在这里是**明确的"知道但不用"**。
            compactionMarker(before: before, after: after, reason: reason)
        }
    }

    /// 上下文压缩标记 (A) —— 一条细线夹一行小字, 居中。
    ///
    /// 为什么是**分界线**而不是卡片: 它描述的是"历史在这里断开", 不是一次发言。
    /// 卡片会跟工具卡抢同一层视觉, 而这件事应该在读完一整段之后才被注意到。
    ///
    /// 配色只取中性 token: `divider` 画线、`textTertiary` 写字 (在内容面上 4.86:1, 过 AA)。
    /// ⚠️ **不许用 `textMuted`** —— 那一档是**图标**色 (3.2:1), 拿它写字是既有约定里明令禁止的;
    /// 也**不许用琥珀** (思考专用) 或红 (错误专用): 压缩是正常事件, 不是告警。
    private func compactionMarker(before: Int, after: Int, reason: String) -> some View {
        HStack(spacing: 8) {
            compactionHairline
            Text(Copy.compactedMarker(reason: reason, before: before, after: after))
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.textTertiary)
                .lineLimit(1)
                .fixedSize()
            compactionHairline
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .help(Copy.compactedMarkerHelp)
    }

    private var compactionHairline: some View {
        Rectangle()
            .fill(CodexTheme.divider)
            .frame(maxWidth: .infinity)
            .frame(height: 1)
    }

    private var rawText: String? {
        guard case .text(let s) = message.content else { return nil }
        return s
    }

    // MARK: - 消息底部工具条 (hover 才现; 高度常驻在文档流里, 所以不抖)

    private func footerToolbar(raw: String) -> some View {
        HStack(spacing: 10) {
            footerButton("doc.on.doc", "复制", label: "复制") { copyToPasteboard(raw) }

            // 分享 = 这条正文渲染成图片进剪贴板 (不弹窗、不落盘、不发任何对外请求)。
            // 只给助手消息 —— 用户消息的内容本来就在他手上, 要分享也是转发截图。
            if message.role == .assistant {
                footerButton(shareIcon, "把这条回复存成图片放进剪贴板", label: LK(shareLabel)) {
                    shareAsImage(raw)
                }
            }

            // P3.7: 保存为记忆 (沉淀为全局知识条目, 带会话溯源)
            footerButton("bookmark", "保存为记忆", label: "记忆") {
                store.saveAsMemory(raw, sessionId: store.selectedConversationId)
            }

            if message.role == .assistant {
                // ⚠️ 临时撤下 (boss 2026-10-14 要求) —— **功能全留着**, 只是不再有显示入口:
                //    · KnowledgeStore.distillMemoryFromCurrentSession()  ← 保留
                //    · ChatStore 的 distillRunning / distillOutcome 转发   ← 保留
                //    · ChatBottomBar 的提炼结果 banner                    ← 保留
                //    ⇒ 该方法因此**当前无视图调用点**(可正常编译, Swift 不报未引用方法)。
                //    恢复 = 去掉这一块的注释即可; 未删是为了"暂时"二字 —— 删掉就没有回程票了。
                // footerButton(store.distillRunning ? "hourglass" : "wand.and.stars",
                //              LK(store.distillRunning ? "提炼中…" : "提炼本会话 → 待审核记忆"),
                //              label: LK(store.distillRunning ? "提炼中…" : "提炼"),
                //              disabled: store.distillRunning) {
                //     store.distillMemoryFromCurrentSession()
                // }
                if !message.isStreaming {
                    footerButton("arrow.clockwise", "重新生成", label: "重新生成") { store.regenerate() }
                }
            }
        }
    }

    /// 图标 + 文字标签 (裸图标不解释, 猜谜界面不要有)
    private func footerButton(_ icon: String, _ help: LocalizedStringKey,
                              label: LocalizedStringKey? = nil,
                              disabled: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                    .frame(width: 12)
                if let label {
                    Text(label)
                        .font(.system(size: 9))
                }
            }
            .foregroundStyle(CodexTheme.textTertiary)
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func copyToPasteboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: - 分享成图片 

    /// 图标先变 (一眼看出"成了/没成"), 文字再说清是哪一种。
    private var shareIcon: String {
        switch shareState {
        case .idle:                    return "photo.on.rectangle"
        case .rendering:               return "hourglass"
        case .copied:                  return "checkmark"
        case .tooLong, .failed:        return "exclamationmark.triangle"
        }
    }

    /// ⚠️ 用 `L()` 取词 + 调用处 `LK()` 包一层 —— 与 `ToolPhase.label` 同款。
    /// 直接把中文塞进 `LocalizedStringKey` 属性也能工作, 但会落进接线门的"未接线"一类
    /// (它只看字面量开引号前的前缀), 白白多一条要人分诊的假阳性。
    private var shareLabel: String {
        switch shareState {
        case .idle:      return L("分享")
        case .rendering: return L("出图中…")
        case .copied:    return L("已复制图片")
        case .tooLong:   return L("太长 · 改用复制")
        case .failed:    return L("出图失败")
        }
    }

    /// 出图 + 进剪贴板。实测同步 **180ms(短回复) ~ 460ms(顶到 2100pt 上限)**。
    ///
    /// 2026-11-26 起这一条**可能**是异步的: 这一轮带网页产物时要先离屏截一张图
    /// （`HtmlSnapshot`，异步、几百毫秒）。所以先置 `rendering`，抓图与出图都在 `Task` 里跑。
    /// 2026-12-01 起**图片也进分享图**（`imageHint`）—— 但图是同步取的
    /// （`ImagePipeline.cachedImage` 是纯 `NSCache` 查询），所以它**不改变**这条路的异步性：
    /// 有网页产物才进 `Task`，只有图的时候仍然是原来那条同步快路。
    private func shareAsImage(_ raw: String) {
        let items = imageHint?.items ?? []
        let caption = message.timestamp.formatted(date: .numeric, time: .shortened)
        let dark = colorScheme == .dark
        let hint = htmlPreview
        guard let hint, let root = store.activeProjectPath, !root.isEmpty else {
            // 老路径：纯正文（+ 这一轮的图），同步出图。
            apply(MessageImageShare.copyImage(
                text: raw, basePath: store.activeProjectPath, caption: caption,
                dark: dark, imageItems: items))
            return
        }
        shareState = .rendering
        let basePath = store.activeProjectPath
        let name = (hint.path as NSString).lastPathComponent
        Task { @MainActor in
            // 快照尺寸 = 卡片里那块图的逻辑尺寸；2x 位图由 `HtmlSnapshot` 自己出。
            let snap = await HtmlSnapshot.capture(
                fileURL: URL(fileURLWithPath: root).appendingPathComponent(hint.path),
                readAccessRoot: URL(fileURLWithPath: root),
                size: CGSize(width: Tune.shareWidth - Tune.sharePadding * 2,
                             height: Tune.shareHtmlPreviewHeight))
            // 快照失败（nil）不报错 —— 降级成文件名条, 图照样出（判据在 `MessageImageShare.png`）。
            apply(MessageImageShare.copyImage(
                text: raw, basePath: basePath, caption: caption, dark: dark,
                imageItems: items, htmlName: name, htmlSnapshot: snap))
        }
    }

    private func apply(_ result: MessageImageShare.Result) {
        switch result {
        case .copied:   shareState = .copied
        case .tooLong:  shareState = .tooLong
        case .failed:   shareState = .failed
        }
        // 1.8 秒回常态 —— 按钮 hover 才现, 不回落的话下次 hover 还挂着上一句话
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if shareState != .rendering { shareState = .idle }
        }
    }

    // MARK: - 用户消息块

    /// 用户消息：**左对齐整栏块**（P16 §03 改动三）—— 原先是「右对齐尾部气泡」。
    ///
    /// ⚠️ 为什么不是「保留气泡、只改成左对齐」：气泡的判据是「短消息」，圆角 + 内边距在长文本下
    /// 会把整栏切成一块块；整栏块在任意长度下边界都稳定，且它与代码块、工具行**共用同一个底**
    /// （`bgCard`）⇒ 一整页只剩「纸」和「块」两种材质。
    /// ⚠️ 代价明写：短消息（三个字）时看着「空」。本版接受 —— 短消息在 MangoX 的使用里是少数。
    /// ⚠️ 附件从「块外独立一行」挪进块**内顶部**，跟随左对齐（见 `attachmentRow`）。
    /// ⚠️ 作者小标（回合首行 `You` / `MangoX`）**不住在这里** —— 它画在 `messageBlocks` 的回合
    /// 首行，因为那是「**回合**」的概念；用户消息只是恰好常常是回合首行（P16 §03 改动六）。
    private func userBubble(_ s: String, attachments atts: [Attachment]) -> some View {
        let pending = message.pendingDelivery == true
        return VStack(alignment: .leading, spacing: 10) {
            if !atts.isEmpty {
                attachmentRow(atts)
            }
            userBody(s)
            if pending {
                pendingSteerFooter
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodexTheme.userBubbleFill)
        .clipShape(RoundedRectangle(cornerRadius: CodexTheme.radiusLg))
        // 2026-12-09: 排队中的补充画成**虚线框** —— 它还没进上下文，长得不能跟"已送出"
        // 一样；实心框会让人以为模型已经看见了。
        .overlay(
            RoundedRectangle(cornerRadius: CodexTheme.radiusLg)
                .strokeBorder(pending ? CodexTheme.thinking.opacity(0.55) : .clear,
                              style: StrokeStyle(lineWidth: 1, dash: pending ? [3, 3] : []))
        )
    }

    /// 排队中 / 没确认送到 —— 两种"这句话还没进上下文"的说明，外加撤回入口。
    ///
    /// ⚠️ 判据分两层：`pendingDelivery` 是**落库的事实**（重启后还在），`isQueuedSteer`
    /// 是**此刻还排在 pi 队列里**。两者都有 = 排队中；只有前者 = 排队期间 App 崩过，
    /// 那句可能既没送出去也没了 —— 必须说实话，不能画成正常消息。
    @ViewBuilder
    private var pendingSteerFooter: some View {
        let queued = store.isQueuedSteer(message.id)
        HStack(spacing: 6) {
            Circle()
                .fill(queued ? CodexTheme.thinking : CodexTheme.textMuted)
                .frame(width: 5, height: 5)
            Text(queued ? L("等待插入 · 这个操作跑完才送到") : L("没确认送到 · 重启前的排队消息"))
                .font(CodexTheme.fontTiny)
                .foregroundStyle(CodexTheme.textTertiary)
            if queued, store.canRetractSteer(message.id) {
                Button(action: { store.retractQueuedSteer(message.id) }) {
                    Text(L("撤回"))
                        .font(CodexTheme.fontTiny)
                        .foregroundStyle(CodexTheme.textTertiary)
                        .underline()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 审批卡上「撤回」的回调：带附件的**不给**（`clear_queue` 不返还图片）。
    private func retractQueuedCallback(_ entry: ChatStore.PendingSteer?) -> (() -> Void)? {
        guard let entry, !entry.hasImages else { return nil }
        return { store.retractQueuedSteer(entry.messageID) }
    }

    /// 用户消息正文。短文本就是一条 `Text`; 长文本走折叠 —— 判据与切分在 `UserMessageFold`,
    /// 为什么必须有这一层 (占屏 + `Text(整段)` 是平方级) 写在那里。
    @ViewBuilder
    private func userBody(_ s: String) -> some View {
        if UserMessageFold.shouldFold(s) {
            foldedUserText(s)
        } else {
            Text(s)
                .font(CodexTheme.fontBody)
                .foregroundStyle(CodexTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)   // 用户消息正文同样可选中复制
        }
    }

    /// 折叠态 = 预览 6 行 + 一行「还有 N 行 · 展开」; 展开态 = **固定高滚动区**。
    /// ⚠️ 展开态**按行渲染** (`LazyVStack`), 不是 `Text(全文)` —— 后者是平方级的。
    ///    只实例化可见行, 所以 1 万行和 100 行的展开代价一样。
    /// ⚠️ 提示必须报出**确切行数**: "还剩 1196 行"和"内容被吞了"是两件事。
    @ViewBuilder
    private func foldedUserText(_ s: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if userExpanded {
                ScrollView(.vertical, showsIndicators: true) {
                    // ⚠️ `split` 出的是 `[Substring]`（一个数组 + 若干切片），**不逐行复制字符**；
                    //    `String` 化发生在 `LazyVStack` 的行构造里，只有可见行会付。
                    //    原来用 `components(separatedBy:)`：一条 3000 行的消息，每拍（body 每次
                    //    重算）都先复制出 3000 个 `String`，而这一层**本来就已经是惰性渲染的**
                    //    —— 那笔分配是白付的。
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(SplitLines.rows(s).enumerated()),
                                id: \.offset) { _, line in
                            userLine(line)
                        }
                    }
                }
                .frame(maxHeight: UserMessageFold.expandedMaxHeight)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(UserMessageFold.previewLines(s).enumerated()),
                            id: \.offset) { _, line in
                        userLine(line)
                    }
                }
            }

            Button {
                withAnimation(CodexTheme.animFast) { userExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: userExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                    Text(userExpanded
                         ? Copy.userMessageCollapse
                         : Copy.userMessageExpand(hiddenLines: UserMessageFold.hiddenLineCount(s)))
                        .font(CodexTheme.fontTiny)
                }
                .foregroundStyle(CodexTheme.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// 一行。**空行写成一个空格** —— `Text("")` 高度为 0, 空行会被吃掉, 观感与原文不符。
    /// 吃 `Substring` 而不是 `String`：调用方切行时不必为每一行复制一份字符
    ///（`StringProtocol` 那个 `Text` init 与 `verbatim:` 同义, 不过本地化）。
    private func userLine(_ line: Substring) -> some View {
        (line.isEmpty ? Text(verbatim: " ") : Text(line))
            .font(CodexTheme.fontBody)
            .foregroundStyle(CodexTheme.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if SMOKE
// MARK: - 冒烟探针（B3 性能基线）

/// 让冒烟能**量到真实那条投影路径**（`CaseChatPerf`）。
///
/// 为什么要这层壳：`ChatView` 的存储属性里有一堆 `@State private`，Swift 的
/// memberwise init 会因此**降到 private** ⇒ 别的文件根本 `ChatView(store:)` 不出来；
/// 而 `projectedChat` 又藏在 `private` 嵌套类型后面。若为了测量在外面另写一份
/// "轻量版投影"，量的是**另一段代码** —— 真那段退化成平方级时它照样绿。
/// 所以这里只开两道最小的缝：造一个真 `ChatView`、跑一次真投影，不暴露任何结构。
///
/// ⚠️ 只活在 `-D SMOKE` 里：App 构建（`xcodebuild`）中这段不存在。
struct SmokeChatProjection {
    private let view: ChatView

    init(store: ChatStore) { view = ChatView(store: store) }

    /// 跑一次投影，返回块数。**返回值必须被调用方累加** —— 否则计时循环可能被优化掉，
    /// 量出来的是"空转"而不是投影。
    func run() -> Int { view.smokeProjectionBlockCount() }
}

extension ChatView {
    fileprivate func smokeProjectionBlockCount() -> Int { projectedChat.blocks.count }
}
#endif
