#!/usr/bin/env python3
"""亮 / 暗 / EVA 三块板的算例 —— 面层级 / 文字对比度 / 不变量判定（纯标准库，零依赖）。

**为什么要第二份实现**：冒烟里的守卫用的是 `CodexTheme.WCAG`（Swift 那份）。只有那一份的话，
"守卫说绿"就无法证伪。这份把同样的公式独立重算一遍，两边数字必须**逐位吻合** ——
不吻合 = 其中一份有 bug（比"守卫绿了但数算错了"好抓得多）。2026-09-21 实测两边一致。

**色值不在这里硬编码** —— 直接解析 `mangox/Theme/CodexTheme.swift`：
  · 暗色取 `enum Dark` 里的 `UInt32` 字面量
  · 亮色取 `adaptive(light: 0x……, dark: …)` 的 light 位
    （2026-10-14 P16 补 —— 在此之前 `load_dark()` 只认 `enum Dark`，**亮色一个 token 都不解析**，
     于是"亮色改了什么颜色都不会响"，P16 §2 把它立为前置门 1）
  · EVA 取 `enum Eva`（2026-12-04）—— 它**只覆盖暗色**，所以语义色（thinking / toolError …
    与 teamTints）在 EVA 档下仍是暗色那一份 ⇒ 这里把两份合并成一个"EVA 实际渲染成什么样"的表，
    再按暗色的模型判它（面链单调 / 文字带上限 / 内嵌面亮于正文面）。
    ⚠️ 语义色**不跟主题走**是**有意的**：'橙色 = 危险'随主题漂，事故就是这么来的。
否则本文件就成了**第三个真源**，主题改了、算例还在验旧色值，正是我们要防的那种漂移。
这里独立的只有"公式"，不是"数据"。

用法:
  python3 scripts/diag/palette_probe.py                  # 三块板全量（run.sh 跑的就是这个）
  python3 scripts/diag/palette_probe.py --dark           # 只看暗色
  python3 scripts/diag/palette_probe.py --light          # 只看亮色
  python3 scripts/diag/palette_probe.py --eva            # 只看 EVA
  python3 scripts/diag/palette_probe.py --hex 1E1E26     # 单个色的亮度 / 与页面底的比值
  python3 scripts/diag/palette_probe.py --contrast C8C8D0,2C2C35

退出码: 0 = 全部不变量成立；1 = 有越界（调参调到越界时立刻看得见，不用等跑整条冒烟）。
"""

import os
import re
import sys

THEME = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)),
                 '..', '..', 'mangox', 'Theme', 'CodexTheme.swift'))


# ---------------------------------------------------------------- WCAG 数学

def luminance(hexv):
    """WCAG 2.x 相对亮度。sRGB 线性化 + Rec.709 权重。"""
    def lin(v):
        c = (v & 0xFF) / 255.0
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    return 0.2126 * lin(hexv >> 16) + 0.7152 * lin(hexv >> 8) + 0.0722 * lin(hexv)


def contrast(a, b):
    la, lb = luminance(a), luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)


def saturation(hexv):
    """HSV 的 S（0~1）。**只为"白叠加把高饱和底洗灰"这一个形态存在**。

    对比度看不见它：`0x161029` 上叠白 10% 得 `0x2D283E`，对比度 1.30:1、亮度也正常，
    只有饱和度 0.61 → 0.35。⇒ "侧栏不像 EVA"这件事没有任何亮度判据抓得到。
    """
    r, g, b = (hexv >> 16) & 0xFF, (hexv >> 8) & 0xFF, hexv & 0xFF
    mx, mn = max(r, g, b), min(r, g, b)
    return 0.0 if mx == 0 else (mx - mn) / mx


def composite_white(base, alpha):
    """把纯白以 `alpha` 叠在 `base` 上 —— 复现 `overlay()` 的暗色那条路。

    只给判据算"叠加结果"，**不生成真颜色**（真颜色必须走 `overlay()` 的动态 provider）。
    """
    out = 0
    for shift in (16, 8, 0):
        c = (base >> shift) & 0xFF
        v = max(0, min(255, round(c + (255 - c) * alpha)))
        out |= v << shift
    return out


SIDEBAR_SEL_S_FLOOR = 0.55


# ---------------------------------------------------------------- 解析真源

def _read_theme(path):
    if not os.path.exists(path):
        sys.exit(f'找不到主题文件: {path}')
    with open(path, encoding='utf-8') as f:
        return f.read()


def _bare(name):
    """`bgBaseStock` → `bgBase`。

    ⚠️ 2026-12-04（EVA 档落地）新增：一个 token 从
        `static let bgBase = adaptive(light: 0x…, dark: Dark.bgBase)`
    拆成了
        `static let bgBaseStock = adaptive(…)` + `bgBaseEva` + `static var bgBase { pick(…) }`
    —— 前两行都长得像"一个 token 的定义"，直接拿 `\\w+` 当 key 会得到 `bgBaseStock`，
    于是**亮色表里一个真名字都没有**（判据全部 `if fg not in colors: continue` 静默跳过）。
    这就是那条老坑（新写法 = 一条"未登记就免疫门禁"的缝）的第三次出现，所以在这里归一。
    """
    return name[:-len('Stock')] if name.endswith('Stock') else name


