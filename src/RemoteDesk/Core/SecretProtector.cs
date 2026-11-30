using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace RemoteDesk;

internal enum SecretProtectionScope
{
    CurrentUser,
    LocalMachine,
}

internal static class SecretProtector
{
    private const string UserPrefix = "dpapi-u:";
    private const string MachinePrefix = "dpapi-m:";
    private const string AesGcmUserPrefix = "aesgcm-u:";
    private const string AesGcmMachinePrefix = "aesgcm-m:";
    private const string PlainFallbackPrefix = "plain:";
    private const string SecretKeyFileName = ".secret.key";
    private const int KeySizeBytes = 32;
    private const int NonceSizeBytes = 12;
    private const int TagSizeBytes = 16;

    private static readonly object KeyFileLock = new();

    public static string ProtectCurrentUser(string plaintext) =>
        Protect(plaintext, SecretProtectionScope.CurrentUser);

    public static string ProtectLocalMachine(string plaintext) =>
        Protect(plaintext, SecretProtectionScope.LocalMachine);

    public static string Protect(string plaintext, SecretProtectionScope scope)
    {
        ArgumentNullException.ThrowIfNull(plaintext);
        if (plaintext.Length == 0)
            return "";

        if (OperatingSystem.IsWindows())
        {
            var bytes = Encoding.UTF8.GetBytes(plaintext);
            var flags = CryptProtectUiForbidden | (scope == SecretProtectionScope.LocalMachine ? CryptProtectLocalMachine : 0);
            var prefix = scope == SecretProtectionScope.LocalMachine ? MachinePrefix : UserPrefix;
            var protectedBytes = ProtectBytesWindows(bytes, flags);
            return prefix + Convert.ToBase64String(protectedBytes);
        }

        if (OperatingSystem.IsLinux())
            return ProtectWithAesGcm(plaintext, scope);

        var fallbackBytes = Encoding.UTF8.GetBytes(plaintext);
        return PlainFallbackPrefix + Convert.ToBase64String(fallbackBytes);
    }

    public static string Unprotect(string? protectedValue) =>
        Unprotect(protectedValue, keyDirectoryOverride: null);

    internal static string Unprotect(string? protectedValue, string? keyDirectoryOverride)
    {
        if (string.IsNullOrEmpty(protectedValue))
            return "";

        if (protectedValue.StartsWith(PlainFallbackPrefix, StringComparison.Ordinal))
        {
            var raw = Convert.FromBase64String(protectedValue[PlainFallbackPrefix.Length..]);
            return Encoding.UTF8.GetString(raw);
        }

        if (protectedValue.StartsWith(AesGcmUserPrefix, StringComparison.Ordinal) ||
            protectedValue.StartsWith(AesGcmMachinePrefix, StringComparison.Ordinal))
        {
            return UnprotectAesGcm(protectedValue, keyDirectoryOverride);
        }

        if (protectedValue.StartsWith(UserPrefix, StringComparison.Ordinal))
        {
            if (!OperatingSystem.IsWindows())
                throw new PlatformNotSupportedException("无法在非 Windows 平台解密 DPAPI 凭据。");
            var cipher = Convert.FromBase64String(protectedValue[UserPrefix.Length..]);
            return Encoding.UTF8.GetString(UnprotectBytesWindows(cipher));
        }

        if (protectedValue.StartsWith(MachinePrefix, StringComparison.Ordinal))
        {
            if (!OperatingSystem.IsWindows())
                throw new PlatformNotSupportedException("无法在非 Windows 平台解密 DPAPI 凭据。");
            var cipher = Convert.FromBase64String(protectedValue[MachinePrefix.Length..]);
            return Encoding.UTF8.GetString(UnprotectBytesWindows(cipher));
        }

        // Legacy plain value compatibility if unprefixed.
        return protectedValue;
    }

    public static bool TryUnprotect(string? protectedValue, out string plaintext) =>
        TryUnprotect(protectedValue, out plaintext, keyDirectoryOverride: null);

