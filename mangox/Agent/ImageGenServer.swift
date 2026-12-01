//
//  ImageGenServer.swift
//  P21 批 3: 生图的一问一答服务（2026-12-01）。
//
//  ── 它为什么存在 ────────────────────────────────────────────────────────────
//  工具面只能在 pi 里注册（Swift 侧没有注册入口）⇒ 必须有一支 TS 扩展接住
//  `generate_image`。但**发请求的三件事一件都不能放在 TS 里**：
//    ① key 不出 App —— 放进 spawn env 就多一份能被 `ps` 看见的拷贝；
//    ② base64 不进模型上下文 —— 1K 图约 1.5 MB，交回模型等于每次生图烧掉一大截窗口，
//       而模型对那串字符什么也做不了；
//    ③ 落盘必须走 `ImagePipeline` —— 只有走它才共用缩略缓存与会话回收。
//  ⇒ 分工：TS 只做**哑转发**（读 env → 连 socket → 发一行 → 收一行），
//    HTTP / 解码 / 落盘全在这里。判据写在这侧才有断言可写（扩展不参与 Swift 编译）。
//
//  ── ⚠️ sessionID 不进协议 ────────────────────────────────────────────────────
//  服务在 spawn 时创建，闭包里已经绑好本次会话。**让扩展传 sessionID 是给自己埋雷**：
//  传错一步图就落进别的会话目录，而这错**不会报**，只表现为"图不见了"。
//
//  ── ⚠️ 串行，一次一条 ────────────────────────────────────────────────────────
//  同一轮里模型可能连着调两次 `generate_image`；接成并发只会让两条请求抢同一个
//  session 的二三十秒超时。串行的代价是第二条多等一会儿 —— 而第二条本来也要等钱。
//
//  ── ⚠️ 同步阻塞桥接 async ────────────────────────────────────────────────────
//  accept 循环跑在**自己的队列**上（不是主线程），所以在这里 `DispatchSemaphore.wait()`
//  是安全的：等的是"一次网络往返"，不是"一个 UI 事件"。反过来说，**这段代码永远不许
//  搬到 @MainActor 上** —— 那会把界面钉死十几秒（同 P18 helper 的 `AXAdapter` 那条）。
//

import Foundation

/// 生图服务。一个 transport 一个实例，`start()` 拿到 socket 路径，`stop()` 收摊。
///
/// 生命周期与 spawn 对齐：`PiRpcTransport.spawnProcess` 里起、`shutdown` 里停。
/// ⚠️ 起不来（bind 失败 / 目录不可写）**返回 nil 而不是崩** —— 崩掉一个 App 去换
/// "图生不出来"这一件事，代价不对等。nil ⇒ 扩展不挂 ⇒ 模型根本看不到这个工具。
final class ImageGenServer {

    // MARK: - 协议类型

    // ⚠️ 协议现在**只有一个字段** `prompt`。2026-12-01 之前还有 `quality`（`best`/`fast`），
    //    那是设计错误：模型自己选档 ⇒ 用户在设置页选的档位被静默覆盖，而账单只差 5.7 倍。
    //    ⇒ 档位归设置，扩展不再发、这里也不再读（老扩展文件发了也无害，会被忽略）。
    //    实际协议以 `handleLine` 为准，这里不放结构体说明书（一份会过期的文档比没文档更坏）。

    /// 回执。`text` 就是模型看到的那一句话（图本身不经手模型）。
    struct Reply {
        let ok: Bool
        let text: String

        static func failure(_ reason: String) -> Reply { Reply(ok: false, text: reason) }
    }

    // MARK: - 状态

    private let sessionID: UUID
    private let acceptQueue = DispatchQueue(label: "mangox.imagegen.accept")
    /// 跨队列读写（`stop()` 在主线程、循环在自己的队列）⇒ 必须加锁，不能用裸 Bool。
    private let lock = NSLock()
    private var listenFd: Int32 = -1
    private var stopped = false
    private(set) var socketPath: String?

    init(sessionID: UUID) { self.sessionID = sessionID }

    deinit { stop() }

    // MARK: - 路径

    /// 冒烟注入: **进程级**重定向 socket 的根目录。
    ///
    /// ⚠️ 为什么必须是进程级（同 `ImagePipeline.attachmentsRootOverride` 那条）：`start()` 的
    ///    路径是 `makeSocketPath()` 自己算的，没有函数级参数可传 ⇒ 冒烟会往**真实**的
    ///    `~/.mangox/` 里 bind 一个 socket。用例正常跑完 `stop()` 会删掉，但**断言失败当场
    ///    `exit`** 的那条路径上不会 —— 于是每红一次，用户的家目录里就多一个死 socket，
    ///    而它们正是"排查时被当成进程还没起"的那种假线索。
    nonisolated(unsafe) static var rootOverride: String?

