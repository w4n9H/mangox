//
//  SpeechInput.swift
//  P21 批 2: 语音输入 —— 录音 → 识别 → 文本，**整条链路封在这一个文件里**。
//
//  ── 为什么是"一个文件"而不是"一层抽象" ──────────────────────────────────────
//  现在只有 MiniMax 一个引擎，而原生 `Speech.framework` 完全没测（文档 §11）。所以**不预先
//  抽 protocol** —— 那会在只有一个实现的时候写出一层没人用的抽象。边界画在文件上：
//  换引擎 = 改这一个文件，调用点（`ChatComposer` / `SpeechButton`）一行不动。
//
//  ── 三件必须记住的事 ────────────────────────────────────────────────────────
//  ① **识别结果只填草稿，永不自动发送**。实测 12 句错 3 句，全在专名上，而且
//     `TiDB → tiktok` 不是错别字、是换了一个东西 —— 自动发送会让模型去查 tiktok
//     然后一本正经地告诉你查不到，用户把锅记在模型头上。
//  ② **录音不长期留**：识别成功即删；失败才留到重试成功或用户放弃（判据 §09 #09）。
//     但失败时**不许删** —— 删了就得重说一遍。
//  ③ **点一下开始，再点结束**。不用按住说话（长句会酸手）、不用 VAD（阈值在噪音里
//     会切掉最后半句，而且这个错误是静默的）。60 秒自动停，停了**不丢已说的**。
//
//  ── 冒烟怎么测它 ────────────────────────────────────────────────────────────
//  录音本身要麦克风，只能是真机；但**盘上那套判断**全做成纯函数：
//  权限三态映射 / 电平归一 / 计时文案 / 光标插入 / 文件回收。这些是出错会静默的地方。
//

import AVFoundation
import Combine
import Foundation

// MARK: - 失败（UI 只认这一种）

enum SpeechFailure: Error, Equatable {
    /// 系统里拒绝了麦克风。
    case permissionDenied
    /// 机器上根本没有输入设备。
    case noInputDevice
    /// 识别链路上的失败（网络 / key / 服务端码）。
    case recognition(MMError)
    /// 识别"成功"了但没有文字 —— 最容易被当成 bug 的一种。
    case emptyText

    /// ⚠️ 计算属性：`L()` 是运行时取词，冻结在 `static let` 里切语言就不生效。
    var face: (title: String, detail: String, needsSettings: Bool, canRetry: Bool) {
        switch self {
        case .permissionDenied:
            return (L("MangoX 需要麦克风才能听你说话"),
                    L("去「系统设置 → 隐私与安全性 → 麦克风」里勾上 MangoX"),
                    true, false)
        case .noInputDevice:
            return (L("没有可用的麦克风"), L("插一个，或者在系统设置里选一个输入设备"), false, false)
        case .recognition(let e):
            return (e.face.title, e.face.detail, e.face.action == .openSettings, e.isRetryable)
        case .emptyText:
            return (L("没听清，再说一次？"), L("这段录音还在，可以直接重试"), false, true)
        }
    }
}

// MARK: - 录音 + 识别

@MainActor
final class SpeechInput: ObservableObject {

    static let shared = SpeechInput()

    enum State: Equatable {
        case idle
        case recording
        case transcribing
        case failed(SpeechFailure)
    }

    /// 产品上限 60 秒。判据不是接口（允许 500 秒），是**意图**：超过一分钟的语音不是
    /// "输入一句话"，是"录一段内容" —— 那个该走文件转写，不该占着输入框。
    /// `nonisolated`：`clockText` 这类纯函数要用它，而纯函数不该被拖进 MainActor
    /// （Swift 6 模式下那会直接变成错误，不只是告警）。
    nonisolated static let maxSeconds: TimeInterval = 60

