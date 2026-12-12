# RemoteDesk 协作指南

适用于整个仓库。开始前阅读用户的任务描述、最近提交和目标平台的构建脚本。默认用中文沟通。面向用户的安装步骤和版本变化同步更新 [中文 README](README.md) 和 [英文 README](README.en.md)。

## 开始工作

1. 在仓库根目录执行 `git status -sb`、`git diff --stat`、`git diff --cached --stat` 和 `git log -5 --oneline`。记录已有改动，区分本次任务、其他协作者的工作和生成物。按文件或补丁暂存，避免覆盖其他人的修改。
2. 先确定控制端、被控端、操作系统、版本、连接方式和复现动作。画面、键鼠、剪贴板和设备列表走不同通道。先确认故障影响哪一条，再改对应模块。
3. 参考 [桌面架构](docs/v2-architecture.md)、[移动端架构](docs/mobile-architecture.md) 和 `docs/*-support-guide.md`。实际入口、参数和构建产物以当前源码、`packaging/` 和 `.github/workflows/` 为准。

## 代码地图

| 要改的功能 | 主要入口 |
| --- | --- |
| Windows 启动与连接 | `src/RemoteDesk/App.xaml.cs` 分派 GUI、守护服务和桌面桥接进程。`MainWindow.Account.cs` 建立会话，`MainWindow.Host.cs` 管理被控设置 |
| Windows 串流窗口 | `src/RemoteDesk/Stream/RemoteSessionWindow.xaml.cs` 管理会话、菜单、心跳和断开清理。`RemoteOverlayWindow` 管理全屏工具栏，`StreamVideoHost.cs` 处理 HWND 和输入，`NativeStreamBridge.cs` 调用原生库 |
| 桌面公共逻辑 | `src/RemoteDesk/Core/` 保存协议、配对、配置、分辨率和输入策略。`src/RemoteDesk.Core/RemoteDesk.Core.csproj` 链接这些文件供 Linux 和测试使用。共享逻辑不要引入 WPF 依赖 |
| Windows 被控端 | `Core/AgentPeerServer.cs` → `Service/HostSystemOperations.cs` → `Service/InteractiveSessionBridge.cs`。系统服务与交互桌面分属不同会话，防窥、显示器和剪贴板操作在交互桌面执行 |
| 视频、音频和输入传输 | `src/RemoteDesk.StreamCore/stream_core_api.h` 定义 ABI，`stream_core.cpp` 管理 Moonlight 连接。Windows 使用 `d3d11_mf_video.cpp` 和 `opus_wasapi_audio.cpp`。平台编译入口在 `native/` |
| Linux | `src/RemoteDesk.Linux/Views/` 为 Avalonia UI，`src/RemoteDesk.Agent.Linux/` 为守护进程和会话桥接 |
| Apple 平台 | `src/RemoteDesk.macOS/Sources/` 包含 App、Agent 和 Swift 共享库 RemoteDeskCore。`src/RemoteDesk.iOS/Sources/` 复用该库，Xcode 工程由 `packaging/ios/generate_xcodeproj.py` 生成 |
| Android | `src/RemoteDesk.Android/app/src/main/java/com/remotedesk/android/` 下的 `ui/session/`、`gamestream/`、`storage/`。JNI 和解码器在 StreamCore |
| 网络与服务端 | Sunshine 提供串流，EasyTier 提供组网。账号、设备发现和租约见 `server/sync/app.py` 与各端同步客户端。设备间控制接口见 `AgentProtocol.cs`、`AgentPeerClient.cs` 和 `AgentPeerServer.cs` |

## 跨端约定和容易回归的行为

- 协议改动检查 C#、Swift 和 Kotlin 的字段名、空值、默认值及旧端兼容。新增状态用可选字段，区分未知和关闭。保留请求签名、身份校验、独占锁、心跳和异常断开清理。
- 串流尺寸与物理显示模式分开。默认保持被控端分辨率和刷新率。`autoMatchResolutionOptIn` 表示用户主动选择，旧字段曾默认写入 true。修改时同时覆盖新装、旧配置迁移、显式开启后保存、断开恢复。
- 防窥遮罩保持鼠标穿透、不激活窗口、从采集中排除。保留被控端本地 Ctrl+Alt+End 紧急解除。状态查询只读，切换失败及时撤销遮罩。测试用本人可控的设备，避免遮住正在使用的桌面。
- 工具栏操作同时考虑窗口和全屏两套 XAML。菜单和本地输入框需要暂停远端键盘输入。失焦、丢失鼠标捕获、切换会话和关闭时释放按键。异步返回先核对当前会话，防止旧结果覆盖重连后的状态。
- 原生 ABI 变更核对导出名、调用约定、结构体布局及相关平台绑定。不要在原生回调中同步停止或等待自身线程。避免在网络收包线程执行可能阻塞的显示操作。优化积压时保留解码依赖帧。
- 不提交真实账号、令牌、邀请码、证书私钥、`server/.env`、`server/data/` 和本机设置。日志隐藏敏感字段。构建目录、第三方源码、Android 的 `.gradle/`、`.cxx/`、`app/build/` 和生成的 `jniLibs/` 留在本地。Windows 的 `src/RemoteDesk/Native/RemoteDesk.StreamCore.dll` 已纳入 Git，修改对应原生代码后要重新生成并核对。

