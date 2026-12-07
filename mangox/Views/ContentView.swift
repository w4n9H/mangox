//
//  ContentView.swift
//  Two-column root (sidebar + chat) + optional workspace column (Work mode).
//  P4.2: mini 模式下主窗口整体变形为任务台 (Apple Music mini player 同款语义)。
//  Top chrome = native unified toolbar (transparent, 2026-09-09 用户拍板回滚:
//  自绘 header/毛玻璃/实色条三个替代方案均被否, 接受滚顶时内容穿透 pill 的原始行为)。
//

import SwiftUI

struct ContentView: View {
    @StateObject private var store = ChatStore()
    /// 启动页的开关 —— **恒 true**（2026-11-27 boss 定：每次冷启动都播，不再分"首次/版本变了"）。
    /// 想跳过一次：任意键鼠 / 右上角 `SKIP`，都是 0 帧消失。
    /// ⚠️ 初值必须是字面量而不能在 `onAppear` 里再决定：晚一帧就是"先看见主界面、
    ///    再被盖住"，闪一下。原先这里求 `BootGate.shouldPlay()`，那套 gate 已整层删除。
    @State private var showBoot = true

    var body: some View {
        Group {
            if store.miniMode {
                MiniBarWindowView(store: store)
            } else {
                mainLayout
            }
        }
        .background(CodexTheme.bgBase)
        .animation(CodexTheme.animMed, value: store.workspaceVisible)
        .onChange(of: store.miniMode) { _, mini in
            // 主窗口变形 = 主窗隐藏 + mini 台顶上 (SwiftUI AppKitWindow 的 size 无法程序性
            // 修改——[MiniResize] 排查实证——由 MiniWindowController 用独立 NSWindow 承载)
            DispatchQueue.main.async {
                if mini {
                    guard let win = NSApp.windows.first(where: {
                        !($0 is NSPanel) && $0.identifier?.rawValue != "miniTaskWindow" && $0.isVisible
                    }) else { return }
                    MiniWindowController.shared.show(from: win)
                } else {
                    MiniWindowController.shared.restore()
                }
            }
        }
        .onAppear {
            // P4.2: mini 台窗口挂接; P4.1: 开关已开时启动期请求通知授权
            // 开工作区那一下把窗口按缺口补宽 —— 让正文的可用宽不变（治标；理由与读数见
            // `WorkspaceWindowFit` 文件头）。挂在 **willSet** 上：要早于状态落地那一版布局。
            store.willSetWorkspaceVisible = { open in
                WorkspaceWindowFit.apply(open: open,
                                         chatIsMainArea: isChatMainArea,
                                         canUseWorkspace: store.canUseWorkspace,
                                         miniMode: store.miniMode)
            }
            MiniWindowController.shared.attach(store: store)
            QuickCaptureController.shared.install(store: store)   // P8-T27: 全局热键 + 捕获条
            // 声音（2026-11-27）：监听 keyDown/keyUp（开关关着时监听仍在，但一声不响——
            // 监听器只做记账，真播放由 `Sfx` 内部的开关判）。
            // ⚠️ 引擎放到 0.1s 之后起：音频 HAL 初始化要几十毫秒，卡在启动页第一帧前面就是白等。
            KeyboardSound.install()
            if SoundSettings.shared.keyEnabled || SoundSettings.shared.voiceEnabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { Sfx.shared.prepare() }
            }
            CompletionNotifier.shared.onOpen = { sid in
                store.selectConversation(sid)
                if store.miniMode { store.miniMode = false }   // 通知跳转 → 还原主窗口
                NSApp.activate(ignoringOtherApps: true)
            }
            // P19 S7: 助理结论通知 → **那条结论**（不是那场越来越长的日志会话）。
            // 落点由 `focusFinding` 决定: 打开定时页 + 把「要展开谁」记到 store 上,
            // 由 `ScheduledView` 自己消费 —— 视图此刻可能还没建, 不能在这里直接戳它的 @State。
            CompletionNotifier.shared.onOpenFinding = { fid in
                store.focusFinding(fid)
                if store.miniMode { store.miniMode = false }
                NSApp.activate(ignoringOtherApps: true)
            }
            if store.completionNotificationsEnabled {
                Task { await CompletionNotifier.shared.ensureAuthorization() }
            }
        }
        .toolbar {
            // P5.0.2 三段钉边 (v3 终态): .navigation 钉左 / .principal 居中 / .primaryAction 钉右。
            // 坑 (SO 72988380 实证): macOS 上存在 .principal 时 .primaryAction 会紧贴它而非钉右缘
            // —— 解法: 中间插一个只装 Spacer 的 ToolbarItem 撑开。
            ToolbarItem(placement: .navigation) {
                if store.miniMode {
                    // mini 台 chrome: 还原按钮 + 标题 (窗口拖动靠工具栏区; 向外扩 = 还原)
                    HStack {
                        Button(action: { store.miniMode = false }) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11))
                                .foregroundStyle(CodexTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help("还原主窗口")
                        Group {
                            if store.runningTurns.isEmpty {
                                Text("任务台")
                            } else {
                                Text("任务台 · \(store.runningTurns.count) 个在途")
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CodexTheme.textPrimary)
                    }
                } else {
                    HStack {
                        // 侧栏开关 (常驻, 双向 toggle —— toolbar 条件渲染不可靠)
                        Button(action: {
                            withAnimation(CodexTheme.animMed) { store.sidebarCollapsed.toggle() }
                        }) {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 11))
                                .foregroundStyle(store.sidebarCollapsed
                                                 ? CodexTheme.textSecondary
                                                 : CodexTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .help(LK(store.sidebarCollapsed ? "展开侧栏" : "收起侧栏"))

                        // P4.2: 最小化为任务台 (Apple Music mini player 同款; 向内收 = 缩小)
                        Button(action: { store.miniMode = true }) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11))
                                .foregroundStyle(CodexTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .help("最小化为任务台")

                        TopBarTitleControls(store: store)
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                // 胶囊居中 (mini 态无主区胶囊)
                if !store.miniMode {
                    TopBarCapsuleControls(store: store)
                }
            }
            ToolbarItem { Spacer() }   // 撑开: 把 Work 推到右缘 (否则紧贴 principal)
            // Work 独立钉在窗口右缘 (与胶囊解挤; mini 态无主区工具栏)
            ToolbarItem(placement: .primaryAction) {
                if !store.miniMode {
                    TopBarWorkButton(store: store)
                }
            }
        }
        // 启动页（`BootView`）。**盖在整棵树最外层** —— 它要罩住侧栏/正文/工作区，
        // 而不是某一列。窗口壳（红绿灯 + 工具栏）由 `BootChrome` 一起让开。
        .overlay {
            if showBoot, !store.miniMode {
                BootView(trace: store.boot) { showBoot = false }
            }
        }
        // 换皮肤 = 换一整棵树（见 `ThemeRebuild`；`.dark` → `.eva` 两档 appearance 相同，
        // AppKit 一次重画都不发，靠 `.id()` 才换得干净）。位置在 `@StateObject store` **之下**：
        // 重建的只是视图，会话与流式状态不动。
        .modifier(ThemeRebuild())
        // P14: 把当前窗口的 store 递给菜单命令 —— AppCommands 用 @FocusedValue(\.chatStore) 取它
        .focusedSceneValue(\.chatStore, store)
    }

