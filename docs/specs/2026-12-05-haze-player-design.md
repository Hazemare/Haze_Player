# Haze 播放器 · 设计文档

| 项 | 值 |
|---|---|
| 文档版本 | v1 草案 |
| 日期 | 2026-12-05 |
| 应用名 | Haze |
| 包名 / applicationId | `com.hazemare.pureplayer` |
| 目标平台 | Android（仅），`minSdk 24` / `targetSdk 36` / `compileSdk 37.0` |
| 交付形态 | 先侧载 APK 自用；工程结构按可上架（AAB + 正式签名）预留 |
| 界面语言 | 仅简体中文 |

---

## 1. 目标与非目标

### 1.1 目标

1. **全格式播放**：MKV / MP4 / AVI / RMVB / WMV / TS / FLV / MOV / WebM / 3GP；音频 FLAC / APE / WAV / ALAC / M4A / MP3 / OGG / Opus / WMA。内嵌与外挂字幕、多音轨。
2. **本地媒体库**：用户手动选择文件夹（SAF），App 自动递归识别音视频并入库，增量扫描。
3. **网络媒体库**：WebDAV / SMB / DLNA 媒体服务器 / HTTP 目录列表，与本地文件夹**同等对待**（都进库、都能进播放列表）。
4. **在线播放 + 离线下载**：网络文件边播边下；可整片下载到本地，断点续传。
5. **播放能力**：倍速 0.25×–4.0×（变速不变调）、退出自动保存进度、续播、后台播放 + 通知栏/锁屏控制、手势、字幕、音轨、睡眠定时。
6. **播放列表**：多个独立列表，可增删排序。
7. **投屏**：DLNA/UPnP 投到电视或盒子，支持本地文件投屏（手机做中转）。
8. **外观**：Apple Music 风格；毛玻璃可开关；全面屏/挖孔/手势条适配。

### 1.2 非目标（v1 明确不做）

- iOS / iPadOS / 桌面端（无 Mac，无法构建，代码不为其预留抽象层）。
- Chromecast（`flutter_cast_framework` 停留 alpha 且要求 Dart <3.0，Dart 3.14 无法安装）。
- 浏览器网页视频嗅探、平台视频下载（B 站/YouTube 等）—— 版权与审核风险，且与已选 NAS 场景冲突。
- 画中画 PiP（用户明确未选）。
- DSD / CUE 分轨 / gapless（用户选择"常规无损即可"）。
- 全盘 `MANAGE_EXTERNAL_STORAGE` 访问（用 SAF 替代）。

---

## 2. 环境与约束（已实测）

| 项 | 实测结果 |
|---|---|
| Flutter / Dart | 3.50.1 stable / 3.14.0，`D:\Dev\flutter` |
| `flutter doctor -v` | **No issues found!** |
| Android SDK | platform-tools 37.0.3 · platforms `android-35` / `android-36` / `android-37.0` · build-tools 36.0.0 · NDK 28.2.13676358 · CMake 3.22.1 |
| JDK | 17.0.12 |
| AGP / Kotlin / Gradle | 9.3.1 / 2.4.20 / 9.5.0（腾讯镜像发行包） |
| 依赖源 | `PUB_HOSTED_URL=pub.flutter-io.cn`，`FLUTTER_STORAGE_BASE_URL=storage.flutter-io.cn` |
| 磁盘 | C: 13.8 GB 空闲（紧张）· D: 96.1 GB 空闲 → 所有缓存留 D 盘 |
| 真机 | 当前**无设备连接**（`adb devices` 空），无模拟器 |
| 沙箱 | DSH 默认工作区写；跑 flutter/gradle 需完全权限 |

### 2.1 可行性验证结论（已跑通）

一次性验证工程（`.probe/spike_mk`，验证后删除）的实测：

| 验证项 | 结果 |
|---|---|
| `media_kit` + `media_kit_video` + `media_kit_libs_android_video` 在 AGP 9.3.1 下编译 | ✅ 成功，182 s |
| libmpv 原生库下载源 | `github.com/media-kit/libmpv-android-video-build` v1.1.7，Gradle 直连成功 |
| P1 全套 30 个依赖一起编译 | ✅ 成功 |
| **arm64 release APK** | **29.7 MB**（其中 `libmpv.so` 11.8 MB、`libflutter.so` 10.8 MB） |
| armeabi-v7a / x86_64 | 26.5 MB / 34.1 MB |
| 踩到的坑 | `permission_handler_android` 要求 `compileSdk >= 37` → 必须 `compileSdk = 37` + `compileSdkMinor = 0` |

