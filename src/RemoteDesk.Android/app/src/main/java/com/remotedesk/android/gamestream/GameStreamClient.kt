package com.remotedesk.android.gamestream

import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.RemoteDeskException
import com.remotedesk.android.network.awaitResponse
import com.remotedesk.android.security.CryptoHexHelpers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import okhttp3.OkHttpClient
import okhttp3.Request
import org.w3c.dom.Element
import org.w3c.dom.Node
import org.xml.sax.InputSource
import java.io.StringReader
import java.net.Proxy
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.math.roundToLong

data class GameStreamServerInfo(
    val hostName: String,
    val appVersion: String,
    val gfeVersion: String,
    val pairStatus: Int,
    val serverCodecModeSupport: Int,
    val currentGameId: Int,
    val majorVersion: Int,
)

data class GameStreamAppInfo(
    val id: Int,
    val title: String,
)

data class GameStreamLaunchResult(
    val sessionUrl: String,
    val remoteInputAesKey: ByteArray,
    val remoteInputAesIv: ByteArray,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is GameStreamLaunchResult) return false
        return sessionUrl == other.sessionUrl &&
            remoteInputAesKey.contentEquals(other.remoteInputAesKey) &&
            remoteInputAesIv.contentEquals(other.remoteInputAesIv)
    }

    override fun hashCode(): Int {
        var result = sessionUrl.hashCode()
        result = 31 * result + remoteInputAesKey.contentHashCode()
        result = 31 * result + remoteInputAesIv.contentHashCode()
        return result
    }
}

data class GameStreamPairOutcome(
    val success: Boolean,
    val message: String,
)

