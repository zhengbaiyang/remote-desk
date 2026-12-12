# RemoteDesk iOS（iPhone & iPad `arm64`）支持、自签名安装与使用指南

本指南介绍如何在 **iOS 16.0 / iPadOS 16.0 及以上版本**（`arm64` 真机，同时适配 **iPhone 与 iPad**）上安装、配置并运行 **RemoteDesk** 原生控制端应用。

---

## 一、v1 版本定位与架构特性

| 项目 | 说明 |
| --- | --- |
| **系统与架构** | **iOS 16.0+ / iPadOS 16.0+**，原生 `arm64` Mach-O |
| **设备支持** | iPhone（竖屏/横屏）与 iPad（横屏分栏 `NavigationSplitView` + 外接键鼠/触控板适配） |
| **v1 功能范围** | **纯控制端（Controller-only）**：可连接并控制运行 RemoteDesk 的 Windows、Ubuntu 与 macOS 主机（暂不包含 iOS 本机被控） |
| **图形与解码** | 原生 **SwiftUI + UIKit + Metal (`MTKView`) + FidelityFX CAS 锐化**；**VideoToolbox**（H.264 / HEVC，iOS 17+ 设备自动探测 AV1 硬解）+ **CoreAudio / Opus** 低延迟音频 |
| **跨网组网方案** | 静态链接 `libeasytier_ffi.a`，采用 **EasyTier `no_tun` 用户态端口映射模式**（无需 `NetworkExtension` / VPN 权限） |
| **分发形态** | **未签名 `.ipa`（Unsigned IPA）**：完美兼容个人免费 Apple ID 自签（AltStore / SideStore / Sideloadly）与 TrollStore 永久安装 |

### 为什么 v1 采用无 `NetworkExtension` 的 `no_tun` 架构？

iOS 系统级虚拟网卡（`NEPacketTunnelProvider`）属于受限能力，必须拥有**付费 Apple Developer 账号（$99/年）**签发的 NetworkExtension Entitlement，个人免费 Apple ID 无法签名，且会导致 AltStore / SideStore / Sideloadly 安装失败。

因此，RemoteDesk iOS v1 在底层采用 **EasyTier `no_tun = true` + `[[port_forward]]`**：
- EasyTier P2P 组网完全在 App 进程内通过 `libeasytier_ffi.a` 运行，不申请任何 VPN / NetworkExtension 权限；
- 发起跨网连接时，应用自动将目标主机的控制与串流端口映射至本地回环地址 `127.0.0.1`：
  - **TCP**：`47984`（HTTPS 配对/API）、`47989`（或自定义 Sunshine 端口）、`47999`（或自定义 Agent 控制通道）、`48010`（RTSP 握手）
  - **UDP**：`47998`（视频流）、`47999`（控制与 ENet）、`48000`（音频流）、`48010`（RTSP Ping）
- 同时在进入 `StreamCore` 前自动将 RTSP 会话地址重写为 `127.0.0.1`，实现与桌面端 100% 互通的零配置穿透体验。

```mermaid
flowchart LR
    App["RemoteDesk iOS (arm64, 无 NetworkExtension)"]
    UI["SwiftUI / Metal CAS / 触控手势引擎"]
    Core["libRemoteDesk.StreamCore.a\n(VideoToolbox + CoreAudio + Opus)"]
    ET["libeasytier_ffi.a\n(no_tun = true, port_forward -> 127.0.0.1)"]
    Host["远端被控主机\n(Windows / Ubuntu / macOS)"]

    UI --> Core
    Core -->|"LAN 直连 或 127.0.0.1 映射"| ET
    ET <-->|"EasyTier P2P / 中继"| Host
    Core <-.->|"局域网直连"| Host
```

---

## 二、获取与安装未签名 `.ipa`

从 [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest)（或 GitHub Actions 构建产物 `remotedesk-ios-unsigned`）下载：
- `RemoteDesk-<version>-ios-arm64-unsigned.ipa`
- `RemoteDesk-<version>-ios-arm64-unsigned.ipa.sha256`

可选在 macOS / Linux 验证文件完整性：
```bash
shasum -a 256 -c RemoteDesk-2.2.2-ios-arm64-unsigned.ipa.sha256
```

### 方式 1：AltStore（推荐，支持免费 Apple ID + Wi-Fi 自动续签）

1. 在电脑（macOS 或 Windows）安装并启动 **AltServer**，手机/iPad 安装 **AltStore**。
2. 将 `RemoteDesk-<version>-ios-arm64-unsigned.ipa` 传至 iPhone / iPad 的「文件」App（AirDrop / iCloud / USB）。
3. 在设备上打开 **AltStore** -> **My Apps** -> 左上角 **`+`** -> 选择下载好的 `.ipa` 文件。
4. 如提示是否保留 Extensions，直接继续即可（RemoteDesk iOS 不包含 `.appex` 扩展，仅占用 1 个免费 Apple ID 应用名额）。
5. **7 天续签**：与电脑处于同一局域网并开启 AltServer 时，可在 AltStore 中一键刷新，或由系统自动后台续签。