### 2.2 Flutter 3.50 带来的强制变更

- `package:flutter/material.dart` **已废弃**（3.47 起），官方拆包为 `material_ui 1.12.0` + `cupertino_ui`。
- 本项目 UI 基座：**`material_ui`（结构、路由、主题）+ `cupertino_ui`（iOS 质感控件）**，不使用已废弃的 `flutter/material.dart`。
- `media_kit_video` 源码中**零** material 依赖，与本选择无冲突（已核对 pub-cache 源码）。

---

## 3. 总体架构

```
┌─────────────────────────────────────────────────────────────┐
│  features/   UI + Riverpod 状态                              │
│  视频库 / 音乐库 / 播放页 / 播放列表 / 浏览 / 下载 / 设置      │
└───────────────┬─────────────────────────────────────────────┘
                │
┌───────────────▼─────────────────────────────────────────────┐
│  player/      PlayerEngine（mpv 封装）· 队列 · 字幕 · 音轨     │
│  cast/        CastController（DLNA DMR）                     │
└───────────────┬─────────────────────────────────────────────┘
                │ 统一拿 URL
┌───────────────▼─────────────────────────────────────────────┐
│  gateway/     LocalGateway（本地 HTTP 服务，Range / token）    │
└───────────────┬─────────────────────────────────────────────┘
                │ MediaSource 接口
┌───────────────▼─────────────────────────────────────────────┐
│  source/      local(SAF) · webdav · dlna · httpDir · smb      │
└───────────────┬─────────────────────────────────────────────┘
                │
┌───────────────▼─────────────────────────────────────────────┐
│  data/        drift 数据库 · DAO · 设置 · 安全存储            │
│  domain/      纯 Dart 模型与用例（可单测）                     │
└─────────────────────────────────────────────────────────────┘
```

### 3.1 目录结构

```
lib/
├── main.dart
├── app/                     应用壳：App、路由表、主题、启动引导
├── core/                    结果类型、日志、错误、扩展、常量
├── design/                  设计系统：色板、字号、间距、玻璃组件、iOS 风格控件
├── data/
│   ├── db/                  drift 表定义、DAO、迁移
│   ├── repo/                仓储实现
│   └── prefs/               设置（shared_preferences）+ 凭据（flutter_secure_storage）
├── domain/                  实体、值对象、用例（不含 Flutter 依赖）
├── source/
│   ├── media_source.dart    抽象接口 + 注册表
│   ├── local/               SAF 目录源
│   ├── webdav/
│   ├── dlna/                ContentDirectory 浏览
│   ├── httpdir/             autoindex / alist 解析
│   └── smb/                 Dart 侧封装（原生桥）
├── gateway/                 本地 HTTP 服务、Range 处理、token
├── player/                  PlayerEngine、进度记录、字幕、音轨、队列
├── cast/                    SSDP 发现、AVTransport SOAP、投屏会话
├── platform/                原生通道：SMB、MediaStore 保存、缩略图、通知权限
└── features/
    ├── library_video/
    ├── library_music/
    ├── player/
    ├── playlists/
    ├── browse/
    ├── downloads/
    └── settings/
```

**分层约束**：`domain` 不依赖 Flutter；`source` 不依赖 UI；`features` 只能经 Riverpod provider 触碰下层。

---

## 4. 核心抽象

### 4.1 MediaSource —— 一切媒体来源的统一门面

```dart
enum SourceKind { localFolder, webdav, dlna, httpDir, smb }

abstract interface class MediaSource {
  String get id;
  SourceKind get kind;
  String get displayName;

  Future<SourceHealth> check();                       // 连通性 + 凭据
  Future<List<SourceEntry>> list(String path);        // 列目录
  Future<int> length(String path);                    // 字节数
  Future<Uint8List> readAt(String path, int offset, int len);  // 随机读
  Future<void> closeHandle(String path);
  Uri? directUrl(String path);                        // 可选：可直连的 URL
  Future<MediaMeta?> probe(String path);              // 时长/分辨率/编码
}
```

