using AntcloudClone.Host;

namespace AntcloudClone.Integration.Tests;

public sealed class StreamInboxTests
{
    [Fact]
    public void A_dropped_file_message_reaches_the_callback()
    {
        var drops = new List<string[]>();
        var inputs = new List<DateTimeOffset>();
        using var inbox = new StreamInbox(() => null, drops.Add, inputs.Add);

        inbox.HandleLine("""{"type":"drop","paths":["/Users/me/a.txt","/Users/me/b.txt"]}""");

        var paths = Assert.Single(drops);
        Assert.Equal(["/Users/me/a.txt", "/Users/me/b.txt"], paths);
        Assert.Empty(inputs);
    }

    [Fact]
    public void Input_messages_carry_the_time_it_was_used()
    {
        var inputs = new List<DateTimeOffset>();
        using var inbox = new StreamInbox(() => null, _ => { }, inputs.Add);
        var at = new DateTimeOffset(2026, 12, 26, 10, 0, 0, TimeSpan.Zero);

        inbox.HandleLine($$"""{"type":"input","at":{{at.ToUnixTimeMilliseconds()}}}""");
        inbox.HandleLine("""{"type":"hello","pid":12}""");
        inbox.HandleLine("not json");
        inbox.HandleLine("""{"type":"drop","paths":[]}""");

        Assert.Equal(at, Assert.Single(inputs));
    }
}
