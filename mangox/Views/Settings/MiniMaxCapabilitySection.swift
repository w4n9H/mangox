//
//  MiniMaxCapabilitySection.swift
//  P21 批 1: 「设置 → 音频」里的 MiniMax 能力段（2026-11-30）。
//
//  ── 这一段的头等任务不是配置，是**说清服务是谁提供的** ──────────────────────────
//  语音识别和图像生成都不是本地跑的 —— 是 MiniMax。用户在这里填一把**外部服务**的 key，
//  如果他以为这是 App 自带的离线能力，那他对"录音去了哪"的默认假设就是错的。
//  错误假设不会报错，只会在某天变成一次惊讶。所以「服务由 MiniMax 提供」写四处：
//  ① 段标题下（这一页是什么）② key 框下（这串东西存哪）③ 每个开关开启后（什么数据离机）
//  ④ 出图卡的档位小字（这张谁画的，在 `ImageCard` 那侧）。
//
//  ── 为什么是常驻一行，不是"首次弹窗同意" ────────────────────────────────────
//  弹窗会被点掉、事后不可复查、还会在错的时候出现（第一次开生图却问录音）。
//  常驻行跟着**开关**走：开关关了那行就消失，因为它描述的外发已经不存在了。
//
//  ── 分类名还是「音频」────────────────────────────────────────────────────────
//  生图不在"音频"范畴里，但两件事共用一把 key ⇒ 挤在一屏里改 key 和调档位是同一个念头。
//  可发现性靠**页内标题带"图像"二字**解决，不动左列分类名（那是肌肉记忆，改名连带词表 key）。
//

import SwiftUI

struct MiniMaxCapabilitySection: View {

    @ObservedObject private var mm = MiniMaxSettings.shared

    /// 输入框里还没保存的那把 key。**不展示已存的 key** —— 钥匙串里的东西不该回显到屏幕。
    @State private var keyInput = ""
    @State private var saveError: String?

    private static let keyURL = URL(string: "https://platform.minimaxi.com/")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {

            // ── 段标题 + 来源说明（不随开关消失：它解释的是这一页是什么）─────────
            VStack(alignment: .leading, spacing: 4) {
                Text("MiniMax 能力")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CodexTheme.textPrimary)
                Text("语音识别与图像生成由 MiniMax 提供，需要你自己的 API key")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Link("获取 key：platform.minimaxi.com", destination: Self.keyURL)
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.accent)
            }

            Divider().overlay(CodexTheme.divider)

            // ── Key ────────────────────────────────────────────────────────────
            settingRow(title: "MiniMax 密钥",
                       detail: "语音识别与生图共用这一把。它和「模型」页那把是分开的两把 —— 失效原因、计费口径、轮换周期都不一样") {
                HStack(spacing: 8) {
                    SecureField("密钥（sk-…）", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(CodexTheme.fontSmall)
                        .frame(width: 180)
                    Button(LK(mm.hasKey ? "替换" : "保存")) { saveKey() }
                        .fixedSize()
                        .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if mm.hasKey {
                        Button("清除") { clearKey() }
                            .fixedSize()
                    }
                }
            }

            HStack(spacing: 6) {
                Text(LK(mm.hasKey ? "已配置" : "未配置"))
                    .font(.system(size: 11))
                    .foregroundStyle(mm.hasKey ? CodexTheme.toolDone : CodexTheme.textMuted)
                Text("只存在本机钥匙串，不进配置文件、不进备份")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textMuted)
                Spacer(minLength: 0)
            }

            if let saveError {
                Text(saveError)
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.toolError)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(CodexTheme.divider)

            // ── 语音输入 ────────────────────────────────────────────────────────
            settingRow(title: "语音输入",
                       detail: "输入框里多一个麦克风：点一下开始、再点结束，识别结果插进光标处，不自动发送") {
                Toggle("", isOn: $mm.asrEnabled).labelsHidden()
            }

            if mm.asrEnabled {
                if !mm.hasKey {
                    Text("先填上面的 key —— 没 key 时麦克风按钮是灰的")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.textMuted)
                } else {
                    Text("点麦克风时，这段录音会发到 MiniMax 识别，识别完即删")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.textMuted)
                }
                settingRow(title: "识别语言",
                           detail: "自动检测能处理中英混说；把语种钉住，短句更稳") {
                    Picker("", selection: $mm.asrLanguage) {
                        ForEach(ASRLanguage.allCases) { lang in
                            Text(lang.label).tag(lang)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }

            Divider().overlay(CodexTheme.divider)

            // ── 图像生成 ────────────────────────────────────────────────────────
            settingRow(title: "图像生成",
                       detail: "模型自己判断该画的时候调一次工具，一次一张。关掉之后它连这个工具都看不到") {
                Toggle("", isOn: $mm.imageEnabled).labelsHidden()
            }

            if mm.imageEnabled {
                // ⚠️ 这个下拉在批 5 被删过、批 6 加回来。删的理由当时是"H3 已下线、只剩一档"，
                //    而那个前提是假的（见 `ImageQuality` 文件头）。**两档是真实存在的两个接口**，
                //    不是一个模型的两个名字 —— 所以它必须能选。
                // ⚠️ 默认是「最好」（H3，0.143 元/张）：单价是「最快」的 5.7 倍，但质量差距是
                //    老板亲口确认的。默认给质量，省钱的选项摆在同一行。
                settingRow(title: "生图档位",
                           detail: "「最好」画得更细，慢一些也贵一些；「最快」适合先看构图") {
                    Picker("", selection: $mm.imageQuality) {
                        ForEach(ImageQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                // 价钱仍然要说：这是"花钱的能力"，用户有权在打开它之前看到单价。
                // ⚠️ 价格**不写进这句文案**，而是取 `priceNote`（它自己走 `L()`）——
                //    否则这里就成了价钱的第二个源头，改价必漏一处。
                VStack(alignment: .leading, spacing: 2) {
                    Text(LK("模型调这个工具时，提示词会发到 MiniMax，每张"))
                    Text(mm.imageQuality.priceNote)
                }
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .settingsCard()
        .onAppear { mm.refreshHasKey() }
    }

    // MARK: - key 存取

    private func saveKey() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try SecretVault.set(trimmed, SecretVault.capabilityKey(MiniMaxClient.providerID))
            keyInput = ""
            saveError = nil
            mm.refreshHasKey()
        } catch {
            // 钥匙串写失败是**真的**失败（拒绝授权 / 条目被锁），不能静默吞掉。
            saveError = L("存不进钥匙串：") + error.localizedDescription
            mm.refreshHasKey()
        }
    }

    private func clearKey() {
        do {
            try SecretVault.set(nil, SecretVault.capabilityKey(MiniMaxClient.providerID))
            saveError = nil
        } catch {
            saveError = L("清不掉：") + error.localizedDescription
        }
        mm.refreshHasKey()
    }
}
