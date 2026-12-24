# Haze Rust 核心重写架构

状态：2026-12-15 立项，分支 `rewrite/rust-core`，基线 `fix/high-severity-bugs`
（`b2f73d7`，含 5 个高危 bug 修复；选它作基线而不是 `main`，避免重写分支
一开始就缺修复成果、后续合并冲突。真机验证与 push 仍在原分支流程内，
本分支不改变现有播放路径的默认行为。）

## 目标与选型

- 后端（业务核心）以**全平台**为标准用 Rust 重写：Android / iOS /
  Windows / macOS / Linux 共用同一套核心逻辑。
- 前端继续 **Flutter**：跨平台界面可复用、libmpv（media_kit）集成成熟、
  现有界面与状态管理（Riverpod/go_router）保留。
- 桥接：**flutter_rust_bridge (FRB) 2.13.0**。核实依据：pub.dev 上多个
  使用 FRB 2.13.0 的包已在 Flutter 3.50.x / Dart 3.14.x 下通过分析；
  本项目 Flutter 3.50.1 / Dart 3.14.0。FRB 升级时 Rust crate 与 Dart
  包必须同版本锁定。
- 解码继续 **libmpv**，不进 Rust 核心。
- 平台系统能力保留平台通道：Android 继续 Kotlin（SAF/MediaStore/权限/
  媒体通知），iOS/桌面后补对应实现。Rust 核心不依赖任何平台 API。

## 模块划分（`rust/` workspace）

| crate | 职责 | 状态 |
|---|---|---|
| `haze-core` | 业务模型与纯规则：媒体条目、来源、库、进度、播放列表、收藏、历史的领域类型与不变量 | **已实现**（模型+media_types+playback/library_rules） |
| `haze-db` | SQLite 持久化（rusqlite 0.44 bundled），schema 与迁移，与现有 drift schema 一一对应 | **已实现**（同文件兼容，Dart 默认仍 drift） |
| `haze-scanner` | 文件夹扫描、增量比对、missing 判定、元数据提取接口 | **已实现**（FsLister+lofty，SAF 平台实现后补） |
| `haze-gateway` | 本地 HTTP Range 网关（只绑 127.0.0.1），给 mpv 提供带长度/Range 的 URL | **本阶段实现** |
| `haze-bridge` | FRB 接口层：只做类型转换与生命周期管理，不放业务规则 | 网关/扫描/db 探针/队列规则接口 |

依赖方向：`haze-bridge → {haze-gateway, haze-scanner, haze-db} → haze-core`。
`haze-core` 不依赖任何其他 crate 与平台 API。

## 平台抽象边界

平台差异经 trait 注入，核心只依赖抽象：

- **字节来源** `ByteSource`（haze-gateway）：`size / mime / read_range`。
  主机与桌面实现用 `std::fs`（`FsSource`）；Android SAF / content://
  实现后补——由 Kotlin 通道读字节、经桥接回调喂给 Rust，或在 Rust 侧
  经 JNI 调 ContentResolver，二选一在网关切换阶段定。
- **目录列举** `DirectoryLister`（haze-scanner）：桌面用 `std::fs`，
  Android SAF 用 Kotlin 通道，iOS 用 security-scoped bookmark 后补。
- **媒体库来源**（MediaStore / MusicKit / 桌面文件系统）：统一成
  `DiscoveredItem` 流进 scanner 的比对逻辑，权限判定留在平台层，
  只把「已授权类型」传给核心（对应高危 bug 3 的修复语义）。
- **凭据**：核心只持有 `secretRef` 引用，真实凭据留在平台安全存储
  （与现有 drift schema 的设计一致），不进 Rust 持久化、不进日志。

## 数据模型与现有 drift schema 对应

现有表（`haze/lib/data/db/database.dart`）与 Rust 模型一一对应，
迁移期保持同名同义，数据库文件可被两套实现先后打开：

