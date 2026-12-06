package com.remotedesk.android.security

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.remotedesk.android.models.RemoteDeskException
import java.io.File
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

enum class SecretProtectionScope(val wireValue: String) {
    CurrentUser("CurrentUser"),
    LocalMachine("LocalMachine"),
}

/**
 * Protects local credentials using AndroidKeyStore AES-256-GCM (`aks-v1:`) when running on Android,
 * falling back cleanly to a 0600 `.secret.key` AES-256-GCM master key file (`aesgcm-u:` / `aesgcm-m:`)
 * for non-Android / JVM unit test environments.
 */
object SecretProtector {
    private const val ANDROID_KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val ANDROID_KEY_ALIAS = "remotedesk_secret_master_v1"
    private const val AKS_PREFIX = "aks-v1:"
    private const val AES_GCM_USER_PREFIX = "aesgcm-u:"
    private const val AES_GCM_MACHINE_PREFIX = "aesgcm-m:"
    private const val PLAIN_FALLBACK_PREFIX = "plain:"
    private const val SECRET_KEY_FILE_NAME = ".secret.key"
    private const val KEY_SIZE_BYTES = 32
    private const val NONCE_SIZE_BYTES = 12
    private const val TAG_SIZE_BITS = 128
    private const val TAG_SIZE_BYTES = 16

    private val lock = Any()

    @Volatile
    private var configuredKeyDir: File? = null

    fun configure(context: Context) {
        configuredKeyDir = context.applicationContext.filesDir
    }

    fun configureDirectory(directory: File) {
        configuredKeyDir = directory
    }

    fun protectCurrentUser(plaintext: String, keyDirectoryOverride: File? = null): String =
        protect(plaintext, scope = SecretProtectionScope.CurrentUser, keyDirectoryOverride = keyDirectoryOverride)

    fun protectLocalMachine(plaintext: String, keyDirectoryOverride: File? = null): String =
        protect(plaintext, scope = SecretProtectionScope.LocalMachine, keyDirectoryOverride = keyDirectoryOverride)

    fun protect(
        plaintext: String,
        scope: SecretProtectionScope = SecretProtectionScope.CurrentUser,
        keyDirectoryOverride: File? = null,
    ): String {
        if (plaintext.isEmpty()) return ""
        if (keyDirectoryOverride == null) {
            val aksEncrypted = tryProtectWithAndroidKeyStore(plaintext)
            if (aksEncrypted != null) {
                return aksEncrypted
            }
        }
        return protectWithFileAesGcm(plaintext, scope, keyDirectoryOverride)
    }

    fun unprotect(protectedValue: String?, keyDirectoryOverride: File? = null): String {
        if (protectedValue.isNullOrEmpty()) return ""

        if (protectedValue.startsWith(PLAIN_FALLBACK_PREFIX)) {
            val b64 = protectedValue.removePrefix(PLAIN_FALLBACK_PREFIX)
            val raw = try {
                decodeBase64(b64)
            } catch (e: Exception) {
                throw RemoteDeskException.CryptoError("无效的明文凭据编码。", e)
            }
            return String(raw, Charsets.UTF_8)
        }

        if (protectedValue.startsWith(AKS_PREFIX)) {
            return unprotectWithAndroidKeyStore(protectedValue)
        }

        if (protectedValue.startsWith(AES_GCM_USER_PREFIX) || protectedValue.startsWith(AES_GCM_MACHINE_PREFIX)) {
            return unprotectFileAesGcm(protectedValue, keyDirectoryOverride)
        }

        // Legacy unprefixed plaintext compatibility.
        return protectedValue
    }

    fun tryUnprotect(protectedValue: String?, keyDirectoryOverride: File? = null): String? {
        if (protectedValue.isNullOrEmpty()) return null
        return try {
            unprotect(protectedValue, keyDirectoryOverride)
        } catch (_: Exception) {
            null
        }
    }

