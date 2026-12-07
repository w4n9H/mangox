#!/usr/bin/env python3
r"""
团队页**真渲染**出图 —— 不是照着设计稿手画一张 HTML 冒充效果图。

**为什么要这个脚本** (2026-12-02 boss: 「改代码你先基于现有的当前真实的UI给我画一版本出来,
而不是这种html手绘的版本」):

设计稿和真界面之间最容易差的三样东西 —— **字体、度量、配色** —— 恰恰是评价一版布局的唯一依据。
手画的 HTML 里 13px 是我说的, 而真源码里 `CodexTheme` 说的是 12.5; HTML 的间距是我凑的,
而 `Tune` 里的每个数都有出处。两边一旦分叉, 争论的就是一张假图。

⇒ 这个脚本**编译真源码**（`TeamLaneBoard` + 真主题/真字体/真格式化函数），用 `ImageRenderer`
渲染成 PNG。图上每一像素都来自 App 里跑的那一份代码。

## 边界（说清楚它证明了什么、没证明什么）

  ✔ 版式、字号、行高、颜色、头像尺寸、胶囊形状、读数的两级字重 —— 全是真的
  ✔ 浅色 + 深色两版（`CodexTheme.adaptive` 是 NSColor 动态色，必须真的切 appearance 才准）
  ✘ **数据是构造的**（`TeamLanePerson` 是纯值）—— 它证明"长什么样"，不证明"接到真库上是什么样"
  ✘ 滚动条、悬停态、点击后是什么 —— 静态图里没有

用法: `python3 scripts/diag/team_lane_probe.py [输出目录]`
"""

import os
import shutil
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
WORK = '/tmp/mangox-team-lane'
OUT = sys.argv[1] if len(sys.argv) > 1 else '/tmp/mangox-team-lane/out'

# 探针要编译的**真源码** —— 不用副本, 渲的就是 App 里跑的那一份。
# 这份清单是**显式**的: 新依赖要手补（与 `render_probe.py` 同一条约定）。
SOURCES = [
    'mangox/Localization/AppLanguage.swift',
    'mangox/Theme/AppAppearance.swift',        # `CodexTheme.composerShadow` 读 `AppAppearance.isEVA`（EVA 档引入）
    'mangox/Theme/CodexTheme.swift',
    'mangox/Theme/CodexFonts.swift',
    'mangox/Models/SidebarModels.swift',      # `Date.relativeTag`（TeamRowText 依赖）
    'mangox/Models/TeamAvatar.swift',
    'mangox/Models/AssistantLedger.swift',    # AgentTeam 依赖
    'mangox/Models/AgentTeam.swift',          # `TeamState`
    'mangox/Models/SessionConfig.swift',
    'mangox/Models/WatchSourceModels.swift',
    'mangox/Models/NotifyModels.swift',
    'mangox/Models/ScheduledModels.swift',
    'mangox/Views/Scheduled/TeamRowText.swift',
    'mangox/Views/Team/TeamBoardText.swift',
    'mangox/Views/Team/TeamLaneBoard.swift',  # ← 被测的那一份
]

