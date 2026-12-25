using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Core.Contracts;

namespace AntcloudClone.Infrastructure.Storage;

public static class VendorTokenImporter
{
    public static async Task<string?> ImportAsync(string vendorDataDirectory, ITokenStore destination, CancellationToken ct = default)
    {
        try
        {
            var keyPath = Path.Combine(vendorDataDirectory, ".key");
            var tokenPath = Path.Combine(vendorDataDirectory, "refresh.token");
            if (!File.Exists(keyPath) || !File.Exists(tokenPath))
            {
                return null;
            }

            var key = await File.ReadAllBytesAsync(keyPath, ct);
            var payload = await File.ReadAllBytesAsync(tokenPath, ct);
            if (key.Length != 32 || payload.Length <= 16)
            {
                return null;
            }

            var iv = payload.AsSpan(0, 16).ToArray();
            var cipher = payload.AsSpan(16).ToArray();
            using var aes = Aes.Create();
            aes.Key = key;
            aes.IV = iv;
            aes.Mode = CipherMode.CBC;
            aes.Padding = PaddingMode.PKCS7;
            using var decryptor = aes.CreateDecryptor();
            var plain = decryptor.TransformFinalBlock(cipher, 0, cipher.Length);
            var token = Encoding.UTF8.GetString(plain);
            if (string.IsNullOrWhiteSpace(token))
            {
                return null;
            }

            await destination.SaveRefreshTokenAsync(token, ct);
            return token;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            // A corrupt or partially-written vendor token is an import failure,
            // not a reason to terminate the CLI.
            return null;
        }
    }
}
