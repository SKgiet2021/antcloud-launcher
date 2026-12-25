using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Storage;

public static class VendorTokenExporter
{
    public static async Task<bool> ExportAsync(string vendorDataDirectory, ITokenStore source, CancellationToken ct = default)
    {
        var token = await source.LoadRefreshTokenAsync(ct);
        if (string.IsNullOrWhiteSpace(token))
        {
            return false;
        }

        var keyPath = Path.Combine(vendorDataDirectory, ".key");
        if (!File.Exists(keyPath))
        {
            return false;
        }

        var key = await File.ReadAllBytesAsync(keyPath, ct);
        if (key.Length != 32)
        {
            return false;
        }

        using var aes = Aes.Create();
        aes.Key = key;
        aes.Mode = CipherMode.CBC;
        aes.Padding = PaddingMode.PKCS7;
        aes.GenerateIV();
        using var encryptor = aes.CreateEncryptor();
        var plain = Encoding.UTF8.GetBytes(token);
        var cipher = encryptor.TransformFinalBlock(plain, 0, plain.Length);
        var payload = aes.IV.Concat(cipher).ToArray();
        Directory.CreateDirectory(vendorDataDirectory);
        await File.WriteAllBytesAsync(Path.Combine(vendorDataDirectory, "refresh.token"), payload, ct);
        return true;
    }
}
