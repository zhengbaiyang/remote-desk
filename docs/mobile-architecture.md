# RemoteDesk 移动端架构设计（iOS + Android 两阶段规划）

本文档定义 RemoteDesk 移动端原生控制端的最终架构方案，涵盖 **两阶段平台路线图**、**EasyTier `no_tun` + `port_forward` 免 VPN 组网架构**、**v1/v2 功能边界** 以及 **iOS 未签名 `.ipa` 约束与原生静态链接方案**。

---

## 1. 两阶段平台路线图

| 阶段 | 目标平台 | 最低系统与架构 | 技术栈 | 核心形态 |
| --- | --- | --- | --- | --- |
| **Phase 1（当前）** | **iOS / iPadOS** | iOS 16.0+ (`arm64`) | SwiftUI + UIKit + Metal (`MTKView`) + `RemoteDeskCore` + `libRemoteDesk.StreamCore.a` + `libeasytier_ffi.a` | 纯原生控制端（免签名 `.ipa`，兼容 AltStore / SideStore / Sideloadly / TrollStore） |
| **Phase 2（后续）** | **Android** | Android 9+ (`arm64-v8a` / `armeabi-v7a`) | Kotlin + Jetpack Compose + Surface/MediaCodec + Oboe/AAudio + `StreamCore` JNI + `easytier-ffi` JNI | 原生控制端 APK（同样支持免 VPN `no_tun` 端口转发与可选 `VpnService`） |

两阶段共享同一套阿里云账号同步协议（[`server/sync/`](../server/sync/)）、被控端 Agent 控制协议（`TCP 47999` HMAC-SHA256）以及 Sunshine GameStream / Moonlight 串流协议，保证与 Windows / macOS / Linux 桌面端 **100% 协议互通**。

---

## 2. EasyTier `no_tun` + `[[port_forward]]` 免特权组网架构

### 2.1 设计动机

在 iOS 上创建系统级 `utun` 虚拟网卡必须申请 `com.apple.developer.networking.networkextension`（`packet-tunnel-provider`）受限权限，并额外包含 `.appex` 扩展与 App Group 配置。**免费个人 Apple ID（7 天自签）与未签名 `.ipa` 无法使用 NetworkExtension**。

因此，RemoteDesk 移动端采用 EasyTier 内置的用户态 **`no_tun = true` + `[[port_forward]]`** 模式：
- EasyTier 以静态库 `libeasytier_ffi.a` 嵌入主 App 进程内，完全运行在用户态，**零 VPN 权限、零系统弹窗、零 `.appex` 扩展**。
- 当目标主机处于局域网直连不可达时，由 `EasyTierNoTunConfigBuilder` 为当前选中的目标主机生成本地回环转发规则，将 `127.0.0.1:<port>` 的 TCP/UDP 流量经由 EasyTier P2P / 阿里云中继隧道安全转发至 `<hostVirtualIp>:<port>`。

### 2.2 流量路径与 RTSP 地址重写

```mermaid
flowchart LR
    subgraph iOSApp["RemoteDesk iOS App (无 NetworkExtension)"]
        UI["SwiftUI / MobileAppViewModel"]
        GS["GameStreamClient & AgentPeerClient"]
        SC["StreamCore (VideoToolbox + CoreAudio)"]
        ET["libeasytier_ffi.a (no_tun = true)"]
    end

    UI --> GS
    UI --> SC
    GS -->|"HTTP/HTTPS/Agent -> 127.0.0.1"| ET
    SC -->|"RTSP/Video/Audio/ENet -> 127.0.0.1 (RtspUrlRewriter)"| ET
    ET -->|"P2P 打洞 / 阿里云中继加密隧道"| Host["目标桌面被控端 (virtualIpv4)"]
```

关键协议约定：
1. **TOML 配置约束（`EasyTierNoTunConfig`）**：
   - `[flags]` 必须设置 `no_tun = true`。
   - 顶层必须设置 `ipv4 = "<assignedVirtualIp>/24"`（配合 `dhcp = false`）；若云端尚未分配静态虚拟 IP，则回退为 `dhcp = true`（**严禁两者同时为空**）。
   - `[network_identity]` 填入账号隔离的 `network_name` 与 `network_secret`；`[[peer]]` 填入中继与备用节点 URI。
   - `[[port_forward]]` 针对当前连接的目标主机虚拟 IP（`<hostVirtualIp>`）映射以下端口（`bind_addr = "127.0.0.1:<p>"` → `dst_addr = "<hostVirtualIp>:<p>"`）：
     - **TCP**：`47984`（Sunshine HTTPS）、`47989`（或目标 `sunshinePort`）、`47999`（或目标 `agentPort`）、`48010`（RTSP 握手）
     - **UDP**：`47998`（视频流）、`47999`（ENet 控制通道）、`48000`（Opus 音频流）、`48010`（RTSP Ping）
