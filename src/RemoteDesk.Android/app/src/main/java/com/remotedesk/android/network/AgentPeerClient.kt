package com.remotedesk.android.network

import com.remotedesk.android.models.AgentClipboardDto
import com.remotedesk.android.models.AgentClipboardSetRequestDto
import com.remotedesk.android.models.AgentClipboardSetResponseDto
import com.remotedesk.android.models.AgentDisplayApplyRequestDto
import com.remotedesk.android.models.AgentDisplayApplyResultDto
import com.remotedesk.android.models.AgentDisplayStateDto
import com.remotedesk.android.models.AgentFileUploadResultDto
import com.remotedesk.android.models.AgentPairRequestDto
import com.remotedesk.android.models.AgentPairResponseDto
import com.remotedesk.android.models.AgentPeerInfoDto
import com.remotedesk.android.models.AgentPowerRequestDto
import com.remotedesk.android.models.AgentPowerResultDto
import com.remotedesk.android.models.AgentPrivacyRequestDto
import com.remotedesk.android.models.AgentPrivacyResultDto
import com.remotedesk.android.models.AgentSessionClaimRequestDto
import com.remotedesk.android.models.AgentSessionClaimResponseDto
import com.remotedesk.android.models.AgentSessionReleaseRequestDto
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.security.AgentHmacAuth
import com.remotedesk.android.security.CryptoHexHelpers
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.net.Proxy
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlin.math.roundToLong

data class AgentInfoResult(
    val ok: Boolean,
    val info: AgentPeerInfoDto? = null,
    val error: String? = null,
)

data class AgentClipboardResult(
    val ok: Boolean,
    val clipboard: AgentClipboardDto? = null,
    val error: String? = null,
)

data class AgentDisplayStateResult(
    val ok: Boolean,
    val display: AgentDisplayStateDto? = null,
    val error: String? = null,
)

