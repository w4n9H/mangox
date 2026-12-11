//
//  CaseComputerHost.swift
//  电脑操作助手的**生命周期**(2026-11-11; 2026-12-12 P1 改成"全 App 一份")。
//
//  为什么这条必须有: 助手这条链上的错**一条都不报错**, 全是零红灯的症状:
//    ① socket 路径拼错 / helper 拷错位置 ⇒ 界面只表现为"读不到界面";
//    ② `socketIsListening` 只看"文件在不在" ⇒ 把一条没人听的路径发给扩展, 整轮 `ECONNREFUSED`;
//    ③ 死 socket 没人扫 ⇒ `~/.mangox/` 攒一堆指向空路径的文件, 排查时把人引向"进程还没起";
//    ④ 令牌登记表没有反例 ⇒ 未登记的令牌被当成"默认作用域"(那等于把授权交给"谁先连上来")。
//
//  🔺 2026-12-12（P1）: 进程从"每会话一份"变成**全 App 一份**（`ComputerHost.shared`），
//    会话之间的区别只剩**令牌**。所以这条用例的判据也跟着换了：
//      · "每会话一条独立 socket"那条**没有废**（两个 MangoX 实例之间仍然要分开），
//        但它的理由从"会话之间"变成"实例之间"；
//      · "空名单不起进程"那条判据**搬走**了 —— `start` 现在不知道任何作用域（它不收名单），
//        那道门的判据落在调用方（`PiRpcTransport.spawnProcess` 的 `computerBundles.isEmpty`）
//        与 helper 侧（未登记令牌一律拒）；
//      · 新增令牌登记表的反例（未登记 ⇒ nil、撤了 ⇒ nil、空令牌 ⇒ 拒、满了 ⇒ 拒）。
//
//  ⚠️ **这里不起任何子进程、也不依赖宿主装了什么**(2026-11-13 CI 红之后定的)。
//    走过的两条路, 都别再走:
//      ① shell + `env python3` 当假 helper —— 要 PATH 里有 python3, 而 **GitHub runner 的
//         PATH 里没有** ⇒ 127 退出, 假 helper 静默起不来; 而"它真起了没"那条判据当时恰好
//         写成 `allSatisfy`(对空数组恒真) ⇒ **假绿**, 门禁红在别处, 查了半天。
//      ② 独立编一个小二进制当假 helper —— 门禁多一条构建路径、多一个 `@main`, 还要处理
//         代码签名(dyld 先接手, 里面的 `exit` 收掉的是 dyld —— 现象是"起了又立刻没了")。
//    ⇒ 判据改成**全在进程内**: 自己 `socket()`/`bind()`/`listen()` 造现场, 直接量
//      `socketIsListening` / `sweepDeadSockets` / `helperPath` / `socketPath`。
//      代价说清楚: 「`start` 真 spawn 出进程、`stop` 真 terminate」这两步**不再有判据**。
//      能兜住的只有分支 —— `start` 不 spawn 的那两支(空名单 / 没有 helper)在这里验;
//      `stop` 的 terminate + unlink 是顺序代码, 没有分支可判。
//

import Foundation

extension SmokeMain {