    /// 正文此刻是不是主区 —— **只有聊天那条列有 680 上限**（`Tune.chatColumnWidth`），
    /// 也只有它需要为开面板补宽；知识 / 定时 / 插件面板与轨迹视图占了主区时补宽毫无意义。
    private var isChatMainArea: Bool {
        !store.showKnowledgePanel && !store.showScheduledPanel && !store.showTeamPanel
            && !store.showExtensionsPanel && store.capsuleMode == .chat
    }

    /// 主窗收缩下限的**宽** —— 按**当下状态**算，三档的账在 `Tune.windowMinWidth` 的注释里。
    ///
    /// 判据只有一条：正文列宽度一变，整条对话重新排版（1014 条消息 200~800ms），
    /// 所以下限 = 「正文列 776 不被挤窄」那条线 + 一点点留白（`windowMinGutter`，左右各一半）；
    /// 除此之外多一 pt 都是白送的空档。
    /// 屏宽是安全阀（小屏 + 开工作区时封顶），逻辑住在被门禁覆盖的那个纯函数里。
    private var minWidthFittingScreen: CGFloat {
        Tune.windowMinWidth(sidebarCollapsed: store.sidebarCollapsed,
                            workspaceVisible: store.workspaceVisible,
                            screenWidth: NSScreen.main?.visibleFrame.width ?? .infinity)
    }

