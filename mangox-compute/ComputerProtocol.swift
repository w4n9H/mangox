//
//  ComputerProtocol.swift
//  mangox-compute (P18 批 1b): 与 `mangox-computer.ts` 之间的**一问一答**。
//
//  ⚠️ 形状必须是**自描述**的: 解析器只认字段名, 不认"第几个参数"。改字段名 = 两边一起改,
//     所以每个字段都写清楚它为什么存在 —— 这层协议是 TS 与 Swift 之间唯一的契约,
//     写歪了不会编译报错, 只会静默读到 nil(同 `MANGOX_BOCHA_KEY` 那条"契约 token"的纪律)。
//
import Foundation

/// 一条请求。⚠️ 只留**真要用的 op** —— 工具面是"越小模型越不会选错"。
enum ComputerRequest: Decodable {
    /// 探活 + 报告辅助功能权限状态。App 侧用它判断"该不该在界面上提示去系统设置授权"。
    case ping
    /// 读某个 App 的前台窗口树, 返回已经整形好的文本。
    ///
    /// ⚠️ **参数是 `app` 不是 `pid`**: 模型只说得出 App 名字, 说不出此刻的 pid;
    ///    定位(pid)由本机做 —— 见 `ComputerTarget.pick`。空串 = 当前前台 App。
    ///
    /// 🔺 2026-11-19 加 `scope`（截图口径, 只在 `includeImage` 为真时有意义）:
    ///    有的浮窗 / 弹层 CG 层有、AX 树里一个字都没有, 只有"拍屏幕上那块区域"才看得见;
    ///    而窗口被别的 App 挡住、或拖出屏幕一半时, 又只有"只取窗口自己的表面"拍得到正文。
    ///    两件事结构上互相补不上 ⇒ 交给模型按当下的处境选, 缺省 `.screen`（眼见即所得）。
    ///    ⚠️ 认不出的值落回 `.screen` 而不是报错: 见 `ComputerShotRule.ImageScope.parse`
    ///    （这个方向偏保守的那一侧, 理由写在那儿）。
    ///
    /// 🔺 P2（2026-12-11）加 `from`: **长窗口的第二页**。缺省 1 = 第一页（老行为一字不变）。
    ///    取值就是行编号（`AXSnapshot.Row.number`）—— 回执末行给出的 `read(from: 121)` 可以
    ///    原样照抄。⚠️ 它**不给编号加偏移**: 第 2 页第一行的编号仍然是 #121, 否则模型拿
    ///    "第 2 页的第 1 行"去 `act` 会打到别处, 而回执里一个错字都没有。
    case read(app: String, includeImage: Bool, scope: ComputerShotRule.ImageScope, from: Int)
    /// 动一下界面(批 2b)。
    ///
    /// ⚠️ `op` 收的是**原始字符串**, 不是 `ComputerAction`: 认不出来的 op 要能带着原字
    ///    回一句"不认识", 而不是在解码阶段变成一句 `dataCorrupted` 的机器话。
    ///    ⚠️ `seq` **没有默认值**: 缺了就是"没读过就想动", 必须拒 —— 给它一个 0 当默认,
    ///    等于给"先读再动"开了一个静默的后门。
    ///    `direction` 只 `scroll` 用(`up` / `down`)。缺了**不在解码阶段填默认值**: "没说往哪滚"
    ///    与"往下滚"是两件事, 猜一个等于替模型做决定(判据那边会拒并说清)。
    ///    🔺 批 3a 加 `point`: **坐标只是一种输入方式, 不是一种绕过** —— helper 会先把它翻译回
    ///    元素(`AXUIElementCopyElementAtPosition`), 再在快照里认出那是第几号, 之后判据照旧跑在
    ///    元素上。所以 `index` 与 `point` 互斥(两个都给直接拒, 见 `ComputerPointRule`)。
    case act(app: String, op: String, index: Int, seq: Int, text: String,
             direction: String, point: ComputerPoint?)
    /// 按坐标点一下 —— **不经过任何元素**(第四档, 2026-11-10)。
    ///
    /// ⚠️ 为什么不复用 `act` 的 `point`: 那条路的语义是"坐标只是一种输入方式, 它会先被翻译回
    ///    元素, 之后判据照旧跑在元素上"(`ComputerProtocol.swift:29` 那句)。而这一档要服务的
    ///    恰恰是**翻译不回来**的界面(微信主窗 5 节点 / 覆盖率 0%, 自绘画布, 游戏)。
    ///    把两件事塞进同一个 op, 等于给那九条判据开一个"有时候没有元素"的第二语义 ——
    ///    而判据的输入一变, 它就不再是同一条判据了。
    ///
    /// ⚠️ `seq` 在这里同样必填: 坐标是照着**某一份快照**的窗口几何算出来的, 没有 seq 就不知道
    ///    它对着哪个窗口 —— 而窗口挪动是常态(实测微信一小时挪了三次)。
    case tap(app: String, point: ComputerPoint?, seq: Int)
    /// 往**当前焦点**里写一段字, 可选按一次回车 —— 第五档(2026-11-10)。
    ///
    /// ⚠️ 为什么不复用 `act` 的 `setValue`: 那条路要求先把目标**翻译回元素** —— 而这一档要服务的
    ///    正是翻译不回来的界面(微信的 `CopyElementAtPosition` 永远回 `AXApplication` 自己),
    ///    所以 `setValue` 在微信上**结构性地**用不了。键盘事件不认元素, 它的语义就是"往焦点里写"。
    ///
    /// ⚠️ `seq` 必填, 与 `tap` 同族: 拿它判"这份快照说的还是此刻这个进程吗"。打字不依赖窗口几何,
    ///    但它依赖**焦点在谁那儿** —— App 重启过之后焦点归谁没人知道, 而键一敲就落进去了。
    ///
    /// ⚠️ `submit` **缺省是 `false`, 解码层也不填 true**: 回车在不少 App 里等于"发出去 / 确定",
    ///    而这两件事都撤不回。只写不交是安全的那一半, 要交就得显式要。
    case type(app: String, text: String, submit: Bool, seq: Int)
    /// 按一串键，可选修饰键 —— 第六档（2026-11-19）。
    ///
    /// ⚠️ 为什么不并进 `type`：那条是"往焦点里**写内容**"，这一条是"**按一下**"。
    ///    方向键不改内容，`⌘A` 选中全文，`Delete` 删东西，回车会发出去 —— 风险不在一条线上，
    ///    合起来就没法分别设门（同 `tap` 与 `type` 各自一档的理由）。
    ///
    /// ⚠️ 键名收成**字符串数组**（`["shift+right","right"]`）而不是结构化对象：
    ///    解析与拒绝的理由都在 `ComputerKeyStroke.parse` + `ComputerKeysRule` 一侧，
    ///    协议层只搬字节 —— 在这里做校验，模型看到的就是一句机器话，而不是"哪个键名不认识"。
    /// ⚠️ `seq` 必填，与 `type` 同族：键盘事件发给"当前焦点"，App 重启过之后焦点归谁没人知道。
    case keys(app: String, strokes: [String], seq: Int)
    /// 打开(或切到前台)一个 App —— P18 批 2d。
    /// ⚠️ 为什么不复用 `act`: 打开一个 App **不动它里面的任何东西**, 与"在 Dock 上点一下图标"
    ///    同一件事; 而"进去之后能做什么"仍然由操作面那道门管(`actBundles`)。两件事两个 op,
    ///    授权也就落在两道不同的门上(读面 vs 操作面)。
    /// ⚠️ 没有它, 「用计算器算 100×5」在计算器没开时**结构上做不到**: 读不到 ⇒ 没有窗口树
    ///    ⇒ 也没有编号可动。
    ///
    /// 🔺 2026-11-09 加 `url`: **浏览器导航只能走这条路**。实测两个浏览器的地址栏在 AX 层
    ///    都没有导航手段 —— Safari 的 `confirm` 回 ok 但页面 9 秒不动, Chrome 的 `press`
    ///    同样 ok 但页面不动。所以"打开某个网址"不落在 `act` 上, 而是落在 `open` 上:
    ///    语义就是"让系统用这个 App 打开这个地址"。空串 = 老行为(只打开/切前台)。
    case open(app: String, url: String)

