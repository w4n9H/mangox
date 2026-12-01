//
//  MiniMaxImage.swift
//  P21 批 3: 生图 —— 一次 POST、一次解码、一次落盘（2026-12-01）。
//
//  ── 请求体为什么这么素 ──────────────────────────────────────────────────────
//  只传**实测过的**字段。文档 §02 那张表给出的是：
//    · `MiniMax-H3-Image` 默认 **1024 × 1024**（17.5–17.9 s）⇒ 什么尺寸参数都不用传；
//    · `image-01` 默认 **4096 × 4096**（13.2 s），压 `area:"1K"` +
//      `disable_prompt_enhanced:true` 之后 6.3 s ⇒ 这两个必须传，否则"最快"档最慢。
//  `n` / `aspect_ratio` / `response_format` **一个都不传**：`n` 在 H3 上没测过
//  （文档明写"不提供 n"），后两个没出现在实测里 —— 没测过的字段进请求体，等于
//  把一个未知错误面塞进唯一一条花钱的路径。
//
//  ── 三类假响应都不当成功（判据 §10 批 3）──────────────────────────────────
//  ① 业务码非 0（HTTP 200 也会）—— `MMError.from` 管；
//  ② `image_base64` 缺失 / 空数组 / 空串 —— 这里管；
//  ③ base64 解出来不是图（常见于服务端把错误页塞进了那个字段）—— 这里管。
//  少认一条的表现都一样: 一条成功的工具回执 + 一张打不开的图，而模型以为画好了。
//

import Foundation
import AppKit
import CryptoKit

enum MiniMaxImage {

    /// 一次生成的结果。`summaryLine` 是**模型看到的那句话** —— 图本身不经手模型。
    struct Result {
        let path: String
        let width: Int
        let height: Int
        let byteSize: Int

        /// 回给模型的回执。
        ///
        /// ⚠️ **走 `L()`**，不是硬编码英文。这里原本写的是 `"Saved image: \(path) …"`，
        ///    被 `scan_english` 判红 —— 而那道门的判据是对的：`return "…"` 正是"作者把它当
        ///    界面文案用"的形态，门无法区分"给你看的"和"给模型看的"。与其给它开豁免，
        ///    不如让它真的可翻译：中文模式下模型读中文，英文模式读英文，两种它都懂。
        /// ⚠️ **不带文件大小**：`"%.1f MB"` 那种串既不在词表里也过不了英文门，
        ///    而模型拿到路径本来就能自己 `read` 出大小 —— 为一个可有可无的数字
        ///    去开一条豁免，是把门造松的典型做法。大小留给卡（`byteSize` 字段还在）。
        var summaryLine: String {
            L("图已存好") + " · " + path + " · \(width)×\(height)"
        }
    }

    // MARK: - 缓存

    /// 会话内去重：键 = `sha256(prompt | quality | model)` + sessionID。
    ///
    /// ⚠️ **跨会话不命中**（文档 §04 那条"不做跨会话缓存"）：跨会话命中会让人遇到
    /// "我明明没生成过这张图"—— 那比多花一毛四更糟。
    /// ⚠️ 只存**成功**的结果；失败不进缓存，否则一次网络抖动会让这个提示词在这个会话里
    /// 永远画不出来。
    /// ⚠️ 缓存的是"路径"不是"图" —— 文件真在磁盘上，缓存只是省掉一次花钱的往返。
    /// 文件被会话回收删掉之后，这里会返回一个死路径；但那时 `img view` 卡本来也不显示，
    /// 而下一次同一个提示词的调用会命中一条打不开的路径 —— 所以 `generate` 命中后要
    /// 验一次文件存在，不存在就当没命中。
    private static let cacheLock = NSLock()
    private static var cache: [String: Result] = [:]

    /// 缓存键。**纯函数**，冒烟要能对"同参同键、差一字段不同键"变红。
    static func cacheKey(prompt: String, quality: ImageQuality, sessionID: UUID) -> String {
        // ⚠️ 用 `\u{1}` 当分隔符而不是 `|`：提示词里可以合法地出现 `|`
        //    （"a|b 两版并排"），那样 `("a", "b|c")` 与 `("a|b", "c")` 会撞成一个键。
        //    `\u{1}` 在 UTF-8 文本里不会出现 —— 它不是一个能打进输入框的字符。
        let raw = prompt + "\u{1}" + quality.rawValue + "\u{1}" + quality.modelName
            + "\u{1}" + sessionID.uuidString
        return sha256Hex(Data(raw.utf8))
    }

