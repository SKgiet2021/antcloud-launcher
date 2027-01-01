using System.Reflection;
using System.Text.Json;
using AntcloudClone.Core.Models;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Host;

namespace AntcloudClone.Integration.Tests;

public sealed class SettingsStoreRegressionTests : IDisposable
{
    private readonly string _directory = Path.Combine(
        Path.GetTempPath(),
        "nova-settings-tests-" + Guid.NewGuid().ToString("N"));

    public SettingsStoreRegressionTests()
    {
        Directory.CreateDirectory(_directory);
    }

    public void Dispose()
    {
        try
        {
            foreach (var file in Directory.GetFiles(_directory))
            {
                File.Delete(file);
            }

            Directory.Delete(_directory);
        }
        catch
        {
            // Best effort cleanup of the test's own temp directory.
        }
    }

    private string PathFor(string name = "settings.json") => Path.Combine(_directory, name);

    [Fact]
    public void Review_damaged_numbers_do_not_prevent_launch_or_lose_other_settings()
    {
        File.WriteAllText(PathFor(), """
            {"resolution":"Custom","customWidth":0,"customHeight":-1,"minimumLatencyMs":100,
             "fps":0,"bitrateKbps":-1,"hdr":true,"recordMic":false}
            """);
        var store = new HostSettingsStore(PathFor());
        var core = store.ToCore();
        Assert.True(core.Hdr);
        Assert.False(store.Current.RecordMic);
        Assert.NotEmpty(LaunchArgumentBuilder.Build("192.0.2.1", "Desktop", core, 1234));
    }

    [Fact]
    public void Every_stream_setting_survives_the_store()
    {
        // The store copies the settings one by one: a forgotten one goes back to its default at once.
        var value = new UiStreamSettings();
        var switches = typeof(UiStreamSettings).GetProperties()
            .Where(p => p is { CanWrite: true, CanRead: true } && p.PropertyType == typeof(bool)).ToArray();
        var before = switches.ToDictionary(p => p.Name, p => (bool)p.GetValue(value)!);
        foreach (var p in switches) p.SetValue(value, !before[p.Name]);
        var clone = typeof(HostSettingsStore).GetMethod("Clone", BindingFlags.NonPublic | BindingFlags.Static)!;
        var copy = clone.Invoke(null, [value])!;
        Assert.Empty(switches.Where(p => (bool)p.GetValue(copy)! == before[p.Name]).Select(p => p.Name));
    }

    [Fact]
    public void Review_a_saved_PC_address_is_private_even_after_an_upgrade()
    {
        if (OperatingSystem.IsWindows()) return;
        var path = PathFor("held.json");
        var store = new HeldSessionFileStore(path);
        var record = new HeldSessionRecord("192.0.2.1", DateTimeOffset.UtcNow);
        store.Save(record);
        var ownerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        Assert.Equal(ownerOnly, File.GetUnixFileMode(path));
        File.SetUnixFileMode(path, ownerOnly | UnixFileMode.OtherRead);
        Assert.Equal(record, store.Load());
        Assert.Equal(ownerOnly, File.GetUnixFileMode(path));
    }

    private static JsonElement Json(string json)
    {
        using var document = JsonDocument.Parse(json);
        return document.RootElement.Clone();
    }

