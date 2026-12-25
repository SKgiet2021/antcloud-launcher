using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Infrastructure.Client;

namespace AntcloudClone.Integration.Tests;

public class ClientProbeTests
{
    [Fact]
    public async Task Computes_hash_and_length()
    {
        var path = Path.Combine(Path.GetTempPath(), "antcloud-client-" + Guid.NewGuid().ToString("N") + ".bin");
        var bytes = Encoding.UTF8.GetBytes("not a real client");
        await File.WriteAllBytesAsync(path, bytes);
        try
        {
            var probe = await ClientProbe.InspectAsync(path);

            Assert.Equal(path, probe.Path);
            Assert.Equal(bytes.LongLength, probe.Length);
            Assert.Equal(Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant(), probe.Sha256);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Theory]
    [InlineData("xml1")]
    [InlineData("binary1")]
    public async Task Reads_the_version_of_a_mac_app(string format)
    {
        if (!OperatingSystem.IsMacOS())
        {
            return;
        }

        var root = Path.Combine(Path.GetTempPath(), "antcloud-probe-" + Guid.NewGuid().ToString("N"));
        var contents = Path.Combine(root, "Stream Window.app", "Contents");
        var program = Path.Combine(contents, "MacOS", "Stream");
        var plist = Path.Combine(contents, "Info.plist");
        Directory.CreateDirectory(Path.GetDirectoryName(program)!);
        try
        {
            await File.WriteAllTextAsync(program, "not a real client");
            await File.WriteAllTextAsync(plist,
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>" +
                "<key>CFBundleShortVersionString</key><string>6.1.0</string></dict></plist>");
            using (var convert = System.Diagnostics.Process.Start("/usr/bin/plutil", ["-convert", format, plist]))
            {
                await convert.WaitForExitAsync();
            }

            Assert.Equal("6.1.0", (await ClientProbe.InspectAsync(program)).FileVersion);

            await File.WriteAllTextAsync(plist, "damaged");
            Assert.True(string.IsNullOrEmpty((await ClientProbe.InspectAsync(program)).FileVersion));
        }
        finally
        {
            Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public async Task Missing_client_throws()
    {
        await Assert.ThrowsAsync<FileNotFoundException>(
            () => ClientProbe.InspectAsync(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N") + ".exe")));
    }
}
