import Foundation

public enum AutoPairStatus: String, Equatable, Sendable {
    case succeeded
    case needSecurityPin
    case invalidSecurityPin
    case failed
}

public struct AutoPairResult: Equatable, Sendable {
    public let status: AutoPairStatus
    public let message: String

    public var isSuccess: Bool { status == .succeeded }

    public init(status: AutoPairStatus, message: String) {
        self.status = status
        self.message = message
    }
}

public final class AutoPairOrchestrator: @unchecked Sendable {
    private let peerClient: AgentPeerClient

    public init(peerClient: AgentPeerClient = AgentPeerClient()) {
        self.peerClient = peerClient
    }

    private enum PinSubmitInterrupt: Error {
        case pinAuthFailure(AutoPairResult)
        case reprovisionRetry(String)
        case fatal(String)
    }

    public func nativeAutoPair(
        gsClient: GameStreamClient,
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        clientName: String,
        securityPin: String?
    ) async -> AutoPairResult {
        let (infoOk, info, infoErr) = await peerClient.getInfo(
            targetHost: targetHost,
            agentPort: agentPort,
            agentAuthKey: agentAuthKey
        )

        guard infoOk, var peerInfo = info else {
            return AutoPairResult(
                status: .failed,
                message: infoErr ?? "无法访问目标电脑的守护服务，请确认目标电脑已开启「后台守护服务」和「允许本机被控」。"
            )
        }

        if !peerInfo.sunshineReady {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let (retryOk, retryInfo, _) = await peerClient.getInfo(
                targetHost: targetHost,
                agentPort: agentPort,
                agentAuthKey: agentAuthKey
            )
            if retryOk, let retryInfo {
                peerInfo = retryInfo
            }
            if !peerInfo.sunshineReady {
                return AutoPairResult(
                    status: .failed,
                    message: "目标电脑的高刷被控端（Sunshine）尚未启动或安装，请在目标电脑确认「允许本机被控」并等待自动配置完成。"
                )
            }
        }

        if peerInfo.securityPinRequired && (securityPin == nil || securityPin!.isEmpty) {
            return AutoPairResult(
                status: .needSecurityPin,
                message: "目标电脑已开启独立安全密码验证，请输入安全密码后继续连接。"
            )
        }

        if let serverInfo = try? await gsClient.getServerInfo(host: targetHost),
           serverInfo.pairStatus == 1 {
            return AutoPairResult(status: .succeeded, message: "目标主机已完成配对。")
        }

        let agentVersionEmpty = peerInfo.agentVersion?.isEmpty ?? true

        for round in 0..<2 {
            let pin = String(format: "%04d", Int.random(in: 0..<10_000))
            do {
                let (paired, message) = try await gsClient.pairWithPin(
                    host: targetHost,
                    pin: pin,
                    onPinReady: { [peerClient] in
                        var lastErrorMessage: String? = nil
                        for _ in 0..<6 {
                            if Task.isCancelled { throw CancellationError() }
                            let resp = await peerClient.submitPairPin(
                                targetHost: targetHost,
                                agentPort: agentPort,
                                agentAuthKey: agentAuthKey,
                                pin: pin,
                                clientName: clientName,
                                securityPin: securityPin
                            )
                            if resp.ok { return }

                            lastErrorMessage = resp.message
                            if resp.error == "SECURITY_PIN_REQUIRED" {
                                throw PinSubmitInterrupt.pinAuthFailure(
                                    AutoPairResult(status: .needSecurityPin, message: resp.message ?? "需要输入独立安全密码。")
                                )
                            }
                            if resp.error == "INVALID_SECURITY_PIN" {
                                throw PinSubmitInterrupt.pinAuthFailure(
                                    AutoPairResult(status: .invalidSecurityPin, message: resp.message ?? "独立安全密码错误。")
                                )
                            }
                            if resp.error == AgentIpcConstants.errorSunshineReprovisionedRetry {
                                throw PinSubmitInterrupt.reprovisionRetry(resp.message ?? "Sunshine 已自动修复并重启，正在重新发起配对。")
                            }
                            if resp.error == "HOST_MODE_DISABLED" ||
                               (resp.message?.contains("未开启「允许本机被控」") == true) {
                                throw PinSubmitInterrupt.fatal(resp.message ?? "目标电脑未开启「允许本机被控」。")
                            }
                            if let msg = resp.message,
                               msg.contains("HTTP 400"),
                               !msg.localizedCaseInsensitiveContains("CSRF"),
                               agentVersionEmpty {
                                throw PinSubmitInterrupt.fatal("目标电脑的 RemoteDesk 版本过旧（暂不支持 Sunshine 2026 配对接口），请先将目标电脑的 RemoteDesk 更新到最新版本后重试。")
                            }
                            try? await Task.sleep(nanoseconds: 450_000_000)
                        }
                        throw PinSubmitInterrupt.fatal(lastErrorMessage ?? "向目标节点自动提交 PIN 超时，请稍后重试。")
                    }
                )
                return AutoPairResult(status: paired ? .succeeded : .failed, message: message)
            } catch PinSubmitInterrupt.pinAuthFailure(let authRes) {
                return authRes
            } catch PinSubmitInterrupt.reprovisionRetry(let retryMsg) {
                if round == 0 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                return AutoPairResult(status: .failed, message: retryMsg)
            } catch PinSubmitInterrupt.fatal(let fatalMsg) {
                return AutoPairResult(status: .failed, message: fatalMsg)
            } catch {
                return AutoPairResult(status: .failed, message: error.localizedDescription)
            }
        }

        return AutoPairResult(status: .failed, message: "自动配对未能完成，请稍后重试。")
    }
}
