using System.Net.NetworkInformation;
using System.Reflection;
using AntcloudClone.Infrastructure.Host;
using Xunit;

namespace AntcloudClone.Integration.Tests;

/// <summary>
/// The meter reports what the session connection carried: no idle-baseline
/// subtraction, accumulation across reconnects/adapters, and a fresh segment
/// when a counter resets and goes backwards.
/// </summary>
public sealed class SessionDataMeterTests
{
    [Fact]
    public void Stop_without_start_returns_zero()
    {
        var meter = new SessionDataMeter(_ => null);

        var (down, up) = meter.Stop();

        Assert.Equal(0, down);
        Assert.Equal(0, up);
        Assert.False(meter.IsRunning);
    }

    [Fact]
    public void Reports_all_bytes_the_connection_carried()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(10), rxDelta: 10_000, txDelta: 1_000);

        var (down, up) = meter.Stop();

        Assert.Equal(10_000, down);
        Assert.Equal(1_000, up);
    }

    [Fact]
    public void Idle_baseline_subtraction_is_removed()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(10), rxDelta: 10_000, txDelta: 1_000);

        // The retired API subtracted an ambient rate from the session total.
        // If a build still exposes it, invoking it must not change the figure.
        var setBaseline = typeof(SessionDataMeter).GetMethod(
            "SetIdleBaseline",
            BindingFlags.Public | BindingFlags.Instance);
        setBaseline?.Invoke(meter, new object[] { 1_000L, 100L, TimeSpan.FromSeconds(10) });

        var (down, up) = meter.Stop();

        Assert.Equal(10_000, down);
        Assert.Equal(1_000, up);
        Assert.Null(setBaseline);
    }

    [Fact]
    public void Reentering_a_stream_accumulates_previous_segments()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 1_000, txDelta: 100);

        // A reconnect enters Streaming again while the same session record is active.
        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 2_000, txDelta: 200);

        var (down, up) = meter.Stop();

        Assert.Equal(3_000, down);
        Assert.Equal(300, up);
    }

    [Fact]
    public void Adapter_change_mid_session_adds_both_segments_without_prior_counters()
    {
        var first = new FakeInterface("fake0");
        var second = new FakeInterface("fake1");
        second.Advance(TimeSpan.Zero, rxDelta: 5_000, txDelta: 500);
        IInterfaceCounters current = first;
        var meter = new SessionDataMeter(_ => current);

        meter.Start("10.0.0.1");
        first.Advance(TimeSpan.FromSeconds(5), rxDelta: 1_000, txDelta: 100);

        current = second;
        meter.Sample("10.0.0.1");
        second.Advance(TimeSpan.FromSeconds(5), rxDelta: 2_000, txDelta: 200);

        var (down, up) = meter.Stop();

        Assert.Equal(3_000, down);
        Assert.Equal(300, up);
    }

    [Fact]
    public void Counter_going_backwards_starts_a_new_segment()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 1_000, txDelta: 100);
        meter.Start("10.0.0.1");

        fake.ResetCounters();
        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 500, txDelta: 50);

        var (down, up) = meter.Stop();

        Assert.Equal(1_500, down);
        Assert.Equal(150, up);
    }

    [Fact]
    public void A_counter_reset_before_the_next_sample_counts_the_new_value()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        meter.Start("10.0.0.1");
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 1_000, txDelta: 100);
        meter.Sample("10.0.0.1");

        fake.ResetCounters();
        fake.Advance(TimeSpan.FromSeconds(5), rxDelta: 500, txDelta: 50);
        meter.Sample("10.0.0.1");

        Assert.Equal((1_500L, 150L), meter.Stop());
    }

    [Fact]
    public void ResolveByRoute_uses_the_interface_windows_routes_to_the_vm_ip()
    {
        var loopback = NetworkInterface.GetAllNetworkInterfaces()
            .FirstOrDefault(n => n.NetworkInterfaceType == NetworkInterfaceType.Loopback &&
                                 n.OperationalStatus == OperationalStatus.Up);
        Assert.NotNull(loopback);

        var meter = new SessionDataMeter();
        meter.Start("127.0.0.1");

        Assert.Equal(loopback!.Name, meter.AdapterName);
        meter.Stop();
    }

    [Fact]
    public void Mac_counters_are_read_beyond_4_GB()
    {
        // As macOS answers for an adapter that received 26.3 GB and sent 5 GB.
        var data = new byte[180];
        BitConverter.GetBytes(26_299_372_934L).CopyTo(data, 116);
        BitConverter.GetBytes(5_000_000_000L).CopyTo(data, 124);

        Assert.Equal((26_299_372_934L, 5_000_000_000L), MacInterfaceCounters.Parse(data));
        Assert.Equal((-1L, -1L), MacInterfaceCounters.Parse(data.AsSpan(0, 100)));
    }

    [Fact]
    public void Mac_counters_are_the_ones_dotnet_cuts_off_at_4_GB()
    {
        if (!OperatingSystem.IsMacOS())
        {
            return;
        }

        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces()
                     .Where(n => n.OperationalStatus == OperationalStatus.Up))
        {
            var cut = nic.GetIPStatistics();
            var (rx, tx) = new NetworkInterfaceCounters(nic).Read();

            // Read a moment later, and .NET's figure is rounded down.
            Assert.InRange((rx - cut.BytesReceived) & 0xFFFFFFFF, 0, 200_000_000);
            Assert.InRange((tx - cut.BytesSent) & 0xFFFFFFFF, 0, 200_000_000);
        }

        Assert.Equal((-1L, -1L), MacInterfaceCounters.Read("nosuch0"));
    }

    [Fact]
    public void Meter_reports_running_only_between_start_and_stop()
    {
        var fake = new FakeInterface("fake0");
        var meter = new SessionDataMeter(_ => fake);

        Assert.False(meter.IsRunning);

        meter.Start("10.0.0.1");
        Assert.True(meter.IsRunning);
        Assert.Equal("fake0", meter.AdapterName);

        meter.Stop();
        Assert.False(meter.IsRunning);
    }

    [Fact]
    public void Unresolvable_adapter_leaves_the_meter_idle()
    {
        var meter = new SessionDataMeter(_ => null);

        meter.Start("10.0.0.1");

        Assert.False(meter.IsRunning);
        Assert.Equal("none", meter.AdapterName);
    }

    [Fact]
    public void A_failed_counter_read_does_not_count_all_traffic_since_boot()
    {
        var iface = new FlakyInterface();
        var meter = new SessionDataMeter(_ => iface);

        iface.Value = (5_000_000_000, 700_000_000);
        meter.Start("10.0.0.1");
        iface.Value = (-1, -1);
        meter.Sample("10.0.0.1");
        iface.Value = (5_000_001_000, 700_000_100);

        Assert.Equal((1_000L, 100L), meter.Stop());
    }

    private sealed class FlakyInterface : IInterfaceCounters
    {
        public (long Rx, long Tx) Value { get; set; }
        public string Name => "Wi-Fi";
        public (long Rx, long Tx) Read() => Value;
    }

    private sealed class FakeInterface : IInterfaceCounters
    {
        private long _rx;
        private long _tx;

        public FakeInterface(string name)
        {
            Name = name;
        }

        public string Name { get; }

        public DateTimeOffset Clock { get; private set; } =
            new(2026, 12, 2, 10, 0, 0, TimeSpan.Zero);

        public (long Rx, long Tx) Read() => (_rx, _tx);

        public void ResetCounters()
        {
            _rx = 0;
            _tx = 0;
        }

        public void Advance(TimeSpan by, long rxDelta, long txDelta)
        {
            Clock += by;
            _rx += rxDelta;
            _tx += txDelta;
        }
    }
}
