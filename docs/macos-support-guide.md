# RemoteDesk macOS（Apple Silicon & Intel Universal2）支持与使用指南

本指南介绍如何在 **macOS 13.0 (Ventura) 及以上版本**（同时原生支持 **Apple Silicon `arm64`** 与 **Intel `x86_64`** 双架构）上安装、配置、授权并运行 **RemoteDesk** 原生客户端与后台守护服务。

---

## 一、支持环境与原生架构概览

| 项目 | 要求 / 说明 |
| --- | --- |
| **操作系统** | macOS 13.0 (Ventura) / macOS 14 (Sonoma) / macOS 15 (Sequoia) 及更高版本 |
| **CPU 架构** | **Universal2 通用二进制（`arm64` + `x86_64`）**：原生支持 Apple M1/M2/M3/M4 与 Intel Mac，**无需 Rosetta 2** |
| **运行依赖** | **零外部运行时依赖**：无需安装 .NET Runtime、Homebrew、FFmpeg 或 OpenSSL，仅使用 macOS 系统原生框架 |
| **图形与渲染** | 原生 **SwiftUI + AppKit + Metal (`MTKView`)**，内置 Metal CAS 锐化着色器、毛玻璃侧栏（`NSVisualEffectView`）与菜单栏快捷控制 |
| **硬解与音频内核** | Universal2 `libRemoteDesk.StreamCore.dylib`：**VideoToolbox**（H.264 / HEVC 8-bit & 10-bit / AV1 动态探测）+ **CommonCrypto / Security** + **Opus / CoreAudio (`AudioQueue`)** |
| **跨平台互通** | 与 Windows 10/11、Ubuntu 22.04/24.04 客户端及阿里云同步服务端（[`server/sync/`](../server/sync/)）**100% 协议互通** |

### 原生 macOS 技术架构

```mermaid
flowchart LR
    subgraph App["RemoteDesk.app (Universal2: arm64 + x86_64)"]
        UI["RemoteDeskApp<br/>(SwiftUI · AppKit · Metal CAS)"]
        Core["libRemoteDesk.StreamCore.dylib<br/>(VideoToolbox 硬解 · CoreAudio · CommonCrypto)"]
        AgentBin["remotedesk-agent<br/>(Swift 原生守护 & CLI)"]
    end

    subgraph Launchd["launchd 后台托管"]
        Daemon["com.remotedesk.agent (LaunchDaemon, root)<br/>EasyTier utun · Sunshine · TCP 47999 HMAC · 云端心跳"]
        UserAgent["com.remotedesk.useragent (LaunchAgent, Aqua)<br/>NSPasteboard 剪贴板 · 显示器模式 · 防窥幕布"]
    end

    UI --- Core
    UI <-->|"Unix Socket IPC"| Daemon
    Daemon <-->|"用户会话桥接"| UserAgent
    Daemon --- AgentBin
```

---

## 二、安装与卸载

### 方式 A：通过 Universal2 `.dmg` 安装包安装（推荐）

1. 从 [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) 下载对应版本的 `RemoteDesk-<version>-macos-universal.dmg`（或 `.zip`）及 `.sha256` 校验文件。
2. 可选校验文件完整性：
   ```bash
   shasum -a 256 -c RemoteDesk-2.2.0-macos-universal.dmg.sha256
   ```
3. 双击打开 `.dmg`，将 **RemoteDesk.app** 拖入右侧 **Applications（应用程序）** 文件夹即可。
4. **首次打开未公证（Ad-hoc 签名）版本提示处理**：
   - 如通过浏览器下载且未配置 Apple Developer ID 公证，macOS Gatekeeper 可能提示「无法验证开发者」或「已损坏」。
   - 在终端执行以下命令移除下载隔离属性后即可正常打开：
     ```bash
     xattr -dr com.apple.quarantine /Applications/RemoteDesk.app
     open /Applications/RemoteDesk.app
     ```
   - 或在 **系统设置 -> 隐私与安全性** 底部点击 **「仍要打开」**。

### 方式 B：通过一键安装脚本部署（含 CLI 软链与 launchd 服务）

仓库提供的 [`packaging/macos/install-macos.sh`](../packaging/macos/install-macos.sh) 支持直接从 `.dmg`、已构建的 `.app` 或从源码一键安装，并自动配置 `/usr/local/bin/remotedesk-agent` 与 `launchd` 后台服务：

