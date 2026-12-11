//
//  ComputerServer.swift
//  mangox-compute: unix socket 的**生命周期**与请求分发。
//
//  三个不变量:
//   ① **目录 0700 / 文件 0600** —— 同用户以外的进程连路径都摸不到(§04 门 0 的第 ① 条);
//   ② **每次 accept 都验 peer**(uid + 进程树), 验不过就关掉连接, 且**不回话**
//      —— 回话等于告诉对方"这里有个 socket";
//   ③ 一问一答, 一个连接可以问多次, 但对端关掉就结束 —— 不做多路复用,
//      也不需要: 一轮会话只有一个 pi 在跟它说话。
//
//  ⚠️ 为什么 socket 路径只经 env 下发: 它是"这一轮才存在"的凭证。写进配置文件 ⇒
//     别的会话(别的任务、别的档位)也能连上来, 双闸门(挂载 + env)的第二道就破了。
//

import ApplicationServices
import AppKit
import Darwin
import Foundation

/// 信号处理器要删的那个文件 —— 必须是**全局 C 串**: `signal()` 的回调是纯 C 函数指针,
/// 不许捕获 `self` 或局部变量。值在 `serve()` 里 `strdup` 一次(进程活多久就留多久)。
private var signalCleanupPath: UnsafeMutablePointer<CChar>?

/// 令牌 → 作用域 的那张表，加锁 + 一个**有界**的等待。
///
/// ⚠️ 为什么要"等一会儿"（P1, 2026-12-12）：会话是**先被 spawn、再登记**的 —— App 把令牌
///    写进 pi 的 env，pi 起来之后扩展拿着这个令牌发第一条请求；而登记本身是**另一条连接**上的
///    一个请求。两条连接谁先到没有保证（P0 之后 `start` 也不再等就绪）。
///    不等的后果：第一次 `computer_read` 可能回一句"这个会话没登记过"，而模型会把它读成
///    "工具没开"，然后整轮都不再用它。
///    代价：最多等 `registrationGraceMs`（1.5 秒），而且只在**真没登记**时才等满。
///    正常路径下一次就命中（`NSCondition` 一广播就醒）。连接是并发的（#265），
///    所以这一等只占自己那条连接的线程，不挡别人的 `accept`。
final class SessionTable {
    /// 等登记的预算。
    ///
    /// ⚠️ 为什么是 1.5 秒而不是"等满 20 秒的超时"：它盖的是"App 侧那条登记请求还在路上"
    ///    那几十毫秒，不是"等一个可能永远不来的东西"。等久了，真出问题时人看到的是
    ///    "工具卡 20 秒然后说没开"，比"立刻说没开"更难排查。
    static let registrationGraceMs = 1500

    private let cond = NSCondition()
    private var table = ComputerSessionRegistry()

    @discardableResult
    func open(token: String, scope: ComputerSessionScope) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        let ok = table.open(token: token, scope: scope)
        // ⚠️ 一定要广播: 可能有别的连接正卡在"这个令牌还没登记"上等它。
        if ok { cond.broadcast() }
        return ok
    }

    func close(token: String) {
        cond.lock()
        defer { cond.unlock() }
        table.close(token: token)
    }

    /// 取作用域。取不到时**有界地**等一次登记（见类型注释）。
    ///
    /// ⚠️ 空令牌**不排队等**：它不会因为时间流逝变成有效，等满一秒半只会让"App 漏了 env"
    ///    这件事看起来像"启动慢"。
    /// ⚠️ 等完还是取不到 ⇒ `nil` ⇒ 调用方拒。**永不回落到某个全局作用域**。
    func scope(token: String, graceMs: Int = SessionTable.registrationGraceMs)
        -> ComputerSessionScope? {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        cond.lock()
        defer { cond.unlock() }
        if let s = table.scope(for: t) { return s }
        let deadline = Date().addingTimeInterval(Double(graceMs) / 1000)
        while table.scope(for: t) == nil {
            if Date() >= deadline { return nil }
            cond.wait(until: deadline)
        }
        return table.scope(for: t)
    }

    /// 在册会话数（日志/排查用）。
    var count: Int {
        cond.lock()
        defer { cond.unlock() }
        return table.count
    }
}

final class ComputerServer {

    /// 允许连接的**祖先进程**: 本轮 pi 的 pid, 经 env 下发。
    let allowedAncestorPid: pid_t?

    /// 会话作用域登记表（P1, 2026-12-12）。**唯一的作用域来源** —— 每条请求按信封里的令牌取。
    ///
    /// ⚠️ 这七个字段原来是本类的七个 `let`：`init` 里从 env 读一次就定死，进程一起就再也不能改。
    ///    那套设计要付的代价是**改设置必须重启 helper**，而重启又意味着"这一轮 pi 手里是旧
    ///    socket 路径"（历史上真踩过：`ECONNREFUSED` + 设置页明明勾着）。
    ///    P1 把 helper 变成**全 App 一份常驻**之后，"每会话一份进程"那条隔离理由也消失了：
    ///    会话之间的区别现在只体现在**令牌**上，作用域跟着令牌走（见 `SessionTable`）。
    /// ⚠️ 空作用域仍然等于"全都拒"（`isInScope` / `candidatesInScope` 都先看它空不空）——
    ///    "空不是全都行"这条纪律**没有变**，变的只是"空"从进程属性变成了会话属性。
    private let sessions = SessionTable()

    /// `cache` / `seqCounter` 的锁（P1 #265：连接并发之后，两个连接会同时碰这两个东西）。
    ///
    /// ⚠️ 只护**字典本身**，不护"读一次 + 判 seq + 动手"那一段 —— 那一段归 `lock(for:)`
    ///    （按目标 App 串行）。两把锁的分工不能混：混了就会用一把全局锁把"不同 App 并行"
    ///    这件事又收回去，等于白改。
    private let stateLock = NSLock()

    /// 按 bundle 的**执行锁**（P1 #265）：同一个 App 的读/动严格串行，不同 App 互不阻塞。
    ///
    /// ⚠️ 为什么必须按 App 串行而不是全局串行：`seq` 的语义是"这份快照说的是此刻的界面"，
    ///    而两个连接同时读同一个 App 会互相覆盖 `cache[bundle]` ⇒ 后读的那份把前一份的编号
    ///    变成"旧快照"，模型看到的是"你手上是第 7 份，最新的是第 8 份"，而它什么都没做错。
    /// ⚠️ 为什么不能全局串行：那正是老毛病（一条 12 秒的慢读把所有会话堵在 `accept` 上）。
    ///    实测：企业微信 302 节点的读要 854ms、Safari 大页要几秒 —— 全局锁等于把"N 个会话"
    ///    退化成"排队用一个助手"。
    private var bundleLocks: [String: NSLock] = [:]

    /// 上一次读的快照 + 编号到元素的表。**按 bundle 存**, 不是全局一个:
    /// 读 Safari 不该让 Finder 的编号失效(同时读两个 App 是常态)。
    struct Cached {
        let pid: pid_t
        let name: String
        let seq: Int
        let snapshot: AXSnapshot
        let trees: AXAdapter.Trees
        /// 读那一刻的**窗口号**(`CGWindowList` 那个 id; `0` = 没认出来)。
        ///
        /// ⚠️ 为什么快照上已经有 `windowFrame` 还要记它: `tap` 要判"这一点上最顶层的是不是
        ///    同一个窗口"。同一个 App 的弹层与主窗**同 pid 同 owner**, 只比 frame 时若两者
        ///    几何恰好接近就会放行 —— 窗口号是唯一能分开它们的身份。
        /// ⚠️ 认不出来时记 0 而不是猜一个: `tap` 那道闸在 0 时**退化成只比 frame**, 并如实
        ///    少判一道(见 `ComputerTapRule.refusal` ⑫), 不假装判过。
        let windowNumber: Int
        /// 这次读给的图是**哪一种口径**（`nil` = 没出图）。`tap` 的 ⑫ 靠它区分三种情况：
        /// 没图（盲点）/ 单窗口图（浮窗不在图里）/ 区域图（浮窗在图里 ⇒ 才放行）。
        /// ⚠️ 三态而不是布尔: 见 `ComputerShotRule.ImageScope` 上那两段（2026-11-19）。
        var imageScope: ComputerShotRule.ImageScope? = nil
    }

    private var cache: [String: Cached] = [:]

    /// 全局自增的快照序号。**只增不减、从不复用** ⇒ "旧编号"永远对不上新 seq。
    ///
    /// ⚠️ 为什么不用"每 App 从 1 开始": 模型会把两个 App 的 seq 记混(它看到的是两个 3),
    ///    而混了之后 `seq` 这条判据就白设了。全局唯一 = 拿错 App 的 seq 也对不上。
    private var seqCounter = 0

    private let path: String
    private var listenFd: Int32 = -1

    init(path: String) {
        self.path = path
        // ⚠️ 这里**只**读"进程自己是谁"这一类信息（祖先进程 pid）。作用域**不在这里读** ——
        //    它随令牌来（见 `SessionTable`）。谁还能连上来仍然由 `PeerCheck` 管，
        //    那一条没有跟着 P1 变：本机同 uid 进程不该能驱动界面。
        self.allowedAncestorPid = ProcessInfo.processInfo
            .environment[PeerCheck.peerPidEnvKey].flatMap { pid_t($0) }
    }

    // MARK: - 生命周期