    [Fact]
    public void Recovers_good_fields_when_one_value_is_unreadable()
    {
        File.WriteAllText(PathFor(), JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["resolution"] = "P720",
            ["fps"] = "not-a-number",
            ["hdr"] = true,
            ["packetSize"] = 1200,
            ["recordMic"] = false
        }));

        var store = new HostSettingsStore(PathFor());

        Assert.Equal("P720", store.Current.Resolution);
        Assert.Equal(new UiStreamSettings().Fps, store.Current.Fps);
        Assert.True(store.Current.Hdr);
        Assert.Equal(1200, store.Current.PacketSize);
        Assert.False(store.Current.RecordMic);
    }

    [Fact]
    public void Copies_non_json_file_aside_before_using_defaults()
    {
        const string broken = "{ not valid json at all";
        var path = PathFor();
        File.WriteAllText(path, broken);

        var store = new HostSettingsStore(path);

        Assert.Equal(new UiStreamSettings().Resolution, store.Current.Resolution);
        Assert.Equal(new UiStreamSettings().Fps, store.Current.Fps);
        Assert.True(File.Exists(path + ".bad"));
        Assert.Equal(broken, File.ReadAllText(path + ".bad"));
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(1, 1024)]
    [InlineData(512, 1024)]
    [InlineData(1023, 1024)]
    [InlineData(1024, 1024)]
    [InlineData(1392, 1392)]
    [InlineData(1500, 1500)]
    [InlineData(1501, 1500)]
    [InlineData(9000, 1500)]
    public void Load_normalizes_packet_size(int stored, int expected)
    {
        var path = PathFor();
        File.WriteAllText(path, JsonSerializer.Serialize(new { packetSize = stored }));

        var store = new HostSettingsStore(path);

        Assert.Equal(expected, store.Current.PacketSize);
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(1, 1024)]
    [InlineData(512, 1024)]
    [InlineData(1023, 1024)]
    [InlineData(1024, 1024)]
    [InlineData(1392, 1392)]
    [InlineData(1500, 1500)]
    [InlineData(1501, 1500)]
    [InlineData(9000, 1500)]
    public void Patch_normalizes_packet_size(int requested, int expected)
    {
        var store = new HostSettingsStore(PathFor());

        store.ApplyPatch(Json(JsonSerializer.Serialize(new { packetSize = requested })));

        Assert.Equal(expected, store.Current.PacketSize);
    }

    [Theory]
    [InlineData("resolution", "P720")]
    [InlineData("fps", 120)]
    [InlineData("bitrateKbps", 40000)]
    [InlineData("codec", "Hevc")]
    [InlineData("decoder", "Hardware")]
    [InlineData("vsync", true)]
    [InlineData("framePacing", false)]
    [InlineData("hdr", true)]
    [InlineData("yuv444", true)]
    public void Patch_of_preset_controlled_field_marks_preset_custom(string field, object value)
    {
        var store = new HostSettingsStore(PathFor());
        Assert.Equal("Balanced", store.Current.Preset);

        store.ApplyPatch(Json(JsonSerializer.Serialize(
            new Dictionary<string, object> { [field] = value })));

        Assert.Equal("Custom", store.Current.Preset);
    }

    [Fact]
    public void Patch_keeps_preset_when_explicitly_set_or_not_controlled()
    {
        var store = new HostSettingsStore(PathFor());

        store.ApplyPatch(Json(JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["preset"] = "LowLatency",
            ["fps"] = 120
        })));
        Assert.Equal("LowLatency", store.Current.Preset);
        Assert.Equal(120, store.Current.Fps);

        store.ApplyPatch(Json(JsonSerializer.Serialize(new { recordFps = 240 })));
        Assert.Equal("LowLatency", store.Current.Preset);

        store.ApplyPatch(Json(JsonSerializer.Serialize(new { resolution = "P1080" })));
        Assert.Equal("LowLatency", store.Current.Preset);
    }

    [Fact]
    public void Patch_with_unusable_preset_still_marks_custom_when_values_change()
    {
        var store = new HostSettingsStore(PathFor());

        store.ApplyPatch(Json(JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["preset"] = null,
            ["fps"] = 120
        })));

        Assert.Equal("Custom", store.Current.Preset);
        Assert.Equal(120, store.Current.Fps);
    }

    [Fact]
    public void ApplyPreset_custom_sets_the_label_and_saves_without_changing_values()
    {
        var store = new HostSettingsStore(PathFor());
        var settings = store.Current;
        settings.Preset = "Balanced";
        settings.Resolution = "P720";
        settings.Fps = 90;
        settings.Hdr = true;
        settings.PacketSize = 1200;
        store.Set(settings);

        store.ApplyPreset("Custom");

        Assert.Equal("Custom", store.Current.Preset);
        Assert.Equal("P720", store.Current.Resolution);
        Assert.Equal(90, store.Current.Fps);
        Assert.True(store.Current.Hdr);

        var reloaded = new HostSettingsStore(PathFor());
        Assert.Equal("Custom", reloaded.Current.Preset);
        Assert.Equal("P720", reloaded.Current.Resolution);
        Assert.Equal(90, reloaded.Current.Fps);
        Assert.True(reloaded.Current.Hdr);
    }

    [Fact]
    public void Failed_save_keeps_previous_settings_and_reports_settingsNotSaved()
    {
        var blocker = PathFor("blocker");
        File.WriteAllText(blocker, "not a directory");
        var blockedPath = Path.Combine(blocker, "settings.json");
        var store = new HostSettingsStore(blockedPath);
        var before = store.Current;
        before.Resolution = "P720";
        before.Fps = 120;
        before.Preset = "Balanced";

        var error = Assert.Throws<NovaBridgeException>(() => store.Set(before));
        Assert.Equal("settingsNotSaved", error.Code);
        Assert.Equal(new UiStreamSettings().Resolution, store.Current.Resolution);
        Assert.Equal(new UiStreamSettings().Fps, store.Current.Fps);

        var patchError = Assert.Throws<NovaBridgeException>(
            () => store.ApplyPatch(Json(JsonSerializer.Serialize(new { resolution = "P1440" }))));
        Assert.Equal("settingsNotSaved", patchError.Code);
        Assert.Equal(new UiStreamSettings().Resolution, store.Current.Resolution);

        var presetError = Assert.Throws<NovaBridgeException>(() => store.ApplyPreset("FourKHdr"));
        Assert.Equal("settingsNotSaved", presetError.Code);
        Assert.Equal(new UiStreamSettings().Resolution, store.Current.Resolution);
    }

    [Fact]
    public void Failed_save_keeps_previous_non_default_settings()
    {
        var path = PathFor();
        var store = new HostSettingsStore(path);
        var previous = store.Current;
        previous.Resolution = "P720";
        previous.Fps = 120;
        store.Set(previous);

        File.Delete(path);
        Directory.CreateDirectory(path);
        try
        {
            var candidate = store.Current;
            candidate.Resolution = "P1440";
            candidate.Fps = 90;
            var error = Assert.Throws<NovaBridgeException>(() => store.Set(candidate));
            Assert.Equal("settingsNotSaved", error.Code);
            Assert.Equal("P720", store.Current.Resolution);
            Assert.Equal(120, store.Current.Fps);

            Assert.Throws<NovaBridgeException>(
                () => store.ApplyPatch(Json(JsonSerializer.Serialize(new { fps = 240 }))));
            Assert.Equal(120, store.Current.Fps);

            Assert.Throws<NovaBridgeException>(() => store.ApplyPreset("FourKHdr"));
            Assert.Equal("P720", store.Current.Resolution);
            Assert.Equal("Balanced", store.Current.Preset);
        }
        finally
        {
            if (Directory.Exists(path))
            {
                Directory.Delete(path);
            }
        }
    }

    [Fact]
    public void Changed_event_fires_after_successful_changes_only()
    {
        var blocked = PathFor("blocked");
        File.WriteAllText(blocked, "not a directory");
        var failed = new HostSettingsStore(Path.Combine(blocked, "settings.json"));
        var failedEvents = 0;
        failed.Changed += (_, _) => failedEvents++;
        Assert.Throws<NovaBridgeException>(() => failed.Set(failed.Current));
        Assert.Equal(0, failedEvents);

        var store = new HostSettingsStore(PathFor());
        var events = new List<UiStreamSettings>();
        store.Changed += (_, settings) => events.Add(settings);
        store.Set(store.Current);
        store.ApplyPatch(Json(JsonSerializer.Serialize(new { fps = 120 })));
        store.ApplyPreset("Custom");
        Assert.Equal(3, events.Count);
        Assert.Equal(120, events[1].Fps);
    }

    [Fact]
    public void Wrong_enum_strings_map_to_fallbacks_and_do_not_break_launch()
    {
        var store = new HostSettingsStore(PathFor());
        store.ApplyPatch(Json(JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["resolution"] = "99",
            ["aspectRatio"] = "R21x9",
            ["codec"] = "99",
            ["decoder"] = "99",
            ["audio"] = "99",
            ["displayMode"] = "99",
            ["captureSystemKeys"] = "99"
        })));

        var core = store.ToCore();

        Assert.Equal(ResolutionTier.P1080, core.Resolution);
        Assert.Equal(AspectRatio.R21x9, core.Aspect);
        Assert.Equal(VideoCodec.Auto, core.Codec);
        Assert.Equal(VideoDecoder.Auto, core.Decoder);
        Assert.Equal(AudioConfiguration.Stereo, core.Audio);
        Assert.Equal(Core.Models.DisplayMode.Fullscreen, core.DisplayMode);
        Assert.Equal(CaptureSysKeysMode.Never, core.CaptureSystemKeys);

        var args = LaunchArgumentBuilder.Build("10.0.0.7", "Desktop", core, 1234);
        Assert.Contains("2560x1080", args);
    }

    [Fact]
    public void Writes_settings_atomically_without_leaving_temp_files()
    {
        var store = new HostSettingsStore(PathFor());
        var settings = store.Current;
        settings.Fps = 120;
        store.Set(settings);

        Assert.Empty(Directory.GetFiles(_directory, "*.tmp"));
        Assert.True(File.Exists(PathFor()));
        Assert.Equal(120, new HostSettingsStore(PathFor()).Current.Fps);
    }
}

