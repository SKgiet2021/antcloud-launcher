using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class UpdateVerificationTests
{
    // Synthetic 64-hex pin used only to exercise the policy. It represents no
    // real certificate; the repo ships UpdateVerification.PublisherPin empty.
    private const string Pin = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";

    [Fact]
    public void An_unsigned_update_is_rejected_even_when_the_published_hash_matches()
    {
        // Audit H-2: a hash from the vendor API is integrity evidence only; it
        // must never substitute for an Authenticode signature.
        var result = UpdateVerification.Evaluate(
            hashPublished: true, hashMatches: true, AuthenticodeStatus.NotSigned,
            signerIdentity: null, publisherPin: Pin);

        Assert.False(result.Ok);
        Assert.Contains("signed", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void A_valid_signature_from_an_unpinned_publisher_is_rejected()
    {
        // Audit H-2: "Valid" from any CA-issued certificate must not be enough;
        // the signer must match the pinned publisher identity.
        var result = UpdateVerification.Evaluate(
            hashPublished: true, hashMatches: true, AuthenticodeStatus.Valid,
            signerIdentity: "ffffeeeeddddccccbbbbaaaa9999888877776666555544443333222211110000",
            publisherPin: Pin);

        Assert.False(result.Ok);
        Assert.Contains("publisher", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void A_valid_signature_from_the_pinned_publisher_is_accepted()
    {
        // The pin is injected through the Evaluate parameter seam; the shipped
        // bridge passes the compiled-in UpdateVerification.PublisherPin constant.
        var result = UpdateVerification.Evaluate(
            hashPublished: true, hashMatches: true, AuthenticodeStatus.Valid,
            signerIdentity: Pin, publisherPin: Pin);

        Assert.True(result.Ok);
        Assert.Null(result.Error);
    }

    [Fact]
    public void A_valid_pinned_signature_is_accepted_without_a_published_hash()
    {
        Assert.True(UpdateVerification.Evaluate(false, false, AuthenticodeStatus.Valid, Pin, Pin).Ok);
    }

    [Fact]
    public void A_hash_mismatch_is_rejected_even_for_a_pinned_valid_signature()
    {
        // The published hash remains an additional integrity check.
        var result = UpdateVerification.Evaluate(
            hashPublished: true, hashMatches: false, AuthenticodeStatus.Valid,
            signerIdentity: Pin, publisherPin: Pin);

        Assert.False(result.Ok);
        Assert.Contains("checksum", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void A_missing_publisher_pin_fails_closed()
    {
        var result = UpdateVerification.Evaluate(
            hashPublished: true, hashMatches: true, AuthenticodeStatus.Valid,
            signerIdentity: Pin, publisherPin: "   ");

        Assert.False(result.Ok);
        Assert.Contains("publisher pin is not configured", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void The_shipped_pin_constant_is_empty_until_a_real_certificate_exists()
    {
        // Fail-closed default (audit F-2): the repo holds no code-signing
        // certificate, so no pin may be invented. While the constant is empty
        // every update must be refused with "publisher pin not configured".
        Assert.True(string.IsNullOrWhiteSpace(UpdateVerification.PublisherPin));
    }

    [Fact]
    public void A_valid_signature_with_an_undetermined_signer_identity_is_rejected()
    {
        var result = UpdateVerification.Evaluate(
            hashPublished: false, hashMatches: false, AuthenticodeStatus.Valid,
            signerIdentity: null, publisherPin: Pin);

        Assert.False(result.Ok);
        Assert.Contains("identity", result.Error, StringComparison.OrdinalIgnoreCase);
    }

    [Theory]
    [InlineData(AuthenticodeStatus.Invalid)]
    [InlineData(AuthenticodeStatus.Unknown)]
    public void An_unverifiable_signature_is_rejected_even_when_the_hash_matches(AuthenticodeStatus signature)
    {
        Assert.False(UpdateVerification.Evaluate(true, true, signature, Pin, Pin).Ok);
    }
}
