# RemoteDesk Ubuntu 22.04 / 24.04 LTS 支持与使用指南

本指南介绍如何在 **Ubuntu 22.04 LTS（Jammy）** 与 **Ubuntu 24.04 LTS（Noble）**（以及兼容的 **Ubuntu 26.04 LTS**）`x86_64`（`amd64`）桌面及无桌面服务器上安装、配置并运行 **RemoteDesk** 控制端与被控守护端。

---

## 一、支持环境与运行依赖

| 项目 | 要求 / 说明 |
| --- | --- |
| **操作系统** | Ubuntu 22.04 LTS / 24.04 LTS / 26.04 LTS（`x86_64` / `amd64`） |
| **图形会话** | X11（完整特性支持）或 Wayland（支持串流解码与基础控制，详见[第四节能力矩阵](#四x11-与-wayland-能力对比矩阵)） |
| **核心运行库** | `libc6 (>= 2.35)`、`libssl3` / `libssl3t64`、FFmpeg（`libavcodec` / `libavutil` / `libswscale`）、`libpulse0`（PulseAudio / PipeWire-Pulse）、`libx11-6`、`libfontconfig1`、`libice6`、`libsm6` |
| **推荐桌面工具** | `xclip`（X11 剪贴板）、`wl-clipboard`（Wayland 剪贴板）、`x11-xserver-utils`（`xrandr` 分辨率适配）、`mesa-va-drivers`（Intel/AMD VA-API 硬解） |

> `.deb` 安装包采用自包含（self-contained）.NET 8 发布方式，**安装客户端或被控端时无需提前安装 .NET 8 Runtime**。

---

## 二、安装与卸载

### 方式 A：通过 `.deb` 安装包安装（推荐）

从 [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) 下载 `remotedesk_<version>_amd64.deb` 后执行：

```bash
# 直接通过 apt 安装（Ubuntu 24.04 LTS；Ubuntu 22.04 LTS 请下载 remotedesk_2.2.0_ubuntu22.04_amd64.deb）
sudo apt-get update
sudo apt-get install -y ./remotedesk_2.2.0_ubuntu24.04_amd64.deb
```

或使用仓库提供的一键安装脚本（自动安装 `.deb`、检测 X11/Wayland 剪贴板工具并可选启用 systemd 守护服务）：

```bash
bash packaging/linux/install-ubuntu.sh --deb ./remotedesk_2.2.0_ubuntu24.04_amd64.deb --enable-service
```

安装包会自动部署以下系统文件：
- `/opt/remotedesk/`：桌面客户端、后台代理、`libRemoteDesk.StreamCore.so` 与 `LICENSE`
- `/usr/bin/remotedesk` 与 `/usr/bin/remotedesk-agent`：命令行入口软链接
- `/usr/share/applications/remotedesk.desktop` 与图标：桌面应用菜单快捷方式
- `/lib/systemd/system/remotedesk-agent.service`：系统级后台守护单元
- `/usr/lib/systemd/user/remotedesk-session-bridge.service`：用户级桌面会话桥接单元
- `/usr/share/polkit-1/actions/io.remotedesk.agent.policy`：Polkit 提权策略（支持 `pkexec` 图形化授权）

### 方式 B：从源码编译并打包 `.deb`

#### 1. 安装 .NET 8 SDK 与原生编译依赖

```bash
sudo apt-get update
sudo apt-get install -y \
  dotnet-sdk-8.0 \
  build-essential \
  cmake \
  ninja-build \
  pkg-config \
  libssl-dev \
  libavcodec-dev \
  libavutil-dev \
  libswscale-dev \
  libpulse-dev \
  dpkg-dev
```

> 若 Ubuntu 22.04 官方源暂未包含 `dotnet-sdk-8.0`，可添加 Microsoft 官方 APT 源（`packages-microsoft-prod.deb`）或使用 `dotnet-install.sh` 安装 .NET 8 SDK。

#### 2. 拉取原生依赖、编译 StreamCore 并运行检查

```bash
# 1. 拉取 third_party/moonlight-common-c 与 third_party/opus
bash native/fetch_deps.sh

# 2. 编译 libRemoteDesk.StreamCore.so 并运行原生冒烟测试
bash native/build_streamcore_linux.sh

# 3. 运行跨平台核心检查套件
dotnet run --project tests/RemoteDesk.Checks/RemoteDesk.Checks.csproj -c Release

# 4. 构建 Ubuntu .deb 安装包（输出至 artifacts/releases/<version>/）
bash packaging/linux/build-deb.sh
```

`build-deb.sh` 也支持复用预构建产物：
```bash
bash packaging/linux/build-deb.sh \
  --skip-native \
  --skip-dotnet \
  --streamcore-so path/to/libRemoteDesk.StreamCore.so \
  --gui-publish-dir path/to/gui-publish \
  --agent-publish-dir path/to/agent-publish
```

### 卸载与彻底清理

```bash
# 仅卸载软件包（保留本地配置与数据）
bash packaging/linux/uninstall-ubuntu.sh

# 卸载并清理系统级守护数据（/var/lib/remotedesk、/var/log/remotedesk）
bash packaging/linux/uninstall-ubuntu.sh --purge

# 如需同时清除当前用户配置与引擎缓存（~/.config/remotedesk 与 ~/.local/share/remotedesk）
bash packaging/linux/uninstall-ubuntu.sh --purge --purge-user-data
```

---

## 三、桌面 GUI、无桌面 CLI 与 Systemd 守护服务

### 1. 桌面控制端（GUI）

- 从 Ubuntu 应用启动器搜索 **RemoteDesk**，或在桌面终端执行：
  ```bash
  remotedesk
  ```
- 视频解码优先尝试 **VA-API**（Intel/AMD）或 **CUDA**（NVIDIA），不可用时自动无缝回退到多线程 FFmpeg 软件解码；音频通过 **Opus + PulseAudio / PipeWire-Pulse** 渲染。

### 2. 无桌面 / 命令行被控端（Headless CLI & Daemon）

在无图形环境或仅需长期后台托管的 Ubuntu 主机上，可使用 `remotedesk-agent`：

```bash
# 查看代理命令行帮助与子命令
remotedesk-agent --help

# 启用开机自启的系统级守护服务（托管 EasyTier 虚拟网卡与 Sunshine 被控）
sudo systemctl enable --now remotedesk-agent.service
sudo systemctl status remotedesk-agent.service
```

若本机有桌面会话（用于剪贴板同步与桌面交互桥接），建议同时启用当前用户的会话桥接单元：

```bash
systemctl --user enable --now remotedesk-session-bridge.service
systemctl --user status remotedesk-session-bridge.service
```

查看实时运行日志：

```bash
# 系统守护日志
journalctl -u remotedesk-agent.service -f

# 用户会话桥接日志
journalctl --user -u remotedesk-session-bridge.service -f
```

### 3. Linux 配置文件与数据路径（遵循 XDG 规范）

| 用途 | 路径 |
| --- | --- |
| 用户配置 | `$XDG_CONFIG_HOME/remotedesk/settings.json`（默认 `~/.config/remotedesk/settings.json`） |
| 用户引擎与数据目录 | `$XDG_DATA_HOME/remotedesk/`（默认 `~/.local/share/remotedesk/`） |
| 系统守护数据目录 | `/var/lib/remotedesk/`（状态目录 `0750`） |
| 守护通信 Unix Socket | `/run/remotedesk/agent.sock`（系统服务）或 `$XDG_RUNTIME_DIR/remotedesk/agent.sock`（用户态） |
| 会话桥接 Unix Socket | `$XDG_RUNTIME_DIR/remotedesk/session-bridge.sock` |
| 本地密钥保护 | AES-256-GCM + `0600` 密钥文件（通过 HKDF-SHA256 绑定 `/etc/machine-id`） |

### 4. Polkit 提权说明

通过图形界面启用后台服务或启动 EasyTier 虚拟网卡时，RemoteDesk 会通过 `pkexec` 调用 `/opt/remotedesk/remotedesk-agent`（或终端环境下回退 `sudo -n`）。安装包附带的 `/usr/share/polkit-1/actions/io.remotedesk.agent.policy` 允许当前活动桌面管理员通过系统密码弹窗完成授权。

---

## 四、X11 与 Wayland 能力对比矩阵

Ubuntu 22.04 / 24.04 默认可能使用 Wayland（GNOME），而部分底层桌面能力依赖 X11 协议。下表诚实列出各功能在不同会话下的支持情况：

| 功能模块 | Windows 10/11 | Ubuntu X11 (`Ubuntu on Xorg`) | Ubuntu Wayland | 说明与回退行为 |
| --- | --- | --- | --- | --- |
| **高刷视频解码（H.264 / HEVC / AV1）** | 支持（D3D11VA） | **支持**（VA-API / CUDA / 软解） | **支持**（VA-API / CUDA / 软解） | 硬解初始化失败时自动回退多线程 FFmpeg 软解 |
| **Opus 低延迟音频** | 支持（WASAPI） | **支持**（PulseAudio / PipeWire） | **支持**（PulseAudio / PipeWire） | 无音频服务环境（如纯 CLI/CI）自动降级静音槽，不阻塞启动 |
| **EasyTier P2P 跨网组网与账号同步** | 支持 | **支持** | **支持** | 需 root / `remotedesk-agent.service` / Polkit 创建 TUN 网卡 |
| **Sunshine 被控端托管与静默配对** | 支持 | **支持**（X11 / KMS） | **部分支持**（PipeWire / KMS） | Wayland 下需确认桌面合成器允许屏幕共享权限或使用 KMS 模式 |
| **办公自由绝对鼠标模式** | 支持 | **支持** | **支持** | 默认指针映射模式，办公日常操作无差异 |
| **游戏相对锁定鼠标模式** | 支持（`WM_INPUT`） | **支持** | **受限 / 自动回退** | Wayland 合成器与框架层指针约束存在限制，无法捕获硬件原始相对位移时将回退常规指针模式 |
| **自适应分辨率与断开还原** | 支持 | **支持**（`xrandr`） | **不支持 / 跳过** | Wayland 下 `xrandr` 无法修改真实显示器输出模式，连接前不会强行改分辨率 |
| **双向剪贴板同步** | 支持 | **支持**（`xclip` / `xsel`） | **支持**（`wl-clipboard`） | 需安装对应包：`xclip`（X11）或 `wl-clipboard`（Wayland） |
| **文件快传（<= 200 MB + SHA-256）** | 支持 | **支持** | **支持** | 接收目录默认位于 `~/Downloads/RemoteDesk`（或 XDG 下载目录） |
| **远程锁屏 / 重启 / 关机** | 支持 | **支持** | **支持** | 通过 `loginctl` 与 `systemd` 执行 |
| **物理防窥黑屏（WDA 黑屏）** | 支持（`WDA_EXCLUDEFROMCAPTURE`） | **不支持** | **不支持** | Windows DWM 专属窗口防截屏特性，Linux X11/Wayland 无等效无副作用系统 API |

> **游戏或需要自适应分辨率的用户建议**：在 Ubuntu 登录界面点击右下角齿轮图标，选择 **「Ubuntu on Xorg」** 后再登录，可获得最完整的相对锁鼠与 `xrandr` 分辨率切换体验。

---

## 五、常见问题排查（Troubleshooting）

### 1. 剪贴板无法同步
- 检查当前会话类型与工具是否安装：
  ```bash
  echo "$XDG_SESSION_TYPE"
  command -v xclip wl-copy xrandr
  ```
- 缺失时手动补装：
  ```bash
  sudo apt-get install -y xclip wl-clipboard x11-xserver-utils
  ```
- 确保用户级会话桥接服务正在运行：`systemctl --user status remotedesk-session-bridge.service`。

### 2. Wayland 下游戏模式无法锁定鼠标或分辨率未自动切换
- 这是 Wayland 安全模型与 `xrandr` 架构限制导致的预期行为。
- 解决方法：注销当前会话，在登录界面右下角齿轮菜单切换到 **Ubuntu on Xorg (X11)**。

### 3. EasyTier 虚拟网卡启动失败 / 提示权限不足
- 推荐直接启用系统守护服务，由 root 级 `remotedesk-agent.service` 统一托管 EasyTier：
  ```bash
  sudo systemctl enable --now remotedesk-agent.service
  ```
- 检查 Unix Socket 是否就绪：
  ```bash
  ls -la /run/remotedesk/agent.sock
  ```
- 如在无桌面 SSH 会话中手工提权失败，确认 `sudo` 可用或使用 `remotedesk-agent.service`。

### 4. 硬解未生效或画面卡顿
- 安装对应显卡的 VA-API 驱动并运行 `vainfo` 验证：
  ```bash
  sudo apt-get install -y vainfo mesa-va-drivers
  vainfo
  ```
- 若显卡不支持所选编码格式（如老显卡不支持 AV1 硬解），可在客户端画质设置中切换为 **H.264** 或 **HEVC**，或允许自动回退软解。

### 5. 防火墙端口放行（如启用了 `ufw`）
- 若作为被控端或使用 EasyTier P2P 组网，建议放行对应端口：
  ```bash
  sudo ufw allow 47984:47990/tcp
  sudo ufw allow 47999/tcp
  sudo ufw allow 48010/udp
  sudo ufw allow 11010/tcp
  sudo ufw allow 11010/udp
  sudo ufw allow 11011/tcp
  ```
