<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-en-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/hero-en-light.svg" />
    <img src="docs/images/hero-en-light.svg" alt="RemoteDesk 2.2 — Native High-Refresh Remote Desktop Across 5 Platforms" width="100%" />
  </picture>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <a href="https://github.com/zhengbaiyang/remote-desk/releases/latest">
    <img src="https://img.shields.io/badge/Release-v2.2.2-0d9488?style=flat-square&labelColor=203445" alt="Latest Release v2.2.2" />
  </a>
  <img src="https://img.shields.io/badge/Windows-10%2F11%20x64-0ea5e9?style=flat-square&labelColor=203445&logo=windows&logoColor=white" alt="Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/macOS-13%2B%20Universal2-334155?style=flat-square&labelColor=203445&logo=apple&logoColor=white" alt="macOS 13+ Universal2" />
  <img src="https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04%20LTS-E95420?style=flat-square&labelColor=203445&logo=ubuntu&logoColor=white" alt="Ubuntu 22.04 / 24.04 / 26.04 LTS" />
  <img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-16%2B%20arm64-2563eb?style=flat-square&labelColor=203445&logo=apple&logoColor=white" alt="iOS / iPadOS 16+ arm64" />
  <img src="https://img.shields.io/badge/Android-10%2B%20Preview-16a34a?style=flat-square&labelColor=203445&logo=android&logoColor=white" alt="Android 10+ Preview" />
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-GPL--3.0-10b981?style=flat-square&labelColor=203445" alt="GPL-3.0 License" />
  </a>
</p>

<p align="center">
  <a href="#whats-new-in-v22">What's New</a> ·
  <a href="#5-platform-support-matrix">Platforms</a> ·
  <a href="#why-remotedesk-22">Why RemoteDesk</a> ·
  <a href="#core-capabilities">Capabilities</a> ·
  <a href="#interface-gallery">Gallery</a> ·
  <a href="#system-architecture">Architecture</a> ·
  <a href="#quick-start--downloads">Downloads</a> ·
  <a href="#shortcuts--touch-gestures">Controls</a> ·
  <a href="docs/aliyun-server-guide.md">Aliyun Guide (ZH)</a> ·
  <a href="#build-from-source">Build</a>
</p>

<p align="center">
  <img src="docs/images/remotedesk-demo.gif" alt="RemoteDesk 2.2 Live Demo" width="920" />
  <br />
  <sub><em>Zero-config P2P mesh discovery, silent zero-PIN pairing, high-refresh native decoding, and adaptive desktop/mobile control in one cohesive workspace.</em></sub>
</p>

---

## What's New in v2.2

> [!IMPORTANT]
> **RemoteDesk 2.2 (`v2.2.2`)** expands from a 3-OS desktop suite into a **5-platform native remote desktop ecosystem**, pairing native mobile controllers with deep cross-platform reliability hardening.
>
> - **iOS / iPadOS 16+ Native Controller (`arm64`)**: Built in pure **SwiftUI + UIKit + Metal (`MTKView` + CAS sharpening)** with native **iOS 26/27 Liquid Glass** visual materials, a zero-copy **NV12 VideoToolbox -> Metal** hardware decode pipeline, and a landscape **Dynamic Capsule** dock (Trackpad / Direct Touch modes, three-finger pan, and pinch-to-zoom). Embeds **EasyTier `no_tun`** user-space port forwarding so no Apple VPN/NetworkExtension entitlement is needed—distributed as an **unsigned `.ipa`** ready for AltStore, SideStore, Sideloadly, or TrollStore ([iOS Guide (ZH)](docs/ios-support-guide.md)).
> - **Android 10+ Native Controller (Preview, `arm64-v8a`)**: Built with **Kotlin + Jetpack Compose (Material 3)** adaptive phone/tablet navigation, NDK **`AMediaCodec`** zero-copy hardware decoding, **`AAudio` / `Opus`** low-latency audio, and embedded **EasyTier `no_tun`** that never hijacks your system VPN slot. Ships as a CI-signed **`.apk`** for immediate installation ([Android Guide (ZH)](docs/android-support-guide.md)).
> - **macOS 13+ Universal2 & Ubuntu LTS Self-Contained Packages**: Native `arm64` + `x86_64` macOS `.dmg` (VideoToolbox + Metal CAS, zero .NET/Homebrew/Rosetta 2 dependencies) and self-contained `.deb` packages for **Ubuntu 22.04 / 24.04 / 26.04 LTS** with VA-API/CUDA decoding and `systemd` integration.
> - **`v2.2.2` Remote sessions** preserve the host display mode by default. Windows fixes privacy curtain click-through, improves keyboard focus, dragging and decoding, and adds Refresh to both toolbars. Update both ends for full functionality.
> - **`v2.2.1` Reliability & Engineering Hardening**:
>   - **StreamCore Deadlock Elimination**: Eliminated video/audio teardown deadlocks across Windows, Linux, and Apple backends with guaranteed Moonlight connection cleanup.
>   - **3-OS Display Restore & Self-Healing Leases**: Persisted display-mode restoration across Windows, Ubuntu, and macOS, backed by session timeout watchdogs and self-healing controlling-state leases.
>   - **EasyTier `ws://:11011` Relay & Mobile `no_tun` Hotfix**: Added WebSocket (`ws://:11011`) relay fallback for strict campus/corporate firewalls and hot-patched mobile `no_tun` port forwards and connect timeouts.
>   - **Sync Server TLS & Device Filtering**: Moved sync server TLS handshakes to worker threads with timeout protection, surfaced inner client diagnostics, deduplicated device identities, and automatically filtered controller-only mobile devices out of controllable host lists.

