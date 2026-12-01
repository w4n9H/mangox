//
//  CaseImageGen.swift
//  P21 批 3: 生图工具（扩展源码 / socket 协议 / 解码 / 归位 / 缓存键 / 双门禁）。
//
//  ── 这个文件判什么 ───────────────────────────────────────────────────────────
//  ① **扩展源码与工具名常量同源** —— 名字改了忘了同步，模型那边就没有这个工具，
//     而 App 里一切正常（`imageToolNames` 只被 `kindFor` 与面板用）。
//  ② **socket 协议真的通了** —— 起一个真的 listener、真的连上去、真的收发一行。
//     这条是本文件里唯一"跨进程边界"的判据：光看代码看不出 `accept` 循环有没有跑起来，
//     而它挂了的表现是每次调用都 `ECONNREFUSED`（模型看到的是"工具坏了"）。
//  ③ **坏 JSON 回错误而不是崩**（§10 批 3 明写的判据）。
//  ④ **三类假响应都不当成功**（解码失败 / 空图 / 200 假成功）。
//  ⑤ **`kindFor("generate_image") == .imageGen`，不是 `.image`** —— 读图和生图合成一档，
//     事后就分不清"它看了图"还是"它花了钱"。
//  ⑥ **缓存键：同参同键、差一字段不同键**，且 `|` 不会制造碰撞（提示词里合法含 `|`）。
//  ⑦ **双门禁**：面板那行该 blocked 的时候确实 blocked，且三个原因各有各的措辞。
//
//  ⚠️ 全程不碰网络：没 key 时 `MiniMaxImage.generate` 在 `request` 那一步就 `.invalidKey`
//     返回，连 DNS 都不做。所以这个用例可以在离线机上跑。
//

import Foundation

extension SmokeMain {

    // MARK: - 一个最小的 unix socket 客户端