def load_dark(path=THEME):
    """暗色值 —— **两个来源合并**（这一点曾经是个洞）。

      ① `enum Dark` 里的 `static let X: UInt32 = 0x…`
      ② `adaptive(light: …, dark: 0x…… | Dark.x)` 的 dark 位
         ⚠️ 板块色（info / thinking / toolError / …）在 2026-10-14 之前**只存在于 ②**，
            旧版这里只读 ① ⇒ **算例与冒烟一个板块色都没守**，而板块色正是工具行的主色。
            现在板块色两侧都住进 `enum Dark` 了，但 ② 仍然要解析 —— 否则下次有人
            在 `adaptive()` 里直接写字面量，又会**静默漏掉**（这次就是漏了才发现）。
    """
    text = _read_theme(path)
    m = re.search(r'\benum Dark \{(.*?)\n    \}', text, re.S)
    if not m:
        sys.exit('在主题文件里定位不到 enum Dark（改了结构就要同步改本脚本）')
    body = m.group(1)
    colors = {k: int(v, 16) for k, v in
              re.findall(r'static let (\w+): UInt32\s*=\s*0x([0-9A-Fa-f]+)', body)}
    alphas = {k: float(v) for k, v in
              re.findall(r'static let (\w+): Double\s*=\s*([0-9.]+)', body)}
    for mm in re.finditer(
            r'static let (\w+)\s*=\s*adaptive\(light:\s*0x[0-9A-Fa-f]+,\s*dark:\s*([^)]+)\)',
            text):
        key, spec = _bare(mm.group(1)), mm.group(2).strip()
        if spec.startswith('Dark.'):
            ref = spec[len('Dark.'):]
            if ref not in colors:
                sys.exit(f'adaptive(dark: Dark.{ref}) 指向 enum Dark 里不存在的常量')
            continue          # ① 已经拿到了同一个值
        try:
            colors[key] = int(spec, 16)
        except ValueError:
            sys.exit(f'解析不了 adaptive(dark: {spec}) —— 改了写法就要同步改本脚本')
    return colors, alphas


def load_light(path=THEME):
    """从 `CodexTheme` 主体取 `adaptive(light: 0x……, dark: …)` 的 light 位。

    ⚠️ 只认**同一行里**写着的 light 字面量 —— `adaptive(light: A, dark: B)` 这种跨行写法
    会漏（当前文件全是单行，真出现跨行就补正则，别让它静默漏项）。
    """
    text = _read_theme(path)
    colors = {_bare(k): int(v, 16) for k, v in re.findall(
        r'static let (\w+)\s*=\s*adaptive\(light:\s*0x([0-9A-Fa-f]+)', text)}
    if not colors:
        sys.exit('解析不到任何 adaptive(light:) 字面量（改了写法就要同步改本脚本）')
    return colors


def load_eva(path=THEME):
    """`enum Eva` —— 与 `load_dark` 形状相同（都是 `static let X: UInt32 = 0x…`），
    但**只覆盖暗色**，所以它自己的表里只有面 / 描边 / 文字 / 品牌色。

    `_strip` 不适用：`enum Eva` 里没有 `Stock` 后缀的东西，也不该有 ——
    它如果出现 `xxxStock`，说明有人把两档的写法混进同一个 enum，那要**当场报错**，
    不能悄悄归一（归一就把它盖住了）。
    """
    text = _read_theme(path)
    m = re.search(r'\benum Eva \{(.*?)\n    \}', text, re.S)
    if not m:
        sys.exit('在主题文件里定位不到 enum Eva（改了结构就要同步改本脚本）')
    body = m.group(1)
    colors = {k: int(v, 16) for k, v in
              re.findall(r'static let (\w+): UInt32\s*=\s*0x([0-9A-Fa-f]+)', body)}
    if not colors:
        sys.exit('enum Eva 里一个 UInt32 字面量都解析不到（改了写法就要同步改本脚本）')
    stray = [k for k in colors if k.endswith('Stock')]
    if stray:
        sys.exit(f'enum Eva 里出现了 {stray} —— 两档的写法混进了同一个 enum')
    return colors


def load_tints(path=THEME):
    """团队色的六对 —— **数组写法，上面两个 load_* 都看不见它**。

    `static let teamTints: [Color] = [ adaptive(light: 0x…, dark: 0x…), … ]` 与
    "一个 token 一行"的写法形状不同，`load_dark` / `load_light` 的正则都要求
    `static let 名字 = adaptive(` ⇒ 一个都匹配不到。**这就是那条老坑的第二次出现**:
    新颜色不进算例 = 一条「未登记就免疫门禁」的缝（2026-10-14 定过：新 token 不登记就一条判据都不进）。
    所以这里单开一个解析器，并在 `report_tints` 里给它们一条地板。
    """
    text = _read_theme(path)
    m = re.search(r'static let teamTints: \[Color\] = \[(.*?)\n    \]', text, re.S)
    if not m:
        sys.exit('在主题文件里定位不到 teamTints 数组（改了写法就要同步改本脚本）')
    pairs = re.findall(r'adaptive\(light:\s*0x([0-9A-Fa-f]{6}),\s*dark:\s*0x([0-9A-Fa-f]{6})\)',
                       m.group(1))
    if not pairs:
        sys.exit('teamTints 里解析不到 adaptive(light:dark:) 对 —— 改了写法就要同步改本脚本')
    return [(int(a, 16), int(b, 16)) for a, b in pairs]


