# Flutter 开发环境说明

安装日期：2026-12 · 安装方式：命令行 SDK（未装 Android Studio）· 实测四端可构建

---

## 一、能做什么

| 目标 | 状态 | 说明 |
|---|---|---|
| Android 手机/平板 | ✅ 已构建 APK | 真机调试可用（见第五节） |
| Windows 桌面 | ✅ 已构建 exe | 依赖 Visual Studio 2022（机器上已有） |
| Web（浏览器） | ✅ 已构建 | 用 Edge 代替 Chrome（已配置） |
| iOS / macOS | ⚠️ 无法在本机出包 | 需要 Mac + Xcode，代码可先写好 |

---

## 二、装了什么

| 组件 | 版本 | 位置 |
|---|---|---|
| Flutter SDK | 3.50.1 stable（Dart 3.14.0，framework `ae9b586f34`） | `D:\Dev\flutter` |
| Android SDK | platform-tools 37.0.3 · platforms/android-36 · build-tools 36.0.0 · NDK 28.2.13676358 (r28c) | `D:\Dev\android-sdk` |
| Android 命令行工具 | cmdline-tools 24.0.0 | `D:\Dev\android-sdk\cmdline-tools\latest` |
| JDK | 17.0.12（沿用机器上已有的，未新装） | `C:\Program Files\Java\jdk-17` |
| Gradle | 9.5.0（由工程 wrapper 自动下载） | `D:\Dev\gradle-home\wrapper` |
| AGP / Kotlin | 9.3.1 / 2.4.20（Flutter 3.50.1 模板默认） | 工程内 |
| Visual Studio | Community 2022 17.12.3 + Win10 SDK 10.0.22621.0（已有） | `D:\Program Files\Microsoft Visual Studio\2022\Community` |

**注意：原来机器上的 `JAVA_HOME` 指向 `jdk1.8.0_40`（且该目录已不存在），Flutter/Gradle 要求 JDK 17+，已改为 `jdk-17`。**

---

## 三、环境变量（用户级，已写入注册表）

| 变量 | 值 |
|---|---|
| `JAVA_HOME` | `C:\Program Files\Java\jdk-17` |
| `ANDROID_SDK_ROOT` / `ANDROID_HOME` | `D:\Dev\android-sdk` |
| `FLUTTER_STORAGE_BASE_URL` | `https://storage.flutter-io.cn` |
| `PUB_HOSTED_URL` | `https://pub.flutter-io.cn` |
| `PUB_CACHE` | `D:\Dev\pub-cache` |
| `GRADLE_USER_HOME` | `D:\Dev\gradle-home` |
| `CHROME_EXECUTABLE` | `C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe` |
| `PATH`（前插 3 条） | `D:\Dev\flutter\bin`；`D:\Dev\android-sdk\platform-tools`；`D:\Dev\android-sdk\cmdline-tools\latest\bin` |

**C 盘只剩 7.8 GB，所以 Pub 缓存和 Gradle 缓存都重定向到了 D 盘**，否则一两个项目就能把 C 盘写满。

⚠️ **改了环境变量后，已经打开的终端/编辑器读不到新值，必须新开一个窗口。**

---

## 四、改了哪些东西（都可还原）

1. **用户环境变量**：见上表。还原方式：在「系统属性 → 环境变量」里删掉对应项即可。
2. **Gradle 插件镜像**：新建 `D:\Dev\gradle-home\init.d\mirrors.gradle`，把 AGP/Kotlin 等插件的下载优先指向阿里云镜像。**删掉这个文件即恢复官方源**。
3. **Flutter SDK 模板**：`D:\Dev\flutter\packages\flutter_tools\templates\app\android.tmpl\gradle\wrapper\gradle-wrapper.properties.tmpl`，把 Gradle 发行包地址从 `services.gradle.org` 改为腾讯镜像。原件备份在同目录 `.dsh-orig`。
   *副作用：`flutter upgrade` 会覆盖模板，升级后新项目会重新走官方源（慢但可用）。*
4. **CHROME_EXECUTABLE**：让 Flutter 的 Web 调试用机器上已有的 Edge，避免为这个功能额外装 Chrome。

---

## 五、日常怎么用

### 先开一个新终端（关键）

```
flutter doctor          # 应该全绿
flutter --version
```

### 新建项目

```
cd D:\AI\APP
flutter create my_app
cd my_app
```

### 跑起来

```
flutter run              # 自动选设备；有手机连着就优先手机
flutter run -d windows   # 桌面窗口
flutter run -d edge      # 浏览器
flutter devices          # 看当前能看到哪些设备
```

热重载：运行中按 `r`；热重启按 `R`；退出按 `q`。

### 安卓真机调试（三步）

1. 手机「设置 → 关于手机 → 连点版本号 7 次」开发者选项；
2. 开发者选项里打开 **USB 调试**，用数据线连电脑（不是充电线，要能传数据）；
3. 手机上弹出「允许 USB 调试吗」→ 勾选「始终允许」→ 允许。

