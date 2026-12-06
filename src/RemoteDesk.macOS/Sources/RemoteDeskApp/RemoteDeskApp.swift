import SwiftUI
import AppKit
import RemoteDeskCore

@MainActor
public final class RemoteDeskAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        if let outDir = Self.parseScreenshotOutDirectory() {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                if let vm = self?.viewModel {
                    await Self.captureVerificationScreenshots(vm: vm, outputDir: outDir)
                }
                NSApp.terminate(nil)
            }
            return
        }

        NSApp.activate(ignoringOtherApps: true)
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for win in NSApp.windows where !(win is NSPanel) {
                win.makeKeyAndOrderFront(nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        viewModel?.prepareForApplicationTermination()
    }

    // MARK: - Optional `--screenshot-out <dir>` Visual Verification Helper

    private static func parseScreenshotOutDirectory() -> URL? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--screenshot-out"), idx + 1 < args.count else {
            return nil
        }
        let raw = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    private static func captureVerificationScreenshots(vm: AppViewModel, outputDir: URL) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let originalTab = vm.selectedTab
        let originalTheme = vm.themeMode

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "RemoteDesk"
        let hosting = NSHostingView(rootView: MainContentView().environmentObject(vm))
        hosting.frame = NSRect(x: 0, y: 0, width: 1180, height: 780)
        window.contentView = hosting
        window.orderFrontRegardless()

        let themes: [(String, AppThemeMode)] = [("light", .light), ("dark", .dark)]
        for (themeTag, mode) in themes {
            vm.themeMode = mode
            window.appearance = (mode == .dark) ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
            for tab in SidebarTab.allCases {
                vm.selectedTab = tab
                hosting.layoutSubtreeIfNeeded()
                try? await Task.sleep(nanoseconds: 180_000_000)

                if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: rep)
                    if let png = rep.representation(using: .png, properties: [:]) {
                        let outURL = outputDir.appendingPathComponent("\(themeTag)-\(tab.rawValue).png")
                        try? png.write(to: outURL, options: .atomic)
                        print("Saved screenshot: \(outURL.path)")
                    }
                }
            }
        }

        vm.selectedTab = originalTab
        vm.themeMode = originalTheme
        window.close()
    }
}

@main
public struct RemoteDeskApp: App {
    @NSApplicationDelegateAdaptor(RemoteDeskAppDelegate.self) private var appDelegate
    @StateObject private var vm = AppViewModel()
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Scene {
        WindowGroup("RemoteDesk", id: "main") {
            MainContentView()
                .environmentObject(vm)
                .onAppear {
                    appDelegate.viewModel = vm
                }
        }
        .defaultSize(width: 1180, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新增远程设备…") {
                    vm.selectedTab = .remote
                    vm.presentAddDeviceSheet()
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandMenu("视图") {
                Button("远程控制") { vm.selectedTab = .remote }.keyboardShortcut("1", modifiers: [.command])
                Button("网络节点") { vm.selectedTab = .network }.keyboardShortcut("2", modifiers: [.command])
                Button("本机被控") { vm.selectedTab = .host }.keyboardShortcut("3", modifiers: [.command])
                Button("引擎与设置") { vm.selectedTab = .engines }.keyboardShortcut("4", modifiers: [.command])
                Divider()
                Button("切换浅色 / 深色主题") { vm.toggleLightDarkTheme() }.keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra("RemoteDesk", systemImage: "display.2") {
            VStack(alignment: .leading, spacing: 4) {
                Text("RemoteDesk v\(AppViewModel.appVersion)")
                    .font(.headline)
                Text(vm.localPrimaryIpDisplay)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("核心就绪 \(vm.readyEngineCount)/3 · \(vm.sunshineRunning ? "Sunshine 运行中" : "Sunshine 未运行")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            Divider()

            Toggle("允许本机被控", isOn: Binding(
                get: { vm.hostModeEnabled },
                set: { enabled in
                    guard enabled != vm.hostModeEnabled else { return }
                    Task { await vm.toggleHostMode(enabled) }
                }
            ))
            .disabled(vm.isHostModeBusy || vm.isSunshineActionBusy)

            Button("打开主窗口") {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("刷新状态") {
                Task { await vm.refreshAllRuntimeState(includeCloudSync: true) }
            }

            Divider()

            Button("退出 RemoteDesk") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: [.command])
        }
    }
}
