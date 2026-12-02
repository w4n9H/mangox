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
        // ⚠️ 2026-12-01: 档位**不再进工具协议**。这一段是本轮事故的守门 ——
        //    原来 schema 里有 `quality`、execute 里转发 `params.quality`，而模型几乎总会传
        //    （description 在教它草稿时省钱）⇒ 设置页选的「最好」被静默覆盖，账上差 5.7 倍，
        //    而**每一方都对**：卡头写 fast、实际也走 fast、只有用户的选择没生效。
        //    => 判据是"扩展里一个字都不许提档位"，以及"提示词照发"（反例：别把 payload 删了）。
        check(!source.contains("params.quality") && !source.contains("payload.quality"),
              "T-IMG ①扩展不转发档位（档位归设置，不归模型）")
        check(!source.contains("quality: Type.Optional"),
              "T-IMG ①工具 schema 里没有档位参数（模型看不见它，就没法覆盖设置）")
        check(source.contains("prompt: params.prompt"),
              "T-IMG ①反例: 提示词照旧转发（不是把整个 payload 砍了）")
        check(source.contains("const SOCK_ENV = \"\(PiRpcTransport.imageSockEnvKey)\""),
              "T-IMG ①socket 的 env 名两边逐字一致")
        // ⚠️ 2026-12-02 事故：额度用完时扩展回的是 `ok(...)`（**成功形状**，没有 `isError`）
        //    ⇒ pi 判成功 ⇒ 传输层走 `finalized` ⇒ 界面只剩一个灰色的 `24.5s`。
        //    一轮要 5 张、成了 3 张，欠的那两张与"画完了"在界面上一模一样，原因一个字没有。
        //    ⇒ 判据是**失败分支必须是失败形状**。文本断言只能管这一半（扩展不参与 Swift
        //    编译），"它真能改变流向"那一半在 ⑫ 用一行 `isError:true` 的事件真断言。
        check(source.contains("function fail(") && source.contains("return fail(")
                && source.contains("isError: true"),
              "T-IMG ①失败分支是**失败形状**（fail() + isError）—— 回 ok() 就等于把失败说成成功")
        // 反例：那层英文前缀是**为了补"这是失败"才有的**，`isError` 接手后它就只剩坏处
        // —— 把中文结论推到截断点之后（实测徽标一行只放得下十几字）。
        check(!source.contains("Could not draw that"),
              "T-IMG ①不再用英文前缀冒充失败（含义已由 isError 承担）")
        // 超时必须大于 Swift 侧那个，否则这道闸永远看不见（同 computer 那条）。
        // 解析源码里那个字面量，而不是在这里再抄一个数 —— 抄了就变成第二真源。
        let declared = Int(source.components(separatedBy: "const IMAGE_WAIT_MS = ")
            .dropFirst().first?
            .prefix(while: { $0.isNumber }) ?? "")
        check(declared ?? 0 > Int(MiniMaxClient.Call.generateImage(.best).timeout * 1000),
              "T-IMG ①扩展超时 (\(declared ?? 0) ms) > Swift 侧 (\(Int(MiniMaxClient.Call.generateImage(.best).timeout * 1000)) ms)")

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

        // ③c 空数组 / 字段缺失 —— 两个接口两种形状都必须判失败
        //
        // ⚠️ 这里必须**两条路都喂**（批 6）：两套接口的响应形状完全不同（字典 vs 对象数组），
        //    只测一条时另一条的解码器写错了也全绿 —— 而线上表现是"画好了但打不开"。
        let noField = Data(#"{"data":{},"base_resp":{"status_code":0}}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(noField, quality: .fast)
            check(false, "T-IMG ③c 没有 image_base64 必须抛错（200 假成功）")
        } catch { check(true, "T-IMG ③c 字段缺失 ⇒ 报错，而不是当成功") }
        let emptyList = Data(#"{"data":{"image_base64":[]},"base_resp":{"status_code":0}}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(emptyList, quality: .fast)
            check(false, "T-IMG ③c 空数组必须抛错")
        } catch { check(true, "T-IMG ③c 空数组 ⇒ 报错") }

        // ③d 正常形状能取出来（反例自证：上面三条若全红，说明这个解析器根本没工作）
        let okJSON = Data(#"{"data":{"image_base64":["QUJD"]},"base_resp":{"status_code":0}}"#.utf8)
        check((try? MiniMaxImage.extractBase64(okJSON, quality: .fast)) == "QUJD",
              "T-IMG ③d 正常响应取得出 base64（反例自证）")
        // 历史形状: 多张拼在一个字符串里用逗号分隔 ⇒ 取第一段
        let comma = Data(#"{"data":{"image_base64":["QUJD,REVG"]},"base_resp":{"status_code":0}}"#.utf8)
        check((try? MiniMaxImage.extractBase64(comma, quality: .fast)) == "QUJD",
              "T-IMG ③d 逗号拼接的旧形状取第一张")

        // ③e 新接口（H3）的形状：`data` 是**对象数组**，base64 在 `data[].b64_json`
        let h3ok = Data(#"{"data":[{"b64_json":"QUJD","size":"1024x1024"}],"output_format":"jpeg"}"#.utf8)
        check((try? MiniMaxImage.extractBase64(h3ok, quality: .best)) == "QUJD",
              "T-IMG ③e H3 形状（data[] 对象数组 + b64_json）取得出 base64")
        // ⚠️ 反例: 把 H3 的响应喂给老解析器、把老响应喂给 H3 解析器，**两条都必须失败**。
        //    这条是批 6 的核心判据 —— 两个口混用正是那次 `2013` 的成因，而它当时无灯可红。
        checkMirror((try? MiniMaxImage.extractBase64(h3ok, quality: .fast)) == nil,
                    (try? MiniMaxImage.extractBase64(okJSON, quality: .best)) == nil,
                    "T-IMG ③e 两个口的响应互解不出来（H3→老 / 老→H3 都必须失败，不许两边都能解）")
        // ⚠️ 单张失败：200 里夹着 `data[].error`（H3 的常态，`n>1` 时更是必然）
        let h3rejected = Data(#"{"data":[{"error":{"code":"1027","message":"output image failed content safety check"}}]}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(h3rejected, quality: .best)
            check(false, "T-IMG ③e 单张带 error 时必须抛错")
        } catch let e as MMError {
            check(e.face.title.contains(L("审核")),
                  "T-IMG ③e 单张失败要说「没过审核」，不能说成解析失败 (实测 \(e.face.title))")
        } catch { check(false, "T-IMG ③e 抛的应该是 MMError") }
        // ⚠️ H3 只回链接（response_format 没生效）—— 同老口那条，必须能指认
        let h3url = Data(#"{"data":[{"url":"https://example.invalid/a.jpg"}]}"#.utf8)
        do {
            _ = try MiniMaxImage.extractBase64(h3url, quality: .best)
            check(false, "T-IMG ③e H3 只给 url 时必须报错")
        } catch let e as MMError {
            check(e.face.detail.contains(L("链接")),
                  "T-IMG ③e H3 的链接错误也要说清 (实测 \(e.face.detail))")
        } catch { check(false, "T-IMG ③e H3 链接错误应抛 MMError") }

        // ── ④ 请求体：**两套接口各判一遍**，该传的逐个点名，没测过的不许传 ──────
        // ⚠️ 2026-12-01 实测踩出来的洞：这一段原来只断言"**不**传 n / **不**传 area"，
        //    从没断言"**必须**传什么"。于是 `response_format` 缺失一路绿着发了版 ——
        //    服务端默认回 `image_urls`，客户端取不到图，**而那一单已经计费**。
        //    判据必须两头都有：该传的传了 + 没测过的没传。
        // ⚠️ 批 6 再加一条：**两个口的请求体不许长得一样**。原来只有一套断言、且只覆盖
        //    `fast` 那个口，于是"把 H3 的名字发到 image-01 的口上"这件事**无灯可红**。
        if let fastData = try? MiniMaxImage.body(prompt: "x", quality: .fast),
           let fast = try? JSONSerialization.jsonObject(with: fastData) as? [String: Any] {
            check(fast["model"] as? String == "image-01",
                  "T-IMG ④fast: 模型名 image-01")
            // ⚠️ 这条是"白花钱"的守门：缺它 ⇒ 服务端回 image_urls ⇒ 图生成了却被丢掉。
            check(fast["response_format"] as? String == "base64",
                  "T-IMG ④fast: response_format 必须是 base64（缺它 ⇒ 回链接 ⇒ 钱花了图丢了）")
            // ⚠️ **`area` 不属于这个接口**。它曾经在这里、被服务端静默忽略 —— 于是
            //    "封顶 1024×1024" 那场误会有了一个看不见的根源。现在它必须不在。
            check(fast["area"] == nil,
                  "T-IMG ④fast: 不许带 area（那个字段只有 H3 有，传了不报错、只是不生效）")
            check(fast["disable_prompt_enhanced"] == nil,
                  "T-IMG ④fast: 不许带 disable_prompt_enhanced（老口用的是 prompt_optimizer）")
            check(fast["n"] == nil, "T-IMG ④fast: 不传 n（一次一张）")
            let fastAllowed: Set<String> = ["model", "prompt", "response_format"]
            let fastExtra = Set(fast.keys).subtracting(fastAllowed)
            var fastDirty = fast
            fastDirty["n"] = 1
            // 封闭集合 + 自证合成一条: 名单外的字段一个都不许有，且多插一个 n 时判据必须会红。
            checkMirror(fastExtra.isEmpty,
                        !Set(fastDirty.keys).subtracting(fastAllowed).isEmpty,
                        "T-IMG ④fast: 请求体不许有名单外的字段，多一个 n 时判据会红 (多出 \(fastExtra.sorted()))")
        } else {
            check(false, "T-IMG ④fast: 请求体要能拼出来")
        }

        if let bestData = try? MiniMaxImage.body(prompt: "x", quality: .best),
           let best = try? JSONSerialization.jsonObject(with: bestData) as? [String: Any] {
            check(best["model"] as? String == "MiniMax-H3-Image",
                  "T-IMG ④best: 模型名 MiniMax-H3-Image")
            // ⚠️ 两个口的 response_format **取值不同**：这里是 `b64_json`，老口是 `base64`。
            //    写成老口那个值 ⇒ 400；完全不传 ⇒ 回链接（图已计费却拿不到）。
            check(best["response_format"] as? String == "b64_json",
                  "T-IMG ④best: response_format 必须是 b64_json（不是 base64）")
            // ⚠️ `area` 不传时默认 **4K**（0.4522 元/张，是 1K 的 3 倍）⇒ 必须显式写 1K。
            check(best["area"] as? String == "1K",
                  "T-IMG ④best: area 必须显式写 1K（默认是 4K，单价翻 3 倍）")
            // ⚠️ 关掉 prompt 增强时必须自己给比例，否则 400。
            check(best["aspect_ratio"] as? String == "1:1",
                  "T-IMG ④best: 关增强时 aspect_ratio 必须给出（缺它 = 400）")
            check(best["disable_prompt_enhanced"] as? Bool == true,
                  "T-IMG ④best: 关提示词增强（按模型原文画，顺带省掉增强的文本 token）")
            check(best["n"] == nil, "T-IMG ④best: 不传 n（一次一张）")
            let bestAllowed: Set<String> = ["model", "prompt", "response_format",
                                            "aspect_ratio", "area", "disable_prompt_enhanced"]
            let bestExtra = Set(best.keys).subtracting(bestAllowed)
            var bestDirty = best
            bestDirty["size"] = "4096x4096"
            checkMirror(bestExtra.isEmpty,
                        !Set(bestDirty.keys).subtracting(bestAllowed).isEmpty,
                        "T-IMG ④best: 请求体不许有名单外的字段，多一个 size 时判据会红 "
                        + "(多出 \(bestExtra.sorted()))")
        } else {
            check(false, "T-IMG ④best: 请求体要能拼出来")
        }

        // ⚠️ 两套请求体**必须不同**。它们相同的那天，说明有人把两个接口当成一个了 ——
        //    而那正是 `2013 unsupported model` 的来源。这条断言只花一行，值。
        let b1 = (try? MiniMaxImage.body(prompt: "x", quality: .best)) ?? Data()
        let b2 = (try? MiniMaxImage.body(prompt: "x", quality: .fast)) ?? Data()
        check(b1 != b2, "T-IMG ④两个档位的请求体不是同一份（混成一个口就是 2013 的成因）")

        // 反例自证：服务端回 `image_urls`（= response_format 没生效）时，
        // 必须报一句**能指认病因**的话，而不是含糊成"没有图像字段"、更不许当成功。
        let urlShape = #"{"data":{"image_urls":["https://example.invalid/a.png"]},"base_resp":{"status_code":0}}"#
        if let bytes = urlShape.data(using: .utf8) {
            do {
                _ = try MiniMaxImage.extractBase64(bytes, quality: .fast)
                check(false, "T-IMG ④反例: 只给 image_urls 时必须报错，不许当成功")
            } catch let e as MMError {
                check(e.face.detail.contains(L("链接")),
                      "T-IMG ④反例: 错误要说清是「链接不是图」(实测 \(e.face.detail))")
            } catch {
                check(false, "T-IMG ④反例: 抛的应该是 MMError")
            }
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
        // 卡头: title = 提示词，command = 档位 + 单价（算账唯一能看的东西）
        let head = PiRpcTransport.smokeToolHead(kind: .imageGen, name: PiRpcTransport.imageToolName,
                                           args: ["prompt": "一只猫"])
        check(head.title == "一只猫", "T-IMG ⑤卡头 title 是提示词 (实测 \(head.title))")
        // ⚠️ 没传 quality ⇒ 默认档（best）。这条同时钉住"卡头与实际收费同一个回落函数"：
        //    `toolHead` 和 `ImageGenServer.handleLine` 都走 `ImageQuality.resolve`。
        check(head.command == "best · ¥0.143",
              "T-IMG ⑤不传档位时卡头是默认档与它的真价钱（实测 \(head.command ?? "nil"))")
        // ⚠️ 2026-12-01: 卡头的档位改成**跟随设置**，不再看工具参数。这一条是那次事故的守门：
        //    模型传 `quality:"fast"`（它几乎总会传）时，卡上仍必须写设置里那一档 ——
        //    否则"看到 0.025 实际扣了 0.143"，而两边都不报错。
        let mmq = MiniMaxSettings.shared
        mmq.restore([MiniMaxSettings.imageQualityKey: "fast"])
        // ⚠️ args 里故意放**相反**的档位：设置说 fast、参数说 best。
        //    只放 fast 的话，"读设置"和"读参数"两种实现都会写 0.025 ⇒ 这条断言区分不了，
        //    也就钉不住那个 bug（造反例时实测过：改回读参数，它照样绿）。
        let fastHead = PiRpcTransport.smokeToolHead(kind: .imageGen,
                                                    name: PiRpcTransport.imageToolName,
                                                    args: ["prompt": "一只猫", "quality": "best"])
        check(fastHead.command?.contains("0.025") == true && fastHead.command?.contains("0.143") != true,
              "T-IMG ⑤设置成 fast 时卡头写 0.025（参数里的 best 被忽略）实测 \(fastHead.command ?? "nil")")
        // 反例：设置回 best，同一份 args（还带着 `quality:"fast"`）必须**写回 0.143** ——
        // 否则上面那条可以靠"恒返回 fast"蒙过，而那正是被覆盖的那个 bug。
        mmq.restore([MiniMaxSettings.imageQualityKey: "best"])
        let bestHead = PiRpcTransport.smokeToolHead(kind: .imageGen,
                                                    name: PiRpcTransport.imageToolName,
                                                    args: ["prompt": "一只猫", "quality": "fast"])
        check(bestHead.command == "best · ¥0.143",
              "T-IMG ⑤反例: 参数里的 fast 被忽略，卡头跟设置走（实测 \(bestHead.command ?? "nil"))")

        // ── ⑥ 缓存键 ──────────────────────────────────────────────────────────
        let sid = UUID()
        let k1 = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: sid)
        let k2 = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: sid)
        check(k1 == k2, "T-IMG ⑥同参 ⇒ 同键（同一轮重试不重复花钱）")

        let kDiffPrompt = MiniMaxImage.cacheKey(prompt: "猫猫", quality: .best, sessionID: sid)
        let kDiffSession = MiniMaxImage.cacheKey(prompt: "猫", quality: .best, sessionID: UUID())
        check(k1 != kDiffPrompt, "T-IMG ⑥差提示词 ⇒ 不同键")
        check(k1 != kDiffSession, "T-IMG ⑥差会话 ⇒ 不同键（跨会话不命中）")

        // ⚠️ **差档位必须不同键**（批 6 新加）。同一句提示词先用 fast 画过、再要 best，
        //    若键里没有模型名就会命中那张便宜图 —— 用户付了 0.143 拿到 0.025 的东西，
        //    而且卡头写着 best。这比多花一毛四糟得多。
        let kFast = MiniMaxImage.cacheKey(prompt: "猫", quality: .fast, sessionID: sid)
        check(k1 != kFast, "T-IMG ⑥差档位 ⇒ 不同键（fast 的图不许冒充 best）")

        // ⚠️ 分隔符碰撞: 提示词里可以合法地出现 `|`，用 `|` 当分隔符会让
        //    ("猫", "a|b") 与 ("猫|a", "b") 撞成同一个键 —— 那是"换了个提示词却拿回旧图"。
        //    这里的反例是关键: 两组的**拼接结果**相同，只有分隔符不同才能区分。
        let collideA = MiniMaxImage.cacheKey(prompt: "a|b", quality: .best, sessionID: sid)
        let collideB = MiniMaxImage.cacheKey(prompt: "a", quality: .best, sessionID: sid)
        check(collideA != collideB, "T-IMG ⑥含 `|` 的提示词不与别的拼法碰撞")

        // 键长（sha256 十六进制）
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
        // 反例: 认不出的一律 png（兜底不是猜）。⚠️ 注意 H3 的默认输出格式是 **jpeg**，
        // 所以上面那条 jpg 分支是常态路径，不是理论分支。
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

        // ── ⑩ 新接口的错误面（批 6 加的）────────────────────────────────────────
        // 为什么值得单列一条：H3 走的是**真 HTTP 码 + 没有 `base_resp`** 的错误体，
        // 与老口完全两套。只认老形状时，`402 余额不足` 会显示成「连不上 MiniMax · HTTP 402」
        // —— 一句把"去充值"说成"网络问题"的话，而它正好发生在**每张都花钱**的路径上。
        check(MiniMaxClient.trailingCode("login fail: something (1004)") == 1004,
              "T-IMG ⑩能从 message 尾巴抠出内部码")
        check(MiniMaxClient.trailingCode("no code here") == nil,
              "T-IMG ⑩反例: 没有括号 ⇒ nil（不许瞎猜一个数）")
        // 真·实测过的那个 401 响应体（无 key 打复数口拿到的原文，2026-12-01）
        let unauthorized = Data(#"{"type":"error","error":{"type":"authorized_error","message":"login fail: Please carry the API secret key in the 'Authorization' field of the request header (1004)","http_code":"401"},"request_id":"075d7114844b233fe3bd42"}"#.utf8)
        let parsed = MiniMaxClient.apiError(unauthorized)
        check(parsed?.code == 1004, "T-IMG ⑩新接口的 401 体解析出 1004 (实测 \(String(describing: parsed?.code)))")
        check(MiniMaxClient.baseResp(unauthorized) == nil,
              "T-IMG ⑩新接口的体里**没有** base_resp（只读老形状必然会退化）")
        if let e = MMError.from(httpStatus: 401, statusCode: parsed?.code, message: parsed?.message) {
            check(e == .invalidKey, "T-IMG ⑩1004 归到「key 无效」（不是「连不上」）实测 \(e)")
        } else {
            check(false, "T-IMG ⑩1004 必须被判成失败")
        }
        if let e = MMError.from(httpStatus: 402, statusCode: nil, message: nil) {
            check(e == .insufficientBalance,
                  "T-IMG ⑩HTTP 402 归到「余额不够」（不许说成网络问题）实测 \(e)")
        } else {
            check(false, "T-IMG ⑩402 必须被判成失败")
        }
        if let e = MMError.from(httpStatus: 422, statusCode: nil, message: "input rejected") {
            check(!e.face.title.contains(L("连不上")),
                  "T-IMG ⑩HTTP 422 不许显示成「连不上」实测 \(e.face.title)")
        } else {
            check(false, "T-IMG ⑩422 必须被判成失败")
        }
        // ⚠️ 反例自证 ②: 老口那套仍然是 200 + 业务码 —— 新加的 HTTP 分支不许把它吃掉。
        if let e = MMError.from(httpStatus: 200, statusCode: 2013, message: "unsupported model: X") {
            check(e == .invalidParams(field: "unsupported model: X"),
                  "T-IMG ⑩反例: 老口的 200+2013 仍然按参数错处理（新分支没吃掉它）")
        } else {
            check(false, "T-IMG ⑩2013 必须被判成失败")
        }

        // ── ⑪ 额度用完（2056）：两个口两种 HTTP 形状，落到**同一个** case ──────────
        // 2026-12-01 实测（这两个形状是真跑撞出来的，不是文档抄的）：
        //   · 老口：HTTP 200 + `base_resp.status_code: 2056`
        //   · 新口：HTTP 429 + `{"error":{"type":"rate_limit_error","message":"… (2056)"}}`
        // ⚠️ 新口这一条是本组最要紧的：它在 HTTP 层是 **429**，若不从 message 尾巴抠出 2056，
        //    就会落进 `.rateLimited` —— 文案「请求太频繁 · 稍等几秒再试」而且 `isRetryable = true`。
        //    对"额度用完"说"稍等几秒"，是让人白等，还可能把重试算进下一轮用量。
        let quotaLegacy = Data(#"{"base_resp":{"status_code":2056,"status_msg":"reached token plan limit"}}"#.utf8)
        let base2056 = MiniMaxClient.baseResp(quotaLegacy)
        if let e = MMError.from(httpStatus: 200, statusCode: base2056?.statusCode,
                                message: base2056?.message) {
            check(e == .quotaExhausted,
                  "T-IMG ⑪老口 200+2056 ⇒ 额度用完 (实测 \(e))")
            check(!e.face.title.contains(L("连不上")),
                  "T-IMG ⑪老口 2056 不许显示成「连不上」(实测 \(e.face.title))")
        } else {
            check(false, "T-IMG ⑪老口 2056 必须被判成失败")
        }
        // message 原文没记全，这里只复刻**尾巴上那个码** —— 判据本来就只依赖它（`trailingCode`）。
        let quotaNew = Data(#"{"type":"error","error":{"type":"rate_limit_error","message":"rate limit reached (2056)","http_code":"429"},"request_id":"x"}"#.utf8)
        let api2056 = MiniMaxClient.apiError(quotaNew)
        check(api2056?.code == 2056,
              "T-IMG ⑪新口 429 体里能抠出 2056 (实测 \(String(describing: api2056?.code)))")
        if let e = MMError.from(httpStatus: 429, statusCode: api2056?.code, message: api2056?.message) {
            check(e == .quotaExhausted,
                  "T-IMG ⑪新口 429+2056 ⇒ 额度用完，不是「请求太频繁」(实测 \(e))")
            check(e.isRetryable == false,
                  "T-IMG ⑪额度用完不许可重试（429 也不许把它带成可重试）")
        } else {
            check(false, "T-IMG ⑪新口 429+2056 必须被判成失败")
        }
        // ⚠️ 反例：**真限流**（429 且没有业务码）必须仍然是 `.rateLimited` 且可重试。
        //    没有这一条，上面那条可以靠"429 一律当额度用完"蒙过 —— 而那会把真的限流说成"没额度"。
        if let e = MMError.from(httpStatus: 429, statusCode: nil, message: nil) {
            check(e == .rateLimited && e.isRetryable,
                  "T-IMG ⑪反例: 纯 429（无业务码）仍是限流且可重试 (实测 \(e))")
        } else {
            check(false, "T-IMG ⑪纯 429 必须被判成失败")
        }

        // ── ⑫ 失败必须落成 .error，不是 .done ─────────────────────────────────
        // 2026-12-02 boss 截图：一轮要 5 张图，第 4、5 张额度用完，界面上那两行只剩一个
        // 灰色的 `24.5s` —— 与"画完了"一模一样。①组只能断言源码里有 `isError`；这一组
        // 断言**它真能改变流向**，以及失败时"原因在哪看、时长还在不在"。
        final class ESink: AgentTransportDelegate {
            var events: [AgentEvent] = []
            func transport(_ t: any AgentTransport, didEmit event: AgentEvent) { events.append(event) }
            func transport(_ t: any AgentTransport, didFailEngineWithDiagnosis d: String) {}
        }
        let tp = PiRpcTransport()
        let sink = ESink()
        tp.delegate = sink
        tp.handleRPCLine(#"{"type":"tool_execution_start","toolCallId":"g1","toolName":"generate_image","args":{"prompt":"一只猫"}}"#)
        // 后端 `ImageGenServer` 回的就是这一整句（`face.title + "。" + face.detail`）。
        let quota = "MiniMax 的额度用完了。这个月的 Token Plan 用量到顶了 —— 升套餐或买积分才能继续；给账户充值不会让它恢复"
        tp.handleRPCLine(#"{"type":"tool_execution_end","toolCallId":"g1","toolName":"generate_image","result":{"content":[{"type":"text","text":"\#(quota)"}],"details":{}},"isError":true,"durationMs":24500}"#)
        let failed = sink.events.compactMap { e -> ToolCall? in
            if case .toolUpdated(let c) = e { return c }
            return nil
        }.last
        if case .error(let head) = failed?.phase {
            // 徽标 = 第一句原话（不是兜底文案、也不是全部文字，全文见下面那条）
            check(head == "MiniMax 的额度用完了。",
                  "T-IMG ⑫失败落成 .error 且徽标是第一句原话（实测「\(head)」）")
        } else {
            check(false, "T-IMG ⑫失败必须落成 .error，实测 \(String(describing: failed?.phase))")
        }
        check(failed?.durationMs == 24500,
              "T-IMG ⑫失败也记时长（原来只有成功分支记，实测 \(String(describing: failed?.durationMs))）")
        // 两个字段同源（同一条 details 行）⇒ 并成一条：键变了渲染层就不分节，值变了就没处看
        check(failed?.details.count == 1
                && failed?.details.first?.key == "输出"
                && failed?.details.first?.value == quota,
              "T-IMG ⑫全文进 details 且键沿用「输出」（徽标只留一句，剩下的必须有处可看）")
        check(failed?.imagePaths.isEmpty == true, "T-IMG ⑫失败不产缩略图（欠的那张没有文件）")

        // `errorHeadline` 是一张边界表 —— 四个输入各断一条会变成恒真的碎块，并成一条。
        // 它只管**断句**，不管放不放得下（宽度上限归 `Tune.toolPhaseErrorMaxWidth`）。
        let headlineCases: [(String, String, String)] = [
            ("", L("工具执行失败"), "空文本 ⇒ 兜底（徽标留空 = 什么都没说）"),
            ("第一行\n第二行", "第一行", "多行只取第一行"),
            ("版本 0.4.3 起不再支持。", "版本 0.4.3 起不再支持。", "ASCII `.` 不是句末（否则 0.4.3 被腰斩）"),
            ("Command exited with code 127", "Command exited with code 127",
             "无句末标点就整行照给（按字数硬截会切掉 `code 127`）"),
        ]
        var headlineBad: [String] = []
        for (input, want, why) in headlineCases {
            let got = PiRpcTransport.errorHeadline(input)
            if got != want { headlineBad.append("\(why): 实测「\(got)」") }
        }
        check(headlineBad.isEmpty,
              "T-IMG ⑫errorHeadline 断句表 —— " + (headlineBad.isEmpty ? "4 例全对" : headlineBad.joined(separator: " / ")))

        // ── ⑬ 提示词不许被截断 ────────────────────────────────────────────────
        // 2026-12-02 boss 报：生图后复制提示词，出来的是"…, soft rounded f" —— 正好 **120 字**。
        // 根因是 `String(head.title.prefix(120))` 写在 `toolHead()` **之后**：那个函数里
        // 逐个工具说清了谁该截谁不许截（生图那条明写"不截断"，理由正是「复制提示词 / 改提示词
        // 都读它」），到这里一刀切 120 把契约推翻了。
        // ⚠️ **图本身没受影响** —— 画的时候用的是工具的完整参数；坏的是卡片标题这份副本。
        // ⚠️ 两条路径都要断：`toolcall_end`（权威参数）与 `tool_execution_start`（真执行），
        //    漏一条就有一半的卡还是截断的。
        let longPrompt = String(repeating: "一只猫坐在窗台上，", count: 30)   // 270 字 >> 120
        check(longPrompt.count > 120, "T-IMG ⑬前提: 样本比上限长 (实测 \(longPrompt.count) 字)")
        let tpTitle = PiRpcTransport()
        let sinkTitle = ESink()
        tpTitle.delegate = sinkTitle
        func lastTitle() -> String? {
            sinkTitle.events.compactMap { e -> ToolCall? in
                if case .toolUpdated(let c) = e { return c }
                return nil
            }.last?.title
        }
        tpTitle.handleRPCLine(#"{"type":"message_update","assistantMessageEvent":{"type":"toolcall_end","toolCall":{"id":"p1","name":"generate_image","arguments":{"prompt":"\#(longPrompt)"}}}}"#)
        let viaEnd = lastTitle()
        tpTitle.handleRPCLine(#"{"type":"tool_execution_start","toolCallId":"p2","toolName":"generate_image","args":{"prompt":"\#(longPrompt)"}}"#)
        let viaStart = lastTitle()
        check(viaEnd == longPrompt && viaStart == longPrompt,
              "T-IMG ⑬两条路径的 title 都是完整提示词 (toolcall_end \(viaEnd?.count ?? -1) 字 / "
              + "execution_start \(viaStart?.count ?? -1) 字, 应为 \(longPrompt.count))")
        // 反例：上限**没有**被整体撤掉 —— 别的工具（codemode 的 title 是整段脚本）照旧截 120，
        // 否则野生 title 会把 events 载荷吹大。
        check(PiRpcTransport.cappedTitle(String(repeating: "x", count: 300), toolName: "bash").count == 120
                && PiRpcTransport.cappedTitle(String(repeating: "x", count: 300),
                                              toolName: "generate_image").count == 300,
              "T-IMG ⑬上限只对生图豁免 (别的工具仍 120)")

        MiniMaxImage.clearCacheForTesting()
        SecretVault.resetForSmoke()
        // 用例自己造的夹具目录由 `report()` 统一清（见 README 那条纪律）。
    }
}