---

## 5-Platform Support Matrix

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ecosystem-en-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/images/ecosystem-en-light.svg" />
    <img src="docs/images/ecosystem-en-light.svg" alt="RemoteDesk 2.2 Five-Platform Ecosystem" width="100%" />
  </picture>
</p>

| Platform | Role | Min OS & Arch | Graphics / Decode Stack | Cross-Network Mode | Installer & Guide |
| --- | --- | --- | --- | --- | --- |
| **Windows** | Host & Client | Windows 10 / 11 (`x64`) | WPF (Mica / Dark) · D3D11VA · WASAPI / Opus | `RemoteDeskAgent` (`LocalSystem`) + EasyTier Wintun | `RemoteDesk.Windows-win-Setup.exe` |
| **macOS** | Host & Client | macOS 13.0+ (`arm64` + `x86_64`) | SwiftUI + AppKit · Metal CAS · VideoToolbox | `launchd` Daemon + EasyTier `utun` | `.dmg` · [macOS Guide (ZH)](docs/macos-support-guide.md) |
| **Ubuntu** | Host & Client | Ubuntu 22.04 / 24.04 / 26.04 LTS (`amd64`) | Avalonia · VA-API / CUDA / FFmpeg · PulseAudio / PipeWire | `systemd` + Polkit + EasyTier TUN | `.deb` · [Ubuntu Guide (ZH)](docs/ubuntu-support-guide.md) |
| **iOS / iPadOS** | Controller | iOS / iPadOS 16.0+ (`arm64`) | SwiftUI (Liquid Glass) · Metal NV12 CAS · VideoToolbox | EasyTier `no_tun` -> `127.0.0.1` (Zero VPN) | Unsigned `.ipa` · [iOS Guide (ZH)](docs/ios-support-guide.md) |
| **Android** | Controller (Preview) | Android 10+ (API 29, `arm64-v8a`) | Jetpack Compose M3 · `SurfaceView` · `AMediaCodec` + `AAudio` | EasyTier `no_tun` -> `127.0.0.1` (Zero VPN) | Signed `.apk` · [Android Guide (ZH)](docs/android-support-guide.md) |

---

## Why RemoteDesk 2.2?

