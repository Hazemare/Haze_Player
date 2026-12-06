# Haze 项目交接文档

> 给接手的 AI 开发者：这份文档记录**已验证的事实**和**踩过的坑**，读完再动手可以省掉几小时的重复试错。
> 文档日期 2026-12-06（含重大修正）。工程在 `D:\AI\APP\haze`，11 次提交。

---

## ⚠️ 2026-12-06 重大修正（先读这段）

**`/proc/self/fd/N` 方案已被真机证伪。** 详见 §5.1 的修订说明。
分区存储下那个路径会 `errno = 13 (Permission denied)` —— 它是符号链接，
内核解析时按**真实路径**重新打开，正好撞上 scoped storage 的拒绝。
播放与标签读取因此同时失效（这正是此前标注的"最大未验证赌注"）。
现已改用 mpv 原生的 `fd://N` 协议，但**尚未在真机确认 mpv 认这个协议**。

同时补两条真机事实：

- **`adb shell input tap` 在这台 HyperOS 上无效**（合成触摸被系统丢弃），
  agent 无法驱动 UI，必须由人点击。日志里出现的 `MIUIInput MotionEvent`
  是真人手指，别误判成注入成功。
- 该机 **USB 连接极不稳定**，一轮工作中断线 5 次。建议更换数据线与 USB 口。

---

## 0. 一句话现状

Android 全格式音视频播放器，**代码骨架完整、编译零问题、真机装得上跑得起来、SAF 扫描链路已验证**；
但**播放出画、手势、续播这三件核心功能从未在真机上验证过**，字体仍被系统楷体污染。
下一步最高优先级是"真机跑通播放"，不是加功能。

---

## 1. 项目标识

| 项 | 值 |
|---|---|
| 应用名 | Haze |
| 包名 / applicationId | `com.hazemare.pureplayer` |
| 工程目录 | `D:\AI\APP\haze` |
| Dart 包名 | `haze`（所以 import 是 `package:haze/...`） |
| 平台 | **仅 Android**，`minSdk 24` / `targetSdk 36` / `compileSdk 37.0` |
| 界面语言 | 简体中文，无 i18n 框架 |
| 交付形态 | 侧载 APK 自用，工程结构按可上架预留 |
| git | `D:\AI\APP` 是仓库根（不是 haze 目录），`.probe/` 与 `hello_flutter/` 已 ignore |

---

## 2. 环境（全部实测）

| 项 | 值 |
|---|---|
| Flutter / Dart | 3.50.1 stable / Dart 3.14.0，`D:\Dev\flutter` |
| `flutter doctor -v` | **No issues found** |
| AGP / Kotlin / Gradle | 9.3.1 / 2.4.20 / 9.5.0 |
| JDK | 17.0.12，`C:\Program Files\Java\jdk-17` |
| Android SDK | `D:\Dev\android-sdk`：platform-tools 37.0.3、platforms `android-35`/`android-36`/`android-37.0`、build-tools 36.0.0、NDK 28.2.13676358、CMake 3.22.1 |
| 依赖源 | `PUB_HOSTED_URL=pub.flutter-io.cn`，`FLUTTER_STORAGE_BASE_URL=storage.flutter-io.cn` |
| 缓存位置 | `PUB_CACHE=D:\Dev\pub-cache`，`GRADLE_USER_HOME=D:\Dev\gradle-home`（C 盘只剩十几 G） |
| 真机 | **Redmi Turbo 3（peridot / 24069RA21C）· Android 16 · API 36 · arm64-v8a** |

### 2.1 在这台机器上跑命令的前提

