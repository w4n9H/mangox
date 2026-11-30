//
//  SpeechButton.swift
//  P21 批 2: 输入框右下那支麦克风 + 录音时的状态条（2026-11-30）。
//
//  ── 为什么按钮和状态条在同一个文件 ──────────────────────────────────────────
//  它们是同一件事的两半：按钮回答"点它会发生什么"，状态条回答"它现在在干什么"。
//  分成两个文件就会出现"按钮改了、状态条没跟上"这种只差半步的错。
//
//  ── 录音期间必须有**三样可见**的东西（文档 §04）──────────────────────────────
//  ① 按钮变红 + 换成停止图标；② 一条实时电平条（证明真的在收声，而不是权限没给）；
//  ③ 一行计时「正在听… 0:07 / 1:00」。三样都是"在录"的证据，缺一样都会让人再点一次 ——
//  而**再点一次是"停止并识别"，不是"重新开始"**。
//
//  ── 插入为什么先动 NSTextView 再改 draft ────────────────────────────────────
//  光标位置只有 `NSTextView` 知道（SwiftUI 的 `TextEditor` 不暴露 selection）。
//  所以顺序是：先按 UTF-16 区间改文本 + 设光标，再把结果同步给 `store.draft`。
//  反过来做（先改 draft）也能落字，但光标会停在**插入点**而不是插入文本末尾，
//  接着打字就插到识别结果中间了。
//

import AppKit
import SwiftUI

struct SpeechButton: View {

    @ObservedObject var store: ChatStore
    @ObservedObject private var speech = SpeechInput.shared
    @ObservedObject private var mm = MiniMaxSettings.shared

    var body: some View {
        Button(action: toggle) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(iconColor)
                .frame(width: Tune.sendButtonSize, height: Tune.sendButtonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(helpText)
    }

    // MARK: - 形态

    private var icon: String {
        switch speech.state {
        case .recording: return "stop.fill"
        case .transcribing: return "waveform"
        default: return "mic"
        }
    }

    private var iconColor: Color {
        switch speech.state {
        case .recording: return CodexTheme.toolError
        case .transcribing: return CodexTheme.accent
        default: return enabled ? CodexTheme.textSecondary : CodexTheme.textMuted
        }
    }

    /// 没 key / 没设备 ⇒ 置灰。**主动关掉开关则是整个按钮都不出现**（由 `ChatComposer` 判）——
    /// 两种"用不了"要分开表达：用户自己不要的别占位，还没配的得让他看见这儿本来有个按钮。
    private var enabled: Bool {
        if case .transcribing = speech.state { return false }
        if speech.state == .recording { return true }
        return MiniMaxClient.isConfigured && SpeechInput.hasInputDevice
    }

    private var helpText: String {
        if !MiniMaxClient.isConfigured { return L("先在「设置 → 音频」里填 MiniMax 的 key") }
        if !SpeechInput.hasInputDevice { return L("没有可用的麦克风") }
        switch speech.state {
        case .recording: return L("点一下结束并识别")
        case .transcribing: return L("正在识别…")
        default: return L("按住说话不行，点一下开始")
        }
    }

    // MARK: - 动作

    private func toggle() {
        switch speech.state {
        case .recording:
            stopAndInsert()
        case .transcribing:
            break
        case .failed:
            // 失败态下再点一次 = 重试（音频还留着，不用重说）。
            retryAndInsert()
        case .idle:
            Task {
                do { try await speech.start() }
                catch { /* 状态已在 `SpeechInput` 里落成 .failed，界面上会有话说 */ }
            }
        }
    }

    private func stopAndInsert() {
        Task {
            do {
                let t = try await speech.stop()
                SpeechInserter.insert(t.text, truncated: t.truncated, into: store)
            } catch { /* 同上：失败态由状态条呈现 */ }
        }
    }

    private func retryAndInsert() {
        Task {
            do {
                let t = try await speech.retry()
                SpeechInserter.insert(t.text, truncated: t.truncated, into: store)
            } catch {}
        }
    }
}

// MARK: - 录音 / 识别 / 失败 那一行

struct SpeechStatusBar: View {

    @ObservedObject var store: ChatStore
    @ObservedObject private var speech = SpeechInput.shared

    var body: some View {
        switch speech.state {
        case .idle:
            EmptyView()
        case .recording:
            HStack(spacing: 8) {
                levelBar
                // ⚠️ 文案与读数**分成两个 Text**：拼成一个 String 交出去会变成 verbatim，
                //    英文界面下「正在听…」永远不翻（`Text(String)` 不走词表）。
                HStack(spacing: 4) {
                    Text("正在听…")
                    Text(SpeechInput.clockText(speech.elapsed)).monospacedDigit()
                }
                .font(CodexTheme.fontMonoXs)
                .foregroundStyle(CodexTheme.textMuted)
                .fixedSize()
                Spacer(minLength: 0)
            }
        case .transcribing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在识别…")
                    .font(CodexTheme.fontTiny)
                    .foregroundStyle(CodexTheme.textMuted)
                Spacer(minLength: 0)
            }
        case .failed(let f):
            failureRow(f)
        }
    }

    /// 电平条：**不是装饰** —— 权限没给 / 设备选错时它一条都不动，那是唯一的即时证据。
    private var levelBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(CodexTheme.divider)
                Capsule()
                    .fill(CodexTheme.toolError)
                    .frame(width: max(2, geo.size.width * speech.level))
            }
        }
        .frame(width: 90, height: 4)
    }

    private func failureRow(_ f: SpeechFailure) -> some View {
        let face = f.face
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(CodexTheme.fontTiny)
                    .foregroundStyle(CodexTheme.toolError)
                    .fixedSize(horizontal: false, vertical: true)
                Text(face.detail)
                    .font(CodexTheme.fontTiny)
                    .foregroundStyle(CodexTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if face.canRetry {
                Button(LK("重试")) { retry() }
                    .font(CodexTheme.fontTiny)
                    .fixedSize()
            }
            if face.needsSettings {
                Button(LK("去设置")) { openMicSettings() }
                    .font(CodexTheme.fontTiny)
                    .fixedSize()
            }
            Button(LK("放弃")) { speech.cancel() }
                .font(CodexTheme.fontTiny)
                .fixedSize()
            Spacer(minLength: 0)
        }
    }

    private func retry() {
        Task {
            do {
                let t = try await speech.retry()
                SpeechInserter.insert(t.text, truncated: t.truncated, into: store)
            } catch {}
        }
    }

    private func openMicSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - 插入（先动 textView，再同步 draft）

@MainActor
enum SpeechInserter {

    static func insert(_ text: String, truncated: Bool, into store: ChatStore) {
        let payload = truncated
            ? text + L("（到 60 秒自动停了，后面的没录上）")
            : text
        guard let tv = ComposerAnchor.textView else {
            // 输入框还没建出来（极早期）⇒ 退化成追加。宁可追加，也不要把这段文字吞掉。
            store.draft += payload
            return
        }
        let sel = tv.selectedRange()
        let r = TextInsertion.insert(payload, into: tv.string, at: sel.location, length: sel.length)
        tv.string = r.text
        tv.setSelectedRange(NSRange(location: r.cursor, length: 0))
        tv.scrollRangeToVisible(NSRange(location: r.cursor, length: 0))
        tv.window?.makeFirstResponder(tv)
        // ⚠️ 直接改 `string` **不会**触发 `textDidChange`（那是用户输入那条路），
        //    所以必须手动把结果交回 SwiftUI —— 漏了这一行，界面上的输入框还是空的。
        store.draft = r.text
    }
}
