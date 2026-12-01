//
//  MiniMaxImage.swift
//  P21 批 3 建 / 批 6 拆成「两个接口」（2026-12-01）。
//
//  ── 这里有一个必须记住的事实：档位 = 接口，不是"换个模型名" ────────────────────
//  MiniMax 的生图有**两套互不兼容的接口**，档位决定走哪一套（`ImageQuality.Wire`）：
//
//    · `best` → `POST /v1/images/generations`（复数），`MiniMax-H3-Image`
//        请求体：`size` 或 `aspect_ratio` + `area`（1K/2K/4K），`response_format` 取
//                `url` / `b64_json`；正文里的 base64 在 `data[].b64_json`（对象数组）。
//        错误体：真 HTTP 码（401/402/422/500），**没有 `base_resp`**；单张失败在
//                `data[].error`，200 里也会夹着。
//    · `fast` → `POST /v1/image_generation`（单数），`image-01`
//        请求体：`aspect_ratio` 或 `width`/`height`（[512,2048]），`response_format` 取
//                `url` / `base64`；正文里的 base64 在 `data.image_base64[]`（字典里一个数组）。
//        错误体：HTTP 200 + `base_resp.status_code`。
//
//  ⚠️ **把 H3 的模型名发给单数那个口 ⇒ `2013 unsupported model: MiniMax-H3-Image`。**
//     这句话的意思是"这个口不认这个名"，不是"模型下线了"。我读错过一次，把整个 H3 档砍了。
//  ⚠️ **`area` 只有 H3 有**。往 image-01 那条路上传 `area:"1K"` 会被**静默忽略** ——
//     于是"封顶 1024×1024"其实是"我们从来没要过更大的"（image-01 能到 2048×2048）。
//
//  ── 三类假响应都不当成功（判据 §10 批 3 / 批 6）──────────────────────────────
//  ① 业务码非 0 / HTTP 非 2xx —— `MMError.from` 管（两套错误体现在都能读）；
//  ② base64 字段缺失 / 空数组 / 空串，或那一项只带 `error` —— 这里管；
//  ③ base64 解出来不是图（常见于服务端把错误页塞进了那个字段）—— 这里管。
//  少认一条的表现都一样: 一条成功的工具回执 + 一张打不开的图，而模型以为画好了。
//
//  ── 尺寸固定 1:1 / 1K（H3）与默认 1:1（image-01）──────────────────────────────
//  没有把尺寸做成参数：它是一个"要花多少钱"的旋钮（4K 是 1K 的 3 倍价），而聊天里
//  九成是"画个示意图"。要更大就换档位/加档位，别偷偷把它塞成可选参数。
//  ⚠️ H3 关掉 prompt 增强（`disable_prompt_enhanced: true`）时**必须**给出
//     `aspect_ratio` 或 `size`，否则 400；`area` 不传时默认 **4K**（贵 3 倍）⇒ 必须显式传 1K。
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

    /// 会话内去重：键 = `sha256(prompt | model | sessionID)`。
    ///
    /// ⚠️ **跨会话不命中**（文档 §01 那条"不做跨会话缓存"）：跨会话命中会让人遇到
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
    ///
    /// ⚠️ 键里带模型名（不是档位 rawValue）：档位改名不该让缓存失效，**换模型必须失效** ——
    ///    否则会命中一批"上一代模型画的图"，而且键里没有它的痕迹，查都没法查。
    static func cacheKey(prompt: String, quality: ImageQuality, sessionID: UUID) -> String {
        // ⚠️ 用 `\u{1}` 当分隔符而不是 `|`：提示词里可以合法地出现 `|`
        //    （"a|b 两版并排"），那样 `("a", "b|c")` 与 `("a|b", "c")` 会撞成一个键。
        //    `\u{1}` 在 UTF-8 文本里不会出现 —— 它不是一个能打进输入框的字符。
        let raw = prompt + "\u{1}" + quality.modelName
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
    static func generate(prompt: String, quality: ImageQuality,
                         sessionID: UUID) async throws -> Result {
        let key = cacheKey(prompt: prompt, quality: quality, sessionID: sessionID)
        if let hit = cached(key) { return hit }

        let data = try await requestImage(prompt: prompt, quality: quality)
        let base64 = try extractBase64(data, quality: quality)
        let bytes = try decodeBase64(base64)
        // ⚠️ 解码成功不等于拿到图：服务端把错误页的 base64 塞进那个字段也过得了前一关。
        guard let image = NSImage(data: bytes),
              let rep = image.representations.first else {
            throw MMError.badPayload(L("回来的不是一张图") + " (\(bytes.count) bytes)")
        }

        // 落盘走 `ImagePipeline` —— 与粘贴的图、拖进来的图同一个根，共用缩略缓存与会话回收。
        // ⚠️ 扩展名跟**实际编码**走，不写死 png：`saveOriginal` 用不到它来解码，但大图
        //    sheet / 外部打开会用它猜类型，写错了就是"图能看但拖出去打不开"。
        //    H3 的默认输出格式是 jpeg，所以这一步真的会被用到（不是理论分支）。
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
        let made = MiniMaxClient.request(.generateImage(quality))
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
        // ⚠️ 两套错误体都要读。老口：HTTP 200 + `base_resp`。新口：真 HTTP 码 + `error.message`，
        //    没有 `base_resp` ⇒ 只读老形状的话，新口上任何失败都会退化成一句 `HTTP 401`。
        let base = MiniMaxClient.baseResp(data)
        let api = base == nil ? MiniMaxClient.apiError(data) : nil
        if let err = MMError.from(httpStatus: http,
                                  statusCode: base?.statusCode ?? api?.code,
                                  message: base?.message ?? api?.message) {
            throw err
        }
        return data
    }

    /// 请求体。**纯函数**（冒烟逐字段断言，不需要真发请求）。
    ///
    /// ⚠️ **`response_format` 在两条路上都是必须的，不是优化**（2026-12-01 实测踩过）：
    ///    不传它，服务端默认回**链接**（`url`，24 小时过期），而客户端只认 base64
    ///    ⇒ 抛"响应里没有图像字段"。更要命的是**那一刻图已经生成、已经计费了** ——
    ///    客户端把图丢掉，钱照付。
    /// ⚠️ 两个口的取值**不一样**：老口 `base64`，新口 `b64_json`。写错就是 400/2013。
    ///
    /// ⚠️ **老口不带 `area`**：那个字段只存在于 H3。传了不报错、只是被忽略 ——
    ///    而"传了没生效"比"报错"更难发现（它就是"封顶 1024"那场误会的来源）。
    ///    所以老口的体子只有三个键，**多一个都要在冒烟的封闭断言里红**。
    static func body(prompt: String, quality: ImageQuality) throws -> Data {
        var obj: [String: Any] = [:]
        switch quality.wire {
        case .h3:
            // `disable_prompt_enhanced: true` ⇒ 按用户原文画（模型写的提示词就是它想画的东西，
            // 不该被服务端改写一遍），顺带省掉增强产生的文本 token（¥15/百万，1K 省约四分钱）。
            // 代价：必须显式给比例，且 `area` 不传默认 4K（贵 3 倍）⇒ 两个都写上。
            obj = [
                "model": quality.modelName,
                "prompt": prompt,
                "response_format": "b64_json",
                "aspect_ratio": "1:1",
                "area": "1K",
                "disable_prompt_enhanced": true,
            ]
        case .image01:
            // ⚠️ 这里**曾经**多一个 `"area": "1K"` —— 那个口没有这个字段，它被静默忽略，
            //    于是输出恒是默认的 1:1 1024×1024。删掉它没有改变任何行为（一直是 1024），
            //    但删掉之后"我没要过更大的"这件事在代码里是看得见的。
            obj = [
                "model": quality.modelName,
                "prompt": prompt,
                "response_format": "base64",
            ]
        }
        return try JSONSerialization.data(withJSONObject: obj, options: [])
    }

    // MARK: - 解码

    /// 从响应体里挖出 base64 字符串。**两个口的形状完全不同**，各解各的。
    static func extractBase64(_ data: Data, quality: ImageQuality) throws -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MMError.badPayload(L("响应里没有图像字段") + " \u{00B7} " + head(data))
        }
        switch quality.wire {
        case .h3:        return try extractH3(obj, data)
        case .image01:   return try extractLegacy(obj, data)
        }
    }

    /// 新口：`data` 是**对象数组**，每张一项（`n` 张就有 `n` 项）。
    ///
    /// ```json
    /// { "data": [ { "b64_json": "<base64>", "size": "1024x1024", "revised_prompt": "…" },
    ///             { "error": { "code": "1027", "message": "…" } } ],
    ///   "output_format": "jpeg", "usage": { … }, "request_id": "…" }
    /// ```
    ///
    /// ⚠️ **只要有一张成功 HTTP 就是 200** ⇒ 失败项只能从 `data[].error` 认。
    ///    我们一次只要一张，所以第一项就是那张；但仍然按"逐项看"写，别假设它一定成功。
    private static func extractH3(_ obj: [String: Any], _ data: Data) throws -> String {
        guard let list = obj["data"] as? [[String: Any]], let first = list.first else {
            throw MMError.badPayload(L("响应里没有图像字段") + " \u{00B7} " + head(data))
        }
        if let err = first["error"] as? [String: Any] {
            // 这一项没画出来（多半是内容审核）。把服务端原话带出去 —— 用户要据此改描述。
            let code = (err["code"] as? String) ?? "?"
            let msg = (err["message"] as? String) ?? ""
            throw MMError.contentRejected(detail: code + " " + msg)
        }
        if first["b64_json"] == nil, first["url"] != nil {
            // 同老口那条：拿到链接说明 `response_format` 没生效，而图已经画完、已经计费。
            throw MMError.badPayload(L("服务端回的是链接不是图") + " \u{00B7} " + head(data))
        }
        guard let b64 = first["b64_json"] as? String, !b64.isEmpty else {
            throw MMError.badPayload(L("响应里没有图像字段") + " \u{00B7} " + head(data))
        }
        return b64
    }

    /// 老口：`data` 是**字典**，base64 在 `data.image_base64[]`。
    ///
    /// ```json
    /// { "data": { "image_base64": ["<base64>"] }, "base_resp": { … } }
    /// ```
    /// ⚠️ `image_base64` 是**数组**（一次一张时只有一个元素）。历史版本的 `image-01`
    /// 会把多张拼在一个字符串里用逗号分隔 ⇒ 先取第一个元素，再按逗号切第一段。
    /// base64 标准字母表里没有逗号，所以切它是安全的。
    private static func extractLegacy(_ obj: [String: Any], _ data: Data) throws -> String {
        guard let dataObj = obj["data"] as? [String: Any] else {
            throw MMError.badPayload(L("响应里没有图像字段") + " \u{00B7} " + head(data))
        }
        // ⚠️ 服务端**默认**回 `image_urls`（一串带签名的链接）。拿到它就说明
        //    `response_format` 没生效 —— 而那一刻图已经画完、已经计费，这里只能丢掉。
        //    这句话必须把这两种失败分开说：否则下次又在"字段名写错"和"请求没生效"之间猜一遍。
        if dataObj["image_urls"] != nil {
            throw MMError.badPayload(L("服务端回的是链接不是图") + " \u{00B7} " + head(data))
        }
        guard let list = dataObj["image_base64"] as? [Any],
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

    /// 按**魔数**认扩展名。认不出就 png。
    ///
    /// ⚠️ 这不是"以防万一"：H3 的默认 `output_format` 是 **jpeg**，所以 jpg 那一条
    ///    是常态分支。写死 png 的表现是"图能看，但拖出去别的 App 打不开"。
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