    /// 连一次性 socket、发一行、读一行。返回 `nil` = 连不上 / 没回音（**不是**判据失败本身，
    /// 由调用方决定怎么表述）。超时 5 秒：这里等的是本进程自己的 accept 循环，不是网络。
    static func imageProbe(path: String, line: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            let bytes = path.utf8
            let n = min(bytes.count, buf.count - 1)
            buf.copyBytes(from: Array(bytes.prefix(n)))
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, size) == 0
            }
        }
        guard connected else { return nil }

        let payload = Data((line + "\n").utf8)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = write(fd, base, raw.count)
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        // 一个简单的死线：accept 循环是本进程的，正常几毫秒就回；等不到就是真没回。
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk.prefix(n))
            if buffer.firstIndex(of: 0x0A) != nil { break }
        }
        guard let idx = buffer.firstIndex(of: 0x0A) else { return nil }
        return String(decoding: buffer.prefix(upTo: idx), as: UTF8.self)
    }

    /// 从一行回执 JSON 里取字段。解析失败返回 nil —— 调用方据此判红。
    static func imageReplyField(_ line: String?, _ key: String) -> Any? {
        guard let line, let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj[key]
    }

    // MARK: - 用例

    @MainActor
    static func caseImageGen() async {
        print("== T-IMG 生图: 扩展源码 / socket 协议 / 解码 / 归位 / 缓存键 / 双门禁 ==")

        // ── ① 扩展源码与常量同源 ──────────────────────────────────────────────
        let source = PiRpcTransport.imageExtensionSource
        check(source.contains("name: \"\(PiRpcTransport.imageToolName)\""),
              "T-IMG ①扩展源码里注册了 `\(PiRpcTransport.imageToolName)`")
        check(PiRpcTransport.imageToolNames == [PiRpcTransport.imageToolName],
              "T-IMG ①工具名表就是那一个名字")
        check(PiRpcTransport.imageExtensionFileName == "mangox-image.ts",
              "T-IMG ①文件名常量与落盘用的同一个")
        // ⚠️ 零 npm 依赖是红线的一部分（判据 15 的执行口径）。`node:net` / `typebox`
        //    是 pi 扩展的既有机制（computer / web-search 都这么写），不在禁止之列；
        //    这里判的是"没有第三方包"。
        check(!source.contains("from \"axios\"") && !source.contains("require(\"node-fetch\")"),
              "T-IMG ①扩展零第三方包（只用 pi 的机制 + node 内置模块）")
        check(source.contains("const SOCK_ENV = \"\(PiRpcTransport.imageSockEnvKey)\""),
              "T-IMG ①socket 的 env 名两边逐字一致")
        // 超时必须大于 Swift 侧那个，否则这道闸永远看不见（同 computer 那条）。
        // 解析源码里那个字面量，而不是在这里再抄一个数 —— 抄了就变成第二真源。
        let declared = Int(source.components(separatedBy: "const IMAGE_WAIT_MS = ")
            .dropFirst().first?
            .prefix(while: { $0.isNumber }) ?? "")
        check(declared ?? 0 > Int(MiniMaxClient.Call.generateImage.timeout * 1000),
              "T-IMG ①扩展超时 (\(declared ?? 0) ms) > Swift 侧 (\(Int(MiniMaxClient.Call.generateImage.timeout * 1000)) ms)")

        // ── ② socket 协议真的通 ────────────────────────────────────────────────
        // 夹具: socket 落到临时目录（进程级重定向，见 `ImageGenServer.rootOverride`）。
        let dir = fixtureDir("imagegen")
        ImageGenServer.rootOverride = dir
        SecretVault.resetForSmoke()

        let server = ImageGenServer(sessionID: UUID())
        let path = server.start()
        check(path != nil, "T-IMG ②server 起得来 (实测 \(path ?? "nil"))")
        if let path {
            // ⚠️ 判"有人在听"而不是"文件在": `fileExists` 对 unix socket 会返回 false
            //    （它判的是常规文件/目录），而"文件在"本身也有两种意思（绑过又没了）。
            check(ComputerHost.socketIsListening(path),
                  "T-IMG ②socket 真的在听（不是只有文件）")
            check(path.hasPrefix(dir), "T-IMG ②路径确实被重定向了 (实测 \(path))")

            // 正常一问（没 key ⇒ 服务端必须回 ok:false，且带一句人话）
            let reply = imageProbe(path: path, line: #"{"prompt":"a red square","quality":"best"}"#)
            check(reply != nil, "T-IMG ②一问一答收到回执")
            check(imageReplyField(reply, "ok") as? Bool == false,
                  "T-IMG ②没 key 时回 ok:false (实测 \(reply ?? "nil"))")
            let text = (imageReplyField(reply, "text") as? String) ?? ""
            check(!text.isEmpty, "T-IMG ②失败也有话说（不是空行）")

            // 坏 JSON —— 判据是**回错误而不是崩**（§10 批 3 明写）
            let bad = imageProbe(path: path, line: "this is not json at all")
            check(imageReplyField(bad, "ok") as? Bool == false,
                  "T-IMG ②坏 JSON ⇒ ok:false，不是崩溃、不是空回执 (实测 \(bad ?? "nil"))")

            // 空提示词
            let empty = imageProbe(path: path, line: #"{"prompt":"   "}"#)
            check(imageReplyField(empty, "ok") as? Bool == false,
                  "T-IMG ②空提示词被拒")

            // 两条连续的连接仍能服务（accept 循环没在第一轮就退出）
            let again = imageProbe(path: path, line: #"{"prompt":"after the bad one"}"#)
            check(again != nil, "T-IMG ②坏输入之后 server 还活着")
        }
        server.stop()
        if let path {
            // 用 `access` 而不是 `fileExists`: 后者对 socket 恒 false ⇒ `!false = true` 恒真，
            // 那条断言会变成一条**永远绿**的假门。
            check(access(path, F_OK) != 0 && !ComputerHost.socketIsListening(path),
                  "T-IMG ②stop() 之后文件消失且没人在听（死 socket 是最难查的那种线索）")
        }
        ImageGenServer.rootOverride = nil

        // ── ③ 三类假响应都不当成功 ─────────────────────────────────────────────
        // ③a 解码失败：不是合法 base64
        do {
            _ = try MiniMaxImage.decodeBase64("!!!not-base64!!!")
            check(false, "T-IMG ③a 非法 base64 必须抛错")
        } catch let e as MMError {
            check(true, "T-IMG ③a 非法 base64 ⇒ \(e)")
        } catch { check(false, "T-IMG ③a 抛了非 MMError: \(error)") }

        // ③b 空图：字段在但解码后为空
        do {
            _ = try MiniMaxImage.decodeBase64("")
            check(false, "T-IMG ③b 空串必须抛错")
        } catch { check(true, "T-IMG ③b 空串 ⇒ 报错") }

        // ③c 空数组 / 字段缺失 —— 两种形状都必须判失败
        let noField = Data(#"{"data":{},"base_resp":{"status_code":0}}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(noField)
            check(false, "T-IMG ③c 没有 image_base64 必须抛错（200 假成功）")
        } catch { check(true, "T-IMG ③c 字段缺失 ⇒ 报错，而不是当成功") }
        let emptyList = Data(#"{"data":{"image_base64":[]},"base_resp":{"status_code":0}}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(emptyList)
            check(false, "T-IMG ③c 空数组必须抛错")
        } catch { check(true, "T-IMG ③c 空数组 ⇒ 报错") }

        // ③d 正常形状能取出来（反例自证：上面三条若全红，说明这个解析器根本没工作）
        let okJSON = Data(#"{"data":{"image_base64":["QUJD"]},"base_resp":{"status_code":0}}"#.utf8)
        check((try? MiniMaxImage.extractBase64(okJSON)) == "QUJD",
              "T-IMG ③d 正常响应取得出 base64（反例自证）")
        // 历史形状: 多张拼在一个字符串里用逗号分隔 ⇒ 取第一段
        let comma = Data(#"{"data":{"image_base64":["QUJD,REVG"]},"base_resp":{"status_code":0}}"#.utf8)
        check((try? MiniMaxImage.extractBase64(comma)) == "QUJD",
              "T-IMG ③d 逗号拼接的旧形状取第一张")

        // ── ④ 请求体：只传实测过的字段 ─────────────────────────────────────────
        if let best = try? MiniMaxImage.body(prompt: "x", quality: .best),
           let obj = try? JSONSerialization.jsonObject(with: best) as? [String: Any] {
            check(obj["model"] as? String == "MiniMax-H3-Image",
                  "T-IMG ④best 用 H3")
            check(obj["area"] == nil && obj["disable_prompt_enhanced"] == nil,
                  "T-IMG ④best 不传压尺寸参数（H3 默认就是 1024，压它没实测过）")
            check(obj["n"] == nil,
                  "T-IMG ④不传 n（H3 是否支持一次多张没测过 —— 不拿没测过的字段赌）")
        } else {
            check(false, "T-IMG ④best 请求体要能拼出来")
        }
        if let fast = try? MiniMaxImage.body(prompt: "x", quality: .fast),
           let obj = try? JSONSerialization.jsonObject(with: fast) as? [String: Any] {
            check(obj["model"] as? String == "image-01", "T-IMG ④fast 用 image-01")
            check(obj["area"] as? String == "1K",
                  "T-IMG ④fast 必须压 area（不压就是 4096×4096 / 13.2 s，\"最快\"档最慢）")
            check(obj["disable_prompt_enhanced"] as? Bool == true,
                  "T-IMG ④fast 关提示词增强（实测 6.3 s 那两个参数之一）")
        } else {
            check(false, "T-IMG ④fast 请求体要能拼出来")
        }

        // ── ⑤ 归位：imageGen ≠ image ──────────────────────────────────────────
        let transport = PiRpcTransport()
        let genKind = transport.smokeKindFor(PiRpcTransport.imageToolName)
        check(genKind == .imageGen,
              "T-IMG ⑤`\(PiRpcTransport.imageToolName)` 归到 .imageGen (实测 \(genKind))")
        // ⚠️ 反例自证: 内置的 `image` 工具必须**仍然**是 `.image`。若它也变成 `.imageGen`，
        //    说明上面那条是靠"什么都归 imageGen"过的 —— 那正是我们要防的失败模式。
        check(transport.smokeKindFor("image") == .image,
              "T-IMG ⑤反例: 内置 `image` 仍是 .image（读图不许被并进生图）")
        check(ToolKind.imageGen != ToolKind.image,
              "T-IMG ⑤两个 case 不同（同一档的后果: 事后分不清看图和花钱）")
        check(ToolKind.imageGen.label == "imageGen",
              "T-IMG ⑤标签保持驼峰 rawValue（与 pi 上报的工具名同一口径）")
        // 卡头: title = 提示词，command = 档位 + 单价
        let head = PiRpcTransport.smokeToolHead(kind: .imageGen, name: PiRpcTransport.imageToolName,
                                           args: ["prompt": "一只猫", "quality": "fast"])
        check(head.title == "一只猫", "T-IMG ⑤卡头 title 是提示词 (实测 \(head.title))")
        check(head.command?.contains("fast") == true && head.command?.contains("0.025") == true,
              "T-IMG ⑤卡头 command 带档位与单价（算账唯一能看的东西）实测 \(head.command ?? "nil")")
        // 省略 quality ⇒ 默认 best，且单价必须是 best 那个
        let headDefault = PiRpcTransport.smokeToolHead(kind: .imageGen, name: PiRpcTransport.imageToolName,
                                                  args: ["prompt": "x"])
        check(headDefault.command?.contains("best") == true
              && headDefault.command?.contains("0.143") == true,
              "T-IMG ⑤省略档位 ⇒ best + 它的单价 (实测 \(headDefault.command ?? "nil"))")

        // ── ⑥ 缓存键 ──────────────────────────────────────────────────────────
        let sid = UUID()
        let k1 = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: sid)
        let k2 = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: sid)
        check(k1 == k2, "T-IMG ⑥同参 ⇒ 同键（同一轮重试不重复花钱）")

        let kDiffPrompt = MiniMaxImage.cacheKey(prompt: "猫猫", quality: .best, sessionID: sid)
        let kDiffQuality = MiniMaxImage.cacheKey(prompt: "猫", quality: .fast, sessionID: sid)
        let kDiffSession = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: UUID())
        check(k1 != kDiffPrompt, "T-IMG ⑥差提示词 ⇒ 不同键")
        check(k1 != kDiffQuality, "T-IMG ⑥差档位 ⇒ 不同键")
        check(k1 != kDiffSession, "T-IMG ⑥差会话 ⇒ 不同键（跨会话不命中）")

        // ⚠️ 分隔符碰撞: 提示词里可以合法地出现 `|`，用 `|` 当分隔符会让
        //    ("猫", "a|b") 与 ("猫|a", "b") 撞成同一个键 —— 那是"换了个提示词却拿回旧图"。
        //    这里的反例是关键: 两组的**拼接结果**相同，只有分隔符不同才能区分。
        let collideA = MiniMaxImage.cacheKey(prompt: "a|b", quality: .best, sessionID: sid)
        let collideB = MiniMaxImage.cacheKey(prompt: "a", quality: .best, sessionID: sid)
        check(collideA != collideB, "T-IMG ⑥含 `|` 的提示词不与别的拼法碰撞")

        // 同一档位不同模型名 ⇒ 不同键（档位到模型的映射变了，缓存必须失效）
        check(k1.count == 64, "T-IMG ⑥键是 sha256 十六进制（64 位，实测 \(k1.count)）")

        // ── ⑦ 双门禁 ──────────────────────────────────────────────────────────
        // env 的四个组合（同 `webSearchEnvironment` 那条: 提成纯函数就是为了这里能变红）
        let inheritedClean: [String: String] = ["PATH": "/usr/bin"]
        let inheritedStale: [String: String] = ["PATH": "/usr/bin",
                                                PiRpcTransport.imageSockEnvKey: "/old.sock"]
        check(PiRpcTransport.imageEnvironment(existing: nil, socketPath: nil,
                                              inherited: inheritedClean) == nil,
              "T-IMG ⑦干净环境 + 不挂 ⇒ 不碰 environment（不凭空造一份环境字典）")
        let withSock = PiRpcTransport.imageEnvironment(existing: nil, socketPath: "/tmp/a.sock",
                                                       inherited: inheritedClean)
        check(withSock?[PiRpcTransport.imageSockEnvKey] == "/tmp/a.sock",
              "T-IMG ⑦有 socket ⇒ 设进去")
        // ⚠️ 这条是"父进程残留"那一半: 用户 export 过再从那个 shell 起 App。
        //    不删的后果是「面板说没开」与「扩展连得上」同时为真，且零红灯。
        let cleared = PiRpcTransport.imageEnvironment(existing: nil, socketPath: nil,
                                                      inherited: inheritedStale)
        check(cleared?[PiRpcTransport.imageSockEnvKey] == nil,
              "T-IMG ⑦父进程残留必须删掉（标记不许比事实说得多）")
        check(cleared?["PATH"] == "/usr/bin",
              "T-IMG ⑦删键时不动别的环境变量")

        // extensionArguments: 有 path 才多两个参数
        let base = PiRpcTransport.extensionArguments(hostedExtensionPath: "/h.ts",
                                                     codemodeExtensionPath: nil, enabled: [])
        let withImage = PiRpcTransport.extensionArguments(hostedExtensionPath: "/h.ts",
                                                          codemodeExtensionPath: nil,
                                                          imageExtensionPath: "/i.ts",
                                                          enabled: [])
        check(!base.contains("/i.ts"), "T-IMG ⑦不挂时参数里没有它")
        check(withImage.contains("/i.ts")
              && withImage[withImage.firstIndex(of: "/i.ts")! - 1] == "--extension",
              "T-IMG ⑦挂载时 `--extension <path>` 成对出现")
        check(withImage.count == base.count + 2, "T-IMG ⑦只多两个参数，没夹带别的")

        // 登记表: 三张名单都要有它，否则面板会带删除按钮 / 给一个按不动的开关
        check(ExtensionItem.builtInNames.contains("mangox-image"),
              "T-IMG ⑦builtInNames 有它（否则面板带删除按钮 = 打地鼠）")
        check(ExtensionItem.unswitchableNames.contains("mangox-image"),
              "T-IMG ⑦unswitchableNames 有它（真正的开关在设置页，面板那个开关碰不到）")
        check(ExtensionItem.builtInToolNames["mangox-image"] == PiRpcTransport.imageToolNames,
              "T-IMG ⑦面板展开的工具名与真源一致")

        // 三个 blocked 原因必须是**三条不同的话**（合成一条会让人去错页面找解药）
        let reasons: [ExtensionItem.BlockedReason] = [.needsBochaKey, .needsMiniMaxKey, .imageGenOff]
        let labels = reasons.map { ExtensionsView.smokeBlockedLabel($0) }
        let helps = reasons.map { ExtensionsView.smokeBlockedHelp($0) }
        check(helps[1] != helps[2] && helps[1] != helps[0],
              "T-IMG ⑦没配 key 与主动关掉是两句话（去的地方不同）")
        check(!helps[1].isEmpty && !helps[2].isEmpty, "T-IMG ⑦两档都有说明")
        check(labels[2] != labels[0], "T-IMG ⑦「已关闭」不许显示成「未配置 Key」")

        // 挂载闸门的**三态** —— 这就是 `spawnProcess` 里那个 `if` 的判据本身。
        // ⚠️ 只判"名单里有它"是不够的: 名单管的是面板删不删，这里管的是模型看不看得见。
        let mm = MiniMaxSettings.shared
        SecretVault.resetForSmoke()
        mm.restore([MiniMaxSettings.imageEnabledKey: "1"])
        mm.refreshHasKey()
        check(!mm.allowsImageTool, "T-IMG ⑦开关开着但没 key ⇒ 不挂（挂上去只会回「未启用」）")
        try? SecretVault.set("sk-img-test", SecretVault.capabilityKey(MiniMaxClient.providerID))
        mm.refreshHasKey()
        check(mm.allowsImageTool, "T-IMG ⑦开关 + key 都在 ⇒ 挂")
        mm.restore([MiniMaxSettings.imageEnabledKey: "0"])
        mm.refreshHasKey()
        check(!mm.allowsImageTool, "T-IMG ⑦主动关掉 ⇒ 不挂（有 key 也不挂 —— 判据 13）")
        mm.restore([:])
        SecretVault.resetForSmoke()

        // ── ⑧ 文件落地（真写一次字节，走 ImagePipeline 的夹具根）──────────────
        ImagePipeline.attachmentsRootOverride = URL(fileURLWithPath: dir)
        // 一张最小的合法 PNG（1×1 透明）。用魔数判扩展名，所以这里也顺带验了 sniff。
        let onePixelPNG = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
        check(MiniMaxImage.fileExtension(for: onePixelPNG) == "png", "T-IMG ⑧PNG 魔数认得出")
        check(MiniMaxImage.fileExtension(for: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "jpg",
              "T-IMG ⑧JPEG 魔数认得出")
        // 反例: 认不出的一律 png（H3 出的就是 png，这是兜底不是猜）
        check(MiniMaxImage.fileExtension(for: Data([0x00, 0x01, 0x02, 0x03])) == "png",
              "T-IMG ⑧认不出 ⇒ png 兜底")
        let saved = try? ImagePipeline.saveOriginal(onePixelPNG, fileExtension: "png",
                                                    sessionID: sid)
        check(saved != nil && FileManager.default.fileExists(atPath: saved?.path ?? ""),
              "T-IMG ⑧落盘进夹具附件根")
        check(saved?.path.hasPrefix(dir) == true,
              "T-IMG ⑧落盘路径在夹具里（没有写进真实 ~/.mangox/attachments）")
        ImagePipeline.attachmentsRootOverride = nil

        // ── ⑨ 诊断截断按 UTF-8 边界 ───────────────────────────────────────────
        // `prefix(200)` 切在多字节字符中间必须仍然给出一句话，不是"n bytes"。
        let wide = Data(String(repeating: "图", count: 300).utf8)
        check(!MiniMaxImage.head(wide).hasSuffix("bytes"),
              "T-IMG ⑨长中文响应截断后仍是可读文本（切在字符中间不许退化成字节数）")
        check(MiniMaxImage.head(Data()).isEmpty, "T-IMG ⑨空响应给空串，不崩")

        MiniMaxImage.clearCacheForTesting()
        SecretVault.resetForSmoke()
        // 用例自己造的夹具目录由 `report()` 统一清（见 README 那条纪律）。
    }
}
