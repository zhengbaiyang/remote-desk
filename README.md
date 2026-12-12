<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-zh-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/hero-zh-light.svg" />
    <img src="docs/images/hero-zh-light.svg" alt="RemoteDesk 2.2 — 五端一体化零配置高刷远程桌面平台" width="100%" />
  </picture>
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <strong>面向 Windows、macOS、Ubuntu、iOS 与 Android 的五端原生高刷远程桌面一体化平台</strong><br />
  <sub>自研零拷贝硬解内核 · iOS Liquid Glass 与 Android Material 3 原生触控 · 阿里云邀请码云同步 · EasyTier P2P 与移动端免 VPN <code>no_tun</code> 跨网直连</sub>
</p>

<p align="center">
  <a href="https://github.com/zhengbaiyang/remote-desk/releases/latest">
    <img src="https://img.shields.io/badge/Release-v2.2.2-0ea5e9?labelColor=203445&style=flat-square" alt="Latest Release v2.2.2" />
  </a>
  <img src="https://img.shields.io/badge/Windows-10%2F11%20x64-0284c7?labelColor=203445&style=flat-square&logo=windows&logoColor=white" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/macOS-13%2B%20Universal2-38bdf8?labelColor=203445&style=flat-square&logo=apple&logoColor=white" alt="macOS 13+ Universal2" />
  <img src="https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04-E95420?labelColor=203445&style=flat-square&logo=ubuntu&logoColor=white" alt="Ubuntu 22.04 / 24.04 / 26.04 LTS" />
  <img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16%2B%20arm64-06b6d4?labelColor=203445&style=flat-square&logo=apple&logoColor=white" alt="iOS / iPadOS 16+ arm64" />
  <img src="https://img.shields.io/badge/Android-10%2B%20arm64-10b981?labelColor=203445&style=flat-square&logo=android&logoColor=white" alt="Android 10+ arm64" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-GPL--3.0-14b8a6?labelColor=203445&style=flat-square" alt="GPL-3.0 License" />
  </a>
</p>

<p align="center">
  <a href="#v22-重磅更新"><strong>v2.2 重磅更新</strong></a> ·
  <a href="#全平台支持矩阵"><strong>全平台矩阵</strong></a> ·
  <a href="#核心能力"><strong>核心能力</strong></a> ·
  <a href="#界面预览"><strong>界面预览</strong></a> ·
  <a href="#系统架构"><strong>系统架构</strong></a> ·
  <a href="#快速上手与全平台下载"><strong>下载与上手</strong></a> ·
  <a href="#快捷键与触控手势"><strong>快捷键与手势</strong></a> ·
  <a href="docs/aliyun-server-guide.md"><strong>阿里云自建指南</strong></a> ·
  <a href="#从源码构建"><strong>从源码构建</strong></a>
</p>

<p align="center">
  <img src="docs/images/remotedesk-demo.gif" alt="RemoteDesk 2.2 全平台高刷控屏与跨网组网演示" width="920" />
  <br />
  <sub>内置原生 StreamCore 零拷贝硬解 · 五端账号云同步与 EasyTier 跨网直连 · 桌面与移动端一体化高刷远控体验</sub>
</p>

---

## v2.2 重磅更新

