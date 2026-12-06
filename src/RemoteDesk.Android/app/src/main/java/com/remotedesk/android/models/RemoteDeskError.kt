package com.remotedesk.android.models

sealed class RemoteDeskException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class ValidationError(message: String) : RemoteDeskException(message)
    class OutOfRange(message: String) : RemoteDeskException(message)
    class InvalidData(message: String) : RemoteDeskException(message)
    class NotFound(message: String) : RemoteDeskException(message)
    class Unsupported(message: String) : RemoteDeskException(message)
    class CryptoError(message: String, cause: Throwable? = null) : RemoteDeskException(message, cause)
    class NetworkError(message: String, cause: Throwable? = null) : RemoteDeskException(message, cause)
    class IoError(message: String, cause: Throwable? = null) : RemoteDeskException(message, cause)
}

sealed class SyncApiException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class ApiError(
        val statusCode: Int,
        val errorCode: String,
        override val message: String,
    ) : SyncApiException(message)

    class CertificateMismatch(
        val expectedThumbprint: String,
        val actualThumbprint: String,
    ) : SyncApiException(
        "同步服务器 TLS 证书指纹与本地已信任记录不一致（预期 ${expectedThumbprint.take(12)}...，实际 ${actualThumbprint.take(12)}...）。如果服务器刚重装，请重新验证或清空信任指纹后登录。",
    )

    class InvalidServerUrl(message: String) : SyncApiException(message)
    class InvalidResponse(message: String) : SyncApiException(message)
}

sealed class EasyTierFfiException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class LibraryUnavailable : EasyTierFfiException("EasyTier FFI 原生共享库不可用。")
    class MissingSymbol(val symbolName: String) : EasyTierFfiException("EasyTier FFI 缺少导出符号：$symbolName。")
    class InvalidConfig(message: String) : EasyTierFfiException(message)
    class FfiCallFailed(
        val operation: String,
        val code: Int,
        val detail: String,
    ) : EasyTierFfiException(
        if (detail.isBlank()) "EasyTier FFI $operation 失败（错误码 $code）。"
        else "EasyTier FFI $operation 失败（错误码 $code）：$detail",
    )
}

sealed class StreamCoreException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class LibraryNotFound(val detail: String) : StreamCoreException("未找到 libRemoteDesk.StreamCore.so 原生串流库：$detail")
    class AlreadyStarted : StreamCoreException("串流会话已经处于启动状态。")
    class StartFailed(val code: Int) : StreamCoreException("启动原生串流核心失败（错误码 $code）。")
}