```bash
# 从本地 .dmg 安装并启用后台守护服务
bash packaging/macos/install-macos.sh --dmg ./RemoteDesk-2.2.0-macos-universal.dmg --enable-service

# 或直接从当前仓库源码编译并安装（无需提前打包）
bash packaging/macos/install-macos.sh --from-source --enable-service

# 无桌面 / 仅作被控节点的 Mac mini / Mac Studio（仅安装 root LaunchDaemon）
bash packaging/macos/install-macos.sh --dmg ./RemoteDesk-2.2.0-macos-universal.dmg --enable-service --daemon-only
```

安装脚本会部署以下系统路径：
- `/Applications/RemoteDesk.app`：Universal2 主程序（内置 `RemoteDeskApp`、`remotedesk-agent`、`libRemoteDesk.StreamCore.dylib` 与 `AppIcon.icns`）
- `/usr/local/bin/remotedesk-agent`：指向包内 `remotedesk-agent` 的命令行软链接
- `/Library/LaunchDaemons/com.remotedesk.agent.plist`：系统级后台守护配置（root 权限，托管 EasyTier `utun` 与被控通道）
- `~/Library/LaunchAgents/com.remotedesk.useragent.plist`：当前用户图形会话代理配置（剪贴板、分辨率与防窥桥接）

### 方式 C：从源码编译 Universal2 原生包

仅需安装 **Xcode 15+**（含 macOS SDK 13.0+ 与 `swift`、`clang`、`lipo`），**无需 Homebrew、CMake、FFmpeg 或 .NET SDK**：

```bash
# 1. 拉取原生依赖并编译 Universal2 libRemoteDesk.StreamCore.dylib（附带 C ABI 冒烟测试）
bash native/build_streamcore_macos.sh

# 验证 StreamCore 双架构切片
lipo -info native/out/macos-universal/libRemoteDesk.StreamCore.dylib

# 2. 运行 SwiftPM 核心与协议单元测试
swift test --package-path src/RemoteDesk.macOS

# 3. 编译 Universal2 Swift 二进制并打包 .app / .dmg / .zip / .sha256（输出至 dist/macos/）
bash packaging/macos/build_macos_universal.sh --skip-streamcore
```

`build_macos_universal.sh` 常用参数：
- `--skip-streamcore`：复用已构建好的 `native/out/macos-universal/libRemoteDesk.StreamCore.dylib`
- `--version <ver>`：覆盖输出版本号（默认自动读取 `src/RemoteDesk/RemoteDesk.csproj`）
- `--sign-identity <id>`（或设置环境变量 `MACOS_CODESIGN_IDENTITY`）：使用指定 Apple Developer ID 证书并自动启用 Hardened Runtime；默认 `-` 为 Ad-hoc 签名
- `--skip-dmg`：仅生成 `RemoteDesk.app` 与 `.zip`（本地快速验证用）

### 卸载与彻底清理

```bash
# 卸载 RemoteDesk.app、CLI 软链与 launchd 服务（保留配置与密钥）
bash packaging/macos/uninstall-macos.sh

# 同时清理系统守护数据与日志（/Library/Application Support/RemoteDesk、/Library/Logs/RemoteDesk）
bash packaging/macos/uninstall-macos.sh --purge

# 同时清理当前用户配置、缓存与偏好设置（~/Library/Application Support/RemoteDesk 等）
bash packaging/macos/uninstall-macos.sh --purge --purge-user-data
```

---

## 三、macOS 隐私与系统权限配置（重要）

由于 macOS 的 TCC（Transparency, Consent, and Control）安全沙箱机制，启用被控端桌面共享、远程键鼠控制及局域网直连前，需在 **系统设置 -> 隐私与安全性** 中授予以下权限（应用内「本机被控」页面也提供实时权限状态检测与一键直达入口）：

| 权限项 | 适用角色 | 用途说明 | 授权路径 |
| --- | --- | --- | --- |
| **屏幕录制与系统音频录制（Screen Recording）** | 被控端（必选） | 允许 Sunshine / ScreenCaptureKit 捕获本机桌面与系统音频流 | 系统设置 -> 隐私与安全性 -> 屏幕录制与系统音频录制 -> 勾选 `RemoteDesk` 与 `sunshine` |
| **辅助功能（Accessibility）** | 被控端（必选） / 控制端（推荐） | 被控端注入远程键盘鼠标事件（`CGEvent`）；控制端支持全局热键与游戏锁鼠模式 | 系统设置 -> 隐私与安全性 -> 辅助功能 -> 勾选 `RemoteDesk`（及被控时的 `sunshine`） |
| **本地网络（Local Network）** | 控制端 + 被控端（macOS 15+ 必选） | 局域网发现 Sunshine 主机、发起直连 RTSP/UDP 串流及 EasyTier P2P 探测 | 系统设置 -> 隐私与安全性 -> 本地网络 -> 允许 `RemoteDesk` |