> [!IMPORTANT]
> **RemoteDesk 2.2（最新构建 `v2.2.2`）** 正式迈入桌面 + 移动五端原生时代，完整覆盖 **Windows / macOS / Ubuntu / iOS / Android**，并完成多项底层工程硬化：
>
> - **iOS / iPadOS 16+ 原生控制端**：采用 **SwiftUI + iOS 26/27 原生 Liquid Glass 液态玻璃质感**，打通 **零拷贝 NV12 VideoToolbox → Metal（CAS 锐化）** 硬解渲染管线；横屏 **Dynamic Capsule 灵动胶囊** 支持 **触控板 / 直接触控双模式 + 三指平移**；内置 **EasyTier `no_tun` 免 VPN 跨网直连**（不依赖 `NetworkExtension` 权限），分发 **未签名 `.ipa`**（兼容 AltStore / SideStore / Sideloadly / TrollStore）。
> - **Android 10+ 原生控制端（前瞻测试版）**：基于 **Kotlin + Jetpack Compose（Material 3 自适应手机与平板）**、NDK **`AMediaCodec` 零拷贝硬解** + **`AAudio` / `Opus`** 低延迟音频；内置 **EasyTier `no_tun` 端口转发**不抢占系统 VPN 槽位，**CI 已签名 APK** 下载即装。
> - **macOS 13+ Universal2 原生版 & Ubuntu 22.04 / 24.04 / 26.04 LTS 自包含 `.deb`**：macOS 原生 `arm64 + x86_64` 双架构（SwiftUI + Metal + VideoToolbox + `launchd` 守护），Ubuntu 无需预装 .NET Runtime，一键部署桌面 GUI 与 `systemd` 守护。
> - **`v2.2.2` 远控体验更新**。默认保留被控端分辨率和刷新率。Windows 修复防窥遮罩拦截点击，改进键盘焦点、快速拖动和画面解码，新增窗口及全屏「刷新」按钮。建议两端同时更新。
> - **`v2.2.1` 底层工程硬化**：
>   - **StreamCore 稳定性**：消除音视频线程退出死锁并保证 `moonlight-common-c` 可靠销毁；
>   - **三端可靠性加固**：Windows / macOS / Ubuntu 三端持久化分辨率自动还原（Display Restore）、会话超时看门狗与控制态租约自愈；
>   - **跨网与移动端热修复**：强化 EasyTier WebSocket (`ws://:11011`) 备用中继与移动端 `no_tun` 本地端口转发热修复；
>   - **同步服务端增强**：TLS 握手移至工作线程并增加超时保护，同时自动过滤纯控制端移动设备，避免误展示为可被控主机。

---

## 全平台支持矩阵

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ecosystem-zh-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ecosystem-zh-light.svg" />
    <img src="docs/images/ecosystem-zh-light.svg" alt="RemoteDesk 2.2 五端生态拓扑与全平台支持矩阵" width="100%" />
  </picture>
</p>