### 方式 2：SideStore（无需电脑独立刷新）

1. 按 SideStore 官方指引完成首次电脑端配置与配对文件导入，并连接 SideStore 内置 WireGuard 回路。
2. 将 `.ipa` 导入 iPhone / iPad「文件」App，在 **SideStore** -> **My Apps** -> **`+`** 中选择安装。
3. 后续每 7 天可直接在设备端（任意 Wi-Fi 下）完成自签续期，无需连接电脑。

### 方式 3：Sideloadly（macOS / Windows 一键线刷或 Wi-Fi 传输）

1. 在 macOS 或 Windows 安装并打开 **Sideloadly**，通过 USB 连接 iPhone / iPad。
2. 将 `RemoteDesk-<version>-ios-arm64-unsigned.ipa` 拖入 Sideloadly 窗口，输入 Apple ID，点击 **Start**。
3. 等待签名与安装完成。

### 方式 4：TrollStore（支持系统的设备上永久免签，无 7 天限制）

> 适用于兼容 TrollStore 的设备与系统版本（如 iOS 14.0 – 16.6.1 / 17.0 部分版本）。

1. 将 `RemoteDesk-<version>-ios-arm64-unsigned.ipa` 分享至 **TrollStore**（或直接用 TrollStore 打开）。
2. 点击 **Install**，即可永久安装并立即运行，**无 7 天过期限制**，也无需信任企业/个人证书。

### 首次安装后的系统信任与开发者模式设置（非 TrollStore 用户必看）

使用免费 Apple ID 通过 AltStore / SideStore / Sideloadly 安装后，首次启动前请依次确认：
1. **信任开发者证书**：打开 **设置 -> 通用 -> VPN 与设备管理**，点击您的 Apple ID 开发者条目 -> **信任**。
2. **开启开发者模式（iOS 16+ 要求）**：打开 **设置 -> 隐私与安全性 -> 开发者模式** -> 开启并按提示重启设备，重启后点击 **打开**。

---

## 三、局域网直连与 EasyTier `no_tun` 使用说明

### 1. 本地网络权限授权
首次扫描局域网主机或发起直连时，系统会弹出「RemoteDesk 想查找并连接到本地网络上的设备」提示，请务必选择 **允许**（对应 `NSLocalNetworkUsageDescription`）。如误点拒绝，可在 **设置 -> 隐私与安全性 -> 本地网络** 中重新开启 `RemoteDesk`。

### 2. 登录同步账号与跨网连接（EasyTier `no_tun`）
1. 切换至 **「网络与账号」** 标签页，填写阿里云同步服务端地址（如 `https://<服务器IP>:11020`），登录或使用邀请码注册账号。
2. 首次连接私有 HTTPS 同步服务器时，应用会弹出 **TOFU TLS 证书指纹确认**，核对一致后信任即可。
3. 登录后可自动同步同一账号下的在线电脑设备：
   - **同局域网**：优先走局域网直连，延迟最低。
   - **跨网络 / 公网**：自动启动内嵌 EasyTier `no_tun` 节点，并将目标主机的 Sunshine 与 Agent 端口安全映射至本地 `127.0.0.1` 后发起串流。
4. **静默配对与安全密码**：
   - 同账号设备默认通过 TCP `47999` HMAC-SHA256 通道执行 **零 PIN 静默配对**；
   - 如被控端启用了 **独立安全密码** 或需要手动配对，应用会自动弹出安全密码 / 4 位 PIN 输入框。

### 3. 手动添加局域网主机
无需登录同步账号也可直接在 **「我的设备」** 页面点击添加主机，填写局域网 IP 与端口，按需完成 4 位 PIN 配对后即可直接串流。

---

## 四、触控手势、键鼠输入与悬浮胶囊操作指南

远控会话默认进入 **横屏全屏** 模式，支持随时通过工具栏切换为 **竖屏模式**。

### 1. 两种指针操作模式
可在悬浮胶囊工具栏中一键切换：
- **触控板模式（Trackpad，默认推荐）**：手指滑动控制屏幕上的**虚拟鼠标指针**相对移动，适合精细点击 Windows/macOS 小图标与菜单，不遮挡视野。
- **直接触控模式（Direct Touch）**：手指点击位置直接映射为远端屏幕绝对坐标，适合快速点按大型控件。

### 2. 触控手势对照表

| 手势操作 | 触发效果 | 说明 |
| --- | --- | --- |
| **单指轻点** | 鼠标左键点击 | 触控板模式下点击当前虚拟光标位置；直接触控模式下点击落点位置 |
| **单指双击并按住拖动** | 左键按住拖拽 | 用于拖动窗口、框选文本或滑动滚动条 |
| **双指轻点** 或 **单指长按** | 鼠标右键点击 | 打开上下文菜单 |
| **双指上下 / 左右滑动** | 鼠标滚轮（垂直 / 水平滚动） | 浏览网页、代码或长文档 |
| **双指捏合 / 张开** | 远端画面局部缩放与平移 | 放大查看小字号界面细节，再次双指捏合复位 |

