//
//  MiniMaxClient.swift
//  P21 批 1: 能力底座（语音识别 + 生图）的**共用**客户端外壳（2026-11-30）。
//
//  ── 它管什么 ────────────────────────────────────────────────────────────────
//  三件: ① 从哪儿取 baseURL ② 从哪儿取 key ③ 一次调用给多长超时。
//  真正的请求体（multipart / JSON / base64）在各自的调用方（批 2 / 批 3），这里不下场 ——
//  因为那时候要断言的是"字节对不对"，不是"URL 拼得对不对"。
//
//  ── 三条判据 ────────────────────────────────────────────────────────────────
//  ① **baseURL 不硬编码**，从 `ProviderPresets` 取。它已经是 `https://api.minimaxi.com/v1`，
//     而 preset 是那份 endpint 的唯一来源 —— 换域名时改一处。
//  ② **key 只从 `capability.minimax` 取**，不读 `model.minimax`，也不读 `auth.json`
//     （后者是 `ModelMaterializer` 的物化产物，会被重建）。见 `SecretVault.capabilityKey`。
//  ③ **`URLSession` 用一个长生命周期的**（就是 `.shared`），**不每次新建 `.ephemeral`**。
//     连接池归系统管：新建 session = 每次重做 DNS + TCP + TLS 握手。省多少毫秒没人量过
//     （文档 §11 那条缺口），但"每次新建"一定是白花的。
//

import Foundation

enum MiniMaxClient {

    /// `ProviderPresets` 里的 id。⚠️ 它与 `SecretVault.capabilityKey(_:)` 的入参是**同一个串** ——
    /// 两处写死就等于两个真源，所以只在这里写一次，别处引用它。
    static let providerID = "minimax"

    // MARK: - 端点

    /// 实测过的两个路径（都挂在 preset 的 `/v1` 下面）。
    ///
    /// ⚠️ 生图的路径**不在这里**：它随档位变（`ImageQuality.Wire.path`）。原来这里写死
    /// 一条 `imagePath = "image_generation"`，于是 H3 的模型名被发到了 image-01 的端点上，
    /// 服务端回 `2013 unsupported model` —— 而我把那句话读成了"模型下线"，把整个 H3 档砍了。
    /// 路径与模型名是**一对**，分成两个真源就会再犯一次。
    static let transcribePath = "speech_to_text"      // POST multipart, 模型 asr-1.0
    static let asrModel       = "asr-1.0"

    /// 一次调用的种类。**超时分档**跟着它走 —— 两件事的耗时量级差一个数量级，
    /// 共用一个超时必然一边不对（要么生图被腰斩，要么语音卡住 120 秒）。
    enum Call {
        case transcribe
        /// ⚠️ 带上档位，因为档位决定**接口**（路径 + 超时 + 响应形状），不只是模型名。
        case generateImage(ImageQuality)

        /// ASR: 60 秒音频实测 1.9 s / 短句 0.63 s ⇒ 30 s 是"够宽容但不至于让人干等"。
        /// 生图: 跟着档位走（见 `ImageQuality.Wire.timeout` 那条 —— 600 s 是 H3 的**下限**）。
        var timeout: TimeInterval {
            switch self {
            case .transcribe:              return 30
            case .generateImage(let q):    return q.wire.timeout
            }
        }

        var path: String {
            switch self {
            case .transcribe:              return MiniMaxClient.transcribePath
            case .generateImage(let q):    return q.wire.path
            }
        }
    }

    // MARK: - 会话 / 凭据

    /// ⚠️ 判据 #10: 用共享 session（自带连接池），**不要**给每次调用新建 `.ephemeral`。
    /// 真要拆独立 session，理由只可能是**隔离**（`httpMaximumConnectionsPerHost` 默认 6，
    /// 流式对话会长期占一条），不是"复用" —— 复用系统已经做了。
    static let session = URLSession.shared

    /// `nil` = preset 不在（理论上不会；不崩，让调用方报 `.transport`）。
    static var baseURL: URL? {
        guard let raw = ProviderPresets.preset(id: providerID)?.baseURL else { return nil }
        return URL(string: raw)
    }

    /// 能力底座那把 key。**只有这一个来源**（判据 §09 #08）。
    static var apiKey: String? {
        let v = SecretVault.value(SecretVault.capabilityKey(providerID))
        return (v?.isEmpty ?? true) ? nil : v
    }

    /// 界面上"填没填 key"只有一个判据 —— 麦克风按钮置灰、开关旁那句提示都读它。
    static var isConfigured: Bool { apiKey != nil }

    // MARK: - 请求骨架