- **需要完全权限（danger-full-access）**：`flutter` / `gradle` 要写 `D:\Dev`，工作区沙箱会拒绝。`flutter analyze`、`flutter build` 都受影响。
- **绝不能用 PowerShell 改 `.dart` 文件**：`Get-Content -Raw` + `Set-Content` 会按 GBK 读 UTF-8，中文全变乱码，报几十个 `unterminated string literal`。改文件只用 `edit` / `write` 工具。（本人踩过，两个文件被迫重写。）
- 网络：`git` 可用（全局 gitconfig 已把 `http.sslBackend` 设为 openssl）；PowerShell/curl 走 schannel 会 `SEC_E_NO_CREDENTIALS`；**Node 的 fetch 可用**，下载大文件走它。
- 常用校验：
  ```powershell
  cd D:\AI\APP\haze
  flutter analyze                                  # 必须 No issues found
  flutter build apk --release --split-per-abi
  adb install -r build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
  adb shell am force-stop com.hazemare.pureplayer
  adb shell am start -n com.hazemare.pureplayer/.MainActivity
  adb shell screencap -p /sdcard/x.png; adb pull /sdcard/x.png .verify\x.png
  ```

---

## 3. 技术栈与版本（全部已锁定在 pubspec 里）

| 领域 | 包 | 版本 |
|---|---|---|
| 播放内核 | `media_kit` / `media_kit_video` / `media_kit_libs_android_video` | 1.2.6 / 2.0.1 / 1.3.8 |
| UI 基座 | `material_ui` / `cupertino_ui` | 1.12.x / 1.1.x |
| 状态 | `flutter_riverpod` | 3.5.0 |
| 路由 | `go_router` | 18.1.5（用 `StatefulShellRoute.indexedStack`） |
| 数据库 | `drift` / `sqlite3_flutter_libs` | 2.35.4 / 0.6.0+eol |
| 手势硬件 | `screen_brightness` / `volume_controller` | 2.1.12 / 3.7.1 |
| 其他 | `shared_preferences` `path_provider` `uuid` `mime` `path` `collection` `crypto` `intl` `image` `material_color_utilities` `flutter_slidable` `wakelock_plus` `flutter_displaymode` `audio_service` `audio_session` `file_picker` `permission_handler` `connectivity_plus` `shelf` `upnp2` `webdav_client` `dio` `html` `xml` | 见 `pubspec.lock` |

### 3.1 五个必须知道的版本坑

1. **`compileSdk` 必须是 `37` 且 `compileSdkMinor = 0`** —— `permission_handler` 13.x 的 AAR 元数据强制要求 ≥37，而本机平台目录叫 `android-37.0`，只写 `compileSdk = 37` 找不到。
2. **`package:flutter/material.dart` 在 3.47 起已废弃**，官方拆成 `material_ui` + `cupertino_ui`。三者混用时本地化 delegate 的来源不同：
   - `GlobalMaterialLocalizations` → 用 `material_ui` 的
   - `GlobalWidgetsLocalizations` → 仍来自 `flutter_localizations`
   - `GlobalCupertinoLocalizations` → 用 `cupertino_ui` 的
   - `CupertinoPageTransitionsBuilder` 现在在 `cupertino_ui` 里
3. **不要自己写 `splits { abi { ... } }`**，会和 Flutter 的 `--split-per-abi` 打架，产出 `app-release.apk` 全能包导致构建报"找不到 apk"。
4. **`sqlite3_flutter_libs` 标了 `+eol`**，实测编译运行正常；真出问题可退化到 `sqflite 2.4.6`（已在依赖里）。
5. **不可用**：`flutter_staggered_grid_view`、`video_thumbnail`（都要求 Dart <3.0）、`palette_generator`（DISCONTINUED）、`flutter_cast_framework`（alpha，Dart <3.0）。

---

## 4. 架构