- **本地 SAF**：`readAt` 经原生通道按 1 MB 块读取（`ContentResolver.openFileDescriptor` + `lseek`）。
- **WebDAV**：`PROPFIND` 列目录；`readAt` 用 `dio` 带 `Range` 的流式 GET。
- **DLNA**：`upnp2` 做 SSDP 发现 + `ContentDirectory.Browse`；条目自带 `res` 直链，`directUrl` 直接返回，播放器**可绕过网关**。
- **HTTP 目录**：`html` 解析 `nginx autoindex` / `alist` 的 `<a href>`；`readAt` 走 Range GET。
- **SMB**：原生桥（Kotlin + smbj），Dart 侧同样实现 `readAt`。

### 4.2 LocalGateway —— 本方案的枢纽

**为什么必须有**：mpv 只接受 URL；DLNA 投屏本质是「把一条 URL 递给电视」；而电视**永远访问不到手机私有目录里的文件**。因此"本地文件投屏"只有一条路：App 自己起 HTTP 服务，把文件以带 Range 的 URL 暴露出去。

**职责**：把「本地文件 / WebDAV / DLNA / HTTP 目录 / SMB」统一成一条 URL。

```
GET  /s/{token}/{mediaId}     Range: bytes=START-END  →  206 Partial Content
                              Content-Range / Accept-Ranges: bytes / Content-Length / Content-Type
HEAD /s/{token}/{mediaId}     →  200，含 Content-Length
GET  /art/{mediaId}.jpg       →  封面图（通知栏与投屏元数据用）
GET  /health                  →  探活
```

**监听策略**：

| 场景 | 绑定 | token |
|---|---|---|
| 本机播放 | `127.0.0.1`（端口由系统分配，写入内存配置） | 启动时生成的 32 位 hex，进程内有效 |
| 投屏 | 追加监听 `0.0.0.0` | 额外签发一次性 `castToken`，10 分钟过期、绑定单一 mediaId、带访问计数上限 |

投屏结束后立即关闭局域网监听。这样"局域网里任何人都能拉走整个媒体库"的风险被限制在一个媒体、十分钟内。

**吞吐目标**：4K 100 Mbps ≈ 12.5 MB/s。验收标准：网关代理 SAF 本地文件的实测吞吐 **≥ 80 MB/s**。若达不到，为本地文件加 `fd://` 快车道（mpv 原生支持 `fd://<n>`，零拷贝、seek 由内核处理），投屏仍走 HTTP。

### 4.3 PlayerEngine —— mpv 封装

```dart
class PlayerEngine {
  Future<void> open(PlaybackRequest req);   // url + 起始位置 + 音轨/字幕/倍速
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setRate(double rate);
  Future<void> setVolume(double v);

  Stream<Duration> get position;
  Stream<Duration> get duration;
  Stream<bool> get buffering;
  Stream<bool> get completed;
  Stream<TrackSnapshot> get tracks;         // 音轨 + 字幕轨列表
  Stream<PlaybackError?> get errors;

  Future<void> addSubtitle(String pathOrUrl);
  Future<void> selectAudioTrack(int id);
  Future<void> selectSubtitleTrack(int id);
  Future<void> setSubtitleStyle({size, color, outline, bottomMargin});
}
```

- 倍速用 mpv `speed`（libavfilter 的 scaletempo/rubberband，**变速不变调**）。
- 长按临时 2×：记录进入前倍速，松手恢复。
- 进度持久化：`ProgressRecorder` 节流 **5 s** 落库，并在 `pause` / `seek 完成` / `AppLifecycleState.paused|detached` / `dispose` 时强制写入。
- 续播判定：`position ≥ duration - 30s` 或 `position / duration > 0.95` 视为看完，下次从头播。

### 4.4 后台播放与音频焦点

- `audio_service` 的 `AudioHandler` 作为 MediaSession 宿主，内部持有 `PlayerEngine`，把播放/暂停/上下曲/进度转发到 mpv。
- 通知栏 `MediaItem` 的 `artUri` 指向网关 `/art/{id}.jpg`（或本地文件 URI）。
- `audio_session` 统一配置：来电/其他 App 抢占时 `pause` 并在获得焦点后按用户设置决定是否恢复。
- **已知风险**：`media_kit` 自身也会持有音频会话，与 `audio_service` 可能互相抢占。若冲突不可调和，退路是自写前台服务 + `MediaSessionCompat`（我们本来就要为 SMB 写 Kotlin，成本可控）。

---

## 5. 数据模型（drift / SQLite）