| drift 表 | Rust 模型（haze-core） | 备注 |
|---|---|---|
| `sources` | `Source` | kind 枚举、endpoint/username/secretRef/optionsJson |
| `libraries` | `Library` | 唯一键 `(sourceId, rootPath)` |
| `media_items` | `MediaItem` | 唯一键 `(libraryId, path)`；docId 为平台句柄；missingAt 语义保留 |
| `progress_entries` | `ProgressEntry` | 主键 mediaId |
| `playlists` / `playlist_items` | `Playlist` / `PlaylistItem` | 条目独立 id，允许同曲重复 |
| `favorites` | `Favorite` | 主键 mediaId |
| `history_entries` | `HistoryEntry` | 自增 id |

时间字段：drift `DateTimeColumn` 存 Unix 秒（整数）；Rust 侧统一
`i64` Unix 毫秒或秒需在 haze-db 阶段与存量库对齐后固定，禁止混用。
ID 规则沿用修复后语义：「发现」条目 `dev-audio-<id>` / `dev-video-<id>`。

## 渐进迁移顺序与验收标准

每步独立可发版、可回退（开关切回 Dart 实现），不做大爆炸替换。

1. **网关**（本阶段）：Rust `haze-gateway` 与 Dart `LocalGateway` 并行，
   开关控制。验收：主机 `cargo test` 全过（含 Range 边界、416、注销、
   并发启动）；真机开关开启后本地文件播放/seek/续播与旧网关一致。
2. **扫描**：Rust scanner 接管 SAF/文件系统扫描与 missing 判定。
   验收：与 Dart 版对同一目录扫描结果逐条一致（含取消/局部失败不误标、
   单权限不误标的回归用例移植为 Rust 测试）；大库扫描耗时不劣于旧版。
3. **数据库**：haze-db 接管读写，drift 退为只读兜底一版后移除。
   验收：存量库无损打开、迁移前后各表行数与关键字段校验一致；
   进度/收藏/播放列表真机回归通过。
4. **业务规则**：播放队列、续播、最近播放、搜索排序等纯规则迁入
   haze-core，Dart 只剩界面与状态。验收：规则单测全覆盖关键分支，
   界面行为与迁移前一致。

## 网关已知问题修复（相对 Dart 版）

- 非法 Range（`end < start`、后缀 0、起点越界、格式错误）回 **416**
  并带 `Content-Range: bytes */<size>`，不再按 200 全量发送或挂起。
- 源注册/注销成对：`unregister(id)` / `unregister_all()` 真正生效，
  播放结束即可注销，旧 URL 立即 404。
- token 不进日志：网关不记录请求路径/token；比较用常数时间。
- 并发 `ensure_started` 原子化：锁内完成 bind，重复/并发调用返回
  同一端口，不再竞态覆盖。
- 只绑 `127.0.0.1`、系统分配端口；GET/HEAD 以外方法回 405。

## 风险

- **FRB 与 Flutter 版本耦合**：Flutter 3.50 属新版本线，FRB 2.13.0
  当前可用（见上核实），但每次升 Flutter 前必须先确认 FRB 适配；
  备选方案是手写 FFI（dart:ffi + C ABI）或 UniFFI，接口层已隔离在
  haze-bridge，切换成本可控。
- **构建链**：Rust 工具链 + NDK 交叉编译 + FRB 代码生成叠加现有
  Gradle 本地 Maven 绕行方案，构建步骤变多；用脚本固化命令，
  生成代码进版本库，避免每台机器现装 codegen 才能构建。
- **APK 体积**：Rust 核心 `.so`（arm64，release + strip）预计
  1–3 MB 量级，相对 libmpv 可忽略；debug 包多 ABI 时按 ABI 分包。
- **桥接异步与回调**：SAF 字节读取若走 Dart/Kotlin 回调，吞吐与
  线程模型需实测；网关切换阶段以真机大码率视频 seek 为验收门槛。

## 进度（2026-12-15 追加：其余模块）

