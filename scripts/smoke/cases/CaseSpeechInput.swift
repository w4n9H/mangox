//
//  CaseSpeechInput.swift
//  P21 批 2: 语音输入的**盘上那半边**（录音要麦克风，只有真机才能验）。
//
//  ── 为什么挑这几样 ──────────────────────────────────────────────────────────
//  这四组都是"错了不会崩、只是悄悄不对"的地方：
//    ① 权限三态 —— 映射错 = 点了没反应（用户读成"按钮坏了"）
//    ② 电平归一 —— 错了电平条永远满格或永远不动（那是唯一的"真在收声"证据）
//    ③ 光标插入 —— 错了就是"把识别结果插进了上一句中间"，而且能和输入框打架
//    ④ multipart 字节 —— 错了服务端只会说"参数不对"，看不出是分隔符还是字段序
//  外加一条**守卫**：录音根重定向必须生效，否则冒烟会往真实目录写录音（零红灯）。
//

import AVFoundation
import Foundation

extension SmokeMain {
    @MainActor
    static func caseSpeechInput() async {
        print("== T-SPEECH 语音输入: 权限三态 / 电平 / 计时 / 光标插入 / multipart ==")

        // ── ① 权限三态 ────────────────────────────────────────────────────────
        check(SpeechInput.permission(from: .authorized) == .granted, "T-SPEECH ①authorized → granted")
        check(SpeechInput.permission(from: .notDetermined) == .undetermined,
              "T-SPEECH ①notDetermined → undetermined (还没问过, 要问)")
        check(SpeechInput.permission(from: .denied) == .denied, "T-SPEECH ①denied → denied")
        // `.restricted` 归 denied: 用户改不了（家长控制/策略），但结果一样是用不了。
        check(SpeechInput.permission(from: .restricted) == .denied,
              "T-SPEECH ①restricted 也归 denied (结果一样, 别让界面多一种状态)")

        // ── ② 电平 ────────────────────────────────────────────────────────────
        check(SpeechInput.meterLevel(fromAveragePower: -160) == 0, "T-SPEECH ②-160 dB → 0")
        check(SpeechInput.meterLevel(fromAveragePower: -50) == 0, "T-SPEECH ②-50 dB 是静音地板 → 0")
        check(SpeechInput.meterLevel(fromAveragePower: 0) == 1, "T-SPEECH ②0 dB → 1")
        check(abs(SpeechInput.meterLevel(fromAveragePower: -25) - 0.5) < 0.001,
              "T-SPEECH ②-25 dB 落在中间 (实测 \(SpeechInput.meterLevel(fromAveragePower: -25)))")
        check(SpeechInput.meterLevel(fromAveragePower: 12) == 1,
              "T-SPEECH ②超过 0 dB 夹到 1 (实测会到 +6, 不夹就把条撑出框)")

        // ── ③ 计时文案 ─────────────────────────────────────────────────────────
        check(SpeechInput.clockText(0) == "0:00 / 1:00", "T-SPEECH ③0 秒")
        check(SpeechInput.clockText(7) == "0:07 / 1:00", "T-SPEECH ③7 秒补零")
        check(SpeechInput.clockText(59.9) == "0:59 / 1:00", "T-SPEECH ③59.9 向下取整, 不许提前跳 1:00")
        check(SpeechInput.clockText(60) == "1:00 / 1:00", "T-SPEECH ③到顶")
        check(SpeechInput.clockText(-3) == "0:00 / 1:00", "T-SPEECH ③负数夹到 0")
        check(SpeechInput.maxSeconds == 60, "T-SPEECH ③上限 60 秒 (接口允许 500, 产品只要 60)")

        // ── ④ 光标插入 ────────────────────────────────────────────────────────
        var r = TextInsertion.insert("你好", into: "", at: 0)
        check(r.text == "你好" && r.cursor == 2, "T-SPEECH ④空文本 → 插入, 光标在末尾 (实测 \(r))")
        r = TextInsertion.insert("三", into: "一二", at: 2)
        check(r.text == "一二三" && r.cursor == 3, "T-SPEECH ④末尾追加")
        r = TextInsertion.insert("X", into: "一二三", at: 1)
        check(r.text == "一X二三" && r.cursor == 2,
              "T-SPEECH ④**插在中间**, 不覆盖后面的字 (实测 \(r.text))")
        r = TextInsertion.insert("新", into: "一二三四", at: 1, length: 2)
        check(r.text == "一新四" && r.cursor == 2,
              "T-SPEECH ④有选区就**替换** (实测 \(r.text))")
        r = TextInsertion.insert("尾", into: "一二", at: 99)
        check(r.text == "一二尾" && r.cursor == 3,
              "T-SPEECH ④越界 location 夹到末尾 (清空输入框后光标位置可能比文本长)")
        r = TextInsertion.insert("Y", into: "一二", at: 1, length: 99)
        check(r.text == "一Y" && r.cursor == 2, "T-SPEECH ④越界选区夹到行尾, 不多删")
        // emoji 是 2 个 UTF-16 单元 —— 用 Character 计数会错位一格（真实踩法）。
        r = TextInsertion.insert("Z", into: "🙂", at: 2)
        check(r.text == "🙂Z" && r.cursor == 3, "T-SPEECH ④emoji 按 UTF-16 算 (实测 \(r))")

        // ── ⑤ multipart 字节 ──────────────────────────────────────────────────
        let payload = Data([0x00, 0x01, 0xFF, 0x41])   // 含 NUL 与 0xFF：二进制不许被"字符串化"弄坏
        let body = MiniMaxClient.multipartBody(
            boundary: "B",
            fields: [("model", "asr-1.0")],
            fileField: "file",
            fileName: "speech.m4a",
            mimeType: "audio/m4a",
            fileData: payload)
        let text = String(data: body, encoding: .isoLatin1) ?? ""
        check(text.hasPrefix("--B\r\n"), "T-SPEECH ⑤以分隔符开头")
        check(text.contains("Content-Disposition: form-data; name=\"model\"\r\n\r\nasr-1.0\r\n"),
              "T-SPEECH ⑤model 字段在前, 值紧跟在空行之后")
        check(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"speech.m4a\"\r\n"),
              "T-SPEECH ⑤file 的 name 与 filename 都在")
        check(text.contains("Content-Type: audio/m4a\r\n\r\n"), "T-SPEECH ⑤文件的 Content-Type")
        check(text.hasSuffix("\r\n--B--\r\n"), "T-SPEECH ⑤以收尾分隔符结束")
        // 文件字节必须**原样**在体里（不去动 NUL / 0xFF）。
        let raw = [UInt8](body)
        var payloadAt: Int? = nil
        if raw.count >= payload.count {
            for i in 0 ... (raw.count - payload.count) where Array(raw[i ..< i + payload.count]) == [UInt8](payload) {
                payloadAt = i
                break
            }
        }
        check(payloadAt != nil && payloadAt! > 0 && payloadAt! + payload.count < raw.count,
              "T-SPEECH ⑤二进制原样嵌入 (位置 \(String(describing: payloadAt)))")
        // CRLF: 每个 `\n` 前面必须是 `\r` —— 用裸 `\n` 是"很多服务端也收"的赌。
        var bareLF = 0
        for i in 0 ..< raw.count where raw[i] == 0x0A {
            if i == 0 || raw[i - 1] != 0x0D { bareLF += 1 }
        }
        check(bareLF == 0, "T-SPEECH ⑤全部是 CRLF, 没有裸 \\n (实测 \(bareLF) 处)")

