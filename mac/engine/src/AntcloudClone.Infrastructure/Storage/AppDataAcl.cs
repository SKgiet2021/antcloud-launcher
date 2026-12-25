using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Principal;

namespace AntcloudClone.Infrastructure.Storage;

/// <summary>
/// The launcher runs per-user, but a sandbox or a broad inherited ACE on
/// %LOCALAPPDATA% must not make the DPAPI blob, logs, or diagnostics readable
/// by unrelated local groups. Replace inheritance with an explicit
/// owner/SYSTEM/Administrators DACL.
/// </summary>
[SupportedOSPlatform("windows")]
public static class AppDataAcl
{
    public static void SecureDirectory(string path, bool recursive = false)
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        try
        {
            Directory.CreateDirectory(path);
            ApplyDirectory(path);
            if (!recursive)
            {
                return;
            }

            foreach (var entry in Directory.EnumerateFileSystemEntries(path, "*", SearchOption.AllDirectories))
            {
                try
                {
                    if (Directory.Exists(entry))
                    {
                        ApplyDirectory(entry);
                    }
                    else if (File.Exists(entry))
                    {
                        ApplyFile(entry);
                    }
                }
                catch
                {
                    // One locked cache file must not prevent the rest of the
                    // app-data tree from being protected.
                }
            }
        }
        catch
        {
            // ACL hardening is defense-in-depth; never block app startup.
        }
    }

    public static void SecureFile(string path)
    {
        if (!OperatingSystem.IsWindows() || !File.Exists(path))
        {
            return;
        }

        try
        {
            ApplyFile(path);
        }
        catch
        {
            // Best effort.
        }
    }

    private static void ApplyDirectory(string path)
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var rule in Rules(inherit: true))
        {
            security.AddAccessRule(rule);
        }

        new DirectoryInfo(path).SetAccessControl(security);
    }

    private static void ApplyFile(string path)
    {
        var security = new FileSecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var rule in Rules(inherit: false))
        {
            security.AddAccessRule(rule);
        }

        new FileInfo(path).SetAccessControl(security);
    }

    private static IEnumerable<FileSystemAccessRule> Rules(bool inherit)
    {
        var flags = inherit
            ? InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit
            : InheritanceFlags.None;

        yield return new FileSystemAccessRule(
            WindowsIdentity.GetCurrent().User!,
            FileSystemRights.FullControl,
            flags,
            PropagationFlags.None,
            AccessControlType.Allow);

        yield return new FileSystemAccessRule(
            new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
            FileSystemRights.FullControl,
            flags,
            PropagationFlags.None,
            AccessControlType.Allow);

        yield return new FileSystemAccessRule(
            new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
            FileSystemRights.FullControl,
            flags,
            PropagationFlags.None,
            AccessControlType.Allow);
    }
}
