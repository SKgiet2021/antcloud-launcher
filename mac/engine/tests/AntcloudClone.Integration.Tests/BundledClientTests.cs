using System.Runtime.CompilerServices;
using System.Text;

namespace AntcloudClone.Integration.Tests;

public class BundledClientTests
{
    /// <summary>
    /// Every build takes the stream window from tools/moonlight-qt/deploy-antcloud. An older
    /// one there still starts and streams, but no longer hears the launcher: it once shipped
    /// that way unnoticed.
    /// </summary>
    [Fact]
    public void The_stream_window_that_ships_understands_this_launcher()
    {
        var client = Path.Combine(RepositoryRoot(), "tools", "moonlight-qt", "deploy-antcloud", "Antcloud.exe");
        if (!File.Exists(client))
        {
            return; // A checkout without the stream window builds an app without it, too.
        }

        ReadOnlySpan<byte> program = File.ReadAllBytes(client);
        Assert.True(program.IndexOf(Encoding.Unicode.GetBytes("antcloud-ipc-%1")) >= 0, "no pipe per window");
        Assert.True(program.IndexOf("Antcloud mic toggle requested"u8) >= 0, "no microphone key");
    }

    private static string RepositoryRoot([CallerFilePath] string file = "")
        => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(file)!, "..", "..", ".."));
}