# 队伍色的下限。它是**图形元素**（3px 竖条 / 6pt 圆点），按 WCAG 1.4.11 的非文字对比度
# 本是 3.0；这里抬到 3.5 是因为它要**互相区分**才成立 —— 两个色都贴着地板时，
# 并排摆着会读成同一个色（那时"不同团队有颜色区分"这句话就不成立了）。
TINT_FLOOR = 3.5
# 它画在两种面片上: 卡片左侧的竖条（`bgCard`）与筛选栏队名前的圆点（`contentPanel`）。
# 两个都要守 —— 只守一个的话，恰好另一个面片上的那一处会静默变淡。
TINT_BASES = ['bgCard', 'contentPanel']
# 面层级链 —— 顺序即语义（冒烟守同一条）。改顺序 = 改层次，必须有意为之。
# ⚠️ **只对暗色成立**：亮色是"白纸 + 灰块"（卡片比纸**暗**），根本没有一条递增链。
#    别把这条链套到亮色上 —— 会得到"从第一天就是红的"假判据（P16 §3 实测过）。
CHAIN = ['bgBase', 'bgSidebar', 'bgChat', 'bgInput',
         'contentPanel', 'bgCard', 'bgElevated', 'bgPill']

# (标签, 文字 token, 底色 token, 下限, 上限或 None) —— 与 smokeMain 的 T-COLOR 段同源同界
BANDS = [
    ('正文    ', 'textPrimary',   'contentPanel', 9.0, 12.5),
    ('mono    ', 'textMono',      'contentPanel', 7.5, 10.0),
    ('次级    ', 'textSecondary', 'contentPanel', 6.0, 8.5),
    ('三级    ', 'textTertiary',  'contentPanel', 4.5, None),
    ('卡上正文', 'textPrimary',   'bgCard',       8.5, None),
    ('卡上mono', 'textMono',      'bgCard',       7.0, None),
]

# 亮色：**只有地板，没有上限**。上限来自 halation（亮字压暗底才有光晕），
# 深字压浅底没有这个问题 ⇒ 搬暗色的 BANDS 会得到假红（P16 §3）。
#
# ⚠️ 2026-10-14（P16 亮色批次落地：换纸 + 两条文字压深）：原来的第 5 个字段
#    「本轮已知破线」**已整条删除**。它当时是临时的 —— `卡上三级` 4.10 / `muted` 2.55
#    本来就是破的，而那一轮不动亮色板。现在两条都过了（4.57 / 3.21），名单为空。
#    为什么连机制一起删：豁免按**名字**记 ⇒ 谁把 #666E78 退回 #6E7781，门只会打
#    「已知破线」而**不变红**，等于门被悄悄卸掉。**判据必须能变红**，不留后门。
LIGHT_BANDS = [
    ('正文    ', 'textPrimary',   'contentPanel', 4.5),
    ('mono    ', 'textMono',      'contentPanel', 4.5),
    ('次级    ', 'textSecondary', 'contentPanel', 4.5),
    ('三级    ', 'textTertiary',  'contentPanel', 4.5),
    ('卡上正文', 'textPrimary',   'bgCard',       4.5),
    ('卡上mono', 'textMono',      'bgCard',       4.5),
    # 这两条曾是「已知破线」，P16 收掉了 —— 现在它们是**真断言**。
    ('卡上三级', 'textTertiary',  'bgCard',       4.5),
    ('muted   ', 'textMuted',     'contentPanel', 3.0),
    # 侧栏那行版本号小字 (2026-10-16): 它是**第一个**在 bgSidebar 上拿三级文字当正文用的地方
    # —— 上面所有档都算在 contentPanel / bgCard 上, 盖不到"侧栏底 + 三级文字"这个组合。
    ('侧栏三级', 'textTertiary',  'bgSidebar',    4.5),
]

# ---------------------------------------------------------------- P16 工具行

# **一个色可能同时承担两种角色，判据线不同**：
#   · 竖条 / 图标 = **图形元素** —— WCAG 1.4.11 非文字对比度，下限 3.0
#   · kind 标签   = **12pt semibold 文字** —— WCAG AA 正文，下限 4.5
# ⚠️ 所以"它值多少"与"拿它干什么"必须分开说：暗色 `toolError` 3.98 只够当图形，
#    亮色 `thinking` 3.72 反过来只够当图形 —— **两个主题的受害色不同**。
PLATE_TOKENS = ['info', 'thinking', 'toolRunning',
                'toolDone', 'toolError', 'toolQueued', 'blocked']
GRAPHIC_FLOOR = 3.0
TEXT_FLOOR = 4.5

# **政策**：kind 标签"当文字用"的色 —— 真源 = `ToolCallCardView.kindColor`。
# 往这个名单里加色 = 声明"它要当文字读" ⇒ 它必须过 4.5。
#
# ⚠️ 2026-10-21 换过一次人：`info` → `textTertiary`。boss「工具和思考这个左侧配色太鲜艳」
#    ⇒ 类别不再上色（竖条 → `railNeutral`、标签 → `textTertiary`），**颜色只给状态**。
#    `info` 退出这个名单，但它仍在 `PLATE_TOKENS` 里（代码块关键字色还在用它）。
KIND_TEXT_TOKENS = ['textTertiary']