public sealed class HistoryStoreRegressionTests : IDisposable
{
    private readonly string _directory = Path.Combine(
        Path.GetTempPath(),
        "nova-history-tests-" + Guid.NewGuid().ToString("N"));

    public HistoryStoreRegressionTests()
    {
        Directory.CreateDirectory(_directory);
    }

    public void Dispose()
    {
        try
        {
            foreach (var file in Directory.GetFiles(_directory))
            {
                File.Delete(file);
            }

            Directory.Delete(_directory);
        }
        catch
        {
            // Best effort cleanup of the test's own temp directory.
        }
    }

    private string PathFor() => Path.Combine(_directory, "history.json");

    [Fact]
    public void A_failed_save_or_restore_keeps_the_checkpoint_until_the_history_can_be_written()
    {
        var path = PathFor();
        var store = new HostSessionHistoryStore(path);
        store.SaveRunning(new UiSessionRecord { Id = "first", Minutes = 5 });
        Directory.CreateDirectory(path); // Only the final rename fails.
        try
        {
            store.Add(new UiSessionRecord { Id = "first", Minutes = 6 });
            Assert.True(File.Exists(path + ".running"));
            var retry = new HostSessionHistoryStore(path);
            Assert.Equal("first", Assert.Single(retry.Snapshot()).Id);
            retry.SaveRunning(new UiSessionRecord { Id = "next" });
            Assert.True(File.Exists(path + ".running"));
        }
        finally
        {
            Directory.Delete(path);
        }

        Assert.Equal("first", Assert.Single(new HostSessionHistoryStore(path).Snapshot()).Id);
        Assert.False(File.Exists(path + ".running"));
        Assert.Equal("first", Assert.Single(new HostSessionHistoryStore(path).Snapshot()).Id);
    }