    @MainActor
    static func caseComputerHost() async {
        print("== T-HOST 电脑操作助手的生命周期 ==")

        let dir = fixtureDir("computer-host")
        // ⚠️ **socket 路径有 104 字节硬上限**(`AF_UNIX path too long`): 夹具目录在
        //    `.../T/mx-smoke-<36 位 UUID>/computer-host-<8 位>/` 里, 再拼 `.mangox/compute-<36 位>.sock`
        //    就超了 —— 绑不上, 而现象是"起不来"(踩过一次)。⇒ 现场改到短路径。
        let short = "/tmp/mxsh-" + String(UUID().uuidString.prefix(8))
        let sockDir = short + "/.mangox"
        try? FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: short) }

        // ① helper 在包里的位置。拷错(`Contents/MacOS` 写成 `MacOS`)时 `Process.run()` 抛
        //    "No such file", 而用户看到的现象只是"读不到界面" —— 中间**没有任何红灯**。
        let exe = ComputerHost.helperPath(bundlePath: "/Applications/MangoX.app")
        check(exe == "/Applications/MangoX.app/Contents/MacOS/" + ComputerHost.helperExecutableName,
              "T-HOST helper 位置 = <bundle>/Contents/MacOS/<name> (实际 \(exe))")

        // ② 每条 socket 的名字里带 id 而不是固定名: 两个 MangoX 实例(正式版 + 自编的 debug 版)
        //    同时开着时, 固定名会让后起的那个 `bind` 失败, 而先起的那个还握着权限
        //    ⇒ 模型静默读到**老的那份**。
        //    🔺 P1: id 现在**每个 App 实例一个**（进程一份），不再是"每个会话一个" —— 理由
        //    从"会话之间"[②] 变成了"实例之间"，而 `socketPath` 的契约没变。
        let p1 = ComputerHost.socketPath(home: short, id: "AAA")
        let p2 = ComputerHost.socketPath(home: short, id: "BBB")
        check(p1 != p2 && p1 == short + "/.mangox/compute-AAA.sock",
              "T-HOST socket 名带实例 id (同 id 才复用; 固定名 ⇒ 后起的实例绑不上, 静默读老的那份)")

        // ③ P1: 进程是**单例**。会话之间的区别只剩令牌 —— 这就是"共享一份"能成立的前提。
        check(ComputerHost.shared === ComputerHost.shared,
              "T-HOST 助手进程全 App 一份 (每会话一份 ⇒ N 份进程、N 次 TCC、团队模式起 3~4 个)")

        // ④ helper 不在包里 ⇒ nil。给一条连不上的路径, 换来的是整轮每一次读都 `ECONNREFUSED`,
        //    而模型会把它读成"界面上什么都没有"。这条也是**不 spawn** 的那一支。
        //    ⚠️ 用一次性的实例（不是在单例上试）: 单例要是真起过，这里会把它收掉。
        let ghost = ComputerHost()
        check(ghost.start(home: short, bundlePath: dir + "/NoSuch.app") == nil,
              "T-HOST helper 不存在 ⇒ start 返回 nil (起不来就要如实说, 不许给一条连不上的路径)")
        ghost.stop()
        check(ghost.socketPath == nil, "T-HOST 没起过 / 起不来时 stop 是安全的空操作")
        check(!ghost.isRunning,
              "T-HOST 没有进程时「在跑」为假 (登记 / 注销都以它为准, 不拿路径非空当在跑)")

        // ④b 令牌登记表（P1 的安全边界）: **未登记 ⇒ nil**，永不回落到某个全局作用域。
        //    这四个反例是这条链上唯一"静默"的地方 —— helper 是常驻的，"谁在跟它说话"
        //    已经推不出"它该看到什么"了。
        var reg = ComputerSessionRegistry()
        let scopeX = ComputerSessionScope(read: ["com.apple.Safari"], act: [])
        check(reg.scope(for: "s-x") == nil,
              "T-HOST 未登记的令牌取不到作用域 (取到了 = 谁先连上来谁就能读)")
        check(!reg.open(token: "   ", scope: scopeX) && reg.count == 0,
              "T-HOST 空令牌不许登记 (空不是「默认会话」)")
        check(reg.open(token: "s-x", scope: scopeX) && reg.scope(for: "s-x") == scopeX,
              "T-HOST 登记后按令牌取到作用域")
        let scopeY = ComputerSessionScope(read: ["com.apple.mail"], act: [])
        check(reg.open(token: "s-x", scope: scopeY) && reg.scope(for: "s-x") == scopeY,
              "T-HOST 同一令牌再登记 = **更新** (这条就是「改设置不必重启 helper」的落点)")
        reg.close(token: "s-x")
        check(reg.scope(for: "s-x") == nil,
              "T-HOST 注销之后取不到 (撤不掉的令牌 = 一条活过会话的授权)")
        reg.close(token: "s-x")
        check(reg.scope(for: "s-x") == nil, "T-HOST 注销是幂等的 (会话收尾不该还要先问「我在不在册」)")
        // ⚠️ 令牌的归一化必须**三处同源**（2026-12-11 review）：只归一化 `open` 的话，
        //    一条带空白的令牌会"登记进去、取不到（fail closed，安全）、**也撤不掉**" ——
        //    最后那条往 `maxSessions` 里漏一条到 App 退出，而它是授权表。
        _ = reg.open(token: " s-ws\n", scope: scopeX)
        check(reg.scope(for: "s-ws") == scopeX && reg.scope(for: " s-ws ") == scopeX,
              "T-HOST 带空白/换行的令牌按同一个键存取 (两处各归一化一半 ⇒ 登记得进、查不到)")
        reg.close(token: "s-ws ")
        check(reg.scope(for: "s-ws") == nil,
              "T-HOST 带空白的注销真的撤掉了 (撤不掉 ⇒ 承认权活到 App 退出, 直到表满)")
        var full = ComputerSessionRegistry()
        for i in 0..<ComputerSessionRegistry.maxSessions {
            _ = full.open(token: "s-\(i)", scope: scopeX)
        }
        check(full.count == ComputerSessionRegistry.maxSessions
              && !full.open(token: "s-overflow", scope: scopeX)
              && full.scope(for: "s-0") != nil,
              "T-HOST 表满时拒新的、不挤旧的 (挤掉一个还在跑的会话 = 它下一次调用突然全拒)")

        // ⑤ `socketIsListening` 是"连一次", 不是"看文件在不在" —— 2026-11-13 那条
        //    `ECONNREFUSED` 的全部内容: helper 绑过 socket、然后没了(它的 SIGTERM 处理器当时
        //    不 unlink), 而 `start` 只等 `fileExists` ⇒ 把一条**没人听的路径**发下去。
        //    四档现场, 全在进程内造:
        check(!ComputerHost.socketIsListening(sockDir + "/compute-missing.sock"),
              "T-HOST 文件根本不在 ⇒ 没在听")

        let plain = sockDir + "/compute-plain.sock"
        try? "not a socket".write(toFile: plain, atomically: true, encoding: .utf8)
        check(!ComputerHost.socketIsListening(plain),
              "T-HOST 同名的普通文件不算「在听」(只看 `fileExists` 会把垃圾文件判成活 socket)")

        // 绑上又关掉: 文件留在盘上、没人 accept —— 这正是 helper 被 SIGTERM 之后的样子。
        let dead = sockDir + "/compute-dead.sock"
        bindThenDrop(path: dead)
        check(FileManager.default.fileExists(atPath: dead) && !ComputerHost.socketIsListening(dead),
              "T-HOST 死 socket(文件在、人不在)必须判成「没在听」(判成在听 ⇒ 整轮每次读都 ECONNREFUSED)")

        // 真在听: 绑 + listen(这里不 accept, 判据只关心"connect 会不会被内核收进队列")。
        let live = sockDir + "/compute-live.sock"
        let fd = bringUpListener(path: live)
        defer { if fd >= 0 { close(fd) } }
        check(fd >= 0 && ComputerHost.socketIsListening(live),
              "T-HOST 真在听的 socket 判成「在听」(判不出来的话, 下面「清扫」那条红是假红)")

        // ⑤b 就绪确认（2026-12-11 P0）: `start` 起完进程就返回，等就绪这件事挪到后台。
        //    这条判据是那次改动的**契约** —— 同一个函数有两个方向:
        //      ① 真有人听 ⇒ 立刻返回 true（不能傻等满预算，否则后台任务白占一个线程 800ms）
        //      ② 没人听   ⇒ 返回 false，且**有界**（不能无限重试: 那是"后台线程卡死"的新版本，
        //         而且 `confirmReady` 的重试预算靠它算）
        let tLive = Date()
        check(ComputerHost.waitListening(live, budgetMs: 400),
              "T-HOST 就绪确认: 已监听 ⇒ 立刻为真")
        check(Date().timeIntervalSince(tLive) < 0.2,
              "T-HOST 就绪确认不能傻等满预算 (实测 \(Int(Date().timeIntervalSince(tLive) * 1000))ms / 预算 400ms)")

        let tDead = Date()
        check(!ComputerHost.waitListening(dead, budgetMs: 200),
              "T-HOST 就绪确认: 死 socket ⇒ 为假 (判真 ⇒ 扩展拿着一条没人听的路径去读)")
        let waitedDead = Date().timeIntervalSince(tDead)
        check(waitedDead >= 0.15 && waitedDead < 1.5,
              "T-HOST 就绪确认有界 (死路径实测 \(Int(waitedDead * 1000))ms / 预算 200ms —— 无界重试 = 后台线程卡死)")

        // ⑥ 残留清扫: 只扫**没人听**的 `compute-*.sock`。
        //    判据必须四方同时成立 —— 只验"死的那条没了"时, 一个"把目录清空"的实现也能全绿,
        //    而那会**当场踢掉另一个 MangoX 实例**的助手。
        let bystander = sockDir + "/keep-me.txt"
        try? "x".write(toFile: bystander, atomically: true, encoding: .utf8)
        // 名字不匹配的 socket 也不许碰: 别的程序可能在同一目录放自己的 socket。
        let foreign = sockDir + "/other-thing.sock"
        let foreignFd = bringUpListener(path: foreign)
        defer { if foreignFd >= 0 { close(foreignFd) } }

        ComputerHost.sweepDeadSockets(home: short)

        let deadGone = !FileManager.default.fileExists(atPath: dead)
        let liveKept = ComputerHost.socketIsListening(live)
        let trashKept = FileManager.default.fileExists(atPath: bystander)
        let foreignKept = ComputerHost.socketIsListening(foreign)
        check(deadGone && liveKept && trashKept && foreignKept,
              "T-HOST 清扫只删「没人听的 compute-*.sock」 (死:\(deadGone) 活:\(liveKept) 杂:\(trashKept) 别人的:\(foreignKept))")
    }

    // MARK: - 在进程内造 socket 现场 (不起子进程)

    /// 绑一条 unix socket 然后**只关 fd 不 unlink** —— 文件留在盘上, 但没人 accept。
    /// 这就是"helper 绑过又没了"的现场(它的 SIGTERM 处理器不删文件)。
    private static func bindThenDrop(path: String) {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        fillSunPath(&addr, path)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        close(fd)
    }

    /// 绑 + listen, 返回 fd(调用方负责 close)。**故意不 accept**。
    private static func bringUpListener(path: String) -> Int32 {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        fillSunPath(&addr, path)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard rc == 0, listen(fd, 8) == 0 else { close(fd); return -1 }
        return fd
    }

    private static func fillSunPath(_ addr: inout sockaddr_un, _ path: String) {
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = Array(path.utf8)
            // 留一格给结尾的 NUL —— `sun_path` 是 C 串, 写满就没有终止符了。
            buf.copyBytes(from: bytes.prefix(buf.count - 1))
        }
    }
}