    /// 起监听。**失败就崩** —— 起不来比"起来但没在听"好排查得多。
    func serve() -> Never {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir,
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        unlink(path)

        listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFd >= 0 else { fatal("socket() 失败: \(errno)") }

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
                bind(listenFd, $0, size) == 0 && listen(listenFd, 8) == 0
            }
        }
        guard ok else { fatal("bind/listen 失败: \(errno) path=\(path)") }
        chmod(path, 0o600)

        installTerminationCleanup()
        // ⚠️ 人类接管的监听**不在这里装**了（P1）：它现在是**逐会话**的事（`session_open` 里
        //    `scope.takeover` 为真才装），因为 helper 常驻、而 `takeover` 取的是会话档位 ——
        //    一个全自动会话与一个每步确认的会话共用这一个进程。
        //    装一次就**不会卸**（事件监听没有"卸掉"这条干净的路），所以它只会被"升上来"：
        //    装过之后所有会话都有这道判据。方向上是**更保守**的那一侧（人多动了就拒），
        //    但它确实与"全自动档不需要让路"这个意图不同 —— 写在 `session_open` 的回执里。
        print("mangox-compute listening: \(path)")
        fflush(stdout)

        while true {
            let fd = accept(listenFd, nil, nil)
            if fd < 0 {
                // `EINTR` 只是"被信号打断"，别的错误（EMFILE / ECONNABORTED）重试也没坏处。
                continue
            }
            // ⚠️ **一条连接一条线程**（P1 #265，2026-12-12）。原来这里是 `handleConnection(fd)`
            //    同步调用 ⇒ 一次 12 秒的慢读把**所有会话**堵在 `accept` 上：团队模式下
            //    A 会话在读企业微信，B 会话连"点一下按钮"都要排在它后面。
            //    隔离粒度从"进程"降到"连接"，进程因此可以只留一份（TCC 只授权一次）。
            // ⚠️ 用 `Thread` 而不是 `DispatchQueue.async`: 后者是 `@Sendable` 闭包，
            //    而本类不是 `Sendable` —— 现在（Swift 5 模式）不报，但哪天打开严格并发就是
            //    一片告警，而告警在本项目是硬门。`Thread` 的闭包没有这条限制。
            // ⚠️ 线程是**一次性**的（读完这条连接就退），不建池：会话数是个位数，
            //    而池会引入"陈旧线程持有状态"这一类新问题。
            let worker = Thread {
                self.handleConnection(fd)
                close(fd)
            }
            worker.name = "mangox.compute.conn"
            // 512KB 是实测够用的量（`HumanInputTap` 那条线程同款）：默认 8MB × N 连接太浪费。
            worker.stackSize = 512 * 1024
            worker.start()
        }
    }

    /// App 退出 / 崩溃时也得有人收: 否则留一个**还握着辅助功能权限的孤儿进程** + 一个废 socket。
    ///
    /// ⚠️ 2026-11-13 修的一处**注释在说谎**: 这里原来写的是"只做删文件 + 退出", 而函数体
    ///    只有 `exit(0)` —— **没删**。后果不是抽象风险: `~/.mangox/` 里实测攒了 4 个
    ///    `compute-*.sock`(11-10 / 11-11 / 14:37 / 15:38 各一个), 每一个都指向
    ///    **根本没人在听的路径**, 而 `ECONNREFUSED` + "文件明明在" 正是"读不到界面"
    ///    最难查的那种现场(排查的人会以为是进程还没起, 其实是进程起过又没了)。
    ///    App 侧 `ComputerHost.stop()` 会补这一刀, 但**只有它收到信号来源时才补得上**;
    ///    别的 SIGTERM(系统、`killall`、调试时手敲一个)没人补。
    private func installTerminationCleanup() {
        // ⚠️ 路径要落成**全局 C 串**: `signal()` 的回调是纯 C 函数指针, **不许捕获**
        //    (捕获了就编不过, 或者静静变成一个野指针)。`unlink` 是 async-signal-safe 的。
        signalCleanupPath = strdup(path)
        for sig in [SIGTERM, SIGINT] {
            signal(sig) { _ in
                // ⚠️ 只做"删文件 + 退出", 不做别的: 信号处理器里能安全调的函数就那么几个。
                if let p = signalCleanupPath { unlink(p) }
                exit(0)
            }
        }
        // 父进程(launch 它的那一侧)死了也要走 —— 常驻进程最怕的就是"没人管它"。
        // `MANGOX_COMPUTE_PARENT_PID` 为 0 时不启用(手动调试时不该被杀掉)。
        if let raw = ProcessInfo.processInfo.environment["MANGOX_COMPUTE_PARENT_PID"],
           let parent = pid_t(raw), parent > 0 {
            DispatchQueue.global().async {
                while true {
                    sleep(2)
                    // `kill(pid, 0)` 只探活不送信 —— 父进程没了就说明没人管我们了。
                    if kill(parent, 0) != 0 { break }
                    // 被 reparent 到 launchd 也是同一个信号。
                    if getppid() == 1 { break }
                }
                unlink(self.path)
                exit(0)
            }
        }
    }

    private func fatal(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("mangox-compute: " + message + "\n").utf8))
        exit(1)
    }

    // MARK: - 连接

    private func handleConnection(_ fd: Int32) {
        guard PeerCheck.accept(socket: fd, allowedAncestorPid: allowedAncestorPid) else {
            // 不回话、不打日志里的路径: 未知来源连上来时, 沉默就是最好的回执。
            return
        }
        // ⚠️ 这一条是 **P1 补的第二个判据**（2026-12-11 review）。
        //    `PeerCheck` 只要求"是 App 或它的后代" —— 而**后代能自己发 `session_open`**:
        //    模型跑一行 `nc -U $MANGOX_COMPUTE_SOCK` 就能给自己签一份"用户从没勾过"的
        //    全权作用域（读 1Password、拍它的像素、按它的按钮），完全绕开设置页与审批卡。
        //    P1 之前不可能: 作用域是 App 写进 env 的, 后代只能用它、不能改它。
        //    ⇒ 签发/撤销作用域**只认 App 自己那一个进程**；用作用域（read/act/...）仍欢迎后代。
        let signerIsApp = PeerCheck.peerPid(of: fd) == allowedAncestorPid

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { return }
            buffer.append(contentsOf: chunk.prefix(n))
            while let idx = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer.prefix(upTo: idx), as: UTF8.self)
                buffer.removeSubrange(...idx)
                let response: ComputerResponse
                if let envelope = ComputerFraming.decode(line) {
                    response = dispatch(envelope, signerIsApp: signerIsApp)
                } else {
                    response = .failure("读不懂这一行(协议不匹配)。")
                }
                let out = ComputerFraming.encode(response)
                writeAll(fd: fd, bytes: out)
            }
        }
    }

    /// 信封 → 作用域 → 干活的。**这一层是 P1 的安全边界**。
    ///
    /// ⚠️ 令牌取不到作用域就**一律拒**，永不回落到某个全局作用域:
    ///    helper 常驻之后，"哪个进程在跟它说话"已经推不出"它该看到什么"了
    ///    （同一个 App 的所有会话都从这一条 socket 进来）。唯一的答案在登记表里。
    /// ⚠️ `session_open` / `session_close` 不走**作用域**检查 —— 它们**就是**在改那张表。
    ///    但它们走**来源**检查: 只有 App 自己（peer pid == `allowedAncestorPid`）能签发/撤销。
    private func dispatch(_ envelope: ComputerEnvelope,
                          signerIsApp: Bool) -> ComputerResponse {
        switch envelope.request {
        case .sessionOpen(let scope):
            guard signerIsApp else {
                return .failure("作用域只能由 MangoX 自己签发 ⇒ 这次没登记。"
                                + "(这条请求来自它的子孙进程, 不是它本身。)")
            }
            guard sessions.open(token: envelope.session, scope: scope) else {
                // 两种情况都归这一句：令牌是空的（App 侧漏了 env）或表满了（漏了 close）。
                // ⚠️ 回执要说清是**哪一半**坏了，否则排查时只能看到"没登记"三个字。
                let why = envelope.session.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "没带会话令牌 ⇒ 作用域没登记。"
                    : "在册会话已满(\(ComputerSessionRegistry.maxSessions) 个) ⇒ 这次不登记，"
                        + "先看看有没有会话收尾时漏了 session_close。"
                return .failure(why)
            }
            // 接管检查：**装了就不卸**（见 `serve()` 里那段）。装不上照常放行 ——
            // 它是"让路"的判据，不是功能前提，而 `takeoverCaveat` 会在每份 act 回执里说清。
            if scope.takeover {
                _ = HumanInputTap.shared.start()
            }
            return .success(text: "作用域已登记（读 \(scope.read.count) 个 / 动 \(scope.act.count) 个 / "
                            + "截图 \(scope.image.count) 个）。")

        case .sessionClose:
            // ⚠️ 撤销也认来源: 否则一个后代进程能把**别人的**会话令牌撤掉（等于替人断线,
            //    而回执里一个字都不会提）。注销是幂等的, 这个 guard 只管"谁有权动这张表"。
            guard signerIsApp else {
                return .failure("作用域只能由 MangoX 自己撤销 ⇒ 这条没执行。")
            }
            sessions.close(token: envelope.session)
            return .success(text: "会话已注销。")

        default:
            guard let scope = sessions.scope(token: envelope.session) else {
                // ⚠️ 这一句要**告诉对面怎么办**：真没登记时（比如 App 刚起、登记还在路上）
                //    重发一次是对的；而令牌是空的时候重发一百次也没用。
                return .failure("这个会话没有登记过电脑操作作用域 ⇒ 什么都不做。"
                                + (envelope.session.isEmpty
                                   ? "(这一条请求根本没带令牌。)"
                                   : "(如果刚开这个会话，稍等一下再试一次同一个调用。)"))
            }
            return handle(envelope.request, session: scope)
        }
    }

    /// 把整行写完再返回。
    ///
    /// ⚠️ `send` 的返回值是**这次写出去多少**, 不是"成功/失败"。快照动辄几 KB,
    ///    对端 socket 缓冲区满时一次只吃一部分 —— 丢掉的那截不会报错, 只是让对端
    ///    永远等不到行尾, 10 秒后超时。修法和读侧同源: 以**完整行为单位**收尾。
    private func writeAll(fd: Int32, bytes: Data) {
        var offset = 0
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < bytes.count {
                let n = send(fd, base.advanced(by: offset), bytes.count - offset, 0)
                if n <= 0 { return }   // 对端走了 ⇒ 这行没人要了
                offset += n
            }
        }
    }

    // MARK: - 分发

    func handle(_ request: ComputerRequest, session: ComputerSessionScope) -> ComputerResponse {
        switch request {
        case .ping:
            // 屏幕录制是**另一份 TCC**(批 3c): 辅助功能给了不等于能截图, 两者互不覆盖。
            // `CGPreflightScreenCaptureAccess` 只查询、不弹窗 ⇒ 探活可以放心调。
            return .pong(trusted: AXIsProcessTrusted(),
                         screenRecording: ComputerShot.screenRecordingGranted())

        case .read(let app, let includeImage, let imageScope, let from):
            guard AXIsProcessTrusted() else {
                return .failure("辅助功能权限还没授予 ⇒ 读不到界面。请在 系统设置 › 隐私与安全性 › 辅助功能 里勾上 MangoX。")
            }
            let candidates = candidatesInScope(session)
            guard !candidates.isEmpty else {
                return .failure(emptyScopeNote(session, verb: "读"))
            }
            let target = resolve(query: app, in: candidates, session: session)
            guard let t = target else {
                // ⚠️ 回执**必须带上"能读哪些"**: 模型不知道作用域, 只说"不在作用域内"会让它
                // 一个个 App 试过去(每次一轮往返, 而且它可能会猜 bundle id)。
                return .failure(refusal(session, query: app, available: candidates, verb: "读"))
            }
            guard isInScope(pid: t.pid, session: session) else {
                return .failure("「\(t.name)」不在开放名单里 ⇒ 我不读它。")
            }
            // ⚠️ 同一个 App 的读**严格串行**（P1 #265）：两个会话同时读同一个 App 时，
            //    后读的那份会把先读的编号变成"旧快照"，而模型什么都没做错。
            //    读不同 App 的两条连接不受影响（锁按 bundle 分）。
            let bundleLock = lock(for: t.bundle)
            bundleLock.lock()
            defer { bundleLock.unlock() }
            let readStarted = Date()
            guard var trees = AXAdapter.frontWindowTree(pid: t.pid) else {
                return .failure("读不到「\(t.name)」的窗口树(它可能没有窗口, 或者 AX 树太薄)。")
            }
            // ⚠️ 懒加载兜底(2026-10-29 boss 截图: 第一次读 apple.com.cn 只拿到 20 个导航按钮,
            //    页面正文一个节点都没有; 隔几秒再读, 整页 4627px 全出来了)。
            //    判据只看**内容角色盖了多少窗口面积** —— 不看节点数(小工具窗节点也少),
            //    也不看有没有 `textfield`(地址栏就是一个, 会让判据恒真)。
            //    只有**明显更好**才采纳, 否则保留第一次的, 免得越读越差。
            var reread = 0
            while reread < AXSnapshot.maxRereads, AXSnapshot.worthRereading(root: trees.root) {
                reread += 1
                // 单连接顺序处理 ⇒ 这个等待只挡住自己这一个请求, 不挡别的。
                Thread.sleep(forTimeInterval: 0.2 * Double(reread))
                // 重读吃的是**这一次读剩下的**时间: 每次重读都给满 12 秒的话, 一次 read 的
                // 最坏耗时是 (1 + maxRereads) × 12 秒。
                let left = max(1, AXAdapter.readTimeout - Date().timeIntervalSince(readStarted))
                guard let again = AXAdapter.frontWindowTree(pid: t.pid, timeout: left),
                      AXSnapshot.contentCoverage(root: again.root)
                        > AXSnapshot.contentCoverage(root: trees.root)
                else { break }
                trees = again
            }
            let tree = trees.root
            let snap = AXSnapshot.build(root: tree,
                                        appName: t.bundle,
                                        windowTitle: tree.title)
            let elapsed = Date().timeIntervalSince(readStarted)
            // 没读完就**当面说**, 并把这次观测记下来 —— 两条都不能省:
            //   不说 ⇒ 模型把"前 120 项"当成全部(它没法从快照里看出被截断了);
            //   不记 ⇒ 设置页每次都得重新试一遍那 12 秒, 而人要的就是"别再试它"。
            let partialNote = Self.partialReadNote(trees.stop,
                                                   app: t.name,
                                                   rows: snap.rows.count,
                                                   elapsed: elapsed)
            Self.recordReadHealth(bundle: t.bundle,
                                  name: t.name,
                                  stop: trees.stop,
                                  rows: snap.rows.count,
                                  elapsed: elapsed)
            // 读数成功才记缓存: 失败的那次什么都没给模型, 也就不该让任何编号"有效"。
            let seq = remember(bundle: t.bundle, pid: t.pid, name: t.name, trees: trees, snapshot: snap)
            // ⚠️ 重读过的必须说出来: 否则模型会以为"这个页面本来就这么空", 于是换个做法去猜,
            //    而实际上它只是差了半秒。
            let rereadNote = reread > 0 && !AXSnapshot.worthRereading(root: tree)
                ? "（第一次读到的只有窗口外壳 —— 页面还没建好。这份是隔了一会儿重读的结果, 读了 \(reread + 1) 次。）\n\n"
                : ""
            // 重读到上限之后**仍然**只有外壳 ⇒ 这次真的要说出来（2026-11-19）。
            // ⚠️ 与上面那条**互斥**：那条是"重读救回来了"，这条是"重读也没救了"。
            //    `lacksReadableControls` 管的是"一个内容角色都没有"（微信），管不了 WPS ——
            //    它的工具栏有一堆 statictext，那道门是**通过**的，而正文一个字都没有。
            let shellNote = AXSnapshot.looksShellOnly(root: tree)
                ? shellOnlyNote(app: t.name,
                                coverage: AXSnapshot.contentCoverage(root: tree),
                                includeImage: includeImage) + "\n\n"
                : ""
            // ⚠️ 「窗口是空的」与「这个 App 不暴露界面」在快照上长得**一模一样**(都近乎空),
            //    但模型该做的事不同: 前者报告"这里什么都没有", 后者换 App 或要求截图。
            //    不区分 ⇒ 模型会把微信那 3 个按钮当成"这个窗口的全部内容"(2026-10-28 实测: 微信
            //    主窗口 1052×754 只暴露 6 个节点, 消息列表/聊天正文/输入框一个都没有)。
            // 渲染上限**按 App** 给：Safari 的树里装着整个网页，120 行只够看到页头导航
            // （实测 GitHub 仓库页 1598 行，正文在 1000 行开外）⇒ 见 `AXSnapshot.renderLineLimit`。
            // 两处出口必须用**同一个**值，否则「有没有可读控件」这一支会给出另一份行数。
            let lineLimit = AXSnapshot.renderLineLimit(for: t.bundle)
            // P2: 翻页时那两句「第一次读到的是外壳 / 重读救回来了」只留在**第一页** ——
            //    第 2 页是同一棵树切出来的一段, 拿这些话去描述它只会让模型以为换了份快照。
            // ⚠️ 但 `partialNote` **每一页都要留**: 它说的是"这棵树本身没读完"(超时 / 节点上限)。
            //    少了它, 第 N 页那句「已到末尾」就会替一棵残缺的树担保"你看全了"——
            //    而那正是最坏的一种谎: 模型据此报告"这个列表就这么多"。
            let pagePrefix = partialNote + (from > 1 ? "" : rereadNote)
            if AXSnapshot.lacksReadableControls(root: tree) {
                return finishRead(text: withSeq(pagePrefix
                                                + lackOfControlsNote(app: t.name, nodes: snap.rows.count)
                                                + "\n\n" + snap.rendered(from: from, limit: lineLimit),
                                                seq),
                                  seq: seq, bundle: t.bundle, pid: t.pid,
                                  root: tree, includeImage: includeImage, scope: imageScope,
                                  session: session)
            }
            return finishRead(text: withSeq(pagePrefix + (from > 1 ? "" : shellNote)
                                            + snap.rendered(from: from, limit: lineLimit), seq),
                              seq: seq, bundle: t.bundle, pid: t.pid, root: tree,
                              includeImage: includeImage, scope: imageScope,
                              session: session)

        case .act(let app, let opRaw, let index, let seq, let text, let direction, let point):
            return handleAct(app: app, opRaw: opRaw, index: index, seq: seq,
                             text: text, directionRaw: direction, point: point, session: session)

        case .open(let app, let url):
            return handleOpen(app: app, url: url, session: session)

        case .tap(let app, let point, let seq):
            return handleTap(app: app, point: point, seq: seq, session: session)

        case .type(let app, let text, let submit, let seq):
            return handleType(app: app, text: text, submit: submit, seq: seq, session: session)

        case .keys(let app, let raw, let seq):
            return handleKeys(app: app, rawStrokes: raw, seq: seq, session: session)

        case .sessionOpen, .sessionClose:
            // `dispatch` 已经把这两条拦在前面了（它们改的是登记表本身，不走作用域检查）。
            // 走到这里说明分发层被改坏了 —— 如实说，别默默当成 ping。
            return .failure("这一条是登记用的 op，不该走到分发这一层。")
        }
    }

    /// 读的收尾: 要不要附带一张截图(批 3c)。
    ///
    /// 两条原则:
    ///   ① **图是锦上添花, 永不因为拍不成而丢掉文本** —— 文本已经读到了, 那才是模型要的信息;
    ///      把文本一起吞掉只会让它重试同一个动作。
    ///   ② 不拍的原因要**说清并给出下一步**, 且不许暗示"再试一次就好": "没开图片"要去设置页,
    ///      "没有屏幕录制权限"要去系统设置, 这两条都不是重试能解的。
    private func finishRead(text: String, seq: Int, bundle: String, pid: pid_t,
                            root: AXNode, includeImage: Bool,
                            scope: ComputerShotRule.ImageScope,
                            session: ComputerSessionScope) -> ComputerResponse {
        guard includeImage else { return .success(text: text, seq: seq) }
        guard ComputerShotRule.allowed(bundle: bundle, raw: session.imageRaw) else {
            return .success(text: text + "\n\n（这个 App 没开「视觉」⇒ 这次没有截图。"
                            + "要图的话请在 设置 › 集成 › 电脑操作 里给它勾上「视觉」, 默认是关的。）",
                            seq: seq)
        }
        switch ComputerShot.capture(pid: pid, root: root, bundle: bundle, scope: scope) {
        case .failure(let why):
            // ⚠️ 取 `.message` 而不是直接插值 `why`: `String(describing:)` 会把结构体整个
            //    打成 `ShotFailure(message: "…")` —— 那句机器话会原样进模型上下文。
            return .success(text: text + "\n\n（\(why.message)）", seq: seq)
        case .success(let shot):
            // ⚠️ 必须说"附了一张": 这类图**不落 attachments**(见 App 侧 `isScreenShot`),
            //    所以卡片上没有缩略图 —— 这句是用户唯一能看到的凭据。
            // ⚠️ 措辞是"原样画面", 不许写成"已脱敏/已涂黑": 图像面**不做任何像素遮蔽**
            //    (2026-10-30 boss 定), 标记一旦比事实说得多, 用户就会拿一张带明文的图当安全的用。
            //
            // ⚠️ **坐标基准**(2026-11-10, 11-11 更正): 模型要"按图上的位置点", 唯一能做的是把
            //    图内像素换算成屏幕坐标, 而**窗口在屏幕的哪儿它推不出来**。三件套(窗口原点 +
            //    图尺寸 + 比例)缺一件, 它算出来的点就整体偏移 —— 而偏移后的点击和正常点击长得
            //    一模一样, 零报错。
            //    ⚠️ 比例**不许写死 1:1**: 0.2.11 起大窗长边封顶 1536 ⇒ 图被等比缩小过, 而那句
            //    1:1 照样会说谎。这里一律报**图自己的像素尺寸**, 1:1 只在两边真相等时才说。
            // ⚠️ 口径必须**说在图前面**: 同 App 的浮窗只出现在 `.screen` 那张图里。模型要是把
            //    单窗口图当成"屏幕那块"来看, 就会拿一个浮窗的位置去点一个浮窗不存在的地方。
            let what = scope == .screen
                ? "这个窗口在屏幕上占的那块画面(盖在它上面的浮窗 / 弹层也拍进去了)"
                : "这个窗口自己的表面(不含盖在它上面的浮窗 —— 要看浮窗请把 imageScope 写成「screen」)"
            var note = "（附了一张 \(shot.png.count / 1024) KB 的截图, 是\(what)。"
            // ⚠️ 几何基准一律取**图自己拍的那块**(`shot.frame`), 不取 AX 的窗口外框(2026-11-19):
            //    截图口径改成"屏幕上的那块区域"之后, 窗口拖到屏幕边上会被**裁**, 那时图的左上角
            //    不再是窗口左上角; 而 AX 框与 SCWindow 框本来就差一两像素(阴影 / 圆角)。
            //    照抄窗口外框 ⇒ 模型算出来的每个点整体偏, 而偏了的点击与正常点击分不出来。
            let f = shot.frame
            let oneToOne = shot.width == f.w && shot.height == f.h
            note += "图 \(shot.width)×\(shot.height) 像素; "
            // ⚠️ 说的是"画面"不是"窗口": 区域口径可能被屏幕裁过, 那时两者不是一回事(见上一条)。
            note += oneToOne
                ? "与画面 1:1"
                : "画面是 \(f.w)×\(f.h) 逻辑点(大窗长边封顶 1536 ⇒ 图被等比缩小过)"
            note += "; 画面左上角在屏幕 (\(f.x),\(f.y))。"
            note += session.tap
                ? (oneToOne ? "要按图上的位置点: 屏幕坐标 = 画面左上角 + 图内像素, 用 computer_tap。"
                            : "要按图上的位置点: 屏幕坐标 = 画面左上角 + 图内像素 × (画面宽 ÷ 图宽), 用 computer_tap。")
                : "要按图上的位置点, 得先在 设置 › 集成 › 电脑操作 里打开「按坐标点击」那一档。"
            note += "）"
            // 图**真的出成功了**才记这一笔: ⑫ 只认"手里有哪种图", 不是"要过图"。
            setCached(bundle) { c in c.imageScope = scope }
            return .success(text: text + "\n\n" + note,
                            seq: seq,
                            image: ComputerImage(mimeType: "image/png",
                                                 data: shot.png.base64EncodedString()))
        }
    }

    /// 给读的结果补上**序号**(动作要带的那一个)。
    ///
    /// ⚠️ 为什么写进**正文**而不是只放进 `seq` 字段: 扩展只把 `text` 交给模型(`seq` 字段是给
    ///    将来用的), 所以只填字段等于"模型永远拿不到号 ⇒ 永远动不了", 而这条链上没有任何红灯
    ///    —— 工具会说"要先读再动", 读也成功, 然后动作一直被拒在"旧快照"那一步。
    private func withSeq(_ text: String, _ seq: Int) -> String {
        text + "\n\n— 快照 seq=\(seq)。要动它(computer_act)必须带这个号, 否则我不会动。"
    }

    /// 记下这次读的快照, 返回它的序号。
    private func remember(bundle: String,
                          pid: pid_t,
                          name: String,
                          trees: AXAdapter.Trees,
                          snapshot: AXSnapshot) -> Int {
        // ⚠️ 窗口号在**锁外面**算（P1 #265）：它要问一次 WindowServer，锁里只该放"改字典"那两行。
        //    锁里做重活 = 把"不同 App 并行"又收回成串行。
        let number = Self.windowNumber(pid: pid, frame: snapshot.windowFrame)
        stateLock.lock()
        defer { stateLock.unlock() }
        seqCounter += 1
        cache[bundle] = Cached(pid: pid, name: name, seq: seqCounter, snapshot: snapshot,
                               trees: trees,
                               // 窗口号**只在读的时候认一次**: 认它要靠"几何对得上"去窗口表里
                               // 找, 而读的那一刻是唯一确定"这份快照说的是哪个窗口"的时刻。
                               windowNumber: number)
        return seqCounter
    }

    /// 取某个 App 的快照缓存（加锁）。
    ///
    /// ⚠️ 走这一个口子而不是直接读字典：`cache` 是**所有 App 共用的一本字典**，而连接现在是
    ///    并发的 —— 直接读会在别人写的时候撞上（Swift 的 Dictionary 不是线程安全的）。
    ///    而"按 App 串行"那把锁管不到字典本身（不同 bundle 的写者持有的是不同的锁）。
    private func cached(_ bundle: String) -> Cached? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cache[bundle]
    }

    /// 改缓存里**已经有的那一份**（加锁）。没有就什么都不做。
    private func setCached(_ bundle: String, _ change: (inout Cached) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard var c = cache[bundle] else { return }
        change(&c)
        cache[bundle] = c
    }

    /// 按 bundle 的**执行锁**（懒建）。
    ///
    /// ⚠️ `lock(for:)` 自己只短暂拿一下 `stateLock` 去取/建那把锁，**返回前就放开**
    ///    ⇒ 调用方随后锁住的是 bundle 锁，两把锁不会嵌套（嵌套就是死锁的入场券）。
    private func lock(for bundle: String) -> NSLock {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let l = bundleLocks[bundle] { return l }
        let l = NSLock()
        bundleLocks[bundle] = l
        return l
    }

    /// 把某个 App 的快照**作废**: 换一个新序号并丢掉缓存。
    ///
    /// ⚠️ 为什么不是"把 seq 加一、快照照留": `seq` 的语义是"**这份**快照说的是此刻的界面"。
    ///    模拟输入之后它已经不成立了, 而留着旧编号只会让模型在错的树上接着动。
    ///    `act` 那边(`finishAct`)早就是"重读 + 换号 + 明说旧编号全部作废"; 这里补的是
    ///    **同一条纪律**, 只是不再重读 —— 读一次最坏 12 秒, 而模型本来就要自己看结果。
    /// ⚠️ 清缓存而不是只换号: 换了号但缓存里还留着旧快照的话, 下一次 `tap` / `type`
    ///    的 `seq == cached.seq` 会拿**新号**去比**旧快照**, 看着像"你已经重读过了"。
    private func invalidateSnapshot(bundle: String) -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        seqCounter += 1
        cache[bundle] = nil
        return seqCounter
    }

    /// 从系统的窗口表里认出"pid + 这个外框"的那个窗口号。认不出 ⇒ 0。
    ///
    /// ⚠️ 为什么按几何反查而不是拿 AX 的窗口 id: AX 只在私有 API(`_AXUIElementGetWindow`)
    ///    里给窗口号, 用了就是"某天系统换实现, 这一档静默失效"。几何反查唯一的弱点是两个
    ///    几何完全相同的窗口 —— 那时返回先命中的那个, 而 `tap` 那边还有 frame 比对兜着。
    static func windowNumber(pid: pid_t, frame: AXRect?) -> Int {
        guard let frame else { return 0 }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let x = b["X"] as? CGFloat, let y = b["Y"] as? CGFloat,
                  let width = b["Width"] as? CGFloat, let height = b["Height"] as? CGFloat
            else { continue }
            if abs(Int(x) - frame.x) <= 2, abs(Int(y) - frame.y) <= 2,
               abs(Int(width) - frame.w) <= 2, abs(Int(height) - frame.h) <= 2 {
                return (w[kCGWindowNumber as String] as? Int) ?? 0
            }
        }
        return 0
    }

    /// 这个 pid 现在是不是前台。**不许换回 `NSWorkspace.shared.frontmostApplication`** ——
    /// 它在这个不抽 run loop 的裸进程里返回的是**首次查询那一刻**的快照(见 `frontmost()` 与
    /// 门禁 ③p)。`runningApplications(withBundleIdentifier:)` + `isActive` 是每次真问系统的
    /// 同步查询, 也就与 `frontmost()` 走的是同一条已经验过的路。
    static func isFrontmost(bundle: String, pid: pid_t) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .first { $0.processIdentifier == pid }?.isActive ?? false
    }

    /// 这一点上**最顶层**的那个窗口是谁。`nil` = 桌面上没有任何窗口盖着这一点。
    ///
    /// ⚠️ `CGWindowListCopyWindowInfo` 给的是**从前到后**的顺序(最前面的第一个) ⇒ 直接取
    ///    第一个命中的就是"人眼看到的那一个"。
    /// ⚠️ 不许按 `layer` 过滤: 弹层是 layer 3、主窗是 layer 0 —— 按 layer 过一遍就
    ///    **看不见弹层**, 于是"盖在上面的是谁"这一判据变成假肯定(2026-10-30 踩过)。
    static func topWindow(at point: CGPoint) -> (pid: pid_t, number: Int)? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in list {
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let x = b["X"] as? CGFloat, let y = b["Y"] as? CGFloat,
                  let width = b["Width"] as? CGFloat, let height = b["Height"] as? CGFloat
            else { continue }
            if point.x >= x, point.x < x + width, point.y >= y, point.y < y + height {
                return ((w[kCGWindowOwnerPID as String] as? pid_t) ?? -1,
                        (w[kCGWindowNumber as String] as? Int) ?? 0)
            }
        }
        return nil
    }

    // MARK: - 动作面 (批 2b)

    // MARK: - 人类接管 (批 3b)

    /// 人刚动过键鼠 ⇒ 一句拒绝(`nil` = 可以做)。判据本身在 `ComputerTakeover`(纯函数, 能断言)。
    private func takeoverRefusal() -> String? {
        ComputerTakeover.refusal(lastHumanInputAt: HumanInputTap.shared.lastHumanInputAt,
                                 now: ProcessInfo.processInfo.systemUptime,
                                 installed: HumanInputTap.shared.isInstalled)
    }

    /// "接管其实弱了"的那句话 —— 每一份 act 回执尾巴上都要有。
    ///
    /// ⚠️ **"要装但没装上"与"根本没要装"必须分开**: 后者是产品选择(无人值守档), 对它说
    ///    "接管检测没装上"就是回执在编一个不存在的故障。前者才是能力缺口, 而它**完全静默**
    ///    (界面照常动), 所以每一份回执都带, 不是"提醒一次"。
    /// ⚠️ 键盘那一句同族: 缺「输入监控」权限时 tap 照样装上、鼠标照样看得见, 只有键盘是空的
    ///    ⇒ 不查就写"你一动键鼠我就让路", 是替系统许诺一件它没做到的事。
    /// ⚠️ 现在"要不要让路"是**逐会话**的（`scope.takeover`），不再是进程属性（P1）：
    ///    同一个 helper 既服务"每步确认"的会话也服务"全自动"的会话。监听装上是单向的
    ///    （见 `serve()` 那段），所以这一句只说"**你这个会话要它，而它现在没有**"——
    ///    别的会话要不要，与这份回执无关。
    private func takeoverCaveat(_ session: ComputerSessionScope) -> String? {
        guard session.takeover else { return nil }
        guard HumanInputTap.shared.isInstalled else {
            return "\n— ⚠️ 接管检测没装上(系统不让建事件监听): 你在键鼠上做什么, 我感知不到。"
                + "要我停下, 直接说。"
        }
        guard !HumanInputTap.shared.keyboardVisible else { return nil }
        return "\n— ⚠️ 接管检测只看得到鼠标: 没给「输入监控」权限, 键盘上的动作我看不见。"
            + "要我停下, 直接说。"
    }

    // MARK: - 纯视觉动手（第四档, 2026-11-10）

    /// `tap` 的入口。判据全在 `ComputerTapRule`(纯函数, 冒烟造得出反例), 这里只取事实 + 执行。
    ///
    /// ⚠️ 它**不经过** `ComputerActGuard`: 那九条判据的输入是"元素"(角色 / 子动作 / 可写),
    ///    而这一档恰恰没有元素。想"复用一下"就等于用一群拿不到输入的判据去背书 ——
    ///    它们要么恒真(全放行), 要么恒假(全拒), 两种都比没有更糟。
    private func handleTap(app: String, point: ComputerPoint?, seq: Int,
                           session: ComputerSessionScope) -> ComputerResponse {
        guard AXIsProcessTrusted() else {
            return .failure("辅助功能权限还没授予 ⇒ 动不了界面。"
                            + "请在 系统设置 › 隐私与安全性 › 辅助功能 里勾上 MangoX。")
        }
        guard let point else {
            return .failure("要按坐标点, 得给坐标(屏幕上那个点) ⇒ 没点。"
                            + "坐标是全局屏幕坐标、左上原点: 图里那个位置 + 窗口左上角。")
        }
        let candidates = candidatesInScope(session)
        guard !candidates.isEmpty else {
            return .failure(emptyScopeNote(session, verb: "点"))
        }
        guard let t = resolve(query: app, in: candidates, session: session) else {
            return .failure(refusal(session, query: app, available: candidates, verb: "点"))
        }
        // ⚠️ 按 App 串行（P1 #265）：这一档动的是**真光标**，两个会话同时点就是两只手抢一只鼠标。
        let bundleLock = lock(for: t.bundle)
        bundleLock.lock()
        defer { bundleLock.unlock() }
        guard let cached = cached(t.bundle) else {
            return .failure("还没读过「\(t.name)」⇒ 我不知道窗口在哪, 也就判不了 \(point.short) "
                            + "是在点哪儿 ⇒ 没点。先 computer_read 一次。")
        }
        // ⚠️ 与 act 同一条纪律: 坐标是照着**某一份快照**的窗口几何算出来的。seq 对不上
        //    说明中间界面动过(窗口挪了 / 换了一页), 那个点在屏幕上还指不指着原来那东西没人知道。
        guard seq == cached.seq else {
            return .failure("你手上是第 \(seq) 份快照, 而「\(t.name)」最新的是第 \(cached.seq) 份 "
                            + "⇒ 没点。中间界面动过, 坐标已经不可信了 —— 重新 read 一次再算。")
        }

        let now = ProcessInfo.processInfo.systemUptime
        let installed = HumanInputTap.shared.isInstalled
        // 监听没装上 ⇒ `nil`(拿不到事实, 不假装判过); 装上了但从没人碰过 ⇒ 无穷久(没人动, 放行)。
        let since: Int? = !installed ? nil
            : HumanInputTap.shared.lastHumanInputAt.map { Int(((now - $0) * 1000).rounded()) }
                ?? Int.max
        let cg = CGPoint(x: point.x, y: point.y)
        let top = Self.topWindow(at: cg)
        let under = AXAdapter.text(at: cg)
        let facts = ComputerTapRule.Facts(
            tapEnabled: session.tap,
            appActable: session.actSet.contains(t.bundle),
            appName: t.name,
            snapshotPid: cached.pid,
            currentPid: t.pid,
            isFrontmost: Self.isFrontmost(bundle: t.bundle, pid: t.pid),
            leftButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .left),
            rightButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .right),
            sinceHumanInputMs: since,
            point: point,
            snapshotFrame: cached.snapshot.windowFrame,
            currentFrame: AXAdapter.frontWindowFrame(pid: t.pid),
            snapshotWindowNumber: cached.windowNumber,
            topWindowNumber: top?.number ?? 0,
            topWindowPid: top?.pid ?? -1,
            snapshotImageScope: cached.imageScope,
            textUnderPoint: under)
        if let why = ComputerTapRule.refusal(facts) { return .failure(why) }
        return hidClick(at: cg, name: t.name, bundle: t.bundle, underPoint: under)
    }

    /// 真把这一点按下去 —— **全仓唯一一次动真光标**的地方。
    ///
    /// 四件事一件都不能省:
    ///   ① 事件走 `.cghidEventTap`: `postToPid` 实测点不动(三种变体全失败, 见
    ///      `ComputerTapRule` 文件头), 所以"不动光标"这条路不存在;
    ///   ② 点完**必须**把光标还回去 —— `defer` 兜住, 中途返回也还;
    ///   ③ 回执要说清"用了鼠标", 不许把它写成"没打扰你";
    ///   ④ 点到了 ≠ 点对了: 界面变没变要再 read 一次才知道, 回执不许替它下结论。
    private func hidClick(at point: CGPoint, name: String, bundle: String,
                          underPoint: String) -> ComputerResponse {
        // ⚠️ `NSEvent.mouseLocation` 是**左下原点**, `CGWarpMouseCursorPosition` 收的是
        //    **左上原点**。不换算就"还回原位"会把它丢到屏幕另一头(2026-11-10 实测差 36px,
        //    而当时的回执里写着"归位了")。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let saved = NSEvent.mouseLocation
        let restore = CGPoint(x: saved.x, y: primaryHeight - saved.y)
        let src = CGEventSource(stateID: .hidSystemState)
        CGWarpMouseCursorPosition(point)
        defer { CGWarpMouseCursorPosition(restore) }
        guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else {
            return .failure("造不出鼠标事件 ⇒ 没点。")
        }
        // ⚠️ 盖上"这是我发的"(2026-11-11 评审): 这两发会经过我们自己挂的那条
        //    `.cgSessionEventTap` 监听, 不盖就被记成"人类刚动过鼠标" ⇒ 下一步 400ms 内
        //    被拒, 而话术说"你刚动过"; 接管检测那 6 秒窗也会被我自己的点击填满。
        HumanInputTap.stampSelfInjected(down)
        HumanInputTap.stampSelfInjected(up)
        down.post(tap: .cghidEventTap)
        usleep(25_000)
        up.post(tap: .cghidEventTap)

        // ⚠️ 点完就把这份快照作废(同 `finishAct` 那条"旧编号全部作废"的纪律)。
        //    不作废的后果: 界面刚被动过(点开一个会话 / 弹出一个面板), 而 `seq` 判据照样
        //    放行 ⇒ 模型能拿**旧编号**接着 `act`, 按到的可能是语义已经变了的那一格, 零报错。
        let newSeq = invalidateSnapshot(bundle: bundle)
        var note = "在 \(ComputerPoint(x: point.x, y: point.y).short) 点了一下「\(name)」。"
            + "\n— 这一下是**按坐标**点的, 不是按控件: 我只保证点到了那个位置, "
            + "不代表界面上真的发生了你想要的。"
            // ⚠️ 这句是**命令式**、不是提醒(2026-11-19): 点空了、点偏了, 回执看不出来 ——
            //    实测在 WPS 上连着点偏三次, 每次回执都说"点了一下", 直到读存档 XML 才发现。
            //    所以规矩必须写在这里(动作现场), 而不是只写在系统提示的通则里:
            //    模型对"刚收到的那条回执"的注意力和对"第 108 行手册"的注意力不是一回事。
            + "**点完必须带 includeImage 再 read 一次核对** —— "
            + "点空了、点偏了, 这条回执都看不出来; 连着两次对不上就停下, 如实说哪一步没成。"
        note += underPoint.isEmpty
            ? "\n— 这一点底下我没读到任何文字, 所以看不出它是不是付款 / 删除那种键。"
            : "\n— 这一点底下读到的是「\(underPoint.prefix(40))」。"
        note += "\n— 界面刚被动过 ⇒ 那份快照和里面的编号全部作废(缓存已清, 新 seq=\(newSeq))。"
            + " 要接着动必须先 computer_read 一次 —— **只为拿新编号就 `includeImage:false`**"
            + " (带一张图, 后面每一轮都要重念它一遍); 要核对画面才带图。"
        if !HumanInputTap.shared.isInstalled {
            note += "\n— ⚠️ 接管检测没装上 ⇒ 我没法确认你手上有没有鼠标。"
        }
        return .success(text: note, seq: newSeq)
    }

    /// `type` 的入口。判据全在 `ComputerTypeRule`(纯函数, 冒烟造得出反例), 这里只取事实 + 执行。
    ///
    /// ⚠️ 它同样**不经过** `ComputerActGuard`: 这一档没有元素, 那九条判据拿不到输入。
    /// ⚠️ 它**不要坐标、也不判窗口几何**: 键落进的是"当前焦点", 不是某个位置。所以要判的是
    ///    **焦点归谁** —— 同进程 + 前台 + 人没在打字; 窗口挪没挪与它无关。
    private func handleType(app: String, text: String, submit: Bool, seq: Int,
                            session: ComputerSessionScope) -> ComputerResponse {
        guard AXIsProcessTrusted() else {
            return .failure("辅助功能权限还没授予 ⇒ 打不了字。"
                            + "请在 系统设置 › 隐私与安全性 › 辅助功能 里勾上 MangoX。")
        }
        let candidates = candidatesInScope(session)
        guard !candidates.isEmpty else {
            return .failure(emptyScopeNote(session, verb: "写"))
        }
        guard let t = resolve(query: app, in: candidates, session: session) else {
            return .failure(refusal(session, query: app, available: candidates, verb: "写"))
        }
        // ⚠️ 按 App 串行（P1 #265）：这一档往"当前焦点"里写字，两条连接同时打就是两段字
        //    混在一起，而回执各自都说"写了 N 个字"。
        let bundleLock = lock(for: t.bundle)
        bundleLock.lock()
        defer { bundleLock.unlock() }
        guard let cached = cached(t.bundle) else {
            return .failure("还没读过「\(t.name)」⇒ 我不知道此刻焦点该在谁那儿 ⇒ 没写。"
                            + "先 computer_read 一次。")
        }
        // ⚠️ 与 tap 同一条纪律, 但理由不同: tap 是"坐标要对着某份快照的窗口几何",
        //    这里是"焦点落在哪个输入框" —— 中间界面动过, 焦点可能已经换了地方。
        guard seq == cached.seq else {
            return .failure("你手上是第 \(seq) 份快照, 而「\(t.name)」最新的是第 \(cached.seq) 份 "
                            + "⇒ 没写。中间界面动过, 焦点可能已经不在你以为的那个输入框里 —— "
                            + "重新 read 一次。")
        }

        let now = ProcessInfo.processInfo.systemUptime
        let installed = HumanInputTap.shared.isInstalled
        let since: Int? = !installed ? nil
            : HumanInputTap.shared.lastHumanInputAt.map { Int(((now - $0) * 1000).rounded()) }
                ?? Int.max
        // ⚠️ 焦点落在**哪个角色**上 —— 有 AX 的 App 读得到, 微信这类读不到(`nil`)。
        //    读得到就判(往列表里敲字符会变成"按键跳转", 敲空格是预览, 两个都是动作);
        //    读不到就放行, 但**在回执里说清这一格没判过**(见 `focusKnown`)。
        //    既不假装判过, 也不因为读不到就把整档关死 —— 后者会让微信那条唯一的路消失。
        let focused = AXAdapter.focusedRole(pid: t.pid)
        let facts = ComputerTypeRule.Facts(
            typeEnabled: session.type,
            appActable: session.actSet.contains(t.bundle),
            appName: t.name,
            snapshotPid: cached.pid,
            currentPid: t.pid,
            isFrontmost: Self.isFrontmost(bundle: t.bundle, pid: t.pid),
            leftButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .left),
            rightButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .right),
            sinceHumanInputMs: since,
            text: text,
            submit: submit,
            focusedRole: focused)
        if let why = ComputerTypeRule.refusal(facts) { return .failure(why) }
        return hidType(text: text, submit: submit, name: t.name, bundle: t.bundle,
                       monitored: installed, focusKnown: focused != nil)
    }

    /// 真把这段字敲进去 —— **全仓唯一一处发键盘事件**。
    ///
    /// 四件事:
    ///   ① **一段一段送, 每段 ≤ 20 个 UTF-16 单元** —— `keyboardSetUnicodeString` 的硬上限,
    ///      超了会被**静默截断**(一个字都不报错, 只是后面那些没进去);
    ///      ⚠️ 切分点是**字符边界**不是单元边界, 见函数体里那段(代理对会被劈成两半);
    ///   ② 走 `.cghidEventTap`, 与鼠标那条同一个理由(按 pid 投递对 AppKit 无效);
    ///   ③ 每一发都盖"这是我发的"(否则被自己的只读监听记成人类输入);
    ///   ④ 回执**只报"敲了"**, 不报"发出去了" —— 发送是目标 App 收到回车之后的事,
    ///      只有再 read 一次才知道。
    private func hidType(text: String, submit: Bool, name: String, bundle: String,
                         monitored: Bool, focusKnown: Bool) -> ComputerResponse {
        let src = CGEventSource(stateID: .hidSystemState)

        /// 送一段(至多 20 个 UTF-16 单元)。`false` = 造不出事件。
        /// ⚠️ 每一发都盖上"这是我发的": 不盖就被那条只读监听记成人类输入(见 `hidClick` 同段)。
        func send(_ units: [UniChar]) -> Bool {
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else {
                return false
            }
            units.withUnsafeBufferPointer { buf in
                down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
            }
            HumanInputTap.stampSelfInjected(down)
            HumanInputTap.stampSelfInjected(up)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(2_000)
            return true
        }

        /// 造不出事件时的回执。**必须说清已经送出去多少** —— 整段重发的后果是重复文字,
        /// 而模型看不出前一半已经进去了。
        func failure(_ sentUnits: Int) -> ComputerResponse {
            guard sentUnits > 0 else {
                return .failure("造不出键盘事件 ⇒ 一个字都没写进去。")
            }
            return .failure("造不出键盘事件 ⇒ **前面那部分已经写进去了**(约 \(sentUnits) 个字符位),"
                            + " 后面的没写。别整段重发 —— 会重复, 先 read 看一眼现在是什么样。")
        }

        // ⚠️ 按 **Character** 切, 不按 UTF-16 单元硬切(2026-11-11 代码评审):
        //    一个 emoji / 扩展 B 汉字占 2 个单元, 硬切会把它劈成两个**孤代理** ⇒
        //    目标 App 收到的是替换字符或者干脆什么都不收, 而这条链上一声不响。
        //    真机只量过中文(全在 BMP, 一个字符一个单元) ⇒ 那种切法在那里永远是对的,
        //    所以这个洞在验收时**看不见**。
        //    ⚠️ 反向边界: 一个 Character 自己的单元数就可能 > 20(ZWJ 家庭 emoji),
        //       那时只能在它内部切 —— 那已经等于发出去两个字符, 认了这个下界。
        var chunk: [UniChar] = []
        var sent = 0
        for ch in text {
            let u = Array(String(ch).utf16)
            if u.count > 20 {
                if !chunk.isEmpty {
                    guard send(chunk) else { return failure(sent) }
                    sent += chunk.count
                    chunk = []
                }
                var i = 0
                while i < u.count {
                    let piece = Array(u[i..<min(i + 20, u.count)])
                    guard send(piece) else { return failure(sent) }
                    sent += piece.count
                    i += 20
                }
                continue
            }
            if chunk.count + u.count > 20 {
                guard send(chunk) else { return failure(sent) }
                sent += chunk.count
                chunk = []
            }
            chunk.append(contentsOf: u)
        }
        if !chunk.isEmpty {
            guard send(chunk) else { return failure(sent) }
            sent += chunk.count
        }

        // ⚠️ 与点按同一条纪律: 动过界面就作废旧编号。打字改变的是"输入框里现在有什么",
        //    而 `seq` 承诺的是"这份快照说的是此刻的界面" —— 它已经不成立了;
        //    真需要接着写就再 read 一次(读一次很便宜, 拿旧编号动错一格很贵)。
        let newSeq = invalidateSnapshot(bundle: bundle)
        var note = "往「\(name)」的当前焦点写了 \(text.count) 个字。"
        if submit {
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false) else {
                return .success(text: note + "\n— ⚠️ 那次回车没造出来 ⇒ 只写进去了, 没交出去。",
                                seq: newSeq)
            }
            // ⚠️ 回车这两下**同样要盖记号**: 它也是我们发的, 不盖就把"我按了回车"
            //    记成"人刚动过键盘" ⇒ 接管检测随后的 6 秒全拒。
            HumanInputTap.stampSelfInjected(down)
            HumanInputTap.stampSelfInjected(up)
            down.post(tap: .cghidEventTap)
            usleep(15_000)
            up.post(tap: .cghidEventTap)
            note += "并按了一次回车。"
            note += "\n— 回车在不少 App 里就是「发出去 / 确定」。这条回执只证明键发出去了, "
                + "**发没发出去要再 read 一次才知道** —— 别把「敲了」当成「成了」。"
        } else {
            note += "\n— 没按回车。要交出去就再说一次并带上 submit。"
        }
        note += "\n— 界面刚被动过 ⇒ 那份快照和里面的编号全部作废(缓存已清, 新 seq=\(newSeq))。"
            + " 要接着动必须先 computer_read 一次 —— **只为拿新编号就 `includeImage:false`**"
            + " (带一张图, 后面每一轮都要重念它一遍); 要核对画面才带图。"
        if !focusKnown {
            note += "\n— ⚠️ 焦点落在哪一格我读不到(这个 App 不暴露它) ⇒ 我没法确认字真的进了输入框。"
        }
        if !monitored {
            note += "\n— ⚠️ 接管检测没装上 ⇒ 我无法确认你手上是不是正在打字, 这次是盲写的。"
        }
        return .success(text: note, seq: newSeq)
    }

    /// `keys` 的入口（第六档，2026-11-19）。判据全在 `ComputerKeysRule`（纯函数，冒烟造得出反例），
    /// 这里只取事实 + 执行。
    ///
    /// ⚠️ 与 `handleType` 同形不同门：不要坐标、不判窗口几何（键落进"当前焦点"），
    ///    但要判**焦点归谁** —— 而且**危险键在焦点读不到时是拒，不是放行**（见 `ComputerKeysRule`）。
    private func handleKeys(app: String, rawStrokes: [String], seq: Int,
                            session: ComputerSessionScope) -> ComputerResponse {
        guard AXIsProcessTrusted() else {
            return .failure("辅助功能权限还没授予 ⇒ 按不了键。"
                            + "请在 系统设置 › 隐私与安全性 › 辅助功能 里勾上 MangoX。")
        }
        let candidates = candidatesInScope(session)
        guard !candidates.isEmpty else { return .failure(emptyScopeNote(session, verb: "按")) }
        guard let t = resolve(query: app, in: candidates, session: session) else {
            return .failure(refusal(session, query: app, available: candidates, verb: "按"))
        }
        // ⚠️ 按 App 串行（P1 #265）：这一档能删内容 —— 两条连接交替按 `⌘A` / `delete`，
        //    结果取决于谁先到，而两边回执都写着"按了一下"。
        let bundleLock = lock(for: t.bundle)
        bundleLock.lock()
        defer { bundleLock.unlock() }
        // 键名解析放在**取事实之前**：写错了键名不该先付一次读焦点的 AX 往返。
        var strokes: [ComputerKeyStroke] = []
        for raw in rawStrokes {
            guard let s = ComputerKeyStroke.parse(raw) else {
                // 只列**不受白名单限制**的那些键；字母数字单独说，否则这一行会变成长长一串字母。
                let known = ComputerKeyStroke.Key.allCases.filter { !$0.isLetterOrDigit }
                    .map(\.rawValue).joined(separator: " / ")
                return .failure("「\(raw)」我认不出是哪个键 ⇒ 一下都没按。"
                                + "能按的是 \(known)（可加 shift / option / command / control 前缀，"
                                + "如 shift+right）。"
                                + "字母数字**只认 `command+一个字母`** 这一种形态（如 command+s）——"
                                + " command+shift+s 这类两三个修饰键的组合按不出来，裸字母也不用这个工具"
                                + "（要写字用 computer_type）。")
            }
            strokes.append(s)
        }
        guard let cached = cached(t.bundle) else {
            return .failure("还没读过「\(t.name)」⇒ 我不知道此刻焦点该在谁那儿 ⇒ 没按。"
                            + "先 computer_read 一次。")
        }
        guard seq == cached.seq else {
            return .failure("你手上是第 \(seq) 份快照，而「\(t.name)」最新的是第 \(cached.seq) 份 "
                            + "⇒ 没按。中间界面动过，光标可能已经不在你算的那个位置了 —— "
                            + "重新 read 一次。")
        }

        let now = ProcessInfo.processInfo.systemUptime
        let installed = HumanInputTap.shared.isInstalled
        let since: Int? = !installed ? nil
            : HumanInputTap.shared.lastHumanInputAt.map { Int(((now - $0) * 1000).rounded()) }
                ?? Int.max
        // ⚠️ 焦点角色**只在这一串里有危险键时才去读**：纯导航键不需要它，
        //    而读一次是跨进程往返（WPS 那种 App 还答不出个所以然）。
        let focused: String? = strokes.contains { $0.safety == .destructive }
            ? AXAdapter.focusedRole(pid: t.pid) : nil
        let facts = ComputerKeysRule.Facts(
            keysEnabled: session.keys,
            appActable: session.actSet.contains(t.bundle),
            appName: t.name,
            // 0.3.5: 白名单按 bundle 查 —— 不传这个字段，`⌘+字母` 永远命中不到任何一条
            // （`allowed.isEmpty` ⇒ 一律拒），而**编译不会报错**（它有默认值 `nil`）。
            bundle: t.bundle,
            // 只有**视觉操作**的 App 才给 `⌘+字母`（boss 2026-11-20 定）: 视觉那条路本来就
            // 要求前台，纯 AX 的 App 反倒能后台动 ⇒ 给它开键 = 把键发给"此刻在前台的那个"。
            visionOperated: ComputerAppProfile.visionOperated.contains(t.bundle),
            snapshotPid: cached.pid,
            currentPid: t.pid,
            isFrontmost: Self.isFrontmost(bundle: t.bundle, pid: t.pid),
            leftButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .left),
            rightButtonDown: CGEventSource.buttonState(.combinedSessionState, button: .right),
            sinceHumanInputMs: since,
            strokes: strokes,
            focusedRole: focused)
        if let why = ComputerKeysRule.refusal(facts) { return .failure(why) }
        return hidKeys(strokes, name: t.name, bundle: t.bundle, monitored: installed)
    }

    /// 真把这一串键按出去。与 `hidType` 同一层（HID 投递 + 盖自己的记号 + 作废旧编号）。
    ///
    /// 四件事：
    ///   ① **每一下都是独立的 down + up**，中间留 8ms —— 连发太快时 App 会把两下并成一下
    ///      （"按两下右方向键"变成"按一下"），而这个错误没有任何回执能看出来。
    ///   ② 修饰键走 `flags`，**不单独按修饰键**：单独按住 shift 再放开，中间若被打断就留下一个
    ///      "卡住的 shift"，之后所有人打的字都是大写。
    ///   ③ 每一发都盖"这是我发的"（否则被自己的只读监听记成人类输入，接管检测随后的 6 秒全拒）。
    ///   ④ 作废旧快照：**键动过界面**，`seq` 承诺的那份界面已经不成立了。
    private func hidKeys(_ strokes: [ComputerKeyStroke], name: String, bundle: String,
                         monitored: Bool) -> ComputerResponse {
        let src = CGEventSource(stateID: .hidSystemState)

        func code(for key: ComputerKeyStroke.Key) -> CGKeyCode? {
            switch key {
            case .left: return 123
            case .right: return 124
            case .up: return 126
            case .down: return 125
            case .home: return 115
            case .end: return 119
            case .pageup: return 116
            case .pagedown: return 121
            case .tab: return 48
            case .esc: return 53
            case .space: return 49
            case .delete: return 117
            case .backspace: return 51
            case .enter: return 36
            // 0.3.5: 字母 / 数字走 **ANSI 标准键码**（与 macOS 的虚拟键位一致）。
            // ⚠️ 这是**物理位置**，不是字符: 换 Dvorak / 法式 AZERTY 之后同一个键位打出来的
            //    字不一样。菜单快捷键（`⌘S` 这类）系统也是按**键位**匹配的，所以在这里用
            //    键码反而是对的；但"换个键盘布局就按不出"这件事必须写进已知限制。
            case .a: return 0
            case .s: return 1
            case .d: return 2
            case .f: return 3
            case .h: return 4
            case .g: return 5
            case .z: return 6
            case .x: return 7
            case .c: return 8
            case .v: return 9
            case .b: return 11
            case .q: return 12
            case .w: return 13
            case .e: return 14
            case .r: return 15
            case .y: return 16
            case .t: return 17
            case .n1: return 18
            case .n2: return 19
            case .n3: return 20
            case .n4: return 21
            case .n6: return 22
            case .n5: return 23
            case .n9: return 25
            case .n7: return 26
            case .n8: return 28
            case .n0: return 29
            case .o: return 31
            case .u: return 32
            case .i: return 34
            case .p: return 35
            case .l: return 37
            case .j: return 38
            case .k: return 40
            case .n: return 45
            case .m: return 46
            }
        }
        func flags(_ m: Set<ComputerKeyStroke.Modifier>) -> CGEventFlags {
            var f: CGEventFlags = []
            if m.contains(.shift) { f.insert(.maskShift) }
            if m.contains(.option) { f.insert(.maskAlternate) }
            if m.contains(.control) { f.insert(.maskControl) }
            if m.contains(.command) { f.insert(.maskCommand) }
            return f
        }

        var sent = 0
        for stroke in strokes {
            guard let c = code(for: stroke.key),
                  let down = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: false) else {
                break
            }
            let f = flags(stroke.modifiers)
            down.flags = f
            up.flags = f
            HumanInputTap.stampSelfInjected(down)
            HumanInputTap.stampSelfInjected(up)
            down.post(tap: .cghidEventTap)
            usleep(8_000)
            up.post(tap: .cghidEventTap)
            usleep(8_000)
            sent += 1
        }

        let newSeq = invalidateSnapshot(bundle: bundle)
        let listed = strokes.map(\.display).joined(separator: " → ")
        var note = sent == strokes.count
            ? "往「\(name)」的当前焦点按了 \(sent) 下：\(listed)。"
            : "这一串共 \(strokes.count) 下，**只发出去 \(sent) 下**（\(listed)）—— 后半段没按。"
        note += "\n— 回执只证明键发出去了，**不证明界面按你的意思动了**："
            + "选中范围变没变、光标跳到哪儿，要再 read 一次（或看图）才知道。"
        note += "\n— 界面刚被动过 ⇒ 那份快照和里面的编号全部作废（缓存已清, 新 seq=\(newSeq)）。"
            + " 要接着动必须先 computer_read 一次 —— **只为拿新编号就 `includeImage:false`**"
            + " (带一张图, 后面每一轮都要重念它一遍); 要核对画面才带图。"
        if !monitored {
            note += "\n— ⚠️ 接管检测没装上 ⇒ 我无法确认你手上是不是正在按键盘，这次是盲按的。"
        }
        return .success(text: note, seq: newSeq)
    }

    /// act 的入口: **先让路, 再干活, 最后补一句能力缺口**。
    private func handleAct(app: String, opRaw: String, index: Int, seq: Int,
                           text: String, directionRaw: String,
                           point: ComputerPoint?, session: ComputerSessionScope) -> ComputerResponse {
        // ⚠️ 这一步**排在最前**: 人手在键鼠上时, 后面的判据跑不跑都没有意义 ——
        //    而"人刚动过"是会过期的事实, 晚一步判就等于没判。
        if let why = takeoverRefusal() { return .failure(why) }
        let r = performAct(app: app, opRaw: opRaw, index: index, seq: seq,
                           text: text, directionRaw: directionRaw, point: point, session: session)
        // ⚠️ 只往**成功**的回执上补: 失败回执已经在说"没动", 再叠一句能力缺口会把人带向
        //    "是因为这个才没动" —— 而它不是原因。
        guard r.ok, let caveat = takeoverCaveat(session) else { return r }
        return ComputerResponse(ok: true, text: (r.text ?? "") + caveat,
                                error: nil, trusted: nil, screenRecording: nil, seq: r.seq)
    }

    private func performAct(app: String, opRaw: String, index: Int, seq: Int,
                            text: String, directionRaw: String,
                            point: ComputerPoint?, session: ComputerSessionScope) -> ComputerResponse {
        guard AXIsProcessTrusted() else {
            return .failure("辅助功能权限还没授予 ⇒ 动不了界面。请在 系统设置 › 隐私与安全性 › 辅助功能 里勾上 MangoX。")
        }
        guard let action = ComputerAction.parse(opRaw) else {
            let names = ComputerAction.exposed.map { $0.rawValue }.joined(separator: " / ")
            return .failure("不认识的 op: 「\(opRaw)」。目前有 \(names)。")
        }
        // ⚠️ 认得出来 ≠ 开放给模型。`showmenu` 就是这一档: 代码在、判据在, 门关着。
        //    这两句话必须分开说 —— 说"不认识"会让模型换个写法再试, 说"没开放"它才会换一条路。
        //    判据住 `ComputerAction.exposed`(冒烟钉着), 这里只执行。
        guard ComputerAction.exposed.contains(action) else {
            return .failure("op「\(action.rawValue)」已经实现但**还没对模型开放** ⇒ 没动。"
                            + "要执行控件自己声明的动作(比如删除一行)请用 custom; "
                            + "想按它的话用 press。")
        }
        // ⚠️ 方向解析失败**不在 helper 填默认值**: 判据那边要把"没说往哪滚"与"滚不动"分开说
        //    (前者重发一次就好, 后者得换节点或换 App)。空串 ⇒ nil ⇒ 判据里那条 `guard` 拒。
        let direction = ComputerScrollDirection.parse(directionRaw)
        let candidates = candidatesInScope(session)
        guard !candidates.isEmpty else {
            return .failure(emptyScopeNote(session, verb: "动"))
        }
        guard let t = resolve(query: app, in: candidates, session: session) else {
            return .failure(refusal(session, query: app, available: candidates, verb: "动"))
        }
        // ⚠️ 按 App 串行（P1 #265）：从"判 seq"到"按下去"这中间，另一个会话的一次读
        //    就能让这份快照作废 —— 而这里若不加锁，判完再动之间的那段时间是敞开的。
        //    锁的粒度是 App（不是全局）：读 Safari 与动计算器互不相干。
        let bundleLock = lock(for: t.bundle)
        bundleLock.lock()
        defer { bundleLock.unlock() }
        // ⚠️ 没读过就动 = 没有编号可依据。回执要说清"先读一次", 而不是"内部错误" ——
        //    模型看到后一种只会重试同一个动作。
        guard let cached = cached(t.bundle) else {
            return .failure("还没读过「\(t.name)」⇒ 没有可用的编号, 我什么都不动。先 computer_read 一次。")
        }
        // App 重启过 ⇒ pid 变了 ⇒ 上次那张表指向的元素已经不在了。
        guard cached.pid == t.pid else {
            return .failure("「\(t.name)」重启过了, 上次读到的编号已经失效 ⇒ 没动。重新读一次。")
        }

        // 坐标寻址: **翻译回元素 → 认回编号**, 之后走的还是同一条路。
        // ⚠️ 参数互斥(编号 / 坐标只能给一个)在这里判, 不放进 Guard —— Guard 手上只有编号,
        //    它看不见"模型到底给的是哪一个", 硬塞进去会让那条判据自己也要维护两套输入。
        //    `run.sh` ③r 钉着"point 分支必须先过 ComputerPointRule"这一句。
        var resolvedIndex = index
        if let point {
            if let why = ComputerPointRule.refusal(action: action, index: index, point: point) {
                return .failure(why)
            }
            guard let hit = AXAdapter.element(at: CGPoint(x: point.x, y: point.y)) else {
                // ⚠️ 这一句就是 boss 拍板的那条: **坐标落在没有元素的地方 ⇒ 直接拒**。
                //    放行等于给"模型替我点确认付款"开一条**绕过所有判据**的路 —— 那一刻手上
                //    没有任何元素, 三条恒拒一条都跑不了。自绘界面点不了, 那就如实说点不了。
                return .failure("\(point.short) 上没有我能识别的东西 ⇒ 没动。"
                                + "屏幕外、或者自绘界面(画布 / 游戏 / 部分 Electron)不把控件交给系统时, "
                                + "这个坐标底下就是空的 —— 我手上没有任何东西可以判它能不能按。")
            }
            // ① 先认"这是谁家的界面": 坐标是**全局屏幕**坐标, 窗口一被挪动, 旧坐标就指到别处。
            guard AXAdapter.processID(of: hit) == t.pid else {
                // ⚠️ **不说那到底是哪个 App** —— 名单之外谁在跑, 不是这次任务的信息
                //    (同 `candidatesInScope` 那条作用域纪律)。模型要知道的只有"这不是它的窗口"。
                return .failure("\(point.short) 落在别的 App 的界面上, 不是「\(t.name)」⇒ 没动。"
                                + "这份快照里每行末尾那个 (x,y) 才是「\(t.name)」的坐标。"
                                + "要么按编号来, 要么重新读一次再取坐标。")
            }
            // ② 再认"是不是这一格": 认回编号才有判据可跑(三条恒拒判的都是**元素**)。
            guard let n = rowIndex(for: hit, in: cached) else {
                let role = AXAdapter.roleName(of: hit)
                let head = "\(point.short) 底下是 " + (role.isEmpty ? "一个读不出角色的元素" : role)
                // ⚠️ 三类分开说 —— 它们的**下一步完全不同**, 合成一句就是骗人:
                //    见 `ComputerPointRule.missKind` 的头注释。
                // ⚠️ `hasContentBelow` 只在容器那一支才付得起（一次向下遍历）——
                //    自绘画布与"被截断的容器"在角色上长得一样，唯一的区别就是**里面有没有格子**。
                switch ComputerPointRule.missKind(role: role,
                                                  hasContentBelow: AXAdapter.hasContentBelow(hit)) {
                case .wholeApp:
                    return .failure(head + " ⇒ 没动。"
                                    + "这个 App 把整块界面一起交给系统, 里面没有更细的格子 —— "
                                    + "坐标在它身上点不了; 这种界面只能截图看, 或者问用户。")
                case .outerChrome:
                    return .failure(head + ", 那是这个 App 的菜单栏 / 菜单那一类界面 ⇒ 没动。"
                                    + "快照只读**窗口**那一棵树, 菜单栏不在里面 —— 这条路上到不了它。"
                                    + "要用窗口里的按钮; 菜单里才有的功能, 问用户。")
                case .container:
                    return .failure(head + ", 容器那一层不在这份快照里(快照只列格子) ⇒ 没动。"
                                    + "再读一次也不会多出编号; 要按的是它**里面**那一格, 从快照里挑编号。")
                case .canvas:
                    return .failure(head + ", 这块区域底下**没有更细的格子** ⇒ 没动。"
                                    + "自绘的正文不把里面的东西交给系统"
                                    + "(WPS 的文字/表格正文、画布、游戏、部分 Electron) —— "
                                    + "再读一百次也不会有编号, 别重读。"
                                    + "要看内容就 read 时带 includeImage;"
                                    + " 要按坐标动就用 computer_tap(它不经过元素这一层)。")
                case .stale:
                    return .failure(head + ", 它不在这份快照里 ⇒ 没动。"
                                    + "多半是我读完之后界面变了: 重新读一次, 它就有编号了。")
                }
            }
            resolvedIndex = n
        }

        let row = cached.snapshot.row(resolvedIndex)
        let element = row.flatMap { AXAdapter.element(cached.trees, at: $0.path) }
        // ⚠️ 现场读数, 不是 `row` 里缓存的文本: 同一个编号指向的元素可能已经从「登录」
        //    变成了「删除」, 而 seq 只保证"编号没指错元素", 保证不了标题。
        let liveTarget = element.map { AXAdapter.liveTarget($0) }
        let windowEl = cached.trees.elements[AXSnapshot.pathKey([])]
        let actWindow = windowEl.map { AXAdapter.actWindow(of: $0) } ?? .none

        let scope = ComputerActScope(bundle: t.bundle,
                                     appName: t.name,
                                     readBundles: session.readSet,
                                     actBundles: session.actSet,
                                     requestSeq: seq,
                                     currentSeq: cached.seq,
                                     rowCount: cached.snapshot.rows.count)
        let request = ComputerActRequest(app: app, action: action, index: resolvedIndex, seq: seq,
                                        text: text, direction: direction)

        switch ComputerActGuard.evaluate(request: request,
                                         scope: scope,
                                         target: liveTarget,
                                         window: actWindow) {
        case .refuse(let reason, _):
            // ⚠️ 恒拒(`refusal != nil`)与"参数不合法"对模型都是"没做", 回执都带原因就够了;
            //    需要留痕的那条走 App 侧的 `autoJudgeBlocks` 与轨迹, 不在这里另造一套。
            return .failure(reason)

        case .cancelSavePrompt(let buttonIndex, let reason):
            // 「替你按取消」不是拒绝: 它有后果(弹窗关了), 回执必须说清按了什么。
            guard let windowEl else {
                return .failure(reason + "(但我没找到那个窗口, 什么都没按。)")
            }
            guard let err = AXAdapter.pressSheetButton(in: windowEl, at: buttonIndex) else {
                return .failure(reason + "(但我按不到「取消」那个键, 什么都没动。)")
            }
            guard err == .success else {
                return .failure(reason + "(按「取消」失败了: AX 返回 \(err.rawValue), 界面没动。)")
            }
            return finishAct(bundle: t.bundle, pid: t.pid, name: t.name,
                             previous: cached.snapshot,
                             headline: reason + " (已替你按「取消」)")

        case .allow(let a):
            guard let el = element else {
                return .failure("#\(resolvedIndex) 在这份快照里查不到对应元素 ⇒ 没动。重新读一次。")
            }
            let name = liveTarget.map { $0.title.isEmpty ? AXSnapshot.cleanRoleName($0.role) : $0.title } ?? ""
            // 坐标进来的那条, 回执要把"在哪儿"写出来 —— 只给一个编号, 人没法判断
            // 我点的是不是他在屏幕上看见的那个位置。
            let atPrefix = point.map { "在 \($0.short) " } ?? ""
            let headline: String
            switch a {
            case .press:
                let err = AXAdapter.press(el)
                guard err == .success else { return .failure(actFailure(err, "press")) }
                headline = atPrefix + "按了 #\(resolvedIndex)「\(name)」。"

            case .open:
                // ⚠️ **这一支故意不写 `guard err == .success`** —— 与上面三个动作不同。
                //    `AXOpen` 的返回码不可信(实测: 报 -25205 而界面确实跳了; 反过来 `AXPress`
                //    报 0 却空转), 照 press 那样判就会把一次**成功**的打开回成"打不开",
                //    模型接着重试 ⇒ 同一天被跳两次 / 同一个文件夹被打开两次。
                //    怎么读这个码住 `ComputerOpenVerdict`(纯函数, 在 App 侧, 冒烟里钉过)。
                let err = AXAdapter.open(el)
                switch ComputerOpenVerdict.classify(err.rawValue) {
                case .accepted:
                    headline = atPrefix + "打开了 #\(resolvedIndex)「\(name)」。"
                case .acceptedWithSuspectCode(let code):
                    headline = atPrefix + "打开了 #\(resolvedIndex)「\(name)」—— 它返回的是 \(code)"
                        + "(「不支持」那个码), 但这个码在 AXOpen 上不可信(实测: 报它, 界面照样动)。"
                        + "所以我按「可能已经打开了」记。别重试同一个动作, 看下面这次重读的结果。"
                case .notDelivered:
                    return .failure("那个控件已经不在了(AX 返回 \(err.rawValue)) ⇒ 什么都没做。"
                                    + "重新读一次再决定。")
                }

            case .confirm:
                // ⚠️ 按"动作发出去没有"判, **不按"界面动没动"判**: 提交之后界面可能只多一行字,
                //    拿文本差异当判据会把一次成功回成失败(模型接着重试 = 同一条日程建两遍)。
                let err = AXAdapter.confirm(el)
                guard err == .success else { return .failure(actFailure(err, "confirm")) }
                headline = atPrefix + "确认了 #\(resolvedIndex)「\(name)」。"

            case .showmenu:
                // ⚠️ 判据是「**菜单项真的出现了**」, 不是返回码 —— 见 `AXAdapter.showMenu` 那条
                //    实测。这里只有 `invalidUIElement` 一个码能证明"动作根本没发出去"。
                let err = AXAdapter.showMenu(el)
                if err == .invalidUIElement {
                    return .failure("那个控件已经不在了(AX 返回 \(err.rawValue)) ⇒ 菜单没打开。"
                                    + "重新读一次再决定。")
                }
                guard let trees = AXAdapter.frontWindowTree(pid: t.pid) else {
                    return .failure("打开菜单的请求发出去了, 但之后读不到「\(t.name)」的窗口了"
                                    + " ⇒ 说不清它开没开。重新读一次再看。")
                }
                let snap = AXSnapshot.build(root: trees.root,
                                            appName: t.bundle,
                                            windowTitle: trees.root.title)
                // 菜单挂在这一格的**子树**里(`AXMenu` ← 目标元素), 所以重读前台窗口树就够 ——
                // 不需要另开一条"读菜单"的路(实测 2026-11-05, 见 `AXAdapter.showMenu`)。
                let items = snap.rows.filter { $0.role == "menuitem" }
                // ⚠️ 一个都没有 ⇒ **不许回"菜单开了"**: 那条回执会让模型拿着编号去按一项不存在的
                //    菜单, 而它看不出错。0 项有两种可能(根本没弹 / 弹在这棵树外面), 都不该被
                //    说成成功 —— 那是把"我不知道"写成"我做到了"。
                guard !items.isEmpty else {
                    return .failure("在 #\(resolvedIndex)「\(name)」上发了打开菜单, 但重读里一个"
                                    + "菜单项都没出现 ⇒ 我当成它没弹出来, 什么都没发生。"
                                    + "别重试同一个动作: 这一格多半没有上下文菜单 —— 那就如实"
                                    + "告诉用户, 别换个编号接着试。")
                }
                let seq = remember(bundle: t.bundle, pid: t.pid, name: t.name,
                                   trees: trees, snapshot: snap)
                let list = items.map { item -> String in
                    // 无名的那些是分隔线 —— 留着(它们占着编号), 但别让人以为那是一个功能。
                    "  [\(item.number)] " + (item.title.isEmpty ? "(分隔线)" : item.title)
                }.joined(separator: "\n")
                return .success(
                    text: atPrefix + "打开了 #\(resolvedIndex)「\(name)」的菜单。\n"
                        + "菜单项(下一步 press 哪个编号就是选它 —— 恒拒三条照样管着它们):\n"
                        + list
                        + "\n新快照 seq=\(seq)(一共 \(snap.rows.count) 项), 旧编号全部作废。\n"
                        + "— 菜单现在是**打开**状态(不选就一直挡着界面): 选一项 press 掉, "
                        + "或者让用户按 Esc 收起来。",
                    seq: seq)

            case .custom:
                // 判据已经跑过(唯一命中 + 红线); 这里重新解出**原始动作名**去执行。
                // ⚠️ 不能拿 `request.text` 直接发: 那是模型给的片段(「删除」), 而 AX 认的是
                //    它自己那一串(`Name:删除\nTarget:0x0\nSelector:(null)`) —— 同一条判据、
                //    同一个纯函数, 所以两边不会挑出不同的动作。
                guard case .one(let raw) = ComputerCustomAction.match(liveTarget?.actions ?? [],
                                                                     needle: request.text) else {
                    return .failure("这一格的动作表在判据之后变了(现在认不出「\(request.text)」)"
                                    + " ⇒ 没动。重新读一次再决定。")
                }
                let err = AXAdapter.perform(el, action: raw)
                if err == .invalidUIElement {
                    return .failure("那个控件已经不在了(AX 返回 \(err.rawValue)) ⇒ 什么都没做。重新读一次。")
                }
                // ⚠️ 其余返回码**不信**: 实测提醒事项的 `Name:删除` 回 -25205 而条目真的没了。
                //    照别的动作那样 `guard err == .success` 会把一次成功记成失败(模型会重试 =
                //    同一条被删两次, 或者去删下一条)。
                let label = ComputerCustomAction.humanName(raw)
                headline = atPrefix + "执行了 #\(resolvedIndex)「\(name)」上的「\(label)」。"
                    + (err == .success ? "" : "(AX 返回 \(err.rawValue) —— 这族动作的返回码不可信)")

            case .setValue:
                // ⚠️ `shape` 传现场读数(`liveTarget`)而不是快照里那份: 它决定**写字符串还是
                //    写日期**, 猜错就是一次 -25201 的空转。
                let err = AXAdapter.setValue(el, text, shape: liveTarget?.valueShape ?? .text)
                guard err == .success else { return .failure(actFailure(err, "setValue")) }
                headline = atPrefix + "写了 #\(resolvedIndex)「\(name)」。"
                    + (liveTarget?.valueShape == .date ? " (这一格是日期时间, 按 \(text) 写的)" : "")

            case .focus:
                let err = AXAdapter.focus(el)
                guard err == .success else { return .failure(actFailure(err, "focus")) }
                // ⚠️ **回读**: 有些元素收下写入却没拿到焦点。不查这一步就会回"聚焦了", 而模型
                //    接下来那次 setValue 写进的是一个没聚焦的控件 —— 它只会以为这 App 坏了。
                guard AXAdapter.isFocused(el) else {
                    return .failure("焦点写进去了, 但系统说焦点不在这个控件上 ⇒ 没当成「已聚焦」。"
                                    + "重读一次看看; 它也可能只是接受写入、实际不可聚焦。")
                }
                headline = atPrefix + "聚焦了 #\(resolvedIndex)「\(name)」。"

            case .scroll:
                // 判据已经拦过"没说方向"与"没有滚动条"; 走到这里还得再取一次, 因为
                // 判据看的那份现场读数与**执行这一刻**可能已经不同(比如滚动条刚好消失)。
                guard let dir = request.direction, let bar = AXAdapter.scrollBar(of: el) else {
                    return .failure("滚不动了: 这个节点上现在找不到可用的滚动条 ⇒ 界面没动。重新读一次。")
                }
                guard let before = AXAdapter.scrollValue(bar) else {
                    return .failure("滚不动: 读不到滚动条当前的位置 ⇒ 界面没动。")
                }
                let err = AXAdapter.setScrollValue(bar,
                                                   before + (dir == .down ? AXAdapter.scrollStep
                                                                          : -AXAdapter.scrollStep))
                guard err == .success else { return .failure(actFailure(err, "scroll")) }
                // ⚠️ **回读**: "收下写入但不动"在网页/自绘列表里很常见。不回读就会回"滚了",
                //    而模型接着读还是那 120 行 —— 它只会以为这一页本来就这么短。
                let landed = AXAdapter.scrollValue(bar) ?? before
                guard abs(landed - before) > 0.001 else {
                    return .failure("写了滚动位置, 但界面没动(还在 \(percent(before)))"
                                    + " ⇒ 这个 App 不吃 AX 滚动。别重试同一个节点 —— "
                                    + "要么换个 scrollarea 试, 要么直接告诉用户这一页我一次读不完。")
                }
                headline = atPrefix + "滚了\(dir == .down ? "向下" : "向上") #\(resolvedIndex)「\(name)」: "
                    + "\(percent(before)) → \(percent(landed))。"
            }
            return finishAct(bundle: t.bundle, pid: t.pid, name: t.name,
                             previous: cached.snapshot,
                             headline: headline)
        }
    }

    /// 坐标翻译出来的元素, 在**这份快照里是第几号**。找不到就是 nil。
    ///
    /// ⚠️ 比的是 `CFEqual`(同一个 AX 元素引用), **不是标题**: 标题会重复(两行都叫「登录」),
    ///    拿标题认人会按错一格 —— 而"按错一格"在这里没有任何红灯。
    /// ⚠️ 编号必须落回快照里真实存在的那一行: 判据的第 ⑤ 条(编号在范围内)就是靠它,
    ///    给它编一个号等于让那条判据失去意义。
    private func rowIndex(for element: AXUIElement, in cached: Cached) -> Int? {
        for row in cached.snapshot.rows {
            guard let el = AXAdapter.element(cached.trees, at: row.path) else { continue }
            if CFEqual(el, element) { return row.number }
        }
        return nil
    }

    /// 动作成功之后: 重读一次, 只回报**变化** + 新序号。
    ///
    /// ⚠️ 必须重读并重发 seq: 动作之后编号全部换了一茬, 而模型手上还是旧的。不告诉它,
    ///    它下一个动作必然撞上"旧快照"—— 那条回执本身没错, 但会让人以为工具坏了。
    private func finishAct(bundle: String,
                           pid: pid_t,
                           name: String,
                           previous: AXSnapshot,
                           headline: String) -> ComputerResponse {
        guard let trees = AXAdapter.frontWindowTree(pid: pid) else {
            // 动作之后窗口没了(点了个"关闭"之类) —— 这**不是**故障, 要说成结果。
            // ⚠️ 换号 + 清缓存走 `invalidateSnapshot`：它与这里要做的是同一件事，
            //    而且只有那一处知道要在锁里改（P1 #265）。
            return .success(text: headline + "\n— 之后读不到「\(name)」的窗口了(窗口可能被关掉了)。",
                            seq: invalidateSnapshot(bundle: bundle))
        }
        let snap = AXSnapshot.build(root: trees.root,
                                    appName: bundle,
                                    windowTitle: trees.root.title)
        let seq = remember(bundle: bundle, pid: pid, name: name, trees: trees, snapshot: snap)
        let diff = AXSnapshot.diff(from: previous, to: snap)
        return .success(text: headline
                        + "\n" + diff.rendered()
                        + "\n新快照 seq=\(seq)(一共 \(snap.rows.count) 项), 旧编号全部作废 —— 下一步按这份来。",
                        seq: seq)
    }

    /// 动作失败的一句话。**不重试、不退到坐标点击** —— 按不下去就如实报。
    /// 坐标兜底是批 3 与人类接管一起做的: 在那之前"点错地方"比"没点"严重得多。
    private func actFailure(_ err: AXError, _ op: String) -> String {
        "\(op) 失败了: AX 返回 \(err.rawValue) ⇒ 界面没动。"
    }

    private func percent(_ v: Double) -> String {
        "\(Int((v * 100).rounded()))%"
    }

    // MARK: - 打开 App (批 2d)

    /// 打开(或切到前台)名单里的一个 App。
    ///
    /// ⚠️ **这里不查辅助功能权限**: 启动一个 App 不需要 AX, 需要它的是"读"。查了的话, 没授权
    ///    的人连「打开计算器」都做不到 —— 而回执会把他引去系统设置的隐私面板, 那与他此刻
    ///    要做的事毫无关系 (§04 那条"回执不许比事实说得多"的同族)。
    ///
    /// ⚠️ **为什么"打开"归读面管**: 它不动 App 里的任何东西, 与"在 Dock 上点一下图标"同一件事;
    ///    进去之后能做什么, 仍然由操作面那道门管(`session.actSet`)。两件事两道门。
    private func handleOpen(app: String, url urlRaw: String,
                            session: ComputerSessionScope) -> ComputerResponse {
        let q = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            // "打开当前前台" 是同义反复。不猜一个填进来 —— 猜错就是"悄悄打开了别人"。
            return .failure("computer_open 要说清打开哪个 App ⇒ 我什么都没打开。")
        }
        // 地址判据先跑: 地址不合法就没必要去解析 App —— 回执要说的是"这个地址不行"。
        let verdict = ComputerAddress.judge(urlRaw)
        switch verdict {
        case .badScheme(let s):
            return .failure("「\(urlRaw)」用的是 \(s): 这个 scheme 我不碰 ⇒ 什么都没打开。"
                            + "只认 http / https —— 文件 / 脚本 / data: 那几类等于多开一条打开本机东西的路。")
        case .looksLikeQuery:
            return .failure("「\(urlRaw)」里有空格, 看着是搜索词不是网址 ⇒ 什么都没打开。"
                            + "要搜东西就分两步: 先 computer_open 一个搜索引擎(例如 url: \"baidu.com\"),"
                            + " 再在网页里的搜索框 setValue, 然后 press 搜索按钮。")
        case .notAnAddress:
            return .failure("「\(urlRaw)」认不出是网址 ⇒ 什么都没打开。"
                            + "给 http:// 或 https:// 开头的, 或者形如 baidu.com 的域名。")
        case .ok, .empty:
            break
        }
        let installed = installedInScope(session)
        // 三条分支的**判据**在 `ComputerTarget.openPlan`(纯函数, 冒烟能断言); 这里只执行。
        switch ComputerTarget.openPlan(query: q, installed: installed,
                                       running: runningApps(session)) {
        case .notInScope:
            let names = installed.map { label(bundle: $0.bundle, running: installed) }
                .joined(separator: " / ")
            let tail = names.isEmpty
                ? "名单里没有一个装着的 App ⇒ 先到 设置 › 集成 › 电脑操作 里勾上它。"
                : "能打开的: \(names)"
            return .failure("「\(q)」不在开放名单里(也可能本机没装) ⇒ 我没打开它。\(tail)")

        case .activate(let t):
            // 带地址 ⇒ 让**已经在跑的那个实例**开一个新标签页。
            if case .ok(let target) = verdict {
                return openURL(target, in: t)
            }
            // 已经在跑 ⇒ **只切前台**, 不再 launch 一次: 有些 App 被再 launch 会开新窗口
            // (用户眼里就是"它怎么又开了一个")。
            //
            // ⚠️ 不许用 `NSRunningApplication.activate(options:)` —— 在这个**裸进程**里它
            //    **返回 true 却什么都没做**(2026-11-10 实测: 先把前台让给访达, 再调
            //    `.activateAllWindows`, 返回值 true 而 `isActive` 仍是 false)。后果是回执写
            //    「已经切到前台」而它还在后面, 下一步 act/tap 要么点不动(后台点击无效)要么被
            //    「不是前台」拒掉 —— 典型的"回执在撒谎、零红灯"。
            //    `NSWorkspace.open(<App 包 URL>)` 才是真的置前: 实测 isActive=true, 而 pid
            //    与窗口数都不变(55577→55577 / 2→2 ⇒ 没有另起一份), 与下面 launch 那条分支
            //    用的是同一个 API。
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundle) else {
                return .failure("找不到「\(t.name)」的 App 包(\(t.bundle)) ⇒ 没法把它切到前台。")
            }
            guard NSWorkspace.shared.open(appURL) else {
                return .failure("系统拒绝了这次置前请求 ⇒ 「\(t.name)」还在后面, 什么都没动。")
            }
            // **按效果判**, 不按返回码: 置前请求发出去了也未必真到前台(实测 `activate` 就是这样)。
            for _ in 0..<15 {
                if Self.isFrontmost(bundle: t.bundle, pid: t.pid) { break }
                usleep(100_000)
            }
            guard Self.isFrontmost(bundle: t.bundle, pid: t.pid) else {
                return .failure("置前请求发出去了, 但 1.5 秒内「\(t.name)」没到前台"
                                + "(可能被系统挡了) ⇒ 请人自己点一下它的 Dock 图标, 或者先别动它。")
            }
            return .success(text: "「\(t.name)」本来就在运行 ⇒ 已经切到前台(没有新开窗口)。"
                            + "接下来用 computer_read 读它。")

        case .launch(let t):
            // 带地址 ⇒ 由系统**连带启动它并打开这个地址**, 不必先 launch 再打开(那样会开两个窗口)。
            if case .ok(let target) = verdict {
                return openURL(target, in: t)
            }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundle) else {
                return .failure("找不到「\(t.name)」的 App 包(\(t.bundle)) ⇒ 它可能已经被卸掉了。")
            }
            guard NSWorkspace.shared.open(url) else {
                return .failure("系统拒绝了这次启动「\(t.name)」的请求 ⇒ 什么都没打开。")
            }
            // ⚠️ **等它真的起来再回话**: `open` 只保证"启动请求发出去了", 而模型拿到 ok 之后
            //    下一个动作必然是 `computer_read` —— 差半秒就是"读不到窗口", 它只会把这次
            //    启动当成没发生, 于是重试。上限 4s: 再长就是在 socket 上干等(单连接顺序处理)。
            for _ in 0..<20 {
                if let live = runningApp(t.bundle), live.isFinishedLaunching {
                    return .success(text: "打开了「\(t.name)」。接下来用 computer_read 读它"
                                    + "(给 \(t.bundle) 或「\(t.name)」都行)。")
                }
                usleep(200_000)
            }
            // 慢 ≠ 失败: 大 App 起来要更久。把"请系统启动过"和"我还没看到它"分开说清楚。
            return .success(text: "已经请系统启动「\(t.name)」, 但 4 秒内还没看到它起来。"
                            + "过一会儿再 computer_read; 要是仍然不行, 让用户手动打开一次。")
        }
    }

    /// 让 `t` 打开这个地址。**整条路不走 AX** —— 两个浏览器的地址栏都没有导航手段。
    ///
    /// ⚠️ 为什么是 `NSWorkspace.open(_:withApplicationAt:)` 而不是 AppleScript:
    ///    AppleScript 要「自动化」那份 TCC, 而本 app 是 ad-hoc 签名 ⇒ 每次重新构建
    ///    designated requirement 都变、授权跟着失效。代价是**只能新开标签页**,
    ///    不能在当前那一页跳转 —— 人也是这么用的, 回执里写清就行。
    private func openURL(_ url: URL, in t: ComputerTarget.Candidate) -> ComputerResponse {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundle) else {
            return .failure("找不到「\(t.name)」的 App 包(\(t.bundle)) ⇒ 什么都没打开。")
        }
        // ⚠️ 结果要跨线程带回来, 所以用一个小盒子: 直接捕获 `var` 在 Swift 6 里会报
        //    "mutation of captured var in concurrently-executing code" —— 那是**编译告警**,
        //    而 `run.sh` 把告警当硬门。
        final class Box: @unchecked Sendable {
            var opened = false
            var why: String?
        }
        let box = Box()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let sem = DispatchSemaphore(value: 0)
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { app, error in
            box.opened = (app != nil)
            box.why = error?.localizedDescription
            sem.signal()
        }
        // 5 秒只是"等系统回话"的上限, **不是**加载上限 —— 页面什么时候画出来与我们无关。
        if sem.wait(timeout: .now() + 5) == .timedOut {
            return .failure("系统 5 秒内没回应「用 \(t.name) 打开 \(url.absoluteString)」 ⇒ 不确定开没开。"
                            + "先用 computer_read 看一眼; 要是没有新标签页, 让用户自己打开。")
        }
        guard box.opened else {
            let why = box.why.map { "(\($0))" } ?? ""
            return .failure("系统拒绝用「\(t.name)」打开 \(url.absoluteString)\(why) ⇒ 什么都没打开。")
        }
        return .success(text: "已经用「\(t.name)」打开 \(url.absoluteString)（新标签页）。"
                        + "页面要几秒才画完 —— 等一会儿再 computer_read, 现在读多半只有个空壳。")
    }

    // MARK: - 指认 → 定位

    /// 作用域内**当前正在跑**的 App。
    ///
    /// ⚠️ 为什么先按作用域过滤再挑: 选不中的那一半**根本不该出现在候选里** ——
    ///    否则 `pick` 命中一个不在作用域的 App, 后面还要再挡一次(两处判就是两处会漂),
    ///    而且失败回执里会泄出"本机正跑着哪些 App"这类与本次任务无关的信息。
    ///
    /// ⚠️ 取"谁在跑"那一行不许换回 `NSWorkspace.shared.runningApplications` —— 见 `runningApp`。
    func candidatesInScope(_ session: ComputerSessionScope) -> [ComputerTarget.Candidate] {
        ComputerTarget.candidates(inScope: session.readSet, running: runningApps(session))
    }

    /// 某个 bundle **此刻在跑的那个进程**(没有就 nil)。**每次现问系统。**
    ///
    /// ⚠️⚠️ **不要用 `NSWorkspace.shared.runningApplications`** —— 2026-10-29 实测(macOS 14.8.1):
    ///    在不抽 run loop 的进程里, 它返回的是**首次查询那一刻的快照**, 之后再起的 App
    ///    永远不出现。helper 正是"阻塞在 `accept()` 上一个 run loop 都不跑"的裸进程 ⇒
    ///    boss 那次 `computer_open` 一路回"4 秒内还没看到它起来"、`computer_read` 回
    ///    "它们现在都没在运行", 而 `pgrep` 明明看得见 —— **回执在撒谎, 零红灯**。
    ///    同一进程里抽 60ms run loop 就恢复正常(枚举 0→1), 说明它靠通知刷新;
    ///    而 `runningApplications(withBundleIdentifier:)` 是**每次真问系统**的同步查询
    ///    (同一实测: 起 App 后立刻 0→1), 所以这里按 bundle 逐个问, 不赌"什么时候抽过 loop"。
    func runningApp(_ bundle: String) -> NSRunningApplication? {
        // `processIdentifier` 在 App 已退出但还在列表里时是 -1 ⇒ 那个 pid 读不到任何东西。
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .first { $0.processIdentifier > 0 }
    }

    /// 名单里**在跑**的那一份(判据只认 bundle/name/pid 三样 ⇒ 交给 `mangox/Models` 的纯函数)。
    func runningApps(_ session: ComputerSessionScope) -> [ComputerTarget.Running] {
        runningApps(for: session.read.sorted())
    }

    /// 同上的**指定名单版**（`open` 要的是更宽的那一档，见 `installedInScope`）。
    private func runningApps(for bundles: [String]) -> [ComputerTarget.Running] {
        bundles.compactMap { bundle in
            guard let app = runningApp(bundle) else { return nil }
            return ComputerTarget.Running(bundle: bundle,
                                          name: app.localizedName
                                              ?? displayName(bundle: bundle, running: []),
                                          pid: app.processIdentifier)
        }
    }

    /// 当前前台的 App。**也不用 `NSWorkspace.frontmostApplication`** —— 同一个冻结坑
    /// (实测: 计算器的 `isActive` 已经是 true, 它还在报 Chrome, 而且此后一直报 Chrome)。
    ///
    /// ① 名单里 `isActive` 的那个最准 —— 那是系统标的"活动 App"(实测不冻结);
    /// ② 名单里一个都不 active ⇒ 前台是个**没开放**的 App, 这时候要的只是"它是谁",
    ///    从 WindowServer 最前面的普通窗口(layer 0)反查 owner 就够了(不需要屏幕录制权限)。
    private func frontmost(_ session: ComputerSessionScope) -> (bundle: String, name: String)? {
        for c in candidatesInScope(session) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: c.bundle)
                .first(where: { $0.processIdentifier == c.pid && $0.isActive }) {
                return (c.bundle, app.localizedName ?? c.name)
            }
        }
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        // WindowServer 的列表是**前到后**排的 ⇒ 第一个 layer 0 的窗口就是最前面那个 App 的。
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let app = NSRunningApplication(processIdentifier: pid) else { continue }
            return (app.bundleIdentifier ?? "", app.localizedName ?? "那个 App")
        }
        return nil
    }

    /// 名单里**装了**的 App(**不管在不在跑**) —— `open` 的候选表, 也用来回答
    /// "他是不是勾了它、只是没打开"。
    ///
    /// ⚠️ 为什么不能复用 `candidatesInScope()`: 那个只列**正在跑**的, 而这两件事要解决的
    ///    正是"它没在跑"。名单是用户手勾的几个, 逐个问 LaunchServices 不贵。
    /// ⚠️ 勾了但已经卸掉的 bundle **不列进来**(列了也打不开, 只会让模型多试一次)。
    /// ⚠️ 名单用 `readableOrVisible`（碰面）而不是 `read`：打开一个 App 不动它里面的东西,
    ///    只勾了「视觉」的人也该能打开它（2026-11-10 的结论, 2026-12-11 review 把这里的名字改成
    ///    与那句话一致的写法）。
    func installedInScope(_ session: ComputerSessionScope) -> [ComputerTarget.Candidate] {
        let list = session.readableOrVisible.sorted()
        let running = candidatesInScope(session)
        return list.compactMap { bundle in
            if let live = running.first(where: { $0.bundle == bundle }) { return live }
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else {
                return nil
            }
            return ComputerTarget.Candidate(bundle: bundle,
                                            name: displayName(bundle: bundle, running: running),
                                            pid: 0)
        }
    }

    /// 空 query = **当前前台**; 其余交给 `ComputerTarget.pick`(纯函数, 冒烟能断言)。
    private func resolve(query: String,
                         in candidates: [ComputerTarget.Candidate],
                         session: ComputerSessionScope) -> ComputerTarget.Candidate? {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let front = frontmost(session) else { return nil }
            return candidates.first { $0.bundle == front.bundle }
        }
        return ComputerTarget.pick(query: query, in: candidates)
    }

    /// 命中"没有可读控件层"时的说明。
    ///
    /// ⚠️ **两种可能都要写**("自绘不暴露" / "确实是空的"): 判据分不出它们, 而且分错了
    ///    的代价不对称 —— 说成"空的"会让模型以为读成功了, 然后基于"这个窗口只有三个按钮"
    ///    去推断用户想干什么。那是本轮最坏的一种错。
    // MARK: - 读不完的两件事: 说清 / 记住 (2026-11-02)

    /// 没读完时的开场白。**必须给下一步**, 否则模型只会原地重读一次 —— 那正是最贵的动作。
    ///
    /// 数字必须带上: "只给了前 N 项"是模型唯一能据以改策略的信息 —— 它**看不到截断点**,
    /// 一棵被截断的树与一棵完整的树在快照上长得一模一样。
    static func partialReadNote(_ stop: AXAdapter.StopReason,
                               app: String,
                               rows: Int,
                               elapsed: TimeInterval) -> String {
        switch stop {
        case .complete:
            return ""
        case .timeout:
            return "⚠️「\(app)」这次没读完: 走到 \(Int(elapsed)) 秒(上限 \(Int(AXAdapter.readTimeout)) 秒)"
                + "就停了, 快照里那 \(rows) 项只是**前面一部分**, 不是全部。"
                + "这个窗口的界面很大(几百封邮件、上千行列表都算)。别在这里反复重读 —— 那要再等于同样久;"
                + " 要么先在已读到的部分里找(你要的也许就在前几项), 要么让这个 App 先切到/滚到你关心的位置再读。\n\n"
        case .budget:
            return "⚠️「\(app)」这次只读到 \(AXAdapter.maxNodes) 个节点就到上限了, 快照里那 \(rows) 项"
                + "只是**前面一部分**, 不是全部。要么在已读到的部分里动手, 要么让这个 App 先缩小范围"
                + "(切到具体文件夹 / 收起列表)再读。\n\n"
        }
    }

    /// 把这次读的结果记一行给 App 侧看 —— `~/.mangox/computer/health/<bundle>.json`。
    ///
    /// ⚠️ 为什么走**文件**而不是给协议加字段: 这条观测的消费者是**设置页**(App 进程),
    ///   它只需要"最近一次读成什么样", 不需要实时。加字段要同时改协议、两侧解析、冒烟夹具;
    ///   写文件是单向的, 坏了大不了不显示, 不会把"读"这条路本身弄挂。
    /// ⚠️ **每次读都写(包括成功)**: 成功那条会把之前"读爆了"的标记自动盖掉 ——
    ///   这就是"名单自己长出来、也自己退回去", 不需要谁记得去删黑名单。
    static func recordReadHealth(bundle: String,
                                 name: String,
                                 stop: AXAdapter.StopReason,
                                 rows: Int,
                                 elapsed: TimeInterval) {
        let dir = NSHomeDirectory() + "/.mangox/computer/health"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "bundle": bundle,
            "name": name,
            "at": Date().timeIntervalSince1970,
            "elapsedMs": Int(elapsed * 1000),
            "rows": rows,
            "stop": stop.rawValue,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        else { return }
        // bundle 里的点号当文件名没问题; 只防 `/`(理论上不会有, 但拼路径就得防)。
        let path = dir + "/" + bundle.replacingOccurrences(of: "/", with: "_") + ".json"
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private func lackOfControlsNote(app: String, nodes: Int) -> String {
        "⚠️「\(app)」的这个窗口里读不到可读的控件: 只拿到 \(nodes) 个节点, 没有任何文本/输入/列表。"
        + "两种可能: ① 这个 App 是自绘的、不向系统暴露界面(微信就是这样), 那样的 App 只能截图看;"
        + " ② 窗口确实是空的(例如刚新建的白页)。先换一个 App 试, 或者问用户这个界面上本来应该有什么。"
    }

    /// 重读预算用尽后**仍然**只有外壳时的回执（2026-11-19，WPS 实测后补）。
    ///
    /// ⚠️ 为什么需要单独一句：`lacksReadableControls` 判的是"树里**一个内容角色都没有**"
    ///    （微信那种）。WPS 不是那种 —— 它的工具栏有一堆 `statictext`，那道判据**通过**，
    ///    于是回执照旧只有工具栏那几十个按钮，而正文（用户真正要看的那一块）一个字都没有。
    ///    实测量级：一篇只有七个字的文档覆盖率 **1%**、表格 **3%**。
    /// ⇒ 这里的判据是"**面积**"而不是"有没有"：重读到上限之后覆盖率仍然低，就把这件事说出来。
    /// ⚠️ 不把话说死（同 `lackOfControlsNote`）：真的空白文档覆盖率也低，两者在树上同构。
    private func shellOnlyNote(app: String, coverage: Double, includeImage: Bool) -> String {
        let pct = Int((coverage * 100).rounded())
        var s = "⚠️ 读到的只有窗口外壳（内容控件只占窗口面积 \(pct)%）：正文很可能不在 AX 里 ——"
            + " 自绘的画布就是这样（WPS 的文字/表格正文：工具栏能读能按, 正文读不到）。"
        s += "两种可能：① 正文是自绘的；② 这份文档本来就是空的。"
        s += includeImage
            ? "这次带了截图, 以图为准。"
            : "要看清就再说一次 read 并带 includeImage（图片是读的第二种表示）。"
        return s
    }

    /// 作用域里**一个能用的 App 都没有**时的回执 —— 两种成因**必须分开说**。    ///
    /// ⚠️ 2026-10-29 boss 拿着截图问「我都配置这个了, 权限已经足够了」: 他名单勾好了, 只是
    ///    那个 App 当时没在运行, 而回执说的是"没有开放任何 App。(在设置里勾选)" ——
    ///    他勾了。**同一条回执在"事实"和"下一步"两处都错**, 比不说更糟: 人照着它去设置页,
    ///    看到勾选明明是好的, 于是只剩下"这个功能坏了"。
    private func emptyScopeNote(_ session: ComputerSessionScope, verb: String) -> String {
        guard !session.read.isEmpty else {
            return "没有开放任何 App ⇒ 我不\(verb)界面。(在 设置 › 集成 › 电脑操作 里勾选; 改完下一次对话生效)"
        }
        let names = session.read.sorted().map { label(bundle: $0, running: []) }
            .joined(separator: " / ")
        return "你开放了「\(names)」, 但它们现在都没在运行 ⇒ 没有可\(verb)的窗口。"
            + "先把 App 打开(或者让我用 computer_open 打开), 再\(verb)。"
    }

    /// 选不中时的人话。⚠️ 三种原因要分开说, 它们的下一步完全不同:
    /// ① 名单空(没勾) / ② **勾了但它没在跑**(打开它就行) / ③ 压根不在名单里(只能换目标或问人)。
    private func refusal(_ session: ComputerSessionScope,
                         query: String,
                         available: [ComputerTarget.Candidate],
                         verb: String) -> String {
        let names = available.map { label(bundle: $0.bundle, running: available) }
            .joined(separator: " / ")
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty, let front = frontmost(session) {
            return "当前前台是「\(front.name)」, 它不在开放名单里 ⇒ 我不\(verb)它。能\(verb)的: \(names)"
        }
        // ⚠️ 这一段是给 boss 那次失败补的: "勾了但没在跑"是最常见的一种, 而且它有**唯一一个**
        //    明确的下一步(打开它)。笼统说成"没在跑, 或者不在名单里", 两个都不是 —— 模型只能
        //    换目标或者去问人, 而它本来只差一次启动。
        if let installed = ComputerTarget.pick(query: q, in: installedInScope(session)) {
            let who = displayName(bundle: installed.bundle, running: available)
            return "「\(who)」在你开放的名单里, 但它现在没在运行 ⇒ 没有可\(verb)的窗口。"
                + "先把它打开(或者让我用 computer_open 打开它), 再\(verb)。现在有窗口的: \(names)"
        }
        return "「\(q)」不在开放名单里 ⇒ 我不\(verb)它。现在有窗口的: \(names)"
    }

    /// 回执里怎么称呼一个 App: **名字 + bundle id**。
    ///
    /// ⚠️ 为什么非要带 bundle id: 没在跑的 App **拿不到本地化名**(实测 —— helper 是裸可执行
    ///    文件, `Bundle.preferredLocalizations` 恒 `["en"]` ⇒ `CFBundleDisplayName` /
    ///    `.localizedNameKey` / 已废弃的 `LSCopyDisplayNameForURL` 三条路全给英文名), 于是
    ///    中文机器上「计算器」在回执里写作 `Calculator`。带上 bundle id 就有了一个**语言无关**
    ///    的说法: 模型照着重试一定选得中(见 `ComputerTarget.pick` 的 bundle 全等那一档)。
    private func label(bundle: String, running: [ComputerTarget.Candidate]) -> String {
        "\(displayName(bundle: bundle, running: running))(\(bundle))"
    }

    /// 显示名: 在跑就用进程报的那个(系统 App 在中文机器上叫「计算器」), 没在跑退回包里那个。
    private func displayName(bundle: String, running: [ComputerTarget.Candidate]) -> String {
        if let live = running.first(where: { $0.bundle == bundle }) { return live.name }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
           let name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !name.isEmpty {
            return name
        }
        return ComputerTarget.lastSegment(of: bundle)
    }

    /// 作用域判据的**这一层**: 只认会话的读面名单。
    ///
    /// ⚠️ 名单为空 ⇒ 拒。理由同 `PeerCheck`: 空不是"全都行", 空是"没开放"。
    /// ⚠️ 名单现在**逐会话**（`session.read`）—— 同一个进程里，A 会话勾了 Safari 不代表
    ///    B 会话能读 Safari。P1 之前这条是进程级的，因为一个进程就一个会话。
    /// 真正的"动作面 / 恒拒判据"在 `mangox/Models` 上的纯函数里(能被冒烟断言)。
    func isInScope(pid: pid_t, session: ComputerSessionScope) -> Bool {
        guard !session.read.isEmpty else { return false }
        return candidatesInScope(session).contains { $0.pid == pid }
    }
}
