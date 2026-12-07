package com.remotedesk.android.network

import com.remotedesk.android.models.AccountMeshConfig
import com.remotedesk.android.models.AccountUserInfo
import com.remotedesk.android.models.RemoteDeskException
import com.remotedesk.android.models.SyncApiException
import com.remotedesk.android.models.SyncAuthResult
import com.remotedesk.android.models.SyncCheckinRequest
import com.remotedesk.android.models.SyncCheckinResult
import com.remotedesk.android.models.SyncDevicesResult
import com.remotedesk.android.models.SyncHealthResponse
import com.remotedesk.android.models.SyncProfileResult
import com.remotedesk.android.models.SyncSessionLeaseResult
import com.remotedesk.android.models.SyncedDeviceInfo
import com.remotedesk.android.security.TofuTlsPinning
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.net.Proxy
import java.net.URI
import java.net.URLEncoder
import java.util.concurrent.TimeUnit

data class SyncHealthResult(
    val health: SyncHealthResponse,
    val observedThumbprint: String? = null,
)

class SyncApiClient(
    private val customClient: OkHttpClient? = null,
) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    suspend fun checkHealth(
        serverUrl: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = true,
    ): SyncHealthResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val (payload, observed) = sendJson<SyncHealthResponse>(
            baseUrl = baseUrl,
            method = "GET",
            path = "/api/v1/health",
            token = null,
            bodyJson = null,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncHealthResult(health = payload, observedThumbprint = observed)
    }

    suspend fun register(
        serverUrl: String,
        username: String,
        password: String,
        inviteCode: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = true,
    ): SyncAuthResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val bodyJson = json.encodeToString(RegisterBody(username, password, inviteCode))
        val (dto, observed) = sendJson<AuthWireDto>(
            baseUrl = baseUrl,
            method = "POST",
            path = "/api/v1/auth/register",
            token = null,
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncAuthResult(
            token = dto.token,
            user = dto.user,
            meshConfig = dto.meshConfig,
            observedCertThumbprint = observed,
        )
    }

    suspend fun login(
        serverUrl: String,
        username: String,
        password: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = true,
    ): SyncAuthResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val bodyJson = json.encodeToString(LoginBody(username, password))
        val (dto, observed) = sendJson<AuthWireDto>(
            baseUrl = baseUrl,
            method = "POST",
            path = "/api/v1/auth/login",
            token = null,
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncAuthResult(
            token = dto.token,
            user = dto.user,
            meshConfig = dto.meshConfig,
            observedCertThumbprint = observed,
        )
    }

    suspend fun logout(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?,
    ) {
        val baseUrl = normalizeServerUrl(serverUrl)
        sendJson<OkWireDto>(
            baseUrl = baseUrl,
            method = "POST",
            path = "/api/v1/auth/logout",
            token = sessionToken,
            bodyJson = "{}",
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = false,
        )
    }

    suspend fun getProfile(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): SyncProfileResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val (dto, observed) = sendJson<ProfileWireDto>(
            baseUrl = baseUrl,
            method = "GET",
            path = "/api/v1/account/profile",
            token = sessionToken,
            bodyJson = null,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncProfileResult(
            user = dto.user,
            meshConfig = dto.meshConfig,
            observedCertThumbprint = observed,
        )
    }

    suspend fun checkinDevice(
        serverUrl: String,
        sessionToken: String,
        requestBody: SyncCheckinRequest,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): SyncCheckinResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val bodyJson = json.encodeToString(requestBody)
        val (dto, observed) = sendJson<CheckinWireDto>(
            baseUrl = baseUrl,
            method = "POST",
            path = "/api/v1/devices/checkin",
            token = sessionToken,
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncCheckinResult(
            device = dto.device,
            devices = dto.devices,
            serverTimeUtc = dto.serverTimeUtc,
            observedCertThumbprint = observed,
        )
    }

    suspend fun checkinController(
        serverUrl: String,
        sessionToken: String,
        requestBody: SyncCheckinRequest,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): SyncCheckinResult {
        val controllerBody = requestBody.copy(
            sunshineReady = false,
            controllable = false,
            deviceRole = "controller",
        )
        val baseUrl = normalizeServerUrl(serverUrl)
        val bodyJson = json.encodeToString(controllerBody)
        val (dto, observed) = sendJson<CheckinWireDto>(
            baseUrl = baseUrl,
            method = "POST",
            path = "/api/v1/controllers/checkin",
            token = sessionToken,
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return SyncCheckinResult(
            device = dto.device,
            devices = dto.devices,
            serverTimeUtc = dto.serverTimeUtc,
            observedCertThumbprint = observed,
        )
    }

    suspend fun getDevices(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): SyncDevicesResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        val (dto, _) = sendJson<SyncDevicesResult>(
            baseUrl = baseUrl,
            method = "GET",
            path = "/api/v1/devices",
            token = sessionToken,
            bodyJson = null,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return dto
    }

    suspend fun renameDevice(
        serverUrl: String,
        sessionToken: String,
        deviceId: String,
        newName: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): SyncedDeviceInfo {
        val cleanId = deviceId.trim()
        if (cleanId.isEmpty()) {
            throw RemoteDeskException.ValidationError("设备 ID 不能为空。")
        }
        val escapedId = URLEncoder.encode(cleanId, "UTF-8").replace("+", "%20")
        val baseUrl = normalizeServerUrl(serverUrl)
        val bodyJson = json.encodeToString(RenameDeviceBody(newName))
        val (dto, _) = sendJson<DeviceWrapWireDto>(
            baseUrl = baseUrl,
            method = "PATCH",
            path = "/api/v1/devices/$escapedId",
            token = sessionToken,
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return dto.device
    }

    suspend fun deleteDevice(
        serverUrl: String,
        sessionToken: String,
        deviceId: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean = false,
    ): List<SyncedDeviceInfo>? {
        val cleanId = deviceId.trim()
        if (cleanId.isEmpty()) {
            throw RemoteDeskException.ValidationError("设备 ID 不能为空。")
        }
        val escapedId = URLEncoder.encode(cleanId, "UTF-8").replace("+", "%20")
        val baseUrl = normalizeServerUrl(serverUrl)
        val (dto, _) = sendJson<DeleteDeviceWireDto>(
            baseUrl = baseUrl,
            method = "DELETE",
            path = "/api/v1/devices/$escapedId",
            token = sessionToken,
            bodyJson = null,
            expectedThumbprint = expectedThumbprint,
            allowTrustOnFirstUse = allowTrustOnFirstUse,
        )
        return dto.devices
    }

    suspend fun acquireRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        targetDeviceKey: String,
        expectedThumbprint: String?,
    ): SyncSessionLeaseResult {
        val bodyJson = json.encodeToString(
            SessionAcquireBody(sessionId, controllerDeviceKey, targetDeviceKey),
        )
        return sendSessionLease(
            serverUrl = serverUrl,
            sessionToken = sessionToken,
            path = "/api/v1/sessions/acquire",
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
        )
    }

    suspend fun heartbeatRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        targetDeviceKey: String,
        expectedThumbprint: String?,
    ): SyncSessionLeaseResult {
        val bodyJson = json.encodeToString(
            SessionAcquireBody(sessionId, controllerDeviceKey, targetDeviceKey),
        )
        return sendSessionLease(
            serverUrl = serverUrl,
            sessionToken = sessionToken,
            path = "/api/v1/sessions/heartbeat",
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
        )
    }

    suspend fun releaseRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        expectedThumbprint: String?,
    ): SyncSessionLeaseResult {
        val bodyJson = json.encodeToString(
            SessionReleaseBody(sessionId, controllerDeviceKey),
        )
        return sendSessionLease(
            serverUrl = serverUrl,
            sessionToken = sessionToken,
            path = "/api/v1/sessions/release",
            bodyJson = bodyJson,
            expectedThumbprint = expectedThumbprint,
        )
    }

    private suspend fun sendSessionLease(
        serverUrl: String,
        sessionToken: String,
        path: String,
        bodyJson: String,
        expectedThumbprint: String?,
    ): SyncSessionLeaseResult {
        val baseUrl = normalizeServerUrl(serverUrl)
        return try {
            val (dto, _) = sendJson<SessionLeaseWireDto>(
                baseUrl = baseUrl,
                method = "POST",
                path = path,
                token = sessionToken,
                bodyJson = bodyJson,
                expectedThumbprint = expectedThumbprint,
                allowTrustOnFirstUse = false,
            )
            SyncSessionLeaseResult(
                ok = dto.ok,
                unsupportedByServer = false,
                errorCode = null,
                message = null,
                devices = dto.devices,
                serverTimeUtc = dto.serverTimeUtc,
            )
        } catch (err: SyncApiException.ApiError) {
            when (err.statusCode) {
                409 -> SyncSessionLeaseResult(
                    ok = false,
                    unsupportedByServer = false,
                    errorCode = err.errorCode,
                    message = err.message,
                    devices = null,
                    serverTimeUtc = 0L,
                )
                404 -> SyncSessionLeaseResult(
                    ok = true,
                    unsupportedByServer = true,
                    errorCode = null,
                    message = null,
                    devices = null,
                    serverTimeUtc = 0L,
                )
                else -> throw err
            }
        }
    }

    private suspend inline fun <reified T> sendJson(
        baseUrl: String,
        method: String,
        path: String,
        token: String?,
        bodyJson: String?,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Boolean,
    ): Pair<T, String?> {
        val requestBuilder = Request.Builder()
            .url(baseUrl + path)

        if (!token.isNullOrBlank()) {
            requestBuilder.header("Authorization", "Bearer $token")
        }

        val reqBody = bodyJson?.toRequestBody(JSON_MEDIA_TYPE)
        when (method.uppercase()) {
            "GET" -> requestBuilder.get()
            "DELETE" -> if (reqBody != null) requestBuilder.delete(reqBody) else requestBuilder.delete()
            "POST" -> requestBuilder.post(reqBody ?: ByteArray(0).toRequestBody(null))
            "PATCH" -> requestBuilder.patch(reqBody ?: ByteArray(0).toRequestBody(null))
            else -> requestBuilder.method(method.uppercase(), reqBody)
        }

        val pinning: TofuTlsPinning?
        val client: OkHttpClient
        if (customClient != null) {
            client = customClient
            pinning = null
        } else {
            val p = TofuTlsPinning(
                expectedThumbprint = expectedThumbprint,
                allowTrustOnFirstUse = allowTrustOnFirstUse,
            )
            pinning = p
            client = p.configureOkHttpBuilder(
                OkHttpClient.Builder()
                    .proxy(Proxy.NO_PROXY)
                    .connectTimeout(DEFAULT_TIMEOUT_SECONDS, TimeUnit.SECONDS)
                    .readTimeout(DEFAULT_TIMEOUT_SECONDS, TimeUnit.SECONDS)
                    .writeTimeout(DEFAULT_TIMEOUT_SECONDS, TimeUnit.SECONDS),
            ).build()
        }

        val response = try {
            client.newCall(requestBuilder.build()).awaitResponse()
        } catch (err: Exception) {
            val mismatch = pinning?.mismatch
            if (mismatch != null) {
                throw SyncApiException.CertificateMismatch(
                    expectedThumbprint = mismatch.expected,
                    actualThumbprint = mismatch.actual,
                )
            }
            throw err
        }

        response.use { resp ->
            val rawBody = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) {
                val errDto = try {
                    json.decodeFromString<ErrorWireDto>(rawBody)
                } catch (_: Exception) {
                    null
                }
                throw SyncApiException.ApiError(
                    statusCode = resp.code,
                    errorCode = errDto?.error ?: "HTTP_${resp.code}",
                    message = errDto?.message ?: "同步服务器返回错误（HTTP ${resp.code}）。",
                )
            }

            return try {
                val parsed = json.decodeFromString<T>(rawBody)
                parsed to pinning?.observedThumbprint
            } catch (e: Exception) {
                throw SyncApiException.InvalidResponse("同步服务器返回了无效的数据格式：${e.message}")
            }
        }
    }

    @Serializable
    private data class RegisterBody(val username: String, val password: String, val inviteCode: String)

    @Serializable
    private data class LoginBody(val username: String, val password: String)

    @Serializable
    private data class RenameDeviceBody(val name: String)

    @Serializable
    private data class SessionAcquireBody(
        val sessionId: String,
        val controllerDeviceKey: String,
        val targetDeviceKey: String,
    )

    @Serializable
    private data class SessionReleaseBody(
        val sessionId: String,
        val controllerDeviceKey: String,
    )

    @Serializable
    private data class ErrorWireDto(val error: String? = null, val message: String? = null)

    @Serializable
    private data class OkWireDto(val ok: Boolean)

    @Serializable
    private data class DeleteDeviceWireDto(
        val ok: Boolean,
        val devices: List<SyncedDeviceInfo>? = null,
        val serverTimeUtc: Long? = null,
    )

    @Serializable
    private data class AuthWireDto(
        val token: String,
        val user: AccountUserInfo,
        val meshConfig: AccountMeshConfig,
    )

    @Serializable
    private data class ProfileWireDto(
        val user: AccountUserInfo,
        val meshConfig: AccountMeshConfig,
    )

    @Serializable
    private data class CheckinWireDto(
        val device: SyncedDeviceInfo,
        val devices: List<SyncedDeviceInfo>,
        val serverTimeUtc: Long,
    )

    @Serializable
    private data class DeviceWrapWireDto(val device: SyncedDeviceInfo)

    @Serializable
    private data class SessionLeaseWireDto(
        val ok: Boolean,
        val devices: List<SyncedDeviceInfo>? = null,
        val serverTimeUtc: Long = 0L,
    )

    companion object {
        private const val DEFAULT_TIMEOUT_SECONDS = 10L
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        fun normalizeServerUrl(rawUrl: String?): String {
            val trimmedInput = rawUrl?.trim().orEmpty()
            if (trimmedInput.isEmpty()) {
                throw SyncApiException.InvalidServerUrl("请输入同步服务器地址（例如 https://203.0.113.10:11020）。")
            }

            val withScheme = if (!trimmedInput.contains("://")) {
                "https://$trimmedInput"
            } else {
                trimmedInput
            }

            val uri = try {
                URI(withScheme)
            } catch (_: Exception) {
                throw SyncApiException.InvalidServerUrl("同步服务器地址无效，请输入合法的 https:// 或 http:// 地址。")
            }

            val scheme = uri.scheme?.lowercase()
            val host = uri.host
            if ((scheme != "https" && scheme != "http") || host.isNullOrBlank()) {
                throw SyncApiException.InvalidServerUrl("同步服务器地址无效，请输入合法的 https:// 或 http:// 地址。")
            }

            var path = uri.rawPath.orEmpty()
            while (path.endsWith("/")) {
                path = path.dropLast(1)
            }

            val portSuffix = if (uri.port != -1) ":${uri.port}" else ""
            val formattedHost = if (host.contains(":") && !host.startsWith("[")) "[$host]" else host
            return "$scheme://$formattedHost$portSuffix$path"
        }
    }
}