| 平台 | 角色定位 | 最低系统与架构 | 图形渲染与编解码栈 | 跨网组网模式 | 安装包与使用指南 |
| --- | --- | --- | --- | --- | --- |
| **Windows** | 控制端 + 被控端 | Windows 10 / 11 (`x64`) | WPF + D3D11VA / DXGI + WASAPI / Opus | `RemoteDeskAgent` (`LocalSystem`) + EasyTier Wintun | [Windows 安装包](https://github.com/zhengbaiyang/remote-desk/releases/latest/download/RemoteDesk.Windows-win-Setup.exe) |
| **macOS** | 控制端 + 被控端 | macOS 13.0+ (`Universal2: arm64 + x86_64`) | SwiftUI + Metal (`MTKView` CAS) + VideoToolbox + CoreAudio | `launchd` (`com.remotedesk.agent`) + EasyTier `utun` | [Universal2 `.dmg`](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [macOS 指南](docs/macos-support-guide.md) |
| **Ubuntu** | 控制端 + 被控端 | Ubuntu 22.04 / 24.04 / 26.04 LTS (`x86_64`) | Avalonia + VA-API / CUDA / FFmpeg + PulseAudio / PipeWire | `systemd` (`remotedesk-agent`) + EasyTier TUN | [`.deb` 安装包](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Ubuntu 指南](docs/ubuntu-support-guide.md) |
| **iOS / iPadOS** | 纯控制端 | iOS / iPadOS 16.0+ (`arm64`) | SwiftUI (Liquid Glass) + Metal 零拷贝 NV12 CAS + VideoToolbox + CoreAudio | 内置 `libeasytier_ffi.a` (`no_tun` 免 VPN 端口映射) | [未签名 `.ipa`](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [iOS 指南](docs/ios-support-guide.md) |
| **Android**（测试版） | 纯控制端 | Android 10+ (`API 29+`, `arm64-v8a`) | Jetpack Compose (Material 3) + `SurfaceView` + NDK `AMediaCodec` + `AAudio` | 内置 `libeasytier_ffi.so` (`no_tun` 不占系统 VPN 槽位) | [已签名 `.apk`](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Android 指南](docs/android-support-guide.md) |

---

## 为什么选择 RemoteDesk 2.2？

| 对比维度 | 传统组合方案（手动 Moonlight + RustDesk） | RemoteDesk 2.2 五端一体化平台 |
| --- | --- | --- |
| **控屏内核与集成度** | 仅作为外部启动器，另弹窗打开第三方软件，无移动端统一内核 | **内置原生 `StreamCore` 硬解内核**（Windows D3D11VA / Apple VideoToolbox + Metal / Linux VA-API / Android `AMediaCodec`），连接、解码与键鼠全在主程序内完成 |
| **交互与多端体验** | Moonlight 默认全屏锁鼠，日常办公易迷失焦点 | **窗口 / 全屏随时切换 + 灵动胶囊（Dynamic Capsule）**：桌面「办公自由 / 游戏锁鼠」双模式，移动端「触控板 / 直接触控 / 三指平移」 |
| **组网、VPN 与配对** | 手输 IP/ID/密钥，需开浏览器输 PIN，移动端易与现有 VPN 冲突 | **账号云同步 + 免配置组网**：邀请码隔离防蹭网，桌面守护服务自动托管虚拟网卡，移动端 `no_tun` 免 VPN 跨网，零 PIN 静默配对 |
| **协同办公与隐私** | 传文件、剪贴板、分辨率与物理防窥割裂分散 | **内网安全通道一体集成**：双向剪贴板、200 MB 流式快传、三端持久化分辨率自动还原与 Windows/macOS 物理防窥黑屏 |

---

## 核心能力

### 1. 原生高刷串流内核（`StreamCore`）
- 基于 `moonlight-common-c` 深度集成五端原生硬件加速管线：Windows D3D11VA + CNG（`bcrypt`）、macOS / iOS **零拷贝 NV12 VideoToolbox → Metal (`MTKView` CAS 锐化)** + CommonCrypto、Ubuntu **VA-API / CUDA**（自动回退多线程 FFmpeg）+ PulseAudio/PipeWire、Android NDK **`AMediaCodec`** + **`AAudio` / `Opus`**。
- 支持 **1080p120**、**2K60**、省流及自定义分辨率/帧率/码率（5–150 Mbps），会话内调节画质后自动平滑重连；`v2.2.1` 彻底消除音视频退出死锁并保证 Moonlight 底层会话可靠销毁。

### 2. 桌面与移动端美学体验
- **桌面端**：Windows 提供柔和浅色与 macOS 石墨深色主题一键切换，支持 Windows 11 通透 **Mica 侧栏**与原生微动效；macOS 原生 **SwiftUI + AppKit + 毛玻璃侧栏**；Ubuntu 提供自包含 **Avalonia** 桌面客户端与无桌面 CLI。默认以可缩放窗口（`1280×760`）打开，随时按 `F11` 切换无边框全屏。
- **移动端**：iOS / iPadOS 采用 **SwiftUI + iOS 26/27 原生 Liquid Glass 液态玻璃质感** 与 iPad 横屏分栏 / 妙控键鼠适配；Android 采用 **Jetpack Compose（Material 3 自适应手机与平板）**；横屏均内置可自由拖拽吸附的 **Dynamic Capsule 灵动胶囊**，一键切换触控板 / 直接触控、三指平移、系统中文输入法、快捷热键与实时性能 HUD。

### 3. 协同办公、分辨率自愈与物理防窥
- **双向剪贴板**：支持文本（≤ 1 MB）与 PNG 截图（≤ 8 MB，桌面端）双向实时同步，内置 SHA-256 去重与防回环机制。
- **高速文件快传**：桌面端将文件拖入控屏窗口或点击「传文件」，经账号 HMAC-SHA256 签名通道流式发送至被控端 `Downloads\RemoteDesk`（单文件上限 200 MB，全量 SHA-256 校验与重名自动编号）。
- **保留被控端显示设置**。默认只调整串流画质，保留被控端的分辨率和刷新率。升级后如需自动匹配，请在画质设置中重新开启，断开时会尝试恢复原设置。
- **Windows 会话刷新**。窗口和全屏工具栏的「刷新」会释放卡住的按键和鼠标按钮、请求新画面并同步会话状态。新版 Windows 被控端还会返回实际防窥状态。
- **物理防窥黑屏与远程电源**：Windows（`WDA_EXCLUDEFROMCAPTURE`）与 macOS（`NSWindow.sharingType = .none`）支持被控端物理屏幕全黑防窥而远控画面完全清晰（被控端本地按 `Ctrl+Alt+End` 紧急退出）；支持远程锁屏、二次确认重启与关机。

### 4. 零配置云同步与跨网组网
- 配套零依赖 Python 同步后端（[`server/sync/`](server/sync/)，Docker 内存上限仅 128 MB）与 **邀请码注册机制**，为每个账号生成独立隔离的 EasyTier 虚拟子网名称、密钥与固定虚拟 IPv4（`10.126.126.2..254`），中继白名单彻底防蹭网；服务端 TLS 握手独立运行于工作线程并具备超时保护，同时自动过滤纯控制端移动设备。
- 桌面端通过轻量系统守护服务（Windows `RemoteDeskAgent` / macOS `launchd` / Ubuntu `systemd`）永久托管 EasyTier 虚拟网卡与 Sunshine 被控进程，支持开机未登录/锁屏在线、远程点击 UAC 与零 PIN 静默配对（可选被控端独立安全密码）。
- 移动端内置 **EasyTier `no_tun`** 用户态端口转发，将目标主机流量自动映射至 `127.0.0.1` 并重写 RTSP 地址，**无需 iOS `NetworkExtension` 或 Android `BIND_VPN_SERVICE`**，不抢占设备原有 VPN 槽位，且支持 EasyTier WebSocket（`ws://:11011`）备用通道应对严格校园网。

---

## 界面预览

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/desktop.png" alt="RemoteDesk 桌面端主界面" /><br />
      <sub><strong>桌面控制端（柔和浅色模式）</strong><br />一体收纳账号云同步设备、手动局域网主机与高清连接入口</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/ios-preview.png" alt="RemoteDesk iOS 液态玻璃原生控制端" /><br />
      <sub><strong>iOS / iPadOS 原生控制端（Liquid Glass 质感）</strong><br />零拷贝 Metal 渲染、横屏灵动胶囊与触控板 / 直接触控双模式</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/network.png" alt="账号云同步与 EasyTier 跨网节点拓扑" /><br />
      <sub><strong>账号云同步与 EasyTier P2P 跨网节点</strong><br />登录后自动分配隔离虚拟子网与固定 IP，直连 / 中继延迟一目了然</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/host.png" alt="本机被控、守护服务与防窥协同中心" /><br />
      <sub><strong>本机被控中心与守护协同通道（石墨深色模式）</strong><br />系统级守护服务状态、Sunshine 高刷托管、独立安全密码与硬件编码器识别</sub>
    </td>
  </tr>
</table>

---

## 系统架构

```mermaid
flowchart LR
    subgraph Controllers["控制端（桌面 + 移动）"]
        Desktop["桌面控制端 (Windows / macOS / Ubuntu)\nStreamCore 硬解 · 办公/游戏双模式"]
        Mobile["移动控制端 (iOS 16+ / Android 10+)\nLiquid Glass / Material 3 · no_tun -> 127.0.0.1"]
    end

    Sync["阿里云账号与设备同步服务 (server/sync)\nHTTPS 11020 · 邀请码鉴权 · TLS TOFU"]

    subgraph Mesh["虚拟局域网传输层 (10.126.126.0/24)"]
        ET["EasyTier P2P 直连 / 私有中继\nTCP+UDP 11010 · WS 11011 · 移动端 no_tun"]
    end

    subgraph Hosts["受控主机（Windows / macOS / Ubuntu）"]
        Agent["跨平台守护服务 (Agent / launchd / systemd)\nTCP 47999 HMAC · 静默配对 · 租约自愈"]
        SS["Sunshine 高刷被控端\nNVENC / QSV / AMF / VideoToolbox · HTTPS 47984 / HTTP 47989"]
        Bridge["SessionBridge 交互桥\n剪贴板 · Display Restore · 防窥黑屏"]
    end

    Desktop <-->|"登录 / 心跳同步"| Sync
    Mobile <-->|"登录 / 拉取可被控主机"| Sync
    Hosts <-->|"后台心跳上报 · 固定虚拟 IP"| Sync

    Desktop <==>|"高刷音视频 / 键鼠流"| ET
    Mobile <==>|"127.0.0.1 端口转发映射"| ET
    ET <==>|"RTSP 48010 · UDP 47998/48000"| SS
    Desktop <-->|"零 PIN 配对 / 文件快传 / 协同指令"| ET
    Mobile <-->|"零 PIN 配对 / 剪贴板 / 防窥电源"| ET
    ET <-->|"HMAC-SHA256"| Agent
    Agent <-->|"IPC / 命名管道"| Bridge
    Agent --- SS
```

更多底层协议、静默配对、Display Restore 与移动端 `no_tun` 架构细节，请参考 [v2.0 架构设计文档](docs/v2-architecture.md) 与 [移动端架构设计文档](docs/mobile-architecture.md)。

---

## 快速上手与全平台下载

### 全平台安装包（`v2.2.2`）

| 平台 | 最新版本发行文件 | 下载与文档入口 | 说明 |
| --- | --- | --- | --- |
| **Windows x64** | `RemoteDesk.Windows-win-Setup.exe` | [直接下载](https://github.com/zhengbaiyang/remote-desk/releases/latest/download/RemoteDesk.Windows-win-Setup.exe) | Velopack 一键安装包，含 `RemoteDeskAgent` 守护与 D3D11VA 硬解内核 |
| **macOS Universal2** | `RemoteDesk-2.2.2-macos-universal.dmg` | [Releases 下载](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [macOS 指南](docs/macos-support-guide.md) | 原生 `arm64 + x86_64` 通用镜像（含 `.zip` 与 `.sha256`） |
| **Ubuntu LTS x64** | `remotedesk_2.2.2_ubuntu24.04_amd64.deb`<br />`remotedesk_2.2.2_ubuntu22.04_amd64.deb` | [Releases 下载](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Ubuntu 指南](docs/ubuntu-support-guide.md) | 自包含 `.deb`（兼容 Ubuntu 22.04 / 24.04 / 26.04 LTS） |
| **iOS / iPadOS arm64** | `RemoteDesk-2.2.2-ios-arm64-unsigned.ipa` | [Releases 下载](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [iOS 指南](docs/ios-support-guide.md) | 未签名 `.ipa`（支持 AltStore / SideStore / Sideloadly / TrollStore） |
| **Android arm64**（测试版） | `RemoteDesk-2.2.2-android-arm64-preview.apk` | [Releases 下载](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Android 指南](docs/android-support-guide.md) | CI 已签名 APK（Android 10+，`arm64-v8a`，支持直接安装或 ADB） |

<details>
<summary>Ubuntu 22.04 / 24.04 / 26.04 LTS 快速安装命令</summary>

```bash
sudo apt-get update
# Ubuntu 24.04 / 26.04 LTS（Ubuntu 22.04 请替换为 remotedesk_2.2.2_ubuntu22.04_amd64.deb）
sudo apt-get install -y ./remotedesk_2.2.2_ubuntu24.04_amd64.deb
sudo systemctl enable --now remotedesk-agent.service
```

完整 X11 / Wayland 能力对比与会话桥接说明见 [Ubuntu 支持与使用指南](docs/ubuntu-support-guide.md)。

</details>

<details>
<summary>macOS 13+ Universal2 安装与 Gatekeeper 放行</summary>

```bash
# 方式 1：从已下载的 Universal2 .dmg 一键安装应用、CLI 与 launchd 守护服务
bash packaging/macos/install-macos.sh --dmg ./RemoteDesk-2.2.2-macos-universal.dmg --enable-service

# 方式 2：若直接拖拽到 /Applications 安装未公证版本，首次运行请移除隔离属性
xattr -dr com.apple.quarantine /Applications/RemoteDesk.app
open /Applications/RemoteDesk.app
```

隐私权限授权（屏幕录制、辅助功能、本地网络）与常见问题见 [macOS 支持与使用指南](docs/macos-support-guide.md)。

</details>

<details>
<summary>iOS / iPadOS 16+ 未签名 .ipa 自签与安装步骤</summary>

1. 从 [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) 下载 `RemoteDesk-2.2.2-ios-arm64-unsigned.ipa`。
2. 选择任意安装工具安装至设备（无需付费 Apple 开发者账号）：
   - **AltStore / SideStore**：导入「文件」App 后在 **My Apps → `+`** 选择 `.ipa`（支持 Wi-Fi 自动续签）。
   - **Sideloadly**：USB 连接设备后拖入 `.ipa` 并输入 Apple ID 点击 **Start**。
   - **TrollStore**：在支持的系统上直接分享至 TrollStore 永久免签安装。
3. 非 TrollStore 用户首次打开前，前往 **设置 → 通用 → VPN 与设备管理** 信任开发者证书，并在 **设置 → 隐私与安全性 → 开发者模式** 开启开发者模式。

详细说明见 [iOS 支持与使用指南](docs/ios-support-guide.md)。

</details>

<details>
<summary>Android 10+ APK 直接安装与 ADB 部署</summary>

```bash
# 可选：校验文件完整性
sha256sum -c RemoteDesk-2.2.2-android-arm64-preview.apk.sha256

# 方式 1：直接传至手机/平板点击安装（按提示开启「允许安装未知应用」）
# 方式 2：通过 ADB 覆盖安装
adb install -r RemoteDesk-2.2.2-android-arm64-preview.apk
```

详细说明见 [Android 支持与使用指南](docs/android-support-guide.md)。

</details>

---

### 场景 A：同校园网 / 同局域网（零服务器直连）

1. 在被控端（Windows / macOS / Ubuntu）打开 **「本机被控」**，确保 Sunshine 已通过「引擎与设置」安装并启动，复制本机显示的局域网 IPv4 或 IPv6 地址。
2. 在控制端（桌面端或 iOS / Android 移动端）进入 **「远程控制 / 我的设备 → + 添加」** 填入目标主机 IP（首次手动连接可用 4 位 PIN 完成 Sunshine 配对）。
3. 点击 **「发起高刷连接」** 即可开始低延迟串流（移动端首次扫描局域网请允许 **本地网络** 权限）。

### 场景 B：跨网全自动账号云同步（推荐 · 阿里云 3 分钟开服）

1. **一行命令部署阿里云服务端**（支持 Ubuntu / Alibaba Cloud Linux；从高校学生领 300 元券、选型购买、安全组配置到一键部署与防坑指南，详见 [阿里云自建节点保姆级教程](docs/aliyun-server-guide.md)）：
   ```bash
   git clone https://github.com/zhengbaiyang/remote-desk.git
   cd remote-desk
   bash server/deploy.sh
   ```
   并在阿里云控制台安全组放行入方向端口：

   | 端口 | 协议 | 用途说明 |
   | --- | --- | --- |
   | `11020` | `TCP` | 账号注册/登录、设备云同步与隔离密钥下发（HTTPS） |
   | `11010` | `TCP + UDP` | EasyTier P2P 节点发现、打洞与私有中继主端口 |
   | `11011` | `TCP` | EasyTier WebSocket 备用通道（严格校园网兜底） |

2. **客户端注册与初始化**：
   - 在 **「网络节点 / 网络与账号」** 输入同步服务器地址（`https://<服务器公网IP>:11020`）与部署脚本输出的邀请码注册/登录，首次连接核对并信任 TLS 证书指纹（TOFU）。
   - **桌面端**点击一次 **「启用后台守护服务」**，软件会自动托管 EasyTier 虚拟网卡与 Sunshine（如需被控请开启 **「本机被控 → 允许本机被控」**）。
   - **移动端（iOS / Android）** 登录即自动启用内置 EasyTier `no_tun` 端口映射，不占用系统 VPN。
3. **多设备自动发现与免密直连**：
   - 同账号下的受控主机自动出现在 **「我的设备」** 列表中（纯控制端移动设备会自动过滤不误显），选择在线主机点击 **「发起高刷连接」** 即可完成静默安全配对并进入远控。

---

## 快捷键与触控手势

### 桌面端快捷键

| 快捷键 / 入口 | 作用说明 |
| --- | --- |
| `F11` / `Ctrl + Alt + F` | 在可缩放窗口（`1280×760`）与无边框全屏之间快速切换 |
| `Ctrl + Alt` | 处于「游戏锁定」相对鼠标模式时，立即释放鼠标并退出锁定 |
| `Ctrl + Alt + G` | 在「办公自由」与「游戏锁定」鼠标模式间快速切换（macOS） |
| `Ctrl + Alt + End` | 被控端开启「物理防窥黑屏」后，在被控端本地键盘按此组合键紧急退出黑屏 |
| 顶部悬浮条「热键 / 电源」 | 发送远程组合键（`Ctrl+Alt+Del`、`Win`、`Win+D`、`Alt+Tab`、`TaskMgr`、`Win+L`）及锁屏 / 重启关机 |
| 拖放文件至画面 / 「传文件」 | 将本机文件流式发送至被控端 `Downloads\RemoteDesk` 目录（单文件上限 200 MB，SHA-256 校验） |

### 移动端触控手势与灵动胶囊（iOS / Android）

| 手势 / 控件 | 触发效果 | 说明 |
| --- | --- | --- |
| **触控板 / 直接触控切换** | 切换指针控制模式 | 在灵动胶囊一键切换：触控板相对移动虚拟光标（精细操作推荐）或直接触控绝对坐标 |
| **单指轻点** | 鼠标左键点击 | 触控板模式下点击虚拟光标位置；直接触控模式下点击落点位置 |
| **单指双击并按住拖动** | 左键按住拖拽 | 拖动窗口、框选文本或滑动滚动条 |
| **双指轻点 / 单指长按** | 鼠标右键点击 | 打开远端上下文菜单 |
| **双指上下 / 左右滑动** | 鼠标滚轮（垂直 / 水平） | 浏览网页、代码与长文档 |
| **双指捏合 / 张开** | 画面局部缩放与复位 | 放大查看高分屏小字号界面细节 |
| **三指平移** | 移动已放大视图视口 | 放大画面后用三指自由平移浏览远端桌面 |
| **Dynamic Capsule 灵动胶囊** | 悬浮快捷控制台 | 可拖拽吸附侧边；支持横竖屏切换、系统中文输入法键盘、常用组合键条、画质/编码切换、静音、性能 HUD、双向剪贴板与防窥/电源控制 |

---

## 从源码构建

<details>
<summary>1. Windows 客户端（.NET 8 + Velopack，最快）</summary>

仓库已包含预编译好的 [`src/RemoteDesk/Native/RemoteDesk.StreamCore.dll`](src/RemoteDesk/Native/RemoteDesk.StreamCore.dll)，安装 **.NET 8 SDK** 后即可编译、测试与打包：

```powershell
# 编译 Release 客户端
dotnet build src/RemoteDesk/RemoteDesk.csproj -c Release

# 运行核心、组网、同步、原生协议与协同检查套件
dotnet run --project tests/RemoteDesk.Checks/RemoteDesk.Checks.csproj -c Release

# 运行同步服务端单元测试（需要 Python 3.12+）
python -m unittest discover -s server/sync -p "test_*.py" -v

# 生成 Windows x64 安装包与 Velopack 更新文件（输出至 artifacts/releases/2.2.2）
.\packaging\build.ps1
```

</details>

<details>
<summary>2. Windows C++ 原生串流内核（RemoteDesk.StreamCore.dll）</summary>

若修改了 [`src/RemoteDesk.StreamCore/`](src/RemoteDesk.StreamCore/) 原生代码，请安装 **Visual Studio 2022 Build Tools（C++ 桌面工作负载，含 CMake / Ninja）** 后执行：

```powershell
# 1. 拉取第三方原生依赖（third_party/moonlight-common-c 与 opus）
.\native\fetch_deps.ps1

# 2. 编译并自动更新 src/RemoteDesk/Native/RemoteDesk.StreamCore.dll
.\native\build_streamcore.ps1
```

</details>

<details>
<summary>3. Ubuntu 22.04 / 24.04 / 26.04 LTS（.deb 自包含安装包）</summary>

安装 **.NET 8 SDK** 与原生编译依赖（`build-essential cmake ninja-build pkg-config libssl-dev libavcodec-dev libavutil-dev libswscale-dev libpulse-dev dpkg-dev`）后执行（详见 [Ubuntu 支持与使用指南](docs/ubuntu-support-guide.md)）：

```bash
# 1. 拉取原生第三方依赖并编译 libRemoteDesk.StreamCore.so
bash native/fetch_deps.sh
bash native/build_streamcore_linux.sh

# 2. 运行跨平台检查套件
dotnet run --project tests/RemoteDesk.Checks/RemoteDesk.Checks.csproj -c Release

# 3. 打包 Ubuntu amd64 .deb 安装包（输出至 artifacts/releases/2.2.2/）
bash packaging/linux/build-deb.sh
```

</details>

<details>
<summary>4. macOS Universal2（.app / .dmg / .zip）</summary>

安装 **Xcode 15+**（含 macOS SDK 13.0+，零 Homebrew / CMake / FFmpeg / .NET 依赖）后执行（详见 [macOS 支持与使用指南](docs/macos-support-guide.md)）：

```bash
# 1. 编译并冒烟测试 Universal2 libRemoteDesk.StreamCore.dylib（arm64 + x86_64）
bash native/build_streamcore_macos.sh

# 2. 运行 SwiftPM 单元测试
swift test --package-path src/RemoteDesk.macOS

# 3. 编译 Universal2 RemoteDeskApp / remotedesk-agent 并打包 .app / .dmg / .zip / .sha256（输出至 dist/macos/）
bash packaging/macos/build_macos_universal.sh --skip-streamcore
```

</details>

<details>
<summary>5. iOS / iPadOS 未签名 .ipa（macOS + Xcode 16+）</summary>

需在 macOS 安装 **Xcode 16+**、**Rust 工具链**（`rustup target add aarch64-apple-ios`）与 `protoc`（详见 [iOS 支持与使用指南](docs/ios-support-guide.md)）：

```bash
# 1. 干跑校验 Xcode 工程生成器
python3 packaging/ios/generate_xcodeproj.py --dry-run

# 2. 编译 libRemoteDesk.StreamCore.a + libeasytier_ffi.a 并打包未签名 .ipa（输出至 dist/ios/）
bash packaging/ios/build_ios_unsigned_ipa.sh
```

</details>

<details>
<summary>6. Android arm64-v8a APK（Linux / macOS + JDK 17 + NDK 27）</summary>

需配置 **JDK 17**、**Android SDK 35 / NDK 27.2.12479018 / CMake 3.22.1**、**Rust**（`rustup target add aarch64-linux-android`）与 `protoc`（详见 [Android 支持与使用指南](docs/android-support-guide.md)）：

```bash
# 自动拉取依赖、编译 libeasytier_ffi.so、运行单测并打包 APK（输出至 dist/android/）
bash packaging/android/build_android_apk.sh
```

</details>

---

## 开源许可与致谢

本项目自 v2.0.0 起以 **GNU General Public License v3.0 (GPL-3.0)** 开源协议发布，完整条款见 [LICENSE](LICENSE)。

| 关键依赖组件 | 在本项目中的用途 | 开源协议 |
| --- | --- | --- |
| [`moonlight-common-c`](https://github.com/moonlight-stream/moonlight-common-c) | 内置 GameStream / Sunshine 串流控制与加密协议核心 | GPL-3.0 |
| [`Sunshine`](https://github.com/LizardByte/Sunshine) | 被控端高刷桌面捕获与硬件编码服务端 | GPL-3.0 |
| [`EasyTier`](https://github.com/EasyTier/EasyTier) | 去中心化 P2P NAT 穿透、私有中继与移动端 `no_tun` 组网引擎 | Apache-2.0 |
| [`Opus`](https://github.com/xiph/opus) | 远控低延迟音频流编解码库 | 3-Clause BSD |
| [`Velopack`](https://github.com/velopack/velopack) | Windows 客户端安装包与增量热更新框架 | MIT |

<p align="center">
  <sub>RemoteDesk 2.2 (v2.2.2) · Built for high-refresh, zero-config cross-platform remote desktop across Windows, macOS, Ubuntu, iOS, and Android.</sub>
</p>