```
sources          id, kind, name, endpoint, username, secret_ref, options_json, created_at
libraries        id, source_id, root_path, display_name, scan_mode, last_scan_at, item_count
media_items      id, library_id, path, title, kind(video|audio), ext, size, mtime,
                 duration_ms, width, height, video_codec, audio_codec, bitrate,
                 album_id, artist_id, track_no, disc_no, year, genre,
                 poster_path, fingerprint, added_at, missing_at
albums           id, name, artist_id, artwork_path, year
artists          id, name
playlists        id, name, note, sort_order, created_at, updated_at
playlist_items   playlist_id, media_id, position          PK(playlist_id, position)
progress         media_id PK, position_ms, duration_ms, completed, updated_at
history          id, media_id, played_at, position_ms
favorites        media_id PK, added_at
downloads        id, media_id, state, bytes_done, total_bytes, local_path, error, updated_at
cast_devices     id, friendly_name, location, control_url, last_used_at
```

要点：

- `media_items.path` 对本地是 SAF 相对路径，对远程是源内路径；`(library_id, path)` 唯一。
- **增量扫描**：以 `(size, mtime)` 判定是否需要重扫；内容指纹用 `path + size + mtime` 的 hash，避免重复入库。
- `progress` 与 `media_items` **分表**：播放进度写入频率高，避免污染主表、也便于"最近播放"排序。
- 索引：`media_items(library_id, kind)`、`media_items(title)`、`progress(updated_at)`。

---

## 6. 关键流程

### 6.1 导入文件夹

1. 设置页 → "添加文件夹" → `file_picker` 的 `getDirectoryPath`（底层 `ACTION_OPEN_DOCUMENT_TREE`）。
2. `takePersistableUriPermission` 持久化 URI 权限（重启后仍可读）。
3. 建 `sources(kind=localFolder)` + `libraries(root_path=treeUri)`。
4. 后台 Isolate 递归扫描：按扩展名白名单识别 → `duration/size/mtime` 探测 → 批量写库（每 200 条一批，事务提交）。
5. UI 通过 `watch` 流实时显示扫描进度；扫描可取消。
6. 再次扫描：只处理 `mtime/size` 变化的文件，并标记消失的文件 `missing_at`（不删记录，保留播放进度与播放列表关系）。

### 6.2 播放与续播

```
点击条目 → 解析 source → 决定 URL：
   directUrl 存在且无需鉴权  →  直接给 mpv
   否则                      →  网关 URL（http://127.0.0.1:p/s/{token}/{id}）
→ 查 progress：有记录且未看完 → seek 到记录位置
→ open() → 起 5s 心跳写进度
→ 退出/切后台/暂停 → 强制落库
```

### 6.3 投屏（DLNA DMR）

1. SSDP `M-SEARCH`，`ST: urn:schemas-upnp-org:device:MediaRenderer:1`，`MX: 2`。
2. 解析响应 `LOCATION` → GET 设备描述 XML → 取 `AVTransport` 的 `controlURL` 与 `SCPDURL`。
3. 启动局域网监听 + 签发 `castToken`。
4. `SetAVTransportURI`（`CurrentURI` = 网关 URL；`CurrentURIMetaData` = DIDL-Lite）。
5. `Play`（`Speed=1`）。
6. 每 2 s `GetPositionInfo` / `GetTransportInfo` 刷新投屏状态；支持手机端暂停/定位/停止后同步到电视。
7. `Stop` → 关闭局域网监听、作废 token。

**兼容性策略**：部分电视对 DIDL-Lite 的 `protocolInfo` 挑剔，部分只认 `CurrentURI`。实现"先带 metadata，失败后重试纯 URI"的两段式降级。

### 6.4 离线下载

- 队列并发 2；每个任务写 `<name>.part` + 伴随的 `.meta`（记录已收字节区间）。
- 断点续传：`Range: bytes={done}-`，校验 `ETag` / `Last-Modified`，不一致则放弃续传重新开始。
- 保存位置（用户可选）：App 私有目录（默认，免权限）或公共 `Movies/Haze`、`Music/Haze`（走 Kotlin + MediaStore，卸载不丢）。
- 完成后 `downloads.state = done`，播放器对该 mediaId **优先用本地文件**。

---

## 7. 界面与设计系统

### 7.1 信息架构

底部 5 个 Tab：**视频 · 音乐 · 播放列表 · 浏览 · 设置**，底部常驻**迷你播放条**（玻璃底 + 封面 + 标题 + 播放/下一首）。