### 3. 灵动胶囊悬浮工具栏（Dynamic Capsule）
会话画面边缘提供可**拖拽移动、自动吸附侧边、闲置自动半透明**的悬浮胶囊，点击展开以下快捷功能：

- **触控模式切换**：在 **触控板** 与 **直接触控** 间即时切换
- **屏幕方向切换**：横屏 / 竖屏自由切换
- **系统输入法键盘**：调起 iOS 系统软键盘，实时发送 UTF-8 文本与退格/回车按键（支持中文输入法上屏）
- **虚拟快捷键条**：可折叠展开常用组合键：`Esc`、`Tab`、`Ctrl`、`Alt`、`Win`、`Del`、`Ctrl+Alt+Del`、`Alt+Tab`、`Win+D`、`F1–F12`
- **画质 / 帧率 / 编码器切换**：实时调整 `1080p60` / `1080p120` / `2K60` / `省流` / 自定义码率，以及 `Auto` / `H.264` / `HEVC` / `AV1` 编码与 Metal CAS 锐化强度
- **音频静音 & HUD 监控**：开关远端声音，开启/关闭实时 FPS、码率、解码耗时与 RTT 延迟浮层
- **双向剪贴板同步**：一键推送本机 `UIPasteboard` 文本至远端，或拉取远端剪贴板
- **物理防窥黑屏 & 远程电源**：一键开关被控端物理防窥黑幕，或发起二次确认的远程锁屏 / 重启 / 关机
- **断开连接**：安全结束当前串流会话并恢复屏幕方向

### 4. 外接实体键盘与 iPad 妙控键盘 / 鼠标
应用已声明 `UIApplicationSupportsIndirectInputEvents`，连接蓝牙键盘或 iPad 妙控键盘/触控板时：
- 外接键盘按键通过 `IOSKeyMapper` 直接映射为标准 Windows VK 键码与修饰键发送至被控端；
- 外接鼠标/触控板指针移动、点击与滚轮可直接操控远端桌面。

---

## 五、从源码编译未签名 `.ipa`（macOS 环境）

在 **macOS 15 + Xcode 16+** 及 Rust 工具链（`rustup target add aarch64-apple-ios`）环境下，可在仓库根目录一键编译并打包未签名 `.ipa`：

```bash
# 1. 验证 Xcode 工程生成器（可选，支持 Windows/Linux/macOS 无损干跑校验）
python3 -m py_compile packaging/ios/generate_xcodeproj.py
python3 packaging/ios/generate_xcodeproj.py --dry-run

# 2. 编译 iphoneos arm64 原生静态库、生成 RemoteDeskIOS.xcodeproj 并打包 .ipa
bash packaging/ios/build_ios_unsigned_ipa.sh
```

常用构建参数：
- `--skip-native`：跳过编译 `libRemoteDesk.StreamCore.a` 与 `libeasytier_ffi.a`，直接复用 `native/out/ios-arm64/` 下已有静态库
- `--version <ver>`：指定输出版本号（默认自动读取 `src/RemoteDesk/RemoteDesk.csproj`）
- `--bundle-id <id>`：覆盖默认 Bundle ID（默认 `com.remotedesk.ios`）
- `--output-dir <dir>`：指定 `.ipa` 与 `.sha256` 输出目录（默认 `dist/ios`）

打包脚本会自动执行以下门禁校验：
1. `lipo -info` 验证 `RemoteDesk` 可执行文件及静态库包含 `arm64` 切片；
2. `nm -gU` 验证所有 `rd_*`（StreamCore）与 `easytier-ffi` C ABI 符号均已导出至主可执行文件（保证运行时 `dlopen(nil, RTLD_NOW)` / `dlsym` 正常解析）；
3. `plutil -lint` 验证 `Info.plist` 合法性；
4. 校验打包产物中 **零 `.appex` 扩展**、**零 `NetworkExtension` 声明**；
5. 生成 `dist/ios/RemoteDesk-<version>-ios-arm64-unsigned.ipa`、`*.ipa.sha256` 与 `SHA256SUMS.txt`。

---

## 六、常见问题排查（Troubleshooting）

### 1. 打开 App 提示「未受信任的开发者」或「需要启用开发者模式」
- 非 TrollStore 安装方式请先前往 **设置 -> 通用 -> VPN 与设备管理** 信任对应的 Apple ID，并在 **设置 -> 隐私与安全性 -> 开发者模式** 中启用开发者模式。

### 2. 局域网无法发现主机或直连超时
- 确认已授予 **设置 -> 隐私与安全性 -> 本地网络 -> RemoteDesk** 权限；
- 确认 iPhone/iPad 与被控端处于同一子网，且被控端已放行 `47984–47990/tcp`、`47999/tcp`、`47998–48000/udp`、`48010/tcp+udp`。

### 3. 7 天后点击 App 闪退或提示「App 不再可用」
- 免费 Apple ID 自签名的有效期为 7 天。请通过 AltStore / SideStore 刷新应用，或使用 Sideloadly 重新签名覆盖安装（本地配置与设备记录会保留）。