    /// 登记一个会话的作用域（P1, 2026-12-12）。**同一令牌再发一次 = 更新**。
    ///
    /// ⚠️ 为什么作用域要从 env 挪到这个 op: helper 从"每会话一份进程"变成**全 App 一份**
    ///    常驻之后，七个作用域字段就不再是"进程的属性"了 —— N 个会话共用一条 socket，
    ///    唯一能分开它们的东西是**请求信封里的令牌**。留在 env 里 ⇒ 只有第一个会话有作用域，
    ///    而且改一次设置就得重启进程（那正是 P1 要消掉的代价）。
    ///
    /// ⚠️ 它**不带 `app` 之类的参数**，也不改变任何 op 的语义：它是"这个令牌能看什么"，
    ///    而不是"这一条请求能做什么"。所以它是信封的一半，不是动作的一种。
    case sessionOpen(scope: ComputerSessionScope)
    /// 注销。会话收尾时发 —— 不发也不会立刻出事（进程会一直记着这条令牌），
    /// 但那等于让授权活过一个已经结束的会话（见 `ComputerSessionRegistry.maxSessions`）。
    case sessionClose

    private enum CodingKeys: String, CodingKey {
        case op, app, includeImage, index, seq, text, direction, point, url
        /// 会话令牌（P1, 2026-12-12）。⚠️ 它是**信封**字段，与 `op` 平级。
        ///
        /// ⚠️ 只有 `session_open` / `session_close` 读它 —— 其余 op 的令牌由 `ComputerEnvelope`
        ///    统一取（见那边）。放在同一组 `CodingKeys` 里是因为 JSON keyed container 只认
        ///    `CodingKeys` 里有的键，两处各写一组只会多一处会漂的东西。
        case session
        /// `session_open` 的作用域本体。⚠️ 不复用 `read` / `act`：那两个字已经是 op 名
        ///    （`op:"read"`），拿它们当字段名就是 `{"op":"session_open","read":[…]}` ——
        ///    读代码的人分不清那个 `read` 是"读这个 op" 还是"读面名单"。
        case scope
        /// 截图口径（`screen` / `window`, 2026-11-19）。⚠️ 线上键名是 `imageScope`
        /// 而**不是** `scope`: 与 `includeImage` 同一个前缀, 两端各写一次时要能一眼对上
        /// ——`strokes` 那次漂移（扩展发 `strokes`、这里读 `keys`）就是这么来的。
        case imageScope
        /// 打字那一档要不要补一次回车(第五档)。**布尔, 缺省 false** —— 见 `case type` 上那段。
        case submit
        /// 动作本身(`press` / `setValue` / `focus` / `scroll`)。⚠️ 不能复用 `op` ——
        /// 那个位置装的是信封类型(`act`), 两个语义塞进一个键, 读代码的人分不清哪个是哪个。
        case action
        /// 按键那一档的键名数组（第六档）。⚠️ 不复用 `text` —— 那个位置是"要写进去的字",
        /// 而这里是"要按哪些键"; 混用一个键, 一条把 `keys` 当 `text` 发的请求会被
        /// **静默当成"按一个叫 right+shift 的键"**, 而不是报错。
        /// ⚠️ 线上键名是 `strokes`（**不是** `keys`）: `keys` 已经是这一档的 op 名,
        ///    再用它当字段名就成了 `{"op":"keys","keys":[…]}` —— 两端各写一次必然漂,
        ///    而漂了之后 helper 看到的是**空数组**, 回执说「没给要按的键」。
        ///    2026-11-19 实测正是这样（扩展发 `strokes`、这里读 `keys`）⇒ 一次都没按成。
        case strokes
        /// 分页起点（P2）。⚠️ 不复用 `index`: 那个是**动作目标**（第几号元素，`act` 用），
        ///    而这里是**读的窗口起点**。两个语义塞进一个键, 一条把 `index` 当 `from` 发的
        ///    请求会被静默当成"从第 3 项开始读"而不是报错。
        case from
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let op = try c.decode(String.self, forKey: .op)
        switch op {
        case "ping": self = .ping
        case "read":
            self = .read(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                         includeImage: try c.decodeIfPresent(Bool.self, forKey: .includeImage) ?? false,
                         scope: ComputerShotRule.ImageScope.parse(
                            try c.decodeIfPresent(String.self, forKey: .imageScope)),
                         // ⚠️ `from` **在解码层夹到 ≥ 1**: 0 / 负数只可能是扩展那边算错了
                         //    (比如 `last + 1` 少加了 1), 而那件事的正确回执是"给你第一页",
                         //    不是一句 `dataCorrupted` —— 模型会把后者当成故障重试同一个参数。
                         from: max(1, try c.decodeIfPresent(Int.self, forKey: .from) ?? 1))
        case "act":
            self = .act(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                        op: try c.decodeIfPresent(String.self, forKey: .action) ?? "",
                        index: try c.decodeIfPresent(Int.self, forKey: .index) ?? 0,
                        seq: try c.decodeIfPresent(Int.self, forKey: .seq) ?? -1,
                        text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                        direction: try c.decodeIfPresent(String.self, forKey: .direction) ?? "",
                        // ⚠️ 形状不合法(比如 `point: 3`)在这里就**抛解码错** ——
                        //    不能让"坐标读坏了"悄悄退化成"按编号"(那条路 index=0 会被判据拒,
                        //    但报的原因会是"没有 #0", 与真实原因无关)。
                        point: try c.decodeIfPresent(ComputerPoint.self, forKey: .point))
        case "tap":
            // `point` 缺了**不在解码层填** —— 让 server 拒并说清"要点哪儿";
            // 解码层回一句机器话, 模型只会当成故障重试。
            self = .tap(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                        point: try c.decodeIfPresent(ComputerPoint.self, forKey: .point),
                        seq: try c.decodeIfPresent(Int.self, forKey: .seq) ?? -1)
        case "type":
            // 空 `text` 交给 server 拒(并说清"要写什么"): 解码层回一句机器话,
            // 模型只会当成故障重试。`submit` 缺省 false —— 见 `case type` 上那段。
            self = .type(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                         text: try c.decodeIfPresent(String.self, forKey: .text) ?? "",
                         submit: try c.decodeIfPresent(Bool.self, forKey: .submit) ?? false,
                         seq: try c.decodeIfPresent(Int.self, forKey: .seq) ?? -1)
        case "keys":
            // 空数组 / 认不出的键名都交给 server 拒（并说清是哪个键不认识）：
            // 解码层抛一句 `dataCorrupted`，模型只会当成故障重试。
            self = .keys(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                         strokes: try c.decodeIfPresent([String].self, forKey: .strokes) ?? [],
                         seq: try c.decodeIfPresent(Int.self, forKey: .seq) ?? -1)
        case "open":
            // 空 `app` 交给 server 拒(并说清"打开哪个")+ 解码阶段回一句机器话,
            // 模型只会把 `dataCorrupted` 当成故障重试。
            // `url` 同理: **校验在 server**(只放行 http/https), 这里只搬字段 ——
            // 解码层拒掉的话, 模型看到的是"参数坏了", 而真实答案是"这个 scheme 不行"。
            self = .open(app: try c.decodeIfPresent(String.self, forKey: .app) ?? "",
                         url: try c.decodeIfPresent(String.self, forKey: .url) ?? "")
        case "session_open":
            // ⚠️ 这里与上面几条**反过来**：缺 `scope` 就在解码层抛，不走"交给 server 拒"。
            //    那几条是给**模型**看的（一句机器话会让它重试），而这条的两端都是我们自己的
            //    代码 —— 缺字段只可能是两端协议漂了，越早炸越好（同 `point: 3` 那条）。
            guard let s = try c.decodeIfPresent(ComputerSessionScope.self, forKey: .scope) else {
                throw DecodingError.dataCorruptedError(forKey: .scope, in: c,
                                                       debugDescription: "session_open 缺 scope")
            }
            self = .sessionOpen(scope: s)
        case "session_close":
            self = .sessionClose
        default:
            // 不认识的 op 要说清楚, 不能默默当成 ping —— 否则扩展侧改名之后会读到"一切正常"。
            throw DecodingError.dataCorruptedError(forKey: .op, in: c,
                                                   debugDescription: "未知 op: \(op)")
        }
    }
}

