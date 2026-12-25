using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Infrastructure.Storage;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class VendorTokenExporterTests
{
    [Fact]
    public async Task Exports_vendor_format_that_can_be_decrypted()
    {
        var directory = Path.Combine(Path.GetTempPath(), "antcloud-export-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            var key = RandomNumberGenerator.GetBytes(32);
            await File.WriteAllBytesAsync(Path.Combine(directory, ".key"), key);
            var source = new FakeTokenStore { Token = "rotated-clone-token" };

            var exported = await VendorTokenExporter.ExportAsync(directory, source);

            Assert.True(exported);
            var payload = await File.ReadAllBytesAsync(Path.Combine(directory, "refresh.token"));
            using var aes = Aes.Create();
            aes.Key = key;
            aes.IV = payload.AsSpan(0, 16).ToArray();
            aes.Mode = CipherMode.CBC;
            aes.Padding = PaddingMode.PKCS7;
            using var decryptor = aes.CreateDecryptor();
            var plain = decryptor.TransformFinalBlock(payload.AsSpan(16).ToArray(), 0, payload.Length - 16);

            Assert.Equal("rotated-clone-token", Encoding.UTF8.GetString(plain));
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public async Task Returns_false_without_source_token_or_key()
    {
        Assert.False(await VendorTokenExporter.ExportAsync(Path.GetTempPath(), new FakeTokenStore()));
    }
}