    [Fact]
    public void Flush_saves_the_history_once_the_disk_works_again()
    {
        var path = PathFor();
        var store = new HostSessionHistoryStore(path);
        store.SaveRunning(new UiSessionRecord { Id = "first", Minutes = 5 });
        Directory.CreateDirectory(path); // Only the final rename fails.
        try
        {
            store.Add(new UiSessionRecord { Id = "first", Minutes = 6 });
            Assert.True(File.Exists(path + ".running"));
            store.Flush();
            Assert.True(File.Exists(path + ".running"));
        }
        finally
        {
            Directory.Delete(path);
        }

        store.Flush();

        Assert.False(File.Exists(path + ".running"));
        var saved = Assert.Single(new HostSessionHistoryStore(path).Snapshot());
        Assert.Equal(("first", 6), (saved.Id, saved.Minutes));
    }

    [Fact]
    public void Held_spans_survive_a_checkpoint_and_old_records_without_them_still_load()
    {
        var path = PathFor();
        File.WriteAllText(path, """[{"id":"old","held":5}]""");
        var start = new DateTimeOffset(2026, 12, 22, 23, 30, 0, TimeSpan.Zero);
        var span = new UiHeldSpan(start, start.AddMinutes(30));
        new HostSessionHistoryStore(path).SaveRunning(new UiSessionRecord
        {
            Id = "new", Start = start.ToString("O"), Minutes = 90, Held = 30, HeldSpans = [span]
        });

        var records = new HostSessionHistoryStore(path).Snapshot();
        Assert.Equal(span, Assert.Single(records[0].HeldSpans!));
        Assert.Null(records[1].HeldSpans);
        Assert.Equal(span, Assert.Single(new HostSessionHistoryStore(path).Snapshot()[0].HeldSpans!));
    }