class GameStreamClient(
    val identity: GameStreamIdentity,
    private val customClient: OkHttpClient? = null,
    httpTimeoutSeconds: Double? = null,
) {
    private val httpTimeoutSeconds: Double =
        if (httpTimeoutSeconds != null && httpTimeoutSeconds > 0.0) httpTimeoutSeconds else DEFAULT_HTTP_TIMEOUT_SECONDS

    private val plainHttpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .proxy(Proxy.NO_PROXY)
            .connectTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .readTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .writeTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            .build()
    }

    private val mtlsHttpsClient: OkHttpClient by lazy {
        identity.configureMtlsOkHttpBuilder(
            OkHttpClient.Builder()
                .proxy(Proxy.NO_PROXY)
                .connectTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
                .readTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS)
                .writeTimeout(DEFAULT_HTTP_TIMEOUT_MS, TimeUnit.MILLISECONDS),
        ).build()
    }

    suspend fun getServerInfo(host: String): GameStreamServerInfo {
        val uriHost = DeviceProfile.formatHostForUri(host)
        val uuid = randomUuidCompact()
        return try {
            val httpsXml = sendHttpsGet(
                urlString = "https://$uriHost:$HTTPS_PORT/serverinfo?uniqueid=${identity.uniqueId}&uuid=$uuid",
                timeoutSeconds = httpTimeoutSeconds,
            )
            parseServerInfoXml(httpsXml)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            val httpUuid = randomUuidCompact()
            val httpXml = sendHttpGet(
                urlString = "http://$uriHost:$HTTP_PORT/serverinfo?uniqueid=${identity.uniqueId}&uuid=$httpUuid",
                timeoutSeconds = httpTimeoutSeconds,
            )
            parseServerInfoXml(httpXml)
        }
    }

    suspend fun pairWithPin(
        host: String,
        pin: String,
        onPinReady: (suspend () -> Unit)? = null,
    ): GameStreamPairOutcome {
        val normalizedPin = pin.trim()
        if (normalizedPin.length != 4 || !normalizedPin.all { it in '0'..'9' }) {
            return GameStreamPairOutcome(false, "PIN 码必须为 4 位数字。")
        }

        val uriHost = DeviceProfile.formatHostForUri(host)
        val serverInfo = getServerInfo(host)
        if (serverInfo.pairStatus == 1) {
            return GameStreamPairOutcome(true, "目标主机已完成配对。")
        }

        val useSha256 = serverInfo.majorVersion >= 7
        val hashLen = if (useSha256) 32 else 20

        // Step 1: Salt + AES-128 key derived from Hash(salt || ASCII(pin))[0..<16]
        val salt = CryptoHexHelpers.randomBytes(16)
        val saltPlusPin = salt + normalizedPin.toByteArray(Charsets.UTF_8)
        val aesKey = computeHash(saltPlusPin, useSha256).copyOfRange(0, 16)

        val certUrl = "http://$uriHost:$HTTP_PORT/pair?uniqueid=${identity.uniqueId}&devicename=roth&updateState=1&phrase=getservercert&salt=${CryptoHexHelpers.toLowerHex(salt)}&clientcert=${identity.clientCertPemHex}"

        val certXml = coroutineScope {
            val getCertDeferred = async { sendHttpGet(certUrl, PAIR_TIMEOUT_SECONDS) }
            val pinDeferred = if (onPinReady != null) {
                delay(300L)
                async { onPinReady() }
            } else {
                null
            }

            try {
                val xml = getCertDeferred.await()
                val doc = parseXmlDoc(xml)
                if (doc.intValue("paired", 0) != 1) {
                    pinDeferred?.await()
                    return@coroutineScope null to "Sunshine 拒绝了证书交换请求（可能配对已被取消）。"
                }
                pinDeferred?.await()
                xml to null
            } catch (e: Exception) {
                getCertDeferred.cancel()
                if (pinDeferred != null) {
                    try {
                        pinDeferred.await()
                    } catch (pinErr: Exception) {
                        pinDeferred.cancel()
                        throw pinErr
                    }
                }
                throw e
            }
        }

        if (certXml.first == null) {
            return GameStreamPairOutcome(false, certXml.second ?: "配对失败。")
        }

        val certDoc = parseXmlDoc(certXml.first!!)
        val plainCertHex = certDoc.textValue("plaincert")?.trim().orEmpty()
        val plainCertAscii = if (plainCertHex.isNotEmpty()) CryptoHexHelpers.fromHex(plainCertHex) else null
        val serverCertPem = plainCertAscii?.toString(Charsets.UTF_8).orEmpty()
        if (serverCertPem.isEmpty()) {
            return GameStreamPairOutcome(false, "目标主机未返回服务端证书。")
        }

        val (serverCertDer, serverCertSig) = GameStreamIdentity.extractCertificateSignatureBytes(serverCertPem)

        // Step 2: Client challenge
        val clientChallenge = CryptoHexHelpers.randomBytes(16)
        val encClientChallenge = aes128EcbEncrypt(aesKey, clientChallenge)
        val challengeUrl = "http://$uriHost:$HTTP_PORT/pair?uniqueid=${identity.uniqueId}&devicename=roth&updateState=1&clientchallenge=${CryptoHexHelpers.toLowerHex(encClientChallenge)}"
        val challengeDoc = parseXmlDoc(sendHttpGet(challengeUrl, PAIR_TIMEOUT_SECONDS))
        if (challengeDoc.intValue("paired", 0) != 1) {
            return GameStreamPairOutcome(false, "配对质询失败（PIN 码可能不匹配）。")
        }

        val challengeRespHex = challengeDoc.textValue("challengeresponse")?.trim().orEmpty()
        val challengeRespEnc = CryptoHexHelpers.fromHex(challengeRespHex)
            ?: return GameStreamPairOutcome(false, "目标主机未返回 challengeresponse。")

        val decChallengeResp = aes128EcbDecrypt(aesKey, challengeRespEnc)
        if (decChallengeResp.size < hashLen + 16) {
            return GameStreamPairOutcome(false, "challengeresponse 长度无效。")
        }
        val serverResponseHash = decChallengeResp.copyOfRange(0, hashLen)
        val serverChallenge = decChallengeResp.copyOfRange(hashLen, hashLen + 16)

        // Step 3: Client secret + response hash
        val clientSecret = CryptoHexHelpers.randomBytes(16)
        val respInput = serverChallenge + identity.clientCertSignature + clientSecret
        val challengeRespHash = computeHash(respInput, useSha256)
        val encRespHash = aes128EcbEncrypt(aesKey, padToBlock16(challengeRespHash))
        val serverRespUrl = "http://$uriHost:$HTTP_PORT/pair?uniqueid=${identity.uniqueId}&devicename=roth&updateState=1&serverchallengeresp=${CryptoHexHelpers.toLowerHex(encRespHash)}"
        val pairingSecretDoc = parseXmlDoc(sendHttpGet(serverRespUrl, PAIR_TIMEOUT_SECONDS))
        if (pairingSecretDoc.intValue("paired", 0) != 1) {
            return GameStreamPairOutcome(false, "服务端响应校验未通过。")
        }

        val pairingSecretHex = pairingSecretDoc.textValue("pairingsecret")?.trim().orEmpty()
        val pairingSecretBytes = CryptoHexHelpers.fromHex(pairingSecretHex)
        if (pairingSecretBytes == null || pairingSecretBytes.size <= 16) {
            return GameStreamPairOutcome(false, "目标主机未返回有效的 pairingsecret。")
        }

        val serverSecret = pairingSecretBytes.copyOfRange(0, 16)
        val serverSig = pairingSecretBytes.copyOfRange(16, pairingSecretBytes.size)

        // Step 4: Verify server RSA signature over serverSecret & verify serverResponseHash
        val sigValid = GameStreamIdentity.verifySignature(
            certificateDer = serverCertDer,
            data = serverSecret,
            signature = serverSig,
            useSha256 = useSha256,
        )
        if (!sigValid) {
            return GameStreamPairOutcome(false, "目标主机 RSA 签名校验失败，请检查网络安全。")
        }

        val expectedServerHashInput = clientChallenge + serverCertSig + serverSecret
        val expectedServerHash = computeHash(expectedServerHashInput, useSha256)
        if (!CryptoHexHelpers.constantTimeEqual(expectedServerHash, serverResponseHash)) {
            return GameStreamPairOutcome(false, "PIN 码校验失败（主机密钥不一致）。")
        }

        // Step 5: Sign clientSecret and send clientpairingsecret
        val clientSig = identity.signData(clientSecret, useSha256)
        val clientPairingSecret = clientSecret + clientSig
        val clientSecretUrl = "http://$uriHost:$HTTP_PORT/pair?uniqueid=${identity.uniqueId}&devicename=roth&updateState=1&clientpairingsecret=${CryptoHexHelpers.toLowerHex(clientPairingSecret)}"
        val clientSecretDoc = parseXmlDoc(sendHttpGet(clientSecretUrl, PAIR_TIMEOUT_SECONDS))
        if (clientSecretDoc.intValue("paired", 0) != 1) {
            return GameStreamPairOutcome(false, "客户端配对凭据提交失败。")
        }

        // Step 6: Final mTLS HTTPS pairchallenge
        val challengeVerifyUrl = "https://$uriHost:$HTTPS_PORT/pair?uniqueid=${identity.uniqueId}&devicename=roth&updateState=1&phrase=pairchallenge"
        val finalDoc = parseXmlDoc(sendHttpsGet(challengeVerifyUrl, PAIR_TIMEOUT_SECONDS))
        if (finalDoc.intValue("paired", 0) != 1) {
            return GameStreamPairOutcome(false, "HTTPS mTLS 最终配对校验未通过。")
        }

        return GameStreamPairOutcome(true, "原生加密配对已完成。")
    }

    suspend fun getAppList(host: String): List<GameStreamAppInfo> {
        val uriHost = DeviceProfile.formatHostForUri(host)
        val uuid = randomUuidCompact()
        val xml = sendHttpsGet(
            urlString = "https://$uriHost:$HTTPS_PORT/applist?uniqueid=${identity.uniqueId}&uuid=$uuid",
            timeoutSeconds = httpTimeoutSeconds,
        )
        return parseAppListXml(xml)
    }

    suspend fun launchOrResume(
        host: String,
        appId: Int,
        width: Int,
        height: Int,
        fps: Int,
        resumeIfRunning: Boolean,
    ): GameStreamLaunchResult {
        val uriHost = DeviceProfile.formatHostForUri(host)
        val rikey = CryptoHexHelpers.randomBytes(16)
        val rikeyIdBytesRaw = CryptoHexHelpers.randomBytes(4)
        val rikeyIdInt = ByteBuffer.wrap(rikeyIdBytesRaw).order(ByteOrder.BIG_ENDIAN).int
        val riIv = ByteArray(16)
        ByteBuffer.wrap(riIv).order(ByteOrder.BIG_ENDIAN).putInt(rikeyIdInt)

        val verb = if (resumeIfRunning) "resume" else "launch"
        val uuid = randomUuidCompact()
        val url = "https://$uriHost:$HTTPS_PORT/$verb" +
            "?uniqueid=${identity.uniqueId}" +
            "&uuid=$uuid" +
            "&appid=$appId" +
            "&mode=${width}x${height}x$fps" +
            "&additionalStates=1" +
            "&sops=0" +
            "&rikey=${CryptoHexHelpers.toLowerHex(rikey)}" +
            "&rikeyid=$rikeyIdInt" +
            "&localAudioPlayMode=0" +
            "&surroundAudioInfo=196610" +
            "&remoteControllersBitmap=0" +
            "&gcmap=0" +
            "&gcpersist=0" +
            "&corever=1"

        val xml = sendHttpsGet(url, 15.0)
        val sessionUrl = parseLaunchXml(xml, verb)
        return GameStreamLaunchResult(
            sessionUrl = sessionUrl,
            remoteInputAesKey = rikey,
            remoteInputAesIv = riIv,
        )
    }

    suspend fun cancelSession(host: String) {
        val uriHost = try {
            DeviceProfile.formatHostForUri(host)
        } catch (_: Exception) {
            return
        }
        val uuid = randomUuidCompact()
        try {
            sendHttpsGet(
                urlString = "https://$uriHost:$HTTPS_PORT/cancel?uniqueid=${identity.uniqueId}&uuid=$uuid",
                timeoutSeconds = 4.0,
            )
        } catch (_: Exception) {
        }
    }

    private suspend fun sendHttpGet(urlString: String, timeoutSeconds: Double): String {
        val client = clientWithTimeout(customClient ?: plainHttpClient, timeoutSeconds)
        val req = Request.Builder().url(urlString).get().build()
        client.newCall(req).awaitResponse().use { resp ->
            if (!resp.isSuccessful) {
                throw RemoteDeskException.NetworkError("GameStream HTTP 错误（${resp.code}）。")
            }
            return resp.body?.string().orEmpty()
        }
    }

    private suspend fun sendHttpsGet(urlString: String, timeoutSeconds: Double): String {
        val client = clientWithTimeout(customClient ?: mtlsHttpsClient, timeoutSeconds)
        val req = Request.Builder().url(urlString).get().build()
        client.newCall(req).awaitResponse().use { resp ->
            if (!resp.isSuccessful) {
                throw RemoteDeskException.NetworkError("GameStream HTTPS 错误（${resp.code}）。")
            }
            return resp.body?.string().orEmpty()
        }
    }

    private fun clientWithTimeout(base: OkHttpClient, timeoutSeconds: Double): OkHttpClient {
        val ms = (timeoutSeconds * 1000.0).roundToLong().coerceAtLeast(500L)
        if (ms == DEFAULT_HTTP_TIMEOUT_MS) return base
        return base.newBuilder()
            .connectTimeout(ms, TimeUnit.MILLISECONDS)
            .readTimeout(ms, TimeUnit.MILLISECONDS)
            .writeTimeout(ms, TimeUnit.MILLISECONDS)
            .build()
    }

    private fun randomUuidCompact(): String =
        UUID.randomUUID().toString().replace("-", "").lowercase()

    internal data class ParsedXmlDoc(
        val rootAttributes: Map<String, String>,
        val topLevelElements: Map<String, String>,
        val apps: List<Map<String, String>>,
    ) {
        fun textValue(name: String): String? = topLevelElements[name.lowercase()]

        fun intValue(name: String, default: Int): Int =
            textValue(name)?.trim()?.toIntOrNull() ?: default
    }

    companion object {
        const val HTTP_PORT = 47989
        const val HTTPS_PORT = 47984
        private const val DEFAULT_HTTP_TIMEOUT_SECONDS = 8.0
        private const val DEFAULT_HTTP_TIMEOUT_MS = 8000L
        private const val PAIR_TIMEOUT_SECONDS = 25.0

        fun parseServerInfoXml(xml: String): GameStreamServerInfo {
            val doc = parseXmlDoc(xml)
            val codeStr = doc.rootAttributes["status_code"]?.trim()
            val code = codeStr?.toIntOrNull()
            if (code != null && code != 200) {
                val statusMsg = doc.rootAttributes["status_message"]?.trim().orEmpty()
                throw RemoteDeskException.InvalidData(
                    if (statusMsg.isEmpty()) "Sunshine /serverinfo 返回状态码 $code。"
                    else "Sunshine /serverinfo 返回状态码 $code：$statusMsg",
                )
            }

            val appVersion = doc.textValue("appversion") ?: "7.1.431.-1"
            val major = parseMajorVersion(appVersion)
            return GameStreamServerInfo(
                hostName = doc.textValue("hostname") ?: "Sunshine-Host",
                appVersion = appVersion,
                gfeVersion = doc.textValue("GfeVersion") ?: "3.23.0.74",
                pairStatus = doc.intValue("PairStatus", 0),
                serverCodecModeSupport = doc.intValue("ServerCodecModeSupport", 1),
                currentGameId = doc.intValue("currentgame", 0),
                majorVersion = major,
            )
        }

        fun parseAppListXml(xml: String): List<GameStreamAppInfo> {
            val doc = parseXmlDoc(xml)
            val apps = mutableListOf<GameStreamAppInfo>()
            for (app in doc.apps) {
                val id = (app["ID"] ?: app["id"])?.trim()?.toIntOrNull() ?: continue
                val title = (app["AppTitle"] ?: app["apptitle"])?.trim().orEmpty()
                if (title.isNotEmpty()) {
                    apps.add(GameStreamAppInfo(id = id, title = title))
                }
            }
            return apps
        }

        fun parseLaunchXml(xml: String, verb: String): String {
            val doc = parseXmlDoc(xml)
            val tagName = if (verb.equals("resume", ignoreCase = true)) "resume" else "gamesession"
            val status = doc.intValue(tagName, 0)
            if (status == 0) {
                val msg = doc.rootAttributes["status_message"] ?: "主机未能启动串流会话。"
                throw RemoteDeskException.NetworkError(msg)
            }
            return doc.textValue("sessionUrl0") ?: ""
        }

        fun computeHash(data: ByteArray, useSha256: Boolean): ByteArray =
            if (useSha256) CryptoHexHelpers.sha256(data) else CryptoHexHelpers.sha1(data)

        fun aes128EcbEncrypt(key16: ByteArray, input: ByteArray): ByteArray =
            aes128EcbTransform(Cipher.ENCRYPT_MODE, key16, input)

        fun aes128EcbDecrypt(key16: ByteArray, input: ByteArray): ByteArray =
            aes128EcbTransform(Cipher.DECRYPT_MODE, key16, input)

        private fun aes128EcbTransform(mode: Int, key16: ByteArray, input: ByteArray): ByteArray {
            if (key16.size != 16) {
                throw RemoteDeskException.CryptoError("AES-128 密钥长度必须为 16 字节。")
            }
            if (input.size % 16 != 0) {
                throw RemoteDeskException.CryptoError("AES-128-ECB 输入长度必须为 16 的倍数。")
            }
            return try {
                val cipher = Cipher.getInstance("AES/ECB/NoPadding")
                cipher.init(mode, SecretKeySpec(key16, "AES"))
                cipher.doFinal(input)
            } catch (e: Exception) {
                throw RemoteDeskException.CryptoError("AES-128-ECB 加解密失败：${e.message}", e)
            }
        }

        private fun padToBlock16(data: ByteArray): ByteArray {
            val rem = data.size % 16
            if (rem == 0) return data
            return data + ByteArray(16 - rem)
        }

        private fun parseMajorVersion(appVersion: String): Int =
            appVersion.substringBefore('.').toIntOrNull() ?: 7

        internal fun parseXmlDoc(xml: String): ParsedXmlDoc {
            val trimmed = xml.trim()
            if (trimmed.isEmpty()) {
                throw RemoteDeskException.InvalidData("Sunshine 返回了空响应。")
            }
            val document = try {
                val factory = DocumentBuilderFactory.newInstance()
                try {
                    factory.isExpandEntityReferences = false
                } catch (_: Throwable) {
                }
                factory.newDocumentBuilder().parse(InputSource(StringReader(trimmed)))
            } catch (e: Exception) {
                throw RemoteDeskException.InvalidData("无法解析 Sunshine XML 响应：${e.message}")
            }

            val root = document.documentElement
                ?: throw RemoteDeskException.InvalidData("无法解析 Sunshine XML 根节点。")

            val rootAttrs = HashMap<String, String>()
            val attrMap = root.attributes
            for (i in 0 until attrMap.length) {
                val attr = attrMap.item(i)
                rootAttrs[attr.nodeName] = attr.nodeValue.orEmpty()
            }

            val topLevel = HashMap<String, String>()
            val apps = ArrayList<Map<String, String>>()

            val children = root.childNodes
            for (i in 0 until children.length) {
                val node = children.item(i)
                if (node.nodeType != Node.ELEMENT_NODE) continue
                val el = node as Element
                if (el.tagName.equals("App", ignoreCase = true)) {
                    val appFields = HashMap<String, String>()
                    val appChildren = el.childNodes
                    for (j in 0 until appChildren.length) {
                        val child = appChildren.item(j)
                        if (child.nodeType == Node.ELEMENT_NODE) {
                            appFields[child.nodeName] = child.textContent.orEmpty()
                        }
                    }
                    apps.add(appFields)
                } else {
                    topLevel[el.tagName.lowercase()] = el.textContent.orEmpty()
                }
            }

            return ParsedXmlDoc(rootAttrs, topLevel, apps)
        }
    }
}
