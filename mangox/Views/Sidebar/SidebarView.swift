//
//  SidebarView.swift
//  Codex-style rail: brand · nav items · nested projects · flat chats · footer.
//

import SwiftUI

struct SidebarView: View {
    /// P9.1e (#8): 仅动作入口, 不订阅 ChatStore —— 流式每 chunk 的 messages 变更不再重算侧栏。
    let store: ChatStore
    /// 数据源 = chats/projects 投影 (订阅域状态, 不含流式热路径)。
    @StateObject private var model: SidebarModel
    @State private var expandedProjects: Set<UUID> = []
    /// P14 (2026-10-10): 侧栏搜索串 —— 只过滤 Projects / Chats 两区,
    /// 导航项是**固定的应用入口**, 不是可搜索内容（底部那行「设置」同理）。
    @State private var query: String = ""
    // 删除会话二次确认 (两种粒度: 仅 db / db+pi 记忆文件)
    @State private var confirmDeleteTarget: ConversationItem?
    /// P15.9 定向 dream 的二次确认目标（点击「由此 Dream」时现场查出来的一份 `DreamPreview`）。
    /// **点了才算** —— 侧栏悬停/展开不碰这条查询（boss 2026-10-21 明确否掉"菜单标题带规模"）。
    @State private var dreamTarget: DreamPreview?

    /// P6.3.3 侧问选点（点击「由此侧问」时现场查出来的一份候选）。
    /// 与 `dreamTarget` 同一套节奏: **点了才查**，且默认选"整场"⇒ 老手感不变。
    @State private var sideChatPick: SideChatPick?

    init(store: ChatStore) {
        self.store = store
        _model = StateObject(wrappedValue: SidebarModel(store: store))
    }