- **扫描** `18c0593`：`DirectoryLister`/`TagReader` trait，主机
  `FsLister` + lofty 0.26 标签，按层并行遍历（std 线程，无 rayon）。
  missing 判定/发现同步计划为纯函数，高危 bug 1/2/3/4 语义有回归
  测试。FRB `scan_directory` + Dart `RustScanner` 默认关。
  未完：Android SAF 目录列举平台实现、真机验收后切默认。
- **数据库** `121012e`：rusqlite 0.44 bundled，与 drift 同表名/
  列名/整数时间/`user_version=1`，存量库文件兼容（主机模拟验证）。
  核心表 CRUD、mark_missing 授权判定、旧 id 迁移保引用；
  冲突更新保留 `added_at`（根治中危 12）。FRB `db_probe` 只读
  探针 + Dart `RustDb` 默认关。未完：repo 层逐个切换、真机存量验收。
- **业务规则** `fd782b0`：队列 next/previous/shuffle、上一首
  >3 秒回开头、续播决策、完成判定、OpenGeneration 代次与续播
  校正决策、收藏/重排校验/搜索评分。FRB 暴露队列/续播/完成，
  Dart `RustCoreRules` 默认关。未完：播放控制器调用点切换。
- 依赖体积：lofty（纯 Rust 标签解析）+ rusqlite bundled（SQLite C
  源码）使 arm64 `libhaze_bridge.so` 从 658K 增至约 3.4MB，
  相对 libmpv 仍可忽略；换来全平台同一套扫描/DB 实现。
- 真机未验证（无 KVM）：新模块全部默认关、并行存在，
  现有播放/扫描/数据库默认路径不变。

## 进度（2026-12-15 追加：阶段3 Rust 接入 A+B）

### A 纯决策切换（默认开，Dart 回退）

运行路径纯决策已切 Rust haze-core（FRB 同步桥接 `#[frb(sync)]`，
门面 `haze/lib/core/rust_core.dart`）：队列 next/previous/shuffle、
上一首 >3 秒回开头、循环模式循环、续播决策（完整校验版）、
进度落盘计划、完成判定、生命周期落盘判定、快照合并判定、
seek 钳制、进度比例、搜索批量评分、播放列表重排校验、收藏切换。
播放控制器编排（打开流程、定时器、flush 串行链、mpv 交互）仍在 Dart。

回退：设置「Rust 纯决策」默认开；开关关闭、Rust 初始化失败、
或任一桥接调用抛错（本会话停用）时自动走 Dart 同语义实现，
行为不变。两边单测锁定同一组向量（haze-core tests /
`haze/test/rust_core_fallback_test.dart`）。
搜索命中集与旧版一致，新增按分排序（标题前缀 > 包含 > 艺人 >
专辑 > 扩展名 > 库名）；重排校验新增拒绝非法顺序（此前盲写）。

### B 平台回调解锁网关/扫描（默认关，开关可切换）

平台供数方式：Rust 经 FRB StreamSink 发请求 → Dart 转发已有
Kotlin MethodChannel（`readRange`/`readRangeUri`/`listChildren`/
`readHead`）→ 同步桥接函数交回，Rust 线程阻塞等待（超时注销）。
不走 JNI 直连 ContentResolver：Rust 侧无 JavaVM 句柄，需新增
ndk-context 初始化与 jni 依赖且无法在此验证；Dart 转发复用
真机已跑通的同一通道，每 256KB 一次往返与 Dart 网关同模型。

- **网关**：`gateway_register_saf` / `gateway_register_content_uri`
  登记 CallbackSource，Range HTTP 全在 Rust；切歌注销旧源、
  停止播放注销当前源。DLNA 投屏局域网监听仍走 Dart 网关共存，
  真频谱 af 链在 mpv 侧不受影响。设置「Rust 本地网关（实验）」
  默认关；开启后登记失败自动回退 Dart 网关。
