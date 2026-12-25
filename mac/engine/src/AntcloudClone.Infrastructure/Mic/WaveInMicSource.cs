using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace AntcloudClone.Infrastructure.Mic;

public enum MicFault
{
    /// <summary>Stopped on request, or Windows switched to another microphone.</summary>
    None,
    NoMicrophone,
    Blocked,
    Busy,
    Failed
}

/// <summary>A microphone that delivers 10 ms blocks of 44.1 kHz, 16-bit, mono sound.</summary>
public interface IMicSource
{
    /// <summary>Records until <paramref name="ct"/> is cancelled or the microphone goes away.</summary>
    MicFault Record(Action<string> onOpened, Action<byte[]> onBlock, CancellationToken ct);
}

/// <summary>Windows' default microphone. Windows converts to the needed format itself.</summary>
[SupportedOSPlatform("windows")]
public sealed class WaveInMicSource : IMicSource
{
    private const int WaveMapper = -1;
    private const int CallbackEvent = 0x00050000;
    private const int HeaderDone = 0x00000001;
    private const int PreferredDeviceQuery = 0x2015;
    private const int BufferCount = 16;
    private const string ConsentKey =
        @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";

    private static readonly TimeSpan DeviceCheckInterval = TimeSpan.FromSeconds(2);
    private static readonly int HeaderSize = Marshal.SizeOf<WaveHeader>();

    public MicFault Record(Action<string> onOpened, Action<byte[]> onBlock, CancellationToken ct)
    {
        if (IsBlockedByWindows())
        {
            return MicFault.Blocked;
        }

        if (waveInGetNumDevs() == 0)
        {
            return MicFault.NoMicrophone;
        }

        using var ready = new AutoResetEvent(false);
        var format = new WaveFormat
        {
            FormatTag = 1,
            Channels = 1,
            SamplesPerSec = MicGate.SampleRate,
            AvgBytesPerSec = MicGate.SampleRate * 2,
            BlockAlign = 2,
            BitsPerSample = 16
        };
        var opened = waveInOpen(out var device, WaveMapper, ref format,
            ready.SafeWaitHandle.DangerousGetHandle(), IntPtr.Zero, CallbackEvent);
        if (opened != 0)
        {
            return opened switch
            {
                2 or 6 => MicFault.NoMicrophone,
                4 => MicFault.Busy,
                _ => MicFault.Failed
            };
        }

        var headers = new IntPtr[BufferCount];
        var memory = Marshal.AllocHGlobal((HeaderSize + MicGate.BlockBytes) * BufferCount);
        try
        {
            for (var i = 0; i < BufferCount; i++)
            {
                headers[i] = memory + i * HeaderSize;
                Marshal.StructureToPtr(new WaveHeader
                {
                    Data = memory + BufferCount * HeaderSize + i * MicGate.BlockBytes,
                    BufferLength = MicGate.BlockBytes
                }, headers[i], false);
                if (waveInPrepareHeader(device, headers[i], HeaderSize) != 0 ||
                    waveInAddBuffer(device, headers[i], HeaderSize) != 0)
                {
                    return MicFault.Failed;
                }
            }

            if (waveInStart(device) != 0)
            {
                return MicFault.Failed;
            }

            var name = DefaultDeviceName();
            onOpened(name);
            return Pump(device, headers, name, ready, onBlock, ct);
        }
        finally
        {
            waveInReset(device);
            foreach (var header in headers.Where(header => header != IntPtr.Zero))
            {
                waveInUnprepareHeader(device, header, HeaderSize);
            }

            waveInClose(device);
            Marshal.FreeHGlobal(memory);
        }
    }

