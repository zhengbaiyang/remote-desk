import Foundation
import Darwin
import RemoteDeskCore

public struct LaunchdUnitStatus: Codable, Equatable, Sendable {
    public var label: String
    public var domain: String
    public var plistPath: String
    public var installed: Bool
    public var loaded: Bool
    public var running: Bool
    public var pid: Int?

    public init(
        label: String,
        domain: String,
        plistPath: String,
        installed: Bool,
        loaded: Bool,
        running: Bool,
        pid: Int? = nil
    ) {
        self.label = label
        self.domain = domain
        self.plistPath = plistPath
        self.installed = installed
        self.loaded = loaded
        self.running = running
        self.pid = pid
    }
}

public struct LaunchdServicesStatus: Codable, Equatable, Sendable {
    public var systemDaemon: LaunchdUnitStatus
    public var userAgent: LaunchdUnitStatus

    public init(systemDaemon: LaunchdUnitStatus, userAgent: LaunchdUnitStatus) {
        self.systemDaemon = systemDaemon
        self.userAgent = userAgent
    }
}

public struct LaunchdOperationResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var message: String
    public var usedElevation: Bool

    public init(ok: Bool, message: String, usedElevation: Bool = false) {
        self.ok = ok
        self.message = message
        self.usedElevation = usedElevation
    }
}

/// Manages macOS `launchd` services:
/// - System LaunchDaemon (`com.remotedesk.agent`, `--system-service`) for EasyTier `utun`, Sunshine, IPC & PeerServer.
/// - User LaunchAgent (`com.remotedesk.useragent`, `--session-bridge`, `LimitLoadToSessionType = Aqua`) for desktop clipboard/display/privacy.
public final class LaunchdServiceManager: @unchecked Sendable {
    public static let defaultExecutablePath = "/Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent"
    public static let defaultSystemPlistPath = "/Library/LaunchDaemons/\(AgentIpcConstants.serviceLabel).plist"
    public static let defaultSystemLogDirectory = "/Library/Logs/RemoteDesk"
    public static let defaultWorkingDirectory = "/Library/Application Support/RemoteDesk"
    public static let defaultPathEnv = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    public let daemonLabel: String
    public let userAgentLabel: String
    public let daemonPlistPath: String
    public let userAgentPlistPath: String
    public let systemWorkingDirectory: String
    public let systemLogDirectory: String
    public let userUid: uid_t

    private let commandRunner: ShellCommandRunning
    private let isRootProvider: @Sendable () -> Bool

    public init(
        daemonLabel: String = AgentIpcConstants.serviceLabel,
        userAgentLabel: String = AgentIpcConstants.userAgentLabel,
        daemonPlistPath: String = LaunchdServiceManager.defaultSystemPlistPath,
        userAgentPlistPath: String? = nil,
        systemWorkingDirectory: String = LaunchdServiceManager.defaultWorkingDirectory,
        systemLogDirectory: String = LaunchdServiceManager.defaultSystemLogDirectory,
        userUid: uid_t = getuid(),
        commandRunner: ShellCommandRunning = ProcessCommandRunner(),
        isRootProvider: @escaping @Sendable () -> Bool = { AgentIpcConstants.isRoot() }
    ) {
        self.daemonLabel = daemonLabel
        self.userAgentLabel = userAgentLabel
        self.daemonPlistPath = daemonPlistPath
        self.userAgentPlistPath = userAgentPlistPath ?? Self.defaultUserAgentPlistPath(label: userAgentLabel)
        self.systemWorkingDirectory = systemWorkingDirectory
        self.systemLogDirectory = systemLogDirectory
        self.userUid = userUid
        self.commandRunner = commandRunner
        self.isRootProvider = isRootProvider
    }

