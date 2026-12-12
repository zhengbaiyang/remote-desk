# RemoteDesk Android（Android 10+ `arm64-v8a`）支持、APK 安装与使用指南

本指南介绍如何在 **Android 10（API 29）及以上版本**的手机与平板（`arm64-v8a` 真机）上安装、配置并运行 **RemoteDesk** 原生控制端应用。

---

## 一、v1 版本定位与架构特性

| 项目 | 说明 |
| --- | --- |
| **系统与架构** | **Android 10+（`minSdk = 29`，`targetSdk = 35`）**，原生 `arm64-v8a` |
| **设备适配** | 手机（底部 `NavigationBar`）与平板/折叠屏（`>= 600dp` 自适应侧边 `NavigationRail` + 外接键鼠适配） |
| **v1 功能范围** | **纯控制端（Controller-only）**：可连接并控制运行 RemoteDesk 的 Windows、Ubuntu 与 macOS 主机（暂不包含 Android 本机被控） |
| **图形与解码** | 原生 **Kotlin + Jetpack Compose（Material 3）+ `SurfaceView`**；NDK **`AMediaCodec`** 零拷贝硬解（H.264 / HEVC / AV1）+ **`AAudio` / `Opus`** 低延迟音频 |
| **跨网组网方案** | 内置 `libeasytier_ffi.so`，采用 **EasyTier `no_tun` 用户态端口映射模式**（无需 `BIND_VPN_SERVICE` / 系统 VPN 权限） |
| **加密与存储** | 使用 `AndroidKeyStore` AES-GCM 保护敏感凭据与 Sunshine mTLS 客户端身份，应用禁用云端自动备份（`allowBackup="false"`） |

### 为什么 Android v1 采用无 `BIND_VPN_SERVICE` 的 `no_tun` 架构？

系统级 `VpnService` 会占用 Android 唯一的系统 VPN 槽位（与用户现有的梯子/企业 VPN 冲突），且需要额外的前台 VPN 服务通知与授权弹窗。

RemoteDesk Android v1 采用 **EasyTier `no_tun = true` + `[[port_forward]]`** 架构：
- EasyTier P2P 组网完全在应用进程内通过 `libeasytier_ffi.so` 运行，**不申请 `BIND_VPN_SERVICE` 权限**，也不会打断手机现有的系统 VPN；
- 发起跨网连接时，应用自动将目标主机的控制与串流端口映射至本地回环地址 `127.0.0.1`：
  - **TCP**：`47984`（Sunshine HTTPS mTLS）、`47989`（或自定义 Sunshine HTTP 端口）、`47999`（或自定义 Agent 控制通道）、`48010`（RTSP 握手）
  - **UDP**：`47998`（视频流）、`47999`（控制与 ENet）、`48000`（Opus 音频流）、`48010`（RTSP Ping）
- 同时在进入 `StreamCore` 前自动将 RTSP 会话地址重写为 `127.0.0.1`，实现与桌面端、iOS 端 100% 互通的零配置穿透体验。

```mermaid
flowchart LR
    App["RemoteDesk Android (arm64-v8a, 无 VPN 权限)"]
    UI["Jetpack Compose / SurfaceView / 触控手势引擎"]
    Core["libRemoteDesk.StreamCore.so\n(AMediaCodec + AAudio + Opus + JNI)"]
    ET["libeasytier_ffi.so\n(no_tun = true, port_forward -> 127.0.0.1)"]
    Host["远端被控主机\n(Windows / Ubuntu / macOS)"]

    UI --> Core
    Core -->|"LAN 直连 或 127.0.0.1 映射"| ET
    ET <-->|"EasyTier P2P / 中继"| Host
    Core <-.->|"局域网直连"| Host
```

---

## 二、获取与安装 APK

从 [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest)（或 GitHub Actions 构建产物 `remotedesk-android-arm64`）下载：
- `RemoteDesk-<version>-android-arm64-preview.apk`
- `RemoteDesk-<version>-android-arm64-preview.apk.sha256`

### 1. 校验文件完整性（可选）
```bash
sha256sum -c RemoteDesk-2.2.2-android-arm64-preview.apk.sha256
# macOS 可使用:
shasum -a 256 -c RemoteDesk-2.2.2-android-arm64-preview.apk.sha256
```

### 2. 手机/平板直接安装
1. 将 `RemoteDesk-<version>-android-arm64-preview.apk` 传至 Android 设备并点击打开。
2. 若系统提示「不允许安装未知应用」，前往系统弹窗或 **设置 -> 应用 -> 特殊应用权限 -> 安装未知应用**，为当前文件管理器/浏览器开启权限。
3. 点击 **安装** 即可完成（CI 构建的 APK 已签名，可直接安装运行，不会出现 `INSTALL_PARSE_FAILED_NO_CERTIFICATES`）。