## 构建与验证

从仓库根目录执行与变更有关的检查。首次使用先还原依赖。Moonlight 版本由 `native/moonlight-common-c.rev` 固定。升级时核对上游 `PlatformCrypto.h` 与 Windows、Apple、Android 三份实现，并更新子模块和 Windows DLL。常用检查如下。

```sh
dotnet run --project tests/RemoteDesk.Checks -c Release
python -m unittest discover -s server/sync -p "test_*.py" -v
git diff --check
```

| 平台 | 工具与命令 |
| --- | --- |
| Windows x64 | .NET 8 SDK、VS 2022 Build Tools 的 C++、Windows SDK、CMake 和 Ninja。首次原生构建运行 `./native/fetch_deps.ps1`，然后 `./native/build_streamcore.ps1` 和 `dotnet build src/RemoteDesk -c Release`。单独运行 dotnet build 只复制已有 DLL |
| Ubuntu | 在对应发行版按 `.github/workflows/linux-ubuntu.yml` 安装依赖，运行 `bash native/fetch_deps.sh`、`bash native/build_streamcore_linux.sh`、`dotnet build src/RemoteDesk.Linux -c Release` 和 `dotnet build src/RemoteDesk.Agent.Linux -c Release` |
| macOS | `bash native/build_streamcore_macos.sh`、`swift test --package-path src/RemoteDesk.macOS`、`bash packaging/macos/build_macos_universal.sh --skip-streamcore` |
| iOS | 可先执行 `python packaging/ios/generate_xcodeproj.py --dry-run`。真机构建在 macOS 选用 iOS 26.1 或以上 SDK，执行 `bash packaging/ios/build_ios_unsigned_ipa.sh`。运行时兼容分支仍支持旧系统 |
| Android | JDK 17、Gradle 8.11.1，SDK 和 NDK 版本见 `app/build.gradle.kts`。运行 `gradle -p src/RemoteDesk.Android :app:testDebugUnitTest`。完整构建用 `bash packaging/android/build_android_apk.sh` |

共享策略和协议的回归用例放入 `tests/RemoteDesk.Checks/`。Swift 测试在 `src/RemoteDesk.macOS/Tests/`，Android 测试在 `app/src/test/`。本机缺少目标系统时，核对对应 GitHub Actions 的提交 SHA 和结果。编译、单元测试和双机实测分别记录。

### 远控回归清单

1. 双机记录原分辨率和刷新率，以不同尺寸串流，切换画质、重连、正常断开、异常断开，确认默认不改变桌面模式。显式开启自动匹配后验证恢复。
2. 在窗口和全屏反复开关防窥。核对物理屏幕、远端画面、点击、滚轮、拖动和文字输入。被控端本地解除后点「刷新」，确认状态同步且不会重新开启防窥。
3. 快速拖动到窗口外再松手，测试 Alt+Tab、菜单开关、输入法切换、游戏锁鼠及 Ctrl+Alt 释放。确认无粘键、重复输入或本地菜单输入泄漏。
4. 测试刷新、重连和退出。记录编码器、分辨率、帧率、RTT、解码耗时、掉帧增量及网络环境。确认会话锁和遮罩已清理。

## 发布流程

1. 用户要求发布时，先查 `git fetch origin --tags`、`gh release list`、`git status -sb`。确认远端分支、下一个版本和将要发布的提交。保留已有发布及标签。
2. 以 `src/RemoteDesk/RemoteDesk.csproj` 的 Version 为基准。用 `git grep -n -F '旧版本号' -- src packaging .github README.md README.en.md docs` 清点各项目版本、Agent 常量、Gradle、脚本回退值、界面、徽章和示例文件名。保留历史说明、测试样例和第三方依赖版本。
3. 检查 `git diff --cached --check` 和暂存文件清单。推送后用 `gh run list --commit <SHA>` 找到对应运行。Windows 在本地执行 `./packaging/build.ps1`，产物位于 `artifacts/releases/<版本>/`。核对 Setup.exe、完整 nupkg 和 releases.win.json 中的版本、文件名、大小及哈希。
4. main 的四个工作流提供 Ubuntu 22.04 和 24.04 的 amd64 deb、macOS Universal2 dmg 和 zip、iOS 未签名 ipa、Android arm64 Preview apk。Linux 只上传 Actions 产物，需用 `gh run download <运行ID> --dir <独立目录>` 提取。其他三个工作流在 v* 标签上还能自动创建 Release 或覆盖同名附件，发布前检查触发条件，避免重复上传。
5. 发布说明列出用户可见变化、升级影响、平台限制及验证范围。按平台核对每个包和对应的 .sha256，避免把各平台同名的 SHA256SUMS.txt 混在一起。用同一提交创建版本标签和 Release。发布后复查 Latest、标签 SHA、下载链接、Windows 更新源及附件完整性。
6. 交接时说明已推送的提交、Release 链接、已通过与未执行的验证、残留的本地改动。遇到失败记录工作流链接、失败步骤和可复现命令。