MAIN = r'''
import AppKit
import Foundation
import SwiftUI

let now = Date(timeIntervalSince1970: 1_766_500_000)

func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

/// 活动流要引用的那几个人 —— **id 必须与名册里是同一个**，否则活动流的头像会是空圆点。
let XIAOMAN = UUID(), LAOK = UUID(), LINYI = UUID(), AZHE = UUID()
let HANGZHANG = UUID(), AYA = UUID(), LAOCHEN = UUID(), TANGSHAN = UUID(), XIAOPANG = UUID()
let PERSON_IDS: [String: UUID] = [
    "小满": XIAOMAN, "老 K": LAOK, "林一": LINYI, "阿哲": AZHE, "行长": HANGZHANG,
    "阿雅": AYA, "老陈": LAOCHEN, "唐山": TANGSHAN, "小胖": XIAOPANG,
]

/// 一个人的速写。`stat` 用真实的三格（token / 回合 / 交活），文案走真函数。
func person(_ name: String, _ glyph: String, _ tintIdx: Int?, _ stage: TeamStage,
            _ state: TeamState, _ doing: String, _ duty: String, _ lead: Bool, _ tokens: Int, _ turns: Int, _ done: Int,
            _ detail: TeamLaneDetail? = nil, id: UUID? = nil) -> TeamLanePerson {
    // id 缺省时按名字查 `PERSON_IDS` —— 活动流要**引用同一批人**（头像/队伍色从名册借），
    // 所以那几个人必须有稳定 id；其余人随手一个新 UUID 就够（图上只看版式）。
    let stable = id ?? PERSON_IDS[name] ?? UUID()
    return TeamLanePerson(id: stable,
                   name: name,
                   glyph: glyph,
                   tint: tintIdx.map { CodexTheme.teamTints[$0 % CodexTheme.teamTints.count] },
                   isLead: lead,
                   // 探针没有 `ScheduledTask.role` 这一维, 用 `lead` 当代理（真页面上两者
                   // 大多数时候一致: 队伍里管事的那个就是队长）。图上要读的是**列宽与对齐**,
                   // 不是"谁是谁的管理"。
                   roleText: lead ? "管理" : "执行",
                   stage: stage,
                   ageText: TeamBoardText.ageWord(state, now: now),
                   doing: doing,
                   duty: duty,
                   stat: TeamCardStat(tokens: tokens, turns: turns, doneDelegations: done),
                   stuck: TeamBoardText.isStuck(state, now: now, thresholdHours: Tune.teamLaneStuckHours),
                   detail: detail)
}

/// 预置成展开态的那一行 —— 展开面板只在点开时才画, 静态图里得靠它才看得见。
// 展开着的那一行 = 活动流里那位阿雅（同一个 id: 头像/队伍色从名册借）。
let YAYA = AYA

/// 阿雅的展开内容 —— **照旧版检查器的四段口径**（职责说明 / 模型 / 最近五次 / 台账）。
/// 职责说明**故意写得长**: 旧版那条 200pt 定高横栏就是被这种长度顶穿的（最后一行被底边切一半）。
let yayaDetail = TeamLaneDetail(
    dutyDetail: "安鉴仓库恢复：从 17 张源表恢复 6 张业务目标表。回填顺序必须是 dim_* 先于 fact_*，"
        + "否则外键对不上；回填完还要跑一遍一致性核对，把行数与源表逐一对齐。",
    model: "MiniMax-M3 · reasoning_split",
    recent: [
        TeamLaneRun(id: UUID(), at: "11-30 07:12", goal: "梳理 17 张源表的依赖链路", word: "已交活", tone: .good),
        TeamLaneRun(id: UUID(), at: "11-29 22:40", goal: "回填 dim_org / dim_channel 两张维表", word: "已交活", tone: .good),
        TeamLaneRun(id: UUID(), at: "11-29 15:08", goal: "试跑 fact_install 一天分区", word: "没干成", tone: .bad),
        TeamLaneRun(id: UUID(), at: "11-29 09:31", goal: "核对源表行数与口径", word: "已交活", tone: .good),
        TeamLaneRun(id: UUID(), at: "11-28 20:04", goal: "出恢复方案第一版", word: "作废", tone: .plain),
    ],
    ledgerHead: "验收 6 项 · 已达成 3 · 等你决定 1 件",
    ledgerAt: "更新于 11-30 09:42",
    sessionAvailable: true)

// 16 个人 / 4 组 —— 数量按"在跑那列会溢出（8 人 ⇒ 7 个头像 + ）"设计，
// 因为**溢出才是这个版式要回答的那件事**，全摆得下反而看不出规矩。
let sections: [TeamLaneSection] = [
    TeamLaneSection(id: "t1", name: "写清楚了的", people: [
        person("阿哲", "🐱", 0, .running, .running(since: ago(12)), "改登录页的空态文案", "登录与注册流程的空态、错误态文案", true, 41_200, 12, 9),
        person("小满", "🦊", 0, .running, .running(since: ago(47)), "跑 0.4.2 全量冒烟", "发布前跑全量冒烟：编译 + 语义断言", false, 88_400, 31, 22),
        person("老陈", "🐼", 0, .running, .running(since: ago(64)), "补分享图的单测", "分享卡片的单测与快照回归", false, 12_600, 6, 4),
        person("阿豆", "🦉", 0, .running, .running(since: ago(5)), "重写图片卡的折叠逻辑", "会话内图片卡的折叠与展开行为", false, 3_200, 2, 1),
        person("唐山", "🐝", 0, .running, .running(since: ago(2)), "把团队页的泳道接上", "团队页的布局改造与联调", false, 860, 1, 0),
        person("米粒", "🐬", 0, .idle, .idle(lastActive: nil), "", "登录流程的边界情况排查", false, 0, 0, 0),
    ]),
    TeamLaneSection(id: "t2", name: "前端二组", people: [
        person("林一", "🦁", 1, .running, .running(since: ago(8)), "设置页的音频档位", "设置页音频档位的读写与回落", true, 27_900, 14, 11),
        person("Kev", "🐸", 1, .queued, .queued(at: ago(1)), "等槽位，前面还有 1 个", "前端二组的排班与任务分派", false, 5_100, 3, 2),
        person("小雨", "🐙", 1, .awaiting, .awaiting(since: ago(180)), "要你定：配色对不上怎么办，是先改设计稿还是先改代码", "设计稿配色与暗色板的对齐", false, 19_300, 9, 7),
        person("木头", "🐧", 1, .disabled, .disabled, "", "前端二组的排班与任务分派", false, 0, 0, 0),
    ]),
    TeamLaneSection(id: "t3", name: "数据侧", people: [
        person("老 K", "🐱", 2, .running, .running(since: ago(66)), "重跑 11-28 的日活", "渠道日活报表的口径与重跑", true, 156_000, 44, 38),
        person("阿雅", "🦊", 2, .awaiting, .awaiting(since: ago(2 * 24 * 60 + 195)), "方案要不要动事实表", "安鉴仓库恢复：从 17 张源表恢复 6 张业务目标表的依赖链路与回填方案", false, 63_700, 26, 19, yayaDetail, id: YAYA),
        person("小胖", "🐼", 2, .idle, .idle(lastActive: ago(90)), "", "渠道对比表的日常维护", false, 8_400, 4, 3),
        person("灰灰", "🦉", 2, .disabled, .disabled, "", "数仓恢复的遗留清理", false, 0, 0, 0),
    ]),
    TeamLaneSection(id: "t4", name: "未归属", people: [
        person("行长", "🐝", nil, .running, .running(since: ago(22)), "整理渠道对比表", "各手机厂商渠道的活跃度对比", true, 210_000, 61, 55),
        person("七七", "🐬", nil, .idle, .idle(lastActive: nil), "", "渠道数据的日常核对", false, 0, 0, 0),
    ]),
]

/// 真实内容宽 = 开机默认窗口 1280 − 侧栏 256。**不用一个随手挑的数字** ——
/// 三档**窗口宽**，不是随手挑的数:
///   · **1053** = `Tune.windowMinWidth`（最常见的那档最窄窗口）—— 名单第②列还剩多少给"在干什么"，就看这一档
///   · **1280** = 开机默认
///   · **1680** = 一台 16 寸的常见铺满宽 —— 宽到 240 那块读数会不会"漂在右边"
/// 内容宽 = 窗口 − 侧栏 256，所以三档分别约 797 / 1024 / 1424。
let WINDOWS: [CGFloat] = [1053, 1280, 1680]

/// 活动流 —— 10 条**已收尾**的派活（`TeamActivity.limit`），倒序。
///
/// 名字与头像**故意复用小节里的人名**（`whoId` 指向 `sections` 里的那个 id）:
/// 活动流的头像/队伍色是从名册借的（`TeamLaneBoard.personMap`），换一批不认识的人
/// 就验不出"同一个人在事件轴和名册里长得一样"。
///
/// 覆盖四种态（已交活 / 等回执 / 没干成 / 作废）。副标题只有一段 —— 验收进度那套
/// （「验收 N 项 · 达成 M」）boss 明确说不做，别再加回夹具里。
func activity(_ whoId: UUID, _ who: String, _ at: String, _ goal: String,
              _ kind: TeamActivity.Kind, note: String? = nil,
              summary: String? = nil) -> TeamActivity {
    TeamActivity(id: UUID(), at: at, whoId: whoId, who: who, goal: goal, kind: kind,
                 note: note, summary: summary)
}

let activities: [TeamActivity] = [
    activity(XIAOMAN, "小满", "10:30", "跑 0.4.2 全量冒烟", .delivered,
             summary: "全量冒烟跑完，3149 条断言全绿。细节见台账"),
    activity(LAOK, "老 K", "09:20", "重跑 11-28 的日活", .delivered,
             summary: "渠道口径对齐后重跑，日活比昨天多 3.1%"),
    activity(LINYI, "林一", "09:00", "设置页的音频档位", .awaiting,
             summary: "音频档位改成可回落，暗色下不再发灰"),
    activity(AZHE, "阿哲", "09:00", "改登录页的空态文案", .delivered,
             summary: "空态与错误态各改了三句，中英都过了"),
    activity(HANGZHANG, "行长", "02:40", "整理渠道对比表", .failed,
             note: "模型超时，未重派"),
    activity(AYA, "阿雅", "12-03", "回填 dim_org / dim_channel 两张维表", .delivered,
             summary: "两张维表回填完，行数与源表逐一对齐"),
    activity(LINYI, "林一", "12-03", "修设置页音频档位的回落", .failed,
             note: "宿主缺 node，语法门跳过"),
    activity(LAOCHEN, "老陈", "12-03", "补齐分享卡片的单测", .delivered,
             summary: "补了 12 条单测，覆盖折叠与多图两路"),
    activity(TANGSHAN, "唐山", "12-02", "团队页泳道接上真实数据", .delivered,
             summary: "泳道接到真库，溢出的人只留列头数字"),
    activity(XIAOPANG, "小胖", "12-02", "出渠道对比表第一版", .cancelled,
             note: "口径没定，先作废"),
]

@MainActor
func render(_ dark: Bool, _ windowWidth: CGFloat, _ path: String, openAll: Bool = false,
            noActivities: Bool = false) {
    let name: NSAppearance.Name = dark ? .darkAqua : .aqua
    guard let appearance = NSAppearance(named: name) else { print("FAIL - 造不出 appearance"); return }
    // ⚠️ 两条都要（2026-12-02 实测）：`performAsCurrentDrawingAppearance` 对 ImageRenderer
    //    **不生效** —— 它只影响"当前线程的绘制色板"，而 ImageRenderer 在渲染时会自建
    //    上下文并回到应用级 appearance。所以还要真的把 `NSApp.appearance` 切过去。
    NSApplication.shared.appearance = appearance
    let content = windowWidth - Tune.sidebarWidth
    appearance.performAsCurrentDrawingAppearance {
        let board = TeamLaneBoard(sections: sections,
                                  activities: noActivities ? [] : activities,
                                  totalPeople: sections.reduce(0) { $0 + $1.people.count },
                                  teamCount: sections.filter { $0.id != "t4" }.count,
                                  now: now,
                                  scrollable: false,
                                  initiallyExpanded: YAYA,
                                  // ⚠️ 必须显式给（`nil` = 读本机 UserDefaults）:
                                  //    不给就会把调试时的残留折叠态画进图里，换台机器结果还不一样。
                                  //    默认空集 = "什么都没手动展开" —— 也就是用户第一次打开这一页的样子。
                                  overrideOpenSections: openAll ? Set(sections.map(\.id)) : [],
                                  // ⚠️ 必须显式给: `ImageRenderer` 是**单帧**渲染 ——
                                  //    `onPreferenceChange` 触发的重新布局不会来第二帧，
                                  //    真机那条量宽的路径在离屏渲染里走不通。给的是**内容区实宽**，
                                  //    与真机量到的同一个数（同一个 `frame(width:)`），
                                  //    此后视图与探针走同一个 `columnTwoWidth` 与 `doingDutyLine`。
                                  overrideContentWidth: content)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: board.frame(width: content))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("FAIL - 渲染失败 \(dark ? "dark" : "light") \(Int(windowWidth))")
            return
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("OK   - \(dark ? "深色" : "浅色") 窗 \(Int(windowWidth)) / 内容 \(Int(content))"
                  + "  \(Int(image.size.width))×\(Int(image.size.height))pt  \(path)")
        } catch {
            print("FAIL - 写不进 \(path): \(error)")
        }
    }
}

@MainActor
func numbers(_ windowWidth: CGFloat) -> String {
    let content = windowWidth - Tune.sidebarWidth
    let nameW = TeamBoardText.nameColumnWidth(sections.flatMap { $0.people.map(\.name) })
    // 第②列**直接调真函数**。这里曾经手抄过一套账（漏了行内左右各 8 的 padding），
    // 报出来 295 而实际 279 —— 16pt 就够让最长那行多吞一个半字，而图上看不出来。
    let doing = TeamBoardText.columnTwoWidth(contentWidth: content, nameColumnWidth: nameW)
    return "窗 \(Int(windowWidth)) → 内容 \(Int(content)) · 名字格 \(Int(nameW))pt"
        + " · 第②列 \(Int(doing))pt"
        + " · 泳道可用 \(Int(content - Tune.teamBoardHPadding * 2))pt"
}

/// 这一档下，第②列每一行**实际会被怎么切** —— 直接调真函数（`doingDutyLine`）。
///
/// 不报数量报名单: "丢 3 行"看不出丢的是不是最该看的那三行。
/// 三桶分开报是因为读起来差得远: 「正在干被截」是**主角没说完**，比职责被截更该管。
/// ⚠️ 「职责不画」与「职责截短」是**互斥**的（同一个函数返回两种结果），别加成两次。
@MainActor
func dutyReport(_ windowWidth: CGFloat) -> String {
    let content = windowWidth - Tune.sidebarWidth
    let nameW = TeamBoardText.nameColumnWidth(sections.flatMap { $0.people.map(\.name) })
    let colW = TeamBoardText.columnTwoWidth(contentWidth: content, nameColumnWidth: nameW)
    var noDuty: [String] = []
    var cutDuty: [String] = []
    var cutDoing: [String] = []
    for s in sections {
        for p in s.people {
            // 与视图同一个入参（空职责在这里补成一个 `—`，否则两边算的不是同一行）。
            let duty = p.duty.isEmpty ? "—" : p.duty
            let parts = TeamBoardText.doingDutyLine(doing: p.doing, duty: duty, in: colW)
            if parts.doing != p.doing { cutDoing.append(p.name) }
            if parts.duty.isEmpty { noDuty.append(p.name) }
            else if parts.duty != duty { cutDuty.append(p.name) }
        }
    }
    var bits: [String] = []
    if !noDuty.isEmpty { bits.append("职责不画 \(noDuty.count) 行: " + noDuty.joined(separator: " / ")) }
    if !cutDuty.isEmpty { bits.append("职责截短 \(cutDuty.count) 行: " + cutDuty.joined(separator: " / ")) }
    if !cutDoing.isEmpty { bits.append("正在干截短 \(cutDoing.count) 行: " + cutDoing.joined(separator: " / ")) }
    return bits.isEmpty ? "第②列全长放得下（0 行被切）" : bits.joined(separator: "\n   ")
}

/// 折叠态下每一组**画几行** —— 直接调 `TeamAttention.visible`（与视图同一个函数）。
///
/// 为什么要报这个: 折叠是这一版最大的行为变化，而"组头写 6 人、下面只看到 1 行"在图上
/// 和"数据丢了"长得一模一样。把每组的账报出来，图才读得对。
@MainActor
func foldReport() -> String {
    var lines: [String] = []
    for s in sections {
        let shown = TeamAttention.visible(s.people, open: false)
        let names = shown.isEmpty ? "（整组收起）" : shown.map(\.name).joined(separator: " / ")
        lines.append("   \(s.name)(\(s.id)) \(s.people.count) 人 → 露 \(shown.count) 行: \(names)")
    }
    return lines.joined(separator: "\n")
}

/// 泳道五列各画几个头像 —— 与视图同源（`TeamLaneStyle.drawsAvatars` + `Tune.teamLaneAvatarCap`）。
@MainActor
func laneReport() -> String {
    var bits: [String] = []
    for stage in TeamStage.allCases {
        let n = sections.flatMap(\.people).filter { $0.stage == stage }.count
        let drawn = TeamLaneStyle.drawsAvatars(stage) ? min(n, Tune.teamLaneAvatarCap) : 0
        bits.append("\(TeamBoardText.stageTitle(stage)) \(n) 人/画 \(drawn)")
    }
    return bits.joined(separator: " · ")
}

MainActor.assumeIsolated {
    print("泳道 一行自然流 —— 每组最多画 \(Tune.teamLaneAvatarCap) 个头像（不做 +N），"
          + "画不下的补 +N，只有停用只留数字")
    print("   " + laneReport())
    print("活动流 \(activities.count) 条（上限 \(TeamActivity.limit)）")
    print("名册默认折叠态:")
    print(foldReport())
    for w in WINDOWS { print(numbers(w) + "\n   " + dutyReport(w)) }
    print("")
    for w in WINDOWS {
        let tag = Int(w)
        render(false, w, "\(OUT)/team-lane-light-\(tag).png")
        render(true,  w, "\(OUT)/team-lane-dark-\(tag).png")
    }
    // 第 7 张: 1280 档**全部展开** —— 只为了看"展开后每一行长什么样"。
    // 默认那张才是用户看到的样子；这张是参照（折叠一开，行数与高都变，光看默认那张
    // 验不出名单行自己的版式有没有被活动流挤坏）。
    render(false, 1280, "\(OUT)/team-lane-light-1280-open.png", openAll: true)
    // 事件轴**一条都没有**的样子 —— 空态只在没有数据时才画得出来，日常图里永远看不见。
    render(false, 1280, "\(OUT)/team-lane-light-1280-empty.png", noActivities: true)
    render(true,  1280, "\(OUT)/team-lane-dark-1280-empty.png",  noActivities: true)
}
'''