- **视频库**：卡片网格（16:9 封面 + 标题 + 时长角标 + 进度条），支持网格/列表切换、按文件夹筛选、排序。
- **音乐库**：专辑大封面网格 → 专辑详情（曲目列表）；艺术家列表；最近添加。
- **播放列表**：多列表，可新建/重命名/拖拽排序；列表内支持批量添加与移除。
- **浏览**：NAS 与本地源的目录树，长按可"加入播放列表/加入库"。
- **设置**：播放、外观（毛玻璃开关、主题）、下载、网络源管理、投屏设备、关于。

### 7.2 播放页

- 竖屏：顶部返回 + 标题/更多；中部视频（16:9）；下部控制区（进度条、时间、播放控制、倍速、字幕、音轨、投屏、睡眠定时）。
- **Apple Music 式上推**：迷你条上滑 → 全屏播放页（Hero 封面飞入 + 背景毛玻璃取自封面主色）。
- 横屏：自动进入沉浸式全屏，控制层浮在画面上，左上角避开挖孔（用 `viewPadding` 而非 `SafeArea`）。
- 单击画面 = 显隐控制层；双击左/右 = ±10 s；双击中间 = 暂停；长按 = 2× 加速；左右半屏上下滑 = 亮度/音量；横滑 = 进度。

### 7.3 毛玻璃（可开关）

```dart
ClipRRect(
  borderRadius: BorderRadius.circular(radius),
  child: BackdropFilter(
    filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12), width: 0.5),
      ),
    ),
  ),
)
```

**性能闸门**（默认开启，可关）：

- 同屏 `BackdropFilter` 层数 ≤ 2；
- 滚动列表内**不使用**模糊（改不透明卡片）；
- 低端机自动降级：按 `device_info_plus` 的 RAM 与首帧耗时判定，或用户在设置里手动关；
- 关闭毛玻璃时走 `Material` 纯色路径，零模糊开销。

### 7.4 全面屏适配

- `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)`；所有页面分别处理 `padding.top` / `padding.bottom`。
- 视频横屏全屏时切 `immersiveSticky`，退出恢复 `edgeToEdge` 并恢复方向。
- 手势条区域：底部控件上抬 `viewPadding.bottom`；播放页底部进度条不吃手势区。
- 挖孔/刘海：全屏视频用 `MediaQuery.viewPadding` 让控制层避让，画面本身铺满。

### 7.5 字体

SF Pro 有授权限制，不内嵌。中文用系统默认字体，英文/数字用系统 `Roboto`；通过字重（W600/W400）、字距与行高营造 iOS 观感。

---

## 8. 权限与清单

| 权限 | 用途 | 备注 |
|---|---|---|
| `INTERNET` | 网络源、投屏 | 安装时授予 |
| `ACCESS_NETWORK_STATE` / `ACCESS_WIFI_STATE` | 网络状态、取本机 IP | 安装时授予 |
| `CHANGE_WIFI_MULTICAST_STATE` | SSDP 组播发现 | 需 `MulticastLock` |
| `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK` | 后台播放 | 安装时授予 |
| `POST_NOTIFICATIONS` | 媒体通知（API 33+） | 运行时申请 |
| `WAKE_LOCK` | 播放期间保持唤醒 | 安装时授予 |

**不申请**：`READ_MEDIA_VIDEO/AUDIO`（用 SAF）、`MANAGE_EXTERNAL_STORAGE`（无需全盘访问）。

---

## 9. 依赖清单（版本按实测锁定）

| 领域 | 包 | 版本 |
|---|---|---|
| 播放内核 | `media_kit` / `media_kit_video` / `media_kit_libs_android_video` | 1.2.6 / 2.0.1 / 1.3.8 |
| UI 基座 | `material_ui` / `cupertino_ui` | 1.12.0 / 1.0.x |
| 状态 | `flutter_riverpod` | 3.5.0 |
| 路由 | `go_router` | 18.1.5 |
| 数据库 | `drift` / `sqlite3_flutter_libs` | 2.35.4 / 0.6.0+eol（实测编译通过） |
| 后台播放 | `audio_service` / `audio_session` | 0.18.19 / 0.2.4 |
| 选目录 | `file_picker` | 13.4.1 |
| 凭据 | `flutter_secure_storage` | 11.2.0 |
| DLNA 发现 | `upnp2` | 3.0.12 |
| WebDAV | `webdav_client` | 1.2.2 |
| 网关 | `shelf` / `shelf_router` | 1.4.3 / 1.1.5 |
| HTTP / XML | `dio` / `xml` / `html` | 5.11.1 / 6.6.1 / 0.15.7 |
| 手势 | `screen_brightness` / `volume_controller` / `wakelock_plus` | 2.1.12 / 3.7.1 / 1.8.2 |
| 取色 | `material_color_utilities` / `image` | 0.13.0 / 4.13.1 |
| 其他 | `path_provider` `shared_preferences` `uuid` `mime` `path` `collection` `connectivity_plus` `permission_handler` `cached_network_image` `flutter_slidable` `flutter_displaymode` | 见 pubspec.lock |

