using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Storage;

/// <summary>
/// Keeps the refresh token as a generic password in the user's login keychain.
/// It calls Security.framework directly: the "security" command line tool would
/// put the token in process arguments, where other programs can read it.
/// </summary>
[SupportedOSPlatform("macos")]
public sealed class KeychainTokenStore : ITokenStore
{
    public const string DefaultService = "Antcloud";
    public const string DefaultAccount = "refresh-token";

    /// <summary>Starts the message of an error that means macOS or the user said no.</summary>
    public const string RefusedMessage = "Keychain access was not allowed";

    // One "no" also answers the automatic try that follows right after it, so the
    // question does not come straight back. A try the user makes asks again.
    private static readonly TimeSpan RefusalStands = TimeSpan.FromSeconds(3);

    private readonly string _service;
    private readonly string _account;
    private readonly object _gate = new();

    // What the Keychain holds, once known. macOS can ask for the Mac password at
    // every read, so one launch reads it once; and saving a token that has not
    // changed would only disturb who may read it.
    private string? _known;
    private long? _refusedAt;

    public KeychainTokenStore(string service = DefaultService, string account = DefaultAccount)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(service);
        ArgumentException.ThrowIfNullOrWhiteSpace(account);
        _service = service;
        _account = account;
    }

    // Keychain calls can block on a system prompt, so keep them off the caller's thread.
    public Task<string?> LoadRefreshTokenAsync(CancellationToken ct = default) => Task.Run(Load, ct);

    public Task SaveRefreshTokenAsync(string token, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(token))
        {
            throw new ArgumentException("Refresh token is required.", nameof(token));
        }

        return Task.Run(() => Save(token), ct);
    }

    public Task ClearAsync(CancellationToken ct = default) => Task.Run(Clear, ct);

    private string? Load()
    {
        // The question can stay open for minutes: a second caller waits for the
        // same answer instead of raising a second one.
        lock (_gate)
        {
            if (_known is not null)
            {
                return _known;
            }

            if (_refusedAt is { } at && Stopwatch.GetElapsedTime(at) < RefusalStands)
            {
                throw new InvalidOperationException(RefusedMessage + ".");
            }

            _refusedAt = null;
            return _known = Read();
        }
    }

    private string? Read()
    {
        using var query = ItemQuery();
        query.Set(Native.ReturnData, Native.True);
        query.Set(Native.MatchLimit, Native.MatchLimitOne);

        var status = Native.SecItemCopyMatching(query.Handle, out var data);
        if (status == Native.ItemNotFound)
        {
            return null;
        }

        if (status is Native.UserCanceled or Native.AuthFailed or Native.InteractionNotAllowed)
        {
            _refusedAt = Stopwatch.GetTimestamp();
            throw new InvalidOperationException($"{RefusedMessage} (error {status}).");
        }

        ThrowIfFailed(status, "read");
        if (data == IntPtr.Zero)
        {
            return null;
        }

        byte[]? bytes = null;
        try
        {
            var length = checked((int)Native.CFDataGetLength(data));
            if (length == 0)
            {
                return null;
            }

            bytes = new byte[length];
            Marshal.Copy(Native.CFDataGetBytePtr(data), bytes, 0, length);
            return Encoding.UTF8.GetString(bytes);
        }
        finally
        {
            Native.CFRelease(data);
            if (bytes is not null)
            {
                CryptographicOperations.ZeroMemory(bytes);
            }
        }
    }

    private void Save(string token)
    {
        lock (_gate)
        {
            if (_known != token)
            {
                Write(token);
                _known = token;
            }
        }
    }

    private void Write(string token)
    {
        var bytes = Encoding.UTF8.GetBytes(token);
        try
        {
            using var query = ItemQuery();
            using var change = new CfDictionary();
            change.SetData(Native.ValueData, bytes);

            var status = Native.SecItemUpdate(query.Handle, change.Handle);
            if (status == Native.ItemNotFound)
            {
                using var item = ItemQuery();
                item.SetString(Native.AttrLabel, "Antcloud sign-in");
                item.SetData(Native.ValueData, bytes);
                status = Native.SecItemAdd(item.Handle, IntPtr.Zero);

                // Another copy of the app added it in between: update that one.
                if (status == Native.DuplicateItem)
                {
                    status = Native.SecItemUpdate(query.Handle, change.Handle);
                }
            }

            ThrowIfFailed(status, "save");
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private void Clear()
    {
        lock (_gate)
        {
            _known = null;
            using var query = ItemQuery();
            var status = Native.SecItemDelete(query.Handle);
            if (status is 0 or Native.ItemNotFound)
            {
                return;
            }

            // An earlier build of the app owns the item, and only its owner may
            // delete it. Emptying it is allowed, and signs out just the same.
            using var change = new CfDictionary();
            change.SetData(Native.ValueData, []);
            ThrowIfFailed(Native.SecItemUpdate(query.Handle, change.Handle), "remove");
        }
    }

    private CfDictionary ItemQuery()
    {
        var query = new CfDictionary();
        try
        {
            query.Set(Native.Class, Native.ClassGenericPassword);
            query.SetString(Native.AttrService, _service);
            query.SetString(Native.AttrAccount, _account);
            return query;
        }
        catch
        {
            query.Dispose();
            throw;
        }
    }

    private static void ThrowIfFailed(int status, string action)
    {
        if (status != 0)
        {
            throw new InvalidOperationException($"Could not {action} the saved sign-in in the Keychain (error {status}).");
        }
    }

    /// <summary>A CFMutableDictionary that retains what is put in it.</summary>
    private sealed class CfDictionary : IDisposable
    {
        public CfDictionary()
        {
            Handle = NotNull(Native.CFDictionaryCreateMutable(
                IntPtr.Zero, 0, Native.KeyCallBacks, Native.ValueCallBacks));
        }

        public IntPtr Handle { get; private set; }

        public void Set(IntPtr key, IntPtr value) => Native.CFDictionarySetValue(Handle, key, value);

        public void SetString(IntPtr key, string value)
            => SetOwned(key, Native.CFStringCreateWithCharacters(IntPtr.Zero, value, value.Length));

        public void SetData(IntPtr key, byte[] value)
            => SetOwned(key, Native.CFDataCreate(IntPtr.Zero, value, value.Length));

        public void Dispose()
        {
            if (Handle != IntPtr.Zero)
            {
                Native.CFRelease(Handle);
                Handle = IntPtr.Zero;
            }
        }

        private void SetOwned(IntPtr key, IntPtr value)
        {
            NotNull(value);
            Set(key, value);
            Native.CFRelease(value);
        }

        private static IntPtr NotNull(IntPtr value)
            => value != IntPtr.Zero ? value : throw new InvalidOperationException("Could not prepare a Keychain request.");
    }

    private static class Native
    {
        public const int ItemNotFound = -25300;
        public const int DuplicateItem = -25299;
        public const int UserCanceled = -128;
        public const int AuthFailed = -25293;
        public const int InteractionNotAllowed = -25308;

        private const string SecurityPath = "/System/Library/Frameworks/Security.framework/Security";
        private const string FoundationPath = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";

        private static readonly IntPtr Security = NativeLibrary.Load(SecurityPath);
        private static readonly IntPtr Foundation = NativeLibrary.Load(FoundationPath);

        public static readonly IntPtr Class = Constant(Security, "kSecClass");
        public static readonly IntPtr ClassGenericPassword = Constant(Security, "kSecClassGenericPassword");
        public static readonly IntPtr AttrService = Constant(Security, "kSecAttrService");
        public static readonly IntPtr AttrAccount = Constant(Security, "kSecAttrAccount");
        public static readonly IntPtr AttrLabel = Constant(Security, "kSecAttrLabel");
        public static readonly IntPtr ValueData = Constant(Security, "kSecValueData");
        public static readonly IntPtr ReturnData = Constant(Security, "kSecReturnData");
        public static readonly IntPtr MatchLimit = Constant(Security, "kSecMatchLimit");
        public static readonly IntPtr MatchLimitOne = Constant(Security, "kSecMatchLimitOne");
        public static readonly IntPtr True = Constant(Foundation, "kCFBooleanTrue");

        // These two are structs: the API wants their address, not a value read from it.
        public static readonly IntPtr KeyCallBacks = NativeLibrary.GetExport(Foundation, "kCFTypeDictionaryKeyCallBacks");
        public static readonly IntPtr ValueCallBacks = NativeLibrary.GetExport(Foundation, "kCFTypeDictionaryValueCallBacks");

        private static IntPtr Constant(IntPtr library, string name)
            => Marshal.ReadIntPtr(NativeLibrary.GetExport(library, name));

        [DllImport(SecurityPath)]
        public static extern int SecItemCopyMatching(IntPtr query, out IntPtr result);

        [DllImport(SecurityPath)]
        public static extern int SecItemAdd(IntPtr attributes, IntPtr result);

        [DllImport(SecurityPath)]
        public static extern int SecItemUpdate(IntPtr query, IntPtr attributesToUpdate);

        [DllImport(SecurityPath)]
        public static extern int SecItemDelete(IntPtr query);

        [DllImport(FoundationPath)]
        public static extern IntPtr CFDictionaryCreateMutable(IntPtr allocator, nint capacity, IntPtr keyCallBacks, IntPtr valueCallBacks);

        [DllImport(FoundationPath)]
        public static extern void CFDictionarySetValue(IntPtr dictionary, IntPtr key, IntPtr value);

        [DllImport(FoundationPath, CharSet = CharSet.Unicode)]
        public static extern IntPtr CFStringCreateWithCharacters(IntPtr allocator, string characters, nint length);

        [DllImport(FoundationPath)]
        public static extern IntPtr CFDataCreate(IntPtr allocator, byte[] bytes, nint length);

        [DllImport(FoundationPath)]
        public static extern nint CFDataGetLength(IntPtr data);

        [DllImport(FoundationPath)]
        public static extern IntPtr CFDataGetBytePtr(IntPtr data);

        [DllImport(FoundationPath)]
        public static extern void CFRelease(IntPtr value);
    }
}
