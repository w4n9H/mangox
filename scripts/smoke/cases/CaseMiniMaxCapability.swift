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

        // ── ② 8 个错误码 ──────────────────────────────────────────────────────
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
        mm.restore([MiniMaxSettings.asrEnabledKey: "0",
                    MiniMaxSettings.imageEnabledKey: "0",
                    MiniMaxSettings.asrLanguageKey: "en",
                    MiniMaxSettings.imageQualityKey: "fast"])
        check(!mm.asrEnabled && !mm.imageEnabled,
              "T-MINI ④写入 0 才算关")
        check(mm.asrLanguage == .en && mm.imageQuality == .fast,
              "T-MINI ④已知值能读回")
        mm.restore([MiniMaxSettings.asrLanguageKey: "xx",
                    MiniMaxSettings.imageQualityKey: "4k"])
        check(mm.asrLanguage == .auto && mm.imageQuality == .best,
              "T-MINI ④未知值回落安全档 (老库/新枚举不许把界面读崩)")
        mm.restore([:])

        // 语言是 **HTTP header**（BCP-47），自动 = 不传。
        check(ASRLanguage.auto.headerValue == nil && ASRLanguage.zh.headerValue == "zh-CN"
              && ASRLanguage.en.headerValue == "en-US",
              "T-MINI ④language 是 header 值，自动就不传")

        // 档位 → 模型只在一处映射。
        check(ImageQuality.best.modelName == "MiniMax-H3-Image"
              && ImageQuality.fast.modelName == "image-01",
              "T-MINI ④两档到模型名的映射固定")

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
        if case .success(let req) = MiniMaxClient.request(.generateImage) {
            check(req.timeoutInterval == 120 && req.url?.absoluteString.hasSuffix("/image_generation") == true,
                  "T-MINI ⑤生图超时 120，与 ASR 分档")
        } else {
            check(false, "T-MINI ⑤生图 request 应当成功")
        }

        SecretVault.resetForSmoke()
    }
}