    internal static bool TryUnprotect(string? protectedValue, out string plaintext, string? keyDirectoryOverride)
    {
        plaintext = "";
        if (string.IsNullOrEmpty(protectedValue))
            return false;

        try
        {
            plaintext = Unprotect(protectedValue, keyDirectoryOverride);
            return true;
        }
        catch (Exception ex) when (ex is FormatException or CryptographicException or Win32Exception or PlatformNotSupportedException or IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    internal static string ProtectWithAesGcm(
        string plaintext,
        SecretProtectionScope scope,
        string? keyDirectoryOverride = null)
    {
        ArgumentNullException.ThrowIfNull(plaintext);
        if (plaintext.Length == 0)
            return "";

        var derivedKey = DeriveAesGcmKey(scope, keyDirectoryOverride, createIfMissing: true);
        var plainBytes = Encoding.UTF8.GetBytes(plaintext);
        var payload = new byte[NonceSizeBytes + plainBytes.Length + TagSizeBytes];
        var nonce = payload.AsSpan(0, NonceSizeBytes);
        var cipher = payload.AsSpan(NonceSizeBytes, plainBytes.Length);
        var tag = payload.AsSpan(NonceSizeBytes + plainBytes.Length, TagSizeBytes);

        RandomNumberGenerator.Fill(nonce);
        using var aes = new AesGcm(derivedKey, TagSizeBytes);
        aes.Encrypt(nonce, plainBytes, cipher, tag);

        var prefix = scope == SecretProtectionScope.LocalMachine ? AesGcmMachinePrefix : AesGcmUserPrefix;
        return prefix + Convert.ToBase64String(payload);
    }

    internal static string UnprotectAesGcm(
        string protectedValue,
        string? keyDirectoryOverride = null)
    {
        ArgumentException.ThrowIfNullOrEmpty(protectedValue);

        SecretProtectionScope scope;
        string encodedPayload;
        if (protectedValue.StartsWith(AesGcmUserPrefix, StringComparison.Ordinal))
        {
            scope = SecretProtectionScope.CurrentUser;
            encodedPayload = protectedValue[AesGcmUserPrefix.Length..];
        }
        else if (protectedValue.StartsWith(AesGcmMachinePrefix, StringComparison.Ordinal))
        {
            scope = SecretProtectionScope.LocalMachine;
            encodedPayload = protectedValue[AesGcmMachinePrefix.Length..];
        }
        else
        {
            throw new FormatException("无效的 AES-GCM 密文前缀。");
        }

        var payload = Convert.FromBase64String(encodedPayload);
        if (payload.Length < NonceSizeBytes + TagSizeBytes)
            throw new CryptographicException("AES-GCM 密文长度无效。");

        var cipherLength = payload.Length - NonceSizeBytes - TagSizeBytes;
        var nonce = payload.AsSpan(0, NonceSizeBytes);
        var cipher = payload.AsSpan(NonceSizeBytes, cipherLength);
        var tag = payload.AsSpan(NonceSizeBytes + cipherLength, TagSizeBytes);
        var plainBytes = new byte[cipherLength];

        var derivedKey = DeriveAesGcmKey(scope, keyDirectoryOverride, createIfMissing: false);
        using var aes = new AesGcm(derivedKey, TagSizeBytes);
        aes.Decrypt(nonce, cipher, tag, plainBytes);
        return Encoding.UTF8.GetString(plainBytes);
    }

    private static byte[] DeriveAesGcmKey(
        SecretProtectionScope scope,
        string? keyDirectoryOverride,
        bool createIfMissing)
    {
        var keyPath = ResolveKeyFilePath(scope, keyDirectoryOverride);
        var rawKey = LoadOrCreateMasterKey(keyPath, createIfMissing);
        var machineIdSalt = ReadOptionalMachineIdBytes();
        var info = Encoding.UTF8.GetBytes($"remotedesk-secret-v1:{scope}");
        return HKDF.DeriveKey(HashAlgorithmName.SHA256, rawKey, KeySizeBytes, machineIdSalt, info);
    }

    private static string ResolveKeyFilePath(SecretProtectionScope scope, string? keyDirectoryOverride)
    {
        if (!string.IsNullOrWhiteSpace(keyDirectoryOverride))
            return Path.Combine(Path.GetFullPath(keyDirectoryOverride), SecretKeyFileName);

        var userConfigDir = AgentIpcConstants.GetLinuxUserConfigDirectory();
        if (scope == SecretProtectionScope.CurrentUser)
            return Path.Combine(userConfigDir, SecretKeyFileName);

        var systemDir = AgentIpcConstants.GetLinuxSystemDataDirectory();
        var systemKeyPath = Path.Combine(systemDir, SecretKeyFileName);
        if (File.Exists(systemKeyPath) || AgentIpcConstants.IsLinuxRoot())
            return systemKeyPath;

        return Path.Combine(userConfigDir, SecretKeyFileName);
    }

    private static byte[] LoadOrCreateMasterKey(string keyPath, bool createIfMissing)
    {
        lock (KeyFileLock)
        {
            if (File.Exists(keyPath))
            {
                var existing = File.ReadAllBytes(keyPath);
                if (existing.Length != KeySizeBytes)
                    throw new CryptographicException($"密钥文件长度无效：{keyPath}");
                return existing;
            }

            if (!createIfMissing)
                throw new CryptographicException($"找不到解密密钥文件：{keyPath}");

            var dir = Path.GetDirectoryName(keyPath)!;
            Directory.CreateDirectory(dir);
            if (!OperatingSystem.IsWindows())
            {
                try
                {
                    File.SetUnixFileMode(dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or PlatformNotSupportedException)
                {
                }
            }

            var newKey = RandomNumberGenerator.GetBytes(KeySizeBytes);
            var tempPath = keyPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                if (!OperatingSystem.IsWindows())
                {
                    var options = new FileStreamOptions
                    {
                        Mode = FileMode.CreateNew,
                        Access = FileAccess.Write,
                        Share = FileShare.None,
                        UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite,
                    };
                    using var fs = new FileStream(tempPath, options);
                    fs.Write(newKey);
                }
                else
                {
                    File.WriteAllBytes(tempPath, newKey);
                }

                try
                {
                    File.Move(tempPath, keyPath, overwrite: false);
                }
                catch (IOException) when (File.Exists(keyPath))
                {
                    var raced = File.ReadAllBytes(keyPath);
                    if (raced.Length != KeySizeBytes)
                        throw new CryptographicException($"密钥文件长度无效：{keyPath}");
                    return raced;
                }

                return newKey;
            }
            finally
            {
                try
                {
                    if (File.Exists(tempPath))
                        File.Delete(tempPath);
                }
                catch
                {
                }
            }
        }
    }

    private static byte[] ReadOptionalMachineIdBytes()
    {
        if (!OperatingSystem.IsLinux())
            return [];

        try
        {
            if (File.Exists("/etc/machine-id"))
            {
                var text = File.ReadAllText("/etc/machine-id").Trim();
                if (!string.IsNullOrEmpty(text))
                    return Encoding.UTF8.GetBytes(text);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        return [];
    }

    private static byte[] ProtectBytesWindows(byte[] plainBytes, uint flags)
    {
        var inputBlob = default(DataBlob);
        var outputBlob = default(DataBlob);
        var inputHandle = GCHandle.Alloc(plainBytes, GCHandleType.Pinned);
        try
        {
            inputBlob.Size = plainBytes.Length;
            inputBlob.Data = inputHandle.AddrOfPinnedObject();

            if (!CryptProtectData(ref inputBlob, null, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, flags, out outputBlob))
                throw new CryptographicException(Marshal.GetLastWin32Error());

            var result = new byte[outputBlob.Size];
            Marshal.Copy(outputBlob.Data, result, 0, outputBlob.Size);
            return result;
        }
        finally
        {
            if (inputHandle.IsAllocated)
                inputHandle.Free();
            if (outputBlob.Data != IntPtr.Zero)
                LocalFree(outputBlob.Data);
        }
    }

    private static byte[] UnprotectBytesWindows(byte[] cipherBytes)
    {
        var inputBlob = default(DataBlob);
        var outputBlob = default(DataBlob);
        var inputHandle = GCHandle.Alloc(cipherBytes, GCHandleType.Pinned);
        try
        {
            inputBlob.Size = cipherBytes.Length;
            inputBlob.Data = inputHandle.AddrOfPinnedObject();

            if (!CryptUnprotectData(ref inputBlob, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, CryptProtectUiForbidden, out outputBlob))
                throw new CryptographicException(Marshal.GetLastWin32Error());

            var result = new byte[outputBlob.Size];
            Marshal.Copy(outputBlob.Data, result, 0, outputBlob.Size);
            return result;
        }
        finally
        {
            if (inputHandle.IsAllocated)
                inputHandle.Free();
            if (outputBlob.Data != IntPtr.Zero)
                LocalFree(outputBlob.Data);
        }
    }

    private const uint CryptProtectUiForbidden = 0x1;
    private const uint CryptProtectLocalMachine = 0x4;

    [StructLayout(LayoutKind.Sequential)]
    private struct DataBlob
    {
        public int Size;
        public IntPtr Data;
    }

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptProtectData(
        ref DataBlob dataIn,
        string? dataDescr,
        IntPtr optionalEntropy,
        IntPtr reserved,
        IntPtr promptStruct,
        uint flags,
        out DataBlob dataOut);

    [DllImport("crypt32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptUnprotectData(
        ref DataBlob dataIn,
        IntPtr dataDescr,
        IntPtr optionalEntropy,
        IntPtr reserved,
        IntPtr promptStruct,
        uint flags,
        out DataBlob dataOut);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LocalFree(IntPtr handle);
}