    private static MicFault Pump(IntPtr device, IntPtr[] headers, string name, AutoResetEvent ready,
        Action<byte[]> onBlock, CancellationToken ct)
    {
        var waits = new[] { ready, ct.WaitHandle };
        var next = 0;
        var checkedAt = Environment.TickCount64;
        var heardAt = checkedAt;
        while (true)
        {
            WaitHandle.WaitAny(waits, 500);
            if (ct.IsCancellationRequested)
            {
                return MicFault.None;
            }

            var now = Environment.TickCount64;
            for (var header = Read(headers[next]); (header.Flags & HeaderDone) != 0; header = Read(headers[next]))
            {
                if (header.BytesRecorded == MicGate.BlockBytes)
                {
                    var block = new byte[MicGate.BlockBytes];
                    Marshal.Copy(header.Data, block, 0, block.Length);
                    onBlock(block);
                }

                if (waveInAddBuffer(device, headers[next], HeaderSize) != 0)
                {
                    return MicFault.NoMicrophone;
                }

                heardAt = now;
                next = (next + 1) % headers.Length;
            }

            // An unplugged microphone can also just go quiet without an error.
            if (now - heardAt > DeviceCheckInterval.TotalMilliseconds)
            {
                return MicFault.NoMicrophone;
            }

            if (now - checkedAt > DeviceCheckInterval.TotalMilliseconds)
            {
                checkedAt = now;
                if (DefaultDeviceName() != name)
                {
                    return MicFault.None;
                }
            }
        }

        static WaveHeader Read(IntPtr header) => Marshal.PtrToStructure<WaveHeader>(header);
    }

    /// <summary>With access switched off, Windows may hand out silence instead of an error.</summary>
    private static bool IsBlockedByWindows()
    {
        try
        {
            return IsDenied(Registry.LocalMachine, ConsentKey) ||
                   IsDenied(Registry.CurrentUser, ConsentKey) ||
                   IsDenied(Registry.CurrentUser, ConsentKey + @"\NonPackaged");
        }
        catch (Exception ex) when (ex is System.Security.SecurityException or UnauthorizedAccessException or IOException)
        {
            return false;
        }
    }

    private static bool IsDenied(RegistryKey root, string path)
    {
        using var key = root.OpenSubKey(path);
        return string.Equals(key?.GetValue("Value") as string, "Deny", StringComparison.OrdinalIgnoreCase);
    }

    private static string DefaultDeviceName()
    {
        var id = 0;
        if (waveInMessage(new IntPtr(WaveMapper), PreferredDeviceQuery, ref id, out _) != 0 || id < 0)
        {
            id = 0;
        }

        return waveInGetDevCaps(new IntPtr(id), out var caps, Marshal.SizeOf<WaveInCaps>()) == 0
            ? caps.Name
            : string.Empty;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct WaveFormat
    {
        public ushort FormatTag;
        public ushort Channels;
        public int SamplesPerSec;
        public int AvgBytesPerSec;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort ExtraSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHeader
    {
        public IntPtr Data;
        public int BufferLength;
        public int BytesRecorded;
        public IntPtr User;
        public int Flags;
        public int Loops;
        public IntPtr Next;
        public IntPtr Reserved;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 1)]
    private struct WaveInCaps
    {
        public ushort ManufacturerId;
        public ushort ProductId;
        public int DriverVersion;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string Name;
        public int Formats;
        public ushort Channels;
        public ushort Reserved;
    }

    [DllImport("winmm.dll")]
    private static extern int waveInGetNumDevs();

    [DllImport("winmm.dll", EntryPoint = "waveInGetDevCapsW", CharSet = CharSet.Unicode)]
    private static extern int waveInGetDevCaps(IntPtr device, out WaveInCaps caps, int size);

    [DllImport("winmm.dll")]
    private static extern int waveInMessage(IntPtr device, int message, ref int deviceId, out int flags);

    [DllImport("winmm.dll")]
    private static extern int waveInOpen(out IntPtr device, int deviceId, ref WaveFormat format,
        IntPtr callback, IntPtr instance, int flags);

    [DllImport("winmm.dll")]
    private static extern int waveInPrepareHeader(IntPtr device, IntPtr header, int size);

    [DllImport("winmm.dll")]
    private static extern int waveInUnprepareHeader(IntPtr device, IntPtr header, int size);

    [DllImport("winmm.dll")]
    private static extern int waveInAddBuffer(IntPtr device, IntPtr header, int size);

    [DllImport("winmm.dll")]
    private static extern int waveInStart(IntPtr device);

    [DllImport("winmm.dll")]
    private static extern int waveInReset(IntPtr device);

    [DllImport("winmm.dll")]
    private static extern int waveInClose(IntPtr device);
}
