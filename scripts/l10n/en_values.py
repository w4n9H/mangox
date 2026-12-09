#!/usr/bin/env python3
r"""MangoX 英文词表 —— 唯一真源 (key = 源码里的中文原文)。

本文件**只放数据**; 落盘 / 转义 / 对账全部由 `gen_strings.py --write` 负责。

key 的形态必须与 `gen_strings.source_keys()` 的产出**逐字节一致**:
  - 插值 `\(expr)` 归一化成 `%lld` (数字) 或 `%@` (其余)
  - 源码里的 `\n` 写进本文件也用两字符 `\n` —— **不要写字面换行**,
    字面换行会把 .strings 的一条记录切成两行 (实测踩过)

新增文案: 先在源码里写好中文 (字面量直接当 key), 再跑 `gen_strings.py --check` 看缺哪条,
把译文补进下面的字典, 最后 `--write` 落盘。
"""

VALUES = {
    '关于': 'About',
    '引擎': 'Engine',
    '本机': 'This Mac',
    '系统': 'System',
    '可用': 'Ready',
    '未找到': 'Not found',
    '复制诊断信息': 'Copy diagnostics',
    '你 Mac 上的 AI 同事': 'Your AI colleague on your Mac',
    'pi 不随 App 发布 —— 需要你自己装好，App 才能发起对话。': "pi doesn't ship with the app \u2014 install it yourself, and the app can start a conversation.",
    '报问题时贴这段，比截图全。': 'Paste this in a bug report \u2014 it says more than a screenshot.',
    '台账': 'Ledger',
    '在跟踪': 'Tracking',
    '在追': 'In progress',
    '完成状态': 'Completion',
    '已完成 · 可收尾': 'Done · ready to wrap up',
    '已完成（归档）': 'Done (archived)',
    '当前无目标': 'No goal yet',
    '待你决定': 'Waiting on you',
    '账本 %lld 字': 'Ledger · %lld chars',
    '还没有列出验收项': 'No acceptance items yet',
    '还没有归档': 'Nothing archived yet',
    '还没有账本': 'No ledger yet',
    '这个助理还没写出账本 —— 等它跑一轮，或在会话里让它记一笔，五节就会出现在这里。': "This assistant hasn't written its ledger yet — after one patrol run, or after you ask it in the chat to note something down, the five sections will show up here.",
    '· 内层 %lld': '· Nested %lld',
    '全部丢弃': 'Discard all',
    '全部采纳': 'Accept all',
    '已清空 %lld 条提案': 'Cleared %lld proposals',
    '已采纳 %lld 条': 'Accepted %lld',
    '已采纳 %lld 条，%lld 条没成，仍留在队列里': 'Accepted %lld, %lld failed and stayed in the queue',
    '把这批提案逐条落盘; 没成的会留在队列里': 'Write every proposal in this batch to disk; any that fail stay in the queue',
    '清空这批提案; 磁盘上的笔记一个字节都不会动': 'Clear this batch; no note on disk is touched',
    ' [附件: %@]': ' [Attachment: %@]',
    ' 待重启': ' Restart required',
    '%@ 拷贝失败: %@': 'Failed to copy %@: %@',
    '%lld 秒': '%llds',
    '%lld 次工具调用': '%lld tool calls',
    '思考 %lld': 'thinking %lld',
    '展开这一段过程': 'Show these steps',
    '收起这一段过程': 'Hide these steps',
    '%lld 项': '%lld items',
    '(无输入)': '(no input)',
    '+%lld / -%lld 行': '+%lld / -%lld lines',
    '// PDF 暂不支持预览': '// PDF preview is not supported yet',
    '// 图片 (%@) 读取失败或超过 40 MB': '// Image (%@) could not be read, or exceeds 40 MB',
    'AI 回复生成中…': 'Generating reply…',
    'AI 记忆文件 = 各会话的对话上下文 (<uuid>.jsonl); 误删不可恢复。': "The AI memory file is each session's conversation context (<uuid>.jsonl); deleting it cannot be undone.",
    'AI 记忆文件 = 该会话的对话上下文 (<uuid>.jsonl); 误删不可恢复。': "The AI memory file is this session's conversation context (<uuid>.jsonl); deleting it cannot be undone.",
    'API Key (存入 Keychain)': 'API key (stored in Keychain)',
    'Agent 正在运行…': 'Agent is running…',
    'App 在后台时, 回合结束弹出系统通知; 前台使用时不弹, 点击通知跳回对应会话': 'Posts a system notification when a turn finishes while the app is in the background; no notification while you are using it. Click it to jump back to that session.',
    'Chat: 对话 · Trace: 结构化事件回放': 'Chat: conversation · Trace: structured event replay',
    'HTML 已导出 · 已在 Finder 显示': 'HTML exported · revealed in Finder',
    'IMAP 正常, 但 SMTP 未通过: %@': 'IMAP works, but SMTP failed: %@',
    'IMAP 正常, 但 SMTP 连接失败': 'IMAP works, but the SMTP connection failed',
    'IMAP 正常, 但账号缺 SMTP 主机': 'IMAP works, but this account has no SMTP host',
    'IMAP 正常, 但账号缺授权码': 'IMAP works, but this account has no app password',
    'Key 已存': 'Key stored',
    'Key 缺失 (物化后不可用)': 'Key missing (unusable after materialization)',
    'MangoX 使用手册': 'MangoX User Guide',
    'MangoX 自动裁决拦下: %@': 'Blocked by MangoX auto-judge: %@',
    'QQ 邮箱': 'QQ Mail',
    'UID %lld 未取到邮件正文': 'No message body returned for UID %lld',
    'base URL 无效': 'Invalid base URL',
    'cron 无效': 'Invalid cron expression',
    'curl 退出码 %d': 'curl exit code %d',
    'curl 退出码 %lld': 'curl exit code %lld',
    'env 执行程序': 'env runs a program',
    'find 执行命令/改文件': 'find executes commands / edits files',
    'fire 回合恒不经确认执行工具调用 (含 bash)——后台任务无审批入口, 关闭会卡死任务; 执行过程见任务日志': 'Fire turns always run tool calls (including bash) without confirmation — background tasks have no approval UI, and turning this off would deadlock them. See the task log for what ran.',
    'git 写操作': 'git write operation',
    'git 分支 · %lld 个改动': 'git branch · %lld changes',
    'multipart 缺 boundary': 'multipart is missing a boundary',
    'pi 扩展经 spawn 期 --extension 加载, 启停后需重启引擎生效': 'pi extensions are loaded at spawn time via --extension; restart the engine for changes to take effect.',
    'prompt 与 cron 为必填': 'prompt and cron are required',
    '必填': 'Required',
    '模型与模式配置': 'Model and mode configuration',
    '模型与模式配置为必填': 'Model and mode configuration is required',
    'provider (自定义)': 'provider (custom)',
    'sort 写文件': 'sort writes a file',
    '· %lld 个在途': '· %lld in flight',
    '… 其余改动省略': '… remaining changes omitted',
    '⚠️ 当前热键被其他 App 占用 (注册失败), 请换一个组合键': '⚠️ Another app already owns this hotkey (registration failed); pick a different combination.',
    '⚠️ 未找到 pi CLI, 无法发送。请确认已安装 pi 并重启 MangoX (或检查 pi 安装路径)。': '⚠️ pi CLI not found, cannot send. Make sure pi is installed and restart MangoX (or check its install path).',
    '⚠️ 本地库写入失败 (%@), 数据可能未保存': '⚠️ Writing to the local database failed (%@); data may not be saved.',
    '⚠️ 系统通知未授权 —— 请到 系统设置 → 通知 → MangoX 开启': '⚠️ Notifications are not authorized — enable them in System Settings → Notifications → MangoX.',
    '✓ 完成 · 耗时 %02d:%02d': '✓ Done · took %02d:%02d',
    '✓ 已保存': '✓ Saved',
    '✓ 连通, 勾选后保存': '✓ Reachable — tick the models and save',
    '✓ 采纳入库': '✓ Accepted and stored',
    '一': 'Mon',
    '三': 'Wed',
    '上下文 %@': 'Context %@',
    '上下文 %@ / 压缩线 %@': 'Context %@ / compaction line %@',
    '上下文压缩失败：%@': 'Context compaction failed: %@',
    '上下文压缩完成：%lld → %lld tokens': 'Context compacted: %lld → %lld tokens',
    '上下文压缩已中止': 'Context compaction aborted',
    '上下文已压缩 · %lld → %lld tokens': 'Context compacted · %lld → %lld tokens',
    '上下文自动压缩（接近上限）· %lld → %lld tokens': 'Context auto-compacted (near limit) · %lld → %lld tokens',
    '上下文自动压缩（溢出恢复）· %lld → %lld tokens': 'Context auto-compacted (overflow recovery) · %lld → %lld tokens',
    '你手动压缩了上下文 · %lld → %lld tokens': 'You compacted the context · %lld → %lld tokens',
    '上次 %@': '%@ last time',
    '下载落盘/上传文件': 'downloading or uploading files',
    '不弹卡, 全部放行 — 定时任务用 (无人点击, 弹卡即死锁)。': 'No prompts, everything allowed — for scheduled tasks (nobody is there to click; a prompt would deadlock).',
    '不采纳该候选, 直接删除': 'Dismiss this candidate and delete it',
    '丢弃': 'Discard',
    '丢弃本地修改, 重读磁盘文件': 'Discard local changes and reread the file from disk',
    '个任务': ' tasks',
    '为「%@」设置目录…': 'Set a directory for “%@”…',
    '为「%@」选择工作目录': 'Choose a working directory for “%@”',
    '二': 'Tue',
    '五': 'Fri',
    '仅 read / bash / write / edit 四个内置工具, 不挂业务扩展 — 轻装跑定时任务与快速问答。': 'Only the four built-in tools (read / bash / write / edit) and no business extensions — a lean setup for scheduled tasks and quick questions.',
    '仅作用于本任务运行 (日志会话), 不改变你当前会话的模型与档位。': "Applies only to this task's run (its log session); your current session's model and mode are untouched.",
    '刷新工作区': 'Refresh workspace',
    '仅显示前 80 条, 继续输入缩小范围': 'Showing the first 80 — keep typing to narrow it down',
    '仅项目会话可用 (在输入框上方选择项目)': 'Available in project sessions only (pick a project above the composer)',
    '今天': 'Today',
    '今天做点什么？': 'What should we do today?',
    '从托管区删除': 'Remove from managed area',
    '任务': 'Task',
    '任务删除后停止调度。工作日志文件始终保留; 日志会话可选删除。': 'Deleting a task stops scheduling. The work log file is always kept; the log session is optional.',
    '任务台': 'Task bar',
    '任务台 · %lld 个在途': 'Task bar · %lld in flight',
    '任务名称': 'Task name',
    '任务日志': 'Task log',
    '会话名': 'Session name',
    '会话统计尚未上报 (发一轮后可得)': 'Session stats not reported yet (available after one turn)',
    '侧问创建失败：快照回读未完成 (回合未成功)': 'Could not start the side chat: the snapshot could not be read back (the turn did not succeed).',
    '侧问快照创建失败：无法读取源会话记忆文件': "Could not create the side-chat snapshot: the source session's memory file is unreadable.",
    '保存': 'Save',
    '保存 (⌘S); 标题可留空, 自动取正文首行': 'Save (⌘S); leave the title empty to use the first line of the body',
    '保存为记忆': 'Save as memory',
    '保存并启用': 'Save and enable',
    '保存日志': 'Save log',
    '停止 (⌘.)': 'Stop (⌘.)',
    '停止该任务': 'Stop this task',
    '允许': 'Allow',
    '全局': 'Global',
    '全局唤起捕获输入条: 输入后回车即以无人值守模式开跑 (关审批 + Minimal 档); Esc 或点击外部关闭': 'Global hotkey opens the capture bar: type and press Enter to run unattended (approval off, Minimal mode); Esc or clicking outside closes it.',
    '六': 'Sat',
    '关闭': 'Close',
    '关闭提示': 'Dismiss',
    '其他…': 'Other…',
    '具备标准模式全部能力, 并挂载全部业务扩展, 扩展注册的工具一并进入工具池。': 'Everything Standard offers, plus every business extension mounted — tools they register join the tool pool.',
    '内置扩展, 不可停用': 'Built-in extension, cannot be disabled',
    '写回磁盘, 下次运行生效': 'Written to disk; takes effect on the next run',
    '写文件 (重定向)': 'writes a file (redirection)',
    '分': 'Min',
    '分 时 日 月 周': 'min hour day month weekday',
    '分钟': 'Minutes',
    '创建': 'Create',
    '创建备份目录失败: %@': 'Could not create the backup directory: %@',
    '删除': 'Delete',
    '删除任务 (保留会话与工作日志)': 'Delete task (keep session and work log)',
    '删除任务「%@」？': 'Delete the task “%@”?',
    '删除任务和日志会话': 'Delete the task and its log session',
    '删除会话 (保留 AI 记忆文件)': 'Delete session (keep the AI memory file)',
    '删除会话…': 'Delete session…',
    '删除会话「%@」？': 'Delete the session “%@”?',
    '删除会话和 AI 记忆文件': 'Delete the session and its AI memory file',
    '删除后不可恢复; 已注入过会话的知识块不受影响。': 'This cannot be undone; knowledge already injected into a session is unaffected.',
    '删除插件「%@」？': 'Delete plugin "%@"?',
    '删除条目「%@」？': 'Delete the entry “%@”?',
    '删除该条目': 'Delete this entry',
    '删除项目 (保留 AI 记忆文件)': 'Delete project (keep the AI memory files)',
    '删除项目…': 'Delete project…',
    '删除项目「%@」？': 'Delete the project “%@”?',
    '删除项目及其全部 AI 记忆文件': 'Delete the project and all its AI memory files',
    '到点投递给 Agent 的 prompt…': 'The prompt delivered to the agent when the time comes…',
    '刷新文件树与 git 状态': 'Refresh the file tree and git status',
    '前往源会话': 'Go to the source session',
    '功能完整的编码 Agent, 内置 7 个工具 (读/写/Shell + grep/find/ls 检索三件套), 不挂业务扩展 — 日常默认档。': 'A full-featured coding agent with seven built-in tools (read / write / shell plus the grep/find/ls search trio) and no business extensions — the everyday default.',
    '加载中…': 'Loading…',
    '单条消息最多 %lld 张图片, 超出请拆条发送': 'Up to %lld images per message — split into several messages if you need more',
    '压缩中 · 手动…': 'Compacting · manual…',
    '压缩中 · 接近上限…': 'Compacting · near limit…',
    '压缩中 · 溢出恢复…': 'Compacting · overflow recovery…',
    '压缩中…': 'Compacting…',
    '去审核': 'Review',
    '发送 (Enter)': 'Send (Enter)',
    '发送失败: %@': 'Send failed: %@',
    '取消': 'Cancel',
    '只读命令静默放行, 其余弹审批卡等待点击。': 'Read-only commands pass silently; anything else raises an approval card and waits for a click.',
    '只读命令静默放行, 危险命令自动拒绝并记下原因 (回执告知) — 远程驱动用。': 'Read-only commands pass silently; dangerous ones are refused automatically with the reason recorded (and sent back in the receipt) — for remote-driven work.',
    '启停 (重启引擎生效)': 'Enable / disable (restart the engine to apply)',
    '启用': 'Enabled',
    '响应格式不认识': 'Unrecognized response format',
    '四': 'Thu',
    '回到最新': 'Back to latest',
    '回合完成 · 耗时 %02d:%02d': 'Turn finished · took %02d:%02d',
    '回合完成 · 耗时 %02d:%02d\\n%@': 'Turn finished · took %02d:%02d\\n%@',
    '回合完成通知': 'Turn completion notifications',
    '图片已不存在 (附件文件被移动或删除)': 'The image is gone (the file was moved or deleted)',
    '在这里输入该做什么…': 'Type what to do…',
    '备份中…': 'Backing up…',
    '备份失败': 'Backup failed',
    '备份已在进行中': 'A backup is already running',
    '复制': 'Copy',
    '复制全部输出': 'Copy all output',
    '外观': 'Appearance',
    # 设置页左侧分类 (2026-10-26; '运行' 2026-10-27 并入 '通用' 后删除)
    '通用': 'General',
    '集成': 'Integrations',
    '数据': 'Data',
    '好': 'OK',
    '好的,先记下「%@」的需求,我会在下一轮把上下文喂给模型,再回执计划。': 'Got it. Noting the "%@" request; I will feed the context to the model on the next turn and reply with a plan.',
    '始终允许': 'Always allow',
    '完成': 'Done',
    '审批流关闭, 点击开启': 'Approval off, click to enable',
    '审批流开启, 点击关闭': 'Approval on, click to disable',
    '导入 .ts/.js 到托管区': 'Import .ts / .js into the managed area',
    '导入到托管区': 'Import into the managed area',
    '导出 HTML 并在 Finder 显示': 'Export HTML and reveal it in Finder',
    '导出失败': 'Export failed',
    '导出超时': 'Export timed out',
    '小时': 'Hours',
    '尚未备份': 'No backup yet',
    '尚未请求通知授权, 打开开关后首次完成时会请求': 'Notification permission has not been requested yet; the first completed turn after you enable this will ask.',
    '展开侧栏': 'Expand sidebar',
    '工作区中查找': 'Find in workspace',
    '工作日志': 'Work log',
    '工具执行失败': 'Tool execution failed',
    '工具相位落库': 'Persist tool phases',
    '已删除': 'Deleted',
    '已删除会话': 'Deleted session',
    '已删除的会话': 'Deleted session',
    '已复制': 'Copied',
    '已允许': 'Allowed',
    '已允许（始终）': 'Allowed (always)',
    '已拒绝': 'Denied',
    '已跑 %lld 次': 'Ran %lld times',
    # ── follow-up（2026-11-23）· 任务卡 L2 那一行 ──
    '约了 %@ 回看': 'Follow-up at %@',
    '明天': 'tomorrow',
    # ── follow-up 配额卡（编辑器，位置在「模型与模式配置」之前）──
    '模型自主调度': 'Model self-scheduling',
    '两次巡检之间，它可以给自己约一个时刻回来（比如「构建还在跑，10 分钟后再看」）。': 'Between scheduled runs it may book itself a time to come back — e.g. "the build is still running, look again in 10 minutes".',
    '每轮最多约 1 条。约来的那一轮照常算进日预算。': 'At most one booking per run. The run it wakes up still counts against the daily token budget.',
    '今日已约 %lld 次': '%lld booked today',
    '不用（关掉）': 'Off',
    '每天 %lld 次': '%lld times a day',
    # ── 「已发消息」预览卡（编辑器里，紧挨台账下面；2026-11-23）──
    '已发消息': 'Sent messages',
    '最近 %lld 条': '%lld recent',
    '还没往外发过东西。它第一次给你发消息之后，这里会出现最近几条。': 'Nothing sent yet. Once it messages you for the first time, the latest few will show up here.',
    '只记它发出去的（飞书私聊 / 文件），不记系统通知。这份记录也会注入给模型，让它知道哪些话已经说过了。': 'Only what it actually sent counts (Feishu DM / files) — system notifications are not recorded. The model also sees this list, so it knows what has already been said.',
    '没发出去': 'not delivered',
    '回复': 'Reply',
    '结论': 'Finding',
    '并发回合上限': 'Concurrent turn limit',
    '并发已达上限 (%lld), 捕获未发送': 'Concurrency limit reached (%lld); capture not sent',
    '并发已达上限 (%lld), 请等待任务结束或在设置中调高': 'Concurrency limit reached (%lld) — wait for a task to finish or raise the limit in settings',
    '引用工作区文件': 'Reference a workspace file',
    '当前': 'Current',
    '当前会话 %lld 轮': 'Current session: %lld turns',
    '当前会话未绑定项目目录': 'This session has no project directory',
    '当前模型不支持图片输入, 请在设置中改用多模态模型后再发': 'The current model does not accept images — switch to a multimodal model in settings and send again',
    '待审批': 'Needs approval',
    '待审核 · 提炼候选': 'To review · distilled candidates',
    '待运行': 'Pending',
    '快捷键 %@ 被其他 App 占用, 请在设置中更改捕获热键': 'The hotkey %@ is taken by another app — change the capture hotkey in settings',
    '快速捕获热键': 'Quick capture hotkey',
    '思考中…': 'Thinking…',
    '思考过程': 'Reasoning',
    '手动填写 IMAP / SMTP 主机 (含端口, 如 imap.example.com:993); 同样须用授权码或客户端专用密码': 'Enter the IMAP / SMTP hosts by hand (with the port, e.g. imap.example.com:993); an app password is still required',
    '手动备份': 'Manual backup',
    '打开工作区': 'Open workspace',
    '打开知识面板的待审核分组': 'Open the review group in the knowledge panel',
    '托管': 'Managed',
    '把会话数据库 (含知识库) 与图片附件、会话记录完整拷贝到目标目录的 mangox-backup-<时间戳>/ 子目录, 供人工保管': 'Copies the session database (including the knowledge base), image attachments and session logs into a mangox-backup-<timestamp>/ folder in the target directory for safekeeping.',
    '拉取失败 (%@), 已回落预设清单': 'Fetch failed (%@); fell back to the built-in preset list',
    '拒绝': 'Deny',
    '拷贝到 ~/.mangox/extensions (默认停用)': 'Copied to ~/.mangox/extensions (disabled by default)',
    '留痕': 'Handoff',
    '每轮把进展留在工作日志里，下一轮接着它干': "Each run leaves its progress in the work log; the next run picks up from there",
    '按下新组合键…': 'Press a new key combination…',
    '捕获消息落库': 'Persist captured messages',
    '捕获追加落库': 'Persist appended captures',
    '排队 %lld 条': '%lld queued',
    '提炼依据: %@': 'Distilled from: %@',
    '搜索会话、项目': 'Search chats and projects',
    '摘要重试中…': 'Retrying summary…',
    '没有匹配的会话或项目': 'No matching chats or projects',
    '清除': 'Clear',
    '收起侧栏': 'Collapse sidebar',
    '收起工作区': 'Collapse workspace',
    '数据库拷贝失败: %@': 'Copying the database failed: %@',
    '数据库文件缺失: %@': 'Database file missing: %@',
    '文件将从托管区移除, 此操作不可撤销。': 'The file will be removed from the managed area; this cannot be undone.',
    '文件类型构成 (共 %lld 个已识别文件)': 'File types (out of %lld recognized files)',
    '新会话': 'New session',
    '新会话-%@': 'New session-%@',
    '新建会话': 'New session',
    '新建条目': 'New entry',
    '新建项目（选择目录）…': 'New project (choose a directory)…',
    '无人值守 · 恒开': 'Unattended · always on',
    '无匹配文件': 'No matching files',
    '无法侧问：源会话无效或已是侧问会话': 'Cannot start a side chat: the source session is invalid or is itself a side chat',
    '无法侧问：该会话没有持久记忆文件 (如临时任务会话)': 'Cannot start a side chat: this session has no persistent memory file (e.g. an ephemeral task session)',
    '无法识别的图片数据': 'Unrecognized image data',
    '无法读取图片文件': 'Could not read the image file',
    '无法连接主机': 'Could not reach the host',
    '无项目': 'No project',
    '无项目（纯对话）': 'No project (chat only)',
    '日': 'Sun',
    '时': 'Hour',
    '昨天': 'Yesterday',
    '暂无事件': 'No events yet',
    '暂无任务\\n点右上角 + 新建': 'No tasks yet\\nUse + in the top right to create one',
    '暂无回合': 'No turns yet',
    '暂无在途任务': 'No tasks in flight',
    '暂无调用明细': 'No call details yet',
    '更新于 %@': 'Updated %@',
    '更早': 'Earlier',
    '更早的消息仍在会话记录里，但模型不再看到原文 —— 它只看到一份摘要。': 'Earlier messages are still in the transcript, but the model no longer sees the originals — only a summary.',
    '最多 %lld 张': 'Up to %lld',
    '最小化为任务台': 'Minimize to the task bar',
    '最近提交': 'Recent commits',
    '服务端未返回该邮件 (UID 已不存在或被移走)': 'The server returned no such message (the UID no longer exists or was moved)',
    '未上报 %lld 条 (旧会话无 responseId)': '%lld unreported (older sessions have no responseId)',
    '未发现任何扩展\\n点右上角 + 导入': 'No extensions found\\nUse + in the top right to import',
    '未找到 pi CLI, Agent 引擎不可用。请安装 pi 后重启 MangoX。': 'pi CLI not found; the agent engine is unavailable. Install pi and restart MangoX.',
    '未找到 pi CLI, 捕获未发送': 'pi CLI not found; capture not sent',
    '未知': 'Unknown',
    '未知失败': 'Unknown failure',
    '未知错误': 'Unknown error',
    '未知项目': 'Unknown project',
    '未选择备份目录': 'No backup directory chosen',
    '未配置: %@': 'Not configured: %@',
    '未验证 — 拉取失败, 使用预设清单兜底': 'Not verified — fetch failed, using the built-in preset list',
    '本会话改动': 'Changes in this session',
    '本周': 'This week',
    '来自「%@」的快照 · 含 %lld 轮上下文': 'Snapshot from “%@” · %lld turns of context',
    '模型': 'Model',
    '模型与思考强度 (选中即期望, 下一回合生效)': 'Model and reasoning effort (a preference; applies to the next turn)',
    '模型由 MangoX 自管, spawn 时物化到 ~/.mangox/pi-config 供 pi 消费 (不碰 ~/.pi/agent)': 'MangoX owns the model list; it is materialized into ~/.mangox/pi-config at spawn time for pi to consume (your ~/.pi/agent is untouched)',
    '模式': 'Mode',
    '模式档位: 决定 agent 可用的工具与扩展 (下回合生效)': 'Mode: decides which tools and extensions the agent gets (applies next turn)',
    '此操作需要你的批准才能执行': 'This needs your approval to run',
    '每': 'Every',
    '每 %lld 分钟': 'Every %lld minutes',
    '每 %lld 小时': 'Every %lld hours',
    '每个在途任务是一个独立 pi 进程 (约 50MB), 请按机器负载设置': "Each task in flight is a separate pi process (about 50MB) — set this according to your machine's load",
    '每分钟': 'Every minute',
    '每周': 'Weekly',
    '每周%@ %@': 'Weekly on %@ %@',
    '每天': 'Daily',
    '每天 %@': 'Daily at %@',
    '每小时': 'Hourly',
    '注入块已是最新': 'Injected block is up to date',
    '浅色': 'Light',
    '测试中…': 'Testing…',
    '测试连接': 'Test connection',
    '消息落库': 'Persist messages',
    '深色': 'Dark',
    # 专名，中英同名 —— 但仍要进表：否则 gen_strings --check 报「源码有、词表无」。
    'EVA': 'EVA',
    '添加附件': 'Add attachment',
    '源会话回合进行中，结束后再发起侧问': 'A turn is running in the source session; wait for it to finish before starting a side chat',
    '源会话快照 · 含 %lld 轮上下文 · %@ fork · 主线新消息不同步': 'Source session snapshot · %lld turns of context · forked %@ · new messages in the main line do not sync',
    '点击复制 hash: %@': 'Click to copy hash: %@',
    '点击查看大图': 'Click to view full size',
    '生成中…': 'Generating…',
    '由此侧问': 'Side chat from here',
    '由此侧问 (含 Turn %lld 及之前)': 'Side chat from here (up to and including turn %lld)',
    '目标会话已不存在, 捕获未发送': 'The target session no longer exists; capture not sent',
    '直接提问，模型已了解源会话上下文': "Ask directly — the model already knows the source session's context",
    '知识': 'Knowledge',
    '知识库/记忆: 当前会话注入条数': 'Knowledge base / memory: entries injected into this session',
    '移除': 'Remove',
    '立即备份': 'Back up now',
    '等待': 'Waiting',
    '等待审批': 'Awaiting approval',
    '给 MangoX 发消息…': 'Message MangoX…',
    '编辑内容后采纳, 转为正式条目 (需重启引擎生效)': 'Edit and accept to turn it into a proper entry (restart the engine to apply)',
    '缺 IMAP 主机': 'IMAP host missing',
    '缺 SMTP 主机': 'SMTP host missing',
    '缺少 Message-ID': 'Missing Message-ID',
    '网易 126 邮箱': 'NetEase 126 Mail',
    '网易 163 邮箱': 'NetEase 163 Mail',
    '网页版邮箱「设置 → IMAP/SMTP」开启服务, 手机验证后得到授权码 —— 用它当密码, 不是登录密码': 'In the web mailbox, open Settings → IMAP/SMTP, enable the service, verify by phone and copy the app password — use that as the password, not your login password',
    '网页版邮箱「设置 → 客户端设置」开启 IMAP/SMTP, 生成客户端专用密码 —— 用它当密码, 不是登录密码': 'In the web mailbox, open Settings → Client settings, enable IMAP/SMTP and generate a client-specific password — use that as the password, not your login password',
    '网页版邮箱「设置 → 账户」开启 IMAP/SMTP 服务, 短信验证后得到授权码 —— 用它当密码, 不是登录密码': 'In the web mailbox, open Settings → Account, enable IMAP/SMTP and verify by SMS to get the app password — use that as the password, not your login password',
    '自定义': 'Custom',
    '自定义 provider: 填 Base URL, 可选测试': 'Custom provider: fill in the base URL, testing is optional',
    '自定义…': 'Custom…',
    '解析失败: %@': 'Parsing failed: %@',
    '认证失败, 检查授权码%@': 'Authentication failed — check the app password%@',
    '记忆': 'Memory',
    '设置': 'Settings',
    '设置…': 'Settings…',
    '该会话回合在途, 捕获未发送': 'A turn is in flight in this session; capture not sent',
    '该邮件缺 IMAP UID': 'This message has no IMAP UID',
    '该项目下的所有会话与消息记录将一并删除, 此操作不可撤销。': 'All sessions and messages under this project will be deleted too; this cannot be undone.',
    '该预设需要 API Key': 'This preset needs an API key',
    '语言 (Language)': 'Language',
    '请看图': 'See the image',
    '账号缺授权码': 'Account has no app password',
    '超过上限时: 会话发送被拒绝并提示; 定时任务到点会跳过并在日志会话记录原因。': 'When over the limit: sends in sessions are refused with a message, and scheduled tasks skip that run and record the reason in the log session.',
    '跟随系统': 'Follow system',
    '跟随系统 = 由 macOS 的浅色/深色设置决定; 切换立即生效, 影响全 App (含迷你台)。EVA 是深色专属的一套近黑紫皮肤, 选中即锁深色 (没有浅色版)。': 'Follow system = decided by macOS light/dark; switching applies immediately across the app (task bar included). EVA is a dark-only near-black purple skin - picking it locks dark (there is no light variant).',
    '跟随系统 = 由 macOS 的语言设置决定; 切换立即生效, 影响全 App (含迷你台与快速捕获)。系统级文案 (菜单栏 / 系统弹窗) 仍随系统语言, 重启后完全一致。': 'Follow system = decided by the macOS language setting; switching applies immediately across the app (task bar and quick capture included). System-level text (menu bar, system dialogs) still follows the system language and matches after a restart.',
    '输出': 'Output',
    '迁移': 'Migrate',
    '过滤文件…': 'Filter files…',
    '运行中': 'Running',
    '运行中…': 'Running…',
    '还原主窗口': 'Restore main window',
    '连接失败: %@': 'Connection failed: %@',
    '连接超时': 'Connection timed out',
    '远程驱动档不允许操作界面': 'The remote-driven mode does not allow operating the UI',
    '追加-': 'Append-',
    '追加-%@': 'Append-%@',
    '选择': 'Choose',
    '选择或导入一个插件': 'Choose or import an extension',
    '选择模型': 'Choose a model',
    '选择目录…': 'Choose a directory…',
    '选择要附加的文件': 'Choose files to attach',
    '家目录': 'Home',
    '选择项目': 'Choose a project',
    '选择项目文件夹 (将作为 Agent 工作目录)': "Choose the project folder (used as the agent's working directory)",
    '选择预设, 填 Key 后测试连接': 'Pick a preset, enter the key and test the connection',
    '重启 pi 进程以加载最新的启用列表': 'Restart the pi process to load the latest enable list',
    '重启引擎生效': 'Restart the engine to apply',
    '重启引擎生效 (知识改动将注入)': 'Restart the engine to apply (knowledge changes are injected)',
    '重命名': 'Rename',
    '重新生成': 'Regenerate',
    '重新读取': 'Reread',
    '重试 %lld/%lld · %llds 后': 'Retry %lld/%lld · in %llds',
    '错误': 'Error',
    '间隔': 'Interval',
    '阿里云邮箱': 'Alibaba Cloud Mail',
    '附加文件…': 'Attach files…',
    '非只读命令': 'non-read-only command',
    '项目': 'Project',
    '项目操作': 'Project actions',
    '预设': 'Preset',
    '首次运行前为空; agent 运行后会把关键进展写在这里, 也可手动编辑干预任务方向…': 'Empty before the first run; the agent writes key progress here and you can edit it by hand to steer the task…',
    '高级': 'Advanced',

    # ---- P11.1 注入与记忆 (载荷表 / 五类标签 / key 保留集合) ----
    '(无注入内容)': '(no injected content)',
    '整篇拿走 —— markdown 预览里的选中是逐块的, 没有一次选完整篇的选法': 'Take the whole thing — selection in the markdown preview is per block, so there is no way to select it all in one go',
    '用户': 'User',
    '事实': 'Fact',
    '人格': 'Persona',
    '只读显示本轮真正发出去的注入块 —— 门禁绿 ≠ 改对了': 'Read-only view of the injection block actually sent this turn — a green gate does not mean it is right',
    '命中统计将在启用后生效': 'Hit stats take effect once enabled',
    '改动未生效 · 重启引擎': 'Changes not live · restart the engine',
    '教训': 'Lesson',
    '本次注入 (只读)': "This turn's injection (read-only)",
    '查看本次注入': "View this turn's injection",
    '注入块在 spawn 期生效; 点此重启引擎立刻生效': 'The injection block takes effect at spawn; restart the engine to apply it now',
    '硬规': 'Rule',

    # ---- 编辑器 (P11.2d 2026-09-22: 「更多设置」折叠区整块撤下, 只剩作用域+标题+正文; 见 KnowledgeView) ----
    '标题（可留空）': 'Title (optional)',
    '写点值得记住的东西…': 'Write down something worth remembering…',
    '每轮都带上': 'Every turn',
    '需要时才查': 'On demand',
    '每轮都带上 %lld 条 · %lld 字 / %lld 字': '%lld every turn · %lld / %lld chars',
    '需要时才查 %lld 条 · 不占预算': '%lld on demand · off budget',

    # ---- 组装告警 (2026-09-22: 由 KnowledgeStore 只出数据, 文案移到 View 侧拼) ----
    '常驻超限: %lld 条未进本轮 prompt (按 priority 从低到高降级): %@': "Over resident budget: %lld items skipped this turn's prompt (lowest priority dropped first): %@",
    '%lld 条与 persona pack 的 key 冲突, 已跳过注入: %@': '%lld items collide with a persona pack key and were skipped: %@',
    '去调 priority, 或把它改成「需要时才查」': 'Raise its priority, or switch it to “On demand”',
    # 2026-11-26: 常驻条目太重的建议条（不是闸 —— 注入照旧）。措辞刻意不写"超预算"，
    # 那会把人引去做降级，而他该做的是改按需。
    '每轮都在场: 常驻知识 %lld 字, 本轮注入共 %lld 字': 'Always in the room: %lld chars of resident knowledge out of %lld injected this turn',
    '它们没超预算、也没被丢掉 —— 只是每一轮都会被读一遍。把不常用到的改成「需要时才查」，它就不再整篇进场': 'Nothing overflowed and nothing was dropped — they are simply read again every single turn. Switch the rarely used ones to “On demand” and they stop coming in whole',
    # 2026-11-26: 状态栏那格的 tooltip —— `↑/↓` 是进程内的数, 这个数是跨重启的。
    '今日这一场已用 %lld token（这一轮的量逐轮落库，重启后仍在）': '%lld tokens spent in this conversation today (every turn is recorded, so it survives a restart)',

    # ---- P11.2a: persona pack 只读面 + 组装自检 ----
    # 自检告警 (①稳定段缺条 / ③静默丢弃 / ⑤persona 不在偏移 0)
    '人格段没有落在注入块最前 — 这是代码问题, 请反馈': 'The persona segment is not at the very front of the injection block — this is a code issue, please report it',
    'P11 §3.2: persona 段必须是独立第一段, 不参与排序与截尾': 'P11 §3.2: the persona segment must be the first standalone segment — it takes no part in ordering or truncation',
    '%lld 个人格文件 frontmatter 破损, 未注入且已禁止新建 key: %@': '%lld persona files have broken frontmatter — not injected, and creating keys is blocked: %@',
    '修好文件开头的 --- 收尾后自动恢复; 点行尾「文件」去打开目录': 'Closing the opening --- restores it automatically; click “File” at the row’s end to open the folder',
    '常驻硬规 %lld 条没进 prompt: %@': '%lld always-on rules did not make it into the prompt: %@',
    '稳定段永不参与降级 — 出现这条说明组装有 bug, 请反馈': 'The stable segment never takes part in degradation — seeing this means an assembly bug; please report it',
    '%lld 条常驻条目被静默丢弃: %@': '%lld always-on items were silently dropped: %@',
    '既不在 prompt 内、也不在降级清单里 — 这是 P11 要根除的那个缺陷': 'Neither in the prompt nor in the degraded list — exactly the defect P11 set out to remove',
    # P11.4 知识库档: 索引段的两条告警 (文案在 View 侧拼 —— 组装器只出数据)
    '知识库索引整段未进本轮 prompt (体积超预算): %@': 'The knowledge-base index did not fit this turn (over budget): %@',
    '索引宁缺勿残 — 残缺的索引会让你以为资料只有这些; 摘掉或停用一两个库即可恢复': 'A partial index is worse than none — it would read as “these are all the materials”. Unmount or disable a base or two to restore it',
    '已挂载的知识库 %lld 个没进索引: %@': '%lld mounted knowledge bases did not make it into the index: %@',
    '既不在索引里、也不是因预算缺席 — 这是组装 bug, 请反馈': 'Neither in the index nor skipped for budget — this is an assembly bug; please report it',
    # 左列 pack 行 / pack 只读编辑器
    '文件': 'File',
    '人格文件是只读真源, 去 Finder 打开编辑': 'Persona files are the read-only source of truth — open in Finder to edit',
    'frontmatter 破损': 'broken frontmatter',
    '打开目录': 'Open folder',
    '在 Finder 打开': 'Open in Finder',
    'frontmatter 破损 (开头的 --- 没有收尾): 该文件不进 prompt, 且已保守禁止新建 key。修好即恢复。': 'Broken frontmatter (the opening --- is never closed): this file is not injected, and creating any key is blocked. Fixing it restores both.',
    '(正文为空)': '(empty body)',
    # pack 编辑器那一行元信息 (原来的 chips 排已于 2026-09-22 删除, 见 KnowledgeView.packFactsRow)
    '占用 %lld 个保留 key': 'holds %lld reserved key(s)',
    '它没有声明 key（不锁任何名字）': 'It declares no keys (locks no names)',
    '它锁住这些 key，DB 条目里不能再用:': 'It locks these keys, which DB items can no longer use:',
    # 敏感档 (§5.3)
    # key 被拒 (域层只回数据, 文案在这里拼)
    '人格文件 frontmatter 破损 — 修好开头的 --- 收尾后再建带 key 的条目': 'Persona file frontmatter is broken — close the opening --- before creating items with a key',
    '该 key 由 persona pack 持有': 'This key is held by the persona pack',
    '请直接改那个文件': 'Please edit that file directly',
    'key 已被另一条占用': 'That key is already taken by another item',
    'key 全局唯一': 'keys are globally unique',
    '在 App 外改完文件后点这里; 已开着的会话仍需重启引擎才生效': 'Click here after editing files outside the app; running sessions still need an engine restart',

    # ---- 2026-09-22: 门修复后新显形的 7 条「活的漏译」 ----
    # 它们此前在**三道门里同时失明**, 原因是门本身的缺陷 (不是漏翻译):
    #   ① 纯 ASCII key (`priority %lld` / `Inbox「%@」: %@`) —— 旧判据是"字面量含汉字",
    #      于是三道门全都看不见 ⇒ 英文界面静默回落中文。
    #      (`priority %lld` 已于同日随 pack 编辑器 chips 清理下线 —— 案例留在这里, 条目不再需要)
    #   ② 以 `//` 开头的 key —— 旧注释剥离器是裸 `code.split('//')[0]`, 把字面量里的
    #      `//` 当注释起点, 字面量被切成未闭合的残句。词表对账 564/564 全绿而实际漏 5 条。
    # 两条都已按"改门, 不改症状"修在 `gen_strings.py` (LOOKUP_CALL 前缀判定 + strip_line_comment)。
    '// 无法读取源码': '// Cannot read the source',
    '// 文件过大 (>1 MB), 暂不支持预览': '// File too large (>1 MB) — preview not supported yet',
    '// 二进制文件或暂不支持的编码': '// Binary file, or an encoding not supported yet',
    '// 空文件': '// Empty file',

    # ---- 2026-09-22: P11.4b 三区结构 (常驻 / 自定义 / 知识库) ----
    # 左列分区轴从"层"换成"来源"后新增的三区标题。层降为**行内标记**, 且只在
    # "按需"(非缺省)时出现 —— 常驻是这两个区的常态, 每行都标一遍就是噪声。
    '常驻': 'Always on',
    # ---- 2026-09-22: P11.4b 知识库区 (挂载 / 描述必填 / 摘库) ----
    '这句话会进每轮 prompt 的索引 —— agent 靠它判断要不要来查这个目录。': 'This sentence goes into the index of every prompt — the agent uses it to decide whether to look into this directory.',
    '描述': 'Description',
    '扫到 %lld 个文档 (md / txt / html, 深度 ≤ 3)': '%lld documents found (md / txt / html, depth ≤ 3)',
    '这个目录里没有可读的文档': 'No readable documents in this directory',
    '已停用 —— 索引里不出现这个库': 'Disabled — this base does not appear in the index',
    '内置': 'Built-in',
    '摘掉这个库': 'Unmount this base',
    '摘掉知识库「%@」？': 'Unmount knowledge base “%@”?',
    '摘掉': 'Unmount',
    '只是不再挂载, 目录与里面的文件一个都不动。': 'It is only unmounted — the directory and every file inside stay untouched.',
    # ---- 2026-09-22: P11.4b 索引预览 (与注入同源) ----
    # 「逐字就是 agent 收到的」那句话是这一块存在的全部理由: 预览必须与注入调同一个函数,
    # 否则"预览说有 12 个文件、agent 实际看到 9 个"会安静地长出来。
    '索引预览': 'Index preview',
    '显示 %lld / 折省略 %lld · %lld 字': 'showing %lld / folded %lld · %lld chars',
    '这一段会进每轮 prompt 的索引段, 逐字就是 agent 收到的': 'This section goes into the index of every prompt, word for word as the agent receives it',
    '此刻不在 prompt 里 —— 索引整段进或整段不进, 它超出了本轮预算': 'Not in the prompt right now — the index goes in whole or not at all, and this one exceeded the round budget',
    '草稿还没保存 —— 下面的索引预览显示的是已保存的那句': 'Draft not saved yet — the index preview below shows the saved sentence',
    # ---- 2026-09-22: P11.4b pack 里 ondemand 文件的点名告警 (§3.2) ----
    # 措辞不许写成"不注入": 那听着正常。病在于它同时进不了索引 ⇒ 对模型隐形。
    '%lld 个人格文件是「按需」的, 模型不知道它们存在: %@': '%lld persona files are “on demand” — the model does not know they exist: %@',
    # ---- 2026-09-23: persona 段为空 / pack 文件读不出来 (§3.2) ----
    # 措辞不许写成"目录是空的": 那听着像个中性状态。真相是**人格本体一个字都没进 prompt**,
    # 所以两条主句都落在"本轮 prompt 里没有「我」"上 —— 那是这件事的实际后果。
    '人格目录不在 — 本轮 prompt 里没有「我」': 'The persona folder is not there — there is no “me” in this round’s prompt',
    '点「常驻」区头的文件夹按钮: 目录不在时会就地建出来; 若那个位置被同名文件占着, 请先移走它': 'Click the folder button in the “Always on” header: it creates the folder if it is missing; if a file of the same name occupies that spot, move it away first',
    '人格目录里没有可载入的 .md — 本轮 prompt 里没有「我」': 'No loadable .md in the persona folder — there is no “me” in this round’s prompt',
    '只收 .md (大小写敏感); 若你刚要删或改名, 这条就是唯一的线索': 'Only .md is picked up (case-sensitive); if you just deleted or renamed something, this line is the only trace of it',
    '%lld 个人格文件读不出来 (权限或编码), 内容未进 prompt: %@': '%lld persona files cannot be read (permissions or encoding) — their content is not in the prompt: %@',
    '文件还在磁盘上 — 用文本编辑器另存为 UTF-8 即可': 'The files are still on disk — re-save them as UTF-8 in a text editor',
    # ---- 2026-09-23: 行文案 = 文件名 + 出厂固定表（boss: "直接固定化就行"）----
    # 这三条是**出厂文案本身**，不是说明；英文侧刻意与文档里的官方口径对齐
    # （SOUL = persona/tone/boundaries → "Who I Am"）。顺序无所谓，表在 PersonaRowText 里。
    '我是谁': 'Who I Am',
    '我必须怎么做': 'My Rules',
    '你是谁': 'Who You Are',
    # 副标那半截：字数。不带千分位（与面板汇总的数字保持同一种写法，便于对照）
    '%lld 字': '%lld chars',
    # 缺省标题（无 "summary" 契约，故措辞是"是……"而不是"没写会怎样"）
    '行标题是文件名加上一句固定说明（如 SOUL.md - 我是谁）；表外的文件就只有文件名': 'A row title is the file name plus a fixed description (e.g. SOUL.md - Who I Am); files outside the list show only the file name',
    # ---- 2026-09-24: markdown 渲染层 (表格列对齐 / 图片块 / 代码块折行) ----
    # 折行开关：药丸标签是**名词**(开关名), 不写成动词短语 —— 亮起=开, 所以标签不随状态变
    '换行': 'Wrap',
    '长行折行显示': 'Fold long lines',
    # 外链图片：照实说明"没加载"，而不是静默留白
    '外链图片不在应用内加载': 'Remote images are not loaded in the app',
    # ---- 2026-09-24: 工具结果面 (传输层按 AgentToolResult 取 content[] 之后) ----
    # `细节` 是工具 `details` 兜底的**行标签** (只在正文缺失时出现 —— 见 PiRpcTransport.flattenDetails)
    '细节': 'Details',
    # 复制全部输出时图片的入列格式 (复制的内容跟随语言, 故这里的占位符也要进词表)
    '图片: %@': 'Image: %@',
    # ---- 2026-10-04: P12.1 引擎起不来的可见性 (pi 1.0 升级适配) ----
    # 三条判据: ① 说清**谁**死了 ② 带上可执行的下一步线索 (stderr / 路径) ③ 不承诺"重启就好"
    'Agent 引擎启动后立即退出 (退出码 %d)。': 'The agent engine exited right after starting (exit code %d).',
    'Agent 引擎已启动但一直没有响应。': 'The agent engine started but has not responded at all.',
    'Agent 引擎启动失败。': 'The agent engine failed to start.',
    '引擎 stderr 末尾几行:': 'Last lines of engine stderr:',
    '引擎没有输出任何 stderr。': 'The engine wrote nothing to stderr.',
    # 自查报告: 用户按 README 自己装了 pi 却仍判"不可用"时, 这行是他唯一的对照表
    '未找到可执行的 pi。已按顺序查找:': 'No executable pi found. Looked in this order:',
    'PATH 里没有 pi 时, App 发现不了托管安装以外的位置 (Nix / 自定义 prefix)。': 'If pi is not on PATH, the app cannot find locations outside the hosted install (Nix / custom prefix).',
    # 扩展抛错: 这是**引擎自己报的错**被原样上抛 (原实现把它落进 default 静默丢弃)。
    # 三个占位符 = 扩展名 / 事件名 / 引擎给的 error 正文 —— 一个都不能省, 否则用户无从下手。
    '扩展 %@ 在处理 %@ 时出错: %@': 'Extension %@ failed while handling %@: %@',
    # P12.2: 第三方扩展请求了 MangoX 不处理的界面方法 —— 回的是"取消"而不是瞎答。
    # 必须点名方法, 否则用户不知道是哪个提问被吞了。
    '扩展请求了 MangoX 不处理的「%@」界面, 已按「取消」应答。': 'Extension requested a "%@" prompt the app does not handle; answered "Cancel".',
    '新': 'New',
    '模型只保留 codemode 一个工具，其余全部经脚本内层调用 — 换一种调用范式，且会占用更多上下文。': 'Keeps codemode as the only tool the model sees; everything else is called from inside the script. A different calling paradigm, and it uses more context.',
    '老档位 · 行为不变': 'Older modes · unchanged',
    # P13 硬准入: 官方 /models 报了 id 但既无种子也无目录元数据 ⇒ 挡在候选之外。
    # 必须**点名**(%@): 只报个数字用户不知道是哪个, 分不清是拉取失败还是被拦。
    '%lld 个模型因缺元数据未列出: %@': '%lld models not listed — no metadata available: %@',
    # P13 手动更新 models.dev 目录 (设置 → 模型)。目录 7 天自动刷一次, 这是强制刷新的那条路。
    '更新模型目录': 'Refresh model catalog',
    '刷新中…': 'Refreshing…',
    '更新失败, 保留原目录': 'Update failed; kept the existing catalog',
    '目录为空, 点「更新模型目录」拉取': 'Catalog is empty — click Refresh model catalog',
    '目录: %lld 家 / %lld 条': 'Catalog: %lld providers / %lld models',
    '目录: %lld 家 / %lld 条, 已过期': 'Catalog: %lld providers / %lld models, stale',
    '已更新: %lld 家 / %lld 条': 'Updated: %lld providers / %lld models',
    # P13-d: 候选 = /models ∪ 未列出的种子。补丁行的行上标记(与 image/think 并列), 让来源不模糊。
    # ⚠️ 纯字符串 key —— 别加 title:/非字符串参数, 本地化不透明。
    '本地': 'Local',
    # ---- P15.1 笔记区 (2026-10-12: 两个固定根 + 索引行「标题 / 摘要 / 陈旧」) ----
    '%lld 天前': '%lld days ago',
    '%lld 天未更新': 'not updated for %lld days',
    '%lld 字节': '%lld bytes',
    '位置': 'Location',
    '大小': 'Size',
    '它们不进 prompt, 也进不了笔记索引 (pack 目录不在任何根的扫描路径下)。把内容写成一篇笔记即可': 'They enter neither the prompt nor the notes index (the pack directory is outside every root scan path). Write the content as a note instead',
    '摘要': 'Summary',
    '新建笔记': 'New note',
    '最后修改': 'Last modified',
    '笔记': 'Notes',
    '近 %lld 天内': 'within the last %lld days',
    '还没有常驻内容\\n点右上角 + 新建条目, 或用常驻区与笔记区的入口放入文件': 'Nothing always-on yet\\nUse + in the top right to add an entry, or use the resident and notes section entries to put files in place',
    # ---- P15.2 人写笔记 (2026-10-12: 可写编辑面 + 乐观并发 + 删除) ----
    # ⚠️ 「写入被拒」的文案不在这里 —— 那些 case 住在 Models/KnowledgeBase.swift,
    #    而该文件在 gen_strings.py 的 EXCLUDE_FILES 里 ⇒ 文案由 View 侧拼(见 noteRejectText)。
    'txt / html 没有 frontmatter — 标题就是文件名': 'txt / html have no frontmatter — the filename is the title',
    '仍然覆盖': 'Overwrite anyway',
    '内容没变时不会写盘, 也不会留下一条变更记录': 'Nothing is written when the content is unchanged, and no revision is recorded',
    '写一篇新笔记 (存到全局笔记目录, 下一轮组装就会带上它)': 'Write a new note (stored in the global notes directory; the next assembly picks it up)',
    '写盘失败 — 检查目录权限与磁盘空间': 'Write failed — check directory permissions and free space',
    '删除笔记「%@」？': 'Delete the note "%@"?',
    '在 Finder 中显示': 'Reveal in Finder',
    '已经有同名笔记了': 'A note with that name already exists',
    '当前内容会记进变更史; 文件移到「废纸篓」, 还能捞回来。': 'The current content goes into the revision history; the file moves to the Trash, so it can still be recovered.',
    '换一个标题': 'pick another title',
    '改完要点保存 —— 自动保存会把写了一半的句子也落盘, 还会跟你在外部编辑器里的改动抢。': 'Save explicitly — autosave would persist half-written sentences and race with your edits in an external editor.',
    '标题': 'Title',
    '标题不能为空': 'The title cannot be empty',
    '标题太长 — 上限 %lld 字': 'Title too long — limit is %lld characters',
    '标题就是文件名。存到全局笔记目录, 下一轮组装就会带上它; 项目笔记去项目目录里建。': 'The title is the filename. It goes into the global notes directory and the next assembly picks it up; create project notes inside the project directory.',
    '正文': 'Body',
    '移进「废纸篓」(还能捞回来); 当前内容先记进变更史': 'Move to the Trash (still recoverable); the current content is recorded in the revision history first',
    '笔记目录': 'Notes folder',
    '这一篇还是空的…': 'This note is still empty…',
    '这个路径不在笔记目录里': 'That path is outside the notes directory',
    '这篇在你编辑期间被外部改过 — 你的改动没有写盘': 'This note was changed externally while you were editing — your changes were not written',
    '这篇已经不在了 — 可能在 App 外被删掉或改名了': 'This note is gone — it may have been deleted or renamed outside the app',
    '重新载入（丢掉我的改动）': 'Reload (discard my changes)',

    # ── P15.3 (dream 提案面 / 任务页「立即运行」) ──────────────────────────────
    #    词表按**批次追加**（不保证全量码点序）: 这一块是 P15.3 的批, 跟上面 P11 / P15.2 的批并列。
    #    三类动作标记（增/并/换）是 10pt 小字 + 窄列的行内标记 ⇒ 英文取最短可用词; 对应的
    #    `frame(width: 14)` 已放宽为 `minWidth`（中文占位不变, 英文自然加宽而不被压住）。
    '%lld 个来源': '%lld sources',
    '为什么提': 'Reason',
    '会话': 'Session',
    '增': 'New',
    '并': 'Merge',
    '换': 'Swap',
    '提出时的指纹': 'Base hash',
    '提案': 'Proposal',
    '来源 · %lld 条': 'Sources · %lld',
    '目标': 'Target',
    '立即运行 (不等定时; 关掉开关也能跑)': 'Run now (ignores the schedule; works even when the toggle is off)',

    # ── P15.4 (审阅面: 版本史 / 来源 / 采纳 / 丢弃 / 并排 diff) ────────────────
    #    ⚠️ 同一批里**删掉**了三条 P15.2/P15.3 的旧文案: `… 还有 %lld 行` 与 `新内容`
    #    （被并排 diff 取代的单栏预览）· `这一批只看不拍 …`（P15.3 的免责声明, 现在有按钮了）。
    #    清词表不是洁癖: 孤儿词条会让 `--check` 长期报"已废弃", 而一条总在响的告警
    #    等于没有告警（同"门的判据本身可以是错的"那条）。
    #
    #    「你写的 / 它攒的」是**来源标记**的两态。为什么不是"人 / AI": 界面说的是"这篇笔记
    #    是谁攒出来的", 而 dream 的角色就是替你攒 —— 措辞要兑现这一点, 否则用户会以为它自己写了。
    #    `现在 / 采纳后` 是并排 diff 的两栏表头（窄列小字 ⇒ 取最短可用词）。
    '… 还有 %lld 条': '… %lld more',
    '你写的': 'You wrote it',
    '变更史 · %lld 条': 'History · %lld',
    '删掉这条提案; 磁盘上的笔记一个字节都不会动': 'Delete this proposal; nothing on disk will be touched',
    '它攒的': 'It gathered this',
    '左边是空的 —— 这是一篇**还不存在**的笔记(增)。': 'The left side is empty — this note does not exist yet (new).',
    '把这一份整篇写进上面那条目标; 被顶掉的那一版会进变更史': 'Write this whole text into the target above; the version it replaces goes to the history',
    '提于 %@': 'Proposed %@',
    '来源': 'Origin',
    '现在': 'Now',
    '采纳': 'Accept',
    '采纳前, 磁盘上的笔记一个字节都不会变 —— 上面那份 diff 只是「如果」。': 'Nothing on disk changes until you accept — the diff above is only a "what if".',
    '采纳后': 'After accepting',

    # ── P15.6b (2026-10-13: dream 的指令取出厂常量 ⇒ 编辑器那一栏只读) ─────────
    #    这一栏的**正文本身**是 `SchedulerService.dreamPrompt`（代码常量, 不进词表 —— 它是
    #    给模型看的指令, 不是 UI 文案; 且它里面含 `[笔记]` 这类**契约 token**, 本地化会破门）。
    #    这里只有**说明那句**: 告诉用户"为什么改不了", 否则这一栏看着像坏了。
    '出厂指令 · 随版本更新；本任务能改的是档期、开关与执行配置': 'Factory instruction · ships with the app version; what you can change for this task is its schedule, toggle and run configuration',

    # ── P15.6c (2026-10-13: dream 行的锁标记) ─────────────────────────────────
    #    这是**悬停提示**, 不是行内文字 —— 行内只有一个 SF Symbol（`lock.fill`）。
    #    文案必须把"锁的是什么"说全: dream **能改名 / 能改档期 / 能开关**, 只有**删除**与
    #    **指令正文**是锁的 ⇒ 一个笼统的"不可改"会让标记**比事实说得多**
    #    （同 P15.6b "这一栏在说谎"那条, 只是方向反过来）。
    'App 固定任务：不可删除；名字与档期照常可改': 'App-fixed task: it cannot be deleted; its name and schedule are still editable',

    # ── P15.7 (2026-10-13: dream 进 Plugins 面板 = 投影项 + 展开它注册的工具) ───
    #    `note_proposal` 这个**工具名不进词表** —— 它是**契约 token**（逐字进 pi 的
    #    `registerTool` 与模型看到的 tool schema），本地化会让面板与真实注册名对不上。
    #    面板里那一行因此是逐字显示的（同 `generatedContentPanelTitle` 那类理由）。
    #    这里两条都是**说明**: 解释"这一项为什么没有开关、为什么它不常开"。
    '按需加载': 'Loaded on demand',
    'App 内置扩展：只在需要它的那次运行里挂载，不是常开': 'App built-in extension: mounted only for the run that needs it, not always on',

    # ── P17 (2026-10-15: dream 的第四类动作 `delete`) ─────────────────────────
    #    前三类的行内标记是单字 New / Merge / Swap ⇒ 第四个也选一个短词。
    #    `Drop`（4 字母, 与 `Swap` 同长）—— 换成 `Delete` 会把标记列的 `minWidth: 16`
    #    撑开, 四行的标题起跑线就不再是一条竖线了。
    '删': 'Drop',
    '删掉这篇': 'Drop this note',
    '右边是空的 —— 采纳后这篇进系统废纸篓, 还能在那里捞回来。': 'The right side is empty — accepting moves this note to the system Trash, where you can still recover it.',
    '把这一篇移进系统废纸篓; 旧内容会先进变更史': 'Move this note to the system Trash; its old content is recorded in the change history first',

    # ── P17 · 运行可靠性: 睡眠/挂起漏跑清单 ──
    '已删除的任务': 'Deleted task',
    '忽略': 'Ignore',
    '最近 %@': 'Last %@',
    '漏 %lld 次': '%lld missed',
    '漏跑 %lld 个任务': '%lld tasks missed',
    '立刻补跑最近一次 (不等定时)': 'Run the most recent missed one now (without waiting)',
    '补跑': 'Catch up',
    '补跑只跑最近一次; 忽略 = 认下这批, 不再提示': 'Catch up runs only the most recent one; Ignore accepts this batch and stops asking',
    '认下这批漏跑, 不再提示': 'Accept these misses and stop asking',

    # ── P10.1b · 联网搜索 (自建博查扩展) ──
    '联网搜索 (博查 API Key)': 'Web search (Bocha API key)',
    '博查 API Key': 'Bocha API key',
    '配好 Key 才会挂上内置搜索扩展 (工具 bocha_web_search); Key 存 Keychain, 只在 spawn 时以环境变量注入 pi 进程, 不落盘': 'The built-in search extension (tool bocha_web_search) is mounted only once a key is set; the key lives in the Keychain and is passed to the pi process as an environment variable at spawn time, never written to disk',
    '已保存 (重新输入可覆盖)': 'Saved (type a new key to replace)',
    '未配置 —— 博查搜索不可用': 'Not configured - Bocha search unavailable',
    '未配置 Key': 'No key set',
    '联网搜索扩展没配博查 API Key —— 挂上它也只会每次调用都回「未启用」, 所以不挂。在 设置 → 集成 里填一个 Key 并保存, 它就会挂上。': 'The web search extension has no Bocha API key set - mounting it would only make every call answer not enabled, so it stays unmounted. Enter a key under Settings - Integrations and save; it gets mounted right away.',

    # ── 2026-12-03 · DeepSeek 联网 (第二个搜索源, 交叉比对) ──
    '交叉比对搜索 (DeepSeek API Key)': 'Cross-check search (DeepSeek API key)',
    'DeepSeek 搜索 Key': 'DeepSeek search key',
    '配好 Key 才会挂上第二个搜索扩展 (工具 deepseek_web_search / deepseek_web_fetch); 与博查是两把独立的 Key, 同一把 DeepSeek Key 可以两处都填': 'The second search extension (tools deepseek_web_search / deepseek_web_fetch) is mounted only once a key is set; it is a separate key from Bocha, and the same DeepSeek key works in both places',
    '未配置 —— 交叉比对搜索不可用': 'Not configured - cross-check search unavailable',
    'DeepSeek 联网扩展没配 DeepSeek 搜索 Key —— 挂上它也只会每次调用都回「未启用」, 所以不挂。在 设置 → 集成 里填一把 Key 并保存, 它就会挂上（与博查那把是两个独立的 Key）。': 'The DeepSeek web extension has no DeepSeek search key set - mounting it would only make every call answer not enabled, so it stays unmounted. Enter a key under Settings - Integrations and save; it gets mounted right away. It is a separate key from the Bocha one.',

    # ── 2026-10-19 · 用户消息折叠 (长输入不再原样铺满对话区) ──
    # ⚠️ `%lld` 是 `String(format:)` 的说明符, 位置与个数必须与中文一致。
    '还有 %lld 行 · 展开': '%lld more lines · Expand',
    '内容较长 · 展开': 'Long content · Expand',
    '收起': 'Collapse',
    '展开': 'Expand',
    # 2026-12-07 · 名册的空节合并成一行（团队页紧凑化）
    '另外 %lld 组 · %lld 人不需要处理': '%lld more groups · %lld people need no attention',
    # 2026-11-04 · 长代码块的展开/收起（C3）。「收起」上面已有，这里只补另一半。
    '全文': 'Full text',
    '展开整段代码': 'Expand the whole code block',

    # ── 2026-10-19 · 中英文切换不生效的那批串 (硬编码英文 / 档位名 / 页眉) ──
    # 背景: 两道本地化门都只扫**含汉字**的字面量 ⇒ 硬编码英文在中文模式下是漏译、
    # 在英文模式下"看起来对", 于是**永远不会红**。boss 拍板: 全部支持切换。
    # ⚠️ `新对话` 是 `defaultConversationTitle` 的**显示映射**, 哨兵值本身仍是 `New chat`
    #    (库里已有那种行, 且它是 `autoTitleIfNeeded` 的判据)。
    '新对话': 'New chat',
    '插件': 'Plugins',
    '注入量': 'PAYLOAD',
    '刚刚': 'now',
    '%lld 分钟': '%lldm',
    '%lld 小时': '%lldh',
    '%lld 天': '%lldd',
    '需要审批': 'Ask for approval',
    '选择项目…': 'Choose project…',
    '极简': 'Minimal',
    'Codemode': 'Codemode',
    '交互': 'Interactive',
    '自动放行': 'Auto allow',
    '自动裁决': 'Auto judge',
    # 思考强度七档 —— `关闭` 已被按钮占着 (值 = Close), 故 off 用单字 `关`。
    '关': 'Off',
    '低': 'Low',
    '中': 'Medium',
    '高': 'High',
    '超高': 'Extra High',
    '最高': 'Max',
    '对话': 'Chat',
    '轨迹': 'Trace',
    '耗时': 'Duration',
    '轮次': 'Turns',
    '调用': 'Calls',
    '上下文': 'Context',
    '输入': 'In',
    '缓存': 'Cache',
    '这条请求的缓存命中率 = 命中 token ÷ (输入 + 命中)':
        'Cache hit rate for this call = cached ÷ (input + cached)',
    '计划提问': 'Plan question',
    '确认计划': 'Confirm plan',
    #  2026-11-04：卡上两个按钮都还没接引擎 ⇒ 禁用 + 明说（禁用的按钮不带原因就是无声死胡同）。
    '计划确认还没接上引擎 —— 目前只作展示': 'Plan confirmation is not wired up yet — this card is display only for now',
    '推荐': 'Recommended',
    '自定义回答…': 'Custom answer…',
    '第 %lld 轮': 'Turn %lld',
    '侧问 · %@': 'Side · %@',
    # ── 第三道门（scan_english）建起来后由它自己挖出来的第二批 ──
    #  `TraceSegment` 三段 + `EditorKind` 三种触发源 + 时长单位; 全是"返回位置"形态的
    #  `case .x: "English"`, 前两道门（只扫汉字）与第一版 scan_english（把无空格串当符号名）
    #  都看不见。
    '消息': 'Messages',
    '详情': 'Details',
    '接口地址': 'Base URL',
    '<1 秒': '<1s',
    '%lld 分 %lld 秒': '%lldm %llds',
    '%lld 小时 %lld 分': '%lldh %lldm',
    # ── 2026-10-19 收口：nav 用全称、档位名带「模式」 ──
    #  nav 与页眉**故意不同 key**: 侧栏要认得出（「知识库」「定时任务」），
    #  页眉是 11pt 全会大写的短标签（「知识」「定时」），两处语境不同不该共用一个词。
    '知识库': 'Knowledge',
    '定时任务': 'Scheduled',
    '极简模式': 'Minimal mode',
    '常规模式': 'Standard mode',
    '完整模式': 'Full mode',
    #  `.textCase(.uppercase)` 在调用点恢复英文的 USER / ASSISTANT / MODEL 观感;
    #  中文没有大小写 ⇒ no-op。`模型`/`用户` 复用既有 key（同一概念不造第二个词）。
    '助手': 'Assistant',
    # ── 2026-10-21 定向 dream（侧栏《由此 Dream》+ 二次确认弹窗）──
    #  `由此 Dream` 与 `由此侧问`: 'Side chat from here' 同族 ⇒ `Dream from here`。
    #  ⚠️ 一个字符串只放一个占位符（本仓 L10n 硬规矩）⇒ 弹窗里「正文 · 回合」
    #     「送入 / 预算」都是**两段独立 key 拼起来**的，别在这里合成一条多占位符。
    '由此 Dream': 'Dream from here',
    '开始 Dream': 'Start Dream',
    '这是单独一次，不会移动每日 dream 的时间窗口。': 'One-off run — it will not shift the daily dream window.',
    '%@ 字': '%@ chars',
    '%lld 个回合': '%lld turns',
    # ⚠️ 这里不能写 `归属`: 那个 key 已被 P20 的队伍归属占着（值 `Under`）。同一份字典里
    #    两个同名 key 会让**后一个静默覆盖前一个** —— 实测踩过: Dream 那张确认卡英文显示成
    #    `Under: ~/.mangox/note`。语义是「这条提案落到哪个笔记根」，故用 `去处`。
    '去处': 'Goes to',
    '产出': 'Output',
    '只出提案，不改任何文件': 'Proposals only, no files touched',
    '送入 %@ 字': '%@ chars in',
    '预算 %@ 字': 'budget %@ chars',
    '超出预算：只会做最近 %@ 字，前面的回合会被省略。':
        'Over budget: only the latest %@ chars are used, earlier turns are skipped.',
    '这一场只有工具输出，没有可提炼的内容。': 'This session has only tool output — nothing to distill.',
    '这一场没有可提炼的正文（只有工具输出）': 'No text to distill here (tool output only)',
    '已开始 dream：%@': 'Dream started: %@',
    '上一场 dream 还在跑，等它结束再试':
        'Another dream is still running — try again when it finishes',
    '找不到 dream 任务，去定时页看看': 'No dream task found — check Scheduled',
    'dream 完成：%lld 条提案待审': 'Dream done: %lld proposals to review',
    # ── 2026-10-21 侧问选点（P6.3.3，`由此侧问` 的二次确认弹窗）──
    #  `整场` 是列表第一行（= `upTo: nil`，零拷贝），`零拷贝` 是它右边那句小字。
    #  `由此处侧问` 与菜单项 `由此侧问` 是两个 key: 标题是**功能名**、按钮是**动作** ——
    #  中文能靠"处"字分开，英文就别硬凑成一个词组了。
    '选一轮：那一轮及之前的对话都会带进侧问。':
        'Pick a turn: it and everything before it is carried into the side chat.',
    '整场': 'Entire session',
    '零拷贝': 'No copy',
    '（只有图片）': '(images only)',
    '这个会话还没说过话，侧问会带一个空上下文。':
        'This session has no messages yet — the side chat will start empty.',
    '将带上 %lld 轮源会话上下文': 'Carries %lld turns of source context',
    '由此处侧问': 'Start side chat',
    # ── 2026-10-21 空回合 (引擎正常收尾却零产出) ──
    #  ⚠️ 两条**分开写**而不是一条带可选占位符: 一个字符串只放一个占位符 (本仓 L10n 硬规矩)。
    #  第一句点名模型 (它才是"为什么空"的答案), 第二句只能给下一步线索 —— 没有名字可点。
    '引擎返回了空回合 · 模型 %@ 可能不存在或已下线':
        'The engine returned an empty turn · model %@ may not exist or is no longer available',
    '引擎返回了空回合 · 引擎没有返回任何内容, 请检查模型与凭据':
        'The engine returned an empty turn — nothing came back; check the model and credentials',
    # ── 2026-10-22 分享成图片 (正文 → 图片 → 剪贴板) ──
    #  ⚠️ 三条**分开写**: 按钮的四态各是一句话 (分享 / 已复制图片 / 太长 / 出图失败),
    #     不拼成一条带占位符的 —— 状态词不该靠插值拼出来, 拼出来就没法各语言分别措辞。
    #  `太长 · 改用复制` 里的"复制"指的是**左边那个「复制」按钮** (分享不出来时它是出口)。
    '分享': 'Share',
    '已复制图片': 'Image copied',
    '太长 · 改用复制': 'Too long · copy text',
    '出图失败': 'Could not create the image',
    '把这条回复存成图片放进剪贴板': 'Save this reply as an image on the clipboard',
    #  2026-11-26 带网页预览: 第五态是「正在截那一张图」; 另一条是降级时的说明。
    '出图中…': 'Rendering…',
    '正文太长 · 网页未出图': 'Text too long · web page not rendered',

    # ── 2026-10-22 工作区重设计 (文件 / 改动 / 预览 三个固定 tab) ──
    #  tab 名**独立取词**: `文件` 复用既有 key (那里是"这行是个文件"的名词标记,
    #  与这里的"文件列表"是同一个概念, 不造第二个词); 改动/预览是新的。
    #  `本会话改动` 与 `工作区改动` 是**两个不同的小节** —— 前者按 agent 触达算、后者按
    #  git 算, 同屏并排, 英文不能都叫 Changes, 否则看不出它们是两笔账。
    '改动': 'Changes',
    '预览': 'Preview',
    # 2026-11-26: 对话区的 html 预览卡（生成完当场看得见效果）。
    '放大': 'Enlarge',
    '在浏览器打开': 'Open in browser',
    '文件不在了（可能这一轮又把它删了）': 'The file is gone (this turn may have deleted it again)',
    '这个页面没能加载出来（文件太大或编码不对）': 'This page could not be loaded (file too large or wrong encoding)',
    '工作区改动': 'Working tree',
    #  两段是**不重叠**的两笔账: 上段是 agent 这轮碰过的, 下段是"其余的脏文件"。
    #  所以英文不能也叫 Changes —— 并列时看不出它们是两笔账。
    '其它改动': 'Other changes',
    '本会话还没有改动': 'No changes in this session yet',
    'agent 每改一个文件, 这里就会多一行': 'Every file the agent touches adds a row here',
    #  逐行渲染之后跨行拖选没了 ⇒ 整篇复制的出口是这个按钮, 它得在标题栏上说得清。
    #  ⚠️ 同一个 key 在 `KnowledgeView`（笔记预览）与 `FilePreviewView`（文件预览）两处用 ——
    #     两边都是"整篇拿走"，所以译文取 "Copy all"。**这个 key 只许有一条**, 字面意思不同就该
    #     换 key, 不许在同一张表里写两条不同译文（后来那条会静默取胜, 而先看源码的人以为它是另一句）。
    '复制全文': 'Copy all',
    '还没有打开文件': 'No file open',
    '在「文件」或「改动」里点一行': 'Pick a row under File or Changes',

    # ── 2026-10-22 轮末的账 ──
    #  一轮讲完记一次账。**没有成功/失败** —— 那是工具行的语法, 一轮对话没有退出码。
    #  单复数分开取词 (1 file / N files): 一个数字套一句英文在 n=1 时就是错的。
    '本轮': 'This turn',
    '1 个文件': '1 file',
    '%lld 个文件': '%lld files',
    '1 次调用': '1 call',
    '%lld 次调用': '%lld calls',
    #  `token` 中文界面里也照写英文 —— 它是这个领域的通用词, 硬翻反而要多解释一次。
    'tokens': 'tokens',
    '还有 %lld 个': '%lld more',
    #  这一行要能区分"没改"和"不知道" —— 只在弹窗里说, 行上不占位。
    '本次没有改动文件': 'No files changed this turn',
    #  落点是工作区的**改动 tab** (账单说的就是改动), 所以不能只说"打开工作区"。
    '在工作区打开': 'Open in workspace',
    '这一轮花了什么': 'What this turn cost',
    # 锁屏运行 (2026-10-27) —— ⚠️ 文案要给**普通人**读: 不出现 "assertion / child process /
    # scheduling" 这类词 (boss: "『断言』『pi子进程』等描述过于专业")。
    '允许锁屏运行': 'Allow running while locked',
    '有任务在跑时不让电脑休眠，跑完自动恢复；没任务时照常休眠':
        'Keeps the computer awake while a task is running and lets it sleep again afterwards',
    '不保持唤醒': 'Let it sleep',
    '熄屏后保持唤醒': 'Stay awake',
    '选择锁屏后是否让电脑保持唤醒': 'Choose whether the computer stays awake after the screen locks',
    '保持屏幕常亮': 'Keep screen on',
    '熄屏后保持唤醒 = 屏幕可以熄灭，电脑不睡；保持屏幕常亮 = 连屏幕也不熄灭（更费电）。':
        'Stay awake = the screen may turn off but the computer keeps running; '
        'Keep screen on = the screen stays lit as well (uses more power).',
    '只保证 MangoX 自己不被休眠打断。任务实际是在后台进程里跑的，系统会不会让它变慢，这条设置影响不到。':
        'This only keeps MangoX itself from being interrupted by sleep. Tasks actually run in the '
        'background, and this setting cannot affect whether the system slows them down.',
    ' (值:\\"%@\\")': ' (value: %@)',
    '# 快照 · 前台:%@ · 窗口:%@': '# Snapshot · front:%@ · window:%@',
    '%lld 个': '%lld',
    '— 变化:': '— Changes:',
    '— 变化:文本上没看出变化(界面可能已经动了 —— 选中、高亮这类只改颜色, 我读不到)': '— Changes: no text change I can see (the UI may well have moved — selection or highlight only repaints, and I cannot read that)',
    '… 中间 %lld 项未显示 (渲染上限 %@ 项: 顶部固定区/工具栏已优先保住, 其余仍受这个上限约束 —— 重读也一样)': '… %lld hidden in the middle (render cap %@ items: the top fixed area / toolbar is kept first, the rest still obeys this cap — re-reading is the same)',
    '… 还有 %lld 项未显示 (渲染上限 %@ 项: 我一直只能给出 %@ 行, 重读也一样 —— 要看到后面那些, 先按编号把占地方的那块收起来)': '… %lld more not shown (render cap %@ items: I can only ever give you %@ lines, re-reading is the same — to reach the rest, collapse the part that takes up room by its number)',
    '下单': 'Place order',
    '不保存': 'Dont Save',
    '付款': 'Payment',
    '保存更改': 'Save changes',
    '刷新': 'Refresh',
    '去结算': 'Checkout',
    '已关闭 —— 这个工具不会挂上, 模型看不到它': 'Off — this tool is not mounted, so the model never sees it',
    '开了但一个都没勾 ⇒ 所有会话都用不了 (空 = 不开放, 不是全都行)': 'On, but nothing is ticked, so no session can use it (empty means not open, not everything)',
    '彻底删除': 'Delete permanently',
    '提交订单': 'Submit order',
    '支付': 'Pay',
    '改:': 'Changed:',
    '新增:': 'Added:',
    '未保存': 'Unsaved changes',
    '格式化': 'Format',
    '永久删除': 'Erase',
    '消失:': 'Removed:',
    '清空废纸篓': 'Empty Trash',
    '确认支付': 'Confirm payment',

    '确认购买': 'Confirm purchase',
    '立即删除': 'Delete now',
    '立即购买': 'Buy now',
    '要保存': 'Save',
    '这一步是永久删除(不进废纸篓), 无法恢复 ⇒ 我不点。要删的话请你自己来, 或者告诉我改用「移到废纸篓」。': 'This deletes permanently (it skips the Trash) and cannot be undone, so I will not click it. Delete it yourself, or tell me to move it to the Trash instead.',
    '这一步涉及付款/下单 ⇒ 我不点。金额与对象要你自己确认过才行。': 'This is a payment or an order, so I will not click it. You need to confirm the amount and the recipient yourself.',
    '这里有未保存的修改, 我不能替你决定保存还是丢弃 ⇒ 我点了「取消」, 等你来处理。': 'There are unsaved changes and I cannot decide for you whether to keep or discard them, so I clicked Cancel and left it to you.',
    '这里有未保存的修改, 而且这个弹窗没有「取消」键 ⇒ 我什么都不点, 等你来处理。': 'There are unsaved changes, and this prompt has no Cancel button, so I clicked nothing and left it to you.',
    ' 未选': ' none',
    ' 电脑': ' Computer',
    '关闭电脑操作': 'Turn off computer use',
    '开启电脑操作': 'Turn on computer use',
    '还没勾选任何应用 ⇒ 所有会话都用不了': 'No app ticked yet ⇒ no session can use it',
    '选择能读的应用…': 'Choose which apps can be read…',
    '没有可勾的应用': 'No apps to select',
    '只列真机量过的应用：内置的几个恒列，第三方的（如 Chrome）装了才会出现。大部分在手册里写了怎么读、哪些事做不到；别的应用界面差异太大，量不准，先不开。': 'Only apps measured on a real machine: the built-in ones are always listed, third-party ones (such as Chrome) appear only when installed. Most have a manual saying how to read them and what they cannot do; other apps vary too much to measure reliably, so they stay closed for now.',
    '免手册（界面极简，量一次就穷尽）：%@': 'No manual needed (tiny UI, one measurement covers it): %@',
    '电脑操作': 'Computer use',
    '读与操作哪些应用': 'Which apps can be read or acted on',
    '可读': 'Read',
    '可操作': 'Act',
    '不可操作': 'Read-only',
    '口令 / 系统设置类应用: 只读, 永远不给操作权限': 'Password managers and System Settings stay read-only — acting is never allowed',
    ' · 当前前台': ' · frontmost',
    ' ⇒ 没动。重新读一次再决定。': ' ⇒ nothing was done. Read again before deciding.',
    ' 字)': ' chars)',
    '#%@ 在这份快照里查不到对应元素 ⇒ 没动。重新读一次。': '#%@ has no matching element in this snapshot ⇒ nothing was done. Read again.',
    '#%@ 属于旧快照(你手上 seq=%@, 现在是 %@)': '#%@ belongs to an older snapshot (you hold seq=%@, it is %@ now)',
    '「%@」不在开放名单里 ⇒ 我不动它。': '%@ is not on the open list ⇒ I will not touch it.',
    '「%@」只开了「读」, 没开「操作」⇒ 我不动它。': 'Only Read is enabled for %@, not Act ⇒ I will not touch it.',
    '「%@」按不了 —— %@ ⇒ 没动。': 'Cannot press %@ — %@ ⇒ nothing was done.',
    '「%@」是 %@, ': '%@ is %@, ',
    '「%@」是口令/系统类应用 ⇒ 我永远不操作它, 只读。': '%@ is a password manager or a system app ⇒ it stays read-only, always.',
    '不是能写字的地方 ⇒ 我不往里写。': ' is not a field you can type into ⇒ I will not write there.',
    '写': 'Write',
    '写 #': 'Write #',
    '它一个动作都不提供': 'it offers no actions at all',
    '它能做的只有：': 'the only thing it offers is ',
    '按': 'Press',
    '按 #': 'Press #',
    '编号只对刚才那一次读有效, 重新读一次。': 'Item numbers are only valid for the read that produced them — read again.',
    '要写的内容是空的 ⇒ 没动。清空某一栏请你自己来。': 'The text to write is empty ⇒ nothing was done. Clearing a field is your call.',
    '要写的内容有 %lld 个字, 超过 %@ 的上限 ⇒ 没写。': 'The text is %lld characters, over the %@ limit ⇒ nothing was written.',
    '要让它能动, 请在 设置 › 集成 › 电脑操作 里给它开「可操作」。': 'To let it act, tick Act for it under Settings › Integrations › Computer use.',
    '读': 'Read',
    '这么长的东西多半是搞错了对象。': 'That much text usually means the wrong field was picked.',
    '这份快照里没有 #%@(一共 %@ 项) ⇒ 没动。': 'This snapshot has no #%@ (it has %@ items) ⇒ nothing was done.',
    '这是密码框 ⇒ 我不往里写任何东西。': 'This is a password field ⇒ I will not write anything into it.',
    '这个对话建立时就钉住了工具表，看不到后来新增的 %@。新建一个会话就能用。': 'This conversation pinned its tool list when it started, so it never sees %@ added later. Start a new conversation to pick them up.',
    '在当前项目下开一个新会话, 它会拿到最新的工具表': 'Start a new conversation in this project — it will see the latest tool list',
    '电脑操作已开启 (全局): 常规与完整模式的会话都能读你勾过的应用界面 — 再点一次关闭': 'Computer use is on (global): sessions in Standard or Full mode can read the apps you ticked — click again to turn it off',
    '电脑操作已关闭: 打开后常规与完整模式的会话都能读你勾过的应用界面 (下一回合生效)': 'Computer use is off: turning it on lets sessions in Standard or Full mode read the apps you ticked (takes effect next turn)',
    '常规与完整模式的会话都能用 (不是只对当前会话); 改完勾选, 下一次对话才生效': 'Sessions in Standard or Full mode can use this (not just the current one). Ticked changes take effect on the next turn.',
    '「%@」还没勾「可操作」⇒ 没动它。到「设置 → 电脑操作」里给这个 App 勾上': '%@ is not marked actable ⇒ I did not touch it. Tick it under Settings → Computer actions.',
    '「%@」还没勾「可读」⇒ 没打开它。到「设置 → 电脑操作」里给这个 App 勾上': '%@ is not marked readable ⇒ I did not open it. Tick it under Settings → Computer actions.',
    # 审批卡那一行 (JS 扩展侧拼的, 与 `按 #` / `写 #` / ` · 当前前台` 同一族)
    '打开': 'Open',
    '打开 (没说哪个 App)': 'Open (no app named)',
    # P18 批 2f: `focus` / `scroll` 两个 op 的判据话术 + 卡片那一行。
    # ⚠️ 判据的回执**进的是模型的上下文**, 译文只是为了让「界面语言 = 英文」时词表不留空洞;
    #    运行时它们照旧走中文(同上面那条"落库文案恒中文"的族)。
    '「%@」不接受聚焦(系统说这个控件的焦点不可设) ⇒ 没动。': '%@ will not take focus (the system says its focus attribute is not settable) ⇒ nothing was done.',
    '要写内容请直接 setValue; 它连 AXValue 也不吃的话, 说明这类 App 只能靠': 'To write into it, use setValue directly; if it will not take AXValue either, that app only responds to ',
    '坐标点击(还没做) —— 那就如实告诉用户。': 'coordinate clicks, which are not implemented yet — tell the user that plainly.',
    'scroll 要说清往哪滚(up / down) ⇒ 没动。': 'scroll must say which way (up / down) ⇒ nothing was done.',
    '「%@」附近没有可写的滚动条(它自己和上面几层都没有) ⇒ 滚不动。': 'There is no writable scroll bar around %@ (not on it, nor a few levels above it) ⇒ it cannot be scrolled.',
    '有些 App(尤其网页内容)不把滚动条交给系统 —— 那就趁早告诉用户这一页我一次读不完,': 'Some apps — web content in particular — never hand a scroll bar to the system, so tell the user early that this page cannot be read in one go,',
    ' 别反复换节点试。': ' rather than trying one row after another.',
    '聚焦': 'Focus',
    '聚焦 #': 'Focus #',
    '滚动': 'Scroll',
    '滚动 #': 'Scroll #',
    # 2026-11-04 `open` (P18 批 2g): 只暴露 AXOpen 的格子(日历日期格子 / Finder 桌面图标)。
    '打开 #': 'Open #',
    '「%@」打不开 —— %@ ⇒ 没动。': 'Cannot open %@ — %@ ⇒ nothing was done.',
    ' 它只有「打开」这条路 —— 想打开/跳到它, 改用 open。':
        ' That element only takes open — to open or jump to it, use open.',
    ' 想按它的话用 press。': ' To press it instead, use press.',
    # 2026-11-04 `confirm` (P18 批 2k): 日历「创建快速日程」那类**只有 AXConfirm 能提交**的输入框。
    '确认': 'Confirm',
    '它支持的是：': 'it offers ',
    '「%@」是 %@,': '%@ is %@,',
    ' 不是能「确认」的输入框 ⇒ 没动。confirm 只提交你刚写进输入框的值,':
        ' is not a field that can be confirmed ⇒ nothing was done. confirm only submits the text you just wrote into a field,',
    ' 它不是万能的「确认」键 —— 要按某个按钮请用 press。':
        ' it is not a universal "OK" key — to press a button, use press.',
    '「%@」没有「确认」这个动作 —— %@ ⇒ 没动。': '%@ has no confirm action — %@ ⇒ nothing was done.',
    '这一格要提交, 请先看它支持哪个动作; 一个都不支持就如实告诉用户,':
        'To submit this field, look at which actions it actually offers; if it offers none, tell the user plainly,',
    ' 别换个编号接着试。': ' rather than trying another row number.',
    '向上': 'Up',
    '向下': 'Down',
    '坐标只能配 press(在那个点上按一下) ⇒ 没动。': 'A point only goes with press (one click at that spot) - nothing was done.',
    '%@ 得按编号来 —— 它要知道动的是哪一格。': '%@ has to go by row number - it needs to know which row it is moving.',
    '编号和坐标只能给一个(给了 #%@ 又给了 %@) ⇒ 没动。': 'Give either a row number or a point, not both (#%@ and %@ were both given) - nothing was done.',
    '两个都说, 我不知道该按哪个。': 'Both were given; I do not know which one you mean.',
    '%@ 不像屏幕上的点(超出 ±%lld) ⇒ 没动。': '%@ does not look like a point on a screen (outside ±%lld) - nothing was done.',
    '坐标是全局屏幕坐标, 左上原点, 和快照里每行末尾那个 (x,y) 同一套。': 'Coordinates are global screen coordinates with the origin at the top left - the same system as the (x,y) at the end of every outline row.',
    '刚才有人动了鼠标 / 键盘 ⇒ 这次没动(界面一下都没动)。': 'Someone just touched the mouse or keyboard - nothing was done (the window did not move at all).',
    '人手还在键鼠上时我不抢 —— 你让我继续, 我下一步接着来。': 'While your hands are on the keyboard or mouse I stay out of the way - say the word and I pick up from here.',
    '按 (': 'Press (',
    # 2026-11-10 boss 改名: 「图片」→「视觉」。改的不只是字面 —— 这一档从"读的一种附加表示"
    # 升成**独立的一档能力**(勾了它才允许走 ax视觉 / 纯视觉), 英文也跟着从 Image 换成 Vision,
    # 否则英文界面还在说"开图片", 而它的含义已经变了。
    '视觉': 'Vision',
    '不可截图': 'No image',
    '口令 / 系统设置类应用: 一张都不拍 —— 像素会绕过输入框的遮蔽': 'Password / system-settings apps: never captured - pixels would bypass the mask on input fields',
    '开了它我才能看这个应用的屏幕：文字读不出来时按图数编号, 文字读得出时图只用来补颜色和图标。默认关, 因为截图带的是整个窗口的像素': 'With this on I am allowed to look at this app\'s screen: when the text read comes back empty I number things from the picture, and when it works the picture only fills in colours and icons. Off by default, because a screenshot carries the whole window as pixels',
    # 2026-11-26: 这句原来带 `⚠️ ` 前缀、整行铺在三列开关之间 ⇒ 把「视觉」挤到左边、
    # 整列勾选框错位。现在拆成一个图标 + 一行短句挂在开关行下方, **句子本身不带 emoji**
    # (图标由 `Image(systemName:)` 出, 文字只留内容); 全文进 tooltip。
    '读不出文字：只能凭坐标点，回车发出去的消息撤不回': 'Without readable text the only option is clicking by coordinates, and a message sent with Return cannot be recalled',
    '这一档没有语义闸：读不出文字时我只能凭坐标点、往焦点里写字 —— 点错当场发生，回车发出去的消息撤不回': 'This tier has no semantic gate: when I cannot read the text I click by coordinates and type into whatever has focus - a misclick lands immediately, and a message sent with Return cannot be recalled',
    '全局开关: 开 = 常规与完整模式的会话都能读你勾过的应用的界面, 不是只对当前会话生效 (极简与 codemode 档看不到这些工具)。再给某个 App 勾上「可操作」它才能按按钮/填输入框 —— 勾上就是允许, 不再逐次问你; 没勾的一律只读。再给某个 App 勾上「视觉」, 它才允许看这个应用的屏幕 —— 文字读得出来时按文字走(图只补颜色和图标), 读不出来时按图数编号; 默认关, 因为图里是像素, 会绕过输入框的遮蔽。让助手打开一个 App 只需要「可读」或「视觉」(那等于替你点一下图标)': 'Global switch: on means sessions in the standard and full modes can read the apps you ticked, not just the current conversation (the minimal and codemode modes do not see these tools). Ticking "Act" for an app is what lets it press buttons and fill fields - a tick is permission, it will not ask again; anything unticked is read-only. Ticking "Vision" is what allows me to look at that app\'s screen - when the text read works I go by the text (the picture only fills in colours and icons), and when it comes back empty I number things from the picture; off by default because a picture is pixels and pixels bypass the mask on input fields. Opening an app only needs "Read" or "Vision" (it is the same as clicking its icon for you)',
    '读不动': "Can't read",
    '超时': 'timed out',
    '节点上限': 'node cap',
    '上次没读完(已置灰):': 'Not fully read last time (greyed out):',
    '读到一次完整的就会自动恢复 —— 这条不是黑名单, 是实测记录': 'One complete read clears this on its own - it is an observation, not a blocklist',
    '辅助功能': 'Accessibility',
    '输入监控': 'Input Monitoring',
    '屏幕录制': 'Screen Recording',
    '系统权限': 'System permissions',
    '重新检测': 'Check again',
    '前往系统设置': 'Open System Settings',
    '读任何 App 的界面都靠它。没有它, 读界面会直接报错。': "Reading any app's interface depends on it. Without it, a read fails outright.",
    '只有勾了「视觉」的 App 才会截窗口。给完要重启 MangoX 才生效 —— 灯不会当场变, 别以为没给成。': 'Only apps with "Vision" ticked get a window screenshot. Granting it takes effect only after you restart MangoX - the lamp will not flip right away, so do not read that as a failure.',
    # ── 2026-11-10 设置页那一列「读法」(只读标注, 不是开关) ──
    # 三种取值与降级链一一对应: 文字树 → 屏幕识别 → 只剩图。
    '未测量': 'Not measured',
    '只能看图': 'Picture only',
    '文字树 · %lld 行': 'Text tree · %lld rows',
    '先给它一条读法：勾「可读」或「视觉」—— 没有编号就没有能点的东西': 'Give it a way to read first: tick "Read" or "Vision" - without row numbers there is nothing to act on',
    '上次读出来 0 行 —— 这个应用没有可寻址的东西, 勾了也动不了': 'Last read came back with 0 rows - this app has nothing addressable, so ticking Act would do nothing',
    '这两项各管一件事，缺哪个哪件事就不工作。系统只会问你一次；被拒之后还能点那一页的「+」手动加回来。': 'Each of these two covers one thing, and whatever it covers stops working without it. macOS asks only once — after a refusal you can still add MangoX with the "+" button on that page.',
    '不用单独给。辅助功能一给，键盘监听就有了 —— 所以系统设置那一页里看不到 MangoX，那是正常的，不是漏装。': 'Nothing to grant separately. Accessibility already covers keyboard listening, so MangoX will not show up on that page of System Settings — that is normal, not a missing install.',
    '那一页里没有 MangoX？点左下角「+」手动添加，或者点「申请」让我自己登记进去。': 'No MangoX on that page? Use the "+" button at the bottom left to add it, or hit "Request" and I will register myself.',
    '接管检测': 'Takeover detection',
    '开着：你一动键鼠，我就停下让路。关着：我正要点一个按钮、你同时动鼠标，落到谁手里是随机的。': 'On: the moment you touch keyboard or mouse, I step aside. Off: if I am about to click a button while you move the mouse, it is a coin toss who lands it.',
    # 第四档(2026-11-10): 按坐标点。副标题写的是**代价** —— 好处不是让人做决定的信息。
    '允许按坐标点击': 'Allow clicking by position',
    '有些应用只看得见画面、认不出控件（比如微信）。开着：我能照着画面上的位置点下去。': 'Some apps only show a picture and expose no controls (WeChat, for one). On: I can click where the picture says to.',
    '代价：可能点到别的地方，而且没有撤销；点的那一下你的光标会动。': 'Cost: it can land somewhere else and there is no undo; the cursor moves for that click.',
    # 第五档(2026-11-10): 模拟键盘输入。**与上一组分开一行一个开关** —— 同属"模拟输入",
    # 但风险不是一件事(点错看得见 / 打进去的字可能被回车发出去), 文案也就不能合成一句。
    '允许模拟键盘输入': 'Allow simulated keyboard input',
    '有些应用写不进字（微信没有可用的输入框控件）。开着：我能把一段文字敲进当前的输入框。': 'Some apps cannot be typed into at all (WeChat exposes no usable text field). On: I can type a piece of text into the focused field.',
    '代价：写错地方撤不回；写完之后按一次回车，在不少应用里就等于「发送」—— 那一下也不会再问你。': 'Cost: text that lands in the wrong place cannot be taken back, and pressing Return afterwards means "send" in many apps — that step will not ask you again.',
    # 第六档(2026-11-19): 发方向键 / 修饰键组合。**第三次单独一行一个开关** —— 前两档的后果
    # 都能当场看见(点歪了 / 写错了), 而按键**没有作用域**: 一次全选选中的是全篇。
    '允许发送组合按键': 'Allow sending key combinations',
    '有些事只能靠键盘：选中一段字（按住 Shift 再按方向键）、用菜单快捷键、移动光标。': 'Some things only work from the keyboard: selecting a piece of text (hold Shift and press an arrow), using a menu shortcut, moving the caret.',
    '代价：按键没有作用域 —— 一下「全选」选中的是整篇，再一下删除键就没了，中途不会再问你；这时候你敲的键也会进那个应用。': 'Cost: keys have no scope — one "select all" takes the whole document and one Delete removes it, with nothing asking in between; anything you type meanwhile goes into that app too.',
    # 第四档的 13 道闸回执 —— 它们是**模型回执**, 但判据住在 `mangox/Models/ComputerAct.swift`
    # (两个 target 共用), 于是按本仓惯例照样进词表。⚠️ 片段式的那几条(以 `—— ` 结尾 /
    # 以 ` ⇒ ` 开头)翻译时**要和相邻片段接得上**, 它们是拼起来说的一句话。
    '「按坐标点击」这一档关着 ⇒ 没点。': '"Click by position" is off ⇒ nothing was tapped.',
    '它默认关是因为可能点错、而且点错了没有撤销 ——': 'It is off by default because it can land in the wrong place and there is no undo —',
    ' 要开就在 设置 › 集成 › 电脑操作 里打开。': ' turn it on in Settings › Integrations › Computer control.',
    '「%@」还没勾「可操作」⇒ 没点。看得到不等于动得。': '"%@" is not marked "Can act" ⇒ nothing was tapped. Being visible is not the same as being actionable.',
    '「%@」重启过了 ⇒ 你手上那份快照说的不是这个窗口, 没点。重新 read 一次。': '"%@" was restarted ⇒ the snapshot you hold is not this window, so nothing was tapped. Read again.',
    '「%@」不在前台 ⇒ 没点。': '"%@" is not in front ⇒ nothing was tapped.',
    '后台点不动(实测前后两帧一模一样), 而且真点下去会把它拽到最前面。': 'a click in the background does not land (measured: the two frames are byte-identical), and a real one would drag it to the front.',
    '先 computer_open 把它切上来, 再点。': 'Bring it forward with computer_open first, then tap.',
    '你此刻正按着鼠标键(可能在拖拽) ⇒ 没点。松开之后再说一次。': 'You are holding a mouse button right now (dragging, most likely) ⇒ nothing was tapped. Ask again after you let go.',
    '你 %@ 毫秒前刚动过键鼠 ⇒ 没点。': 'You touched the keyboard or mouse %@ ms ago ⇒ nothing was tapped.',
    '这一档用的是**真鼠标**, 我不能在人手上抢 —— 稍等一下再说一次。': 'This mode uses the real mouse, and I will not take it out of your hand — try again in a moment.',
    '%@ 不像屏幕上的点 ⇒ 没点。坐标是全局屏幕坐标、左上原点。': '%@ does not look like a point on screen ⇒ nothing was tapped. Coordinates are global screen coordinates, origin at the top left.',
    '这份快照没记窗口位置 ⇒ 判不了 %@ 是对着哪个窗口的 ⇒ 没点。': 'This snapshot did not record the window frame ⇒ cannot tell which window %@ is against ⇒ nothing was tapped.',
    '重新 read 一次(这次的快照会带上窗口外框)。': 'Read again (that snapshot will carry the window frame).',
    '「%@」的窗口挪过: 原来 %@, 现在 %@ ⇒ 没点。': '"%@" window moved: it was %@, now it is %@ ⇒ nothing was tapped.',
    '读不到了': 'unreadable',
    '图上的位置是相对窗口的, 窗口一动就全偏 —— 重新 read 一次再算。': 'Positions in the picture are relative to the window, so moving it shifts every one of them — read again and measure again.',
    '%@ 不在「%@」的窗口 %@ 里 ⇒ 没点。': '%@ is not inside "%@" window %@ ⇒ nothing was tapped.',
    '%@ 落在**别的 App** 的窗口上(不是「%@」) ⇒ 没点。': '%@ lands on **another app**\'s window (not "%@") ⇒ nothing was tapped.',
    '要么窗口被挪走了, 要么这个点是照着另一张图算的。': 'Either the window moved, or that point was measured from a different picture.',
    '%@ 上盖着「%@」的另一个窗口(弹层 / 对话框) ⇒ 没点。': 'Another "%@" window (a sheet or a dialog) covers %@ ⇒ nothing was tapped.',
    '先处理弹层; 要看清楚就带图再读一次(口径缺省「screen」, 它会连着弹层一起拍)。': 'Deal with the sheet first; to see it, read again with an image (the default scope is screen, which captures the sheet too).',
    '⚠️ 只拍窗口表面(imageScope「window」)时图里没有这个弹层。': 'A window-only image (imageScope "window") does not contain that sheet.',
    '%@ 底下写着「%@」 ⇒ 没点。': 'Under %@ it says "%@" ⇒ nothing was tapped.',
    '按坐标点这一档认不出控件语义, 这类词一律不替你点 —— 这一步你自己点。': 'Clicking by position cannot tell what a control means, so I never tap these words for you — this step is yours.',
    # 第五档(2026-11-10): `ComputerTypeRule` 的九道闸回执 —— 与第四档同一族(进的是**模型上下文**,
    # 不是界面; 住在与 helper 共用的纯函数里)。⚠️ 片段式的那几条(以空格开头 / 以 `——` 结尾)
    # 翻译时**要和相邻片段接得上**, 它们是拼起来说的一句话。
    '「模拟键盘输入」这一档关着 ⇒ 没写。': '"Keyboard input" is off ⇒ nothing was typed.',
    '它默认关是因为写进去的字可能被下一拍回车发出去、而发出去撤不回 ——': 'It is off by default because what gets typed can go out on the next Return, and sending cannot be undone —',
    '「%@」还没勾「可操作」⇒ 没写。看得到不等于动得。': '"%@" is not marked as able to act (Can act) ⇒ nothing was typed. Being visible is not the same as being actionable.',
    '只给了回车、没给要写的字 ⇒ 没按。回车在不少 App 里就是「发出去 / 确定」,': 'Only a Return and no text ⇒ nothing was pressed. In many apps Return means "send" or "confirm",',
    ' 这一档不替你单按它 —— 要发就先把内容写上。': ' and this mode will not press it on its own -- write the content first if you mean to send.',
    '没给要写的字 ⇒ 没写。': 'No text to write ⇒ nothing was typed.',
    '文本里有%@ ⇒ 没写。': 'The text contains %@ ⇒ nothing was typed.',
    '回车在不少 App 里等于发送, 一段带换行的字会变成好几条消息。': 'In many apps Return sends, so a paragraph with line breaks would go out as several messages.',
    ' 要分多段就分几次写。': ' Send several lines in separate calls.',
    '要写 %lld 个字, 超过这一档的上限 %@ ⇒ 没写。': 'That is %lld characters, over the %@ limit of this mode ⇒ nothing was typed.',
    '控制字符 %@': 'control character %@',
    ' 分段写(或者让人自己粘贴)比一次塞进去安全 —— 塞进去之后想改也没法改。': ' Writing it in pieces (or letting the person paste it) is safer than stuffing it in at once -- once it is in, there is no way to revise it.',
    '「%@」重启过了 ⇒ 你手上那份快照说的不是这个窗口, 焦点落在哪儿也不知道, 没写。': '"%@" was restarted ⇒ the snapshot you hold is not this window, and there is no telling where the focus sits ⇒ nothing was typed.',
    '重新 read 一次。': 'Read again.',
    '「%@」不在前台 ⇒ 没写。': '"%@" is not in front ⇒ nothing was typed.',
    '键盘事件会落到**此刻在前台的那个 App** 的焦点里, 不是你指定的这个。': 'Keystrokes land in whatever app is **in front right now**, not in the one you named.',
    '先 computer_open 把它切上来。': 'Bring it forward with computer_open first.',
    '你此刻正按着鼠标键 ⇒ 没写。松开之后再说一次。': 'You are holding a mouse button right now ⇒ nothing was typed. Ask again after you let go.',
    '你 %@ 毫秒前刚动过键鼠 ⇒ 没写。': 'You touched the keyboard or mouse %@ ms ago ⇒ nothing was typed.',
    '人正在打字时我不往他那行里插字 —— 稍等一下再说一次。': 'I will not type into the line someone is already typing in -- try again in a moment.',
    # 第十道闸(2026-11-11): 焦点落在什么控件上。⚠️ 三个 `%@`/句子里第一个是 App 名、第二个是
    # **角色名**(`AXOutline` 这种)—— 角色名不译, 它是 AX 的契约字面量, 模型要靠它去查说明。
    '「%@」此刻的焦点在「%@」上, 不是能写字的输入框 ⇒ 没写。': '"%@" has focus on "%@" right now, which is not a text field ⇒ nothing was typed.',
    '先点进输入框(或者用 computer_act 的 focus)再写。': 'Click into a text field first (or use computer_act with focus), then write.',
    '往列表 / 表格里敲字符会变成「按键跳转」, 那是动作, 不是打字。': 'Typing into a list or a table turns into type-select, which is an action, not text entry.',
    # 第六档(2026-11-19): `ComputerKeysRule` 的九道闸回执 + 设置页那一行 —— 与第四/五档同族
    # (进**模型上下文**, 住在与 helper 共用的纯函数里)。⚠️ 以空格开头 / 以 `——` 结尾的那几条
    # 是**拼起来说的一句话**, 翻译时要和相邻片段接得上。
    '「模拟按键」这一档关着 ⇒ 没按。': '"Key presses" is off ⇒ nothing was pressed.',
    '它默认关是因为方向键会改选中范围、删除键会删东西，而这两件事没有撤销 ——': 'It is off by default because arrow keys change the selection and Delete removes things, and neither can be undone —',
    '「%@」还没勾「可操作」⇒ 没按。看得到不等于动得。': '"%@" is not marked as able to act (Can act) ⇒ nothing was pressed. Being visible is not the same as being actionable.',
    '没给要按的键 ⇒ 没按。': 'No keys to press ⇒ nothing was pressed.',
    '要按 %lld 下，超过这一档的上限 %@ ⇒ 没按。': 'That is %lld keystrokes, over the %@ limit of this mode ⇒ nothing was pressed.',
    ' 分几次按，每按几下回来看一眼 —— 这一档没有撤销，按过头就回不去了。': ' Send them in several calls and look between them — there is no undo here, and pressing past the mark cannot be walked back.',
    '「%@」重启过了 ⇒ 你手上那份快照说的不是这个窗口，焦点落在哪儿也不知道，没按。': '"%@" was restarted ⇒ the snapshot you hold is not this window, and there is no telling where the focus sits, so nothing was pressed.',
    '「%@」不在前台 ⇒ 没按。': '"%@" is not in front ⇒ nothing was pressed.',
    '键盘事件会落到**此刻在前台的那个 App** 的焦点里，不是你指定的这个。': 'Keystrokes land in the focus of **whatever app is in front right now**, not in the one you named.',
    '你此刻正按着鼠标键 ⇒ 没按。松开之后再说一次。': 'You are holding a mouse button right now ⇒ nothing was pressed. Ask again after you let go.',
    ' 等 %lld 下': ' and %lld more',
    '这一串里有会改内容 / 提交的键（%@%@）⇒ 没按。': 'This sequence contains keys that change content or submit (%@%@) ⇒ nothing was pressed.',
    '「%@」此刻**答不出焦点在哪儿**（它的界面不暴露这一层），': '"%@" **cannot say where the focus is** right now (its interface does not expose that layer),',
    '而这类键按下去没有撤销 —— 没有焦点证据就不动。': ' and these keys cannot be taken back once pressed — with no evidence about the focus, nothing is pressed.',
    ' 只用方向 / Home / End / Tab 这类「只移动」的键不受这条限制。': ' Keys that only move — arrows, Home, End, Tab — are not subject to this rule.',
    '「%@」此刻的焦点在「%@」上，不是能写字的输入框 ——': '"%@" has focus on "%@" right now, which is not a text field — ',
    ' 在列表 / 画布上按这些键会变成**别的动作**（跳转 / 删除 / 触发）。': 'pressing these on a list or a canvas turns into **something else entirely** (jump, delete, trigger).',
    ' 先点进能写字的控件，再按。': ' Click into a control you can write in first, then press.',
    '你 %@ 毫秒前刚动过键鼠 ⇒ 没按。': 'You touched the keyboard or mouse %@ ms ago ⇒ nothing was pressed.',
    '人正在用键盘时我不抢 —— 稍等一下再说一次。': 'I will not take the keyboard away from someone using it — try again in a moment.',
    # 0.3.5: `⌘+字母` 那两档(永不发的封闭集合 + 按 App 列的白名单)。⚠️ 顺序就是判据 ——
    # 「永远不发」必须**先于**白名单报, 否则 `⌘W` 的理由会变成"没登记过", 而模型会以为
    # 加进白名单就能用。翻译时保住这个区别: 一边是"永远", 一边是"这个 App 的清单上没有"。
    '%@ 是**永远不发**的组合（退出 / 关窗 / 移到废纸篓，': '%@ is a combination this tool never sends (quit / close window / move to trash,',
    '未存盘的东西会一起没）⇒ 没按。要关窗或退出，交给人在界面上点。': 'unsaved work goes with it) ⇒ nothing was pressed. Leave closing or quitting to the person at the screen.',
    '「%@」没有登记过任何 `⌘+字母` 组合 ⇒ 没按。': '"%@" has no ⌘+letter combination on record ⇒ nothing was pressed.',
    # ⚠️ 别在文案里点名"目前只有 X" —— 白名单加一个 App 这句话就假了 (2026-11-20 微信进门时踩到)。
    #    这条分支的可见集合已经由 ④⓪ 收窄成"视觉类 App 但键不在它白名单上", 点名更没有意义。
    '这类键只在**逐个 App 列过白名单**的地方可用 ——': 'Keys like these only work in apps listed one by one —',
    ' 它在别处会干什么没人验证过，所以不放行。别的照旧: 点界面上的按钮、或用方向键去选。': 'nobody has verified what they do anywhere else, so they are not allowed. Everything else still works: press a button, or select with the arrow keys.',
    '%@ 不在「%@」的白名单里 ⇒ 没按。': '%@ is not on the "%@" allowlist ⇒ nothing was pressed.',
    '这个 App 只允许: %@。要别的事就点界面。': 'This app allows only: %@. For anything else, use the interface.',
    # 0.3.5(2026-11-20 boss 定): `⌘+字母` **只给视觉操作**的 App。这条闸的是**范围**:
    # 纯 AX 的 App 能后台动, 给它发键 = 发给"此刻在前台的那个"。译文要保住"不是没登记,
    # 是这一类 App 根本不给"这个区别, 否则模型会去申请登记。
    '「%@」是纯 AX 操作的 App ⇒ %@ 这类 `⌘+字母` 一律不发。': '"%@" is operated purely through AX ⇒ %@ and any other ⌘+letter is never sent to it.',
    '它用编号和动作表就能做完（press / setValue / custom），而键盘事件是**全局**的：': 'It can do the job with indices and its action list (press / setValue / custom), and key events are **global**:',
    '真按下去可能落在别的 App 上，同一个 `⌘` 组合在每个 App 里还是不同的事。': 'the keystroke may land in another app entirely, and the same ⌘ combination means different things in each.',
    '方向键、Home/End、Shift 选字不受这条限制。': 'Arrows, Home/End and Shift-selection are not limited by this rule.',
    '申请': 'Request',
    ' 想按它的话用 press —— 但按它不等于打开它的菜单。': ' Use press if you only meant to click it -- but clicking is not opening its menu.',
    '「%@」没有菜单可开 —— %@ ⇒ 没动。': '"%@": no menu to open -- %@ ⇒ nothing done.',
    '只有菜单里才有的功能, 在这一格上这条路走不通, 那就如实告诉用户。': 'Anything that exists only in a menu cannot be reached through this cell -- say so honestly.',
    '这一格没有自定义动作, 想按它的话用 press。': 'This cell declares no custom actions; use press if you only meant to click it.',
    '它能执行的是：': 'It can run: ',
    'custom 要说清执行哪个动作(比如 text=\\"删除\\") ⇒ 没动。': 'custom has to say which action to run (e.g. text="Delete") ⇒ nothing done.',
    ' 容器那一层的动作作用于**当前选中项**, 不是这一格 ⇒ 没动。': ' That container-level action applies to whatever is **currently selected**, not to this cell ⇒ nothing done.',
    '要动列表里的某一条, 就点名**那一行**自己。': 'To act on one item in a list, name **that row** itself.',
    '它一个自定义动作都没有': 'it declares no custom actions at all',
    '它有的是：': 'what it does declare: ',
    ' 只是要按一下的话用 press。': ' Use press if you only meant to click it.',
    '「%@」上没有含「%@」的动作 —— %@ ⇒ 没动。': '"%@": no action matching "%@" -- %@ ⇒ nothing done.',
    '含「%@」的动作有 %lld 个(%@), 分不清你要哪个 ⇒ 没动。': 'Actions matching "%@": %lld of them (%@), so which one you want is ambiguous ⇒ nothing done.',
    '把名字说得更准一些。': 'Name it more precisely.',
    '「%@」这一格要的是日期时间(例: 2026-11-04 17:30),': '"%@": this cell takes a date-time (e.g. 2026-11-04 17:30),',
    ' 你说的「%@」不是 ⇒ 没动。快照里这一格的值就是能写回去的样子。': ' what you gave ("%@") is not one ⇒ nothing done. The value shown for this cell in the snapshot is the shape it accepts back.',
    '打开菜单': 'Open menu',
    '执行自定义动作': 'Run custom action',
    '诊断日志': 'Diagnostic log',
    '把发送、滚动、进程、事件这些关键动作写进 ~/.mangox/log/ 下的文本日志。复现问题时把这个文件发过来即可 —— 结构日志不含对话内容': 'Write sends, scrolling, process and event milestones to a text log under ~/.mangox/log/. If something goes wrong, send that file over -- structural logs contain none of your conversation.',
    '打开文件夹': 'Open folder',
    '记录正文片段': 'Record message excerpts',
    '额外写入你发送的原文与回复开头 80 字。发给他人前请先看一眼': 'Also write what you sent and the first 80 characters of the reply. Re-read it before sharing.',
    '尚无日志': 'No logs yet',
    '原触发条件（旧类型 · 已停用，不再值守）': 'Original trigger condition (legacy type · disabled, no longer watching)',
    '旧类型 · 已停用（不再值守）': 'Legacy type · disabled (no longer watching)',
    '旧类型已停用，不能保存': 'Legacy type is disabled and cannot be saved',
    'Cron 定时': 'Cron schedule',
    'Cron 定时任务': 'Cron scheduled task',
    'Cron 定时：到点执行 `prompt` 里写好的动作': 'Cron schedule: runs the actions written in `prompt` when due',
    '助理': 'Assistant',
    '助理：到点看一轮，产出带编号的方案等你批准（`prompt` 写目标，不是动作）': 'Assistant: takes a look when due and writes a numbered plan that waits for your approval (`prompt` states the goal, not the actions)',
    '外部来源（邮件）本版未接入 —— 它的只读采集要等「不置已读」验证通过。': 'External sources (mail) are not wired up yet — read-only collection waits for a proven "never marks as read" path.',
    '新建：Cron 定时（动作写死）、助理（管理，能派人）、助理（执行，只被派活）': 'New: Cron schedule (fixed actions), assistant (manage, can delegate), assistant (execute, delegated to)',
    '外部来源': 'External source',
    '不支持的类型': 'Unsupported type',
    '待处理': 'Pending',
    '追问': 'Ask follow-up',
    '未知任务': 'Unknown task',
    '只有结论': 'conclusion only',
    '等你决定': 'needs your call',
    '方案 %lld 步': 'plan · %lld steps',
    '第 %lld 版': 'rev %lld',
    '从待处理里移除（不是解决 —— 结论本身留着）': 'Remove from the pending list (this does not resolve it — the finding stays)',
    # P19 S6 执行段
    '采纳并执行': 'Approve and run',
    '执行中…': 'Running…',
    '按这份方案执行；起手先做整轮快照，红线动作恒拒': 'Run this plan. A full snapshot is taken first; redlined actions are always refused',
    '最近执行': 'Recently run',
    '回滚': 'Roll back',
    '把这一轮改动还原成执行前的快照（7 天内可用）': 'Restore the changes from this run using the pre-run snapshot (available for 7 days)',
    '执行痕迹': 'Run trace',
    '已执行': 'ran',
    '被红线拦下': 'blocked by redline',
    '跑偏，已中止': 'out of scope, aborted',
    '已从快照还原': 'restored from snapshot',
    '已回滚到执行前的快照': 'Rolled back to the pre-run snapshot',
    'MangoX 执行拦下: %@': 'MangoX blocked this run: %@',
    # P19 S7 结论推送（预算闸 / 飞书私聊 / 通知直达 / 登录项）—— 邮件 sink 2026-11-18 晚删
    '飞书机器人': 'Feishu bot',
    '日预算': 'Daily budget',
    'token / 天': 'tokens / day',
    '不限': 'No limit',
    '今日已用 %lld': 'Used today: %lld',
    # 收件箱直达
    # 登录项
    '随登录启动': 'Launch at login',
    '助理巡检住在 App 进程里, 不开 App 就不会巡检。开启后 macOS 可能要求你在「登录项」里批准一次': 'Assistant checks run inside the app process, so nothing runs while it is closed. macOS may ask you to approve it once in Login Items',
    '已随登录启动 —— 合盖休眠期间仍然不跑，唤醒后按漏跑清单补最近一次': 'Launches at login — still does not run while the lid is closed; after waking it catches up on the most recent missed run',
    '已注册，但系统要求你批准 —— 系统设置 → 通用 → 登录项 → 允许 MangoX': 'Registered, but macOS needs your approval — System Settings → General → Login Items → allow MangoX',
    '未开启 —— 打开 App 才会巡检': 'Off — checks only run while the app is open',
    '这个构建不能注册登录项 —— 打开 App 才会巡检': 'This build cannot register a login item — checks only run while the app is open',
    '合盖休眠期间仍然不跑; 唤醒后按「漏跑」清单补最近一次（列表在定时任务页顶部）。': 'Nothing runs while the lid is closed; after waking it catches up on the most recent missed run (the list sits at the top of the Scheduled page).',
    '这个构建没有应用标识，不能注册登录项': 'This build has no application identifier, so a login item cannot be registered',
    '注册失败: %@': 'Registration failed: %@',
    '注销失败: %@': 'Unregistration failed: %@',
    # 邮箱账号（设置 → 集成）
    '邮箱账号': 'Mailbox accounts',
    '助理结论的邮件通知借它发出。授权码存钥匙串, 不落数据库; 第一个能发的账号就是发件人。': 'Used to send email notifications for assistant findings. The auth code lives in the keychain, not the database; the first sendable account is the sender.',
    '尚未配置邮箱。要用邮件通知就在这里加一个 —— 建议专门开一个个人邮箱, 不要用企业邮箱。': 'No mailbox configured yet. Add one here to use email notifications — a dedicated personal mailbox works best; avoid a corporate one.',
    '添加邮箱': 'Add mailbox',
    '保存账号': 'Save account',
    '重设授权码': 'Reset auth code',
    '重设「%@」的授权码': 'Reset the auth code for "%@"',
    '授权码住钥匙串, 不落数据库。留空保存 = 清除。': 'The auth code lives in the keychain, not the database. Save an empty value to clear it.',
    '授权码已设置': 'Auth code set',
    '缺授权码': 'Auth code missing',
    '发件账号': 'Sender',
    '发件服务器 %@': 'Outgoing server %@',
    '✓ 连接正常': '✓ Connection OK',
    '✗ %@': '✗ %@',
    '连一次 IMAP 并做一次 SMTP 认证（不发信）': 'Connect over IMAP and authenticate SMTP once (no mail is sent)',
    '服务商': 'Provider',
    '服务商帮助': 'Provider help',
    '备注名': 'Label',
    '只在这页显示': 'Shown on this page only',
    '邮箱地址': 'Email address',
    '发件人与登录用户名都是它': 'Used as both the sender and the login name',
    'IMAP 主机': 'IMAP host',
    'SMTP 主机': 'SMTP host',
    '含端口, 如 imap.example.com:993': 'Include the port, e.g. imap.example.com:993',
    '含端口, 如 smtp.example.com:465': 'Include the port, e.g. smtp.example.com:465',
    '授权码': 'Auth code',
    '授权码 / 客户端专用密码': 'Auth code / app password',
    '邮箱地址不像一个地址': 'That does not look like an email address',
    '缺 SMTP 主机 —— 没有它发不了信（选了自定义就要手填）': 'Missing SMTP host — no mail can be sent without it (fill it in when using a custom provider)',
    '账号已存, 但授权码没能写进钥匙串 —— 邮件会发不出去, 请重设一次': 'The account was saved, but the auth code could not be written to the keychain — email will fail, please set it again',
    '删除该账号并清掉钥匙串里的授权码': 'Delete this account and clear its auth code from the keychain',
    '删除助理（连同工作会话与账本）': 'Delete assistant (with its session and ledger)',
    '助理「%@」连同它的工作会话与账本文件一起删除；巡检停止，账本无法恢复。':
        'Assistant “%@” will be deleted together with its working session and ledger file. '
        'Its patrols stop and the ledger cannot be restored.',
    '这是助理「%@」的工作会话：删掉它，助理会忘记与你的对话（账本还在，下一轮巡检照常）；助理本身不受影响。':
        'This is the working session of assistant “%@”. Deleting it makes the assistant forget '
        'your conversation (the ledger stays, and its next patrol runs as usual); the assistant '
        'itself is not affected.',

    # ── P19.2 S15 飞书对话通道 ──────────────────────────────────────────────
    '自建应用的 App Secret': 'App Secret of the self-built app',
    '存钥匙串失败：%@': 'Could not write to the keychain: %@',
    '重连': 'Reconnect',
    '未启用': 'Not enabled',
    '正在连接…': 'Connecting…',
    '通道开着（App 关掉就断）': 'Channel is up (quits with the app)',
    '通道断了（%@），点「重连」': 'Channel dropped (%@) — hit “Reconnect”',
    '发消息失败': 'Sending failed',
    '这个助理现在是停用状态，先在 MangoX 里把它打开。':
        'This assistant is currently disabled — turn it on in MangoX first.',
    '上一个回合还在跑，等它结束再发。': 'The previous turn is still running — wait for it to finish before sending another.',
    '这一轮没有产出（可能被中断了），回 MangoX 里看现场。':
        'This turn produced nothing (it may have been interrupted) — check MangoX for the details.',
    '（这一轮只有一条提议，已进 MangoX 的收件箱）':
        '(This turn only produced a proposal — it is in the MangoX inbox.)',
    '引擎没起来（找不到 pi CLI），这句没跑。': 'The engine is not up (pi CLI not found) — this message was not run.',
    '同时在跑的回合已达上限（%lld），这句没跑。':
        'The concurrent-turn limit (%lld) is already reached — this message was not run.',
    '找不到 node —— 桥要靠它跑（Homebrew 的 /opt/homebrew/bin/node）':
        'node not found — the bridge runs on it (Homebrew’s /opt/homebrew/bin/node)',
    'App 里缺少 feishu-bridge.cjs —— 打包时资源没进去':
        'feishu-bridge.cjs is missing from the app — the resource was not packaged',
    'app_id 要填 —— 它在飞书自建应用的「凭证与基础信息」里':
        "app_id is required — it lives in the Feishu app's Credentials & Basic Info page",
    '一个机器人也连不了（没填 app_id 或没填 app_secret）':
        'No bot can connect (app_id or app_secret missing)',
    '上次说话 %@':
        'Last message %@',
    '不归它':
        'Unassign',
    '从旧版读取':
        'Import from old version',
    '例：工作号':
        'e.g. Work account',
    '入口 · 飞书':
        'Inbound · Feishu',
    '凭据只进钥匙串，不进库、不写日志。填完保存后桥会按新清单整条重起（几秒钟）。':
        'Credentials go to the keychain only — never to the database or the logs. Saving restarts the bridge with the new list (a few seconds).',
    '点一行就选中它（选中后要点右上角「保存」才生效）。选中的机器人收到的话会直接进这个助理的会话，回复原路发回飞书。群聊不接（只做单聊）。机器人没有自己的开关 —— 助理关着它就**不连**，飞书那边输入框会变灰。':
        "Click a row to select it (it only takes effect after Save). Messages sent to the selected bot go straight into this assistant's session, and the reply travels back to Feishu. Group chats are ignored (direct messages only). Bots have no switch of their own — while the assistant is paused the bot does not connect, and the Feishu input box greys out.",
    '名字':
        'Name',
    '在飞书的单聊里直接跟助理说话。每个机器人是一个飞书自建应用，凭据存钥匙串；一个机器人只归一个助理。机器人没有自己的开关 —— 它连不连，跟那条助理的开关走（助理关着它就不连，MangoX 关掉也断）。':
        "Talk to assistants right inside a Feishu direct message. Each bot is a Feishu custom app whose credentials live in the keychain, and one bot belongs to exactly one assistant. A bot has no switch of its own — whether it connects follows its assistant's switch (a paused assistant means no connection, and quitting MangoX disconnects it too).",
    '已从旧版搬过来 —— 桥会按新凭据重连':
        'Imported from the old version — the bridge will reconnect with the new credentials',
    '已保存 —— 留空就不改':
        'Saved — leave blank to keep it',
    '已归：%@':
        'Owned by %@',
    '归它':
        'Assign',
    '归：%@':
        'Owner: %@',
    '改归本助理':
        'Move to this assistant',
    '新增机器人':
        'Add bot',
    '旧版':
        'Old version',
    '旧版里也没读到凭据 —— 那就手填一次 app_id / app_secret':
        'Nothing found in the old version either — enter app_id / app_secret once by hand',
    '最近来找过机器人的会话':
        'Recent sessions that reached a bot',
    '机器人清单组装失败 —— 这是程序内部错误':
        'Failed to assemble the bot list — internal error',
    '没选 —— 只能在 MangoX 里用它':
        'Nothing selected — usable only inside MangoX',
    '没有机器人（设置 → 集成 → 飞书机器人）':
        'No bots yet (Settings → Integrations → Feishu bots)',
    '确认删除':
        'Confirm delete',
    '编辑':
        'Edit',
    '缺 app_id':
        'Missing app_id',
    '缺 app_id（从 S15 的旧配置迁过来的）':
        'Missing app_id (migrated from the old config)',
    '缺 app_secret':
        'Missing app_secret',
    '还没填 app_secret —— 它连不上，补上就自动连':
        'No app_secret yet — it cannot connect; add one and it connects by itself',
    '还没归助理 —— 收到的话会回一句「先归给一个助理」':
        "Not assigned to an assistant yet — incoming messages get 「assign me to an assistant first」",
    '还没有机器人。飞书自建应用就是你跟助理说话的那个「账号」 —— 一个机器人只归一个助理。':
        "No bots yet. A Feishu custom app is the account you talk to, and one bot belongs to exactly one assistant.",
    '这个机器人还没归给助理。在 MangoX 里把它绑给一个助理，就能直接说话了。':
        'This bot is not assigned to any assistant yet. Assign it to one in MangoX and you can talk right here.',
    '这张表只是**诊断** —— 它证明连接真的通了、谁跟哪个机器人说过话。绑定不在这里做：去「定时/助理」里选一个机器人（一个助理只挂一个）。':
        "This list is diagnostics only — it proves the connection really works and shows who talked to which bot. Assignment happens in Scheduled / Assistants, not here, and each assistant takes a single bot.",
    '另一个助理':
        'another assistant',
    '没绑机器人 —— 在助理的「入口 · 飞书」里选一个': 'No bot is bound — pick one under Inbound · Feishu in the assistant.',
    '助理关着 —— 打开助理它才会连': 'The assistant is paused — turn it on and this bot connects.',
    '助理是关着的 —— 打开它才会推': 'The assistant is paused — turn it on and findings will be pushed.',
    '还没归给助理 —— 归了才会连': 'Not assigned to an assistant yet — it connects once assigned.',
    '还没有人跟它说过话 —— 先在飞书里给它发一句，之后结论就推到这个私聊': 'Nobody has talked to it yet — send it one message in Feishu and findings will go to that direct message from then on.',
    '通道没连上（设置 → 集成 → 飞书机器人 里能看灯）': 'The channel is not connected (check the light under Settings → Integrations → Feishu bots).',
    '已推给「%@」的私聊': 'Pushed into the direct message of 「%@」',
    '回「同意」我就按这份方案去做（起手做快照，跑完能回滚）；回「先别动」就搁置。': 'Reply 「同意」 and I will run this plan (snapshot first, rollback available); reply 「先别动」 to shelve it.',
    '这条是问你 / 告诉你，不用批。回「先别动」可以把它搁置。': 'This one is a question / notice — nothing to approve. Reply 「先别动」 to shelve it.',
    '已搁置（那条结论本身还在 App 里）。': 'Shelved (the finding itself stays in the app).',
    '已采纳，开始执行（起手做快照，跑完能回滚）。结果我发这里。': 'Approved — starting now (snapshot first, rollback available). I will report back here.',
    '没执行起来：%@': "Couldn't start: %@",
    '现在没有等你批的事。直接说话就是跟我聊。': 'Nothing is waiting for your approval. Just talk to me.',
    '这一条只是问你 / 告诉你，没有可执行的方案 —— 没有「同意」这个动作。回「先别动」可以把它搁置。': 'This one only asks you something — there is no plan to run, so there is nothing to approve. Reply 「先别动」 to shelve it.',

    # S15c 发附件（校验拒绝的原因 —— 这些会原样回到模型手里，也会出现在飞书回执里）
    '路径是空的': 'The path is empty.',
    '要给绝对路径（收到的是「%@」）': 'Needs an absolute path (got "%@").',
    '只能发 Documents 或 Downloads 里的文件（这个不在: %@）': 'Only files under Documents or Downloads can be sent (this one is not: %@).',
    '这看着是凭据文件，不发（%@）': 'That looks like a credentials file, so it was not sent (%@).',
    '文件不存在: %@': 'No such file: %@',
    '这是个目录，不是文件: %@': 'That is a folder, not a file: %@',
    '读不到它的大小（没有权限？）: %@': 'Cannot read its size (missing permission?): %@',
    '是空文件（飞书不收空文件）: %@': 'The file is empty (Feishu rejects empty files): %@',
    '太大了（%ld MB，上限 %ld MB）: %@': 'Too big (%ld MB, the limit is %ld MB): %@',
    '一轮最多发 %ld 件，多的没发（%@）': 'At most %ld files per turn, so the rest were not sent (%@).',
    '有文件没能发出去：': 'Some files could not be sent:',

    # P20 P4 列表页（建与改）—— 身份 / 归属 / 职责 / 五档状态。
    # ⚠️ 2026-11-25 boss 定: 界面上一律 `助理（管理）` / `助理（执行）`，短形式 `管理` /
    #    `执行`（列表行与泳道卡）。**推翻了 P4 那版**（`main` / `worker`、`Text(verbatim:)`、
    #    不进词表）—— 菜单里三档并列时角色词与类型词不是一个维度，同一个东西三处三个名字。
    #    存储与域层仍是 `main` / `worker`（协议，改了旧库读不出来）；`cron` 仍不进词表。
    # ⚠️ 英文两份形态是**同一个词**: 括号里用 `Assistant (manage)` / `Assistant (execute)`
    #    （与菜单同款），句子里作定语用 `managing` / `executing assistant`（英文要 -ing）。
    '身份': 'Standing',
    '归属': 'Under',
    '职责': 'Role',
    '说明': 'Details',
    '助理（管理）': 'Assistant (manage)',
    '助理（执行）': 'Assistant (execute)',
    '助理（管理）· 自己按班次跑，还能派人': 'Assistant (manage) · runs on its own schedule and can delegate',
    '助理（执行）· 只被派活叫起来': 'Assistant (execute) · only runs when it is delegated to',
    '管理': 'Manage',
    '执行': 'Execute',
    '选一个助理': 'Pick an assistant',
    '原归属已删除': 'Its lead was deleted',
    '它负责什么，一句话（会进每一轮注入）': 'What it handles, in one line (this goes into every turn)',
    '判据、边界、交付形态（比如「差异要列单号与金额，别只给总数」）':
        'Acceptance, boundaries, delivery shape (e.g. "list ticket numbers and amounts, not just a total")',
    '超过上限的部分不会保存 —— 这一段每一轮都会进上下文，所以它有硬顶':
        'Anything past the limit is dropped — this line goes into every turn, so it is capped',
    '已保存的任务不能改身份 —— 换身份会把它名下那张单子变成一张没有出口的单子':
        'A saved task cannot change standing — that turns the ticket under it into one with no way out',
    '职责必填 —— 名单与注入段只读这一行':
        'Role is required — the roster and the injection read only this line',
    '选一个助理当归属': 'Pick the assistant it belongs to',
    '归属只能是一个管理助理': 'It can only belong to a managing assistant',
    '已经有一个执行助理叫「%@」': 'An executing assistant named 「%@」 already exists',
    '管理助理不该有归属': 'A managing assistant cannot have a lead',
    '没保存上：有一条任务规则不满足': 'Not saved: one of the task rules is not satisfied',
    '归 %@': 'Under %@',
    '未归属': 'Unassigned',
    '在跑 %lld 分钟': 'Running · %lld min',
    '已排上 %@': 'Scheduled · %@',
    '等回执 %lld 分钟': 'Awaiting report · %lld min',
    '已停用': 'Paused',
    '空闲': 'Idle',
    '空闲 %lld 天': 'Idle · %lld days',
    '%lld %@': '%lld %@',
    # 2026-12-02 顶栏那一句 —— 列头已经把五档数字说过了，这里只答"多少人、多少队"。
    '%lld 个助理 · %lld 支队伍': '%lld assistants · %lld teams',
    '%lld 个助理': '%lld assistants',
    '不按档期跑 —— 只由它的管理助理派活叫起来。派活单到期才起一轮。': 'No schedule of its own — it runs only when its managing assistant delegates, one turn per due ticket.',
    '作废': 'Voided',
    '停用': 'Paused',
    '卡住 %lld': 'Blocked %lld',
    '去定时任务': 'Open Scheduled',
    '台账 · 完成状态': 'Ledger · Completion',
    '头像': 'Avatar',
    '自动': 'Auto',
    '按 id 派生一个，不写进设置；想固定成某一张再挑': 'Derived from its id — nothing is saved until you pick one.',
    '团队': 'Team',
    '在跑': 'Running',
    '已交活': 'Delivered',
    '已排上': 'Scheduled',
    '打开会话': 'Open chat',
    '打开编辑器': 'Open editor',
    '最近五次执行': 'Last five runs',
    '没干成': 'Failed',
    '等你决定 %lld 件': '%lld waiting on you',
    '等回执': 'Awaiting report',
    '职责说明': 'Role details',
    '还没写说明': 'No details written yet',
    '跟随默认': 'Follows default',
    '还没有助理。去「定时任务」新建一个，或把已有的改成助理（执行）': 'No assistants yet. Create one under Scheduled, or turn an existing task into an assistant (execute).',
    '还没被派过活': 'Never delegated to',
    '验收 %lld 项 · 已达成 %lld': '%lld acceptance items · %lld met',
    '验收 %lld 项全部达成': 'All %lld acceptance items met',
    '%lld 人': '%lld people',
    # ── 团队页 · 三段式（2026-12-04）──
    # 「事件轴」= 已收尾派活的那条流。译作 Activity 而不是 Event axis:
    # axis 是版式语言（三段里的中间那段），英文里读不懂；这一段回答的是"发生过什么"。
    '事件轴': 'Activity',
    # 折叠的组头右侧 —— 「另 6 人」。不要译成 "other 6"，那是"别的六个人"；
    # 这里是"还有 6 个没露出来"。前面留空格，贴数字的排版与中文一致。
    '另 %lld 人': ' %lld more',
    # ── 团队页 · 事件轴的附注（2026-12-04 第三版：附注与标题同一行）──
    # ⚠️ 「验收 %lld 项 · 达成 %lld」曾加过又撤掉（要落库快照，boss 2026-12-04 说不做）——
    #    别再加回来; 事件轴的附注只用 note / summary。
    # ⚠️ 下面三条也**曾加过又撤掉**（同一版）：事件轴收成一行之后，右边的胶囊就挨在同一行
    #    写着「✕ 没干成」，附注里再补「—— 这一件没干成」是同一句话说两遍。
    #      '%@ —— 这一件没干成' / '这一件没干成，没有留下原因' / '这一件作废了'
    #    ⇒ 现在失败与作废都**只出 note 原文**，没 note 就是空串。别再补回来。
    # 事件轴**一条都没有**时的空态。破折号留两侧空格，与中文的停顿节奏一致。
    '还没有收尾的活 —— 派出去的活干完之后会出现在这里':
        'Nothing has wrapped up yet — finished runs show up here',
    'token': 'tokens',
    '交活': 'delivered',
    '回合': 'turns',
    # ── 启动页（P20）: 五行步骤 + 逐行的真读数 ───────────────────────────────
    '引擎进程': 'Engine process',
    '模型与凭据': 'Model & key',
    '项目与工作区': 'Workspace',
    '助理与定时': 'Assistants',
    '对话记录': 'Sessions',
    '正在恢复工作区…': 'Restoring workspace…',
    'pi · %lld 个子进程': 'pi · %lld subprocess',
    '已授权 %lld 次': 'authorized %lld×',
    '%lld 个项目': '%lld projects',
    '%lld 位助理': '%lld assistants',
    '%lld 段会话': '%lld sessions',
    'pi 未安装': 'pi not installed',
    '载入中': 'loading',
    '恢复中': 'restoring',
    '跳过启动页': 'Skip boot sequence',
    # ── 声音（2026-11-27，2026-11-28 拆成「语音服务 + 键盘音」两族）──────
    '音频': 'Audio',
    '语音服务': 'Voice',
    '启动页、任务完成、等你拍板、方案被否 —— 四个时刻，助理会用英文说一句': 'Launch, task done, waiting on you, plan declined — four moments where the assistant says one line in English',
    '语音音量': 'Voice volume',
    '比键盘音高得多是有意的：人声要隔着桌子听清，键盘音只是陪伴': 'Much louder than keys on purpose: a voice has to carry across a desk, key sounds just keep you company',
    '机械键盘音': 'Mechanical keyboard sound',
    '敲键盘时发声：按下是触底、抬起是回弹（红轴那种「咚…哒」两下）。不区分键位——真键盘也不知道你按了哪个键': 'Sounds on every keypress: bottom-out on press, top-out on release (the "thock…tick" pair of a linear switch). Every key shares one voice \u2014 a real keyboard cannot tell which key you hit either',
    '轴体': 'Switch type',
    '四把键盘的音色。换轴会立刻响一下——声音就是一张参数表，改数不改代码': 'Four keyboards worth of voices. Switching plays a sample \u2014 the sound is just a parameter table, not code',
    '红轴': 'Red (linear)',
    '茶轴': 'Brown (tactile)',
    '青轴': 'Blue (clicky)',
    '静音红': 'Silent red',
    '线性、闷而干净，两下（触底＋回弹）': 'Linear, muted and clean; two hits (bottom-out + top-out)',
    '轻微段落，中频「咔」，不脆': 'A slight bump in the midrange; not crisp',
    '段落金属片那记清响，最脆': "The click jacket's snap \u2014 the crispest of the four",
    '最闷、尾音最长；办公室/录音时用': 'Most muted, longest tail; for the office or recording',
    '键盘音量': 'Key volume',
    '键盘音是陪伴，不该盖过播客。启动页收场时那记落键也走这一档': 'Key sounds sit under a podcast, not over it. The key hit that closes the boot sequence uses this too',

    # ── P21 批 1（2026-11-30）能力底座：设置页 + 错误翻译 ────────────────────
    # 设置页（「音频」分类下的 MiniMax 能力段）
    'MiniMax 能力': 'MiniMax features',
    '语音识别与图像生成由 MiniMax 提供，需要你自己的 API key': 'Speech recognition and image generation are provided by MiniMax and need your own API key',
    '获取 key：platform.minimaxi.com': 'Get a key: platform.minimaxi.com',
    'MiniMax 密钥': 'MiniMax key',
    '语音识别与生图共用这一把。它和「模型」页那把是分开的两把 —— 失效原因、计费口径、轮换周期都不一样': 'One key for both. It is separate from the one on the Models page — different failure modes, billing, and rotation',
    '密钥（sk-…）': 'Key (sk-…)',
    '已配置': 'Configured',
    '未配置': 'Not configured',
    '替换': 'Replace',
    '只存在本机钥匙串，不进配置文件、不进备份': 'Stored only in the local keychain — not in config files, not in backups',
    '存不进钥匙串：': 'Could not write to the keychain: ',
    '清不掉：': 'Could not clear: ',
    '语音输入': 'Voice input',
    '输入框里多一个麦克风：点一下开始、再点结束，识别结果插进光标处，不自动发送': 'Adds a mic to the composer: tap to start, tap to stop; the text lands at the cursor and is never sent automatically',
    '先填上面的 key —— 没 key 时麦克风按钮是灰的': 'Add the key above first — without it the mic stays greyed out',
    '点麦克风时，这段录音会发到 MiniMax 识别，识别完即删': 'Tapping the mic sends that recording to MiniMax for transcription, then deletes it',
    '识别语言': 'Recognition language',
    '自动检测能处理中英混说；把语种钉住，短句更稳': 'Auto handles mixed Chinese and English; pinning the language is steadier on short clips',
    '自动检测': 'Auto detect',
    '中文': 'Chinese',
    '英文': 'English',
    '图像生成': 'Image generation',
    '模型自己判断该画的时候调一次工具，一次一张。关掉之后它连这个工具都看不到': 'The model calls the tool when it judges a picture is needed — one image per call. Switched off, it never even sees the tool',
    '0.025 元/张 · image-01': '¥0.025 each · image-01',
    '0.143 元/张 · H3 · 1K': '¥0.143 each · H3 · 1K',
    '生图档位': 'Image quality',
    '「最好」画得更细，慢一些也贵一些；「最快」适合先看构图': 'Best draws finer detail — slower and pricier; Fast is fine for a first look at the composition',
    '最好': 'Best',
    '最快': 'Fast',
    '配置里缺少 MiniMax 的接口地址': 'Missing the MiniMax endpoint URL in the preset',

    # 错误翻译（`MMError.face`）
    '请求参数不对': 'Bad request',
    '这是 MangoX 的问题，不是你的配置': 'This is a bug on our side, not your setup',
    '这是 MangoX 的问题，不是你的配置：': 'This is a bug on our side, not your setup: ',
    'MiniMax 的 key 无效': 'MiniMax key is not valid',
    '去「设置 → 音频」检查那把 key。它和对话模型那把是分开的两把': 'Check that key in Settings → Audio. It is a separate key from the chat model one',
    '这个套餐不支持该能力': 'Your plan does not include this capability',
    '重填 key 没有用 —— 是套餐的问题，不是 key 的问题': 'Re-entering the key will not help — it is the plan, not the key',
    'MiniMax 已关闭这个接口': 'MiniMax has retired this API',
    '不是你的配置问题，换套餐也没用': 'Nothing to fix on your side, and a different plan will not help',
    '需要先完成实名认证': 'Real-name verification required',
    'MiniMax 要求实名后才能调用这个接口': 'MiniMax requires a verified identity for this API',
    '请求太频繁': 'Too many requests',
    '稍等几秒再试。要是每次都这样，去开放平台看套餐额度是不是用完了': 'Try again in a few seconds. If it keeps happening, check whether your plan quota is used up on the open platform',
    '这段音频太长或太大': 'Audio too long or too large',
    '60 秒以内、单声道，正常走不到这里': 'Under 60 seconds, mono — you should never hit this',
    '连不上 MiniMax': 'Cannot reach MiniMax',
    '回来了，但拿不回来': 'It came back, but we cannot read it',
    'MiniMax 账户余额不够了': 'MiniMax account is out of credit',
    'MiniMax 的额度用完了': 'MiniMax plan quota is used up',
    '这个月的 Token Plan 用量到顶了 —— 升套餐或买积分才能继续；给账户充值不会让它恢复': 'This month\'s Token Plan quota is exhausted — upgrade the plan or buy extra credits to continue. Topping up your account balance will not restore it',
    '去开放平台充值后再试 —— 这一张没有扣钱，重试也不会重复扣': 'Top up on the open platform and try again — this image was not charged, and retrying will not double-charge',
    '这张没画出来：内容没过审核': 'That image was not drawn: it failed the content check',
    '换一种描述再试。这张不计费': 'Try describing it differently. This one was not billed',

    # ── P21 批 2（2026-11-30）语音输入 ──────────────────────────────────────
    '按住说话不行，点一下开始': 'Tap to start — no push-to-talk',
    '点一下结束并识别': 'Tap to stop and transcribe',
    '正在识别…': 'Transcribing…',
    '正在听…': 'Listening…',
    'MangoX 需要麦克风才能听你说话': 'MangoX needs the microphone to hear you',
    '去「系统设置 → 隐私与安全性 → 麦克风」里勾上 MangoX': 'Tick MangoX under System Settings → Privacy & Security → Microphone',
    '没有可用的麦克风': 'No microphone available',
    '插一个，或者在系统设置里选一个输入设备': 'Plug one in, or pick an input device in System Settings',
    '没听清，再说一次？': 'Did not catch that — say it again?',
    '这段录音还在，可以直接重试': 'The recording is still here, so you can retry right away',
    '重试': 'Retry',
    '放弃': 'Discard',
    '去设置': 'Open Settings',
    '先在「设置 → 音频」里填 MiniMax 的 key': 'Add your MiniMax key in Settings → Audio first',
    '（到 60 秒自动停了，后面的没录上）': ' (stopped at 60 seconds — the rest was not recorded)',

    # ── P21 批 3（2026-12-01）生图 ──────────────────────────────────────────
    # 面板那行胶囊的两个新原因。⚠️ 「已关闭」与「未配置 Key」**不许合并成一句**:
    # 前者是"你自己说不要", 后者是"你还缺一步", 说错用户就去错的页面里找解药。
    '已关闭': 'Turned off',
    '图像生成扩展没配 MiniMax 的 key —— 挂上它也只会每次调用都回「未启用」, 所以不挂。在 设置 → 音频 里填一把 key, 它就会挂上（语音识别用的是同一把）。':
        'The image extension has no MiniMax key yet — mounting it would only ever answer '
        '"not enabled", so it stays off. Add a key in Settings → Audio and it mounts; '
        'speech recognition uses the same key.',
    '你在 设置 → 音频 里关掉了「图像生成」, 所以这个工具不给模型。想让它回来就去那一页重新打开。':
        'You turned off Image Generation in Settings → Audio, so the model does not get this '
        'tool. Turn it back on there to bring it back.',

    # 生图链路的诊断与回执。⚠️ 这些是**给模型和错误面板**的话, 不是句式片段 ——
    # 后半截数字拼在 `L()` 外面（`+ " (16)"`）, 所以每条 key 都是**完整的半句话**,
    # 译成英文时必须仍然是能接在数字前面的形式。
    '图已存好': 'Image saved',
    '提示词是空的': 'The prompt is empty',
    '扩展递来的不是一段 JSON': 'The extension sent something that is not JSON',
    '生图没有返回任何结果': 'Image generation returned nothing at all',
    '回来的不是一张图': 'That is not an image',
    '响应里没有图像字段': 'The response has no image field',
    '图像字段是空的': 'The image field is empty',
    '图像数据不是合法的 base64': 'The image data is not valid base64',
    '图像数据解码后是空的': 'The image data decoded to nothing',

    # ── P21 批 5（2026-12-01）档位砍成一档 + 生图真的能出图 ──────────────────
    # 服务端回 `image_urls` ⇒ 说明 `response_format` 没生效（图生成了但被丢掉）。
    # 这句是`badPayload` 的 detail，要能一眼指认病因，不许含糊成"没有图像字段"。
    '服务端回的是链接不是图': 'The service answered with a link, not an image',
    # 设置页那行说明的上半句，单价单独一行取 `ImageQuality.standard.priceNote`
    # （价格只有一个源头，别把它抄进这句文案里）。
    '模型调这个工具时，提示词会发到 MiniMax，每张':
        'When the model calls this tool the prompt goes to MiniMax; each image costs',

    # ── P21 批 4（2026-12-01）图片卡 ────────────────────────────────────────
    # 卡头悬停三按钮。⚠️ 第三个**不是**再调一次 API —— 它把提示词填回输入框,
    # 所以不能复用别处的「重新生成」（gen_strings 会因同词不同义判红）,
    # 也不能译成 "Regenerate": 点完以为图正在重画, 而其实什么都没发生。
    '保存到工作区': 'Save to Workspace',
    '复制提示词': 'Copy prompt',
    '提示词已复制': 'Prompt copied',
    '改提示词': 'Edit prompt',
    '提示词已填回输入框': 'Prompt put back in the composer',
    '已保存': 'Saved',
    '存不进去：': 'Could not save: ',
    '文件不在了': 'File is gone',
    # 多张时保存的是**这一轮全部**（选目录），所以文案不能沿用单张那句。
    '保存这一轮全部': 'Save all of this turn',
    '存到这里': 'Save Here',
    '选一个目录，这一轮画的图都存进去': 'Choose a folder — every image from this turn goes into it',
    '这一轮的图都存好了': 'All images from this turn saved',
    '有图没存进去': 'Some images could not be saved',
    # 手动压缩上下文 (2026-12-09)
    '压缩上下文': 'Compact context',
    '压缩上下文 · 正在压缩…': 'Compact context · compacting…',
    '压缩上下文 · 等这一轮结束': 'Compact context · wait for this turn',
    '把较早的对话换成一份摘要，腾出上下文窗口。原文不会从会话记录里消失，只是模型不再看到。大约要 10~30 秒。': 'Replace the earlier part of the conversation with a summary to free up the context window. The original text stays in the session log \u2014 the model just stops seeing it. Takes about 10\u201330 seconds.',
    '正在压缩上下文': 'Compacting context',
    '大约 10~30 秒，草稿会留着': 'Takes 10\u201330s; your draft is kept',
    '正在压缩上下文，等它完成再发 —— 草稿给你留着': 'Compacting the context \u2014 wait for it to finish; your draft is kept',
    '先打开一个会话再压缩': 'Open a conversation first, then compact',
    '这一轮还在跑，等它结束再压缩 —— 压缩会打断它': 'This turn is still running \u2014 compacting would abort it',
    '已经在压缩了，等它完成': 'Already compacting \u2014 wait for it to finish',
    '没找到 pi，压缩要连上引擎才能跑': "pi wasn't found; compacting needs the engine",
    '侧问会话不用压缩 —— 它本来就是一次性的': "Side chats don't need compacting \u2014 they are one-off by design",
    '压缩超时了，可能是引擎那边卡住 —— 可以重试一次': 'Compaction timed out \u2014 the engine may be stuck; you can try again',
    '刚压缩过，还没有新内容可压 —— 聊几句再来': 'Just compacted \u2014 nothing new to compact yet; chat a bit more',
    '这个会话还太短，不用压缩': 'This conversation is too short to compact',
    '摘要用的模型额度不够了，压缩没法跑 —— 去设置里看下那个模型的余额': "The summarizer model is out of quota, so compaction can't run \u2014 check that model's balance in Settings",
    '引擎没起来，压缩要连上它才能跑': "The engine isn't running; compacting needs it",
    # 中途插话 steer (2026-12-09)
    '引擎没起来，这句补充发不出去': "The engine isn't running; this follow-up can't be sent",
    '这句补充没送进去 —— 再发一次试试': "That follow-up didn't get through \u2014 try sending it again",
    '这句已经送进去了，撤不回来': 'That message has already been delivered \u2014 it can no longer be pulled back',
    '这句带附件，撤回会把图一起丢掉 —— 所以不提供撤销': 'This one carries an attachment; pulling it back would drop the image too, so undo is not offered',
    '上一条已经开始执行了，这句单独排在它后面': 'The previous one already started; this one is queued right after it',
    '你补充了一句，排在它后面': 'Your follow-up is queued behind this step',
    '点「拒绝」，它就会带着这句接着做 —— 比「允许」快一步': 'Reject, and it continues with your follow-up \u2014 one step faster than allowing',
    '等待插入 · 这个操作跑完才送到': 'Queued \u00b7 delivered once this step finishes',
    '撤回': 'Undo',    '没确认送到 · 重启前的排队消息': 'Not confirmed \u00b7 queued before the last restart',
}
