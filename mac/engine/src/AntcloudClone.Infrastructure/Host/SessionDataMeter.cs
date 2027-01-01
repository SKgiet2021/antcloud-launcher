using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace AntcloudClone.Infrastructure.Host;

/// <summary>A byte-counter source for one interface, swappable for tests.</summary>
public interface IInterfaceCounters
{
    /// <summary>Friendly name of the interface being metered.</summary>
    string Name { get; }

    /// <summary>Cumulative bytes received/sent since boot; negative when the read failed.</summary>
    (long Rx, long Tx) Read();
}

/// <summary>Reads a real NetworkInterface's counters.</summary>
internal sealed class NetworkInterfaceCounters : IInterfaceCounters
{
    private readonly NetworkInterface _nic;

    public NetworkInterfaceCounters(NetworkInterface nic)
    {
        _nic = nic;
        Name = nic.Name;
    }

    public string Name { get; }

    public (long Rx, long Tx) Read()
    {
        if (OperatingSystem.IsMacOS())
        {
            return MacInterfaceCounters.Read(Name);
        }

        try
        {
            var stats = _nic.GetIPStatistics();
            return (stats.BytesReceived, stats.BytesSent);
        }
        catch
        {
            return (-1, -1);
        }
    }
}

/// <summary>
/// The full 64-bit byte counters of macOS. .NET reads 32-bit ones there, which
/// start again at 0 every 4.3 GB and cannot be told from an adapter that was reset.
/// </summary>
internal static class MacInterfaceCounters
{
    // struct ifmibdata in net/if_mib.h.
    private const int ReceivedOffset = 116;
    private const int SentOffset = 124;

    public static (long Rx, long Tx) Read(string name)
    {
        try
        {
            var index = if_nametoindex(name);
            if (index == 0)
            {
                return (-1, -1);
            }

            // CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, interface, IFDATA_GENERAL
            int[] query = [4, 18, 0, 2, (int)index, 1];
            var data = new byte[256];
            var length = (nuint)data.Length;
            return sysctl(query, (uint)query.Length, data, ref length, IntPtr.Zero, 0) == 0
                ? Parse(data.AsSpan(0, (int)length))
                : (-1, -1);
        }
        catch
        {
            return (-1, -1);
        }
    }

    internal static (long Rx, long Tx) Parse(ReadOnlySpan<byte> data)
        => data.Length < SentOffset + sizeof(long)
            ? (-1, -1)
            : (BinaryPrimitives.ReadInt64LittleEndian(data[ReceivedOffset..]),
               BinaryPrimitives.ReadInt64LittleEndian(data[SentOffset..]));

    [DllImport("libSystem.dylib")]
    private static extern uint if_nametoindex([MarshalAs(UnmanagedType.LPUTF8Str)] string name);

    [DllImport("libSystem.dylib")]
    private static extern int sysctl(int[] name, uint count, byte[] data, ref nuint length, IntPtr newData, nuint newLength);
}

/// <summary>
/// Meters the bytes one session actually moves over its connection.
///
/// The meter picks the interface Windows would route to the VM's IP and samples
/// only that interface. It reports what the connection carried during the
/// session, accumulating across Streaming, KeepAlive and reconnect segments,
/// and across adapter changes or counter resets.
/// </summary>
public sealed class SessionDataMeter
{
    private const long ResolveCacheMs = 30_000;
    private static int _networkVersion;

    static SessionDataMeter()
    {
        NetworkChange.NetworkAddressChanged += (_, _) => Interlocked.Increment(ref _networkVersion);
    }

    private readonly Func<string?, IInterfaceCounters?> _resolve;
    private readonly object _gate = new();

    private bool _sessionActive;
    private string? _vmIp;
    private IInterfaceCounters? _iface;
    private long _lastRx;
    private long _lastTx;
    private long _totalRx;
    private long _totalTx;
    private IInterfaceCounters? _cachedRoute;
    private string? _cachedVmIp;
    private long _resolvedAt;
    private int _resolvedNetworkVersion;
    private bool _lookAgain;

    public SessionDataMeter(Func<string?, IInterfaceCounters?>? resolve = null)
    {
        _resolve = resolve ?? ResolveByRouteCached;
    }

    public bool IsRunning
    {
        get
        {
            lock (_gate)
            {
                return _sessionActive && _iface is not null;
            }
        }
    }

