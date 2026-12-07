//
//  AppAppearance.swift
//  P10.7: 主题外观三态 (跟随系统 / 浅色 / 深色)。
//
//  为什么从 mangoxApp.swift 外移: 那个文件含 @main, 不参与冒烟编译 (scripts/smoke/run.sh
//  显式排除它), 于是原先靠 scripts/smoke/smokeStubs.swift 复制一份同名类 —— 两处定义是
//  漂移源 (改一处忘另一处 → 冒烟验的行为与 App 真实行为不一致)。外移后单一来源, stub 删除。
//

import AppKit
import SwiftUI

/// 外观四态。
///
/// rawValue 沿用旧的 "light" / "dark" 字面值 —— 老用户 UserDefaults 里的值直接可读, 无需迁移。
/// 2026-12-04 加 `eva`（boss 指定）：**它同时是"第四档外观"和"一套主题"** ——
/// 选它就是深色 + 初号机紫那套面/字（`CodexTheme.Eva`）。不做成"主题 × 外观"两个维度:
/// 跨维度的组合要每一套主题都配亮/暗两份，而 EVA 本来只有暗色语言。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case eva

    var id: String { rawValue }

    /// `nil` = 跟随系统 (`NSApp.appearance = nil` 即交回系统决定)。
    /// `.eva` 落在 `darkAqua`：它**自带深色**，不跟随系统也不允许配浅色。
    var nsAppearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light:  return .aqua
        case .dark:   return .darkAqua
        case .eva:    return .darkAqua
        }
    }

    /// 显示名。走 `L()` 查词表 —— 域层 `String` 计算属性不吃 `\.environment(\.locale)`,
    /// 必须显式取词; 语言切换后由 SettingsView 的 `@ObservedObject appearance` 触发重绘。
    var label: String {
        switch self {
        case .system: return L("跟随系统")
        case .light:  return L("浅色")
        case .dark:   return L("深色")
        // 专名，不译 —— 但**仍要进词表**（英文也是 "EVA"），否则 `gen_strings --check` 报未翻译。
        case .eva:    return L("EVA")
        }
    }

    /// 存值解析: 缺失 / 未知值 → `.light`。
    /// 刻意与旧版"读不到就是 light"的行为一致 —— 升级不改变用户观感, 不把所有人突然翻成深色。
    static func resolve(_ stored: String?) -> AppAppearance {
        guard let stored, let value = AppAppearance(rawValue: stored) else { return .light }
        return value
    }

    /// 颜色定义那一侧的唯一读口（`CodexTheme` 是 enum，拿不到实例）。
    ///
    /// ⚠️ 为什么读单例而不是往视图里传环境：`CodexTheme.bgBase` 这类 token 在**几十个文件**
    ///    里被直接引用，没有一条环境注入链能覆盖到它们；而"当前是哪套皮肤"本来就是一个
    ///    进程级事实，不属于某一棵视图树。
    /// ⚠️ **只此一份**：放 `AppearanceModel` 上再留一个同名的是两处定义同一个事实，必然漂。
    static var isEVA: Bool { AppearanceModel.shared.current == .eva }
}

/// 主题外观单例: 写 UserDefaults 的同时立即应用到 NSApp,
/// 并通过 @Published 驱动设置页控件刷新 (@AppStorage 在 App struct 上不可靠)。
final class AppearanceModel: ObservableObject {
    static let shared = AppearanceModel()

    static let defaultsKey = "appAppearance"

    @Published var current: AppAppearance {
        didSet {
            UserDefaults.standard.set(current.rawValue, forKey: Self.defaultsKey)
            apply()
        }
    }

    private init() {
        current = .resolve(UserDefaults.standard.string(forKey: Self.defaultsKey))
    }

    /// 启动 / 切换时应用外观。`.system` 走 `nil`, 其余按名解析。
    ///
    /// ⚠️ 深色 → EVA 两档都落在 `darkAqua`：`NSApp.appearance` 不变，AppKit 那边**一次重画都不会发**。
    ///    所以换皮肤不能只靠这一步 —— 真正让整棵树换色的是 `ThemeRebuild`（`View.id` 强制重建）。
    func apply() {
        let target = current.nsAppearanceName
        NSApp.appearance = target.flatMap { NSAppearance(named: $0) }
    }
}

/// **换皮肤 = 换一整棵树**（2026-12-04，EVA 档落地配套）。
///
/// 为什么非要重建：`CodexTheme` 的 token 是**计算属性**，读到的是 `AppAppearance.isEVA` 那一刻的
/// `Color` 值 —— 它被烘进每一条视图的 `body` 里。而 SwiftUI 判断"要不要重跑子视图的 body"是
/// **按视图值的字节比较**：子视图若没有变化（`ChatView(store:)` 前后是同一个值），父层重跑它也不重跑。
/// 于是 `.dark` → `.eva` 只改了两张色卡，屏幕上大部分还是旧色（零信号 —— 编译过、断言全绿，
/// 只有出图才看得见，与 `HStack` 那条坑同族）。
///
/// ⚠️ 为什么不用"强制走一遍别的 appearance"来触发重画：动态色的 provider 结果按 appearance
///    **缓存**，深色/EVA 共用 `darkAqua` ⇒ 要么不重画、要么读到缓存里的旧值。`.id()` 是唯一
///    不依赖 AppKit 内部行为的那条路。
/// ⚠️ 代价明写：换皮肤会**重建它下面那一整棵子树**（重建 = `@State` 归零：展开态、草稿、滚动位）。
///    `@StateObject` / 领域模型在更外层，不受影响。换皮肤是设置页里的低频动作，这个代价换的是
///    "一定换得干净"，值。
/// ⚠️ 重建会**再走一遍 `onAppear`**（ContentView 那一段挂着键盘音监听 / 捕获热键 / mini 台挂接）——
///    几处安装都已幂等（`guard monitor == nil` / `guard window == nil` / `register` 先注销旧的），
///    新增安装动作时**必须照样幂等**，否则每换一次皮肤就多挂一个监听。
struct ThemeRebuild: ViewModifier {
    @ObservedObject private var appearance = AppearanceModel.shared

    func body(content: Content) -> some View {
        // key = **"是不是 EVA"**，而不是铺开成四档。
        //
        // ⚠️ 为什么不按 rawValue 分四档：浅色 ↔ 深色的 `NSApp.appearance` 本来就会变，AppKit 会
        //    替我们把动态色重解析一遍（P10.7 起一直这么工作）⇒ 那条路**不需要**重建，而重建会白
        //    丢一次 `@State`。只有"两档 appearance 相同、颜色却要换"的 EVA 边界需要 `.id()`。
        //    这样既补上了新缝，又没把老路径的代价抬高。
        content.id(appearance.current == .eva)
    }
}