    /// 拼一个带凭据的空请求。**返回 nil 的两种情况分别有不同的人话**，所以调用方要能分开：
    /// preset 缺失（我们的 bug）/ key 没填（用户的下一步动作）。这里用 `Result` 而不是 Optional，
    /// 免得调用点自己再猜一遍。
    static func request(_ call: Call, method: String = "POST") -> Result<URLRequest, MMError> {
        guard let base = baseURL else {
            return .failure(.badPayload(L("配置里缺少 MiniMax 的接口地址")))
        }
        guard let key = apiKey else { return .failure(.invalidKey) }
        var req = URLRequest(url: base.appendingPathComponent(call.path))
        req.httpMethod = method
        req.timeoutInterval = call.timeout
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return .success(req)
    }

    /// 从一份 MiniMax 响应体里取 `base_resp.status_code` / `status_msg`。
    ///
    /// ⚠️ 单独拿出来是因为**判成功要用它**：HTTP 200 不等于成功（实测三个错误码全是 200）。
    static func baseResp(_ data: Data) -> (statusCode: Int?, message: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = obj["base_resp"] as? [String: Any] else { return nil }
        return (base["status_code"] as? Int, base["status_msg"] as? String)
    }

    /// 新接口（`/v1/images/generations`，即 H3 系）的错误体。
    ///
    /// 形状（实测一把没 key 的 key 打过去，401）：
    /// ```json
    /// { "type": "error",
    ///   "error": { "type": "authorized_error",
    ///              "message": "login fail: … (1004)",
    ///              "http_code": "401" },
    ///   "request_id": "075d…" }
    /// ```
    ///
    /// ⚠️ **没有 `base_resp`**。只读 `base_resp` 的那套（`from(httpStatus:statusCode:message:)`）
    ///    在这条路径上会退化成"一句 `HTTP 401`" —— 用户的下一步动作（换 key？充值？改提示词？）
    ///    全靠这行 message 指出来。所以两个形状都要能读，别只认老的那个。
    /// ⚠️ 内部码藏在 **message 的尾巴**（`… (1004)`），不是独立字段 ⇒ 必须从串里抠。
    static func apiError(_ data: Data) -> (code: Int?, message: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        let message = err["message"] as? String
        let explicit = (err["code"] as? String).flatMap { Int($0) }
        return (explicit ?? message.flatMap(trailingCode), message)
    }

    /// 从 `"… (1004)"` 的尾巴上取内部错误码。没有括号或不是数字 ⇒ nil。
    static func trailingCode(_ text: String) -> Int? {
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        return Int(text[text.index(after: open)..<text.index(before: text.endIndex)])
    }

    // MARK: - 语音识别

    /// 语音 → 文本。**成功判据是两件事**：`status_code == 0` **且**文字非空（文档 §07）。
    ///
    /// 失败一律抛 `MMError`，由 `SpeechFailure.recognition` 包一层给界面 —— 这里不碰 UI。
    static func transcribe(audio: Data, language: ASRLanguage) async throws -> String {
        let made = request(.transcribe)
        guard case .success(var req) = made else {
            if case .failure(let e) = made { throw e }
            throw MMError.invalidKey
        }
        let boundary = "mangox-" + UUID().uuidString
        req.setValue("multipart/form-data; boundary=\(boundary)",
                     forHTTPHeaderField: "Content-Type")
        // ⚠️ 语种走 **HTTP header（BCP-47）**：塞进 multipart 表单会静默无效
        //    （实测：不报错，只是不生效）。`.auto` 就**不传**，让服务端自己判断。
        if let lang = language.headerValue {
            req.setValue(lang, forHTTPHeaderField: "language")
        }
        req.httpBody = multipartBody(
            boundary: boundary,
            fields: [("model", asrModel)],
            fileField: "file",
            fileName: "speech.m4a",
            mimeType: "audio/m4a",
            fileData: audio)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw MMError.transport(error.localizedDescription)
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let base = baseResp(data)
        if let err = MMError.from(httpStatus: http, statusCode: base?.statusCode, message: base?.message) {
            throw err
        }
        guard let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // 成功了但没文字 —— 把原始响应的头 200 字节带上，下次一眼看出是字段名不对还是真空。
            let raw = String(data: data.prefix(200), encoding: .utf8) ?? "\(data.count) bytes"
            throw MMError.badPayload(raw)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// multipart 体。**字段序固定**（先 `model` 后 `file`）—— 顺序固定的好处是冒烟能逐字节断言，
    /// 而随机边界会让"内容对不对"变成"看出两次是否相同"。
    ///
    /// ⚠️ 换行必须是 `\r\n`（RFC 7578）。用 `\n` 很多服务端也收，但那是在赌。
    static func multipartBody(boundary: String,
                              fields: [(name: String, value: String)],
                              fileField: String,
                              fileName: String,
                              mimeType: String,
                              fileData: Data) -> Data {
        var body = Data()
        func line(_ s: String) { body.append(Data(s.utf8)) }
        for f in fields {
            line("--\(boundary)\r\n")
            line("Content-Disposition: form-data; name=\"\(f.name)\"\r\n\r\n")
            line("\(f.value)\r\n")
        }
        line("--\(boundary)\r\n")
        line("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\r\n")
        line("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        line("\r\n--\(boundary)--\r\n")
        return body
    }
}
