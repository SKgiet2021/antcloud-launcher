using System.Security.Cryptography;
using System.Text;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Storage;
using AntcloudClone.TestSupport;

namespace AntcloudClone.Integration.Tests;

public class TokenStoreTests
{
    [Fact]
    public async Task Keychain_store_saves_replaces_and_clears_the_token()
    {
        var store = new KeychainTokenStore("Antcloud.Tests." + Guid.NewGuid().ToString("N"));
        try
        {
            Assert.Null(await store.LoadRefreshTokenAsync());

            await store.SaveRefreshTokenAsync("first-token");
            Assert.Equal("first-token", await store.LoadRefreshTokenAsync());

            await store.SaveRefreshTokenAsync("second-token-\u00e9");
            Assert.Equal("second-token-\u00e9", await store.LoadRefreshTokenAsync());

            await store.ClearAsync();
            Assert.Null(await store.LoadRefreshTokenAsync());
        }
        finally
        {
            await store.ClearAsync();
        }
    }

    [Fact]
    public async Task Keychain_store_reads_once_and_leaves_an_unchanged_token_alone()
    {
        var service = "Antcloud.Tests." + Guid.NewGuid().ToString("N");
        var store = new KeychainTokenStore(service);
        var other = new KeychainTokenStore(service);
        try
        {
            await store.SaveRefreshTokenAsync("first-token");
            Assert.Equal("first-token", await other.LoadRefreshTokenAsync());

            // Each launch asks the Keychain once: a change behind its back goes unseen,
            await store.SaveRefreshTokenAsync("second-token");
            Assert.Equal("first-token", await other.LoadRefreshTokenAsync());

            // and saving the token it already knows does not write.
            await other.SaveRefreshTokenAsync("first-token");
            Assert.Equal("second-token", await new KeychainTokenStore(service).LoadRefreshTokenAsync());

            await other.ClearAsync();
            Assert.Null(await other.LoadRefreshTokenAsync());
            Assert.Null(await new KeychainTokenStore(service).LoadRefreshTokenAsync());
        }
        finally
        {
            await store.ClearAsync();
        }
    }

    [Fact]
    public async Task Keychain_store_rejects_a_blank_token()
    {
        var store = new KeychainTokenStore("Antcloud.Tests." + Guid.NewGuid().ToString("N"));
        await Assert.ThrowsAsync<ArgumentException>(() => store.SaveRefreshTokenAsync(" "));
    }

    [Fact]
    public async Task Vendor_importer_decrypts_vendor_token_format()
    {
        var directory = Path.Combine(Path.GetTempPath(), "antcloud-vendor-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            var key = RandomNumberGenerator.GetBytes(32);
            await File.WriteAllBytesAsync(Path.Combine(directory, ".key"), key);

            var plain = Encoding.UTF8.GetBytes("vendor-refresh-token");
            using var aes = Aes.Create();
            aes.Key = key;
            aes.GenerateIV();
            using var encryptor = aes.CreateEncryptor();
            var cipher = encryptor.TransformFinalBlock(plain, 0, plain.Length);
            var payload = aes.IV.Concat(cipher).ToArray();
            await File.WriteAllBytesAsync(Path.Combine(directory, "refresh.token"), payload);

            var destination = new FakeTokenStore();
            var imported = await VendorTokenImporter.ImportAsync(directory, destination);

            Assert.Equal("vendor-refresh-token", imported);
            Assert.Equal("vendor-refresh-token", destination.Token);
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public async Task Vendor_importer_returns_null_for_corrupt_token()
    {
        var directory = Path.Combine(Path.GetTempPath(), "antcloud-vendor-corrupt-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try
        {
            await File.WriteAllBytesAsync(Path.Combine(directory, ".key"), RandomNumberGenerator.GetBytes(32));
            await File.WriteAllBytesAsync(Path.Combine(directory, "refresh.token"), new byte[] { 1, 2, 3, 4 });

            var destination = new FakeTokenStore();
            var imported = await VendorTokenImporter.ImportAsync(directory, destination);

            Assert.Null(imported);
            Assert.Null(destination.Token);
        }
        finally
        {
            Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public async Task Vendor_importer_returns_null_when_files_missing()
    {
        var destination = new FakeTokenStore();
        var imported = await VendorTokenImporter.ImportAsync(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N")), destination);

        Assert.Null(imported);
        Assert.Null(destination.Token);
    }
}

public class QtClientLocatorTests
{
    [Fact]
    public void Finds_first_existing_candidate()
    {
        var existing = Path.Combine(Path.GetTempPath(), "client-" + Guid.NewGuid().ToString("N") + ".exe");
        File.WriteAllText(existing, "fake");
        try
        {
            var found = QtClientLocator.Find(new[] { @"C:\missing\Antcloud.exe", existing }, File.Exists);
            Assert.Equal(existing, found);
        }
        finally
        {
            File.Delete(existing);
        }
    }

    [Fact]
    public void Returns_null_when_none_exist()
    {
        Assert.Null(QtClientLocator.Find(new[] { @"C:\missing\a.exe" }, _ => false));
    }
}