class AgentPeerClient(
    customClient: OkHttpClient? = null,
) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    private val client: OkHttpClient = customClient ?: OkHttpClient.Builder()
        .proxy(Proxy.NO_PROXY)
        .connectTimeout(DEFAULT_REQUEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        .readTimeout(DEFAULT_REQUEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        .writeTimeout(DEFAULT_REQUEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        .build()

    suspend fun getInfo(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        timeoutOverrideSeconds: Double? = null,
    ): AgentInfoResult {
        return try {
            val baseUrl = buildBaseUrl(targetHost, agentPort)
            val path = "/agent/v1/info"
            val req = buildSignedRequest(
                method = "GET",
                baseUrl = baseUrl,
                path = path,
                bodyBytes = ByteArray(0),
                authKey = agentAuthKey,
            )
            val callClient = clientWithTimeout(timeoutOverrideSeconds ?: DEFAULT_REQUEST_TIMEOUT_SECONDS)
            callClient.newCall(req).awaitResponse().use { resp ->
                val bodyStr = resp.body?.string().orEmpty()
                if (!resp.isSuccessful) {
                    return AgentInfoResult(false, null, extractErrorMessage(bodyStr, resp.code))
                }
                val parsed = try {
                    json.decodeFromString<AgentPeerInfoDto>(bodyStr)
                } catch (_: Exception) {
                    null
                }
                if (parsed != null) {
                    AgentInfoResult(true, parsed, null)
                } else {
                    AgentInfoResult(false, null, "目标节点返回了无效的状态响应。")
                }
            }
        } catch (_: SocketTimeoutException) {
            AgentInfoResult(false, null, "无法连接目标节点控制服务（连接超时）。")
        } catch (e: Exception) {
            AgentInfoResult(false, null, "无法连接目标节点控制服务（${e.message ?: "网络错误"}）。")
        }
    }

    suspend fun submitPairPin(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        pin: String,
        clientName: String,
        securityPin: String? = null,
    ): AgentPairResponseDto {
        return try {
            val baseUrl = buildBaseUrl(targetHost, agentPort)
            val path = "/agent/v1/pair"
            val bodyBytes = json.encodeToString(
                AgentPairRequestDto(pin = pin, clientName = clientName, securityPin = securityPin),
            ).toByteArray(Charsets.UTF_8)
            val req = buildSignedRequest(
                method = "POST",
                baseUrl = baseUrl,
                path = path,
                bodyBytes = bodyBytes,
                authKey = agentAuthKey,
            )
            clientWithTimeout(22.0).newCall(req).awaitResponse().use { resp ->
                val bodyStr = resp.body?.string().orEmpty()
                val parsed = try {
                    json.decodeFromString<AgentPairResponseDto>(bodyStr)
                } catch (_: Exception) {
                    null
                }
                if (parsed != null) return parsed
                if (resp.isSuccessful) {
                    return AgentPairResponseDto(ok = true, error = null, message = "配对请求已完成。")
                }
                AgentPairResponseDto(
                    ok = false,
                    error = "HTTP_${resp.code}",
                    message = "目标节点返回错误（HTTP ${resp.code}）。",
                )
            }
        } catch (e: Exception) {
            AgentPairResponseDto(
                ok = false,
                error = "NETWORK_ERROR",
                message = "无法连接到目标节点的自动配对服务：${e.message ?: "网络错误"}",
            )
        }
    }

    suspend fun claimSession(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        sessionId: String,
        controllerDeviceKey: String,
        controllerName: String,
    ): AgentSessionClaimResponseDto {
        return try {
            val baseUrl = buildBaseUrl(targetHost, agentPort)
            val path = "/agent/v1/session/claim"
            val bodyBytes = json.encodeToString(
                AgentSessionClaimRequestDto(
                    sessionId = sessionId,
                    controllerDeviceKey = controllerDeviceKey,
                    controllerName = controllerName,
                ),
            ).toByteArray(Charsets.UTF_8)
            val req = buildSignedRequest(
                method = "POST",
                baseUrl = baseUrl,
                path = path,
                bodyBytes = bodyBytes,
                authKey = agentAuthKey,
            )
            clientWithTimeout(DEFAULT_REQUEST_TIMEOUT_SECONDS).newCall(req).awaitResponse().use { resp ->
                if (resp.code == 404) {
                    return AgentSessionClaimResponseDto(ok = true, unsupported = true)
                }
                val bodyStr = resp.body?.string().orEmpty()
                val parsed = try {
                    json.decodeFromString<AgentSessionClaimResponseDto>(bodyStr)
                } catch (_: Exception) {
                    null
                }
                if (resp.code == 409) {
                    return AgentSessionClaimResponseDto(
                        ok = false,
                        error = parsed?.error ?: "HOST_BUSY",
                        message = parsed?.message ?: "目标设备当前处于远控占用状态。",
                    )
                }
                if (!resp.isSuccessful) {
                    return AgentSessionClaimResponseDto(
                        ok = false,
                        error = parsed?.error ?: "HTTP_${resp.code}",
                        message = parsed?.message ?: extractErrorMessage(bodyStr, resp.code),
                    )
                }
                parsed ?: AgentSessionClaimResponseDto(ok = true)
            }
        } catch (e: Exception) {
            AgentSessionClaimResponseDto(
                ok = false,
                error = "NETWORK_ERROR",
                message = "无法确认目标设备会话状态：${e.message ?: "网络错误"}",
            )
        }
    }

    suspend fun releaseSession(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        sessionId: String,
    ) {
        sendSignedJson<AgentSessionReleaseRequestDto, AgentSessionClaimResponseDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/session/release",
            payload = AgentSessionReleaseRequestDto(sessionId = sessionId),
            agentAuthKey = agentAuthKey,
            timeoutSeconds = 4.0,
        )
    }

    suspend fun getClipboard(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
    ): AgentClipboardResult {
        val (ok, data, err) = sendSignedJson<EmptyBody, AgentClipboardDto>(
            method = "GET",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/clipboard",
            payload = null,
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return AgentClipboardResult(ok = ok, clipboard = data, error = err)
    }

    suspend fun setClipboard(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        payload: AgentClipboardSetRequestDto,
    ): AgentClipboardSetResponseDto {
        val (ok, data, err) = sendSignedJson<AgentClipboardSetRequestDto, AgentClipboardSetResponseDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/clipboard",
            payload = payload,
            agentAuthKey = agentAuthKey,
            timeoutSeconds = 15.0,
        )
        return data ?: AgentClipboardSetResponseDto(
            ok = ok,
            sha256 = null,
            error = if (ok) null else "NETWORK_ERROR",
            message = err,
        )
    }

    suspend fun uploadFile(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        localFile: File,
    ): AgentFileUploadResultDto {
        if (!localFile.exists() || !localFile.isFile) {
            return AgentFileUploadResultDto(ok = false, error = "FILE_NOT_FOUND", message = "找不到要发送的本地文件。")
        }
        val fileSize = localFile.length()
        if (fileSize > MAX_UPLOAD_BYTES) {
            return AgentFileUploadResultDto(ok = false, error = "FILE_TOO_LARGE", message = "单次发送文件不能超过 200 MB。")
        }

        return try {
            val baseUrl = buildBaseUrl(targetHost, agentPort)
            val path = "/agent/v1/files/upload"
            val leafName = localFile.name
            val encodedName = Base64.getEncoder().encodeToString(leafName.toByteArray(Charsets.UTF_8))
            val sha256Hex = computeStreamingSha256(localFile)

            val ts = System.currentTimeMillis() / 1000L
            val nonce = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
            val sig = AgentHmacAuth.computeSignatureFromBodyHash(
                authKey = agentAuthKey,
                method = "POST",
                path = path,
                timestamp = ts,
                nonce = nonce,
                bodySha256Hex = sha256Hex,
            )

            val req = Request.Builder()
                .url(baseUrl + path)
                .post(localFile.readBytes().toRequestBody(OCTET_STREAM_MEDIA_TYPE))
                .header(AgentHmacAuth.HEADER_TIMESTAMP, ts.toString())
                .header(AgentHmacAuth.HEADER_NONCE, nonce)
                .header(AgentHmacAuth.HEADER_SIGNATURE, sig)
                .header(AgentHmacAuth.HEADER_FILE_NAME, encodedName)
                .header(AgentHmacAuth.HEADER_FILE_SHA256, sha256Hex)
                .build()

            clientWithTimeout(DEFAULT_UPLOAD_TIMEOUT_SECONDS).newCall(req).awaitResponse().use { resp ->
                val bodyStr = resp.body?.string().orEmpty()
                val parsed = try {
                    json.decodeFromString<AgentFileUploadResultDto>(bodyStr)
                } catch (_: Exception) {
                    null
                }
                if (parsed != null) return parsed
                if (resp.isSuccessful) {
                    return AgentFileUploadResultDto(
                        ok = true,
                        fileName = leafName,
                        sizeBytes = fileSize,
                        sha256 = sha256Hex,
                    )
                }
                AgentFileUploadResultDto(
                    ok = false,
                    error = "HTTP_${resp.code}",
                    message = extractErrorMessage(bodyStr, resp.code),
                )
            }
        } catch (e: Exception) {
            AgentFileUploadResultDto(
                ok = false,
                error = "UPLOAD_FAILED",
                message = "发送文件失败：${e.message ?: "网络错误"}",
            )
        }
    }

    suspend fun getDisplayState(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
    ): AgentDisplayStateResult {
        val (ok, data, err) = sendSignedJson<EmptyBody, AgentDisplayStateDto>(
            method = "GET",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/display",
            payload = null,
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return AgentDisplayStateResult(ok = ok, display = data, error = err)
    }

    suspend fun applyDisplayMode(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        width: Int,
        height: Int,
        refreshRate: Int,
        sessionId: String? = null,
    ): AgentDisplayApplyResultDto {
        val (ok, data, err) = sendSignedJson<AgentDisplayApplyRequestDto, AgentDisplayApplyResultDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/display/apply",
            payload = AgentDisplayApplyRequestDto(width, height, refreshRate, sessionId),
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return data ?: AgentDisplayApplyResultDto(
            ok = ok,
            changed = false,
            error = if (ok) null else "NETWORK_ERROR",
            message = err,
        )
    }

    suspend fun restoreDisplayMode(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
    ): AgentDisplayApplyResultDto {
        val (ok, data, err) = sendSignedJson<EmptyBody, AgentDisplayApplyResultDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/display/restore",
            payload = EmptyBody(),
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return data ?: AgentDisplayApplyResultDto(
            ok = ok,
            changed = false,
            error = if (ok) null else "NETWORK_ERROR",
            message = err,
        )
    }

    suspend fun setPrivacyScreen(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        enabled: Boolean,
    ): AgentPrivacyResultDto {
        val (ok, data, err) = sendSignedJson<AgentPrivacyRequestDto, AgentPrivacyResultDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/privacy",
            payload = AgentPrivacyRequestDto(enabled = enabled),
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return data ?: AgentPrivacyResultDto(
            ok = ok,
            enabled = enabled,
            error = if (ok) null else "NETWORK_ERROR",
            message = err,
        )
    }

    suspend fun executePowerAction(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        action: String,
    ): AgentPowerResultDto {
        val (ok, data, err) = sendSignedJson<AgentPowerRequestDto, AgentPowerResultDto>(
            method = "POST",
            targetHost = targetHost,
            agentPort = agentPort,
            path = "/agent/v1/power",
            payload = AgentPowerRequestDto(action = action),
            agentAuthKey = agentAuthKey,
            timeoutSeconds = DEFAULT_REQUEST_TIMEOUT_SECONDS,
        )
        return data ?: AgentPowerResultDto(
            ok = ok,
            action = action,
            error = if (ok) null else "NETWORK_ERROR",
            message = err,
        )
    }

    private suspend inline fun <reified P, reified R> sendSignedJson(
        method: String,
        targetHost: String,
        agentPort: Int,
        path: String,
        payload: P?,
        agentAuthKey: String,
        timeoutSeconds: Double,
    ): Triple<Boolean, R?, String?> {
        return try {
            val baseUrl = buildBaseUrl(targetHost, agentPort)
            val bodyBytes = if (payload != null) {
                json.encodeToString(payload).toByteArray(Charsets.UTF_8)
            } else {
                ByteArray(0)
            }
            val req = buildSignedRequest(
                method = method,
                baseUrl = baseUrl,
                path = path,
                bodyBytes = bodyBytes,
                authKey = agentAuthKey,
            )
            clientWithTimeout(timeoutSeconds).newCall(req).awaitResponse().use { resp ->
                val bodyStr = resp.body?.string().orEmpty()
                val parsed = try {
                    json.decodeFromString<R>(bodyStr)
                } catch (_: Exception) {
                    null
                }
                if (!resp.isSuccessful) {
                    return Triple(false, parsed, extractErrorMessage(bodyStr, resp.code))
                }
                if (parsed != null) {
                    Triple(true, parsed, null)
                } else {
                    Triple(false, null, "目标节点返回了无效的响应数据。")
                }
            }
        } catch (e: Exception) {
            Triple(false, null, "请求节点接口失败：${e.message ?: "网络错误"}")
        }
    }

    private fun clientWithTimeout(timeoutSeconds: Double): OkHttpClient {
        val ms = (timeoutSeconds * 1000.0).roundToLong().coerceAtLeast(500L)
        if (ms == DEFAULT_REQUEST_TIMEOUT_MS) return client
        return client.newBuilder()
            .connectTimeout(ms, TimeUnit.MILLISECONDS)
            .readTimeout(ms, TimeUnit.MILLISECONDS)
            .writeTimeout(ms, TimeUnit.MILLISECONDS)
            .build()
    }

    private fun buildBaseUrl(targetHost: String, agentPort: Int): String {
        val formattedHost = DeviceProfile.formatHostForUri(targetHost)
        return "http://$formattedHost:$agentPort"
    }

    private fun buildSignedRequest(
        method: String,
        baseUrl: String,
        path: String,
        bodyBytes: ByteArray,
        authKey: String,
    ): Request {
        val ts = System.currentTimeMillis() / 1000L
        val nonce = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
        val sig = AgentHmacAuth.computeSignature(
            authKey = authKey,
            method = method,
            path = path,
            timestamp = ts,
            nonce = nonce,
            body = bodyBytes,
        )

        val builder = Request.Builder()
            .url(baseUrl + path)
            .header(AgentHmacAuth.HEADER_TIMESTAMP, ts.toString())
            .header(AgentHmacAuth.HEADER_NONCE, nonce)
            .header(AgentHmacAuth.HEADER_SIGNATURE, sig)

        when (method.uppercase()) {
            "GET" -> builder.get()
            "POST" -> {
                val media = if (bodyBytes.isNotEmpty()) JSON_MEDIA_TYPE else null
                builder.post(bodyBytes.toRequestBody(media))
            }
            else -> {
                val media = if (bodyBytes.isNotEmpty()) JSON_MEDIA_TYPE else null
                builder.method(method.uppercase(), bodyBytes.toRequestBody(media))
            }
        }
        return builder.build()
    }

    private fun extractErrorMessage(bodyStr: String, statusCode: Int): String {
        val parsed = try {
            json.decodeFromString<AgentPairResponseDto>(bodyStr)
        } catch (_: Exception) {
            null
        }
        if (!parsed?.message.isNullOrEmpty()) {
            return parsed!!.message!!
        }
        return "目标节点返回错误（HTTP $statusCode）。"
    }

    private fun computeStreamingSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(64 * 1024)
        file.inputStream().use { input ->
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                digest.update(buf, 0, read)
            }
        }
        return CryptoHexHelpers.toLowerHex(digest.digest())
    }

    @Serializable
    private class EmptyBody

    companion object {
        const val MAX_UPLOAD_BYTES: Long = 200L * 1024L * 1024L
        private const val DEFAULT_REQUEST_TIMEOUT_SECONDS = 8.0
        private const val DEFAULT_REQUEST_TIMEOUT_MS = 8000L
        private const val DEFAULT_UPLOAD_TIMEOUT_SECONDS = 120.0
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()
        private val OCTET_STREAM_MEDIA_TYPE = "application/octet-stream".toMediaType()
    }
}