```
lib/
├── main.dart                  MediaKit 初始化、edge-to-edge、SharedPreferences override
├── app/                       app.dart（MaterialApp.router + GlassScope）、router.dart
├── core/                      format.dart（时长/字节/相对时间）、media_types.dart（扩展名白名单）
├── design/                    haze_colors.dart（HazeColors 语义色板）
│                              haze_theme.dart（HazeType 字号阶梯 + HazeFonts + ThemeData）
│                              glass.dart（GlassScope / GlassSurface / GlassBar）
│                              components.dart（PressableScale / HazeLargeTitle / 空状态 / 按钮）
├── data/
│   ├── db/                    database.dart（drift 表 + 迁移 + openHazeDatabase）、db_provider.dart
│   ├── models/media_entry.dart  MediaEntry（媒体+进度的联合视图）、AlbumSummary、LibraryView
│   ├── prefs/settings.dart    AppSettings + SettingsController（Notifier）
│   └── repo/                  media_repo.dart、progress_repo.dart、playlist_repo.dart
├── domain/enums.dart          SourceKind / MediaKind / DownloadState
├── platform/storage_channel.dart   SAF 通道的 Dart 侧
├── source/local/folder_scanner.dart 递归扫描器
├── player/                    player_engine.dart（mpv 薄封装）、playback_controller.dart（业务）
└── features/
    ├── shell/                 home_shell.dart（2 Tab）、mini_player.dart
    ├── home/home_page.dart    v2 首页三卡片 + 抽屉
    ├── search/search_page.dart v2 搜索页
    ├── browse/                browse_page.dart、import_controller.dart（导入状态机 + 各 library provider）
    ├── library_video/         video_library_page.dart（v2 后不占 Tab，仅被浏览复用）
    ├── library_music/         music_library_page.dart（专辑/歌曲/专辑详情）
    ├── playlists/             playlists_page.dart（列表 CRUD + 拖拽 + 列表详情）
    ├── player/player_page.dart 全屏播放页 + 手势 + 玻璃控制层 + 弹层
    └── settings/settings_page.dart
```

### 4.1 三个核心抽象

**`MediaSource`（尚未抽成接口）** —— 原计划统一本地/WebDAV/DLNA/SMB，但 P1 只落了本地 SAF。
接手时若要加网络源，应先把 `PlaybackController._resolveTarget` 里的 `switch` 提炼成 `MediaSource` 接口。

**`LocalGateway`（未实现）** —— 原设计里是枢纽：mpv 只吃 URL、DLNA 投屏本质是把 URL 递给电视、电视读不到手机私有目录，
所以必须自己起 HTTP 服务把一切内容转成带 Range 的 URL。**P2/P3 才需要，但架构上留着位置。**

**`PlayerEngine`** —— 对 media_kit 的薄封装，只做三件事：持有 `VideoController`、管理 fd 生命周期、把 mpv 原始轨道信息翻成 `TrackChoice`。
业务（队列、续播、进度落库、倍速、睡眠定时）全在 `PlaybackController`，换内核不必重写业务。

---

## 5. 关键技术决策（都有真机或编译证据）

### 5.1 本地文件读取：SAF + detachFd + `/proc/self/fd/N`

**不能用 `file_picker` 返回的路径**：Android 11+ 分区存储下 `/storage/emulated/0/...` 用 `dart:io File` 读不到。

实际实现（`android/.../MainActivity.kt`，MethodChannel `com.hazemare.pureplayer/storage`）：

| 方法 | 作用 |
|---|---|
| `pickDirectory` | `ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission`，返回 uri / name / documentId |
| `listChildren` | `DocumentsContract.buildChildDocumentsUriUsingTree` + 一次 query 投影，不是 `DocumentFile`（后者每个子项一次 IPC，大目录会慢到不可用） |
| `openDocument` | `openFileDescriptor(uri, "r")` → `detachFd()` 返回裸 fd |
| `releaseFd` | 播放结束释放，否则句柄泄漏 |

Dart 侧拿到 fd 后构造 `/proc/self/fd/<fd>` 交给 mpv —— **同进程**，零拷贝，seek 由内核处理。

**已验证**：真机上递归扫描成功，120 首音频入库。
**未验证**：mpv 能否真的从这个路径读出画面（这是本方案的核心赌注）。

### 5.2 进度保存

