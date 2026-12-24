# Haze

全格式本地音视频播放器（Android）。Flutter 界面 + Rust 核心 +
自编 libmpv/FFmpeg 播放内核。

> 当前状态：`rewrite/rust-core` 分支开发中，版本 0.1.0。
> 尚未正式发布；真机验证清单见项目报告。

## 功能

- **全格式播放**：libmpv + FFmpeg 解码，本地文件、SAF 目录、
  MediaStore 发现、系统「打开方式」入口（外部打开返回退出应用，
  正常打开返回上一页）。
- **播放控制**：倍速、均衡器、字幕切换（含外挂字幕文件选择、
  关闭字幕）、多音轨、循环/随机、AB 循环、睡眠定时（含
  「播完这一集」）、手势、后台播放、锁屏/通知栏/耳机/蓝牙控制、
  音频焦点与耳机拔出暂停、画中画（PiP）。
- **续播**：退出自动记录进度、再次进入续播；划掉最近任务时
  立即保存（原生快照兜底），强行停止时靠 5 秒周期落盘。
- **资料库**：文件夹导入、发现页同步（权限/取消不误标缺失）、
  收藏、播放列表（增删/拖拽/重命名/删除）、多字段搜索、排序、
  元数据编辑（写库 + 文件标签写回校验）、源文件重命名/删除。
- **歌词与章节**：本地同目录 `.lrc` / 内嵌标签歌词同步滚动、
  点行跳转；章节列表与跳转。
- **投屏**：DLNA 基础版（发现/推送/控制）。Chromecast 未做。
- **界面**：Material You 动态取色、亮/暗双模式、宽屏导航轨；
  7 种播放页动效样式（经典默认、流动波浪、均衡器柱、圆形波纹、
  孤独星球、迷幻水波、琉璃光波），中心圆显示专辑封面。
- **真频谱**：自编 libmpv 多开频谱滤镜，16 频段真实电平驱动
  动效；回传失败时自动回退模拟律动（设置页有标注）。

## 架构

```
haze/            Flutter 应用（Dart：界面、Riverpod 状态、播放编排）
rust/crates/     Rust 核心（flutter_rust_bridge 桥接）
  haze-core      纯业务决策（队列/续播/完成判定/搜索评分等）
  haze-db        rusqlite 数据库（与 drift 同 schema/同一文件）
  haze-scanner   文件夹扫描与发现同步计划
  haze-gateway   本地 HTTP 网关（Range/来源注册）
  haze-bridge    FRB 桥接层
docs/            架构与构建文档
```

Rust 接入状态（开关均可在设置中回退到 Dart 实现）：

- 纯决策（队列/续播/完成/搜索/重排校验）：默认走 Rust。
- 网关/扫描平台回调：实验开关，默认关，失败自动回退。
- 数据库 repo 写操作：实验开关，默认关；与 drift 共用同一
  `haze.sqlite`、单一写入方、失败回退 drift。真机验收前
  不切默认、不删 drift。

## 自编 libmpv

播放内核不是上游预编译 jar，而是自编的 libmpv
（FFmpeg 7.1.1 + mpv 0.40.0 + libplacebo 7.349.0，LGPL 配置，
多开频谱滤镜白名单，16KB 页对齐，arm64-v8a 单 ABI）。
原因、版本锁定、补丁适配、复现命令与升级维护见
[docs/LIBMPV-BUILD.md](docs/LIBMPV-BUILD.md)。产物 vendoring 在
`haze/third_party/media_kit_libs_android_video/`，删掉
`pubspec.yaml` 的 `dependency_overrides` 即可回退上游预编译库
（代价：真频谱不可用，自动回退模拟律动）。

自编意味着 FFmpeg/mpv 的安全更新与升级维护归本项目自己，
这是已接受的长期成本。

## 构建

前置：Flutter（Dart ^3.14.0）、JDK 17、Android SDK
（compileSdk 37 / targetSdk 36 / minSdk 24）、NDK（Rust 与
libmpv 构建用，版本见 docs/LIBMPV-BUILD.md）、Rust 工具链
（cargo + `aarch64-linux-android` target + cargo-ndk）。

```bash
cd haze
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi --target-platform android-arm64
```

```bash
cd rust
cargo test --workspace
```

注意：

- 当前只自编了 arm64-v8a 的 libmpv，正式包也只出 arm64；
  其他 ABI 需各自自编并 vendoring。
- release 包目前用 debug 签名（覆盖安装连续性优先）；
  正式发布前需换正式签名并处理覆盖安装迁移。
- CI 只跑 analyze/test/cargo，不构建 APK（自编 libmpv 与
  签名不在 CI 环境内），见 `.github/workflows/ci.yml`。

## 许可

应用自身代码的许可尚未选定（见 [LICENSE](LICENSE)）。
第三方组件声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)；
自编 libmpv/FFmpeg 为 LGPL，分发义务见该文件与
docs/LIBMPV-BUILD.md 的「许可」节。