/// 一张截图。**base64 走 JSON** —— 协议是一行 JSON + `\n`, 没有二进制帧。
///
/// ⚠️ `mimeType` 不是废话: 扩展侧要把它原样填进 `ImageContent.mimeType`, 填错了 pi 那边
///    会当成损坏的附件(而错误信息与"图拍坏了"长得一样)。
struct ComputerImage: Encodable {
    let mimeType: String
    let data: String
}

/// 一条应答。`ok == false` 时 `error` **必须**非空 —— 回执是给模型看的, 空错误会让它重试同一个动作。
struct ComputerResponse: Encodable {
    let ok: Bool
    /// `read` / `act` 成功时的文本; 失败时为 nil。
    let text: String?
    /// 失败原因(人话)。模型靠它决定"换条路"还是"报告给用户"。
    let error: String?
    /// `ping` 时回: 本机辅助功能权限是否已授予。
    let trusted: Bool?
    /// `ping` 时回: 屏幕录制权限是否已授予(批 3c)。**另一份 TCC** —— 与辅助功能互不覆盖。
    let screenRecording: Bool?
    /// `read` / `act` 之后, 这个 App 的**最新快照序号**。模型下一次动作必须带它。
    ///
    /// ⚠️ 没有这个字段, "编号过期"这件事就只能靠模型自己记时间 —— 它记不住,
    ///    也没人会因此看到红灯, 只会看到"点了没反应"。
    let seq: Int?
    /// `read` 且用户给这个 App 勾了「视觉」时的截屏(批 3c; 2026-11-10 从「图片」改名)。
    ///
    /// ⚠️ 图**不参与**任何授权判断: 它是读的第二种表示, 像素里没有编号 ⇒ 进不了动作面。
    ///    它带回来的唯一目的是"文本读不出时让模型看一眼"。
    /// ⚠️ 必须是 `var` 而不是 `let`: `let` 带初值的属性**不会**进 memberwise init,
    ///    于是 `.success(text:seq:image:)` 报 `extra argument 'image'`(实测踩过)。
    var image: ComputerImage? = nil

