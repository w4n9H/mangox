//
//  ComputerHost.swift
//  P18 批 1: `mangox-compute` 这条**本机进程**的生命周期。
//
//  两个"为什么它必须是个独立可执行文件"的理由(决定了这层不能省):
//   ① **崩溃隔离**: AX 树是别人家的进程给的, 形状完全不受控(递归引用、超大子树、
//      `kAXErrorCannotComplete`)。解析崩在 App 里 = 整个 App 没了, 连聊天记录都来不及存。
//      ⚠️ 2026-10-29 实测更正: 原来这里写的是"权限归属 —— 系统弹窗里出现的名字是
//      mangox-compute, 用户勾的是什么一眼看得出"。**这条不成立**: helper 是 MangoX 的子进程,
//      TCC 按 responsible process 记账 ⇒ 列表里**只有 MangoX**, mangox-compute 从不出现。
//      (证据: 列表里从来没有它, 而批 1/2b 的读一直都能成功。)
//   ② **作用域收缩**: helper 只听一条 unix socket, 而且只认**自己人**(见 `PeerCheck`)。
//      App 进程里跑着 Keychain、数据库、网络凭据 —— 让"读界面"这段代码住在同一个进程里,
//      等于把那些东西的可见范围也一起交出去了。
//
//  ⚠️ 本类**只管进程与环境**, 不判任何业务: "能不能读某个 App" 在 `ComputerScope`,
//     "读出来长什么样" 在 `AXSnapshot`, "哪些动作恒拒" 在 `ComputerRedline`。
//

import Foundation

@MainActor
final class ComputerHost {

    /// **全 App 一份**（P1, 2026-12-12）。
    ///
    /// ⚠️ 这里原来是"一个会话一份"（`PiRpcTransport` 各持一个实例）。改成单例要同时成立三件事，
    ///    少一件就会退化成"更糟的每会话一份"：
    ///     ① **作用域随令牌走**（不是进程属性）—— 否则共享一份进程就得为不同作用域反复重启；
    ///     ② **连接并发**（helper 侧）—— 否则一次慢读把所有会话堵在 `accept` 上；
    ///     ③ **收会话只撤令牌**（不是收进程）—— 否则关一个窗口就把别人的助手也关了。
    ///    三条都落在 P1 里了（见 `mangox-compute/ComputerServer.swift` 的 `SessionTable`）。
    static let shared = ComputerHost()

    // MARK: - 契约 token

    /// ⚠️ 这几个串是**契约**: 逐字进子进程的 env, 改一个字母两边就得一起改,
    ///    而且**不会编译报错**(只会静默读到 nil)。`run.sh` 有门把它们钉在两侧。
    static let sockEnvKey = "MANGOX_COMPUTE_SOCK"
    /// 会话令牌（P1, 2026-12-12）：pi 里那个扩展拿它换作用域。
    ///
    /// ⚠️ 作用域**不再走 env**（那七个键全撤了）：env 是进程启动那一刻定死的，而 helper
    ///    常驻之后"启动那一刻"早就不等于"这条请求"。令牌 + `session_open` 才是能改的那种。
    static let sessionEnvKey = "MANGOX_COMPUTE_SESSION"
    /// helper 用它做**进程树校验**: 只有 MangoX 自己(以及它的子孙, 也就是 pi)能连上来。
    ///
    /// ⚠️ 值是 **App 自己的 pid**, 不是 pi 的: helper 由 App 起, pi 也由 App 起 ⇒
    ///    pi 是 App 的子进程, "App 的子孙"这一个判据两个都覆盖了。**不必**先知道 pi 的 pid
    ///    (那是起 helper 时还不存在的信息 —— 顺序上 helper 得先于 pi 起)。
    static let peerPidEnvKey = "MANGOX_COMPUTE_PEER_PID"
    /// helper 探活用(父进程没了就自杀, 免得留一个握着辅助功能权限的孤儿)。
    static let parentPidEnvKey = "MANGOX_COMPUTE_PARENT_PID"

    /// 人类接管(批 3b → P1 改成**逐会话**): "这一档有人在键鼠旁边" ⇒ 装那条只看不注入的事件监听。
    ///
    /// ⚠️ P1 起它不再是 env 键：helper 常驻，而"这一档有没有人在"是按会话档位判的
    ///    （`ApprovalMode.expectsHumanAtKeyboard`），所以它随 `session_open` 的
    ///    `scope.takeover` 一起下发。**装上是单向的**（事件监听没有干净的"卸掉"路径）。
    static let helperExecutableName = "mangox-compute"