        // ── ⑥ 录音根重定向（守卫）─────────────────────────────────────────────
        // 与 `ImagePipeline.attachmentsRootOverride` 同一条纪律: 不重定向 ⇒ 冒烟往真实目录写。
        let dir = fixtureDir("speech-root")
        SpeechInput.rootOverride = URL(fileURLWithPath: dir, isDirectory: true)
        check(SpeechInput.root.path.hasPrefix(dir),
              "T-SPEECH ⑥录音根跟着重定向走 (实测 \(SpeechInput.root.path))")
        check(!SpeechInput.root.path.contains("/.mangox/"),
              "T-SPEECH ⑥重定向后**不落** App 数据目录")
        SpeechInput.rootOverride = nil
        check(!SpeechInput.root.path.hasPrefix(dir), "T-SPEECH ⑥清掉重定向后回到默认根")

        // ── ⑦ 失败的每一条都有话说 ────────────────────────────────────────────
        for (f, wantSettings, wantRetry) in [
            (SpeechFailure.permissionDenied, true, false),
            (SpeechFailure.noInputDevice, false, false),
            (SpeechFailure.emptyText, false, true),
        ] {
            let face = f.face
            check(!face.title.isEmpty && !face.detail.isEmpty, "T-SPEECH ⑦\(f) 有标题也有说明")
            check(face.needsSettings == wantSettings && face.canRetry == wantRetry,
                  "T-SPEECH ⑦\(f) 的出路 = 去设置:\(wantSettings) 重试:\(wantRetry)")
        }
        // 识别失败要沿用 MMError 那张脸（不许在语音这层另发明一套话）。
        let mmFace = SpeechFailure.recognition(.invalidKey).face
        check(mmFace.title == MMError.invalidKey.face.title && mmFace.needsSettings,
              "T-SPEECH ⑦识别失败沿用 MMError 的脸, 且指向设置")
    }
}
