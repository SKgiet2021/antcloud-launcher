using System.Net;
using System.Security.Cryptography.X509Certificates;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Models;

namespace AntcloudClone.Infrastructure.Client;

/// <summary>
/// Calls Apollo's HTTPS /cancel endpoint with the Moonlight client identity.
/// This is what turns "client window closed" into "app stopped / virtual
/// monitor removed" instead of Apollo's Paused state.
/// </summary>
public sealed class ApolloControl : IApolloControl
{
    private const string UniqueId = "0123456789ABCDEF";

    public async Task<bool> StopAppAsync(MoonlightHostTarget target, int httpsPort, CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(target);

        X509Certificate2? pinned = null;
        try
        {
            using var pem = X509Certificate2.CreateFromPem(target.ClientCertificatePem, target.ClientKeyPem);
            // Schannel rejects an ephemeral client key for mutual TLS; the
            // default key set gives it a usable key container.
            using var clientCert = new X509Certificate2(
                pem.Export(X509ContentType.Pkcs12),
                (string?)null,
                X509KeyStorageFlags.DefaultKeySet);

            if (!string.IsNullOrWhiteSpace(target.ServerCertificatePem))
            {
                pinned = X509Certificate2.CreateFromPem(target.ServerCertificatePem);
            }

            using var handler = new HttpClientHandler
            {
                ClientCertificateOptions = ClientCertificateOption.Manual
            };
            handler.ClientCertificates.Add(clientCert);
            handler.ServerCertificateCustomValidationCallback = (_, certificate, _, _) =>
            {
                if (certificate is null)
                {
                    return false;
                }

                return pinned is null || pinned.RawData.AsSpan().SequenceEqual(certificate.RawData);
            };

            using var http = new HttpClient(handler)
            {
                Timeout = TimeSpan.FromSeconds(6)
            };

            var url = $"https://{target.Address}:{httpsPort}/cancel?uniqueid={UniqueId}&uuid={Guid.NewGuid():N}";
            using var response = await http.GetAsync(url, ct);
            var body = await response.Content.ReadAsStringAsync(ct);
            return response.IsSuccessStatusCode &&
                   (body.Contains("<cancel>1</cancel>", StringComparison.Ordinal) ||
                    body.Contains("\"cancel\":1", StringComparison.Ordinal));
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            // Stop is best effort: the UI still reports the client as closed.
            return false;
        }
        finally
        {
            pinned?.Dispose();
        }
    }
}