    /// 清掉缓存（冒烟用：用例之间不清会互相命中原图，断言恒绿）。
    ///
    /// ⚠️ **没有**按会话清的方法，这是有意的：键是 sha256，从哈希里看不出它属于哪个会话
    /// （要按会话清就得把 sessionID 也存进 value，为省几十字节多存一份不值得）。
    /// 一个 `Result` 是四个字段，一个会话几十张图也就几十条 —— 让内存自己回收。
    /// 真需要清的时候，正确做法是给 `Result` 加 `sessionID` 字段再过滤。
    static func clearCacheForTesting() {
        cacheLock.lock()
        cache.removeAll()
        cacheLock.unlock()
    }

    // MARK: - 主流程

    /// 生成一张图并落盘。命中缓存直接返回，**不发请求**。
    static func generate(prompt: String, quality: ImageQuality, sessionID: UUID) async throws -> Result {
        let key = cacheKey(prompt: prompt, quality: quality, sessionID: sessionID)
        if let hit = cached(key) { return hit }

        let data = try await requestImage(prompt: prompt, quality: quality)
        let base64 = try extractBase64(data)
        let bytes = try decodeBase64(base64)
        // ⚠️ 解码成功不等于拿到图：服务端把错误页的 base64 塞进那个字段也过得了前一关。
        guard let image = NSImage(data: bytes),
              let rep = image.representations.first else {
            throw MMError.badPayload(L("回来的不是一张图") + " (\(bytes.count) bytes)")
        }

        // 落盘走 `ImagePipeline` —— 与粘贴的图、拖进来的图同一个根，共用缩略缓存与会话回收。
        // ⚠️ 扩展名跟**实际编码**走，不写死 png：`saveOriginal` 用不到它来解码，但大图
        //    sheet / 外部打开会用它猜类型，写错了就是"图能看但拖出去打不开"。
        let ext = Self.fileExtension(for: bytes) ?? "png"
        let saved = try ImagePipeline.saveOriginal(bytes, fileExtension: ext, sessionID: sessionID)
        let result = Result(path: saved.path,
                            width: rep.pixelsWide,
                            height: rep.pixelsHigh,
                            byteSize: saved.byteSize)

        store(result, for: key)
        return result
    }

    // MARK: - 请求

    private static func requestImage(prompt: String, quality: ImageQuality) async throws -> Data {
        let made = MiniMaxClient.request(.generateImage)
        guard case .success(var req) = made else {
            if case .failure(let e) = made { throw e }
            throw MMError.invalidKey
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try body(prompt: prompt, quality: quality)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await MiniMaxClient.session.data(for: req)
        } catch {
            throw MMError.transport(error.localizedDescription)
        }
        let http = (response as? HTTPURLResponse)?.statusCode ?? 0
        let base = MiniMaxClient.baseResp(data)
        if let err = MMError.from(httpStatus: http, statusCode: base?.statusCode, message: base?.message) {
            throw err
        }
        return data
    }

    /// 请求体。**纯函数**（冒烟逐字段断言，不需要真发请求）。
    ///
    /// 字段序不重要（JSON 对象），但**内容的取舍**是判据：
    /// `best` 只给模型名与提示词；`fast` 多两个**实测过**的压缩参数。
    static func body(prompt: String, quality: ImageQuality) throws -> Data {
        var obj: [String: Any] = [
            "model": quality.modelName,
            "prompt": prompt,
        ]
        if quality == .fast {
            // 实测: image-01 不压 area 就是 4096×4096 / 13.2 s；压完 1K / 6.3 s。
            obj["area"] = "1K"
            obj["disable_prompt_enhanced"] = true
        }
        return try JSONSerialization.data(withJSONObject: obj, options: [])
    }

    // MARK: - 解码