| Dimension | Traditional DIY Stack (Manual Moonlight + RustDesk) | RemoteDesk 2.2 Unified Platform |
| --- | --- | --- |
| **Streaming Experience** | External launcher spawning separate pop-up windows | **Built-in native `StreamCore`** across all 5 platforms—hardware decode, audio, and input run directly inside the app |
| **Input & Focus Modes** | Full-screen mouse grab by default; awkward for everyday desktop work | **Windowed / Fullscreen instant toggle** with Dynamic Capsule bar and **Office Free Pointer / Game Relative Lock** modes |
| **Networking & Pairing** | Manual IP/key entry, browser PIN prompts, UAC/permission blocks | **Cloud Account Sync + Background Daemons**: invite-code isolation, static virtual IPs (`10.126.126.x`), and zero-PIN silent pairing |
| **Mobile Ergonomics** | Mobile VPN slot conflicts, forced enterprise certs, clunky touch cursor | **VPN-free `no_tun` port forwarding**, Trackpad + Direct Touch + Three-Finger Pan, and AltStore/APK-friendly packaging |
| **Productivity & Privacy** | Disconnected clipboard, file transfer, resolution, and privacy tools | **Unified HMAC-SHA256 channel**: bidirectional clipboard, 200 MB file transfer, 3-OS display restore, and Windows/macOS physical privacy screen |

---

## Core Capabilities

### 1. Native High-Refresh Streaming Engine (`RemoteDesk.StreamCore`)
- Built on `moonlight-common-c` with platform-native crypto (`bcrypt` on Windows, `CommonCrypto` on Apple, `OpenSSL` on Linux/Android) and `Opus` low-latency audio (`WASAPI`, `CoreAudio`, `PulseAudio`/`PipeWire`, `AAudio`).
- Hardware-accelerated H.264 / HEVC / AV1 decoding via **D3D11VA** (Windows), **VideoToolbox + zero-copy NV12 Metal** (macOS/iOS), **VA-API / CUDA** with multi-threaded FFmpeg fallback (Ubuntu), and **NDK `AMediaCodec`** (Android).
- Supports `1080p120`, `2K60`, Bandwidth Saver, and custom resolution/FPS/bitrate (`5–150 Mbps`) with live in-session quality switching and FidelityFX CAS sharpening.

### 2. Desktop & Mobile Craftsmanship
- **Desktop**: Soft Light and Graphite Dark themes with Windows 11 **Mica** navigation rails, macOS **NSVisualEffectView** translucency, WPF micro-motion transitions, and an auto-hiding fullscreen **Dynamic Capsule** bar.
- **Mobile**: Native **Liquid Glass** surfaces on iOS/iPadOS, adaptive **Material 3** phone/tablet layouts on Android, landscape **Dynamic Capsule** controls, UTF-8 IME text proxy, virtual hotkey strips, and full external Bluetooth/Magic Keyboard & mouse pass-through.

### 3. Productivity, Adaptive Display & Physical Privacy
- **Bidirectional Clipboard**: Real-time sync for text (`<= 1 MB`) and PNG screenshots (`<= 8 MB`) with echo-loop suppression.
- **High-Speed File Transfer**: Drag-and-drop or pick files up to `200 MB` over the HMAC-SHA256 authenticated channel to the host's `Downloads\RemoteDesk` folder with full SHA-256 verification.
- **Host display settings** stay unchanged by default. To match the host display to the stream, opt in again after upgrading. RemoteDesk attempts to restore the original mode on disconnect.
- **Refresh** on the Windows session toolbar releases stuck keys and buttons, requests a new video frame and syncs session state in windowed or fullscreen mode. Updated Windows hosts also report the actual privacy screen state.
- **Physical Privacy Screen & Remote Power (Windows & macOS Hosts)**: Uses `WDA_EXCLUDEFROMCAPTURE` (Windows) and `NSWindow.sharingType = .none` (macOS) to black out the host's physical monitor while keeping the remote stream crystal clear (local emergency exit via `Ctrl+Alt+End` on Windows or `Ctrl+Alt+End` / `Cmd+Ctrl+Option+Esc` on macOS), plus remote lock, restart, and shutdown with confirmation.

### 4. Zero-Config Cloud Sync, Mesh Networking & Daemon Services
- Lightweight zero-dependency Python sync server ([`server/sync/`](server/sync/)) with **invite-code registration**, TOFU TLS certificate pinning, and per-account isolated EasyTier networks (`10.126.126.2..254`).
- System-level background daemons (**`RemoteDeskAgent`** on Windows `LocalSystem`, **`remotedesk-agent.service`** on Ubuntu `systemd`, **`com.remotedesk.agent`** on macOS `launchd`) keep EasyTier and Sunshine running across lock screens and reboots with zero-PIN pairing and optional secondary host security passwords.
- Unified **Engine Center** automatically fetches and manages **Sunshine** and **EasyTier** binaries with mirror acceleration, offline import, and **Velopack** incremental updates on Windows.