    var body: some View {
        // 上下两段：**可滚的内容** + **钉在底部的设置行**。
        //
        // ⚠️ 设置必须在 `ScrollView` **外面**（2026-10-26 boss 定）：它是唯一一个开**独立窗口**
        //    的入口（`SettingsWindowController`，P14），而其余四项都是在主窗口里换面板。
        //    把它留在导航列表里 = 一个"看起来和邻居一样、行为却不一样"的行；会话一多，
        //    它还会被滚到看不见 —— 应用级入口不该跟着列表走。
        //    取舍：**钉底**而不是"放在滚动内容末尾"（后者滚上去就没了，等于没入口）。
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    brandHeader
                    searchField
                    navSection
                    if noMatches { noMatchNote }
                    projectsSection
                    chatsSection
                    taskSessionsSection
                }
                .padding(.horizontal, Tune.sidebarContentInset)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            settingsFooter
        }
        .background(CodexTheme.bgSidebar)
        .confirmationDialog("删除会话「\(confirmDeleteTarget?.title ?? "")」？",
                            isPresented: Binding(get: { confirmDeleteTarget != nil },
                                                 set: { if !$0 { confirmDeleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("删除会话 (保留 AI 记忆文件)") {
                if let id = confirmDeleteTarget?.id { store.deleteConversation(id, deleteTranscript: false) }
                confirmDeleteTarget = nil
            }
            Button("删除会话和 AI 记忆文件", role: .destructive) {
                if let id = confirmDeleteTarget?.id { store.deleteConversation(id, deleteTranscript: true) }
                confirmDeleteTarget = nil
            }
            Button("取消", role: .cancel) { confirmDeleteTarget = nil }
        } message: {
            // P19.2 S15 前置: 删的若是助理的工作会话，后果与删普通会话不同 ——
            // 前者会让助理**忘掉与你的对话**（账本是文件，还在）。两句不同的话必须分开说，
            // 共用一句"误删不可恢复"会让人以为连助理一起没了。
            if let name = confirmDeleteTarget.flatMap({ store.assistantName(forSession: $0.id) }) {
                Text("这是助理「\(name)」的工作会话：删掉它，助理会忘记与你的对话（账本还在，下一轮巡检照常）；助理本身不受影响。")
            } else {
                Text("AI 记忆文件 = 该会话的对话上下文 (<uuid>.jsonl); 误删不可恢复。")
            }
        }
        .sheet(item: $dreamTarget) { target in
            DreamConfirmSheet(preview: target) { store.startTargetedDream(from: target.id) }
        }
        .sheet(item: $sideChatPick) { pick in
            SideChatStartSheet(pick: pick) { upTo in
                store.startSideChat(from: pick.sid, upTo: upTo)
            }
        }
        .onAppear {
            // 默认展开全部项目
            expandedProjects = Set(model.projects.map(\.id))
        }
    }

    // MARK: - Brand header (主题切换已移入 设置 → 外观, P10.7)

    private var brandHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("MangoX")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CodexTheme.textPrimary)
            // 当前版本 —— 用户靠它判断"这次升级成没成", 所以必须**跟着包走**
            // (真源 = Info.plist, 见 `AppVersion`; **不许手写**, 会漂)。
            // 颜色用三级而非 muted: muted 在亮色底色上只有 ~3.0 (那是给**图标**的地板),
            // 11pt 文字要 4.5 —— 这条由 palette_probe 的「侧栏三级」档守着。
            Text(AppVersion.display)
                .font(CodexTheme.fontTiny)
                .foregroundStyle(CodexTheme.textTertiary)
                .monospacedDigit()
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - 搜索 (P14, 2026-10-10: 对齐 Music 式侧栏)

    private var filtering: Bool { SidebarFilter.isFiltering(query) }
    private var filteredProjects: [ProjectGroup] { SidebarFilter.projects(model.projects, query: query) }
    private var filteredChats: [ConversationItem] { SidebarFilter.chats(model.chats, query: query) }

    /// 任务会话的 id 集 —— **唯一真源 = `scheduledTasks[*].logSessionId`**（一场任务一行会话）。
    ///
    /// 为什么不在 `ConversationItem` 上加一个 `isTaskSession`: 那个投影是 `ChatStore.$chats`
    /// 直接 assign 来的，加字段就要在**每一条更新路径**上重算，漏一处就静默回到"混在对话里"；
    /// 而任务表本来就是这件事的真源，现算一次是 O(任务数)（几十条），比维护两份便宜。
    private var taskSessionIds: Set<UUID> {
        Set(model.scheduledTasks.compactMap(\.logSessionId))
    }

    /// 过滤 → 分拣。**顺序不能反**（反了会让搜到的任务会话两段都不出现）。
    private var chatSplit: (tasks: [ConversationItem], plain: [ConversationItem]) {
        SidebarFilter.splitTaskSessions(filteredChats, taskSessionIds: taskSessionIds)
    }

    /// 过滤态下 Projects + Chats **同时**为空 —— 用来决定要不要落那句"没匹配"的提示。
    /// 没有它, 侧栏会静默变空 (用户分不清"没搜到"和"数据没了")。
    private var noMatches: Bool {
        filtering && filteredProjects.isEmpty && filteredChats.isEmpty
    }

    /// 形态取自参考图量测值: 高 28 · 圆角 7 · 填充 = 黑 6% 叠加 (复用 `bgPill`)。
    /// 行为 = **真过滤** (纯函数在 `SidebarFilter`), 空查询不改变任何数据 ——
    /// 一个只会显示、不动的搜索框比没有更糟。
    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(CodexTheme.textMuted)
            TextField("搜索会话、项目", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(CodexTheme.textPrimary)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("清除")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Tune.sidebarSearchHeight)
        .background(CodexTheme.bgPill)
        .clipShape(RoundedRectangle(cornerRadius: Tune.sidebarSearchRadius))
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private var noMatchNote: some View {
        Text("没有匹配的会话或项目")
            .font(.system(size: 12))
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    // MARK: - 全局导航 (新对话 / 知识库 / 定时任务 / 插件 —— 全是主窗口内的面板切换)

    private var navSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            // ⚠️ 2026-10-19: 这五条原先**刻意**是硬编码英文（"nav 保持英文, 与 New chat/Scheduled 一致"）。
            //    那次决定被 boss 推翻 —— 中文模式下整栏混排英文，且切语言时它们一个字都不动。
            //    现在全部走 `L()`，key = 中文原文（zh-Hans 词表故意为空 ⇒ 中文回落 key）。
            navRow(icon: "square.and.pencil", title: L("新对话"), emphasized: true) {
                store.newConversation()
            }
            navRow(icon: "book", title: L("知识库"),
                   active: model.showKnowledgePanel,
                   badge: model.knowledgePendingCount) {
                store.toggleKnowledgePanel()
            }
            navRow(icon: "clock.badge", title: L("定时任务"),
                   active: model.showScheduledPanel) {
                store.toggleScheduledPanel()
            }
            // P20 P5: 团队页（纯展示）。**独立入口而不是定时页里的一条分段** ——
            // 定时页答"这个助理怎么配"，团队页答"谁现在在干什么"；
            // 前者是表单，后者是一屏看板，放进同一个视图只会两边都别扭。
            navRow(icon: "person.2", title: L("团队"),
                   active: model.showTeamPanel) {
                store.toggleTeamPanel()
            }
            // P3.11: 插件管理 (pi 扩展托管/启停/导入)
            navRow(icon: "puzzlepiece", title: L("插件"),
                   active: model.showExtensionsPanel) {
                store.toggleExtensionsPanel()
            }
            // ⚠️ 设置**不在这里**了（2026-10-26 boss: "settings 已经调整为一个单独的小弹窗,
            //    和其他的几个栏目不一样了, 我觉得移到底部会比较好"）——
            //    它是唯一开独立窗口的入口，行为和邻居不同就不该长得一样。见 `settingsFooter`。
        }
        .padding(.bottom, 6)
    }

    // MARK: - 设置（钉在侧栏底部，只有图标）

    /// 2026-10-26 boss 三轮定形：先从导航列表移到底部（它是唯一开独立窗口的入口），
    /// 再「不需要"设置"两个字, 一个图标足以, 并且移动到靠右」，
    /// 最后从七格里挑了 **A2：静息常驻一枚极淡底**（"那个图标处稍显单调"）。
    ///
    /// 形态本身搬去了 `SidebarFooter` —— 那个类型只吃 `(active, onTap)`，
    /// 出图脚本编得动它，所以文档里的效果图是**产品源码跑出来的**，不是照着搭的仿制品。
    /// 这里只负责接线：真源 = `SidebarModel.showSettingsPanel`（窗口可见性的镜像）。
    private var settingsFooter: some View {
        SidebarFooter(active: model.showSettingsPanel,
                      onTap: { SettingsWindowController.shared.toggle(store: store) })
    }

    private func navRow(icon: String, title: String,
                        active: Bool = false,
                        badge: Int? = nil,
                        /// 行文字用 `.medium`（原先靠 `title == "New chat"` 判）——
                        /// 标题一旦走 `L()`，那句字符串比较就永远不成立（`LocalizedStringKey` 的
                        /// `==` 不能比 key，同理 String 比的是**当前语言**的译文）。改成显式参数。
                        emphasized: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(active ? CodexTheme.accent : CodexTheme.textSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13,
                                  weight: emphasized || active ? .medium : .regular))
                    // P14: 未选中行提亮到 textSecondary (参考图行文字 #494949 ≈ 8.3:1,
                    // textPrimary 的 13.6:1 偏重一档); 选中行保持 textPrimary。
                    .foregroundStyle(active ? CodexTheme.textPrimary : CodexTheme.textSecondary)
                Spacer()
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(CodexFonts.monoFont(10, weight: .medium))
                        .foregroundStyle(CodexTheme.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(CodexTheme.accentSoft)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            // P14: 导航行也吃选中胶囊 —— 参考图里"当前项"是一整颗底, 而原先只有图标换色
            // (读取时"当前在哪"只能靠颜色猜)。形态与会话行**同一个** token/圆角。
            // ⚠️ 2026-12-04 EVA: 选中底改走 `sidebarSelected`（EVA 下是**实色紫**）——
            //    原来的半透明白叠在紫底上会把饱和洗到 35%（配成一团灰紫），见那个 token 的头注。
            .background(active ? CodexTheme.sidebarSelected : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: CodexTheme.radiusSm))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Projects (嵌套会话, 行内同带活动徽章)

    private var projectsSection: some View {
        let groups = filteredProjects
        return VStack(alignment: .leading, spacing: 1) {
            // P14: 过滤态下**不画空区块头** —— 只有标题没有内容的组会读成"坏了"。
            // (不过滤时保持原行为: 没项目也留着头, 那是"这里本该有项目"的提示。)
            if !filtering || !groups.isEmpty { sectionHeader(L("项目")) }
            ForEach(groups) { group in
                projectRow(group)
                // P14: 搜索时**强制展开命中的项目** —— 命中藏在折叠的项目里等于没搜到。
                // 只影响绘制, 不动 `expandedProjects`, 所以清空查询后用户的展开态原样回来。
                if filtering || expandedProjects.contains(group.id) {
                    nestedSessions(group)
                }
            }
        }
    }

    /// 项目下的会话: 缩进 + 一条竖向引导线, 表达"这些会话属于上面那个项目"。
    /// P10.7 之前这里与顶层会话同缩进 (`indent` 被硬编码 false, Tune.sidebarRowIndent 是死代码),
    /// 层级完全读不出来 —— 会话看起来和项目平级。
    private func nestedSessions(_ group: ProjectGroup) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(group.items.sorted { $0.updatedAt > $1.updatedAt }) { item in
                sessionRow(item, indent: true)
            }
        }
        .overlay(alignment: .topLeading) {
            // 只跨子会话区 (不含项目行本身), 上下各留 4pt 让线不贴着相邻行
            Rectangle()
                .fill(CodexTheme.guide)
                .frame(width: 1)
                .padding(.leading, Tune.sidebarGuideInset)
                .padding(.vertical, 4)
        }
    }

    private func projectRow(_ group: ProjectGroup) -> some View {
        let expanded = expandedProjects.contains(group.id)
        return HStack(spacing: 6) {
            // 展开状态三角小标 (Codex 式 disclosure)
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(CodexTheme.textMuted)
                .frame(width: 10)
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundStyle(CodexTheme.textSecondary)
                .frame(width: 14)
            Text(group.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CodexTheme.textPrimary)
                .lineLimit(1)
            Spacer()
            // 行操作菜单: 新建会话 / 删除项目 (二次确认)
            Menu {
                Button("新建会话") { store.createSession(in: group.id) }
                Divider()
                Button("删除项目…") { confirmDeleteProject(group) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(CodexTheme.textTertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("项目操作")
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, Tune.sidebarProjectRowVPadding)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(CodexTheme.animFast) {
                if expanded {
                    expandedProjects.remove(group.id)
                } else {
                    expandedProjects.insert(group.id)
                }
            }
        }
    }

    /// 删除项目二次确认 (连带其下所有会话, 不可撤销)。
    ///
    /// 与会话删除**同一套选项**（2026-10-13 boss 拍板"和删会话一致"）: 项目下每个会话
    /// 留下的 transcript 是删是留由用户在这里选。**DB 行与图片附件恒删** —— 附件是消息的
    /// 一部分, 消息行没了它就是孤儿（与会话删除同一半径, boss 同日拍板"保持恒删不动"）。
    private func confirmDeleteProject(_ group: ProjectGroup) {
        let alert = NSAlert()
        alert.messageText = String(format: L("删除项目「%@」？"), group.title)
        alert.informativeText = L("该项目下的所有会话与消息记录将一并删除, 此操作不可撤销。")
            + "\n" + L("AI 记忆文件 = 各会话的对话上下文 (<uuid>.jsonl); 误删不可恢复。")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("删除项目 (保留 AI 记忆文件)"))
        alert.addButton(withTitle: L("删除项目及其全部 AI 记忆文件"))
        alert.addButton(withTitle: L("取消"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:  store.deleteProject(group.id, deleteTranscript: false)
        case .alertSecondButtonReturn: store.deleteProject(group.id, deleteTranscript: true)
        default: break
        }
    }

    // MARK: - Chats (P8.0: 非项目会话按 今天/昨天/本周/更早 分桶)

    private var chatsSection: some View {
        let sessions = chatSplit.plain.sorted { $0.updatedAt > $1.updatedAt }
        let grouped = Dictionary(grouping: sessions) { DayBucket.bucket(for: $0.updatedAt, now: .now) }
        return VStack(alignment: .leading, spacing: 1) {
            // P20 P6: 段头只在**真有普通会话**时画。任务会话搬走之后，"对话"底下空着
            // 一段再跟一段「任务」，会被读成"我的对话不见了"—— 空段头比不画更糟
            // （同 `TeamPrompt.rosterBlock` 那条理由）。
            if !sessions.isEmpty { sectionHeader(L("对话")) }
            ForEach(DayBucket.allCases, id: \.rawValue) { bucket in
                if let items = grouped[bucket], !items.isEmpty {
                    dayHeader(bucket, count: items.count)
                    ForEach(items) { item in
                        sessionRow(item, indent: false)
                    }
                }
            }
        }
    }

    // MARK: - 助理会话（P20 P6, 2026-12-04 boss 定）

    /// 段名 = **「助理」**（boss 2026-12-04：「不应该是【任务】应该是【助理】」）。
    ///
    /// 装的是**由任务启动的会话**: 助理（`sparkles`）/ 定时 / dream / 群（`clock.badge`）。
    /// ⚠️ 名字与判据不同源，是**有意的**：这一段的判据是"归不归某个任务"
    /// （`SidebarFilter.splitTaskSessions`），而 boss 的口径把这整族都叫助手那边的事 ——
    /// 定时与 dream 同样是"替你跑出来的记录"，不是人开的对话。
    /// **判据 = 所有权，不是"谁开的最后一轮"**：你在里面回一句，它也不会回到「对话」。
    ///
    /// 为什么不按 今天/昨天 分桶: 这一段是"我有哪些助理、最近谁跑过"的台账，条目数有上界
    /// （一场任务一行）；行尾已经写着相对时间，再套一层日期头只是在同一个答案上盖两张封面。
    /// 排在「对话」**之后**也是这个道理 —— 机器的记录不该压在人说的话上面。
    private var taskSessionsSection: some View {
        let items = chatSplit.tasks.sorted { $0.updatedAt > $1.updatedAt }
        return VStack(alignment: .leading, spacing: 1) {
            if !items.isEmpty {
                sectionHeader(L("助理"))
                ForEach(items) { item in
                    sessionRow(item, indent: false)
                }
            }
        }
    }

    private func dayHeader(_ bucket: DayBucket, count: Int) -> some View {
        HStack {
            Text(LK(bucket.rawValue))
                .font(.system(size: 10, weight: .medium))
                .tracking(0.5)
            Spacer()
            Text("\(count)")
                .font(CodexTheme.fontTiny)
        }
        .foregroundStyle(CodexTheme.textMuted)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func sectionHeader(_ title: String) -> some View {
        // P14: 11pt semibold → 12pt regular —— 参考图的组标题是"大而轻"的货架标签
        // (实测 #ADADAD ≈ 2.1:1), semibold 让它读成了次级按钮。
        Text(title)
            .font(.system(size: 12))
            .tracking(0.3)
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    // MARK: - Session row (含重命名/删除)

    /// `indent` 必传 (不给默认值 —— 之前默认值 let 调用点静默省略, 层级就是这么丢的)。
    private func sessionRow(_ item: ConversationItem, indent: Bool) -> some View {
        ConversationRow(item: item,
                        isSelected: item.id == model.selectedConversationId,
                        indent: indent,
                        // P6.3.1: 侧问会话 = fork 徽章; 普通会话 = 定时任务标 or 对话气泡
                        badge: item.sideOf != nil
                            ? "arrow.triangle.branch"
                            : (store.scheduledBadge(for: item.id) ?? "bubble.left"),
                        isRunning: model.runningTurns.contains(item.id),   // P4.0.2: 并发在途各自转圈
                        isBlocked: model.approvalBlocked.contains(item.id), // P8-T26: 待审批琥珀标
                        onSelect: { store.selectConversation(item.id) },
                        onRename: { store.renameConversation(item.id, to: $0) },
                        onDelete: { confirmDeleteTarget = item },
                        canSideChat: store.canStartSideChat(for: item.id),
                        // P6.3.3: 侧问不再"点了就 fork 整场" —— 先出一屏选起点（默认整场）。
                        // 候选**在这里现查**: 点了菜单才走 `replayMessages`，悬停一律不碰。
                        onSideChat: {
                            sideChatPick = SideChatPick(
                                sid: item.id,
                                sourceTitle: item.displayTitle,
                                turns: store.sideChatTurns(for: item.id))
                        },
                        // P15.9: 规则在 `SchedulerService.canTargetDream`（与 `ChatStore` 同源），
                        // 这里只喂 `SidebarModel` 的投影 —— 那个是 @Published, 状态一变侧栏就重绘。
                        canDream: SchedulerService.canTargetDream(sid: item.id,
                                                                  running: model.runningTurns,
                                                                  tasks: model.scheduledTasks),
                        onDream: { dreamTarget = store.dreamPreview(from: item.id) })
    }
}

// MARK: - Conversation row

struct ConversationRow: View {
    let item: ConversationItem
    let isSelected: Bool
    /// 项目下的会话行 = true (缩进到 `Tune.sidebarRowIndent`); 顶层会话行 = false (8)。
    let indent: Bool
    /// P3.10: 定时/哨兵任务的日志会话标志 (SF Symbol 名; nil = 普通会话)
    var badge: String? = nil
    /// 会话回合运行中 → 绿色脉冲圈
    var isRunning: Bool = false
    /// P8-T26: 有工具卡停在待审批 → hand.raised 琥珀标 (与 running 互斥, 阻塞优先)
    var isBlocked: Bool = false
    var onSelect: () -> Void
    var onRename: (String) -> Void
    var onDelete: () -> Void
    /// P6.3.1: "..." 菜单里的侧问入口 (无持久记忆/侧问自身时禁用)
    var canSideChat: Bool = false
    var onSideChat: () -> Void = {}
    /// P15.9: "..." 菜单里的定向 dream 入口（任务日志会话 / 本场在跑 / dream 在跑时禁用）
    var canDream: Bool = false
    var onDream: () -> Void = {}
    @State private var hovering: Bool = false
    @State private var isEditing: Bool = false
    @State private var editTitle: String = ""

    var body: some View {
        HStack(spacing: 6) {
            if isEditing {
                TextField("会话名", text: $editTitle)
                    .textFieldStyle(.plain)
                    .font(CodexTheme.fontSmall)
                    .foregroundStyle(CodexTheme.textPrimary)
                    .onSubmit { commitRename() }
                    .onExitCommand { isEditing = false }
            } else {
                if let badge {
                    Image(systemName: badge)
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.textMuted)
                }
                Text(item.displayTitle)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? CodexTheme.textPrimary : CodexTheme.textSecondary)
            }

            Spacer(minLength: 2)

            if isBlocked {
                // P8-T26: 阻塞指示 (优先于运行圈 —— 审批没人点是更紧急的状态)
                Image(systemName: "hand.raised")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CodexTheme.blocked)
                    .help("等待审批")
            } else if isRunning {
                // 运行指示 (行尾): 经典旋转弧 (P9 实机: 低频 tick + CA 插值, 流式期不掉帧)
                CodexSpinner()
                    .help("Agent 正在运行…")
            }

            if hovering && !isEditing {
                // P6.3.1: 行操作收敛为 "..." 菜单 (改名 / 由此侧问 / 删除) — 原双小标过碎
                Menu {
                    Button("重命名") { startRename() }
                    Button("由此侧问") { onSideChat() }
                        .disabled(!canSideChat)
                    // P15.9: 紧挨着"由此侧问"—— 同一个"以这一场为起点"的动作族。
                    // 不复用侧问的可用性判据: 侧问要**持久 transcript 文件**才能 fork,
                    // 而 dream 只读库里的正文, 两者门槛本来就不同。
                    Button("由此 Dream") { onDream() }
                        .disabled(!canDream)
                    Divider()
                    Button("删除会话…", role: .destructive) { onDelete() }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CodexTheme.textTertiary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                Text(item.updatedAt.relativeTag)
                    .font(CodexTheme.fontTiny)
                    // ⚠️ 2026-12-07 试过 EVA 档改成零号机橙（5.42:1），boss 实机看过：「有点奇怪」
                    //    ⇒ 还原成 `textMuted`。时间戳是**次要信息**，橙在侧栏里读成了"另一类数据"，
                    //    抢了标题的层级。别再加回来。
                    .foregroundStyle(CodexTheme.textMuted)
            }
        }
        .padding(.leading, indent ? Tune.sidebarRowIndent : 8)
        .padding(.trailing, 8)
        .padding(.vertical, Tune.sidebarRowVPadding)
        // P10.8b: 选中态用半透明叠加 —— 原来直接用 bgElevated，而 bgElevated 现在已让给
        // "卡内次级面 / 设置卡面"，一个实色不可能同时适配侧栏底与卡面底。
        // ⚠️ 2026-12-04 EVA：这条结论**只在卡面那边继续成立**。EVA 的侧栏底是高饱和紫，
        //    白叠加会把饱和度从 61% 洗到 35%（灰紫，不像 EVA）⇒ 侧栏这几行改走
        //    `sidebarSelected`（EVA = 实色紫，亮/暗仍是原来的叠加，一个字节没变）。
        .background(isSelected ? CodexTheme.sidebarSelected : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: CodexTheme.radiusSm))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if !isEditing { onSelect() }
        }
        .onTapGesture(count: 2) { startRename() }
    }

    private func startRename() {
        editTitle = item.title
        isEditing = true
    }

    private func commitRename() {
        onRename(editTitle)
        isEditing = false
    }
}