def main():
    if os.path.exists(WORK):
        shutil.rmtree(WORK)
    os.makedirs(WORK)
    os.makedirs(OUT, exist_ok=True)

    # OUT 要能被编译进 main.swift 里的字面量
    main_src = MAIN.replace('"\\(OUT)/', '"' + OUT + '/')
    with open(os.path.join(WORK, 'main.swift'), 'w', encoding='utf-8') as handle:
        handle.write(main_src)

    binary = os.path.join(WORK, 'probe')
    cmd = ['xcrun', 'swiftc', '-O', 'main.swift']
    cmd += [os.path.join(ROOT, s) for s in SOURCES]
    cmd += ['-o', binary]
    built = subprocess.run(cmd, cwd=WORK, capture_output=True, text=True)
    notes = [l for l in (built.stdout or '').splitlines()
             if 'warning:' in l and 'CoreText note' not in l]
    if notes:
        print('FAIL - 真源码有告警（门禁口径：告警是硬门）')
        print('\n'.join(notes[:10]))
        return 1
    if built.returncode != 0:
        print('FAIL - 编译探针失败')
        print((built.stdout or built.stderr)[-4000:])
        return 1

    ran = subprocess.run([binary], capture_output=True, text=True)
    for line in ran.stdout.splitlines():
        if 'CoreText note' in line or 'CTFontLogSystemFontNameRequest' in line:
            continue
        print(line)
    if ran.returncode != 0:
        print(ran.stderr[-3000:])
    return ran.returncode


if __name__ == '__main__':
    sys.exit(main())