`ProgressRepository` + `PlaybackController.flushProgress()`：
- 播放中每 5 秒节流写一次
- 暂停 / seek 完成 / 切后台（`AppLifecycleState.paused|inactive|detached`）/ 退栈时强制写
- 完成判定：剩余 ≤60s 或比例 ≥ `settings.resumeThreshold`（默认 0.95）

### 5.3 字体：**必须内置**（这是硬结论）

真机上把系统字体换成**楷体**后，App 里所有中文都变楷体。我试过：
- `fontFamilyFallback: ['MiSans', 'Noto Sans CJK SC', ...]` → **无效**
- `fontFamily: 'sans-serif'` → **仍然无效**

原因：**`fontFamilyFallback` 只在主字体缺字时才触发**。系统字体本身含全部中文字形，走不到 fallback；
而 HyperOS 换字体时替换的是整张字体表，连 `sans-serif` 族都指向楷体。

**唯一解法是内置字体文件。** 现状：
- `haze/assets/fonts/Inter.ttf` 已下载（0.84 MB，可变字重）
- 中文未下载（GitHub raw 超时）。本机有 **fontTools 4.59.0**，应用 `pyftsubset` 按 GB2312 裁 `NotoSansSC[wght].ttf`，预计 3 MB
- 落地步骤：放进 `assets/fonts` → `pubspec.yaml` 的 `flutter: fonts:` 声明 → `HazeFonts` 改成 `HazeFonts.primary = 'Inter'` + 中文家族名

### 5.4 灵动岛 / 焦点通知

小米的实现读的是**标准 `MediaStyle` 媒体通知**，不需要厂商私有 SDK。
所以真正要做的是规范的媒体通知（`MediaSession` + `MediaStyle` + 封面/标题/进度），岛端呈现由系统接管。
`audio_service` 已在依赖里但**代码尚未接入**。

---

## 6. 需求（v1 + v2）

完整设计在 `docs/specs/2026-12-05-haze-player-design.md`，变更在 `docs/specs/2026-12-05-haze-v2-requirements.md`。要点：

**核心能力**：全格式播放（libmpv）、手动选文件夹导入、倍速 0.25–4×（变速不变调）、退出自动保存进度、
多播放列表、苹果风 UI、毛玻璃可开关、全面屏适配、后台播放 + 通知栏/锁屏、手势、字幕与音轨切换、睡眠定时。

**v2 导航**（已实现）：
- Logo 启动页（**未实现**）
- Tab 只有 **首页 / 搜索**
- 首页卡片：继续播放 · 我的收藏 · 播放列表 · 浏览
- 左上角汉堡点击变左箭头，抽屉**从右侧**滑出（设置/关于）
- 搜索页：进入即弹键盘，圆角胶囊筛选（全部/音频/视频/已导入）
- 正在播放页（参照主流音乐播放器，**待重做**，现在是播放页形态）

**系统集成**（未实现）：
- 注册 `ACTION_VIEW` 成为系统视频播放器
- **必须用独立 Activity**（`ExternalPlayerActivity` + 独立 FlutterEngine），起播后 `finish()` 才能回到调用方；
  复用主 Activity 会把用户带到 App 首页，行为错误

---

## 7. 已验证 / 未验证

| 项 | 状态 |
|---|---|
| 装包、启动、界面渲染、Tab 切换 | ✅ 真机通过 |
| `libmpv.so` 加载 | ✅ `Load .../libmpv-arm64.so ... ok` |
| SAF 目录选择器拉起 | ✅ 真机通过 |
| 递归扫描 + 入库 | ✅ **真机扫到 120 首音频** |
| 播放出画 | ❌ **从未验证** |
| 手势（亮度/音量/进度/双击/长按加速） | ❌ 从未验证 |
| 退出续播 | ❌ 从未验证 |
| 外挂字幕 | ❌ 未验证（内嵌字幕逻辑已写） |
| 后台播放通知栏 | ❌ 代码未接入 |
| 字体观感 | ❌ 被系统楷体污染 |

---