> **升级覆盖后的权限提示**：如果使用 Ad-hoc 签名重新编译覆盖 `/Applications/RemoteDesk.app`，macOS 可能将新签名视为不同应用导致原有权限勾选失效。此时可在对应隐私列表中先移除（`-`）再重新添加，或在终端执行以下命令重置后重启应用重新授权：
> ```bash
> tccutil reset ScreenCapture com.remotedesk.macos
> tccutil reset Accessibility com.remotedesk.macos
> ```

---

## 四、Sunshine 被控端与 EasyTier 跨网组网

### 1. 双架构引擎自动托管
在 **「引擎与设置」** 页面（或通过 `remotedesk-agent engines` 命令），RemoteDesk 会自动识别当前 Mac 架构（`arm64` Apple Silicon 或 `x86_64` Intel），自动拉取对应架构的 **Sunshine** 与 **EasyTier** 官方发行版资产，支持：
- GitHub 官方直连与自定义国内 HTTPS 镜像加速前缀
- 离线压缩包导入与指定本机自定义二进制路径（例如已通过 Homebrew 安装的 `sunshine`）

### 2. Sunshine macOS 被控端与静默配对
- macOS 版 Sunshine 利用苹果原生 **VideoToolbox** 进行低开销硬件编码（H.264 / HEVC）。
- `remotedesk-agent` 会自动维护安全的 `sunshine.conf`（仅限本机访问 WebUI、关闭 UPnP）、自动生成随机高强度管理凭据并经 macOS **Keychain（钥匙串）** 加密保存。
- 同账号设备发起远控时，控制端经 TCP `47999` HMAC-SHA256 通道调用 `POST /agent/v1/pair`，由被控端代理静默向 `https://127.0.0.1:47990/api/pin` 提交配对 PIN，全程无需手动打开浏览器配对（如需二次防护，可在「本机被控」启用 **独立安全密码**）。

### 3. EasyTier `utun` 虚拟网卡与权限机制
- macOS 创建 `utun` 虚拟网卡并配置账号专属静态虚拟 IP（`10.126.126.2..254/24`）必须具备 `root` 权限。
- 推荐安装并启用 **`com.remotedesk.agent` LaunchDaemon**：一次管理员密码授权即可随系统开机自启，无需每次打开 App 弹密码框，并支持**开机未登录 / 锁屏界面持续在线与后台云端心跳（每 25 秒）**。
- 在桌面 App 内点击「启用后台守护服务」时，应用会通过 macOS 原生管理员授权弹窗（`osascript`）安全完成 LaunchDaemon 注册。

---

## 五、LaunchDaemon / LaunchAgent 守护服务与 CLI 使用

### 1. 后台服务管理（`launchctl`）

RemoteDesk 在 macOS 上采用与 Linux systemd 对应的双层守护架构：
- **`com.remotedesk.agent`（System LaunchDaemon，root）**：托管 `easytier-core`（`utun`）、`sunshine`、TCP `47999` 节点控制通道与云端心跳。
- **`com.remotedesk.useragent`（User LaunchAgent，Aqua 图形会话）**：运行于当前登录用户桌面会话，安全桥接剪贴板（`NSPasteboard`）、显示器分辨率适配（`CoreGraphics`）与隐私防窥幕布（`AppKit`）。

常用运维命令：

```bash
# 查看系统级守护服务状态
sudo launchctl print system/com.remotedesk.agent

# 重启系统级守护服务
sudo launchctl kickstart -k system/com.remotedesk.agent

# 停止并卸载系统级守护服务
sudo launchctl bootout system/com.remotedesk.agent

# 查看用户级会话代理状态
launchctl print "gui/$(id -u)/com.remotedesk.useragent"

# 查看实时运行日志
tail -f /Library/Logs/RemoteDesk/agent.stdout.log /Library/Logs/RemoteDesk/agent.stderr.log
tail -f ~/Library/Logs/RemoteDesk/useragent.stdout.log
```

