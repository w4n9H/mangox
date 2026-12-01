//
//  CaseMiniMaxCapability.swift
//  P21 批 1: 能力底座的三件纯逻辑（键命名空间 / 错误翻译 / 设置默认值）。
//
//  ── 这个文件判什么 ───────────────────────────────────────────────────────────
//  ① **新命名空间对迁移是安全的** —— `capability.minimax` 不许被 `legacyLocation` 认领。
//     映射错了的表现是"读不到 ⇒ 界面显示没配过"，**不报错**。
//     反例自证：`model.minimax` 必须**能**被认领（否则那条断言恒真，等于没判）。
//  ② **8 个错误码各自有脸，且三对不许合并**（2013 我们的 bug / 2061 套餐 / 2153 下架）。
//     合并了会怎样：用户看到"服务不可用"，然后一直以为自己配错了。
//  ③ **HTTP 200 ≠ 成功**。`base_resp.status_code != 0` 必须判失败（实测三个码全是 200）。
//  ④ **设置默认是开**（与 `SoundSettings` 相反），未知值回落安全档。
//
//  ⚠️ 文案断言只判"非空 + 两两不等"，不判具体中文 —— `L()` 吃的是用户语言设置，
//     钉死中文会在英文环境下假红。
//

import Foundation

extension SmokeMain {
    @MainActor
    static func caseMiniMaxCapability() async {
        print("== T-MINI 能力底座: 键命名空间 / 错误翻译 / 设置默认值 ==")

        // ── ① 键命名空间 ──────────────────────────────────────────────────────
        SecretVault.resetForSmoke()
        let capKey = SecretVault.capabilityKey("minimax")
        check(capKey == "capability.minimax", "T-MINI ①能力键名带命名空间 (实测 \(capKey))")
        check(SecretVault.legacyLocation(capKey) == nil,
              "T-MINI ①`capability.` 不被老位置认领 (认领了 = 去老 service 找一把永远不存在的 key)")
        // 反例自证: 这条若红, 说明 `legacyLocation` 被改成了"永远返回 nil" —— 那上面那条就恒真。
        let modelLoc = SecretVault.legacyLocation(SecretVault.modelKey("minimax"))
        check(modelLoc?.service == "com.mangox.model-key" && modelLoc?.account == "minimax",
              "T-MINI ①反例: `model.minimax` **必须**仍被认领 (实测 \(String(describing: modelLoc)))")

        // 两把 key 是**两个键** —— 写一把不许覆盖另一把（同一个字典里的两个位置）。
        try? SecretVault.set("sk-model", SecretVault.modelKey("minimax"))
        try? SecretVault.set("sk-capability", capKey)
        check(SecretVault.value(SecretVault.modelKey("minimax")) == "sk-model"
              && SecretVault.value(capKey) == "sk-capability",
              "T-MINI ①对话那把与能力那把互不覆盖")

        // ── ② 10 个错误码 ──────────────────────────────────────────────────────
        // (业务码, 期望 case 的 `code`, 期望是不是"可重试")
        let table: [(Int, MMError, Bool)] = [
            (2013, .invalidParams(field: nil), false),
            (2049, .invalidKey, false),
            (2061, .planNotSupported(detail: nil), false),
            (2153, .apiRetired(api: nil), false),
            (2038, .notRealName, false),
            (1002, .rateLimited, true),
            (413, .payloadTooLarge, false),
            (400, .payloadTooLarge, false),
            // 2026-12-01：额度那条。⚠️ `isRetryable` 必须是 false —— 重试一百次也还是没额度，
            // 而每次重试都可能被算进下一轮用量。
            (2056, .quotaExhausted, false),
            (1008, .insufficientBalance, false),
        ]
        var faces: [String] = []
        for (code, want, retryable) in table {
            let got = MMError.from(httpStatus: 200, statusCode: code, message: nil)
            check(got == want, "T-MINI ②\(code) → \(want) (实测 \(String(describing: got)))")
            check(got?.isRetryable == retryable,
                  "T-MINI ②\(code) 可重试性 = \(retryable)")
            faces.append(got?.face.title ?? "")
            check(!(got?.face.title.isEmpty ?? true), "T-MINI ②\(code) 有给人看的那句话")
        }

        // 三对不许合并: 三条标题必须两两不同, 且 2013 归"我们的 bug"(diagnostic)。
        check(Set([faces[0], faces[2], faces[3]]).count == 3,
              "T-MINI ②2013 / 2061 / 2153 三张脸互不相同 (实测 \(faces[0]) / \(faces[2]) / \(faces[3]))")
        check(MMError.invalidParams(field: nil).face.action == .diagnostic,
              "T-MINI ②2013 归「我们的 bug」，不是服务端挂了")
        check(MMError.invalidKey.face.action == .openSettings,
              "T-MINI ②2049 的下一步是去设置，不是重装")
        check(MMError.invalidKey.face.action != MMError.planNotSupported(detail: nil).face.action,
              "T-MINI ②key 无效 ≠ 套餐不支持 (两张脸各有各的下一步)")

        // ⚠️ 2056（套餐额度用完）与 1008（账户余额不足）**必须两张脸、两句话**。
        //    这是 2026-12-01 实测撞出来的：两个都长得像"钱不够了"，但下一步是两个动作 ——
        //    余额不足去充值，额度用完去升套餐/买积分。**给账户充值不会让 2056 恢复。**
        //    合成一句的后果具体而昂贵：人往余额里充钱，然后继续失败，把账记在 App 头上。
        let quota = MMError.quotaExhausted.face
        let balance = MMError.insufficientBalance.face
        check(quota.title != balance.title,
              "T-MINI ②2056 与 1008 的标题不同 (实测 \(quota.title) / \(balance.title))")
        check(quota.detail != balance.detail,
              "T-MINI ②2056 与 1008 的说明不同（一个去充值、一个去升套餐）")
        check(quota.action != .none,
              "T-MINI ②2056 必须给出下一步（不是一句死信）")
        // 反向对账：case 回读的码必须是 2056，否则"码 ↔ case"只有单向通。
        check(MMError.quotaExhausted.code == 2056,
              "T-MINI ②2056 回读的码是它自己 (实测 \(String(describing: MMError.quotaExhausted.code)))")
        check(MMError.quotaExhausted.isRetryable == false,
              "T-MINI ②额度用完不许说「可重试」（重试一百次也还是没额度）")

        // ── ③ HTTP 200 不代表成功 ─────────────────────────────────────────────
        check(MMError.from(httpStatus: 200, statusCode: 0) == nil,
              "T-MINI ③status_code == 0 且 2xx ⇒ 成功")
        // 反例: 这条是本文件最该红的一条 —— 只判 HTTP 会把失败当成功, 然后拿到一个空字段。
        check(MMError.from(httpStatus: 200, statusCode: 2049) == .invalidKey,
              "T-MINI ③反例: HTTP 200 + status_code 2049 **必须**判失败")
        check(MMError.from(httpStatus: 410, statusCode: nil) == .apiRetired(api: nil),
              "T-MINI ③纯 HTTP 410 也认成下架 (音乐 API 那次就是 410)")

        // ── ④ 设置默认值 ──────────────────────────────────────────────────────
        let mm = MiniMaxSettings.shared
        mm.restore([:])
        check(mm.asrEnabled && mm.imageEnabled,
              "T-MINI ④缺失 = 开 (与声音相反: 真挡误用的是 key, 不是开关)")
        check(mm.asrLanguage == .auto && mm.imageQuality == .best,
              "T-MINI ④语言/档位缺省值")
        // ⚠️ `allKeys` 漏掉某个键 ⇒ `restore` **根本不读它**，界面显示默认值而库里的值
        //    静默失效，且**没有任何编译错误**。这一条钉的是"键进了白名单"。
        check(MiniMaxSettings.allKeys.contains(MiniMaxSettings.imageQualityKey),
              "T-MINI ④档位键进了 allKeys（漏了 = 存了也不读，静默失效）")
        mm.restore([MiniMaxSettings.asrEnabledKey: "0",
                    MiniMaxSettings.imageEnabledKey: "0",
                    MiniMaxSettings.asrLanguageKey: "en",
                    MiniMaxSettings.imageQualityKey: "fast"])
        check(!mm.asrEnabled && !mm.imageEnabled,
              "T-MINI ④写入 0 才算关")
        check(mm.asrLanguage == .en && mm.imageQuality == .fast,
              "T-MINI ④已知值能读回")
        // ⚠️ 批 5 → 批 6：这个键被删过又原样加回。加回时若换了新键名，
        //    0.4.1 里选过 `fast` 的人会静默变回 `best`（多花钱且不自知）。
        check(MiniMaxSettings.imageQualityKey == "minimax_image_quality",
              "T-MINI ④档位键名与 0.4.1 一致（换名 = 老选择静默失效）")
        // ⚠️ 2026-12-01: `ImageGenServer` 跑在自己的 `acceptQueue` 上（不是主线程），
        //    所以档位走 `imageQualitySnapshot` 这把锁而不是 `@Published`。快照**必须**
        //    跟着设置走 —— 不同步的后果是"设置改了、真跑的还是老档位"，而那是本轮
        //    那个 bug 的另一种形态（用户以为改了，其实没生效）。
        mm.restore([MiniMaxSettings.imageQualityKey: "fast"])
        let snapFast = mm.imageQualitySnapshot
        mm.restore([MiniMaxSettings.imageQualityKey: "best"])
        let snapBest = mm.imageQualitySnapshot
        checkMirror(snapFast == .fast, snapBest == .best,
                    "T-MINI ④快照跟着设置走（fast→best 都跟着变，不是恒返回某一个值）实测 "
                    + "\(snapFast.rawValue) / \(snapBest.rawValue)")
        mm.restore([MiniMaxSettings.asrLanguageKey: "xx",
                    MiniMaxSettings.imageQualityKey: "4k"])
        check(mm.asrLanguage == .auto && mm.imageQuality == .best,
              "T-MINI ④未知值回落安全档 (老库/新枚举不许把界面读崩)")
        mm.restore([:])

        // 语言是 **HTTP header**（BCP-47），自动 = 不传。
        check(ASRLanguage.auto.headerValue == nil && ASRLanguage.zh.headerValue == "zh-CN"
              && ASRLanguage.en.headerValue == "en-US",
              "T-MINI ④language 是 header 值，自动就不传")

        // 档位 → 模型 只在一处映射。⚠️ 批 6 加回两档：两个档位指向**两个不同模型、
        //    两个不同接口**。这条钉的是"档位与模型的对应关系没被谁悄悄调换"。
        check(ImageQuality.best.modelName == "MiniMax-H3-Image"
              && ImageQuality.fast.modelName == "image-01",
              "T-MINI ④两档各指一个模型（best=H3 / fast=image-01）")
        // ⚠️ 接口路径必须跟着档位走。差一个字母（单/复数）就是 404 或 2013，
        //    而这次踩的 `unsupported model` 正是"模型名对了、口子错了"。
        check(ImageQuality.best.wire.path == "images/generations"
              && ImageQuality.fast.wire.path == "image_generation",
              "T-MINI ④两档各指一个接口（H3 是复数 images/generations）")
        // ⚠️ H3 的超时是**下限**不是余量：服务端最长等 600 s 且不幂等 ⇒ 客户端不能更短。
        check(ImageQuality.best.wire.timeout >= 600,
              "T-MINI ④H3 超时不少于 600 s（短了 = 钱花了图丢了）实测 \(ImageQuality.best.wire.timeout)")
        check(ImageQuality.allCases.count == 2,
              "T-MINI ④只有两档（加档位前先真调通那个模型）实测 \(ImageQuality.allCases.count)")
        // 档位缺失/脏值 ⇒ 默认 best（老板 2026-12-01 定的默认：质量优先）。
        check(ImageQuality.resolve(nil) == .best && ImageQuality.resolve("hq") == .best,
              "T-MINI ④档位缺失或脏值 ⇒ 默认 best（与设置页默认一致）")
        check(ImageQuality.resolve("fast") == .fast,
              "T-MINI ④反例: 明写 fast 就回 fast（否则上面那条可以靠「永远返回 best」蒙过）")

        // ── ⑤ 客户端骨架 ──────────────────────────────────────────────────────
        check(MiniMaxClient.baseURL?.absoluteString == "https://api.minimaxi.com/v1",
              "T-MINI ⑤baseURL 从 ProviderPresets 取 (实测 \(MiniMaxClient.baseURL?.absoluteString ?? "nil"))")
        // ⚠️ 先把上面写进去的 key 清掉 —— 否则下面那条是在"有 key"的状态下判"没 key"，
        //    它必红（实测踩过: 断言写的现场与它声称的场景不是同一个）。
        try? SecretVault.set(nil, capKey)
        check(!MiniMaxClient.isConfigured, "T-MINI ⑤清掉之后 isConfigured 为假")
        // 没 key 时 request 必须失败在"没配", 而不是拼出一个空 Bearer 发出去。
        if case .failure(let e) = MiniMaxClient.request(.transcribe) {
            check(e == .invalidKey, "T-MINI ⑤没 key ⇒ .invalidKey (实测 \(e))")
        } else {
            check(false, "T-MINI ⑤没 key 时 request 必须失败")
        }
        // 有 key 时: 路径拼在 /v1 下, 超时分档, 带 Bearer。
        try? SecretVault.set("sk-cap-test", capKey)
        if case .success(let req) = MiniMaxClient.request(.transcribe) {
            check(req.url?.absoluteString == "https://api.minimaxi.com/v1/speech_to_text"
                  && req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-cap-test"
                  && req.timeoutInterval == 30,
                  "T-MINI ⑤ASR 请求: 路径 / Bearer / 超时 30 (实测 \(req.url?.absoluteString ?? "nil") \(req.timeoutInterval))")
        } else {
            check(false, "T-MINI ⑤有 key 时 request 应当成功")
        }
        // ⚠️ 档位决定**路径**（不只是模型名）—— 这一条就是那次事故的形状：
        //    把 H3 的模型名发到 image-01 的路径上，服务端只会说 `unsupported model`。
        if case .success(let req) = MiniMaxClient.request(.generateImage(.best)) {
            check(req.url?.absoluteString == "https://api.minimaxi.com/v1/images/generations"
                  && req.timeoutInterval == 600,
                  "T-MINI ⑤best 走复数口 images/generations，超时 600 (实测 \(req.url?.absoluteString ?? "nil") \(req.timeoutInterval))")
        } else {
            check(false, "T-MINI ⑤best 生图 request 应当成功")
        }
        if case .success(let req) = MiniMaxClient.request(.generateImage(.fast)) {
            check(req.url?.absoluteString == "https://api.minimaxi.com/v1/image_generation"
                  && req.timeoutInterval == 120,
                  "T-MINI ⑤fast 走单数口 image_generation，超时 120 (实测 \(req.url?.absoluteString ?? "nil") \(req.timeoutInterval))")
        } else {
            check(false, "T-MINI ⑤fast 生图 request 应当成功")
        }

        SecretVault.resetForSmoke()
    }
}