### 3. 通过 ADB 安装（开发或批量部署）
```bash
adb install -r RemoteDesk-2.2.2-android-arm64-preview.apk
```

---

## 三、局域网直连与 EasyTier `no_tun` 使用说明

### 1. 登录同步账号与跨网连接（EasyTier `no_tun`）
1. 切换至 **「网络与账号」** 标签页，填写同步服务端地址（如 `https://<服务器IP>:11020`），使用账号密码登录或凭邀请码注册。
2. 首次连接自签 HTTPS 同步服务器时，应用会弹出 **TOFU TLS 证书指纹确认**，核对 SHA-256 指纹一致后点击信任即可。
3. 登录后可自动同步同一账号下的在线电脑设备：
   - **同局域网**：优先探测并走局域网直连，延迟最低。
   - **跨网络 / 公网**：自动启动内嵌 EasyTier `no_tun` 节点，并将目标主机的 Sunshine 与 Agent 端口安全映射至本地 `127.0.0.1` 后发起串流。
4. **静默配对与安全密码**：
   - 同账号设备默认通过 TCP `47999` HMAC-SHA256 通道执行 **零 PIN 静默配对**；
   - 如被控端启用了 **独立安全密码** 或需要手动配对，应用会自动弹出安全密码 / 4 位 PIN 输入框。

### 2. 手动添加局域网主机
无需登录同步账号也可直接在 **「我的设备」** 页面点击添加主机，填写局域网 IP 与端口，按需完成 4 位 PIN 配对后即可直接串流。

---

## 四、触控手势、键鼠输入与灵动胶囊操作指南

远控会话默认进入 **横屏全屏** 模式（隐藏系统状态栏与导航栏），支持随时通过胶囊菜单切换为 **竖屏模式**。

### 1. 两种指针操作模式
可在悬浮胶囊工具栏中一键切换：
- **触控板模式（Trackpad，默认推荐）**：手指滑动控制屏幕上的**虚拟鼠标指针**相对移动，适合精细点击桌面端小图标与菜单，避免手指遮挡视野。
- **直接触控模式（Direct Touch）**：手指点击位置直接映射为远端屏幕绝对坐标，适合快速点按大型按钮或滚动页面。

### 2. 触控手势对照表

| 手势操作 | 触发效果 | 说明 |
| --- | --- | --- |
| **单指轻点** | 鼠标左键点击 | 触控板模式下点击当前虚拟光标位置；直接触控模式下点击落点位置 |
| **单指双击并按住拖动** | 左键按住拖拽 | 用于拖动窗口、框选文本或拖拽滚动条 |
| **双指轻点** 或 **单指长按** | 鼠标右键点击 | 打开上下文菜单 |
| **双指上下 / 左右滑动** | 鼠标滚轮（垂直 / 水平滚动） | 浏览网页、代码或长文档 |
| **双指捏合 / 张开** | 远端画面局部缩放与平移 | 放大查看高分屏小字号细节 |

### 3. 灵动胶囊悬浮工具栏（Dynamic Capsule）
会话画面边缘提供可**拖拽移动、自动吸附侧边、闲置自动半透明**的悬浮胶囊，点击展开以下快捷功能：
- **触控模式切换**：在 **触控板** 与 **直接触控** 间即时切换
- **屏幕方向切换**：横屏 / 竖屏自由切换
- **系统输入法键盘**：调起 Android 系统软键盘，实时发送 UTF-8 文本与退格/回车按键（支持中文输入法上屏）
- **虚拟快捷键条**：可折叠展开常用组合键：`Esc`、`Tab`、`Ctrl`、`Alt`、`Shift`、`Win`、`Del`、`Ctrl+Alt+Del`、`Alt+Tab`、`Win+D`、`TaskMgr`、`Win+L`、`F1–F12`
- **画质 / 帧率 / 编码器切换**：实时调整 `1080p60` / `1080p120` / `2K60` / `省流` / 自定义码率，以及 `Auto` / `H.264` / `HEVC` / `AV1` 编码与锐化强度
- **音频静音 & HUD 监控**：开关远端声音，开启/关闭实时 FPS、码率、解码耗时与 RTT 延迟浮层
- **双向剪贴板同步**：一键推送本机剪贴板文本至远端，或拉取远端剪贴板（内置 SHA-256 防回环去重）
- **物理防窥黑屏 & 远程电源**：一键开关被控端物理防窥黑幕，或发起二次确认的远程锁屏 / 重启 / 关机
- **断开连接**：安全结束当前串流会话并恢复屏幕方向

