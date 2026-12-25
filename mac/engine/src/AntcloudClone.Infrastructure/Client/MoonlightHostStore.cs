using System.IO;
using System.Security;
using System.Runtime.Versioning;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;
using Microsoft.Win32;

namespace AntcloudClone.Infrastructure.Client;

/// <summary>
/// The Moonlight fork stores its hosts in QSettings (HKCU). For the second
/// display the host entry must address Apollo on the VM's Tailscale IP and on
/// Apollo's HTTP base port (48989), while keeping the pinned server
/// certificate and the client identity used by HTTPS.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class MoonlightHostStore : IMoonlightHostStore
{
    private const string RootPath = @"Software\Antcloud Clone\Antcloud";
    private const string HostsPath = RootPath + @"\hosts";

    public MoonlightHostTarget? EnsureHost(string hostName, string address, int port, out string? error)
    {
        error = null;

        try
        {
            using var hosts = Registry.CurrentUser.OpenSubKey(HostsPath, writable: false);
            if (hosts is null)
            {
                error = "The streaming client has no saved hosts yet.";
                return null;
            }

            var keyName = FindHostKey(hosts, hostName);
            if (keyName is null)
            {
                error = $"Pair the \"{hostName}\" host once before adding the second display.";
                return null;
            }

            using var host = Registry.CurrentUser.OpenSubKey(HostsPath + "\\" + keyName, writable: true);
            if (host is null)
            {
                error = "The streaming client's host entry could not be opened.";
                return null;
            }

            var serverCert = ReadByteArray(host, "srvcert");
            if (serverCert is null)
            {
                error = $"Pair the \"{hostName}\" host once before adding the second display.";
                return null;
            }

            using var root = Registry.CurrentUser.OpenSubKey(RootPath, writable: false);
            var clientCert = root is null ? null : ReadByteArray(root, "certificate");
            var clientKey = root is null ? null : ReadByteArray(root, "key");
            if (clientCert is null || clientKey is null)
            {
                error = "The streaming client identity is missing.";
                return null;
            }

            // Only touch the saved host once everything needed is there.
            host.SetValue("manualaddress", address, RegistryValueKind.String);
            host.SetValue("manualport", port, RegistryValueKind.DWord);
            host.SetValue("localaddress", address, RegistryValueKind.String);
            host.SetValue("localport", port, RegistryValueKind.DWord);
            host.SetValue("remoteaddress", string.Empty, RegistryValueKind.String);
            host.SetValue("remoteport", 0, RegistryValueKind.DWord);

            var storedName = host.GetValue("hostname") as string;
            return new MoonlightHostTarget(
                string.IsNullOrWhiteSpace(storedName) ? hostName : storedName,
                address,
                port,
                serverCert,
                clientCert,
                clientKey);
        }
        catch (Exception ex) when (
            ex is UnauthorizedAccessException or SecurityException or IOException or PlatformNotSupportedException)
        {
            error = "The streaming client's settings could not be updated.";
            return null;
        }
    }

    private static string? FindHostKey(RegistryKey hosts, string hostName)
    {
        foreach (var subKeyName in hosts.GetSubKeyNames())
        {
            using var key = hosts.OpenSubKey(subKeyName);
            if (key?.GetValue("hostname") is string name &&
                string.Equals(name, hostName, StringComparison.OrdinalIgnoreCase))
            {
                return subKeyName;
            }
        }

        return null;
    }

    /// <summary>
    /// QSettings writes QByteArray values as `@ByteArray(contents)`. The body
    /// is the PEM text; normalize it to a trailing newline for OpenSSL/.NET.
    /// </summary>
    public static string? ReadByteArray(RegistryKey key, string name)
    {
        if (key.GetValue(name) is not string raw || string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        var value = raw;
        if (value.StartsWith("@ByteArray(", StringComparison.Ordinal) &&
            value.EndsWith(")", StringComparison.Ordinal))
        {
            value = value[11..^1];
        }

        value = value.Trim('\r', '\n');
        if (!value.Contains("-----BEGIN", StringComparison.Ordinal))
        {
            return null;
        }

        return value + "\n";
    }
}
