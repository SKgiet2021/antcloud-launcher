using AntcloudClone.Core.Services;

namespace AntcloudClone.Infrastructure.Logging;

public sealed class RedactingLogWriter : IAsyncDisposable
{
    private readonly StreamWriter _writer;

    public RedactingLogWriter(string path)
    {
        var directory = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }

        _writer = new StreamWriter(path, append: true) { AutoFlush = true };
    }

    public async Task WriteLineAsync(string line, CancellationToken ct = default)
    {
        await _writer.WriteLineAsync(Redactor.Redact(line).AsMemory(), ct);
    }

    public async ValueTask DisposeAsync()
    {
        await _writer.DisposeAsync();
    }
}
