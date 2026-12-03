//
//  CaseDeepSeekWebExt —— DeepSeek 联网扩展: 源码形态 / 两个端点 / 两把 key 互不干扰
//
//  与 `CaseWebSearchExt` 分开成一段（而不是并进那一份）的理由:
//    · 那是博查的判据, 这条链路上多一个引擎不该让博查那一段的编号整体后移;
//    · 本段真正新增的判据是「**两把 key 各自独立**」—— 放在博查那一段里读起来像是
//      "博查的附加校验", 而它其实是这次设计的主轴（boss: 不复用, 各配各的）。
//

import Foundation

extension SmokeMain {
    @MainActor
    static func caseDeepSeekWebExt() async {
        let dsSrc = PiRpcTransport.deepSeekWebExtensionSource

        // ① 工具名表与源码**同源**（同 `webSearchToolNames` 那条守: 改源码忘改表 ⇒ 红）。
        //    两个名字都要 —— 少一个就说明表或源码只改了一边。
        check(PiRpcTransport.deepSeekWebToolNames.count == 2
              && PiRpcTransport.deepSeekWebToolNames.allSatisfy { dsSrc.contains("name: \"\($0)\"") },
              "T-DSWEB ① 同源: `deepSeekWebToolNames` 每个名字都能在源码里找到 `name: \"…\"`"
              + "（实测 \(PiRpcTransport.deepSeekWebToolNames))")

        // ② env 名是**契约 token**: 必须逐字出现在扩展源码里。两边分头改 ⇒ 扩展永远读不到 key,
        //    而它只会回一句 "not enabled"（看着像"没配置", 其实是常量漂了）—— **零红灯**。
        check(dsSrc.contains("const KEY_ENV = \"\(PiRpcTransport.deepSeekWebKeyEnvKey)\""),
              "T-DSWEB ② 契约: 源码 `const KEY_ENV` 与 `deepSeekWebKeyEnvKey` 逐字一致"
              + "（实测 \(PiRpcTransport.deepSeekWebKeyEnvKey))")

        // ②b 分工说明**反向**那一条（同 CaseWebSearchExt ①b，两边各一条: 只写一边等于没写 ——
        //    模型是先看工具清单再选, 哪一边缺都是同一个后果）。切 description 而不是整份源码,
        //    理由见 `descriptionBlock`。
        let dsDesc = descriptionBlock(dsSrc, tool: PiRpcTransport.deepSeekSearchToolName)
        check(!dsDesc.isEmpty && dsDesc.contains(PiRpcTransport.bochaSearchToolName),
              "T-DSWEB ②b 分工: deepseek 的说明里点名 bocha_web_search"
              + "（实测 description \(dsDesc.count) 字符, 含另一家 = "
              + "\(dsDesc.contains(PiRpcTransport.bochaSearchToolName)))")

        // ③ **零依赖** —— 与博查扩展同一条路线判据（别把 82MB 的传递依赖拖回来）。
        let dsImports = dsSrc.split(separator: "\n").map(String.init)
            .filter { $0.hasPrefix("import ") }
        check(dsImports.count == 5 && dsImports.allSatisfy {
                  $0.contains("@earendil-works/pi-coding-agent")
                  || $0.contains("\"typebox\"") || $0.contains("\"node:")
              },
              "T-DSWEB ③ 零依赖: import 只有 type-only 的 pi 包 / typebox / node 内建"
              + "（实测 \(dsImports.count) 行: \(dsImports))")

        // ④ 两个端点**各自一条** —— 路径写错不会有任何编译错, 表现只是每次调用 404,
        //    而且 fetch 与 search 的路径前缀相同、只差最后一段, 抄错时最容易互相串。
        check(dsSrc.contains("const SEARCH_ENDPOINT = \"https://api.deepseek.com/v1/tools/search\""),
              "T-DSWEB ④a 端点: search 走 api.deepseek.com/v1/tools/search")
        check(dsSrc.contains("const FETCH_ENDPOINT = \"https://api.deepseek.com/v1/tools/fetch\""),
              "T-DSWEB ④b 端点: fetch 走 api.deepseek.com/v1/tools/fetch")

        // ⑤ 原始字符串的缩进剥干净了（同 dream / 博查那条: 定界符与内容行缩进不一致 ⇒
        //    写出去的扩展里 import 不再顶格 —— 照样"看着没事"）。
        let dsFirst = dsSrc.split(separator: "\n", omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        check(dsFirst.hasPrefix("// Auto-deployed by MangoX (2026-12-03)."),
              "T-DSWEB ⑤ 常量: 多行字符串首行无前导空白（实测 [\(dsFirst.prefix(34))…])")

        // ⑥ `deepSeekWebEnvironment` 四组合 —— **纯函数**, 与博查那四格逐条同构。
        //    ⚠️ 必须**分别**对两边断言: 合成一个实现之后, "博查那条守卫改对了、
        //    DeepSeek 这条漏了"只会红一半, 而漏掉的那一半正好是父进程残留那条。
        let dsEnvKey = PiRpcTransport.deepSeekWebKeyEnvKey
        check(PiRpcTransport.deepSeekWebEnvironment(existing: nil, key: nil, inherited: [:]) == nil,
              "T-DSWEB ⑥a env: 谁也不提这个变量 ⇒ **不碰**环境字典")
        let dsEnvSet = PiRpcTransport.deepSeekWebEnvironment(existing: nil, key: "d1",
                                                            inherited: ["A": "1"]) ?? [:]
        check(dsEnvSet[dsEnvKey] == "d1" && dsEnvSet["A"] == "1",
              "T-DSWEB ⑥b env: 有 key ⇒ 设进去, 且以父环境为底（实测 \(dsEnvSet))")
        let dsEnvKeep = PiRpcTransport.deepSeekWebEnvironment(existing: ["B": "2"], key: "d2",
                                                             inherited: ["A": "1"]) ?? [:]
        check(dsEnvKeep["B"] == "2" && dsEnvKeep["A"] == nil && dsEnvKeep[dsEnvKey] == "d2",
              "T-DSWEB ⑥c env: 已有环境字典**优先**于父环境")
        // 反例（本段的核心之一）: 父进程残留同名变量 + App 没配 key ⇒ **必须删掉它**。
        // 不删的话「面板说未配置」与「扩展拿到了 key」同时为真, 而且**零红灯**。
        let dsEnvLeak = PiRpcTransport.deepSeekWebEnvironment(
            existing: nil, key: nil, inherited: [dsEnvKey: "leak"])
        check(dsEnvLeak.map { $0[dsEnvKey] == nil } == true,
              "T-DSWEB ⑥d env 反例: 父残留 + 没配 key ⇒ 键被**删掉**"
              + "（实测 \(String(describing: dsEnvLeak)))")

        // ⑦ 面板闸门 + 落地 + 下发: 全走**夹具目录**, 一个字节都不碰 ~/.mangox。
        let dsDir = fixtureDir("dsw-2026-12-03")
        let dsBlockedMock = MockTransport()
        let dsA = ChatStore(transport: dsBlockedMock, dbPath: dsDir + "/a.db",
                            managedExtensionsDir: dsDir + "/ext-a",
                            modelKeyStore: InMemoryModelKeyStore())
        dsA.scanExtensions()
        let dsBlockedRow = dsA.extensions.first { $0.name == "mangox-deepseek-web" }
        check(dsBlockedRow != nil,
              "T-DSWEB ⑦a 面板: **没配 key 也有这一行**（扩展无条件落地）"
              + " —— 少了它, \"去设置里填 Key\"那条线索在界面上不存在")
        check(dsBlockedRow.flatMap { $0.blockedReason } == .needsDeepSeekWebKey,
              "T-DSWEB ⑦b 闸门: 没 key ⇒ blockedReason 要说得出原因, 且**指向 DeepSeek 那把**"
              + "（报成 needsBochaKey 会让人去补错的那一把）")
        check(dsBlockedRow?.enabled == false,
              "T-DSWEB ⑦c 闸门: 没 key ⇒ enabled 被**压成 false**")
        check(!(dsBlockedMock.lastDesiredExtensions ?? [])
                .contains(where: { $0.hasSuffix("mangox-deepseek-web.ts") }),
              "T-DSWEB ⑦d 闸门: 没 key ⇒ **不进** spawn 的 -e 列表"
              + "（实测 \(String(describing: dsBlockedMock.lastDesiredExtensions)))")

        // ⑧ 归属: 自带 ⇒ 不可删除（删了下次重扫又写回来 = 打地鼠）。
        check(ExtensionItem.builtInNames.contains("mangox-deepseek-web"),
              "T-DSWEB ⑧ 归属: deepseek-web 算**自带** ⇒ 不可删除")

        // ⑨ 只配 DeepSeek 一把: 它自己挂上, 博查那一行**不受影响地继续缺 key**。
        //    这一格是"两把独立"的正面判据 —— 也是这次不复用模型 key 的直接后果。
        let dsLiveMock = MockTransport()
        let dsB = ChatStore(transport: dsLiveMock, dbPath: dsDir + "/b.db",
                            managedExtensionsDir: dsDir + "/ext-b",
                            modelKeyStore: InMemoryModelKeyStore())
        check(dsB.deepSeekWebKey == nil, "T-DSWEB ⑨a 初始: 没配 key ⇒ deepSeekWebKey 为 nil")
        dsB.setDeepSeekWebKey("sk-ds-1")
        let dsLiveRow = dsB.extensions.first { $0.name == "mangox-deepseek-web" }
        check(dsLiveRow.flatMap { $0.blockedReason } == nil,
              "T-DSWEB ⑨b 配按键: 配好 key ⇒ 挂不上胶囊消失")
        check(dsLiveRow?.enabled == true, "T-DSWEB ⑨c 配按键: 配好 key ⇒ 开关变成\"开着\"")
        check(dsLiveRow.map { FileManager.default.fileExists(atPath: $0.path) } == true,
              "T-DSWEB ⑨d 落地: `.ts` 真在磁盘上（路径 = 夹具, 不碰 ~/.mangox）"
              + "（实测 \(String(describing: dsLiveRow?.path)))")
        check((dsLiveMock.lastDesiredExtensions ?? [])
                .contains(where: { $0.hasSuffix("mangox-deepseek-web.ts") }),
              "T-DSWEB ⑨e 下发: 配好 key ⇒ **进** -e 列表"
              + "（实测 \(String(describing: dsLiveMock.lastDesiredExtensions)))")
        check(dsLiveMock.lastDeepSeekWebKey == "sk-ds-1",
              "T-DSWEB ⑨f 下发: key 作为**配置投影**推到了 transport"
              + "（实测 \(String(describing: dsLiveMock.lastDeepSeekWebKey)))")
        // ⭐ 两把 key **互不干扰**: 只配了 DeepSeek 时, 博查那一行必须仍然"缺 key"。
        //    反过来也一样（那段在 ⑩）。合成一个字段/一个计数器的实现会同时红这两格。
        let bochaStillBlocked = dsB.extensions.first { $0.name == "mangox-web-search" }
        check(bochaStillBlocked.flatMap { $0.blockedReason } == .needsBochaKey
              && dsLiveMock.lastWebSearchKey == nil,
              "T-DSWEB ⑨g 隔离: 只配 DeepSeek 时博查仍缺 key"
              + "（两把 key 合成一个字段就会在这里红）")

        // ⑩ 清 key: 必须**把 nil 推下去**（留旧值 ⇒ 面板说没配、子进程却还带着旧 key）;
        //    文件**留着** ⇒ 那一行回到"挂不上 + 说得出原因"。
        dsB.setDeepSeekWebKey("   ")          // 空白串 = 清除
        check(dsB.deepSeekWebKey == nil,
              "T-DSWEB ⑩a 清除: 空白串按清除处理（trim 后为空 ⇒ 删 Keychain 条目）")
        check(dsLiveMock.lastDeepSeekWebKey == nil && dsLiveMock.deepSeekWebKeyUpdates >= 2,
              "T-DSWEB ⑩b 清除: 下发的是 **nil**, 不是停在旧值上"
              + "（实测 last=\(String(describing: dsLiveMock.lastDeepSeekWebKey))"
              + " n=\(dsLiveMock.deepSeekWebKeyUpdates))")
        check(dsLiveMock.webSearchKeyUpdates > 0 && dsLiveMock.lastWebSearchKey == nil,
              "T-DSWEB ⑩c 隔离: 清 DeepSeek 时博查的投影**照常下发**, 没被顺手清掉")
        let dsClearedRow = dsB.extensions.first { $0.name == "mangox-deepseek-web" }
        check(dsClearedRow != nil, "T-DSWEB ⑩d 清除: 文件留着 ⇒ 那一行还在")
        check(dsClearedRow.flatMap { $0.blockedReason } == .needsDeepSeekWebKey
              && dsClearedRow?.enabled == false,
              "T-DSWEB ⑩e 清除: 回到\"挂不上 + 说得出原因\"（enabled 又被压回 false）")

        // ⑪ 自检: 上面 ⑨d 用的是夹具路径 —— 如果哪天 ensure 的默认目录又被写死成
        //    `~/.mangox`, 这一格会在真机上悄悄通过而在冒烟里红。反过来也成立:
        //    这里断言的是"**没**落到真实目录上", 那是上面所有夹具判据的前提。
        check(!(dsLiveRow?.path.hasPrefix(NSHomeDirectory() + "/.mangox") ?? true),
              "T-DSWEB ⑪ 夹具: 扩展落在夹具目录, 不是 ~/.mangox"
              + "（实测 \(String(describing: dsLiveRow?.path)))")

        // ⑫ **真解析一遍** —— 这份扩展是本项目最大的内嵌 TS（16KB+）, 而 swiftc 完全看不见它:
        //    字符串里的语法错一路绿灯走到发版, 表现是 pi 报 `Failed to load extension` 后
        //    **引擎根本起不来**（0.2.11 就是这么发出去的）。用 computer 那把尺（真 TS 解析器,
        //    不是对 ESM 恒退 0 的 `node --check`）, 同一把尺排除了"两套解析器各自为政"。
        //
        // ⚠️ node 不在 ⇒ `checkNodeSyntaxGate` 记 SKIP（2026-12-03 boss: 「CI 上不一定有 node」）。
        let dsSyntaxPath = dsDir + "/" + PiRpcTransport.deepSeekWebExtensionFileName
        try? dsSrc.write(toFile: dsSyntaxPath, atomically: true, encoding: .utf8)
        checkNodeSyntaxGate("T-DSWEB ⑫ 源码能被 node 的 TS 解析器真解析",
                            runNodeSyntaxCheck(dsSyntaxPath))
    }
}