然后在终端：

```
adb devices      # 应看到一行 device，例如 XXXXXXX	device
flutter run
```

第一次连接如果 `adb devices` 显示 `unauthorized`，是没点「允许」，重新插拔一次即可。

**如果 `adb` 命令报错或行为古怪**：见第七节第 1 条——PATH 里有个全志刷机工具的旧 adb 抢在前面。Flutter 自己不受影响，但手敲 `adb` 会命中旧的。

### 出包

```
flutter build apk --debug     # 调试包，输出 build\app\outputs\flutter-apk\app-debug.apk
flutter build apk --release   # 正式包（需先配签名才能上架）
flutter build web             # 输出 build\web
flutter build windows         # 输出 build\windows\x64\runner\Release
```

---

## 六、安装时的实测验证

| 验证项 | 结果 |
|---|---|
| `flutter doctor` | **No issues found!**（Android 工具链 / VS / Web / 网络全绿） |
| `flutter build apk --debug` | ✅ 成功，101 秒，`app-debug.apk` 150.7 MB |
| `flutter build windows --debug` | ✅ 成功，29 秒，`hello_flutter.exe` 0.8 MB |
| `flutter build web` | ✅ 成功，30 秒，`build\web\index.html` |
| `adb` 解析 | ✅ 唯一指向 `D:\Dev\android-sdk\platform-tools\adb.exe`（37.0.3 / 1.0.41） |
| 许可证 | 已全部接受 |

示例工程在 `D:\AI\APP\hello_flutter`，可直接当模板用，也可以删掉。

---

## 七、已知事项

1. **旧 adb 已停用（已处理，无需再操作）**
   原来 `E:\Users\Hazemare\Downloads\Compressed\AllwinnertechPhoeniSuit\adb.exe`（全志刷机工具自带的 adb 1.0.39）排在 PATH 前面，手敲 `adb` 会命中它。已用**不需要管理员权限**的方式解决：

   - 把它改名为 `adb.exe.dsh-disabled-20261204-200010`（文件保留，随时可还原）；目录里没有 `adb.exe` 后，系统自动跳过该目录；
   - 删掉用户级 PATH 里的重复条目（备份：`D:\Dev\setup\path-backup-user-manual.txt`）。

   现在 `where adb` 只指向 `D:\Dev\android-sdk\platform-tools\adb.exe`（1.0.41 / 37.0.3），`flutter doctor` 的 "Multiple adb binaries" 告警已消失。

   ⚠️ 系统级 PATH 里**仍留着**那个全志目录（第 40 位）——它已失效（里面没有 exe 可解析），不影响任何行为。想彻底删除需要管理员权限，脚本已备好：`D:\Dev\setup\clean-adb-path.ps1`（会先备份两级 PATH 再改）。当初提权被 UAC 取消了，需要时在管理员终端里跑它即可。

   **还原旧 adb**：把 `adb.exe.dsh-disabled-20261204-200010` 改回 `adb.exe`，再用备份文件恢复用户级 PATH。

2. **镜像依赖**
   下载走的是国内镜像（Flutter 引擎、pub 包、Gradle、Maven）。如果以后换了网络环境（比如出国或换了更快的直连），可以删掉 `FLUTTER_STORAGE_BASE_URL`、`PUB_HOSTED_URL` 两个变量和 `init.d\mirrors.gradle`，回到官方源。
   实测速度对比：Flutter 官方源 0.57 MB/s vs 国内镜像 13.7 MB/s；Gradle 官方源 0.84 MB/s vs 腾讯镜像 16 MB/s。

3. **`sdkmanager` 已被官方废弃**
   cmdline-tools 24.0 的 `sdkmanager` 只剩兼容层，新命令是 `android sdk install <包名>`。用旧命令装 NDK 会报 `Package ndk not found`（Gradle 自动装 NDK 就是这么失败的），必须用新命令。

4. **在 DSH 会话里跑 Flutter 命令需要「完全权限」**
   Flutter 要写 `D:\Dev`（SDK、缓存）和工程目录，DSH 的工作区沙箱只允许写工作区，所以在会话里调用 flutter 会报权限错误。日常自己开终端不受这个限制。

5. **D:\Dev\downloads 占 1.88 GB**
   是安装包（Flutter SDK 压缩包、cmdline-tools 压缩包），已核对哈希、不再需要，可以删掉。

---

## 八、目录一览

```
D:\Dev\
├── flutter\                  Flutter SDK 3.50.1
├── android-sdk\              Android SDK（platform-tools / platforms / build-tools / ndk / cmdline-tools）
├── gradle-home\              Gradle 用户目录（wrapper 发行包、依赖缓存、init.d\mirrors.gradle）
├── pub-cache\                Dart/Flutter 包缓存
├── downloads\                安装包（可删）
└── setup\download.mjs        下载脚本（重装时复用）

D:\AI\APP\hello_flutter\      示例工程（四端已构建验证）
```