# 工具行 / 思考行的**竖条**（2026-10-21 新立）。它**不是**图形元素 ——
# 竖条不承载信息（"这是什么"由 `bash` 那两个字说），所以既不该按 3.0 守，也不该无限淡下去。
# 判据 = **装饰带 [1.15, 2.2]**：
#   · 下限 1.15 —— 再淡就等于没画（参照 `guide` 亮色 1.29）；
#   · **上限 2.2 —— 这才是本次要立的半边**：旧值亮色 `thinking`@0.7 = 2.31、`info` = 4.89，
#     都在带外。"太鲜艳"这件事以前在亮色侧**一条数值都拦不住**（P16 §3：亮色只有地板）。
RAIL_BAND = [('railNeutral', 'contentPanel', 1.15, 2.2)]

# 聊天流内嵌面（输出区 / diff 预览）用的底色 —— 真源 = `ToolCallCardView` / `DiffPreviewView`。
# 铁律（P10.8b）：**内嵌面必须与它所在的正文面可分辨，且方向跟着该主题的模型走** ——
#   暗色 "面越高越亮" ⇒ 必须**严格亮于** contentPanel（否则在正文面上挖出近黑洞）
#   亮色 "纸 + 灰块" ⇒ 必须**严格暗于** contentPanel（否则灰块消失，与纸同色）
INLINE_FACE = 'bgCard'


def fmt_band(lo, hi):
    return f'{lo}~{hi}' if hi is not None else f'≥{lo}'


# ---------------------------------------------------------------- 单主题报告

def report_light(colors, argv):
    bad = []
    print('=== 亮色（基准 = contentPanel，只有地板、没有上限）===')
    print(f'  contentPanel #{colors["contentPanel"]:06X}   L={luminance(colors["contentPanel"]):.5f}\n')

    print('  亮色**不守面链单调性** —— 它是"白纸 + 灰块"（卡片比纸暗），没有递增链：')
    for name in CHAIN:
        if name in colors:
            print(f'    {name:14s} #{colors[name]:06X}   L={luminance(colors[name]):.5f}')
    print()

    print('  文字对比度（地板 4.5 / muted 3.0）:')
    for label, fg, bg, lo in LIGHT_BANDS:
        if fg not in colors or bg not in colors:
            continue
        c = contrast(colors[fg], colors[bg])
        ok = c >= lo
        if not ok:
            bad.append(f'亮色 {label.strip()}: {c:.2f}:1 跌破地板 {lo}')
        print(f'    {label} {fg:14s} ← {bg:13s} {c:6.2f}:1   [≥{lo}]  '
              f'{"OK" if ok else "跌破地板"}')
    print()
    return bad


def report_dark(colors, alphas, argv):
    bad = []
    print('=== 暗色（面链 + 文字舒适区，两面都守）===')
    print(f'  contentPanel #{colors["contentPanel"]:06X}   L={luminance(colors["contentPanel"]):.5f}\n')

    print('  面层级（亮度必须严格单调递增）:')
    for name in CHAIN:
        if name not in colors:
            sys.exit(f'链上缺面: {name} —— CodexTheme.swift 与 CHAIN 不同步')
        print(f'    {name:14s} #{colors[name]:06X}   L={luminance(colors[name]):.5f}')
    for a, b in zip(CHAIN, CHAIN[1:]):
        if not luminance(colors[a]) < luminance(colors[b]):
            bad.append(f'面层级: {a} 不比 {b} 暗')
    print()

    print('  文字对比度（基准 = 正文真正坐的那一层）:')
    for label, fg, bg, lo, hi in BANDS:
        c = contrast(colors[fg], colors[bg])
        ok = c >= lo and (hi is None or c <= hi)
        if not ok:
            bad.append(f'{label.strip()}: {c:.2f}:1 越界 [{fmt_band(lo, hi)}]')
        print(f'    {label} {fg:14s} ← {bg:13s} {c:6.2f}:1   [{fmt_band(lo, hi)}]  {"OK" if ok else "越界"}')
    print()

    lift = luminance(colors['contentPanel']) / luminance(colors['bgChat'])
    if lift < 1.5:
        bad.append(f'正文面抬离页面底不足: {lift:.2f}× < 1.5×')
    print(f"  正文面抬升      contentPanel/bgChat = {lift:.2f}×   [≥1.5×]  {'OK' if lift >= 1.5 else '越界'}")

    floor = luminance(colors['bgBase'])
    if floor < 0.004:
        bad.append(f'地板触及纯黑: {floor:.5f} < 0.004')
    print(f"  地板不碰纯黑    bgBase L = {floor:.5f}          [≥0.004]  {'OK' if floor >= 0.004 else '越界'}")

    ha, sa = alphas.get('hoverAlpha'), alphas.get('selectedAlpha')
    if ha is not None and sa is not None:
        if not sa > ha:
            bad.append(f'选中不比悬停实: selected={sa} <= hover={ha}')
        print(f"  选中比悬停实    selected {sa} > hover {ha}      {'OK' if sa > ha else '越界'}")

    ref = contrast(colors['textPrimary'], colors['bgElevated'])
    print(f'  参照 Settings 卡面 (bgElevated) 正文 = {ref:.2f}:1'
          f'  —— 想把正文再往下压，就抬 contentPanel 并连带抬 bgCard/bgElevated/bgPill')
    print()
    return bad, []