    // MARK: - 两条会**静默失效**的路径 (提成纯函数, 好让冒烟能断言)

    /// helper 在 App 包里的位置。
    ///
    /// ⚠️ 为什么值得一条判据: 拷错位置(`Contents/MacOS` 写成 `MacOS`)时 `Process.run()`
    ///    抛 "No such file", 而用户看到的现象只是"读不到界面" —— 中间**没有任何红灯**
    ///    (实测踩过一次: dstPath 写错, 文件确实被拷进包了, 只是不在能执行的地方)。
    static func helperPath(bundlePath: String) -> String {
        bundlePath + "/Contents/MacOS/" + helperExecutableName
    }

    /// socket 路径。`home` 与 `id` 都是参数 ⇒ 冒烟能指到夹具目录(同 `agentRootOverride` 的纪律:
    /// 落盘相关的判据必须能改根, 否则测试会写进真实 `~/.mangox`)。
    ///
    /// ⚠️ 名字里带 `id` 而不是固定名: 两个 MangoX 实例(正式版 + 自己编的 debug 版)同时开着时,
    ///    固定名会让后起的那个 `bind` 失败, 而先起的那个还握着权限 ⇒ 模型静默读到老的那份。
    static func socketPath(home: String, id: String) -> String {
        home + "/.mangox/compute-" + id + ".sock"
    }