    /// <summary>Interface chosen for the session, for diagnostics ("none" when unmatched).</summary>
    public string AdapterName
    {
        get
        {
            lock (_gate)
            {
                return _iface?.Name ?? "none";
            }
        }
    }

    /// <summary>What the session received so far, as of the last sample.</summary>
    public (long BytesDown, long BytesUp) Totals
    {
        get
        {
            lock (_gate)
            {
                return (_totalRx, _totalTx);
            }
        }
    }

    /// <summary>
    /// Begin metering a session. Calling Start again while the session is active
    /// is a segment checkpoint: totals are kept and the route is re-resolved.
    /// </summary>
    public void Start(string? vmIp)
    {
        lock (_gate)
        {
            if (!_sessionActive)
            {
                _sessionActive = true;
                _iface = null;
                _lastRx = 0;
                _lastTx = 0;
                _totalRx = 0;
                _totalTx = 0;
            }

            SampleCore(vmIp);
        }
    }

    /// <summary>
    /// Refresh the routed interface and accrue any bytes read since the last
    /// sample. A changed adapter or a counter that went backwards starts a new
    /// segment without discarding the bytes already accumulated.
    /// </summary>
    public void Sample(string? vmIp)
    {
        lock (_gate)
        {
            SampleCore(vmIp);
        }
    }

    private void SampleCore(string? vmIp)
    {
        if (!_sessionActive)
        {
            return;
        }

        _vmIp = vmIp;
        var resolved = _resolve(vmIp);
        if (resolved is null)
        {
            if (_iface is not null)
            {
                Accrue(_iface.Read());
                _iface = null;
            }

            return;
        }

        if (_iface is null)
        {
            Rebase(resolved);
            return;
        }

        if (!string.Equals(_iface.Name, resolved.Name, StringComparison.Ordinal))
        {
            Accrue(_iface.Read());
            Rebase(resolved);
            return;
        }

        Accrue(resolved.Read());
    }

    /// <summary>Finish metering the session and return its total byte counts.</summary>
    public (long BytesDown, long BytesUp) Stop()
    {
        lock (_gate)
        {
            if (!_sessionActive)
            {
                _iface = null;
                return (0, 0);
            }

            SampleCore(_vmIp);
            var totals = (_totalRx, _totalTx);
            _sessionActive = false;
            _iface = null;
            _vmIp = null;
            _lastRx = 0;
            _lastTx = 0;
            _totalRx = 0;
            _totalTx = 0;
            return totals;
        }
    }

    private void Rebase(IInterfaceCounters next)
    {
        var (rx, tx) = next.Read();
        if (rx < 0 || tx < 0)
        {
            // No usable baseline yet; the next sample tries again.
            _lookAgain = true;
            _iface = null;
            return;
        }

        _iface = next;
        _lastRx = rx;
        _lastTx = tx;
    }

    private void Accrue((long Rx, long Tx) counters)
    {
        // A failed read must not become the baseline: the next good read would
        // then add every byte since Windows started.
        if (counters.Rx < 0 || counters.Tx < 0)
        {
            _lookAgain = true;
            return;
        }

        if (counters.Rx >= _lastRx)
        {
            _totalRx += counters.Rx - _lastRx;
        }
        else
        {
            // The adapter was reset; count what it has carried since zero.
            _totalRx += counters.Rx;
        }

        _lastRx = counters.Rx;

        if (counters.Tx >= _lastTx)
        {
            _totalTx += counters.Tx - _lastTx;
        }
        else
        {
            _totalTx += counters.Tx;
        }

        _lastTx = counters.Tx;
    }

    private IInterfaceCounters? ResolveByRouteCached(string? vmIp)
    {
        var version = Volatile.Read(ref _networkVersion);
        if (!_lookAgain &&
            _cachedRoute is not null &&
            string.Equals(_cachedVmIp, vmIp, StringComparison.Ordinal) &&
            _resolvedNetworkVersion == version &&
            Environment.TickCount64 - _resolvedAt < ResolveCacheMs)
        {
            return _cachedRoute;
        }

        _lookAgain = false;
        var resolved = ResolveByRoute(vmIp);
        _cachedRoute = resolved;
        _cachedVmIp = vmIp;
        _resolvedAt = Environment.TickCount64;
        _resolvedNetworkVersion = version;
        return resolved;
    }

