---
name: Haze
colors:
  seed: "#0B57D0"
  primary: "#0B57D0"
  on-primary: "#FFFFFF"
  primary-container: "#D3E3FD"
  on-primary-container: "#041E49"
  secondary-container: "#C2E7FF"
  on-secondary-container: "#001D35"
  surface-light: "#F8FAFD"
  surface-container-low-light: "#F2F6FC"
  surface-container-light: "#E9EEF6"
  surface-container-high-light: "#E1E8F2"
  on-surface-light: "#1F1F1F"
  on-surface-variant-light: "#444746"
  outline-variant-light: "#C4C7C5"
  surface-dark: "#131314"
  surface-container-low-dark: "#1B1B1C"
  surface-container-dark: "#1E1F20"
  surface-container-high-dark: "#282A2C"
  on-surface-dark: "#E3E3E3"
  on-surface-variant-dark: "#C4C7C5"
  outline-variant-dark: "#444746"
  error: "#B3261E"
typography:
  large-title:
    fontFamily: Inter
    fontSize: 32px
    fontWeight: "600"
    lineHeight: 40px
    letterSpacing: -0.01em
  title-1:
    fontFamily: Inter
    fontSize: 28px
    fontWeight: "600"
    lineHeight: 36px
    letterSpacing: -0.01em
  title-2:
    fontFamily: Inter
    fontSize: 24px
    fontWeight: "600"
    lineHeight: 32px
  title-3:
    fontFamily: Inter
    fontSize: 22px
    fontWeight: "500"
    lineHeight: 28px
  headline:
    fontFamily: Inter
    fontSize: 16px
    fontWeight: "600"
    lineHeight: 24px
  body:
    fontFamily: Inter
    fontSize: 16px
    fontWeight: "400"
    lineHeight: 24px
  callout:
    fontFamily: Inter
    fontSize: 15px
    fontWeight: "400"
    lineHeight: 22px
  subheadline:
    fontFamily: Inter
    fontSize: 14px
    fontWeight: "400"
    lineHeight: 20px
  footnote:
    fontFamily: Inter
    fontSize: 12px
    fontWeight: "400"
    lineHeight: 16px
  caption-2:
    fontFamily: Inter
    fontSize: 11px
    fontWeight: "500"
    lineHeight: 16px
  numeric:
    fontFamily: Inter
    fontSize: 12px
    fontWeight: "500"
    lineHeight: 16px
rounded:
  xs: 4px
  sm: 8px
  md: 12px
  cover: 14px
  lg: 16px
  card: 20px
  xl: 28px
  pill: 999px
spacing:
  xxs: 2px
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
  xxl: 32px
  xxxl: 48px
  page-margin-compact: 16px
  page-margin-medium: 24px
  page-margin-expanded: 32px
  list-row-height: 72px
  cover-size: 48px
  min-touch-target: 48px
motion:
  fast: 150ms
  base: 250ms
  slow: 400ms
  curve-standard: "cubic-bezier(0.2, 0, 0, 1)"
  curve-emphasized: "cubic-bezier(0.2, 0, 0, 1) decelerate"
components:
  card:
    backgroundColor: "{colors.surface-container-low-light}"
    rounded: "{rounded.card}"
    padding: "{spacing.lg}"
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.on-primary}"
    rounded: "{rounded.pill}"
    height: 48px
    padding: 0 24px
  chip:
    rounded: "{rounded.md}"
    height: 40px
  list-row:
    height: "{spacing.list-row-height}"
    rounded: "{rounded.md}"
    padding: 8px 16px
  sheet:
    rounded: "{rounded.xl}"
    padding: "{spacing.lg}"
  mini-player:
    rounded: "{rounded.card}"
    padding: "{spacing.md}"
  navigation-bar:
    height: 80px
    indicator: "{colors.secondary-container}"
---

## Overview

Haze 是全格式音视频播放器，视觉方向是 Google Material You 简约风：
内容（封面、画面、歌词）是主角，界面退后。层次靠 surface 色阶，
不用重阴影、不用装饰性渐变、不用毛玻璃模糊。控件做减法：
同一时刻只露出当前需要的设置（如音效单选、只显示当前音效的附加面板）。

本文件按 Google DESIGN.md 规范格式固化令牌；代码侧对应
`haze/lib/design/`（haze_colors / haze_theme / layout / components /
sheets / list_rows）。改视觉先改这里与令牌，再改页面。

## Colors

- 动态取色优先：Android 12+ 从系统壁纸生成 ColorScheme（Material You），
  取不到时回退谷歌蓝种子色 `#0B57D0`。上表 hex 是种子色下的参考值，
  运行时以 ColorScheme 派生为准，不在页面里写死颜色。
- 语义色只用一组名字，深浅共用：background=surface、
  surface=surfaceContainerLow、surfaceElevated=surfaceContainer、
  surfaceTertiary=surfaceContainerHighest、separator=outlineVariant、
  label=onSurface、labelSecondary=onSurfaceVariant、accent=primary。
- 主色只给可操作元素与当前状态（选中、进度、开关），
  分组标题与正文不用主色染色。
- 播放页浮在黑色画面上的控件与弹层前景固定白色系，
  不随浅色主题变黑（真机验证过的坑）。

## Typography

- 内置字体：Inter（拉丁/数字）+ NotoSansSC 子集（中文），
  不依赖系统字体（HyperOS 换楷体时 fallback 不触发）。
- 字阶对齐 Material 3 type scale；标题用 600 字重建立层级，
  正文 16、次要 14、脚注 12，不发明中间字号。
- 时长/进度等数字用 tabular figures 防跳字，不引入等宽字体。
- 中文正文不加宽字距；大标题轻微负字距收紧。