### 2. `remotedesk-agent` 命令行速查

安装后可直接通过 `/usr/local/bin/remotedesk-agent`（或 `/Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent`）管理无桌面主机或执行自动化脚本：

```bash
# 查看完整子命令帮助
remotedesk-agent --help

# 查看本机设备、同步账号、EasyTier 节点与 Sunshine 状态
remotedesk-agent status

# 登录 / 邀请码注册阿里云同步账号
remotedesk-agent login --server https://<服务器IP>:11020 --username <用户名>
remotedesk-agent register --server https://<服务器IP>:11020 --username <用户名> --invite-code <邀请码>

# 本机被控模式与安全密码管理
remotedesk-agent host status
remotedesk-agent security-pin status

# 引擎检查与安装、手动发起 PIN 配对
remotedesk-agent engines status
remotedesk-agent pair --pin <4位PIN>

# 守护服务安装与运行模式（供 launchd 调用）
remotedesk-agent service status
remotedesk-agent --system-service
remotedesk-agent --session-bridge
```

### 3. macOS 配置文件与数据路径

| 用途 | 路径 |
| --- | --- |
| 用户配置与设备列表 | `~/Library/Application Support/RemoteDesk/settings.json` |
| 用户引擎缓存（Sunshine / EasyTier） | `~/Library/Application Support/RemoteDesk/engines/` |
| 本地敏感凭据与密钥保护 | macOS **Keychain（钥匙串）**（无交互测试环境下自动回退 AES-256-GCM 加密文件） |
| 系统级守护数据目录 | `/Library/Application Support/RemoteDesk/`（权限 `0750`） |
| 系统与用户日志目录 | `/Library/Logs/RemoteDesk/` 与 `~/Library/Logs/RemoteDesk/` |
| 守护进程 Unix Socket IPC | `/var/run/remotedesk/agent.sock`（系统守护）或 `~/Library/Application Support/RemoteDesk/agent.sock`（用户态） |
| 文件快传接收目录 | `~/Downloads/RemoteDesk/`（单文件上限 200 MB，全量 SHA-256 校验与重名自动编号） |

---

## 六、跨平台能力矩阵与键盘映射

### 1. macOS 特性支持矩阵

| 功能模块 | Windows 10/11 | Ubuntu X11 | **macOS (arm64 & x86_64)** | macOS 实现说明 |
| --- | --- | --- | --- | --- |
| **高刷视频硬解（H.264 / HEVC / AV1）** | 支持（D3D11VA） | 支持（VA-API / CUDA） | **支持（VideoToolbox）** | H.264 / HEVC 8&10-bit 全系硬解；AV1 经 `VTIsHardwareDecodeSupported` 动态探测（M3+ / macOS 14+ 自动启用） |
| **画面渲染与锐化** | DXGI + CAS | Avalonia | **Metal (`MTKView`) + CAS** | 原生 GPU 零拷贝纹理呈现与实时 CAS 对比度自适应锐化 |
| **Opus 低延迟音频** | 支持（WASAPI） | 支持（PulseAudio） | **支持（CoreAudio `AudioQueue`）** | 48 kHz 立体声低延迟输出，无音频设备时优雅静音不阻塞 |
| **EasyTier P2P 跨网组网与账号同步** | 支持 | 支持 | **支持（`utun` + LaunchDaemon）** | 同时支持 `arm64` 与 `x86_64` EasyTier 二进制 |
| **Sunshine 被控端与静默配对** | 支持 | 支持 | **支持（VideoToolbox 编码）** | 需授予屏幕录制 + 辅助功能权限 |
| **办公自由指针 / 游戏相对锁鼠** | 支持 | 支持 | **支持** | 办公绝对映射 + 游戏模式 `CGAssociateMouseAndMouseCursorPosition` 相对锁鼠（`Ctrl+Alt` 释放） |
| **自适应分辨率与断开还原** | 支持 | 支持（`xrandr`） | **支持（CoreGraphics）** | 通过 `CGConfigureDisplayWithDisplayMode` 临时切换并在断开后还原原始显示模式 |
| **双向剪贴板同步（文本 + PNG）** | 支持 | 支持 | **支持（`NSPasteboard`）** | 文本 ≤ 1 MB / PNG 截图 ≤ 8 MB，自动抑制回声循环 |
| **文件快传（≤ 200 MB + SHA-256）** | 支持 | 支持 | **支持** | 拖拽至远控窗口或工具栏按钮发送，原子落盘至 `~/Downloads/RemoteDesk` |
| **物理防窥黑屏** | 支持（WDA） | 不支持 | **支持（`NSWindow.sharingType = .none`）** | 被控端物理屏幕盖黑幕而远控画面正常可见，本机按 `Ctrl+Alt+End` 紧急退出 |
| **远程锁屏 / 重启 / 关机** | 支持 | 支持 | **支持** | 支持远程锁屏与二次确认重启/关机 |

