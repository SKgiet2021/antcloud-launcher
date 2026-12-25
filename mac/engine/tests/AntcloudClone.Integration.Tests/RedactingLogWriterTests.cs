using AntcloudClone.Infrastructure.Logging;

namespace AntcloudClone.Integration.Tests;

public class RedactingLogWriterTests
{
    [Fact]
    public async Task Writes_redacted_lines_to_disk()
    {
        var path = Path.Combine(Path.GetTempPath(), "antcloud-log-" + Guid.NewGuid().ToString("N") + ".log");
        try
        {
            await using (var writer = new RedactingLogWriter(path))
            {
                await writer.WriteLineAsync("Authorization: JWT eyJabc.def.ghi");
                await writer.WriteLineAsync("{\"pin\":\"1234\"} normal line");
            }

            var text = await File.ReadAllTextAsync(path);
            Assert.DoesNotContain("eyJabc", text);
            Assert.DoesNotContain("1234", text);
            Assert.Contains("normal line", text);
            Assert.Contains("[redacted]", text);
        }
        finally
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
    }
}