def report_eva(colors):
    """EVA 档 —— **按暗色的模型判**（它是深色专属，不是第四套模型）。

    ⚠️ 一条**有意的减法**：`accent` 没有地板。暗色自己的 `accent` 在正文面上是 4.09:1，
    EVA 是 4.14:1 —— 两者同一档。这里若给它定 4.5，**暗色当场就红**；
    定 3.0 又变成一条恒真的门。所以只打印不判，并把这句话写在这里 ——
    "没判"要看得见，不能读成"判过了"。
    """
    bad = []
    print('=== EVA（深色专属 —— 面链 / 文字带 / 抬升 / 地板，全部照暗色那套）===')
    print(f'  contentPanel #{colors["contentPanel"]:06X}   L={luminance(colors["contentPanel"]):.5f}\n')

    print('  面层级（亮度必须严格单调递增）:')
    for name in CHAIN:
        if name not in colors:
            sys.exit(f'EVA 链上缺面: {name} —— CodexTheme.swift 与 CHAIN 不同步')
        print(f'    {name:14s} #{colors[name]:06X}   L={luminance(colors[name]):.5f}')
    for a, b in zip(CHAIN, CHAIN[1:]):
        if not luminance(colors[a]) < luminance(colors[b]):
            bad.append(f'EVA 面层级: {a} 不比 {b} 暗')
    print()

    # 八级面全挤在 0.004~0.028 这 7 倍里（暗色是 0.0058~0.043，7.4 倍）⇒ 相邻两级的
    # **亮度比**极小，区分靠色相偏紫。这里把最紧的那一对打出来，让人调参时知道余量在哪。
    ratios = [(b, luminance(colors[b]) / luminance(colors[a]))
              for a, b in zip(CHAIN, CHAIN[1:])]
    tight, tight_r = min(ratios, key=lambda p: p[1])
    print(f'  最紧的一级台阶  {tight} = {tight_r:.3f}×   （相邻面亮度比，靠色相而非间距区分）')
    if 'teamCardRaised' in colors:
        raised, card = luminance(colors['teamCardRaised']), luminance(colors['bgCard'])
        ok = raised > card
        if not ok:
            bad.append(f'EVA 团队页"浮起"卡面 L {raised:.5f} ≤ bgCard {card:.5f} —— 读成同一张卡')
        print(f'  浮起卡面        teamCardRaised/bgCard = {raised / card:.2f}×  '
              f'[必须 >1×]  {"OK" if ok else "越界"}')
    print()

    print('  文字对比度（基准 = 正文真正坐的那一层）:')
    for label, fg, bg, lo, hi in BANDS:
        c = contrast(colors[fg], colors[bg])
        ok = c >= lo and (hi is None or c <= hi)
        if not ok:
            bad.append(f'EVA {label.strip()}: {c:.2f}:1 越界 [{fmt_band(lo, hi)}]')
        print(f'    {label} {fg:14s} ← {bg:13s} {c:6.2f}:1   [{fmt_band(lo, hi)}]  '
              f'{"OK" if ok else "越界"}')
    print()

    # **纸必须是一整块**（2026-12-07 boss：「左侧栏的颜色和对话区域颜色严重不一致」）。
    #
    # ⚠️ 这一条**取代**了原来的「正文面抬离页面底 ≥1.5×」—— 不是卸门，是模型变了：
    #    那条判据来自暗色档（"正文面要从页面底浮起来"），而在 EVA 这种**高饱和皮肤**上，
    #    亮度递进读出来的是**颜色递进**：侧栏 0x161029 → 正文面 0x2C2056 = 3.19×，
    #    眼睛看到的是"两种紫"而不是"同一张纸的两个高度"（暗色档同样的 2.11× 之所以没事，
    #    是因为它饱和度只有 20%，近中性灰）。
    #    ⇒ 新模型：侧栏 / 页面底 / 正文面 = 一整块紫，层次**全部交给卡面**（卡/面 2.07×）。
    #
    # 上界 1.40 = 病本身的判据（超过就是"两种颜色"）；下界 1.05 = 别写死成同一个值
    # （那样两栏之间只剩一条分隔线，窗口一缩就看不清边界）。
    side = luminance(colors['bgSidebar'])
    panel = luminance(colors['contentPanel'])
    paper = panel / side if side else 0
    ok_paper = 1.05 <= paper <= 1.40
    if not ok_paper:
        bad.append(f'EVA 纸不是一整块: 侧栏/正文面 = {paper:.2f}× ∉ [1.05, 1.40]'
                   f'（>1.40 = 侧栏和对话区读成两种颜色；<1.05 = 两栏分不开）')
    print(f"  纸是一整块      侧栏/正文面 = {paper:.2f}×   [1.05~1.40]  "
          f"{'OK' if ok_paper else '越界'}")
    inner = panel / luminance(colors['bgChat']) if luminance(colors['bgChat']) else 0
    print(f"  （说明）正文面/页面底 = {inner:.2f}× —— 有意压平，正文区与页面底是同一块纸")

    # **信息层**（2026-12-07）：紫不再是唯一主角 —— 标题与表格表头换成 NERV 那套橙。
    # 两条判据，各守一个失败模式：
    #   ① 橙当文字读，必须过 AA（不是"看着挺亮"就算）
    #   ② 表头底必须与卡面分得开（否则它在卡上只是一个"稍深的方块"，信息层的边界没了）
    if 'headingText' in colors and 'tableHeaderText' in colors and 'tableHeaderFill' in colors:
        hc = contrast(colors['headingText'], colors['contentPanel'])
        if hc < TEXT_FLOOR:
            bad.append(f'EVA 标题橙当文字读跌破 AA: {hc:.2f}:1 < {TEXT_FLOOR}')
        print(f"  标题橙 headingText   ← contentPanel  {hc:5.2f}:1   [≥{TEXT_FLOOR}]  "
              f"{'OK' if hc >= TEXT_FLOOR else '跌破'}")
        tc = contrast(colors['tableHeaderText'], colors['tableHeaderFill'])
        fc = contrast(colors['tableHeaderFill'], colors['bgCard'])
        ok_h = tc >= TEXT_FLOOR and fc >= 1.15
        if tc < TEXT_FLOOR:
            bad.append(f'EVA 表头字在暗琥珀底上跌破 AA: {tc:.2f}:1 < {TEXT_FLOOR}')
        if fc < 1.15:
            bad.append(f'EVA 表头底与卡面分不开: {fc:.2f}:1 < 1.15')
        print(f"  表格表头 字←底 {tc:5.2f}:1 [≥{TEXT_FLOOR}] / 底←卡面 {fc:4.2f}:1 [≥1.15]  "
              f"{'OK' if ok_h else '越界'}")
    else:
        bad.append('EVA 信息层 token（headingText / tableHeaderText / tableHeaderFill）没解析到')

    # 侧栏时间戳**不在这里判**（2026-12-07）：试过 EVA 档改橙，boss 实机看过说「有点奇怪」
    # ⇒ 还原成 `textMuted`，判据一并拆掉。别再为它立 token —— 时间戳是次要信息，不该有专属色。

    floor = luminance(colors['bgBase'])
    if floor < 0.004:
        bad.append(f'EVA 地板触及纯黑: {floor:.5f} < 0.004')
    print(f"  地板不碰纯黑    bgBase L = {floor:.5f}          [≥0.004]  "
          f"{'OK' if floor >= 0.004 else '越界'}")

    ac = contrast(colors['accent'], colors['contentPanel'])
    print(f'  品牌色 accent   对正文面 = {ac:.2f}:1   （不判 —— 见 report_eva 头注）')

    # **压在品牌色填充上的字** —— 这一条必须判：EVA 的品牌色是浅绿，白字在上面只有 1.13:1。
    # 亮/暗两档不在此列（白字压 #DD5742 = 3.9:1，是它们既有的观感，改它等于改两套皮肤）。
    if 'onAccent' in colors:
        c = contrast(colors['onAccent'], colors['accent'])
        ok = c >= 4.5
        if not ok:
            bad.append(f'EVA 压在 accent 上的字只有 {c:.2f}:1 < 4.5 —— 荧光绿是浅色，字必须深')
        print(f'  按钮字 onAccent 对 accent = {c:5.2f}:1   [≥4.5]  {"OK" if ok else "越界"}')
    else:
        bad.append('EVA 缺 onAccent —— 品牌色是浅绿，没有它主按钮的字就只能靠调用点猜')
    print()
    return bad