    static func success(text: String) -> ComputerResponse {
        ComputerResponse(ok: true, text: text, error: nil, trusted: nil,
                         screenRecording: nil, seq: nil)
    }

    static func success(text: String, seq: Int) -> ComputerResponse {
        ComputerResponse(ok: true, text: text, error: nil, trusted: nil,
                         screenRecording: nil, seq: seq)
    }

    /// 带图的那一条: 文本照旧, 图附在后面。
    ///
    /// ⚠️ 图与文本**必须同时给**: 只给图 ⇒ 模型失去了编号(动不了); 只给文本 ⇒ 兜底没发生。
    static func success(text: String, seq: Int, image: ComputerImage) -> ComputerResponse {
        ComputerResponse(ok: true, text: text, error: nil, trusted: nil,
                         screenRecording: nil, seq: seq, image: image)
    }

    static func failure(_ message: String) -> ComputerResponse {
        ComputerResponse(ok: false, text: nil, error: message, trusted: nil,
                         screenRecording: nil, seq: nil)
    }

    static func pong(trusted: Bool, screenRecording: Bool) -> ComputerResponse {
        ComputerResponse(ok: true, text: nil, error: nil, trusted: trusted,
                         screenRecording: screenRecording, seq: nil)
    }
}

/// 一帧请求 = **会话令牌** + op 本体（P1, 2026-12-12）。
///
/// ⚠️ 令牌是**信封**，不是 op 的关联值：每一个 op 都要它，而它不改变任何 op 的语义。
///    塞进每个 case 的关联值 ⇒ 六处签名全要跟着改，而且"没带令牌"与"带了空令牌"会
///    分叉成两种形状 —— 前者在哪一层拒、拒成什么样，取决于哪个 op 先被改坏。
///    做成信封之后只有一处判断（`ComputerServer.dispatch`），未登记的令牌一律拒。
struct ComputerEnvelope {
    /// 会话令牌。空串 = **没带** ⇒ 调用方一律拒（空不是"默认会话"）。
    let session: String
    let request: ComputerRequest

    private enum Keys: String, CodingKey { case session }

    init(session: String, request: ComputerRequest) {
        self.session = session
        self.request = request
    }
}

extension ComputerEnvelope: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        // 缺键与空串同义：都当"没带令牌"。⚠️ 不给默认令牌 —— 那等于给"忘带"开一条静默后门。
        self.session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        // 同一个 decoder 再解一遍 op 本体：`ComputerRequest` 的 `CodingKeys` 里没有 `session`，
        // 多出来的键在 keyed container 里本来就被忽略。
        self.request = try ComputerRequest(from: decoder)
    }
}

/// 一行的读写。**帧 = 一行 JSON + \n** —— 不用长度前缀, 因为一次往返只有一条消息,
/// 而且换行分隔在 `nc`/日志里肉眼可读(排查 socket 问题时这点很值钱)。
enum ComputerFraming {
    static func encode(_ response: ComputerResponse) -> Data {
        var data = (try? JSONEncoder().encode(response)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// 解一帧。⚠️ 返回的是**信封**（令牌 + op），不是裸 op —— 见 `ComputerEnvelope`。
    static func decode(_ line: String) -> ComputerEnvelope? {
        guard let d = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ComputerEnvelope.self, from: d)
    }
}