## 8. 已知缺陷 / 待办（按优先级）

1. **真机验证播放链路** —— P1 的验收核心，一直没跑到。真机不稳是主要障碍。
2. **内置字体**（§5.3），不修就谈不上"苹果风"。
3. **读 id3 / FLAC 标签** —— 现在全部归「未知专辑」。方案：`audio_metadata_reader`（纯 Dart）+
   通过 `/proc/self/fd/N` 读文件头，不额外写原生代码。
4. **视频缩略图** —— `video_thumbnail` 装不上，需走 Kotlin `MediaMetadataRetriever` 或 mpv 抽帧。
5. **汉堡图标位置** —— 最后一版改了对齐（`e2d4df3`），**未获真机视觉确认**。
6. **正在播放页** 需要按主流音乐播放器形态重做。
7. **外部 intent 播放**（§6）。
8. **媒体通知 + 灵动岛**（§5.4）。

---

## 9. 必须由用户拍板的开放问题

1. **搜索「未导入」拿不到数据源** —— 当前只有 SAF 目录授权，看不到未授权存储。
   要么申请 `READ_MEDIA_AUDIO/VIDEO`（可扫全机，但失去隐私优势），要么把"未导入"限定在已授权目录内。
2. Tab 是否还要加「浏览」。
3. 「指定搜索类型」指按名称 / 标签 / 路径。
4. 播放列表要不要独立入口（首页已有卡片）。
5. 灵动岛是否必须（决定媒体通知要做到多正规）。

---

## 10. 数据模型（drift，schemaVersion 1）

```
sources         id, kind, name, endpoint, username, secret_ref, options_json, created_at
libraries       id, source_id, root_path, display_name, visible, last_scan_at, item_count
media_items     id, library_id, path, doc_id, title, kind, ext, size, mtime_ms,
                duration_ms, width, height, video_codec, audio_codec,
                album, artist, track_no, disc_no, year, genre,
                poster_path, fingerprint, added_at, missing_at
progress_entries media_id PK, position_ms, duration_ms, completed, updated_at
playlists       id, name, note, sort_order, created_at, updated_at
playlist_items  id, playlist_id, media_id, position, added_at
favorites       media_id PK, added_at
history_entries id, media_id, played_at
```

**设计要点**
- `media_items.id` = `libraryId::path.toLowerCase()`，保证重扫是更新而非插入
- 扫描后消失的文件只写 `missing_at`，**不删除**（否则进度与列表引用全断）
- `progress_entries` 与 `media_items` 分表（写入频率差两个数量级）
- `playlist_items` 用独立 `id` 主键 + `position`，允许同一媒体在同一列表出现两次；重排整体重写 position
- 凭据不入库，只存 `secret_ref`（将来指向 `flutter_secure_storage`）

**坑**：改表结构后必须跑 `dart run build_runner build` 重新生成 `database.g.dart`（当前 233 KB）。

---

## 11. 构建产物

- `app-arm64-v8a-release.apk` **36.6 MB**（主目标，Redmi Turbo 3 用这个）
- `app-armeabi-v7a-release.apk` 33.8 MB
- `app-x86_64-release.apk` 41.1 MB
- 其中 `libmpv.so` 约 11.8 MB、`libflutter.so` 约 10.8 MB
- release 目前用 debug 签名（`signingConfig = signingConfigs.getByName("debug")`），上架前必须换

---

## 12. 给接手者的建议顺序

```
1. 先跑 flutter doctor -v 和 adb devices，确认环境与真机都活着
2. flutter analyze（应 No issues found）→ flutter run 或装包
3. 选一个文件夹导入，点开一首歌 —— 这一步能同时验证
   SAF 读取、fd 传递、mpv 出画三个最大风险
4. 再动别的
```

**别急着加功能。** 现在的代码里有三处"纸面成立但没跑过"的赌注（fd 读取、手势硬件接口、续播时序），
任何一处不成立，往上堆的功能都要返工。