## Layout

- 8dp 间距栅格（4 仅作图标与文字微调）；页面边距 compact 16 /
  medium 24 / expanded 32；内容列最大宽 840 居中。
- 触控目标 ≥48；媒体列表行统一 72 高、封面位 48。
- 一级页面大标题随内容滚动，不 pinned；分组标题在内容上方 24、
  下方 8。

### 信息架构（2026-12-24 全面重构，旧布局作废）

底部四栏一级导航（宽屏转左侧 NavigationRail），迷你播放器恒在
导航之上；搜索不再占 Tab，改为各一级页顶部的搜索胶囊推入：

```
首页        资料库              发现          我的
├ 搜索胶囊  ├ 搜索胶囊          ├ 搜索胶囊    ├ 概览卡（库统计）
├ 继续播放  ├ 分段：音乐/视频/  ├ 文件夹      ├ 外观
│  (主卡+横滑)│      文件夹/列表  │  (权限/扫描) ├ 播放
├ 快捷入口  │  └ 各自原有内容   └ 文件列表    ├ 手势
│  音乐/视频/│      与排序/菜单      (加入列表)  ├ Rust 核心
│  文件夹/列表│                                 └ 关于
├ 我的收藏  │
└ 播放列表  └ 播放页（全屏推入，见下）
```

- 首页只做「接着放 + 快速到达」：继续播放第一条升为主卡
  （封面/进度/继续按钮），其余横滑；快捷入口四宫格直达资料库
  对应分段；收藏与播放列表在下方纵向排布。不再有抽屉，
  设置收进「我的」。
- 资料库是一个页面四分段（音乐/视频/文件夹/播放列表），
  分段切换保留各自滚动与排序状态；专辑详情、列表详情、
  来源管理仍为推入页。导入入口在文件夹分段与首页快捷区。
- 发现只管设备媒体扫描：权限卡、文件夹网格、文件列表；
  搜索从顶部胶囊进入，结果点播/长按菜单与库内一致。
- 「我的」= 概览 + 全部设置分组（外观/播放/手势/Rust/关于），
  设置项不拆子页，一屏纵向滚动，分组卡片承载。
- 播放页全屏：顶栏（返回/标题/画中画）→ 舞台（动效封面或
  歌词或视频画面，定版参数不动）→ 底部控制坞（圆角面板：
  标题元信息+当前音效设置、进度、传输键、动作坞
  倍速/音效/歌词/队列/更多）。控制坞总高与旧控制区相当，
  舞台/歌词底部预留随之校准，永不与标题重叠。
- 同一功能只留一个入口：字幕/音轨/章节/定时/循环/收藏/
  投屏/元数据等收在播放页「更多」或对应弹层，不在顶栏重复。

## Elevation & Depth

- 零阴影为默认：卡片、弹层、导航栏都靠色阶分层（elevation 0）。
- 唯一例外是迷你播放器与浮在画面上的控件：极轻阴影 + 1px
  outlineVariant 低透明描边，把它从背景里托出来。
- 不做毛玻璃模糊（旧 GlassSurface 已改为色阶表面，API 保留兼容）。

## Shapes

- 圆角阶梯：4 / 8 / 12 / 16 / 20（卡片）/ 28（弹层、对话框）/ pill（按钮）。
- 封面位圆角 14；选中态色块（弹层行、抽屉行、列表行水波纹）
  用 12–16 圆角内嵌，不贴边出血。
- 播放页封面与动效：内圆放大（封面直径约屏宽 82–85%）、
  无外围裁剪圆、动效可溢出屏幕、形变收敛不拉成怪块、
  封面无白边（1.03 倍裁边、无描边环）。这是 kong 2026-12-16 定版，
  美化不得推翻。

## Motion & Micro-interaction

- 时长三档：150 / 250 / 400ms；曲线用 Material 标准缓动
  （easeOutCubic 系），不用 ease-in，不做闲置呼吸动画。
- 卡片按压轻微缩小（0.96）+ 变暗回弹；按钮走 Material 水波纹。
- 页面转场 FadeForwards；尊重系统减少动态效果设置
  （GlassScope.reduceMotion）。

## Components

- 按钮：Filled 胶囊高 48 为主操作；Outlined 胶囊为次操作；
  每组最多一个主按钮，模式选择用分段按钮/Chip，不堆按钮墙。
- Chip：圆角 12，选中 secondaryContainer 填充、无描边，
  未选中 surfaceContainerLow + outlineVariant 描边。
- 列表行：标题 16 中字重、副标题 14 次级色；水波纹内嵌圆角。
- 弹层：顶部 28 圆角、拖拽柄、标题左对齐 22；选中行
  secondaryContainer 色块 + 勾选，勾选位常驻不挤文字。
- 迷你播放器：20 圆角卡片、封面 48、播放键 tonal 圆形、
  底部进度线内嵌圆角。
- 空状态：secondaryContainer 圆形图标位 + 标题 + 一句说明，
  有下一步动作时给一个主按钮。
- 图标：自绘 SVG 24 栅格 1.7 描边，kong 提供的 12 个 SVG 原样保留；
  选中态填充、未选中描边（Material Symbols 语义）。

## Do's and Don'ts

- Do：新页面只用令牌（HazeColors / HazeType / HazeSpacing /
  HazeRadius / HazeLayout），颜色从 ColorScheme 派生。
- Do：控件先做减法，给最少够用版本；附加设置只显示当前项。
- Don't：页面里写死 hex 颜色、发明中间字号/间距、嵌套卡片套卡片。
- Don't：装饰性渐变底、矩形框套封面、多余装饰圆；
  封面边缘不留白边。
- Don't：为美化改动播放、音效、频谱逻辑或动效定版参数。