# ---------------------------------------------------------------- 板块色 / 内嵌面

def report_plate(theme_name, colors, bad):
    """板块色：**剩下的彩色面**（代码块关键字 / 进行中 / 出错 / 待审批）。

    ⚠️ 2026-10-21 起 `info` 与 `thinking` **不再是竖条色**（竖条 → `railNeutral`，见 `RAIL_BAND`）。
    它们留在这里是因为还有别的用法，而那用法同样是"状态/相态"，照样该守 3.0。
    """
    panel = colors['contentPanel']
    print(f'  板块色（{theme_name}）—— 剩下的彩色面，图形线 {GRAPHIC_FLOOR}:')
    for name in PLATE_TOKENS:
        if name not in colors:
            continue
        g = contrast(colors[name], panel)
        g_ok = g >= GRAPHIC_FLOOR
        if not g_ok:
            bad.append(f'{theme_name} 板块色 {name}: 图形对比度 {g:.2f}:1 < {GRAPHIC_FLOOR}')
        print(f'    {name:12s} #{colors[name]:06X}   图形 {g:.2f} {"OK" if g_ok else "越界"}')
    print()


def report_rail(theme_name, colors, bad):
    """竖条 = **装饰档**。上下两条线都要守 —— 上界那半边是新立的。"""
    print(f'  竖条（{theme_name}，装饰档 {RAIL_BAND[0][2]}~{RAIL_BAND[0][3]}）:')
    for name, base, lo, hi in RAIL_BAND:
        if name not in colors or base not in colors:
            bad.append(f'{theme_name} 竖条 {name} / 基准 {base} 解析不到')
            continue
        c = contrast(colors[name], colors[base])
        ok = lo <= c <= hi
        if not ok:
            bad.append(f'{theme_name} 竖条 {name} 落在装饰带外: {c:.2f}:1 不在 '
                       f'[{fmt_band(lo, hi)}] —— 太淡等于没画 / 太响就是"鲜艳"')
        print(f'    {name:12s} #{colors[name]:06X} ← {base:13s} {c:6.2f}:1   '
              f'[{fmt_band(lo, hi)}]  {"OK" if ok else "带外"}')
    print()