    fun canUnprotect(protectedValue: String?, keyDirectoryOverride: File? = null): Boolean {
        val text = tryUnprotect(protectedValue, keyDirectoryOverride) ?: return false
        return text.isNotEmpty()
    }

    private fun tryProtectWithAndroidKeyStore(plaintext: String): String? {
        return try {
            val key = getOrCreateAndroidKeyStoreKey() ?: return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val cipherBytes = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
            val payload = ByteArray(iv.size + cipherBytes.size)
            System.arraycopy(iv, 0, payload, 0, iv.size)
            System.arraycopy(cipherBytes, 0, payload, iv.size, cipherBytes.size)
            AKS_PREFIX + encodeBase64(payload)
        } catch (_: Throwable) {
            null
        }
    }

    private fun unprotectWithAndroidKeyStore(protectedValue: String): String {
        val encoded = protectedValue.removePrefix(AKS_PREFIX)
        val payload = try {
            decodeBase64(encoded)
        } catch (e: Exception) {
            throw RemoteDeskException.CryptoError("无效的 AndroidKeyStore 密文编码。", e)
        }
        if (payload.size <= NONCE_SIZE_BYTES + TAG_SIZE_BYTES) {
            throw RemoteDeskException.CryptoError("AndroidKeyStore 密文长度无效。")
        }
        val iv = payload.copyOfRange(0, NONCE_SIZE_BYTES)
        val cipherBytes = payload.copyOfRange(NONCE_SIZE_BYTES, payload.size)
        return try {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
            ks.load(null)
            val key = ks.getKey(ANDROID_KEY_ALIAS, null) as? SecretKey
                ?: throw RemoteDeskException.CryptoError("未找到 AndroidKeyStore 密钥。")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_SIZE_BITS, iv))
            String(cipher.doFinal(cipherBytes), Charsets.UTF_8)
        } catch (e: RemoteDeskException) {
            throw e
        } catch (e: Exception) {
            throw RemoteDeskException.CryptoError("AndroidKeyStore 解密失败。", e)
        }
    }

    private fun getOrCreateAndroidKeyStoreKey(): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        val existing = ks.getKey(ANDROID_KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            ANDROID_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    fun protectWithFileAesGcm(
        plaintext: String,
        scope: SecretProtectionScope,
        keyDirectoryOverride: File? = null,
    ): String {
        if (plaintext.isEmpty()) return ""
        val key = deriveAesGcmKey(scope, keyDirectoryOverride, createIfMissing = true)
        val iv = CryptoHexHelpers.randomBytes(NONCE_SIZE_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(TAG_SIZE_BITS, iv))
        val cipherAndTag = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))

        val payload = ByteArray(iv.size + cipherAndTag.size)
        System.arraycopy(iv, 0, payload, 0, iv.size)
        System.arraycopy(cipherAndTag, 0, payload, iv.size, cipherAndTag.size)

        val prefix = if (scope == SecretProtectionScope.LocalMachine) AES_GCM_MACHINE_PREFIX else AES_GCM_USER_PREFIX
        return prefix + encodeBase64(payload)
    }

    fun unprotectFileAesGcm(
        protectedValue: String,
        keyDirectoryOverride: File? = null,
    ): String {
        val scope: SecretProtectionScope
        val encodedPayload: String
        when {
            protectedValue.startsWith(AES_GCM_USER_PREFIX) -> {
                scope = SecretProtectionScope.CurrentUser
                encodedPayload = protectedValue.removePrefix(AES_GCM_USER_PREFIX)
            }
            protectedValue.startsWith(AES_GCM_MACHINE_PREFIX) -> {
                scope = SecretProtectionScope.LocalMachine
                encodedPayload = protectedValue.removePrefix(AES_GCM_MACHINE_PREFIX)
            }
            else -> throw RemoteDeskException.CryptoError("无效的 AES-GCM 密文前缀。")
        }

        val payload = try {
            decodeBase64(encodedPayload)
        } catch (e: Exception) {
            throw RemoteDeskException.CryptoError("无效的 AES-GCM Base64 编码。", e)
        }
        if (payload.size < NONCE_SIZE_BYTES + TAG_SIZE_BYTES) {
            throw RemoteDeskException.CryptoError("AES-GCM 密文长度无效。")
        }

        val iv = payload.copyOfRange(0, NONCE_SIZE_BYTES)
        val cipherAndTag = payload.copyOfRange(NONCE_SIZE_BYTES, payload.size)
        val key = deriveAesGcmKey(scope, keyDirectoryOverride, createIfMissing = false)
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_SIZE_BITS, iv))
            String(cipher.doFinal(cipherAndTag), Charsets.UTF_8)
        } catch (e: Exception) {
            throw RemoteDeskException.CryptoError("AES-GCM 解密失败。", e)
        }
    }

    private fun deriveAesGcmKey(
        scope: SecretProtectionScope,
        keyDirectoryOverride: File?,
        createIfMissing: Boolean,
    ): SecretKey {
        val dir = keyDirectoryOverride
            ?: configuredKeyDir
            ?: File(System.getProperty("java.io.tmpdir", "/tmp"), "remotedesk-secrets")
        val keyFile = File(dir, SECRET_KEY_FILE_NAME)
        val rawMaster = loadOrCreateMasterKey(keyFile, createIfMissing)
        val derived = hkdfSha256ExpandOnly(
            ikm = rawMaster,
            info = "remotedesk-secret-v1:${scope.wireValue}".toByteArray(Charsets.UTF_8),
            length = KEY_SIZE_BYTES,
        )
        return SecretKeySpec(derived, "AES")
    }

    private fun loadOrCreateMasterKey(keyFile: File, createIfMissing: Boolean): ByteArray = synchronized(lock) {
        if (keyFile.exists()) {
            val existing = keyFile.readBytes()
            if (existing.size == KEY_SIZE_BYTES) return existing
            throw RemoteDeskException.CryptoError("本地主密钥文件格式无效。")
        }
        if (!createIfMissing) {
            throw RemoteDeskException.CryptoError("缺少本地凭据主密钥文件。")
        }
        keyFile.parentFile?.mkdirs()
        val master = CryptoHexHelpers.randomBytes(KEY_SIZE_BYTES)
        keyFile.writeBytes(master)
        keyFile.setReadable(false, false)
        keyFile.setReadable(true, true)
        keyFile.setWritable(false, false)
        keyFile.setWritable(true, true)
        master
    }

    /** RFC 5869 HKDF-SHA256 with empty salt matching CryptoKit `HKDF<SHA256>.deriveKey(..., salt: Data())`. */
    private fun hkdfSha256ExpandOnly(ikm: ByteArray, info: ByteArray, length: Int): ByteArray {
        val macExtract = Mac.getInstance("HmacSHA256")
        macExtract.init(SecretKeySpec(ByteArray(32), "HmacSHA256"))
        val prk = macExtract.doFinal(ikm)

        val macExpand = Mac.getInstance("HmacSHA256")
        macExpand.init(SecretKeySpec(prk, "HmacSHA256"))
        val t = ByteArray(length)
        var prev = ByteArray(0)
        var offset = 0
        var counter = 1
        while (offset < length) {
            macExpand.reset()
            macExpand.update(prev)
            macExpand.update(info)
            macExpand.update(counter.toByte())
            prev = macExpand.doFinal()
            val toCopy = minOf(prev.size, length - offset)
            System.arraycopy(prev, 0, t, offset, toCopy)
            offset += toCopy
            counter++
        }
        return t
    }

    private fun encodeBase64(bytes: ByteArray): String =
        Base64.getEncoder().encodeToString(bytes)

    private fun decodeBase64(encoded: String): ByteArray =
        Base64.getDecoder().decode(encoded)
}
