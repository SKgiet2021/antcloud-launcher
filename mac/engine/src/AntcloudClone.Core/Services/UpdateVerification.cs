namespace AntcloudClone.Core.Services;

public enum AuthenticodeStatus
{
    /// <summary>The signature check could not be performed; treat as untrusted.</summary>
    Unknown,
    /// <summary>The file carries no Authenticode signature.</summary>
    NotSigned,
    /// <summary>The file carries a valid Authenticode signature.</summary>
    Valid,
    /// <summary>The file carries a signature that is invalid or not trusted.</summary>
    Invalid
}

public sealed record UpdateVerificationResult(bool Ok, string? Error);

/// <summary>
/// Update verification policy (fail closed).
///
/// The API-published SHA-256 travels over the same channel as the payload, so
/// it is an integrity check only and can never establish authenticity.
/// Authenticity comes exclusively from a valid Authenticode signature whose
/// signer certificate matches the compiled-in <see cref="PublisherPin"/> pin.
/// The policy therefore is:
/// <list type="bullet">
///   <item>a publisher pin must be configured, otherwise updates are disabled;</item>
///   <item>an unsigned update is rejected even when the published hash matches;</item>
///   <item>a signature that is invalid or unverifiable is rejected;</item>
///   <item>a valid signature from any signer other than the pin is rejected;</item>
///   <item>when a hash is published it must still match (integrity check).</item>
/// </list>
/// </summary>
public static class UpdateVerification
{
    /// <summary>
    /// Pinned publisher identity for update authenticity: the SHA-256
    /// fingerprint (hex, case-insensitive) of the update installer's
    /// Authenticode signer certificate, computed over the certificate's raw
    /// DER bytes (SignerCertificate.RawData).
    ///
    /// This constant is intentionally EMPTY: the repo contains no code-signing
    /// certificate (audit F-2), and inventing a pin would not make updates
    /// trustworthy. While it is empty, every update fails closed with a
    /// "publisher pin not configured" error — that is the correct pre-signing
    /// state. This constant is the ONLY place a pin is read from; after the
    /// real code-signing certificate exists (audit F-2), set it here to the
    /// certificate's SHA-256 fingerprint and rebuild. Do not weaken the policy
    /// to ship updates before that.
    /// </summary>
    public const string PublisherPin = "";

    public static UpdateVerificationResult Evaluate(
        bool hashPublished,
        bool hashMatches,
        AuthenticodeStatus signature,
        string? signerIdentity,
        string? publisherPin)
    {
        if (string.IsNullOrWhiteSpace(publisherPin))
        {
            return new UpdateVerificationResult(
                false,
                "Publisher pin is not configured; updates are disabled. "
                + "Build the app with UpdateVerification.PublisherPin set to the "
                + "code-signing certificate's SHA-256 fingerprint (audit F-2).");
        }

        if (signature == AuthenticodeStatus.NotSigned)
        {
            return new UpdateVerificationResult(
                false,
                "The update is not Authenticode-signed. A matching published hash "
                + "proves integrity only, not authenticity.");
        }

        if (signature != AuthenticodeStatus.Valid)
        {
            return new UpdateVerificationResult(
                false,
                "The update's Authenticode signature could not be verified as valid.");
        }

        if (string.IsNullOrWhiteSpace(signerIdentity))
        {
            return new UpdateVerificationResult(
                false,
                "The update's signer identity could not be determined; the update was rejected.");
        }

        if (!string.Equals(signerIdentity.Trim(), publisherPin.Trim(), StringComparison.OrdinalIgnoreCase))
        {
            return new UpdateVerificationResult(
                false,
                "The update was signed by a publisher that does not match the pinned publisher certificate.");
        }

        if (hashPublished && !hashMatches)
        {
            return new UpdateVerificationResult(false, "Update checksum did not match the published hash.");
        }

        return new UpdateVerificationResult(true, null);
    }
}