    /// <summary>
    /// Pick the interface Windows would route traffic to: a connected UDP socket
    /// selects the route without sending traffic. Fall back to the default route
    /// when the VM IP is missing or cannot be routed, then to an up physical NIC.
    /// </summary>
    private static IInterfaceCounters? ResolveByRoute(string? vmIp)
    {
        if (TryParseAddress(vmIp, out var target) &&
            TryFindInterfaceForTarget(target, out var routed))
        {
            return new NetworkInterfaceCounters(routed);
        }

        if (TryFindInterfaceForTarget(IPAddress.Parse("1.1.1.1"), out var defaultRouted))
        {
            return new NetworkInterfaceCounters(defaultRouted);
        }

        var candidates = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up)
            .Where(n => n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .Where(n => n.NetworkInterfaceType != NetworkInterfaceType.Tunnel)
            .Where(n => !IsVirtual(n))
            .ToList();

        if (candidates.Count == 0)
        {
            return null;
        }

        if (candidates.Count == 1)
        {
            return new NetworkInterfaceCounters(candidates[0]);
        }

        var ethernet = candidates.FirstOrDefault(n =>
            n.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.GigabitEthernet);
        if (ethernet is not null)
        {
            return new NetworkInterfaceCounters(ethernet);
        }

        return new NetworkInterfaceCounters(candidates
            .OrderByDescending(n =>
            {
                try
                {
                    return n.GetIPStatistics().BytesReceived;
                }
                catch
                {
                    return 0;
                }
            })
            .First());
    }

    private static bool TryFindInterfaceForTarget(IPAddress target, out NetworkInterface matched)
    {
        matched = null!;
        if (!TryGetLocalAddress(target, out var localAddress))
        {
            return false;
        }

        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up)
            {
                continue;
            }

            IPInterfaceProperties properties;
            try
            {
                properties = nic.GetIPProperties();
            }
            catch
            {
                continue;
            }

            foreach (var unicast in properties.UnicastAddresses)
            {
                if (AddressesEqual(unicast.Address, localAddress))
                {
                    matched = nic;
                    return true;
                }
            }
        }

        return false;
    }

    private static bool TryGetLocalAddress(IPAddress target, out IPAddress localAddress)
    {
        localAddress = null!;
        try
        {
            using var socket = new System.Net.Sockets.Socket(
                target.AddressFamily,
                SocketType.Dgram,
                ProtocolType.Udp);
            socket.Connect(new IPEndPoint(target, 9));
            if (socket.LocalEndPoint is IPEndPoint endpoint)
            {
                localAddress = Normalize(endpoint.Address);
                return true;
            }
        }
        catch (SocketException)
        {
        }
        catch (ArgumentException)
        {
        }
        catch (NotSupportedException)
        {
        }

        return false;
    }

    private static bool TryParseAddress(string? value, out IPAddress address)
    {
        address = null!;
        if (string.IsNullOrWhiteSpace(value))
        {
            return false;
        }

        var text = value.Trim();
        if (text.Length > 2 && text[0] == '[' && text[^1] == ']')
        {
            text = text[1..^1];
        }

        if (IPAddress.TryParse(text, out var parsed))
        {
            address = parsed;
            return true;
        }

        return false;
    }

    private static IPAddress Normalize(IPAddress address)
        => address.IsIPv4MappedToIPv6 ? address.MapToIPv4() : address;

    private static bool AddressesEqual(IPAddress left, IPAddress right)
        => Normalize(left).Equals(Normalize(right));

    private static bool IsVirtual(NetworkInterface n)
    {
        var name = n.Name;
        var description = n.Description ?? string.Empty;
        return name.Contains("vEthernet", StringComparison.OrdinalIgnoreCase)
            || description.Contains("Hyper-V", StringComparison.OrdinalIgnoreCase)
            || description.Contains("Virtual", StringComparison.OrdinalIgnoreCase)
            || description.Contains("Loopback", StringComparison.OrdinalIgnoreCase)
            || description.Contains("Tailscale", StringComparison.OrdinalIgnoreCase)
            || description.Contains("NordLynx", StringComparison.OrdinalIgnoreCase)
            || description.Contains("WireGuard", StringComparison.OrdinalIgnoreCase)
            || description.Contains("TAP-", StringComparison.OrdinalIgnoreCase);
    }
}
