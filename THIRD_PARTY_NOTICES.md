# 第三方组件声明

Haze 使用以下第三方组件。各组件按其自身许可执行；本文件
汇总主要组件、版本与许可，完整依赖清单以 `haze/pubspec.lock`
（Dart/Flutter）与 `rust/Cargo.lock`（Rust）为准。

## Native 播放内核（自编 libmpv，静态链入）

构建配置与版本锁定见 [docs/LIBMPV-BUILD.md](docs/LIBMPV-BUILD.md)。
配置保持 `--disable-gpl --disable-nonfree --enable-version3`
（FFmpeg）与 `-Dgpl=false`（mpv），产物为 LGPL，不含 GPL/
nonfree 组件（如 libx264）。

| 组件 | 版本 | 许可 |
|---|---|---|
| FFmpeg | 7.1.1 | LGPL-3.0（`--enable-version3`） |
| mpv / libmpv | 0.40.0 | LGPL-2.1-or-later（`-Dgpl=false`） |
| libplacebo | 7.349.0 | LGPL-2.1-or-later |
| libass | 0.17.3 | ISC |
| harfbuzz | 8.5.0 | MIT（Old MIT） |
| fribidi | 1.0.16 | LGPL-2.1-or-later |
| freetype | 2.13.3 | FTL 或 GPL-2.0-or-later（本项目按 FTL 使用） |
| mbedtls | 3.6.4 | Apache-2.0 或 GPL-2.0-or-later（本项目按 Apache-2.0 使用） |
| dav1d | 1.5.1 | BSD-2-Clause |
| libxml2 | 2.13.8 | MIT |

LGPL 全文：[licenses/LGPL-3.0.txt](licenses/LGPL-3.0.txt)、
[licenses/LGPL-2.1.txt](licenses/LGPL-2.1.txt)。

### LGPL 分发义务

分发包含自编 `libmpv.so` 的二进制时，必须：

1. 附带 LGPL 许可证文本（本仓库 `licenses/` 目录）。
2. 提供对应源码的获取方式：docs/LIBMPV-BUILD.md 记录了
   每个组件的锁定版本、上游构建系统
   （media-kit/libmpv-android-video-build）、本地改动
   （版本号与 FFmpeg 滤镜白名单）与补丁适配说明，可据此
   完整复现构建；上游源码分别来自 FFmpeg、mpv、libplacebo
   等项目官方仓库的对应版本标签。
3. 允许用户替换 LGPL 库并重新链接：libmpv 以独立 `.so`
   形式随包分发，未与应用代码静态合并；回退/替换方式见
   docs/LIBMPV-BUILD.md「回退原库」。

正式公开发布前，应再把 FFmpeg/mpv 许可证文本随安装包
一并附上（应用内「关于」页或随包文件）。

## Flutter / Dart 依赖

主要依赖（版本见 `haze/pubspec.lock`）：media_kit、
media_kit_video（MIT）、flutter_rust_bridge（MIT）、
flutter_riverpod（MIT）、go_router（BSD-3-Clause）、
drift（MIT）、audio_service（MIT）、file_picker（MIT）、
permission_handler（MIT）等。`media_kit_libs_android_video`
为 vendoring 副本，其 MIT 许可文本保留在
`haze/third_party/media_kit_libs_android_video/LICENSE`。

## Rust 依赖

主要依赖（版本见 `rust/Cargo.lock`）：flutter_rust_bridge
（MIT）、rusqlite / libsqlite3-sys（MIT；SQLite 本体为
Public Domain）、lofty（MIT OR Apache-2.0）、getrandom
（MIT OR Apache-2.0）等。

## 字体与图标

- Inter 字体：SIL Open Font License 1.1。
- Noto Sans SC 子集：SIL Open Font License 1.1。
- 应用内 SVG 图标：作者提供的图标原样保留；其余为本项目
  自绘（Material Symbols 风格），随应用代码许可。
- 启动器图标：本项目 SVG 重绘，含 Rust 橙色 R 徽标；
  未使用 Rust 官方齿轮标志。