---

## Interface Gallery

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/desktop.png" alt="RemoteDesk Desktop Client (Soft Light Theme)" /><br />
      <sub><strong>Desktop Workspace (Soft Light Theme)</strong><br />Unified device list, quick-launch profiles, and native high-refresh streaming</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/ios-preview.png" alt="RemoteDesk iOS and iPadOS Native Controller (Liquid Glass)" /><br />
      <sub><strong>iOS &amp; iPadOS Controller (Liquid Glass)</strong><br />Zero-copy VideoToolbox + Metal rendering, Trackpad/Direct Touch, and Dynamic Capsule</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/images/network.png" alt="Cloud Account Sync and EasyTier P2P Mesh Topology" /><br />
      <sub><strong>Cloud Sync &amp; EasyTier Mesh Nodes</strong><br />Isolated virtual subnets, static virtual IPs, and real-time P2P vs. relay latency</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/images/host.png" alt="Managed Host Control and Privacy Center (Graphite Dark Theme)" /><br />
      <sub><strong>Host Control &amp; Privacy Center (Graphite Dark)</strong><br />Background daemon health, Sunshine GPU encoder detection, and security password lock</sub>
    </td>
  </tr>
</table>

---

## System Architecture

```mermaid
flowchart LR
    subgraph Desktop["Desktop Controllers & Hosts (Windows · macOS · Ubuntu)"]
        DUI["Desktop Client<br/>(WPF · SwiftUI · Avalonia)"]
        DCore["Native StreamCore<br/>(D3D11VA · VideoToolbox · VA-API)"]
        Agent["Background Daemon<br/>(RemoteDeskAgent · systemd · launchd)"]
        SS["Sunshine Host<br/>(HTTPS 47984 · HTTP 47989 · NVENC · VideoToolbox · VA-API)"]
        Bridge["Session Bridge<br/>(Clipboard · Display Restore · WDA Privacy)"]
    end

    subgraph Mobile["Mobile Controllers (iOS 16+ · Android 10+)"]
        MUI["iOS (Liquid Glass) / Android (Compose M3)<br/>(Dynamic Capsule · Touch Engine)"]
        MCore["Static / JNI StreamCore<br/>(VideoToolbox Metal · AMediaCodec)"]
        MET["Embedded EasyTier FFI<br/>(no_tun · port_forward -> 127.0.0.1)"]
    end

    Sync["Self-Hosted Sync Server (server/sync/)<br/>(HTTPS 11020 · Invite Auth · TLS TOFU)"]

    subgraph Mesh["EasyTier Encrypted Mesh (10.126.126.0/24)"]
        ET["P2P Hole Punching &amp; Whitelisted Relay<br/>(TCP+UDP 11010 · WebSocket ws://:11011)"]
    end

    DUI --- DCore
    DUI <-->|"Account &amp; Host Sync"| Sync
    Agent <-->|"25s Heartbeat · Static Virtual IP"| Sync
    MUI --- MCore
    MUI <-->|"Sync (Controller-only)"| Sync
    MCore -->|"LAN Direct or 127.0.0.1"| MET
    MET <==>|"Encrypted Tunnel"| ET
    DCore <==>|"High-Refresh A/V &amp; Input"| ET
    ET <==>|"RTSP 48010 · UDP 47998/48000 · Control"| SS
    DUI <-->|"Zero-PIN Pair · Files · Clipboard"| ET
    MUI <-->|"Zero-PIN Pair · Clipboard · Power"| ET
    ET <-->|"TCP 47999 HMAC-SHA256"| Agent
    Agent <-->|"Local IPC"| Bridge
    Agent --- SS
```

For deeper protocol and networking specifications, see [v2.0 Architecture Design (ZH)](docs/v2-architecture.md) and [Mobile Architecture Design (ZH)](docs/mobile-architecture.md).

---

## Quick Start & Downloads

Download the latest `v2.2.2` binaries from [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest):