2. **本地回环连接与 RTSP URL 重写**：
   - 走 EasyTier `no_tun` 隧道时，`GameStreamClient`、`AgentPeerClient` 与 `StreamCore` 均连接 `127.0.0.1`。
   - Sunshine `/launch` 或 `/resume` 返回的 `sessionUrl0`（形如 `rtsp://<hostVirtualIp>:48010/...`）在传入 `rd_stream_start` 前，必须经由 `RtspUrlRewriter.rewriteHost(_:to:)` 将 host 重写为 `127.0.0.1`（保留端口、路径与查询参数）。
3. **FFI C ABI 接口（`EasyTierFfiBridge`）**：
   - 统一加载 6 个 C 符号：`parse_config`、`run_network_instance`、`retain_network_instance`、`collect_network_infos`（返回 `KeyValuePair { const char* key; const char* value; }`）、`get_error_msg`、`free_string`。
   - `collectNetworkInfos()` 遍历返回的键值对后，立即通过 `free_string` 释放 Rust 分配的 `key`/`value` 指针，避免内存泄漏。

---

## 3. v1 / v2 功能范围划分

### v1（Phase 1：iOS 纯控制端）

- **设备管理与云同步**：账号注册（邀请码）/ 登录 / 注销、TOFU TLS 证书指纹固定、设备心跳上报（`sunshineReady: false`、`osVersion: "iOS ..."`）、手动局域网主机增删改。
- **智能路由与静默配对**：局域网直连探测与 EasyTier `no_tun` 隧道自动切换、零 PIN 静默配对、独立安全密码验证与手动 PIN 回退。
- **高刷音视频与操控**：VideoToolbox 硬解 + Metal (`MTKView`) FidelityFX CAS 锐化渲染、AudioToolbox 低延迟播放、触控板相对光标模式 + 虚拟指针覆盖层、直触绝对坐标模式、双指滚动 / 捏合缩放 / 平移、系统输入法代理（`rd_input_utf8_text`）及常用快捷键面板。
- **办公进阶能力**：双向文本剪贴板同步（防回环）、被控端防窥黑屏开关、远程锁屏 / 重启 / 关机（二次确认）、会话内画质 / 码率 / 编码器热切换重连。

### v2（Phase 2 及后续演进）

- **Android 原生控制端**：基于 `StreamCore` + `easytier-ffi` 复用同一套协议栈与端口转发架构。
- **可选系统 VPN 模式（iOS 付费签名分支）**：针对持有付费 Apple 开发者账号的用户，可选启用 `NEPacketTunnelProvider` 全网段 TUN 模式。
- **扩展交互**：移动端文件收发（对应桌面端 `/agent/v1/files/upload`）、外接手柄透传、麦克风上行与屏幕被控能力评估。

---

## 4. iOS 未签名 `.ipa` 约束与静态链接方案

1. **零受限 Entitlements**：
   - 不声明 `NetworkExtension`、`Personal VPN`、`App Groups`、`Push Notifications` 或 `iCloud` 权限，仅保留标准 `NSLocalNetworkUsageDescription` 与横竖屏配置。
   - 产物 `Payload/RemoteDesk.app`（`CODE_SIGNING_ALLOWED=NO`）可直接通过 **AltStore / SideStore / Sideloadly**（免费 Apple ID 自签重签名）或 **TrollStore**（免签永久安装）安装运行。
2. **静态库强链接与符号保留**：
   - iOS 禁止未签名/动态加载未受信任 `.dylib`，因此将 `libRemoteDesk.StreamCore.a` 与 `libeasytier_ffi.a` 静态链接进主可执行文件。
   - Xcode 工程通过 `OTHER_LDFLAGS` 传入 `-Wl,-force_load` 并配置 `DEAD_CODE_STRIPPING = NO`、`STRIP_INSTALLED_PRODUCT = NO`、`STRIP_STYLE = debugging`，确保所有 `rd_*` 与 `easytier-ffi` C 符号不被链接器裁剪。
   - `StreamCoreBridge`（`#if os(iOS)`）与 `EasyTierFfiBridge` 均通过 `dlopen(nil, RTLD_NOW)` 探测主二进制符号表，并以 `RTLD_DEFAULT` 作为兜底，不在 iOS 上搜索 `.dylib`。
3. **无 Keychain 依赖的 mTLS 身份解析**：
   - iOS 不存在 macOS 的 `SecKeychainCreate` / `SecItemImport`。`GameStreamIdentity.resolveSecIdentity()` 在 iOS 上优先通过内存级 RFC 7292 `SecPKCS12Import` 构建 `SecIdentity`（即使在无 `keychain-access-groups` 权限的 TrollStore 环境下也能完成 Sunshine `47984` mTLS 握手），并以应用沙盒 Keychain `SecItemAdd` 作为兜底。
4. **跨平台 `RemoteDeskCore` 复用**：
   - `src/RemoteDesk.macOS/Package.swift` 新增 `.iOS(.v16)` 平台支持；4 个依赖桌面进程的管理器（`EasyTierManager`、`EngineManager`、`ProcessSingletonGuard`、`SunshineManager`）及 `MacKeyMapper` 均使用 `#if os(macOS)` 隔离，沙盒路径统一通过 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)` 获取，确保 macOS 现有全部 target 与测试零回归。