    /// 当前生效的根（随 override 变化；守卫断言读它 —— **政策与解析拆开**，否则守卫变自证）。
    static var root: String { rootOverride ?? (NSHomeDirectory() + "/.mangox") }

    /// `~/.mangox/imagegen-<8hex>.sock`。
    ///
    /// ⚠️ 必须短：`sun_path` 只有 104 字节，而 `NSHomeDirectory()` 在某些配置下能到 60+
    /// （用户目录带长名）。8 位随机后缀 + 固定前缀 ≈ 43 字节，留足余量。
    /// ⚠️ 不能用 sessionID 前 8 位当后缀：同一会话可能先后起两个 transport（换了模型），
    /// 前一个的 socket 还没被 `stop()` 收掉时，第二个 `bind` 会 EADDRINUSE —— 而那只
    /// 表现成"这次 spawn 没有生图工具"。随机后缀让两代人互不相撞。
    static func makeSocketPath() -> String {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            .prefix(8).lowercased()
        return root + "/imagegen-" + suffix + ".sock"
    }

    // MARK: - 起停

    /// 起监听并开始接连接。返回 socket 路径；`nil` = 起不来（不崩）。
    ///
    /// ⚠️ **判据是 accept 循环真的跑起来了**，不是"文件出现了"。文件在有两种意思：
    /// ① 有人在听 ② 上个进程绑过又没了（同 `ComputerHost.socketIsListening` 那条注释）。
    /// 所以调用方要的是"`start` 返回了路径"，而 `start` 在 `bind` + `listen` 都成功之后
    /// 才返回 —— 不额外做一次 `connect` 探活（那要等队列先跑到 `accept`，反而引入竞态）。
    func start() -> String? {
        let path = Self.makeSocketPath()
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // 上一代残留（理论上随机后缀不会撞，但强杀过的进程可能留下同名文件）
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = path.utf8
            // 留一格给结尾的 NUL —— `sun_path` 是 C 串，写满就没有终止符了。
            let n = min(bytes.count, buf.count - 1)
            buf.copyBytes(from: Array(bytes.prefix(n)))
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && listen(fd, 8) == 0
            }
        }
        guard bound else {
            close(fd)
            return nil
        }
        // 目录 0700 + 文件 0600：只有当前用户能连。
        // ⚠️ 这就是全部的访问控制 —— 不做 `PeerCheck`（那是 helper 的活：它跑在
        //    **独立的进程**里，才需要靠祖先 pid 判断"是不是我们起的"）。这里 socket
        //    由 App 自己持有，路径只出现在 pi 子进程的 env 里，同用户的其他进程要连
        //    得先知道这个随机名。多一道 pid 校验换不来实质安全，只会多一处可能误判的错。
        chmod(path, 0o600)

        lock.lock()
        listenFd = fd
        socketPath = path
        stopped = false
        lock.unlock()

        acceptQueue.async { [weak self] in self?.acceptLoop() }
        return path
    }

    /// 收摊：关 fd + 删文件。
    ///
    /// ⚠️ **顺序**: 先 `close` 再 `unlink`。反过来的话，一个正卡在 `accept()` 上的循环
    /// 会在文件消失之后仍然接受连接（fd 还在），于是"路径没了但仍然有人连得上"。
    /// 先 close 会让 `accept` 立刻返回 -1，循环自己退出。
    func stop() {
        lock.lock()
        let fd = listenFd
        let path = socketPath
        listenFd = -1
        socketPath = nil
        stopped = true
        lock.unlock()

        if fd >= 0 { close(fd) }
        if let path { unlink(path) }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    // MARK: - 接连接

    private func acceptLoop() {
        while !isStopped {
            lock.lock()
            let fd = listenFd
            lock.unlock()
            guard fd >= 0 else { return }

            let conn = accept(fd, nil, nil)
            if conn < 0 {
                // EINTR = 被信号打断（正常的），下一轮接着等。
                // 其余（含 `stop()` 关掉 fd 之后的 EBADF）⇒ 用 `stopped` 判定，不靠 errno 猜。
                if errno == EINTR { continue }
                if isStopped { return }
                // 兜底：读一次 fd 是否还在（被外部关掉的情况）
                continue
            }
            handle(conn)
            close(conn)
        }
    }

    /// 读**一行**、处理、回**一行**、返回。
    ///
    /// ⚠️ 攒字节到 `\n` 才解码（同 computer 扩展那条）：socket 的 chunk 边界与字符边界
    /// 无关，每来一块就 `String(decoding:)` 会把跨块的汉字劈成两半，两半各解成 U+FFFD
    /// ⇒ 提示词里凭空多出替换字符，而整条链路零报错。
    private func handle(_ fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { return }          // 对端关了 / 出错 —— 没有请求就没有回执
            buffer.append(contentsOf: chunk.prefix(n))

            if let idx = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer.prefix(upTo: idx), as: UTF8.self)
                let reply = handleLine(line)
                writeAll(fd: fd, data: Self.encode(reply))
                return                     // 一问一答，不多读
            }
            // 防呆：一行超过 1 MB 一定不是我们的协议（提示词写满也不到 64 KB）
            if buffer.count > 1_048_576 { return }
        }
    }

    private func handleLine(_ line: String) -> Reply {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // ⚠️ 坏 JSON 回一句错误，**不崩** —— 崩掉整个 App 只因为扩展发错一个字节，
            //    代价与"这张图没画成"完全不对等（判据 §10 批 3 明写的）。
            return .failure(L("扩展递来的不是一段 JSON"))
        }
        let prompt = (obj["prompt"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !prompt.isEmpty else { return .failure(L("提示词是空的")) }
        // 档位来自**设置**，不来自工具参数。2026-12-01 的事故：模型自己传了
        // `quality:"fast"`，设置里的「最好」整个失效 —— 用户以为在用 H3，账上是 ¥0.025。
        // ⇒ 协议里那个 `quality` 字段**故意不读**（扩展也不再发它）。
        // ⚠️ 用 `imageQualitySnapshot` 而不是 `imageQuality`：这里跑在 acceptQueue 上，
        //    `@Published` 不是线程安全的（见那个属性的注释）。
        let quality = MiniMaxSettings.shared.imageQualitySnapshot

        // ⚠️ 括号不能省: `switch Self.run { … } { case … }` 里那个 trailing closure 会被
        //    解析成 switch 语法的歧义位置（编译器给的是 warning，但读起来像两个大括号叠着）。
        let result = Self.run { try await MiniMaxImage.generate(prompt: prompt,
                                                               quality: quality,
                                                               sessionID: self.sessionID) }
        switch result {
        case .success(let image):
            return Reply(ok: true, text: image.summaryLine)
        case .failure(let error):
            let face = error.face
            return .failure(face.title + "。" + face.detail)
        }
    }

    // MARK: - 编解码

    private static func encode(_ reply: Reply) -> Data {
        let obj: [String: Any] = ["ok": reply.ok, "text": reply.text]
        // ⚠️ 回执的 JSON 解不开就等于对端收到空行 —— 但那两个字段都是 String/Bool，
        //    `JSONSerialization` 不会失败。真失败就退一个手拼的最小体，别让对端干等。
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else {
            return Data(("{\"ok\":false,\"text\":\"encode failed\"}\n").utf8)
        }
        return data + Data([0x0A])
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = write(fd, base.advanced(by: sent), raw.count - sent)
                if n <= 0 { return }      // 对端提前关了：没人收就算了
                sent += n
            }
        }
    }

    // MARK: - 同步桥接 async

    /// 把一次 `async` 调用在**非主线程**上同步等回来。
    ///
    /// ⚠️ `Task.detached` 而不是 `Task`：继承当前 actor 上下文会把网络等在 accept 队列的
    ///    隔离域里跑一遍，而这里没有任何状态要共享。
    /// ⚠️ 结果用加锁的盒子传：`Task` 与 `sem.wait()` 在不同线程上，裸 `var` 是数据竞争
    ///    （Swift 6 严格并发会直接报错）。
    private static func run<T>(_ op: @escaping () async throws -> T) -> Result<T, MMError> {
        let box = ResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.set(.success(try await op()))
            } catch let error as MMError {
                box.set(.failure(error))
            } catch {
                box.set(.failure(.transport(error.localizedDescription)))
            }
            sem.signal()
        }
        sem.wait()
        return box.value ?? .failure(.transport(L("生图没有返回任何结果")))
    }
}

/// 跨线程传一次结果的小盒子（见 `ImageGenServer.run`）。
private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<T, MMError>?

    func set(_ result: Result<T, MMError>) {
        lock.lock(); stored = result; lock.unlock()
    }

    var value: Result<T, MMError>? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}