| Platform | Package Filename (`v2.2.2`) | Download & Guide |
| --- | --- | --- |
| **Windows 10/11 (`x64`)** | `RemoteDesk.Windows-win-Setup.exe` | [Direct Installer](https://github.com/zhengbaiyang/remote-desk/releases/latest/download/RemoteDesk.Windows-win-Setup.exe) · [All Assets](https://github.com/zhengbaiyang/remote-desk/releases/latest) |
| **macOS 13+ (`Universal2`)** | `RemoteDesk-2.2.2-macos-universal.dmg` | [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [macOS Guide (ZH)](docs/macos-support-guide.md) |
| **Ubuntu LTS (`amd64`)** | `remotedesk_2.2.2_ubuntu24.04_amd64.deb` / `remotedesk_2.2.2_ubuntu22.04_amd64.deb` | [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Ubuntu Guide (ZH)](docs/ubuntu-support-guide.md) |
| **iOS / iPadOS 16+ (`arm64`)** | `RemoteDesk-2.2.2-ios-arm64-unsigned.ipa` | [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [iOS Guide (ZH)](docs/ios-support-guide.md) |
| **Android 10+ (`arm64-v8a`, Preview)** | `RemoteDesk-2.2.2-android-arm64-preview.apk` | [GitHub Releases](https://github.com/zhengbaiyang/remote-desk/releases/latest) · [Android Guide (ZH)](docs/android-support-guide.md) |

<details>
<summary><strong>Platform Install Guides (Ubuntu · macOS · iOS · Android)</strong></summary>

#### Ubuntu 22.04 / 24.04 / 26.04 LTS (`amd64`)
Self-contained `.deb` package—no pre-installed .NET Runtime required:
```bash
sudo apt-get update
# For Ubuntu 22.04 LTS, replace with remotedesk_2.2.2_ubuntu22.04_amd64.deb
sudo apt-get install -y ./remotedesk_2.2.2_ubuntu24.04_amd64.deb
sudo systemctl enable --now remotedesk-agent.service
```
Or use the repository helper script (auto-installs clipboard tools and enables `systemd`):
```bash
bash packaging/linux/install-ubuntu.sh --deb ./remotedesk_2.2.2_ubuntu24.04_amd64.deb --enable-service
```

#### macOS 13+ Universal2 (`arm64` + `x86_64`)
Drag `RemoteDesk.app` from `RemoteDesk-2.2.2-macos-universal.dmg` into `/Applications`, or install with `launchd` daemon setup:
```bash
# Option 1: Install from .dmg and register launchd background daemons
bash packaging/macos/install-macos.sh --dmg ./RemoteDesk-2.2.2-macos-universal.dmg --enable-service

# Option 2: Clear quarantine attribute if opening an unnotarized build directly
xattr -dr com.apple.quarantine /Applications/RemoteDesk.app
open /Applications/RemoteDesk.app
```

#### iOS / iPadOS 16+ Unsigned `.ipa` (AltStore · SideStore · Sideloadly · TrollStore)
1. Download `RemoteDesk-2.2.2-ios-arm64-unsigned.ipa` (optional verify: `shasum -a 256 -c RemoteDesk-2.2.2-ios-arm64-unsigned.ipa.sha256`).
2. Install via your preferred sideloading tool:
   - **AltStore / SideStore**: Import the `.ipa` into the Files app, tap **My Apps -> `+`**, and install (zero `.appex` extensions; consumes only 1 free Apple ID app slot).
   - **Sideloadly**: Drag the `.ipa` into Sideloadly over USB/Wi-Fi, sign with your Apple ID, and click **Start**.
   - **TrollStore**: Share to TrollStore and tap **Install** for permanent installation without 7-day expiry.
3. For AltStore / SideStore / Sideloadly, trust your certificate in **Settings -> General -> VPN & Device Management**, enable **Settings -> Privacy & Security -> Developer Mode**, and allow **Local Network** access when prompted.

#### Android 10+ Preview `.apk` (`arm64-v8a`)
Download `RemoteDesk-2.2.2-android-arm64-preview.apk` (CI-signed and ready to install directly on-device) or install via ADB:
```bash
adb install -r RemoteDesk-2.2.2-android-arm64-preview.apk
```

</details>

### Scenario A: LAN / Campus Network Direct (Zero Server)

1. Install RemoteDesk on both your controller and host devices.
2. On the host, open **Host Control**, ensure **Sunshine** is installed and running via **Engines & Settings**, and copy the displayed LAN IPv4 or IPv6 address.
3. On the controller, go to **Remote Control -> `+ Add`**, enter the host IP, complete the one-time 4-digit Sunshine PIN pair if prompted, and start streaming.

### Scenario B: Cross-Network Cloud Sync (Recommended · 3-Minute Self-Hosted Aliyun Setup)

1. **Deploy the Sync & Relay Node in One Command** (Ubuntu / Alibaba Cloud Linux; see the full walkthrough in [Aliyun Self-Hosted Node Guide (ZH)](docs/aliyun-server-guide.md)):
   ```bash
   git clone https://github.com/zhengbaiyang/remote-desk.git
   cd remote-desk
   bash server/deploy.sh
   ```
   Open the following inbound ports in your cloud security group / firewall:

   | Port | Protocol | Purpose |
   | --- | --- | --- |
   | `11020` | `TCP` | Account registration/login, device sync, and isolated network key distribution (HTTPS) |
   | `11010` | `TCP + UDP` | EasyTier P2P peer discovery, NAT hole punching, and primary private relay |
   | `11011` | `TCP` | EasyTier WebSocket (`ws://`) fallback relay for strict campus/corporate firewalls |

2. **Sign In & Initialize Background Daemon**:
   - On desktop or mobile, open **Network & Account**, enter `https://<SERVER_PUBLIC_IP>:11020`, verify the TOFU TLS fingerprint, and register/sign in with the invite code printed by `deploy.sh`.
   - On desktop hosts, click **Enable Background Service** once to persist EasyTier and Sunshine hosting across reboots and lock screens.
3. **Zero-PIN Auto-Discovery**:
   - All online hosts signed into the same account appear automatically under **My Devices**. Click **Connect** for silent zero-PIN pairing and instant high-refresh streaming.

---

## Shortcuts & Touch Gestures

### Desktop Shortcuts

| Shortcut / Control | Action |
| --- | --- |
| `F11` / `Ctrl + Alt + F` / Toolbar Fullscreen | Toggle between resizable window (`1280×760`) and borderless fullscreen |
| `Ctrl + Alt` | Immediately release pointer lock in **Game Relative Lock** mode |
| `Ctrl + Alt + G` | Toggle between **Office Free Pointer** and **Game Relative Lock** mouse modes (macOS) |
| `Ctrl + Alt + End` / `Cmd + Ctrl + Option + Esc` | Emergency exit from **Physical Privacy Black Screen** on the local Windows or macOS host keyboard |
| Top **Dynamic Capsule** Bar | Send system hotkeys (`Ctrl+Alt+Del`, `Win`, `Win+D`, `Alt+Tab`, `TaskMgr`, `Win+L`), switch quality/audio, or lock/restart/shutdown |
| Drag & Drop / **Send File** | Stream files (up to `200 MB`, SHA-256 verified) to the host's `Downloads\RemoteDesk` directory |

### Mobile Touch Gestures (iOS & Android)

| Gesture / Control | Action |
| --- | --- |
| **Trackpad / Direct Touch** | Switch between relative virtual cursor (**Trackpad**, default) and absolute tap mapping (**Direct Touch**) in the Dynamic Capsule |
| **Single-Finger Tap** | Left click (at virtual cursor in Trackpad mode, or tap coordinates in Direct Touch mode) |
| **Double-Tap & Hold Drag** | Left-button click-and-drag (move windows, select text, drag scrollbars) |
| **Two-Finger Tap** / **Long Press** | Right click (context menu) |
| **Two-Finger Scroll** | Vertical and horizontal mouse wheel scrolling |
| **Pinch Zoom** | Zoom in/out on remote desktop details |
| **Three-Finger Pan** | Smooth viewport panning while zoomed in (`iOS` & touch viewport) |
| **Dynamic Capsule** | Floating, edge-snapping dock for touch mode, orientation lock, UTF-8 keyboard, hotkeys, quality/codec/CAS, clipboard, privacy screen, and power actions |

---

## Build from Source

<details>
<summary><strong>1. Windows Client (.NET 8) &amp; Sync Server Tests</strong></summary>

The repository includes a prebuilt [`RemoteDesk.StreamCore.dll`](src/RemoteDesk/Native/RemoteDesk.StreamCore.dll). With **.NET 8 SDK** and **Python 3.12+** installed:

```powershell
# Build Release client
dotnet build src/RemoteDesk/RemoteDesk.csproj -c Release

# Run cross-platform core, sync, protocol, and host checks
dotnet run --project tests/RemoteDesk.Checks/RemoteDesk.Checks.csproj -c Release

# Run sync server unit tests
python -m unittest discover -s server/sync -p "test_*.py" -v

# Package Windows x64 installer and Velopack feed (outputs to artifacts/releases/2.2.2)
.\packaging\build.ps1
```

</details>

<details>
<summary><strong>2. C++ Native StreamCore (Windows)</strong></summary>

Requires **Visual Studio 2022 Build Tools** (C++ Desktop workload with CMake & Ninja):

```powershell
.\native\fetch_deps.ps1
.\native\build_streamcore.ps1
```

</details>

<details>
<summary><strong>3. Ubuntu 22.04 / 24.04 / 26.04 LTS (.deb)</strong></summary>

Requires **.NET 8 SDK** and native build packages (`build-essential cmake ninja-build pkg-config libssl-dev libavcodec-dev libavutil-dev libswscale-dev libpulse-dev dpkg-dev`):

```bash
bash native/fetch_deps.sh
bash native/build_streamcore_linux.sh
dotnet run --project tests/RemoteDesk.Checks/RemoteDesk.Checks.csproj -c Release
bash packaging/linux/build-deb.sh
```

</details>

<details>
<summary><strong>4. macOS Universal2 (.app / .dmg / .zip)</strong></summary>

Requires **Xcode 15+** (macOS SDK 13.0+; no Homebrew, CMake, FFmpeg, or .NET required):

```bash
bash native/build_streamcore_macos.sh
swift test --package-path src/RemoteDesk.macOS
bash packaging/macos/build_macos_universal.sh --skip-streamcore
```

</details>

<details>
<summary><strong>5. iOS Unsigned .ipa (macOS + Xcode 16+ + Rust)</strong></summary>

Requires **macOS 15 + Xcode 16+** and `rustup target add aarch64-apple-ios`:

```bash
# Dry-run validate Xcode project generator (works on Windows/Linux/macOS)
python3 packaging/ios/generate_xcodeproj.py --dry-run

# Build static StreamCore + EasyTier libs and package dist/ios/RemoteDesk-2.2.2-ios-arm64-unsigned.ipa
bash packaging/ios/build_ios_unsigned_ipa.sh
```

</details>

<details>
<summary><strong>6. Android Signed .apk (JDK 17 + Android SDK/NDK + Rust)</strong></summary>

Requires **JDK 17**, **Android SDK 35 / NDK 27.2.12479018 / CMake 3.22.1**, `protoc`, and `rustup target add aarch64-linux-android`:

```bash
# Fetch native deps, compile libeasytier_ffi.so + JNI StreamCore, run unit tests, and package dist/android/RemoteDesk-2.2.2-android-arm64-preview.apk
bash packaging/android/build_android_apk.sh
```

</details>

---

## License & Acknowledgments

RemoteDesk is open-source software licensed under the **GNU General Public License v3.0 (GPL-3.0)** since v2.0.0. See [LICENSE](LICENSE) for full terms.

| Dependency | Role in RemoteDesk | License |
| --- | --- | --- |
| [`moonlight-common-c`](https://github.com/moonlight-stream/moonlight-common-c) | GameStream / Sunshine streaming protocol & control core | GPL-3.0 |
| [`Sunshine`](https://github.com/LizardByte/Sunshine) | High-refresh host desktop capture & hardware encoding server | GPL-3.0 |
| [`EasyTier`](https://github.com/EasyTier/EasyTier) | Decentralized P2P NAT traversal, private relay & `no_tun` mesh engine | Apache-2.0 |
| [`Opus`](https://github.com/xiph/opus) | Ultra-low-latency audio codec | 3-Clause BSD |
| [`Velopack`](https://github.com/velopack/velopack) | Windows installer & delta update framework | MIT |

---

<p align="center">
  <strong>RemoteDesk 2.2</strong> · Built for Windows, macOS, Ubuntu, iOS &amp; Android · <a href="README.md">中文文档</a>
</p>