    [Fact]
    public void A_session_that_never_ended_properly_is_in_the_history_after_the_next_start()
    {
        var path = PathFor();
        new HostSessionHistoryStore(path).SaveRunning(new UiSessionRecord { Id = "s-cut", Minutes = 12, Ended = "lost" });

        var entry = Assert.Single(new HostSessionHistoryStore(path).Snapshot());
        Assert.Equal(("s-cut", 12), (entry.Id, entry.Minutes));
        Assert.Single(new HostSessionHistoryStore(path).Snapshot());
    }

    [Fact]
    public void A_session_that_ended_is_in_the_history_only_once()
    {
        var path = PathFor();
        var store = new HostSessionHistoryStore(path);
        store.SaveRunning(new UiSessionRecord { Id = "s-1", Minutes = 5 });
        store.Add(new UiSessionRecord { Id = "s-1", Minutes = 6 });
        store.SaveRunning(new UiSessionRecord { Id = "s-1", Minutes = 6 });

        Assert.Equal(6, Assert.Single(new HostSessionHistoryStore(path).Snapshot()).Minutes);
    }

    [Fact]
    public void Clone_preserves_all_session_record_fields()
    {
        var store = new HostSessionHistoryStore(PathFor());
        store.Add(new UiSessionRecord
        {
            Id = "s-1",
            Start = "2026-10-29T10:00:00Z",
            Minutes = 42,
            Held = 3,
            Ended = "error",
            Kind = "keep",
            BytesDown = 12_345,
            BytesUp = 678,
            Settings = new UiSessionSettings
            {
                Resolution = "P1440",
                Fps = 120,
                BitrateKbps = 40000,
                Codec = "Hevc",
                PacketSize = 1392,
                Yuv444 = true,
                Hdr = true
            },
            Error = "planover"
        });

        var record = Assert.Single(store.Snapshot());
        Assert.Equal("s-1", record.Id);
        Assert.Equal(12_345, record.BytesDown);
        Assert.Equal(678, record.BytesUp);
        Assert.Equal("planover", record.Error);
        Assert.NotNull(record.Settings);
        Assert.Equal("P1440", record.Settings!.Resolution);
        Assert.Equal(120, record.Settings.Fps);
        Assert.Equal(40000, record.Settings.BitrateKbps);
        Assert.Equal("Hevc", record.Settings.Codec);
        Assert.Equal(1392, record.Settings.PacketSize);
        Assert.True(record.Settings.Yuv444);
        Assert.True(record.Settings.Hdr);

        record.Settings.Resolution = "P720";
        Assert.Equal("P1440", store.Snapshot()[0].Settings!.Resolution);
    }