    /// 这个路径上**真的有人在听吗**（不是"文件在不在"）。
    ///
    /// ⚠️ 为什么要这一条（2026-11-13 boss 实测）: `start()` 原来只等**文件出现**就返回路径,
    ///    而"文件在"有两种: ① helper 正听着 ② helper 绑过又没了(它的 SIGTERM 处理器当时
    ///    不 unlink, 见 `installTerminationCleanup`)。第 ② 种下 App 会把路径发下去、把扩展挂上,
    ///    然后这一整轮每一次 `computer_read` 都是 `ECONNREFUSED` ——
    ///    而模型看到的是"连不上", 人看到的是"设置页勾着"。
    ///    ⇒ 判据必须是**连一次**(connect 成功 = backlog 里有监听者), 不是 `fileExists`。
    ///
    /// connect 之后立刻 close: helper 会 accept 到一个空连接, `recv` 返回 0 就关掉,
    /// 不产生任何请求、不改任何状态(它的 accept 循环本来就是串行的, 多一个空连接零代价)。
    /// ⚠️ `nonisolated`: 它只做一次 `connect` 系统调用, 不碰任何状态 —— 而判据要能在
    ///    任意上下文里调(冒烟的等待循环、后台探测), 绑在 `@MainActor` 上只会逼调用方 await。
    nonisolated static func socketIsListening(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = path.utf8
            // 留一格给结尾的 NUL —— `sun_path` 是 C 串, 写满就没有终止符了。
            let n = min(bytes.count, buf.count - 1)
            buf.copyBytes(from: Array(bytes.prefix(n)))
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, size) == 0
            }
        }
        return ok
    }

    /// 扫掉 `<home>/.mangox/compute-*.sock` 里**没人在听**的那些。
    ///
    /// ⚠️ 为什么要有它（2026-11-13）: 死 socket 不会自己消失 —— 实测攒了 4 个
    ///    (11-10 / 11-11 / 14:37 / 15:38), 每个都指向一条**没人听的路径**。
    ///    危害不是占几字节, 是**排查时会把它当成"进程还没起"**, 于是往错的方向查半天。
    ///    App 的 `stop()` 和 helper 自己的信号处理器现在都会删各自那一个, 但**两边都漏掉的
    ///    情况永远存在**(比如上一个 MangoX 实例被强杀) ⇒ 这里兜底。
    ///
    /// ⚠️ 判据是**连一次**, 不是看文件: 文件在有两种意思, 而只有"有人在听"才该留。
    ///    连接成功 = accept backlog 里有监听者 ⇒ 那条是别人的(可能另一个 MangoX 实例的),
    ///    **一个字节都别动**。
    /// ⚠️ 只碰 `compute-<UUID>.sock` 这个名字形状, 目录里别的东西一概不看。
    nonisolated static func sweepDeadSockets(home: String) {
        let dir = home + "/.mangox"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names where name.hasPrefix("compute-") && name.hasSuffix(".sock") {
            let path = dir + "/" + name
            if socketIsListening(path) { continue }
            unlink(path)
        }
    }

    // MARK: - 状态

    /// ⚠️ **全 App 只有这一份进程**（P1, 2026-12-12），不再是"一个会话一份"。
    ///
    ///    前情（为什么当年是每会话一份，以及那套为什么现在不成立）：
    ///    2026-11-12 定的是"每个会话 spawn 一个 helper"，理由是 `takeover` 取自会话档位
    ///    （`approvalMode.expectsHumanAtKeyboard`）⇒ 两个会话作用域不同 ⇒ 共享的那一份会被
    ///    反复重启，而 socket 路径每次 spawn 都换 UUID ⇒ 先起的会话拿着旧路径**永远连不上**。
    ///    ⇒ 当时选了"隔离优先"，代价是 N 份进程、N 次 TCC、所有会话排队在同一个串行 `accept` 上。
    ///
    ///    🔺 2026-12-12 boss 报了三件事，把那笔账翻了过来：
    ///       ① 团队模式动不动起 3~4 个 helper；② 每个都握着两份 TCC；
    ///       ③ "启动慢"导致只看一眼屏幕的验证任务失败（实测不是启动慢，是 `start` 在主线程上
    ///          等就绪 × N，见 P0 那段）。
    ///    翻过来的前提是两条**结构性**改动，不是"合并一下试试"：
    ///      ① 作用域改成**随令牌走**（`ComputerSessionScope` + `session_open`）⇒ 不再有
    ///         "作用域变了就得重启进程"这件事，`takeover` 也不例外；
    ///      ② helper 的连接改成**并发** ⇒ 一个慢读不再堵住别的会话。
    ///    少任何一条，共享一份都会退化成"更糟的每会话一份"。
    ///
    ///    ⚠️ 所以本类的生命周期责任变成两条：**会话收 ⇒ 撤令牌**（`unregister`），
    ///       **App 退 / 进程崩 ⇒ 收进程**（`stop`）。`PiRpcTransport.shutdown()` 负责前者，
    ///       门在 `T-HOST` + `run.sh` ③v。

    private var process: Process?
    private(set) var socketPath: String?
    /// 这个 App 实例的 socket 名后缀（一次运行一个，不再每会话换）。
    private var socketId: String?
    /// 在册的会话令牌 → 作用域。**收会话只撤这一条**（P1）。
    ///
    /// ⚠️ 这份账本是 App 侧的唯一依据："这个会话还开着吗"。它与 helper 里的表**不共享内存**，
    ///    所以两处都要维护：这里丢了 ⇒ 收尾时撤不掉（helper 里那条法令活到 App 退出）；
    ///    helper 里丢了 ⇒ 那条会话的所有请求都被拒。`unregister` 两处都动。
    private var registered: [String: ComputerSessionScope] = [:]

    /// 后台就绪确认的令牌（2026-12-11）。
    ///
    /// ⚠️ 必须按**令牌**认领，不能按"进程还活着"：确认回来的时候，`stop()` 或新一次
    ///    `start()` 可能已经换过一个进程了；旧回调若无条件动手，会 terminate 掉**新**的那个
    ///    —— 典型的"过期回调杀掉新对象"，而且症状是"助手莫名其妙没了"。
    private var readinessToken: UUID?

    /// 起 helper, 返回 socket 路径。**`nil` = 没起来 ⇒ 调用方不要挂扩展、也不要给 env**
    /// （只挂不给 env ⇒ 工具每次都回"未启用"; 那还不如不挂, 免得模型白试）。
    ///
    /// ⚠️ **幂等**（P1）：进程在跑就直接返回同一条路径，作用域不再参与判断 ——
    ///    它现在随令牌走（`register`），而"进程按旧名单办"那个坑**结构上消失了**
    ///    （helper 里根本没有一份"进程级名单"可旧）。
    /// ⚠️ **空作用域不再由这里判断**：这里不知道任何会话的作用域。那道门的判据挪到了
    ///    调用方（`PiRpcTransport.spawnProcess` 只在 `!computerBundles.isEmpty` 时才调本函数），
    ///    以及 helper 侧（未登记令牌 ⇒ 一律拒）。两处合起来仍然等于"没开这一档就零成本"。
    func start(home: String = NSHomeDirectory(),
               peerPid: pid_t = ProcessInfo.processInfo.processIdentifier,
               bundlePath: String = Bundle.main.bundlePath) -> String? {
        if let socketPath, process?.isRunning == true { return socketPath }
        // 进程不在（从没起过 / 崩了 / 被系统杀了）⇒ 旧的必须收干净再起新的。
        if process != nil || socketPath != nil { stop() }

        // 起新的之前先把历代残留清掉（只清**没人在听**的, 见 `sweepDeadSockets`）。
        Self.sweepDeadSockets(home: home)

        let id = socketId ?? UUID().uuidString
        socketId = id
        let sock = Self.socketPath(home: home, id: id)
        let exe = Self.helperPath(bundlePath: bundlePath)
        guard FileManager.default.isExecutableFile(atPath: exe) else { return nil }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = [sock]
        var env = ProcessInfo.processInfo.environment
        // ⚠️ 作用域**一个都不下发**（P1）：这七个键从协议里撤掉了。留一个写在这儿，
        //    helper 也读不到（它已经不读 env 了）—— 那是"看起来在配、其实没人看"的假线索。
        env[Self.peerPidEnvKey] = String(peerPid)
        env[Self.parentPidEnvKey] = String(peerPid)
        p.environment = env

        // ⚠️ **退出原因必须留一条记录**（2026-11-13 现场）: 老板报"12 秒读完之后 compute 进程
        //    就没了、socket 文件还在", 事后**完全无法归因** —— 没有崩溃报告, helper 的 stderr
        //    又被 `errPipe` 收走没人看。而 `terminationReason` 正好把两种死法分开:
        //      `.exit`             = 它自己退了(包括被 SIGTERM 收掉 —— 我们的处理器里就是 exit(0))
        //      `.unhandledSignal`  = 被信号打死(SIGKILL / 崩在信号上), 那才是"无故消失"
        //    ⇒ 下次再发生, `~/.mangox/log` 里就有死因, 不用再猜。
        //    ⚠️ 必须在 `run()` **之前**装上: 装晚了, 死得早的那个一条都记不下来。
        Self.watchProcess(p)

        do {
            try p.run()
        } catch {
            Log.process("compute-spawn-failed",
                        ["err": String(describing: error).prefix(120).description])
            return nil
        }
        process = p

        // ⚠️ 2026-12-11（P0）: **这里不等就绪**，起完就返回，确认挪到后台（`confirmReady`）。
        //
        //    根因（boss 报「团队模式动不动起 3~4 个助手、每次启动花数秒，导致只看一眼屏幕的
        //    验证任务失败」）**不是单次启动慢** —— 实测冷启 488ms、暖启 20~28ms，读本身
        //    35~854ms（`~/.mangox/computer/health/*.json` 11 份里没有一次上秒）。慢的是
        //    **每一次 `start` 都在主线程上等就绪**：本类整体 `@MainActor`，单次最坏
        //    2×6×100ms = 1.2s，而调用点在**会话 spawn 期**（`PiRpcTransport.swift:4003`）
        //    ⇒ N 个会话把这 1.2s 串成 N 倍，整 App 冻住，那几秒里验证轮既发不出去也回不来。
        //
        //    🔺 契约随之改变（**两侧同改**）: 返回的路径是"已预约"，**不保证**这一刻有人在听。
        //    ⇒ `mangox-computer.ts` 的 `ask()` 自带短重连（见那边的常量）：连接被拒不等于
        //    没起来，等半秒就好。否则第一次工具调用会撞在"刚起、还没 bind"上。
        //    确认失败仍然照旧**回收进程 + 清 nil**（下一次 spawn 重来）—— 绝不把一条
        //    "文件在、人不在"的路径发给扩展，那正是 2026-11-13 `ECONNREFUSED` 那一族。
        socketPath = sock
        // ⚠️ 进程换了一茬 ⇒ 上一代在册的令牌全部作废（helper 那本表已经没了）。
        //    不清的话，`unregister` 会对一个新进程发一条注销一个不存在令牌的请求 ——
        //    无害但会让"谁还开着"这份账本从第一秒起就是假的。
        registered.removeAll()
        confirmReady(socket: sock)
        return sock
    }

    // MARK: - 会话令牌（P1, 2026-12-12）

    /// 进程此刻在跑吗（`start` 之后、`stop` 之前为真）。
    ///
    /// ⚠️ 判据只认 `process.isRunning`，不认 `socketPath != nil`：后者在"起过又崩了"的时候
    ///    仍然是那一条路径（`terminationHandler` 只记日志、不改字段），拿它当"在跑"就是
    ///    又一次"文件在、人不在"。
    var isRunning: Bool { process?.isRunning == true }

    /// 把一个会话的令牌与作用域推给 helper。**异步、失败留痕、不堵调用方**。
    ///
    /// ⚠️ 为什么在后台发而不是同步等回执：本类整体 `@MainActor`，而调用点在会话 spawn 期
    ///    （`PiRpcTransport.spawnProcess`）—— 在这里同步等一次 socket 往返，就是 P0 那场
    ///    "N 个会话把主线程串成 N 倍"的重演。
    /// ⚠️ 顺序问题（"扩展先发请求、登记还没到"）由 helper 侧的 `SessionTable.registrationGraceMs`
    ///    兜住：它会在令牌未登记时**有界地**等一次登记，然后才拒。两侧各兜一半。
    func register(session: String, scope: ComputerSessionScope) {
        // ⚠️ **先记账，再判能不能发**（2026-12-11 review 修的那条）:
        //    `registered` 记的是"这个会话**该有**什么"，不是"哪几条发成功了"。
        //    反过来的写法（先 guard 后记账）会让"进程刚好没在跑"的那一次把**意图整个丢掉**
        //    —— 而就绪确认成功后的 `repushRegisteredScopes` 只能补账上有的，账上有空 = 补不到，
        //    于是这一整个会话每次都回「未登记」。这正是补发那套机制存在的理由，别把它架空。
        registered[session] = scope
        guard let sock = socketPath, isRunning else { return }
        let line = Self.sessionOpenLine(token: session, scope: scope) ?? ""
        Task.detached(priority: .utility) {
            // ⚠️ 失败**必须留痕**：不发出去的话，这一整轮每一次工具调用都会回"这个会话没登记"，
            //    而模型会把它读成"工具没开"—— 与"启动慢"长得一模一样。
            if Self.ask(socket: sock, line: line) == nil {
                Log.process("compute-session-open-failed",
                            ["session": String(session.prefix(8))])
            }
        }
    }

    /// 撤掉一个会话的令牌。**收会话只做这一件事**（P1）：进程留着给下一个会话用。
    func unregister(session: String) {
        registered.removeValue(forKey: session)
        guard let sock = socketPath, isRunning else { return }
        let line = Self.sessionCloseLine(token: session)
        Task.detached(priority: .utility) {
            _ = Self.ask(socket: sock, line: line)
        }
    }

    /// 就绪之后**把在册令牌重新下发一遍**（2026-12-12 P1）。
    ///
    /// ⚠️ 为什么非有这一手不可：`register` 是在 `Task.detached` 里发的，而 `start` **不等**
    ///    就绪（P0 的全部意义）。冷启实测 488ms、`ask` 的连接预算 800ms —— 看着够，但那是
    ///    平均: 首次启动叠上磁盘忙 / 系统在做别的事，第一次下发就可能撞在 `bind` 之前，
    ///    `ask` 预算烧完 ⇒ 只留一条日志。而之后**没有任何人再发一次**，于是这一整个会话
    ///    每一次工具调用都回「未登记」，模型读成「工具没开」—— 正是 P1 要消灭的那个症状,
    ///    而且它长得和"没启用"一模一样（零红灯）。
    ///    令牌本来就在 `registered` 里（那是"该有的"，不是"发成功的"），所以补发幂等:
    ///    helper 侧同一令牌再登记 = 更新（`ComputerSessionRegistry.open`）。
    private func repushRegisteredScopes() {
        guard let sock = socketPath, isRunning, !registered.isEmpty else { return }
        let snapshot = registered
        Task.detached(priority: .utility) {
            for (token, scope) in snapshot {
                guard let line = Self.sessionOpenLine(token: token, scope: scope) else { continue }
                if Self.ask(socket: sock, line: line) == nil {
                    // 仍是空 —— 留痕, 别让它变成"查不到任何痕迹"的一次静默失败。
                    Log.process("compute-session-repush-failed",
                                ["session": String(token.prefix(8))])
                }
            }
        }
    }

    /// `session_open` 那一条 JSON。**纯函数**（冒烟能断言线上键名）。
    ///
    /// ⚠️ 键名必须与 `mangox-compute/ComputerProtocol.swift` 逐字对上：`op` / `session` /
    ///    `scope`，而 `scope` 里的七个键由 `ComputerSessionScope` 的 `Codable` 合成决定
    ///    （`read` / `act` / `image` / `takeover` / `tap` / `type` / `keys`）。
    ///    两处各写一次 ⇒ 漂了不会编译报错，只会被 helper 判成"缺 scope"整条拒掉。
    nonisolated static func sessionOpenLine(token: String,
                                            scope: ComputerSessionScope) -> String? {
        let scopeObj: [String: Any] = ["read": scope.read, "act": scope.act,
                                       "image": scope.image, "takeover": scope.takeover,
                                       "tap": scope.tap, "type": scope.type, "keys": scope.keys]
        let obj: [String: Any] = ["op": "session_open", "session": token, "scope": scopeObj]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    nonisolated static func sessionCloseLine(token: String) -> String {
        let obj: [String: Any] = ["op": "session_close", "session": token]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// 一问一答（阻塞）。**只许在后台调**。
    ///
    /// ⚠️ 自带连接重连预算：`start` 起完就返回（P0），所以这条路径可能撞在"刚起、还没 bind"上。
    ///    预算与扩展侧 `CONNECT_RETRIES × CONNECT_RETRY_MS` 同量级（0.8s ≈ 0.64s）。
    /// ⚠️ 返回 `nil` 有两种：连不上（预算用完）与读不到完整行。两种都当"没发出去" ——
    ///    调用方只会在日志里留一条，不会重试（登记发晚一点由 helper 的宽限兜）。
    nonisolated static func ask(socket path: String, line: String,
                                connectBudgetMs: Int = 800) -> String? {
        var waited = 0
        while true {
            guard let fd = connectSocket(path) else {
                if waited >= connectBudgetMs { return nil }
                usleep(useconds_t(readinessStepMs * 1000))
                waited += readinessStepMs
                continue
            }
            let reply = roundTrip(fd: fd, line: line)
            close(fd)
            return reply
        }
    }

    /// 连一次 socket。**只管连**（不做请求）—— 失败返回 `nil`，由调用方决定要不要再来一次。
    nonisolated private static func connectSocket(_ path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = path.utf8
            let n = min(bytes.count, buf.count - 1)
            buf.copyBytes(from: Array(bytes.prefix(n)))
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, size) == 0
            }
        }
        guard ok else { close(fd); return nil }
        return fd
    }

    /// 写一行、读一行。读侧**攒字节再解码**（同扩展那条注释：chunk 边界与字符边界无关）。
    nonisolated private static func roundTrip(fd: Int32, line: String) -> String? {
        let bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return send(fd, base.advanced(by: offset), bytes.count - offset, 0)
            }
            if n <= 0 { return nil }
            offset += n
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk.prefix(n))
            if let idx = buffer.firstIndex(of: 0x0A) {
                return String(decoding: buffer.prefix(upTo: idx), as: UTF8.self)
            }
        }
    }

    // MARK: - 就绪确认（后台跑，不占主线程）

    /// 单次就绪确认的等待预算。实测冷启 488ms、暖启 20~28ms ⇒ 800ms 够；超了当"这次没起来"，
    /// 由 `readinessAttempts` 决定要不要重来一次（旧行为也是重试一次，只是那次堵在主线程上）。
    nonisolated static let readinessBudgetMs = 800
    nonisolated static let readinessStepMs = 40
    /// 尝试次数（含首次）。
    nonisolated static let readinessAttempts = 2

    /// 死亡原因留痕（`terminationHandler`）。挂到**新起的那个**进程上也必须能挂 ⇒ 抽成静态。
    nonisolated static func watchProcess(_ proc: Process) {
        proc.terminationHandler = { done in
            Log.process("compute-exit", [
                "status": "\(done.terminationStatus)",
                "reason": done.terminationReason == .uncaughtSignal ? "signal" : "exit",
            ])
        }
    }

    /// 等这条路径上**真的有人在听**（不是"文件在不在"，见 `socketIsListening` 上那段）。
    ///
    /// ⚠️ `nonisolated` + 纯等待 ⇒ 可以在后台线程跑。这正是 P0 的全部要害：
    ///    同样的 800ms，堵在主线程是"N 个会话卡 N 倍"，放在后台线程是零感知。
    nonisolated static func waitListening(_ path: String,
                                          budgetMs: Int = readinessBudgetMs) -> Bool {
        var waited = 0
        while waited < budgetMs {
            if socketIsListening(path) { return true }
            usleep(useconds_t(readinessStepMs * 1000))
            waited += readinessStepMs
        }
        // 边界上刚好起来不算失败 —— 多试一次，别把"最后一刻就绪"报成没起来。
        return socketIsListening(path)
    }

    /// 起完后**在后台**确认有人在听。`stop()` / 下一次 `start()` 会用令牌把它作废。
    private func confirmReady(socket: String, attempt: Int = 0) {
        let token = UUID()
        readinessToken = token
        let started = Date()
        // ⚠️ `Task.detached` 而不是 `Task`: 后者继承当前的 `@MainActor` ⇒ 又回到"在主线程上等"，
        //    等于什么都没改（而且编译过、日志也对，只有卡顿照旧）。
        Task.detached(priority: .utility) {
            let ok = Self.waitListening(socket)
            await MainActor.run {
                self.readinessVerdict(token: token, socket: socket, ok: ok,
                                      started: started, attempt: attempt)
            }
        }
    }

    /// 后台确认的落点（主线程）。令牌对不上 ⇒ 这条已经过期，一个字都别动。
    private func readinessVerdict(token: UUID, socket: String, ok: Bool,
                                  started: Date, attempt: Int) {
        guard readinessToken == token, socketPath == socket else { return }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if ok {
            readinessToken = nil
            // 埋点: "启动到底多慢"的真账。团队模式下数一下就知道是不是还在叠加。
            Log.process("compute-ready", ["ms": "\(ms)", "attempt": "\(attempt + 1)"])
            // ⚠️ 补发在册令牌 —— 冷启那次 `session_open` 可能已经撞在 `bind` 之前丢了。
            //    只在这一处补: 它本来就是"确认有人在听"之后的第一次可靠时机。
            repushRegisteredScopes()
            return
        }
        // 重试一次（旧行为保留，但**不再堵主线程**）：起不来多半是瞬时的（刚停机、目录刚建）。
        if attempt + 1 < Self.readinessAttempts, let p = process, p.isRunning {
            let exe = p.executableURL
            let args = p.arguments ?? []
            let env = p.environment
            p.terminate()
            unlink(socket)
            let again = Process()
            again.executableURL = exe
            again.arguments = args
            again.environment = env
            Self.watchProcess(again)
            do { try again.run() } catch {
                giveUpReady(socket: socket, ms: ms, attempt: attempt)
                return
            }
            process = again
            confirmReady(socket: socket, attempt: attempt + 1)
            return
        }
        giveUpReady(socket: socket, ms: ms, attempt: attempt)
    }

    /// 确认失败：如实收掉。给一条连不上的路径，换来的是整轮每一次读都 `ECONNREFUSED`，
    /// 而模型会把它读成"界面上什么都没有" —— 比"这一轮没有电脑操作工具"坏得多。
    private func giveUpReady(socket: String, ms: Int, attempt: Int) {
        readinessToken = nil
        process?.terminate()
        process = nil
        socketPath = nil
        // 进程没了 ⇒ 在册的令牌全部作废（那本表随进程一起没了）。
        registered.removeAll()
        unlink(socket)
        Log.process("compute-not-ready", ["ms": "\(ms)", "attempt": "\(attempt + 1)"])
    }

    /// 收: 结束进程 + 删 socket 文件。
    ///
    /// ⚠️ **P1 起它不再是"会话结束"的意思**：会话结束只撤令牌（`unregister`）。
    ///    调它的只有三种场合：App 退出、进程崩了要重起、以及就绪确认失败。
    ///    进程因此可以只留一份 —— 这是 P1 换来的那一半收益。
    ///
    /// App 侧 `terminate()` 之后 helper 自己也会因为探活失败退出(双保险, 不是靠一层)。
    /// 幂等 —— 没起过、已经收过, 都是空操作。
    ///
    /// ⚠️ 两步都**不能省**:
    ///    ① `terminate()` —— 2026-11-12 之前 `shutdown()` 只拆 pi, helper 一个都不停, 于是每开
    ///       一个会话就多一个握着「辅助功能 + 屏幕录制」的子进程(实测有一个跑了 1 小时 33 分)。
    ///    ② `unlink(socket)` —— 2026-11-13 之前 helper 的 SIGTERM 处理器只 `exit(0)`、
    ///       **不删文件**, 全指望这里补刀; 现在它自己也删了(见 `installTerminationCleanup`),
    ///       但这一步**仍然不能省**: 谁来发信号不归我们管(系统 / `killall` / 调试时手敲),
    ///       而"App 收会话"是最确定会发生的那一次。
    ///       那些死文件不是"无害的空文件": 排查时 `ls ~/.mangox/*.sock` 会指向一个
    ///       **根本没人在听的路径**, 而这正是"读不到界面"最像的那种现场(2026-11-11 实测攒了两个,
    ///       2026-11-13 攒到四个)。
    func stop() {
        // ⚠️ 先作废在途的就绪确认（2026-12-11）: 否则它回来时会对着**已经收掉的**这一份做判定，
        //    最坏把下一次 spawn 的进程 terminate 掉（令牌拦的就是这个）。
        readinessToken = nil
        process?.terminate()
        process = nil
        // ⚠️ 顺序: 先记下路径再清字段 —— 清完再读 `socketPath` 永远是 nil,
        //    那一步 unlink 就成了**永远不执行**的代码(看着有, 实际没跑)。实测踩过。
        let dying = socketPath
        socketPath = nil
        registered.removeAll()
        if let path = dying { unlink(path) }
    }

    // MARK: - 环境 (纯函数)

    /// 与 `webSearchEnvironment` 同款: 返回 `nil` = **不要碰 `p.environment`**
    /// (谁也不提这几个变量时不该凭空造一份环境字典, 那会把父进程的整个环境复制进去)。
    ///
    /// ⚠️ 这几个键必须**全部接管** —— 有值设进去, 没值**删掉**。只写"有值就设"是不够的:
    /// 用户在终端 `export MANGOX_COMPUTE_SOCK=…` 之后从这个 shell 起 App ⇒ 子进程继承它,
    /// 于是「面板显示未启用」与「扩展其实连上了一条 socket」**同时为真**, 而且零红灯。
    /// 标记不许比事实说得多 —— 所以这几个键由我们完全接管。
    ///
    /// ⚠️ **P1 之后只剩两个键**（`SOCK` 与 `SESSION`）：作用域那七个全部改走 `session_open`。
    ///    撤键与加键同样要紧 —— 留着它们，下一个读代码的人会以为"作用域还在 env 里定"，而
    ///    实际没有任何人在读（那正是最难查的一种：值写对了，行为不归它管）。
    static func environment(existing: [String: String]?,
                            socketPath: String?,
                            session: String? = nil,
                            peerPid: pid_t,
                            inherited: [String: String]) -> [String: String]? {
        // 这份清单的责任是"由我们**完全接管**的键"，少一个的后果与少写一行 env 一样 ——
        // 用户 export 过的值会从父进程漏进来，于是"面板说没开"与"扩展其实连上了"同时为真。
        let managedKeys = [sockEnvKey, sessionEnvKey, peerPidEnvKey, parentPidEnvKey]
        if socketPath == nil, managedKeys.allSatisfy({ inherited[$0] == nil }) { return nil }
        var env = existing ?? inherited
        env[sockEnvKey] = socketPath
        // ⚠️ 路径与令牌**同生同死**: 没有 socket 就没有会话，令牌留着的唯一作用是在下一次
        //    排查时假装"这一轮登记过"。
        env[sessionEnvKey] = socketPath == nil ? nil : session
        env[peerPidEnvKey] = socketPath == nil ? nil : String(peerPid)
        env[parentPidEnvKey] = env[peerPidEnvKey]
        return env
    }
}