### 4. 外接实体键盘与鼠标
连接蓝牙键鼠或 USB-C 扩展坞键鼠时：
- 外接键盘按键通过 `AndroidKeyMapper` 直接映射为标准 Windows VK 键码与修饰键发送至被控端；
- 支持外接鼠标移动、点击与滚轮操控远端桌面。

---

## 五、从源码编译 APK（Linux / macOS）

### 环境要求
- **JDK 17**
- **Gradle 8.11.1**（或带 `gradle-wrapper.jar` 的 `./gradlew`）
- **Android SDK**：`platforms;android-35`、`build-tools;35.0.0`、`ndk;27.2.12479018`、`cmake;3.22.1`
- **Rust 工具链**：`rustup target add aarch64-linux-android`
- **Protobuf 编译器**：`protobuf-compiler`（`protoc`，供 `easytier-proto` 编译使用）

### 一键构建与打包命令
在仓库根目录运行：
```bash
# 全量构建：拉取 third_party 依赖 + 编译 libeasytier_ffi.so + 运行单测 + 编译 CMake StreamCore + 打包 APK
bash packaging/android/build_android_apk.sh
```

常用构建参数：
- `--version <ver>`：指定输出版本号（默认自动读取 `src/RemoteDesk/RemoteDesk.csproj`）
- `--skip-deps`：跳过 `native/fetch_deps.sh`（复用已下载的 `third_party/moonlight-common-c` 与 `third_party/opus`）
- `--skip-easytier`：跳过 `native/build_easytier_android.sh`（直接复用 `src/RemoteDesk.Android/app/src/main/jniLibs/arm64-v8a/libeasytier_ffi.so`）
- `--skip-tests`：跳过 `testDebugUnitTest` JVM 单元测试
- `--output-dir <dir>`：指定输出目录（默认 `dist/android`）

### Release 正式签名（可选）
默认情况下，未配置正式签名环境变量时 `assembleRelease` 会自动回退到 Gradle `debug` keystore 签名，保证产物可直接安装调试。如需使用正式发布证书签名，请设置以下环境变量后再运行打包脚本：
```bash
export ANDROID_KEYSTORE_PATH="/path/to/release.keystore"
export ANDROID_KEYSTORE_PASSWORD="your_store_password"
export ANDROID_KEY_ALIAS="your_key_alias"
export ANDROID_KEY_PASSWORD="your_key_password"   # 可选，默认同 ANDROID_KEYSTORE_PASSWORD
bash packaging/android/build_android_apk.sh
```

打包脚本会自动执行以下门禁校验：
1. 运行 `testDebugUnitTest` 验证核心协议与按键/路由单元测试；
2. 校验 APK 内包含 `lib/arm64-v8a/libRemoteDesk.StreamCore.so` 与 `lib/arm64-v8a/libeasytier_ffi.so`；
3. 若环境存在 `apksigner`，自动执行 `apksigner verify --print-certs` 校验签名有效性；
4. 输出 `dist/android/RemoteDesk-<version>-android-arm64-preview.apk`、`*.apk.sha256` 与 `SHA256SUMS.txt`。

---

## 六、常见问题排查（Troubleshooting）

### 1. 安装提示「解析软件包时出现问题」或安装失败
- 请确认设备系统为 **Android 10（API 29）及以上** 且 CPU 架构为 **`arm64-v8a`**（不支持纯 32 位 `armeabi-v7a` 设备）；
- 校验 `.apk` 文件的 SHA-256 是否与 `.apk.sha256` 一致，排除下载不完整。

### 2. 局域网无法发现主机或直连超时
- 确认手机与被控端处于同一局域网子网且未开启路由器 AP 隔离；
- 确认被控端防火墙已放行 `47984–47990/tcp`、`47999/tcp`、`47998–48000/udp`、`48010/tcp+udp`。

### 3. 跨网连接时应用提示 EasyTier `no_tun` 初始化失败或卡在连接阶段
- 在 **「网络与账号」** 页面检查当前账号登录状态与 EasyTier 节点列表是否显示在线；
- 若使用非官方编译包，请确认安装包内包含 `lib/arm64-v8a/libeasytier_ffi.so`。

### 4. 部分设备出现画面卡顿或绿色花屏
- 在胶囊菜单的 **画质与编码** 面板中尝试将编码器从 `Auto` 切换为 `HEVC` 或 `H.264`，或适当降低码率与帧率。