    /// 从响应体里挖出 base64 字符串。
    ///
    /// 形状（MiniMax 自己的接口，不是 OpenAI 兼容层）：
    /// ```json
    /// { "data": { "image_base64": ["<base64>"] }, "base_resp": { ... } }
    /// ```
    /// ⚠️ `image_base64` 是**数组**（一次一张时只有一个元素）。历史版本的 `image-01`
    /// 会把多张拼在一个字符串里用逗号分隔 ⇒ 先取第一个元素，再按逗号切第一段。
    /// base64 标准字母表里没有逗号，所以切它是安全的。
    static func extractBase64(_ data: Data) throws -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let list = dataObj["image_base64"] as? [Any],
              let first = list.first as? String else {
            throw MMError.badPayload(L("响应里没有图像字段") + " \u{00B7} " + head(data))
        }
        let one = first.split(separator: ",").first.map(String.init) ?? ""
        guard !one.isEmpty else {
            throw MMError.badPayload(L("图像字段是空的") + " \u{00B7} " + head(data))
        }
        return one
    }

    /// base64 → 字节。解不开就是坏响应（**不是**成功）。
    static func decodeBase64(_ raw: String) throws -> Data {
        // `.ignoreUnknownCharacters` 会静默吞掉非法字符，让"半截 base64"也能解出一段
        // 看着像图的垃圾 ⇒ 不给这个选项：要么整段合法，要么报错。
        guard let data = Data(base64Encoded: raw) else {
            throw MMError.badPayload(L("图像数据不是合法的 base64") + " (\(raw.count))")
        }
        guard !data.isEmpty else {
            throw MMError.badPayload(L("图像数据解码后是空的"))
        }
        return data
    }

    /// 报错时带上响应的前 200 字节 —— 下次一眼看出是字段名不对还是真空。
    ///
    /// ⚠️ 截断要退到 **UTF-8 字符边界**上：`prefix(200)` 切在一个三字节汉字的中间会让
    ///    `String(data:encoding:)` 返回 nil，于是诊断信息变成一句"900 bytes"，等于没带。
    ///    退最多 3 个字节（UTF-8 单字符最长 4 字节）必能落到边界上。
    static func head(_ data: Data) -> String {
        if let s = String(data: data.prefix(200), encoding: .utf8) { return s }
        if data.count > 200 {
            for back in 1 ... 3 {
                if let s = String(data: data.prefix(200 - back), encoding: .utf8) { return s }
            }
        }
        return "\(data.count) bytes"
    }

    /// 按**魔数**认扩展名。认不出就 png（H3 出一律 png，这是兜底不是猜测）。
    static func fileExtension(for data: Data) -> String? {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF]
        let webp: [UInt8] = [0x52, 0x49, 0x46, 0x46]   // "RIFF"（还需 WEBP 标记，这里只做粗分）
        if data.starts(with: png) { return "png" }
        if data.starts(with: jpeg) { return "jpg" }
        if data.starts(with: webp), data.count > 11,
           String(data: data[8..<12], encoding: .ascii) == "WEBP" { return "webp" }
        return "png"
    }

    // MARK: - 缓存读写

    /// 命中缓存前先验文件还在（见 `cache` 那条注释的第三个坑）。
    private static func cached(_ key: String) -> Result? {
        cacheLock.lock()
        let hit = cache[key]
        cacheLock.unlock()
        guard let hit else { return nil }
        guard FileManager.default.fileExists(atPath: hit.path) else {
            cacheLock.lock()
            cache[key] = nil
            cacheLock.unlock()
            return nil
        }
        return hit
    }

    /// 写入缓存。
    ///
    /// ⚠️ 单独抽出来不是为了好看：`NSLock.lock()` 在 **async 上下文**里是
    /// "unavailable from asynchronous contexts"（Swift 6 直接报错）。`generate` 是 async，
    /// 在那里裸写 `cacheLock.lock()` 能过编译但带告警 —— 而本项目的门禁是**零告警**。
    /// 收进同步函数，锁就从不在 async 上下文里求值了。
    private static func store(_ result: Result, for key: String) {
        cacheLock.lock()
        cache[key] = result
        cacheLock.unlock()
    }

    /// 冒烟要能清干净（否则用例之间互相命中原图，断言恒绿）。见 `clearCacheForTesting`。

    // MARK: - sha256

    /// 一个 sha256 十六进制串。
    ///
    /// ⚠️ 用 `CryptoKit`（**系统框架**）而不是自己写 —— 判据 15 管的是"引第三方包 /
    /// 起新进程"，系统框架不在其中（同 `AppKit` / `AVFoundation`）。
    /// 这里的输入是几十字节的提示词，`map` 逐字节格式化的开销可以忽略；别把这个写法
    /// 复用到几 MB 的数据上（那里才需要一次性字节缓冲）。
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
