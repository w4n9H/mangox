//
//  SettingsRow.swift
//  P21 批 1: 设置页的「标题 + 说明 + 右侧控件」行（2026-11-30 从 `SettingsView` 抽出来）。
//
//  ── 为什么抽 ────────────────────────────────────────────────────────────────
//  `MiniMaxCapabilitySection` 是独立文件，而 `settingRow` 原来是 `SettingsView` 的
//  `private` 方法（Swift 的 private 是**文件**作用域）⇒ 拿不到。两条路：复制一份行度量，
//  或者把行本身抽出来。**复制一份就是第二套字号/间距**，改一处必然漏一处 —— 所以抽。
//
//  行为与本文件抽走之前逐字一致（字号 13 / 11、间距 3、control 右对齐）。
//

import SwiftUI

struct SettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CodexTheme.textPrimary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

extension View {
    /// 用法与原 `SettingsView.settingRow` 一字不差 —— 调用点不用改。
    func settingRow<Control: View>(title: LocalizedStringKey,
                                   detail: LocalizedStringKey,
                                   @ViewBuilder control: @escaping () -> Control) -> some View {
        SettingsRow(title: title, detail: detail, control: control)
    }
}