def report_kind_text(theme_name, colors, bad):
    """kind 标签**当文字读** —— 真源 = `ToolCallCardView.kindColor`。"""
    panel = colors['contentPanel']
    print(f'  kind 标签（{theme_name}，当文字读 ⇒ 必须 ≥{TEXT_FLOOR}）:')
    for name in KIND_TEXT_TOKENS:
        if name not in colors:
            bad.append(f'{theme_name} kind 标签色 {name} 在主题里解析不到')
            continue
        c = contrast(colors[name], panel)
        ok = c >= TEXT_FLOOR
        if not ok:
            bad.append(f'{theme_name} kind 标签 {name}: 只有 {c:.2f}:1 < {TEXT_FLOOR}')
        print(f'    {name:12s} #{colors[name]:06X}   {c:6.2f}:1   '
              f'[≥{TEXT_FLOOR}]  {"OK" if ok else "跌破"}')
    print()


def report_inline_face(theme_name, colors, direction, bad):
    """内嵌面 vs 正文面 —— 方向按主题模型走（暗色亮于 / 亮色暗于）。"""
    if INLINE_FACE not in colors:
        return
    fl, pl = luminance(colors[INLINE_FACE]), luminance(colors['contentPanel'])
    ok = fl > pl if direction == 'above' else fl < pl
    word = '严格亮于' if direction == 'above' else '严格暗于'
    if not ok:
        bad.append(f'{theme_name} 内嵌面 {INLINE_FACE} 未{word}正文面 '
                   f'(L {fl:.5f} vs {pl:.5f}) —— 它会与正文面分不开')
    print(f'    {INLINE_FACE:12s} #{colors[INLINE_FACE]:06X} vs contentPanel = '
          f'{fl / pl if pl else 0:.2f}× 亮度比（内嵌面/正文面）'
          f'   [必须{word}正文面]  {"OK" if ok else "越界"}')
    print()


def report_tints(theme_name, colors, tints, bad, which):
    """团队色 —— 图形元素地板，且**两个面片都要过**（卡片竖条 / 筛选栏圆点）。

    `which` 显式传 `'light'` / `'dark'`，**不从 theme_name 反推** ——
    EVA 也取暗色那一份（它只覆盖暗色），若照名字猜，'EVA' 会落进 else 恰好也对，
    那就是一个"碰巧成立"的判据（以后多一块板就会静默取错）。
    """
    if not tints:
        bad.append(f'{theme_name} 一个队伍色都解析不到')
        return
    print(f'  团队色（{theme_name}）—— 3px 竖条 / 6pt 圆点，图形线 {TINT_FLOOR}:')
    for i, (lv, dv) in enumerate(tints):
        v = lv if which == 'light' else dv
        worst = None
        for base in TINT_BASES:
            if base not in colors:
                bad.append(f'{theme_name} 团队色 #{i} 的基准面 {base} 解析不到')
                continue
            c = contrast(v, colors[base])
            worst = c if worst is None else min(worst, c)
            if c < TINT_FLOOR:
                bad.append(f'{theme_name} 团队色 #{i} 在 {base} 上只有 {c:.2f}:1 '
                           f'< {TINT_FLOOR}（淡到看不出是哪个色）')
        print(f'    tint{i}    #{v:06X}   最差 {worst:6.2f}:1  '
              f'{"OK" if worst and worst >= TINT_FLOOR else "跌破"}')
    print()


def report_sidebar_selected(colors, dark_colors, dark_alphas, bad):
    """侧栏选中底 —— 全项目**唯一一处"实色替叠加"**（2026-12-04 17:20 boss 拍板）。

    守两件事，各有一个具体的失败模式：
      ① **不许被白叠加洗灰**。`overlay()` 是"暗色加白"，白压在高饱和紫上会掉饱和度，
         而对比度 / 亮度全都正常 ⇒ 任何亮度判据都抓不到。所以这条只能量 S。
      ② **强度与暗色那套同带**。给侧栏开专用值等于破了 `selected` 头注里
         「同一个选中不该有两套强度」—— 破了就要有人盯着，否则"同一个选中两种强度"
         就是迟早的事。
    """
    if 'sidebarSelected' not in colors:
        bad.append('EVA 侧栏选中底 sidebarSelected 没解析到（新增了就该登记，否则等于免疫门禁）')
        return
    sel = colors['sidebarSelected']
    side = colors['bgSidebar']
    s = saturation(sel)
    c = contrast(sel, side)
    print('  侧栏选中底（EVA，唯一一处"实色替叠加"）:')
    ok_s = s >= SIDEBAR_SEL_S_FLOOR
    print(f'    sidebarSelected #{sel:06X}  对 bgSidebar {c:.2f}:1   '
          f'饱和度 {s * 100:.0f}%  [≥{SIDEBAR_SEL_S_FLOOR * 100:.0f}%]  '
          f'{"OK" if ok_s else "被洗灰"}')
    if not ok_s:
        bad.append(f'EVA 侧栏选中底被白叠加洗灰: 饱和度只有 {s * 100:.0f}% '
                   f'< {SIDEBAR_SEL_S_FLOOR * 100:.0f}%（对比度却完全正常，所以只有这条抓得到）')
    ghost = composite_white(side, dark_alphas.get('selectedAlpha', 0.10))
    print(f'    （对照）白叠加会得到 #{ghost:06X}，饱和度只有 '
          f'{saturation(ghost) * 100:.0f}% —— 这就是"侧栏看着和深色主题没区别"的全部原因')
    dside = dark_colors['bgSidebar']
    dsel = composite_white(dside, dark_alphas.get('selectedAlpha', 0.10))
    dc = contrast(dsel, dside)
    ok_c = abs(c - dc) <= 0.15
    print(f'    强度对照：暗色白叠加 {dc:.2f}:1 / EVA 实色 {c:.2f}:1   '
          f'差 {abs(c - dc):.2f}  [≤0.15]  {"OK" if ok_c else "不同带"}')
    if not ok_c:
        bad.append(f'EVA 侧栏选中强度与暗色不同带: {c:.2f}:1 vs {dc:.2f}:1')
    print()


