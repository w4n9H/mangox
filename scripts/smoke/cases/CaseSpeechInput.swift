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
        // 一张表: 系统四态 → 我们的三态。`.restricted` 归 denied —— 用户改不了（家长控制/策略），
        // 但结果一样是用不了。摊成四条只是把同一个映射写四遍。
        checkTable("T-SPEECH ①系统四态 → 三态 (restricted 也归 denied)", [
            ("authorized", "granted", String(describing: SpeechInput.permission(from: .authorized))),
            ("notDetermined", "undetermined",
             String(describing: SpeechInput.permission(from: .notDetermined))),
            ("denied", "denied", String(describing: SpeechInput.permission(from: .denied))),
            ("restricted", "denied", String(describing: SpeechInput.permission(from: .restricted))),
        ])

        // ── ② 电平 ────────────────────────────────────────────────────────────
        // 一张表: 分贝 → 0…1 的条。静音地板归 0、超过 0 dB 夹到 1（不夹就把条撑出框）。
        func level(_ db: Double) -> String {
            String(format: "%.2f", Double(SpeechInput.meterLevel(fromAveragePower: db)))
        }
        checkTable("T-SPEECH ②电平归一 (-160/-50/0/-25/+12 dB)", [
            ("-160 dB", "0.00", level(-160)),
            ("-50 dB（静音地板）", "0.00", level(-50)),
            ("0 dB", "1.00", level(0)),
            ("-25 dB（落在中间）", "0.50", level(-25)),
            ("+12 dB（夹到上限）", "1.00", level(12)),
        ])

        // ── ③ 计时文案 ─────────────────────────────────────────────────────────
        checkTable("T-SPEECH ③计时文案 (0/7/59.9/60/-3 秒 与上限常量)", [
            ("0 秒", "0:00 / 1:00", SpeechInput.clockText(0)),
            ("7 秒（补零）", "0:07 / 1:00", SpeechInput.clockText(7)),
            ("59.9 秒（向下取整, 不许提前跳 1:00）", "0:59 / 1:00", SpeechInput.clockText(59.9)),
            ("60 秒（到顶）", "1:00 / 1:00", SpeechInput.clockText(60)),
            ("-3 秒（夹到 0）", "0:00 / 1:00", SpeechInput.clockText(-3)),
            ("上限常量（接口允许 500, 产品只要 60）", "60.0", String(SpeechInput.maxSeconds)),
        ])

        // ── ④ 光标插入 ────────────────────────────────────────────────────────
        // 一张表: 插入位置与选区。同一个不变量（插在该在的地方、不覆盖不该覆盖的字），
        // 只是输入不同。`@` 后面是光标位置 —— 错一格就会出现"插进了上一句中间"。
        func ins(_ s: String, _ into: String, _ at: Int, _ len: Int = 0) -> String {
            let r = TextInsertion.insert(s, into: into, at: at, length: len)
            return "\(r.text)@\(r.cursor)"
        }
        checkTable("T-SPEECH ④光标插入 (空 / 末尾 / 中间 / 替换 / 越界 / emoji)", [
            ("空文本", "你好@2", ins("你好", "", 0)),
            ("末尾追加", "一二三@3", ins("三", "一二", 2)),
            ("插在中间, 不覆盖后面的字", "一X二三@2", ins("X", "一二三", 1)),
            ("有选区就替换", "一新四@2", ins("新", "一二三四", 1, 2)),
            ("越界 location 夹到末尾", "一二尾@3", ins("尾", "一二", 99)),
            ("越界选区夹到行尾, 不多删", "一Y@2", ins("Y", "一二", 1, 99)),
            ("emoji 按 UTF-16 算（Character 计数会错位一格）", "🙂Z@3", ins("Z", "🙂", 2)),
        ])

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