### 2. macOS 快捷键与键位映射

- **远控会话窗口快捷键**：
  - `F11` 或 `Ctrl + Alt + F`（或窗口绿色全屏按钮）：切换无边框全屏（顶部自动隐藏 Dynamic Capsule 灵动胶囊栏）
  - `Ctrl + Alt + G`：在 **办公自由** 与 **游戏锁定** 鼠标模式间切换
  - `Ctrl + Alt`：在游戏锁定模式下立即释放鼠标焦点
  - `Ctrl + Alt + H`：打开/关闭快捷键帮助浮层
  - `Ctrl + Alt + Shift + Q`：快速断开当前远控会话
  - `Ctrl + Alt + End`（被控端本地）：紧急退出物理防窥黑屏
- **远程键位映射**：`MacKeyMapper` 会自动将 macOS 虚拟键码与修饰键（`Command` / `Control` / `Option` / `Shift`）映射为标准 GameStream / Windows VK 键码，顶部悬浮条「热键/电源」菜单内置 `Ctrl+Alt+Del`、`Win`、`Win+D`、`Alt+Tab`、`TaskMgr`、`Win+L` 一键发送。

---

## 七、常见问题排查（Troubleshooting）

### 1. 首次启动提示「无法验证开发者」或「已损坏」
- 默认构建与 CI 产物使用 Ad-hoc 签名（未经过 Apple 公证）。请执行：
  ```bash
  xattr -dr com.apple.quarantine /Applications/RemoteDesk.app
  ```
- 若您拥有 Apple Developer ID 证书，可在打包时传入 `MACOS_CODESIGN_IDENTITY="Developer ID Application: ..."` 进行正式签名。

### 2. 已勾选屏幕录制或辅助功能权限，但远程画面黑屏或无法操控键鼠
- 确认在 **系统设置 -> 隐私与安全性** 中同时勾选了 `RemoteDesk` 与托管运行的 `sunshine`。
- 覆盖升级过 `.app` 后，建议移除旧条目再重新勾选（或使用第三节中的 `tccutil reset` 命令）并重启 RemoteDesk 与后台守护服务。

### 3. EasyTier 未分配虚拟 IP 或提示权限不足
- 检查系统级 LaunchDaemon 是否正在运行：
  ```bash
  sudo launchctl print system/com.remotedesk.agent | head -n 30
  tail -n 50 /Library/Logs/RemoteDesk/agent.stderr.log
  ```
- 如尚未安装守护服务，可运行 `bash packaging/macos/install-macos.sh --enable-service` 或在应用内「本机被控」点击启用后台守护服务。

### 4. AV1 硬解不可用
- macOS 原生 AV1 硬件解码需要 **Apple M3 及更新芯片 + macOS 14 (Sonoma)+**。
- 在 M1 / M2 及 Intel Mac 上，StreamCore 会在初始化时动态探测并自动使用 **HEVC（H.265）** 或 **H.264** VideoToolbox 硬解，无需手动干预。

### 5. 防火墙端口放行
若启用了 macOS 应用防火墙或自定义 `pf` 规则，作为被控端或 P2P 节点时需允许 `RemoteDeskApp`、`remotedesk-agent`、`sunshine` 与 `easytier-core` 接收传入连接（对应端口：`47984–47990/tcp`、`47999/tcp`、`48010/udp`、`11010/tcp+udp`、`11011/tcp`）：

```bash
# 查看 macOS 应用防火墙状态
/usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate

# 允许 RemoteDeskApp 与 remotedesk-agent 通过应用防火墙
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /Applications/RemoteDesk.app/Contents/MacOS/RemoteDeskApp
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp /Applications/RemoteDesk.app/Contents/MacOS/RemoteDeskApp
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent
sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp /Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent
```