# ---------------------------------------------------------------- main

def main(argv):
    # --- 单色查询 ---
    if '--hex' in argv:
        h = argv[argv.index('--hex') + 1].lstrip('#')
        v = int(h, 16)
        print(f'#{v:06X}  L={luminance(v):.5f}')
        return 0

    if '--contrast' in argv:
        a, b = argv[argv.index('--contrast') + 1].split(',')
        ca, cb = int(a.lstrip('#'), 16), int(b.lstrip('#'), 16)
        print(f'#{ca:06X} vs #{cb:06X} → {contrast(ca, cb):.3f}:1')
        return 0

    light_colors = load_light()
    dark_colors, dark_alphas = load_dark()
    eva_colors = load_eva()

    # 板的选择：**给哪个 `--xxx` 就跑哪块；一个都不给 = 三块全跑**（run.sh 走的就是这条）。
    # ⚠️ 旧写法是 `want_dark = '--light' not in argv`（"给了就排除另一块"），
    #    两块时等价、三块时立刻出歧义（`--dark --eva` 会一块都不跑，然后打「全部不变量成立」）——
    #    所以改成"给的就是要跑的"。
    # ⚠️ 不认识的 `--xxx` **一律报错**，不许忽略：`--ev` 这种手误若被当成"没给板"就会跑全量、
    #    照样打绿 —— 一个拼错就变成"我验过了"。
    boards = {'light', 'dark', 'eva'}
    known = {'--' + b for b in boards}
    stray = [a for a in argv if a.startswith('--') and a not in known]
    if stray:
        sys.exit(f'不认识的参数: {stray}（只认 {sorted(known)} / --hex / --contrast）')
    picked = {a[2:] for a in argv if a in known} or boards

    print(f'主题真源: {os.path.relpath(THEME, os.getcwd())}\n')
    TINTS = load_tints()

    bad = []

    if 'light' in picked:
        bad += report_light(light_colors, argv)
        print('  聊天流内嵌面 —— 亮色："纸 + 灰块" ⇒ 必须**严格暗于**正文面:')
        report_inline_face('亮色', light_colors, 'below', bad)
        report_plate('亮色', light_colors, bad)
        report_rail('亮色', light_colors, bad)
        report_kind_text('亮色', light_colors, bad)
        report_tints('亮色', light_colors, TINTS, bad, 'light')

    if 'dark' in picked:
        b, _ = report_dark(dark_colors, dark_alphas, argv)
        bad += b
        print('  聊天流内嵌面 —— 暗色："面越高越亮" ⇒ 必须**严格亮于**正文面:')
        report_inline_face('暗色', dark_colors, 'above', bad)
        report_plate('暗色', dark_colors, bad)
        report_rail('暗色', dark_colors, bad)
        report_kind_text('暗色', dark_colors, bad)
        report_tints('暗色', dark_colors, TINTS, bad, 'dark')

    if 'eva' in picked:
        # EVA **只覆盖一部分语义色**（面亮了 ⇒ `toolError` / `railNeutral` 必须跟着换，见 enum Eva 头注）
        # ⇒ 这里把暗色那份并进来，得到"EVA 档实际渲染成什么样"，并把**沿用了暗色的**点名打印出来。
        # ⚠️ 不并的话 `report_plate / report_rail / report_kind_text` 会走 `if name not in colors: continue`
        # 全静默，看起来像"EVA 没有这些问题"；而只并、不说，又会让读的人以为这些数也是 EVA 调的。
        eva_view = dict(eva_colors)
        inherited = []
        for name in PLATE_TOKENS + [n for n, *_ in RAIL_BAND] + KIND_TEXT_TOKENS:
            if name not in eva_view and name in dark_colors:
                eva_view[name] = dark_colors[name]
                inherited.append(name)
        bad += report_eva(eva_view)
        if inherited:
            print(f'  沿用了暗色的语义色（语义不随主题漂，只换面）: {" / ".join(inherited)}\n')
        print('  聊天流内嵌面 —— EVA 同暗色："面越高越亮" ⇒ 必须**严格亮于**正文面:')
        report_inline_face('EVA', eva_view, 'above', bad)
        report_plate('EVA', eva_view, bad)
        report_rail('EVA', eva_view, bad)
        report_kind_text('EVA', eva_view, bad)
        report_tints('EVA', eva_view, TINTS, bad, 'dark')
        report_sidebar_selected(eva_view, dark_colors, dark_alphas, bad)

    if bad:
        print('不变量破了:')
        for b in bad:
            print(f'  - {b}')
        return 1
    print(f'全部不变量成立（跑了 {len(picked)} 块板）')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