**不可用（已排除）**：`flutter_staggered_grid_view`（要求 Dart <3.0）、`video_thumbnail`（要求 Dart <3.0）、`palette_generator`（已 DISCONTINUED）、`flutter_cast_framework`（alpha，Dart <3.0）、所有 SMB 的 Dart 包（404）。

---

## 10. 分期计划

| 期 | 内容 | 交付标准 |
|---|---|---|
| **P0** ✅ 已完成 | 环境体检 + 依赖与 AGP 9 兼容性验证 | `flutter doctor` 全绿；media_kit 出包 29.7 MB |
| **P1** | 本地播放器闭环：工程骨架、设计系统、drift、文件夹导入与扫描、视频库、音乐库、播放页、mpv 全格式、倍速、进度记忆、手势、字幕、音轨、睡眠定时、毛玻璃、全面屏、后台播放通知栏、多播放列表 | **装上就能当日常播放器用**：选文件夹 → 扫描 → 播放 → 退出重进能续播 |
| **P2** | 网络源与网关：LocalGateway、WebDAV、DLNA 源、HTTP 目录、统一入库、离线下载与断点续传 | 能把 NAS 上的片子加进库并正常播放/下载 |
| **P3** | SMB（Kotlin + smbj 原生插件）、DLNA 投屏（含本地文件中转） | 电视上能播 App 里的文件 |
| **P4** | 打磨：封面主色主题、专辑/艺术家视图、设置完善、AAB 与签名、性能调优 | 可上架的安装包 |

---

## 11. 风险登记

| # | 风险 | 影响 | 应对 |
|---|---|---|---|
| 1 | **SMB 无可用 Dart 包** | 高 | Kotlin + `smbj` 原生插件；P3 才做；若 smbj 在 Android 上不可用，退化 `jcifs-ng` |
| 2 | **DLNA 投屏电视兼容性差异大** | 高 | 两段式降级（带 metadata → 纯 URI）；投屏页展示原始 SOAP 响应便于排障 |
| 3 | **无安卓真机，无法自验** | 高 | 需要你插手机；关键路径（mpv 出画、SAF 读取、投屏）必须真机验证 |
| 4 | SAF 块读吞吐不足（4K 高码率） | 中 | 验收 ≥ 80 MB/s；不达标则加 `fd://` 快车道 |
| 5 | `audio_service` 与 `media_kit` 争抢音频会话 | 中 | 统一 `audio_session` 配置；必要时自写前台服务 |
| 6 | 毛玻璃在中低端机掉帧 | 中 | 层数 ≤ 2、列表内禁用、设备分级自动降级、可手动关 |
| 7 | `sqlite3_flutter_libs` 已标 `+eol` | 低 | 实测编译通过；若运行期有问题，退化 `sqflite 2.4.6`（已在依赖里） |
| 8 | AGP 9 / Kotlin 2.4 组合过新，后续插件可能不兼容 | 中 | 已验证 30 个包同时编译；新增依赖前先做同样压测 |
| 9 | 中文文件名 / GBK 编码路径 | 低 | 统一 UTF-8；文件名规范化与去重 |

---

## 12. 待补输入

| 项 | 用在哪 | 谁提供 |
|---|---|---|
| 安卓手机型号 + Android 版本 | 真机测试、性能分级策略 | 你 |
| NAS 协议与地址/账号 | P2 联调 | 你 |
| 电视/盒子型号与 DLNA 支持情况 | P3 投屏 | 你 |

---

## 13. 未决事项

- 项目是否初始化 git 仓库（当前 `D:\AI\APP` 不是仓库）→ 建议初始化。
- 应用图标与开屏视觉。
- 是否需要在"设置"里暴露"减少动效/关闭模糊/强制软件解码"这类高级开关（倾向：暴露）。
