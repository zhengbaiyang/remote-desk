package com.remotedesk.android.gamestream

import com.remotedesk.android.models.AgentIpcConstants
import com.remotedesk.android.network.AgentPeerClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlin.random.Random

enum class AutoPairStatus {
    Succeeded,
    NeedSecurityPin,
    InvalidSecurityPin,
    Failed,
}

data class AutoPairResult(
    val status: AutoPairStatus,
    val message: String,
) {
    val isSuccess: Boolean get() = status == AutoPairStatus.Succeeded
}

class AutoPairOrchestrator(
    private val peerClient: AgentPeerClient = AgentPeerClient(),
) {
    private sealed class PinSubmitInterrupt(message: String) : Exception(message) {
        class PinAuthFailure(val result: AutoPairResult) : PinSubmitInterrupt(result.message)
        class ReprovisionRetry(val retryMessage: String) : PinSubmitInterrupt(retryMessage)
        class Fatal(val fatalMessage: String) : PinSubmitInterrupt(fatalMessage)
    }

    suspend fun nativeAutoPair(
        gsClient: GameStreamClient,
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        clientName: String,
        securityPin: String?,
    ): AutoPairResult {
        val infoRes = peerClient.getInfo(
            targetHost = targetHost,
            agentPort = agentPort,
            agentAuthKey = agentAuthKey,
        )

        var peerInfo = infoRes.info
        if (!infoRes.ok || peerInfo == null) {
            return AutoPairResult(
                status = AutoPairStatus.Failed,
                message = infoRes.error
                    ?: "无法访问目标电脑的守护服务，请确认目标电脑已开启「后台守护服务」和「允许本机被控」。",
            )
        }

        if (!peerInfo.sunshineReady) {
            delay(2000L)
            val retryRes = peerClient.getInfo(
                targetHost = targetHost,
                agentPort = agentPort,
                agentAuthKey = agentAuthKey,
            )
            if (retryRes.ok && retryRes.info != null) {
                peerInfo = retryRes.info
            }
            if (!peerInfo.sunshineReady) {
                return AutoPairResult(
                    status = AutoPairStatus.Failed,
                    message = "目标电脑的高刷被控端（Sunshine）尚未启动或安装，请在目标电脑确认「允许本机被控」并等待自动配置完成。",
                )
            }
        }

        if (peerInfo.securityPinRequired && securityPin.isNullOrEmpty()) {
            return AutoPairResult(
                status = AutoPairStatus.NeedSecurityPin,
                message = "目标电脑已开启独立安全密码验证，请输入安全密码后继续连接。",
            )
        }

        val currentServerInfo = try {
            gsClient.getServerInfo(targetHost)
        } catch (_: Exception) {
            null
        }
        if (currentServerInfo?.pairStatus == 1) {
            return AutoPairResult(status = AutoPairStatus.Succeeded, message = "目标主机已完成配对。")
        }

        val agentVersionEmpty = peerInfo.agentVersion.isNullOrEmpty()

        for (round in 0 until 2) {
            val pin = String.format("%04d", Random.nextInt(10_000))
            try {
                val outcome = gsClient.pairWithPin(
                    host = targetHost,
                    pin = pin,
                    onPinReady = {
                        var lastErrorMessage: String? = null
                        for (attempt in 0 until 6) {
                            val resp = peerClient.submitPairPin(
                                targetHost = targetHost,
                                agentPort = agentPort,
                                agentAuthKey = agentAuthKey,
                                pin = pin,
                                clientName = clientName,
                                securityPin = securityPin,
                            )
                            if (resp.ok) return@pairWithPin

                            lastErrorMessage = resp.message
                            when (resp.error) {
                                "SECURITY_PIN_REQUIRED" -> throw PinSubmitInterrupt.PinAuthFailure(
                                    AutoPairResult(
                                        status = AutoPairStatus.NeedSecurityPin,
                                        message = resp.message ?: "需要输入独立安全密码。",
                                    ),
                                )
                                "INVALID_SECURITY_PIN" -> throw PinSubmitInterrupt.PinAuthFailure(
                                    AutoPairResult(
                                        status = AutoPairStatus.InvalidSecurityPin,
                                        message = resp.message ?: "独立安全密码错误。",
                                    ),
                                )
                                AgentIpcConstants.ERROR_SUNSHINE_REPROVISIONED_RETRY -> throw PinSubmitInterrupt.ReprovisionRetry(
                                    resp.message ?: "Sunshine 已自动修复并重启，正在重新发起配对。",
                                )
                            }
                            if (resp.error == "HOST_MODE_DISABLED" ||
                                resp.message?.contains("未开启「允许本机被控」") == true
                            ) {
                                throw PinSubmitInterrupt.Fatal(resp.message ?: "目标电脑未开启「允许本机被控」。")
                            }
                            val msg = resp.message
                            if (msg != null &&
                                msg.contains("HTTP 400") &&
                                !msg.contains("CSRF", ignoreCase = true) &&
                                agentVersionEmpty
                            ) {
                                throw PinSubmitInterrupt.Fatal(
                                    "目标电脑的 RemoteDesk 版本过旧（暂不支持 Sunshine 2026 配对接口），请先将目标电脑的 RemoteDesk 更新到最新版本后重试。",
                                )
                            }
                            delay(450L)
                        }
                        throw PinSubmitInterrupt.Fatal(lastErrorMessage ?: "向目标节点自动提交 PIN 超时，请稍后重试。")
                    },
                )
                return AutoPairResult(
                    status = if (outcome.success) AutoPairStatus.Succeeded else AutoPairStatus.Failed,
                    message = outcome.message,
                )
            } catch (e: PinSubmitInterrupt.PinAuthFailure) {
                return e.result
            } catch (e: PinSubmitInterrupt.ReprovisionRetry) {
                if (round == 0) {
                    delay(300L)
                    continue
                }
                return AutoPairResult(status = AutoPairStatus.Failed, message = e.retryMessage)
            } catch (e: PinSubmitInterrupt.Fatal) {
                return AutoPairResult(status = AutoPairStatus.Failed, message = e.fatalMessage)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                return AutoPairResult(status = AutoPairStatus.Failed, message = e.message ?: "自动配对失败。")
            }
        }

        return AutoPairResult(status = AutoPairStatus.Failed, message = "自动配对未能完成，请稍后重试。")
    }
}