    [Fact]
    public void Reflection_verifies_clone_does_not_drop_any_record_field()
    {
        var properties = typeof(UiSessionRecord)
            .GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Where(property => property.CanWrite)
            .ToArray();
        Assert.NotEmpty(properties);

        var record = new UiSessionRecord();
        var expected = new Dictionary<string, object?>();
        var index = 0;
        foreach (var property in properties)
        {
            var value = CreateValue(property.PropertyType, property.Name, index++);
            property.SetValue(record, value);
            expected[property.Name] = value;
        }

        var store = new HostSessionHistoryStore(PathFor());
        store.Add(record);
        var actual = Assert.Single(store.Snapshot());

        foreach (var property in properties)
        {
            var actualValue = property.GetValue(actual);
            if (actualValue is UiSessionSettings actualSettings)
            {
                AssertSettingsEqual(Assert.IsType<UiSessionSettings>(expected[property.Name]), actualSettings);
            }
            else
            {
                Assert.Equal(expected[property.Name], actualValue);
            }
        }
    }

    [Fact]
    public void A_damaged_history_is_kept_aside_before_the_next_session_replaces_it()
    {
        var path = PathFor();
        var store = new HostSessionHistoryStore(path);
        store.Add(new UiSessionRecord { Id = "s-old" });
        store.Add(new UiSessionRecord { Id = "s-older" });
        var whole = File.ReadAllText(path);
        File.WriteAllText(path, whole[..^20]);

        var next = new HostSessionHistoryStore(path);
        next.Add(new UiSessionRecord { Id = "s-new" });

        Assert.Equal("s-new", Assert.Single(new HostSessionHistoryStore(path).Snapshot()).Id);
        Assert.Contains("s-old", File.ReadAllText(path + ".bad"));
    }

    [Fact]
    public void An_empty_entry_does_not_break_the_history()
    {
        var path = PathFor();
        File.WriteAllText(path, "[null, {\"id\":\"s-1\"}]");

        Assert.Equal("s-1", Assert.Single(new HostSessionHistoryStore(path).Snapshot()).Id);
    }

    [Fact]
    public void A_history_that_cannot_be_written_leaves_the_old_one_whole()
    {
        if (OperatingSystem.IsWindows())
        {
            return;
        }

        var directory = Directory.CreateDirectory(PathFor() + ".d").FullName;
        var path = Path.Combine(directory, "history.json");
        var store = new HostSessionHistoryStore(path);
        store.Add(new UiSessionRecord { Id = "s-1" });
        var before = File.ReadAllText(path);
        File.SetUnixFileMode(directory, UnixFileMode.UserRead | UnixFileMode.UserExecute);
        try
        {
            // The file itself can still be written, only nothing new beside it.
            store.Add(new UiSessionRecord { Id = "s-2" });
            Assert.Equal(before, File.ReadAllText(path));
        }
        finally
        {
            File.SetUnixFileMode(directory, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        }
    }

    private static object? CreateValue(Type type, string name, int index)
    {
        if (type == typeof(string))
        {
            return $"value-{name}-{index}";
        }

        if (type == typeof(int) || type == typeof(int?))
        {
            return 100 + index;
        }

        if (type == typeof(long))
        {
            return 5_000L + index;
        }

        if (type == typeof(bool))
        {
            return true;
        }

        if (type == typeof(UiHeldSpan[]))
        {
            var start = DateTimeOffset.UnixEpoch.AddMinutes(index);
            return new[] { new UiHeldSpan(start, start.AddMinutes(5)) };
        }

        if (type == typeof(UiSessionSettings))
        {
            var settings = new UiSessionSettings();
            var nestedIndex = 0;
            foreach (var property in typeof(UiSessionSettings)
                         .GetProperties(BindingFlags.Public | BindingFlags.Instance)
                         .Where(candidate => candidate.CanWrite))
            {
                property.SetValue(settings, CreateValue(property.PropertyType, property.Name, nestedIndex++));
            }

            return settings;
        }

        throw new InvalidOperationException(
            $"Update the reflection test for new field {name} of type {type.Name}.");
    }

    private static void AssertSettingsEqual(UiSessionSettings expected, UiSessionSettings actual)
    {
        foreach (var property in typeof(UiSessionSettings)
                     .GetProperties(BindingFlags.Public | BindingFlags.Instance)
                     .Where(candidate => candidate.CanWrite))
        {
            Assert.Equal(property.GetValue(expected), property.GetValue(actual));
        }
    }
}
