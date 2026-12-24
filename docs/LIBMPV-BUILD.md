# 自编 libmpv 构建说明

Haze 的播放内核是自编的 libmpv（静态链入 FFmpeg），不是
`media_kit_libs_android_video` 上游预编译 jar。原因：上游 jar 的
FFmpeg 只编了 `overlay`/`equalizer` 两个滤镜，真频谱需要的
`astats`/`bandpass`/`asplit` 等全不在，换 full flavor 也一样。
自编只多开频谱滤镜白名单，其余配置与上游 default flavor 一致。

当前产物：arm64-v8a 单 ABI，vendoring 在
`haze/third_party/media_kit_libs_android_video/`（`pubspec.yaml` 的
`dependency_overrides` 指向它，其 `android/build.gradle` 用本地
`android/libs/default-arm64-v8a.jar`，不再联网下载上游 jar）。
jar 内含自编 `libmpv.so` + 上游原 `libmediakitandroidhelper.so`。

## 版本锁定

| 组件 | 版本 |
|---|---|
| FFmpeg | 7.1.1（`n7.1.1`） |
| mpv | v0.40.0 |
| libplacebo | v7.349.0 |
| libass / harfbuzz / fribidi / freetype | 0.17.3 / 8.5.0 / 1.0.16 / 2-13-3 |
| mbedtls / dav1d / libxml2 | 3.6.4 / 1.5.1 / 2.13.8 |
| NDK | 28.2.13676358 |

