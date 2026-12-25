using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace AntcloudClone.Infrastructure.Client;

public sealed record ClientProbeResult(string Path, string? FileVersion, string Sha256, long Length);

public static class ClientProbe
{
    public static async Task<ClientProbeResult> InspectAsync(string path, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            throw new ArgumentException("Client path is required.", nameof(path));
        }

        if (!File.Exists(path))
        {
            throw new FileNotFoundException("Streaming client was not found.", path);
        }

        var bytes = await File.ReadAllBytesAsync(path, ct);
        var hash = Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();
        var version = MacAppVersion.Read(path);
        if (version is null)
        {
            var info = FileVersionInfo.GetVersionInfo(path);
            version = info.FileVersion ?? info.ProductVersion;
        }

        return new ClientProbeResult(path, version, hash, bytes.LongLength);
    }
}

/// <summary>
/// The version of a Mac app, given the program inside it. CoreFoundation reads
/// its Info.plist, which may be text or binary.
/// </summary>
internal static class MacAppVersion
{
    private const string CoreFoundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
    private const uint Utf8 = 0x08000100;

    public static string? Read(string program)
    {
        var contents = Path.GetDirectoryName(Path.GetDirectoryName(Path.GetFullPath(program)));
        if (!OperatingSystem.IsMacOS() || contents is null || !File.Exists(Path.Combine(contents, "Info.plist")))
        {
            return null;
        }

        var bundle = System.Text.Encoding.UTF8.GetBytes(Path.GetDirectoryName(contents)!);
        IntPtr url = IntPtr.Zero, info = IntPtr.Zero, key = IntPtr.Zero;
        try
        {
            url = CFURLCreateFromFileSystemRepresentation(IntPtr.Zero, bundle, bundle.Length, 1);
            info = url == IntPtr.Zero ? IntPtr.Zero : CFBundleCopyInfoDictionaryInDirectory(url);
            key = CFStringCreateWithCString(IntPtr.Zero, "CFBundleShortVersionString", Utf8);
            var value = info == IntPtr.Zero ? IntPtr.Zero : CFDictionaryGetValue(info, key);
            if (value == IntPtr.Zero || CFGetTypeID(value) != CFStringGetTypeID())
            {
                return null;
            }

            var text = new byte[128];
            return CFStringGetCString(value, text, text.Length, Utf8) != 0
                ? System.Text.Encoding.UTF8.GetString(text, 0, Array.IndexOf(text, (byte)0))
                : null;
        }
        finally
        {
            foreach (var owned in new[] { url, info, key })
            {
                if (owned != IntPtr.Zero)
                {
                    CFRelease(owned);
                }
            }
        }
    }

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFURLCreateFromFileSystemRepresentation(IntPtr allocator, byte[] path, nint length, byte isDirectory);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFBundleCopyInfoDictionaryInDirectory(IntPtr url);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFStringCreateWithCString(IntPtr allocator, [MarshalAs(UnmanagedType.LPUTF8Str)] string text, uint encoding);

    [DllImport(CoreFoundation)]
    private static extern IntPtr CFDictionaryGetValue(IntPtr dictionary, IntPtr key);

    [DllImport(CoreFoundation)]
    private static extern nuint CFGetTypeID(IntPtr value);

    [DllImport(CoreFoundation)]
    private static extern nuint CFStringGetTypeID();

    [DllImport(CoreFoundation)]
    private static extern byte CFStringGetCString(IntPtr text, byte[] buffer, nint size, uint encoding);

    [DllImport(CoreFoundation)]
    private static extern void CFRelease(IntPtr value);
}

public sealed class SystemClock : Core.Contracts.IClock
{
    public DateTimeOffset UtcNow => DateTimeOffset.UtcNow;

    public Task DelayAsync(TimeSpan delay, CancellationToken ct = default)
        => delay > LongestStep && OperatingSystem.IsMacOS()
            ? DelayThroughSleepAsync(delay, LongestStep, SinceBootWithSleep, ct)
            : Task.Delay(delay, ct);

    // On macOS the clock behind Task.Delay stands still while the Mac sleeps, so
    // a cooldown or a hold timer would end late by as long as the lid was
    // closed. Long waits are cut into steps that look at a clock that runs on.
    private static readonly TimeSpan LongestStep = TimeSpan.FromSeconds(5);

    internal static async Task DelayThroughSleepAsync(
        TimeSpan delay, TimeSpan step, Func<TimeSpan> clock, CancellationToken ct)
    {
        var started = clock();
        while (delay - (clock() - started) is var left && left > TimeSpan.Zero)
        {
            await Task.Delay(left < step ? left : step, ct).ConfigureAwait(false);
        }
    }

    internal static TimeSpan SinceBootWithSleep()
        => TimeSpan.FromMicroseconds(clock_gettime_nsec_np(ClockMonotonicRaw) / 1000);

    private const int ClockMonotonicRaw = 4;

    [DllImport("libSystem.dylib")]
    private static extern ulong clock_gettime_nsec_np(int clock);
}