    public static func defaultUserAgentPlistPath(label: String = AgentIpcConstants.userAgentLabel) -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
            .path
    }

    public var systemDomain: String { "system" }
    public var userGuiDomain: String { "gui/\(userUid)" }

    // MARK: - Plist Generation

    public func generateLaunchDaemonPlistData(executablePath: String) throws -> Data {
        let dict: [String: Any] = [
            "Label": daemonLabel,
            "ProgramArguments": [executablePath, "--system-service"],
            "WorkingDirectory": systemWorkingDirectory,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 5,
            "ProcessType": "Interactive",
            "SoftResourceLimits": ["NumberOfFiles": 16384],
            "HardResourceLimits": ["NumberOfFiles": 16384],
            "EnvironmentVariables": ["PATH": Self.defaultPathEnv],
            "StandardOutPath": "\(systemLogDirectory)/agent.stdout.log",
            "StandardErrorPath": "\(systemLogDirectory)/agent.stderr.log",
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    public func generateLaunchAgentPlistData(executablePath: String) throws -> Data {
        let dict: [String: Any] = [
            "Label": userAgentLabel,
            "LimitLoadToSessionType": "Aqua",
            "ProgramArguments": [executablePath, "--session-bridge"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 5,
            "ProcessType": "Interactive",
            "EnvironmentVariables": ["PATH": Self.defaultPathEnv],
            "StandardOutPath": "/tmp/\(userAgentLabel).stdout.log",
            "StandardErrorPath": "/tmp/\(userAgentLabel).stderr.log",
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    public func generateLaunchDaemonPlistXml(executablePath: String) throws -> String {
        let data = try generateLaunchDaemonPlistData(executablePath: executablePath)
        guard let xml = String(data: data, encoding: .utf8) else {
            throw RemoteDeskError.ioError("生成 LaunchDaemon plist UTF-8 文本失败。")
        }
        return xml
    }

    public func generateLaunchAgentPlistXml(executablePath: String) throws -> String {
        let data = try generateLaunchAgentPlistData(executablePath: executablePath)
        guard let xml = String(data: data, encoding: .utf8) else {
            throw RemoteDeskError.ioError("生成 LaunchAgent plist UTF-8 文本失败。")
        }
        return xml
    }

    // MARK: - Status

    public func getStatus() -> LaunchdServicesStatus {
        let daemonStatus = queryUnitStatus(label: daemonLabel, domain: systemDomain, plistPath: daemonPlistPath)
        let userStatus = queryUnitStatus(label: userAgentLabel, domain: userGuiDomain, plistPath: userAgentPlistPath)
        return LaunchdServicesStatus(systemDaemon: daemonStatus, userAgent: userStatus)
    }

    public func queryUnitStatus(label: String, domain: String, plistPath: String) -> LaunchdUnitStatus {
        let installed = FileManager.default.fileExists(atPath: plistPath)
        let res = commandRunner.run(
            executablePath: "/bin/launchctl",
            arguments: ["print", "\(domain)/\(label)"],
            timeoutSeconds: 5.0
        )

        guard res.succeeded else {
            return LaunchdUnitStatus(
                label: label,
                domain: domain,
                plistPath: plistPath,
                installed: installed,
                loaded: false,
                running: false,
                pid: nil
            )
        }

        let (running, pid) = Self.parseLaunchctlPrintOutput(res.stdout)
        return LaunchdUnitStatus(
            label: label,
            domain: domain,
            plistPath: plistPath,
            installed: installed,
            loaded: true,
            running: running,
            pid: pid
        )
    }

    public static func parseLaunchctlPrintOutput(_ output: String) -> (running: Bool, pid: Int?) {
        var running = false
        var pid: Int?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("state =") {
                let stateVal = line.dropFirst("state =".count).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if stateVal == "running" {
                    running = true
                }
            } else if line.hasPrefix("pid =") {
                let pidStr = line.dropFirst("pid =".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = Int(pidStr), parsed > 0 {
                    pid = parsed
                    running = true
                }
            }
        }
        return (running, pid)
    }

    // MARK: - Install / Uninstall / Start / Stop

    public func install(
        executablePath: String? = nil,
        startImmediately: Bool = true,
        installUserAgent: Bool = true
    ) -> LaunchdOperationResult {
        let resolvedExe = resolveExecutablePath(explicit: executablePath)
        let daemonXml: String
        let agentXml: String
        do {
            daemonXml = try generateLaunchDaemonPlistXml(executablePath: resolvedExe)
            agentXml = try generateLaunchAgentPlistXml(executablePath: resolvedExe)
        } catch {
            return LaunchdOperationResult(ok: false, message: "生成 launchd 配置失败：\(error.localizedDescription)")
        }

        var usedElevation = false

        // 1. Install LaunchDaemon (system domain)
        if isRootProvider() {
            do {
                try FileManager.default.createDirectory(atPath: systemWorkingDirectory, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(atPath: systemLogDirectory, withIntermediateDirectories: true)
                let plistDir = URL(fileURLWithPath: daemonPlistPath).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: plistDir, withIntermediateDirectories: true)
                try Data(daemonXml.utf8).write(to: URL(fileURLWithPath: daemonPlistPath), options: .atomic)
                _ = chmod(daemonPlistPath, 0o644)
            } catch {
                return LaunchdOperationResult(ok: false, message: "写入 LaunchDaemon 配置失败：\(error.localizedDescription)")
            }

            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(systemDomain)/\(daemonLabel)"], timeoutSeconds: 8.0)
            let bootstrap = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootstrap", systemDomain, daemonPlistPath], timeoutSeconds: 10.0)
            if !bootstrap.succeeded {
                return LaunchdOperationResult(
                    ok: false,
                    message: "加载系统守护服务失败：\(Self.summarizeError(bootstrap))"
                )
            }
            if startImmediately {
                _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["kickstart", "-k", "\(systemDomain)/\(daemonLabel)"], timeoutSeconds: 8.0)
            }
        } else {
            usedElevation = true
            let tempPlist = FileManager.default.temporaryDirectory
                .appendingPathComponent("rd-daemon-\(UUID().uuidString).plist")
            defer { try? FileManager.default.removeItem(at: tempPlist) }

            do {
                try Data(daemonXml.utf8).write(to: tempPlist, options: .atomic)
            } catch {
                return LaunchdOperationResult(ok: false, message: "创建临时 LaunchDaemon 配置文件失败：\(error.localizedDescription)")
            }

            let plistParent = URL(fileURLWithPath: daemonPlistPath).deletingLastPathComponent().path
            var cmds: [String] = [
                "mkdir -p \(Self.shellSingleQuote(systemWorkingDirectory)) \(Self.shellSingleQuote(systemLogDirectory)) \(Self.shellSingleQuote(plistParent))",
                "cp \(Self.shellSingleQuote(tempPlist.path)) \(Self.shellSingleQuote(daemonPlistPath))",
                "chown root:wheel \(Self.shellSingleQuote(daemonPlistPath))",
                "chmod 644 \(Self.shellSingleQuote(daemonPlistPath))",
                "/bin/launchctl bootout \(Self.shellSingleQuote("\(systemDomain)/\(daemonLabel)")) >/dev/null 2>&1 || true",
                "/bin/launchctl bootstrap \(Self.shellSingleQuote(systemDomain)) \(Self.shellSingleQuote(daemonPlistPath))",
            ]
            if startImmediately {
                cmds.append("/bin/launchctl kickstart -k \(Self.shellSingleQuote("\(systemDomain)/\(daemonLabel)"))")
            }

            let elevated = runElevatedShellScript(cmds.joined(separator: " && "))
            if !elevated.succeeded {
                return LaunchdOperationResult(
                    ok: false,
                    message: "管理员授权安装系统守护服务失败：\(Self.summarizeError(elevated))",
                    usedElevation: true
                )
            }
        }

        // 2. Install User LaunchAgent (Aqua session bridge)
        if installUserAgent && userUid != 0 {
            do {
                let agentDir = URL(fileURLWithPath: userAgentPlistPath).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
                try Data(agentXml.utf8).write(to: URL(fileURLWithPath: userAgentPlistPath), options: .atomic)
                _ = chmod(userAgentPlistPath, 0o644)

                _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(userGuiDomain)/\(userAgentLabel)"], timeoutSeconds: 8.0)
                let agentBoot = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootstrap", userGuiDomain, userAgentPlistPath], timeoutSeconds: 10.0)
                if agentBoot.succeeded && startImmediately {
                    _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["kickstart", "-k", "\(userGuiDomain)/\(userAgentLabel)"], timeoutSeconds: 8.0)
                }
            } catch {
                return LaunchdOperationResult(
                    ok: true,
                    message: "已安装系统守护服务（\(daemonLabel)），但用户会话桥接（\(userAgentLabel)）配置失败：\(error.localizedDescription)",
                    usedElevation: usedElevation
                )
            }
        }

        return LaunchdOperationResult(
            ok: true,
            message: startImmediately
                ? "已安装并启动 RemoteDesk 后台守护服务（\(daemonLabel) / \(userAgentLabel)）。"
                : "已安装 RemoteDesk 后台守护服务（\(daemonLabel) / \(userAgentLabel)）。",
            usedElevation: usedElevation
        )
    }

    public func uninstall(purgeData: Bool = false) -> LaunchdOperationResult {
        var usedElevation = false

        // 1. Stop and remove User LaunchAgent first (non-privileged)
        if userUid != 0 {
            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(userGuiDomain)/\(userAgentLabel)"], timeoutSeconds: 8.0)
            try? FileManager.default.removeItem(atPath: userAgentPlistPath)
        }

        // 2. Stop and remove System LaunchDaemon
        if isRootProvider() {
            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(systemDomain)/\(daemonLabel)"], timeoutSeconds: 8.0)
            try? FileManager.default.removeItem(atPath: daemonPlistPath)
            if purgeData {
                try? FileManager.default.removeItem(atPath: systemWorkingDirectory)
                try? FileManager.default.removeItem(atPath: systemLogDirectory)
            }
        } else {
            usedElevation = true
            var cmds: [String] = [
                "/bin/launchctl bootout \(Self.shellSingleQuote("\(systemDomain)/\(daemonLabel)")) >/dev/null 2>&1 || true",
                "rm -f \(Self.shellSingleQuote(daemonPlistPath))",
            ]
            if purgeData {
                cmds.append("rm -rf \(Self.shellSingleQuote(systemWorkingDirectory)) \(Self.shellSingleQuote(systemLogDirectory))")
            }
            let elevated = runElevatedShellScript(cmds.joined(separator: " && "))
            if !elevated.succeeded {
                return LaunchdOperationResult(
                    ok: false,
                    message: "管理员授权卸载系统守护服务失败：\(Self.summarizeError(elevated))",
                    usedElevation: true
                )
            }
        }

        return LaunchdOperationResult(
            ok: true,
            message: purgeData
                ? "已停止并卸载 RemoteDesk 后台守护服务，并清理系统数据目录。"
                : "已停止并卸载 RemoteDesk 后台守护服务。",
            usedElevation: usedElevation
        )
    }

    public func start() -> LaunchdOperationResult {
        let daemonInstalled = FileManager.default.fileExists(atPath: daemonPlistPath)
        guard daemonInstalled else {
            return LaunchdOperationResult(
                ok: false,
                message: "未找到系统守护服务配置（\(daemonPlistPath)），请先执行 service install。"
            )
        }

        var usedElevation = false
        if isRootProvider() {
            let boot = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootstrap", systemDomain, daemonPlistPath], timeoutSeconds: 8.0)
            let kick = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["kickstart", "-k", "\(systemDomain)/\(daemonLabel)"], timeoutSeconds: 8.0)
            if !boot.succeeded && !kick.succeeded {
                return LaunchdOperationResult(ok: false, message: "启动系统守护服务失败：\(Self.summarizeError(kick))")
            }
        } else {
            usedElevation = true
            let script = [
                "/bin/launchctl bootstrap \(Self.shellSingleQuote(systemDomain)) \(Self.shellSingleQuote(daemonPlistPath)) >/dev/null 2>&1 || true",
                "/bin/launchctl kickstart -k \(Self.shellSingleQuote("\(systemDomain)/\(daemonLabel)"))",
            ].joined(separator: " && ")
            let elevated = runElevatedShellScript(script)
            if !elevated.succeeded {
                return LaunchdOperationResult(
                    ok: false,
                    message: "管理员授权启动系统守护服务失败：\(Self.summarizeError(elevated))",
                    usedElevation: true
                )
            }
        }

        if userUid != 0 && FileManager.default.fileExists(atPath: userAgentPlistPath) {
            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootstrap", userGuiDomain, userAgentPlistPath], timeoutSeconds: 8.0)
            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["kickstart", "-k", "\(userGuiDomain)/\(userAgentLabel)"], timeoutSeconds: 8.0)
        }

        return LaunchdOperationResult(ok: true, message: "已启动 RemoteDesk 后台守护服务。", usedElevation: usedElevation)
    }

    public func stop() -> LaunchdOperationResult {
        var usedElevation = false

        if userUid != 0 {
            _ = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(userGuiDomain)/\(userAgentLabel)"], timeoutSeconds: 8.0)
        }

        if isRootProvider() {
            let res = commandRunner.run(executablePath: "/bin/launchctl", arguments: ["bootout", "\(systemDomain)/\(daemonLabel)"], timeoutSeconds: 8.0)
            if !res.succeeded && !res.stderr.localizedCaseInsensitiveContains("Could not find service") && !res.stderr.contains("No such process") {
                return LaunchdOperationResult(ok: false, message: "停止系统守护服务失败：\(Self.summarizeError(res))")
            }
        } else {
            usedElevation = true
            let script = "/bin/launchctl bootout \(Self.shellSingleQuote("\(systemDomain)/\(daemonLabel)")) >/dev/null 2>&1 || true"
            let elevated = runElevatedShellScript(script)
            if !elevated.succeeded {
                return LaunchdOperationResult(
                    ok: false,
                    message: "管理员授权停止系统守护服务失败：\(Self.summarizeError(elevated))",
                    usedElevation: true
                )
            }
        }

        return LaunchdOperationResult(ok: true, message: "已停止 RemoteDesk 后台守护服务。", usedElevation: usedElevation)
    }

    // MARK: - Elevation & Quoting Helpers

    public func buildOsascriptElevationArguments(shellScript: String) -> [String] {
        let escaped = Self.appleScriptEscape(shellScript)
        return ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
    }

    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runElevatedShellScript(_ shellScript: String) -> CommandExecutionResult {
        let args = buildOsascriptElevationArguments(shellScript: shellScript)
        return commandRunner.run(executablePath: "/usr/bin/osascript", arguments: args, timeoutSeconds: 60.0)
    }

    private func resolveExecutablePath(explicit: String?) -> String {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if FileManager.default.isExecutableFile(atPath: Self.defaultExecutablePath) {
            return Self.defaultExecutablePath
        }
        if let arg0 = CommandLine.arguments.first, !arg0.isEmpty {
            let resolved = URL(fileURLWithPath: arg0).standardizedFileURL.path
            if FileManager.default.isExecutableFile(atPath: resolved) {
                return resolved
            }
        }
        return Self.defaultExecutablePath
    }

    private static func summarizeError(_ result: CommandExecutionResult) -> String {
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty { return out }
        return result.timedOut ? "命令执行超时" : "退出码 \(result.exitCode)"
    }
}