构建系统复用上游
[media-kit/libmpv-android-video-build](https://github.com/media-kit/libmpv-android-video-build)
的 buildscripts（它本来就是为 media_kit 出 jar 的），只改两处：
`buildscripts/include/depinfo.sh` 的版本号（上表），以及
`buildscripts/flavors/default.sh` 的 FFmpeg 滤镜白名单（下节）。
mpv 本体除上游自带补丁外不改源码。

## 滤镜白名单

FFmpeg 配置保持上游的 `--disable-filters` + 逐个 `--enable-filter=`，
在原有 `overlay`、`equalizer` 之外追加：

```
astats bandpass asplit ametadata asetnsamples anullsink
aresample aformat anull pan channelsplit join volume
extrastereo haas adelay aecho amix apulsator
```

前六个是真频谱分析图的必需件（分频/电平/分流/打印/定帧/侧路终点），
其余是配套（单声道降混与重采样、格式协商兜底）。最后一行是
3D 环绕音效的必需件（2026-12-16 追加：立体声展宽、Haas 效应、
左右声道延迟/回声、混音、自动声像）。不要图省事全开
滤镜：体积和攻击面都显著变大。新增滤镜均为 LGPL，无 GPL 传染
（配置保持 `--disable-gpl --disable-nonfree --enable-version3`，
mpv `-Dgpl=false`）。

分析图本身在 Dart 侧拼装，见 `haze/lib/player/spectrum.dart`：
主路直通，侧路 `aresample` 单声道 48 kHz → `asetnsamples=3072`
定帧（≈15.6 Hz）→ `asplit` 16 路 → 每路 `bandpass` + `astats` +
`ametadata@hz<段号>=print` → `anullsink`。电平经 mpv 日志
（`msg-level=ffmpeg=v`，仅挂图期间开）回 Dart 解析；均衡器与
分析图合并成一条 `af` 统一管理，见 `haze/lib/player/equalizer.dart`。

## 补丁适配（升版时注意）

上游 buildscripts 带三个补丁，升到 FFmpeg 7.1.1 / mpv 0.40.0 时：

- `patches/ffmpeg/dash_base_url_escape.patch`：正常应用。
- `patches/ffmpeg/hls_mp4_seek.patch`：**不再适用、跳过**。
  FFmpeg 7.1.1 上游已含等价修复，补丁打不上是预期现象，
  不要强行改补丁去套。
- `patches/mpv/mpv_lavc_set_java_vm.patch`：**路径适配后应用**。
  mpv 0.40 把 `libmpv/client.h` 移到了 `include/mpv/client.h`，
  补丁里声明的位置要改到新路径；`player/client.c` 的实现部分
  不变。这个符号是 media_kit 初始化时调的（让 libavcodec 拿到
  JavaVM 走 mediacodec），缺了硬解会挂。

## 构建命令（复现）

前置：隔离工具链即可，不需要 sudo。meson/ninja/jinja2 用 pip
隔离安装；NDK 用上表版本。以下在 buildscripts 副本目录执行
（云电脑上的副本在 `~/workspace/tools/libmpv-build/haze-build/`，
不在仓库内；重建时重新 clone 上游并按上文改 depinfo/flavor）：

```bash
# 1. 下载依赖源码（版本见 depinfo.sh）
./buildscripts/download.sh
# 2. 打补丁（hls 那个失败是预期的，见上节；java_vm 先改路径）
./buildscripts/patch.sh
# 3. 用 default flavor 作为 ffmpeg 构建脚本
cp buildscripts/flavors/default.sh buildscripts/scripts/ffmpeg.sh
# 4. 只编 arm64（build.sh 按 ABI 列表循环，精简包只留 arm64-v8a）
./buildscripts/build.sh
# 5. 重链接静态 libc++（必做，见下「libc++ 符号」）
# 6. strip
$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip --strip-all \
  buildscripts/prefix/arm64-v8a/usr/local/lib/libmpv.so
```

## libc++ 符号（2026-12-16 真机事故）

mpv 本体是 C，但静态链入的 harfbuzz/libplacebo 带 C++ 代码，
引用 `std::__ndk1::to_chars`、`__cxa_begin_catch` 等 libc++
符号。meson 链接带 `--allow-shlib-undefined`，这些符号未定义
也照样产出，DT_NEEDED 里也没有 libc++_shared.so。真机上
`dlopen` 因 BIND_NOW 找不到符号整体失败，media_kit 把真实
错误吞掉，只报 "Cannot find libmpv.so. Please ensure it's
presence in the APK."——库其实在包里，extractNativeLibs
也不是病根。

修复：重链接时在原链接命令末尾追加静态 libc++：

```bash
SYS=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android
# 在 deps/mpv/_build-arm64 里取原链接命令，末尾加：
#   $SYS/libc++_static.a $SYS/libc++abi.a
ninja -t commands libmpv.so | tail -1
```

产出后必须做符号闭包校验（下节第 5 项），未定义符号只能
剩系统库提供的。

然后把 strip 后的 `libmpv.so` 与上游
`libmediakitandroidhelper.so` 按 `lib/arm64-v8a/` 路径打成
`default-arm64-v8a.jar`，替换
`haze/third_party/media_kit_libs_android_video/android/libs/` 下同名文件。

链接参数须保持 16 KB 页对齐（NDK 28 默认即
`-Wl,-z,max-page-size=16384`，产出后按下面方法复验）。

## 产物校验

当前入库产物（2026-12-16 追加环绕滤镜、重链接静态 libc++ 后）：

- `libmpv.so`（strip 后）：14,522,104 字节，
  SHA-256 `400003440e6eaf27ae0ae5b26d0976555d9eff86f2b7695961e8c60120c93c46`
- 版本字符串：`FFmpeg version n7.1.1`、`mpv v0.40.0-dirty`
  （dirty 是因为打了 java_vm 补丁）
- LOAD 段对齐 `0x4000`（16 KB）

每次换产物至少验四件事：

```bash
# 1. 大小与校验和
sha256sum libmpv.so
# 2. 滤镜都在（每个应命中 1 处）
strings libmpv.so | grep -E 'ff_(af|vf|asink)_(astats|bandpass|asplit|ametadata|asetnsamples|anullsink|aresample|aformat|anull|pan|channelsplit|join|volume|overlay|equalizer|extrastereo|haas|adelay|aecho|amix|apulsator)'
# 3. 版本字符串
strings libmpv.so | grep -E 'FFmpeg version|mpv v'
# 4. 16 KB 对齐（LOAD 段 Align 应为 0x4000）
readelf -lW libmpv.so | grep LOAD
# 5. 符号闭包：未定义符号不得含 libc++ 符号（__ndk1/__cxa_begin_catch/_ZSt），
#    其余须为系统库（libc/libm/libdl/libandroid/libmediandk/libOpenSLES/libEGL）提供
nm -D --undefined-only libmpv.so | grep -E '__ndk1|__cxa_begin_catch|_ZSt|__gxx'
# 上面应无输出
```

APK 层面再验一遍：解开 APK 的 `lib/arm64-v8a/libmpv.so`，
大小/校验和应与 jar 内一致。

## 升级维护

自编的代价是长期维护归自己：FFmpeg/mpv 的 CVE 跟进、版本升级、
与上游 buildscripts 同步，都要自己跑全链构建 + 真机回归
（播放/字幕/硬解/均衡器/频谱）。建议节奏：

- 跟随 mpv 稳定版与对应 FFmpeg 稳定版，不追 git 主干；
- 升级时先看上游 buildscripts 的 depinfo 变化，再改本地副本；
- 补丁三件套逐个确认（上节），尤其 java_vm 路径与 hls 是否仍需跳过；
- 换产物后更新本文件的版本表与校验和，并真机回归一轮再发包。
- 目前只编 arm64。若将来发全 ABI 包，armeabi-v7a/x86/x86_64
  都要自编并各自 vendoring，维护成本 ×4，先想清楚再扩。

## 许可

产物为 LGPL：FFmpeg 侧 `--enable-version3` 即 LGPLv3，
mpv 侧 `-Dgpl=false` 即 LGPLv2.1+；新增滤镜均为 LGPL。
分发时需附许可证文本并提供对应源码获取方式——本文件记录的
版本锁定 + 上游构建脚本 + 补丁说明即满足大半，正式发布前
再把 FFmpeg/mpv 许可证文本随包附上。切勿引入
encoders-gpl flavor 的组件（libx264 等），会改变许可性质。

## 回退原库

出问题想退回上游预编译库：删掉 `haze/pubspec.yaml` 里的
`dependency_overrides` 段，`flutter pub get` 后即恢复使用
pub.dev 的 `media_kit_libs_android_video`。代价：真频谱分析图
挂不上（滤镜缺失），代码侧会自动回退纯均衡器 + 模拟律动，
不需要改 Dart 代码。vendoring 目录可留着不删，恢复时把
override 加回来即可。