    // MARK: - 主布局 (normal 形态)

    private var mainLayout: some View {
        HStack(spacing: 0) {
            if !store.sidebarCollapsed {
                SidebarView(store: store)
                    .frame(width: Tune.sidebarWidth)
                    .background(CodexTheme.bgSidebar)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Divider().overlay(CodexTheme.divider)
            // P3.7/P3.6/P3.11: 主区切换——知识 / 定时任务 / 插件 / 会话视图
            // (P14: 设置已移出主区, 成为独立窗口 ⇒ 不再参与这里的互斥)
            if store.showKnowledgePanel {
                KnowledgeView(store: store)
                    .frame(maxWidth: .infinity)
                    .background(CodexTheme.bgChat)
            } else if store.showScheduledPanel {
                ScheduledView(store: store)
                    .frame(maxWidth: .infinity)
                    .background(CodexTheme.bgChat)
            } else if store.showTeamPanel {
                // P20 P5: 助理团队页（一行泳道 + 名单 · 纯展示）。**不放定时页里当分段** ——
                // 它是"看"的版面，定时页是"建与改"的列表；合在一起会让
                // ScheduledView 变成"一个容器 + 两套布局"，而它的职责是"建与改"。
                TeamBoardView(store: store)
                    .frame(maxWidth: .infinity)
                    .background(CodexTheme.bgChat)
            } else if store.showExtensionsPanel {
                ExtensionsView(store: store)
                    .frame(maxWidth: .infinity)
                    .background(CodexTheme.bgChat)
            } else {
                // P5.0.2: 底档 = capsuleMode (Chat / 轨迹); Work 右列是独立开关 (下方 if)
                // P6.1.1: 主区底部挂状态栏 (4 项纯展示; Work 列/其他面板不挂)
                VStack(spacing: 0) {
                    if store.capsuleMode == .trajectory {
                        TrajectoryView(store: store)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(CodexTheme.contentPanel)
                    } else {
                        ChatView(store: store)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(CodexTheme.contentPanel)
                    }
                    BottomStatusBar(phase: store.runtimePhase,
                                    turnCount: store.currentTurnCount,
                                    stats: store.sessionStats,
                                    todayTokens: store.selectedConversationId
                                        .flatMap { store.turnTokensToday[$0] } ?? 0)
                }
                // P10.8b: 底档整块用**内容面** —— 这段是"正文坐的纸"，不是页面底。
                // 页面底 (bgChat) 只留给顶栏与面板最外圈；正文/轨迹/状态栏都在这层之上。
                .frame(maxWidth: .infinity)
                .background(CodexTheme.contentPanel)
            }
            if store.workspaceVisible {
                Divider().overlay(CodexTheme.divider)
                WorkspaceView(store: store)
                    .frame(width: Tune.workspaceWidth)
                    .background(CodexTheme.bgRight)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(minWidth: minWidthFittingScreen, minHeight: Tune.windowMinHeight)
        .animation(CodexTheme.animMed, value: store.sidebarCollapsed)
        .animation(CodexTheme.animMed, value: store.capsuleMode)
    }

    // MARK: - 主窗口尺寸切换 (P4.2)
    // 已由 MiniWindowController 承载 (独立 NSWindow): 此处仅保留高度共享计算。

    /// mini 台窗口高: 空态紧凑; 有任务 = chrome + 卡数 (上限 4 卡)。mini 窗口与内容同源。
    static func miniWindowHeight(cards: Int) -> CGFloat {
        cards == 0 ? Tune.miniWindowEmptyHeight
                   : Tune.miniWindowChrome + CGFloat(min(cards, 4)) * Tune.miniCardRowHeight
    }
}