    @Published private(set) var state: State = .idle
    /// 电平 0…1（喂给那条电平条 —— 它是"真的在收声"的证据，不是装饰）。
    @Published private(set) var level: CGFloat = 0
    @Published private(set) var elapsed: TimeInterval = 0

    /// 上次识别是不是被 60 秒上限掐断的 —— 结果文本后面要跟一句"后面的没录上"。
    private(set) var truncated = false

    // ── 录音根：**进程级**可换（与 `ImagePipeline.attachmentsRootOverride` 同一条纪律）。
    //    不换的话，冒烟会往真实目录写录音，而且零红灯。
    nonisolated(unsafe) static var rootOverride: URL?

    static var root: URL {
        rootOverride ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("mangox-speech", isDirectory: true)
    }

    private var recorder: AVAudioRecorder?
    private var ticker: Task<Void, Never>?
    private var startedAt: Date?
    /// 当前那段音频。**失败后留着**，`retry()` 用它 —— 这是"重试不该要求重说"的全部实现。
    private var currentFile: URL?

    private init() {}

    // MARK: - 权限

    enum Permission: Equatable { case granted, denied, undetermined }

    /// 三态映射做成纯函数：`AVAuthorizationStatus` 有四个值，我们只关心三种，
    /// 而 `.restricted` 归到 `.denied`（对用户而言结果一样：用不了，且不是他能改的）。
    nonisolated static func permission(from status: AVAuthorizationStatus) -> Permission {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    nonisolated static var permissionNow: Permission {
        permission(from: AVCaptureDevice.authorizationStatus(for: .audio))
    }

    /// 没有输入设备时**按钮该置灰**，而不是点了才报错（那次点击是白骗的）。
    nonisolated static var hasInputDevice: Bool { AVCaptureDevice.default(for: .audio) != nil }

    // MARK: - 开始

    func start() async throws {
        guard state != .recording, state != .transcribing else { return }
        // 每次重新开始都丢上一段的残留 —— 用户按了麦克风就是"从头来"。
        discardAudio()
        state = .idle
        truncated = false

        guard Self.hasInputDevice else { throw SpeechFailure.noInputDevice }
        try await ensurePermission()

        let dir = Self.root
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("speech-\(UUID().uuidString.prefix(8)).m4a")

        // 16 kHz 单声道 AAC：语音识别够用、60 秒约 240 KB。
        // ⚠️ 采样率没有真机验证过（文档 §11）；若某天编码器拒了这个组合，先看这里。
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.isMeteringEnabled = true
        guard rec.record() else { throw SpeechFailure.noInputDevice }

        recorder = rec
        currentFile = url
        startedAt = Date()
        elapsed = 0
        level = 0
        state = .recording
        startTicking()
    }

    private func ensurePermission() async throws {
        switch Self.permissionNow {
        case .granted: return
        case .denied: throw SpeechFailure.permissionDenied
        case .undetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if !ok { throw SpeechFailure.permissionDenied }
        }
    }

    // MARK: - 计时 / 电平 / 自动停

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)   // 0.1 s：电平条要跟上声音
                guard let self, self.state == .recording else { return }
                self.tick()
                if self.elapsed >= Self.maxSeconds {
                    self.truncated = true
                    // 到点自动停 —— **不丢已说的**：走正常 stop 路径去识别。
                    Task { await self.autoStop() }
                    return
                }
            }
        }
    }

    /// 一次采样：刷电平、刷计时。
    private func tick() {
        guard let rec = recorder, let started = startedAt else { return }
        rec.updateMeters()
        level = Self.meterLevel(fromAveragePower: Double(rec.averagePower(forChannel: 0)))
        elapsed = min(Self.maxSeconds, Date().timeIntervalSince(started))
    }

    /// `averagePower` 是 -160…0 dB。映射成 0…1 再夹紧 —— 低于 -50 dB 当静音（人的耳朵也是）。
    nonisolated static func meterLevel(fromAveragePower db: Double) -> CGFloat {
        let floor = -50.0
        if db <= floor { return 0 }
        if db >= 0 { return 1 }
        return CGFloat((db - floor) / (0 - floor))
    }

    /// 界面上那行「正在听… 0:07 / 1:00」。
    nonisolated static func clockText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d / %d:%02d", s / 60, s % 60,
                      Int(maxSeconds) / 60, Int(maxSeconds) % 60)
    }

    // MARK: - 停止 + 识别

    private func autoStop() async {
        _ = try? await stop()
    }

    /// 停录音并识别。成功 ⇒ 删音频、回 `.idle`、返回文本；失败 ⇒ 音频留着、进 `.failed`。
    @discardableResult
    func stop() async throws -> Transcription {
        guard state == .recording else { throw SpeechFailure.emptyText }
        ticker?.cancel()
        ticker = nil
        recorder?.stop()
        recorder = nil
        state = .transcribing
        return try await transcribeCurrent()
    }

    /// 用**留下来的那段音频**重试。没有留存 ⇒ 当作"没听清"，让人重说。
    @discardableResult
    func retry() async throws -> Transcription {
        guard currentFile != nil else {
            state = .failed(.emptyText)
            throw SpeechFailure.emptyText
        }
        state = .transcribing
        return try await transcribeCurrent()
    }

    private func transcribeCurrent() async throws -> Transcription {
        guard let file = currentFile else {
            state = .failed(.emptyText)
            throw SpeechFailure.emptyText
        }
        let language = MiniMaxSettings.shared.asrLanguage
        do {
            let data = try Data(contentsOf: file)
            let text = try await MiniMaxClient.transcribe(audio: data, language: language)
            // 成功才删 —— 这是 §09 #09 那条判据的全部代码。
            discardAudio()
            state = .idle
            return Transcription(text: text, truncated: truncated)
        } catch let e as MMError {
            state = .failed(.recognition(e))
            throw SpeechFailure.recognition(e)
        } catch {
            let mm = MMError.badPayload(error.localizedDescription)
            state = .failed(.recognition(mm))
            throw SpeechFailure.recognition(mm)
        }
    }

    /// 放弃：删音频、回空闲。**用户主动放弃**才走这条（点第二次是"停止并识别"，不是取消）。
    func cancel() {
        ticker?.cancel()
        ticker = nil
        recorder?.stop()
        recorder = nil
        discardAudio()
        level = 0
        elapsed = 0
        truncated = false
        state = .idle
    }

    func clearFailure() {
        if case .failed = state { state = .idle }
    }

    private func discardAudio() {
        if let f = currentFile { try? FileManager.default.removeItem(at: f) }
        currentFile = nil
    }
}

// MARK: - 一次识别的结果

struct Transcription: Equatable {
    let text: String
    /// 被 60 秒上限掐断 ⇒ 界面上要补一句"后面的没录上"（不许静默截断）。
    let truncated: Bool
}

// MARK: - 光标插入（纯函数，可测）

enum TextInsertion {
    /// 把 `insert` 插到 `text` 的 UTF-16 `location`（有选区就替换掉选区），返回新文本与**新光标**。
    ///
    /// 为什么是 UTF-16：`NSTextView.selectedRange` 就是 UTF-16 口径。用 `String.Index` 换算
    /// 会在 emoji / 中文上多一层容易算错的东西，而这里没有那个必要。
    /// 越界的 location 夹到末尾 —— 输入框刚被清空时光标位置可能比文本长（真实出现过的顺序）。
    static func insert(_ insert: String, into text: String, at location: Int, length: Int = 0)
        -> (text: String, cursor: Int) {
        let ns = text as NSString
        let len = ns.length
        let loc = min(max(0, location), len)
        let sel = min(max(0, length), len - loc)
        let combined = ns.replacingCharacters(in: NSRange(location: loc, length: sel), with: insert)
        return (combined, loc + (insert as NSString).length)
    }
}