- **扫描**：`scan_saf_library` 事件流（列举/读头请求、进度、
  完成报告），DirectoryLister 由 SAF 列举回调供数，标签 lofty
  解析文件头字节（截断头关属性解析兜底，时长可能为 0 待补读）。
  整表返回后分批入库，仅 complete 才判定 missing；取消经
  `scan_cancel`。设置「Rust 文件夹扫描（实验）」默认关；
  开启后失败（写库前）自动回退 Dart FolderScanner 全量重扫。

默认不切网关/扫描的理由：真机未验（无 KVM）。验收标准——
网关：开关开启后 SAF 与「发现」条目播放/拖动 seek/续播与
Dart 网关一致，大码率视频 seek 不卡顿、切歌无串源；
扫描：同一目录 Rust/Dart 扫描结果逐条一致（条目、标题/专辑/
艺人、missing 标记），取消/局部失败不误标，大库耗时不劣于旧版。
两项真机验收通过后再切默认并删 Dart 旧实现。

## 进度（2026-12-15 追加：阶段4 数据库 repo 切换 + 中低危 bug）

### C 数据库 repo 切换（实验开关默认关，失败回退 Dart）

设置「Rust 数据库（实验）」默认关。开启后全部 repo 写操作走
Rust haze-db，同一 `haze.sqlite` 文件、单一写入方：

- 桥接层 `db_*` 函数对应每个 repo 操作（progress/history/
  favorites/playlists/media upsert+missing+元数据+重命名+删除/
  discover 整轮同步/文件夹登记去重/库统计/标签回填），全局写锁
  串行化，haze-db 内单事务或单语句原子；schema 版本不符拒绝
  写入。drift 在开关开时只读（watch 流 + 查询），Rust 写后
  Dart 侧 `notifyUpdates` 通知对应表刷新流。
- 任一 Rust 操作失败（初始化/schema/桥接抛错）该操作回退
  drift 路径重做；原子性保证不与半写数据叠加。开关关时行为
  与切换前一致。
- 存量兼容：与 drift 同表名/列名/整数时间（Unix 秒）/
  `user_version=1`，打开存量文件不改结构、不重跑 DDL；
  busy_timeout 5 秒双边设置。验证：cargo 存量样本测试
  （drift 2.36 实际 DDL 原文建库 → Rust repo 写 → 原始连接
  核对）+ 主机真实 .so 集成测试（drift 建库 → 开关开 repo 写
  → drift 读回，`haze/test/rust_db_integration_test.dart`，
  需 `HAZE_RUST_BRIDGE_SO` 指定主机 .so，未设跳过）。
- 真机未验：存量库开启开关后各 repo 操作与列表刷新、进度
  落盘与划掉快照合并、扫描/发现同步结果与 Dart 版一致。
  验收通过前不切默认、不删 drift。

### 中低危 bug（ANALYSIS 6–21）

6 切歌前 flush（此前已修）；7 并发打开代次（playEntry/next/
previous 最新胜出）；8 Dart 网关源注销（切歌/停止/投屏替换）、
token 日志脱敏、ensureStarted 并发竞态；9 Range 非法回 416
（end<start/后缀 0/越界）、非 GET/HEAD 405、异常关响应；
10 Kotlin 播放读独立线程池（4 线程），扫描/写保持单线程队列；
11 fd 所有权留在 ParcelFileDescriptor（不 detach），release
真正关闭，销毁时清理；12 upsert 保留 addedAt（Dart/Rust/
discover 三路）；13 重复导入同树复用已有库；14 最近播放/
播放列表/收藏/继续观看过滤 missing+不可见库；15 LIKE 转义；
16 稳定 id 保留大小写 + 存量小写 id upsert 迁移保引用；
17 MediaStore mtime 秒→毫秒统一；18 完成判定尾窗
min(60s, 时长/10)，短音频不恒完成（Rust/Dart 同语义）；
19 队列不含条目时插队首；20 历史上限 1000 条裁剪；
21 扫描队列下标推进、标签 4 路并行、discover 批量写库+
旧 id 一查映射+stat 并行。22（release 签名/LICENSE/README）
属收尾阶段与用户决策，未在本阶段处理。
