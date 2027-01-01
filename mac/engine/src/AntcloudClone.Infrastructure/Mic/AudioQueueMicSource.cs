using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

[assembly: InternalsVisibleTo("AntcloudClone.Integration.Tests")]

namespace AntcloudClone.Infrastructure.Mic;

/// <summary>Maps AudioQueue/CoreAudio OSStatus codes to the faults MicService understands.</summary>
internal static class AudioQueueFaults
{
    public const int NoError = 0;
    public const int QueuePermissions = -66676;      // kAudioQueueErr_Permissions
    public const int QueueInvalidDevice = -66680;    // kAudioQueueErr_InvalidDevice
    public const int QueueCannotStart = -66681;      // kAudioQueueErr_CannotStart
    public const int QueueInvalidated = -66671;      // kAudioQueueErr_QueueInvalidated
    public const int HardwareBadObject = 0x216F626A; // kAudioHardwareBadObjectError ('!obj')
    public const int HardwareBadDevice = 0x21646576; // kAudioHardwareBadDeviceError ('!dev')
    public const int HardwareNotRunning = 0x73746F70; // kAudioHardwareNotRunningError ('stop')

    public static MicFault FromStatus(int status)
    {
        return status switch
        {
            NoError => MicFault.None,
            QueuePermissions => MicFault.Blocked,
            QueueInvalidDevice or QueueInvalidated or
                HardwareBadObject or HardwareBadDevice or HardwareNotRunning => MicFault.NoMicrophone,
            _ => MicFault.Failed
        };
    }
}

/// <summary>The linear PCM description AudioQueue is asked to record: 44.1 kHz, 16-bit, mono.</summary>
internal static class AudioQueueFormat
{
    public const uint LinearPcm = 0x6C70636D;        // kAudioFormatLinearPCM ('lpcm')
    public const uint SignedInteger = 0x4;           // kAudioFormatFlagIsSignedInteger
    public const uint Packed = 0x8;                  // kAudioFormatFlagIsPacked
    public const uint BigEndian = 0x2;               // kAudioFormatFlagIsBigEndian

    public static AudioStreamBasicDescription Create()
    {
        return new AudioStreamBasicDescription
        {
            SampleRate = MicGate.SampleRate,
            FormatId = LinearPcm,
            FormatFlags = SignedInteger | Packed | (BitConverter.IsLittleEndian ? 0u : BigEndian),
            BytesPerPacket = 2,
            FramesPerPacket = 1,
            BytesPerFrame = 2,
            ChannelsPerFrame = 1,
            BitsPerChannel = 16,
            Reserved = 0
        };
    }
}

[StructLayout(LayoutKind.Sequential)]
internal struct AudioStreamBasicDescription
{
    public double SampleRate;
    public uint FormatId;
    public uint FormatFlags;
    public uint BytesPerPacket;
    public uint FramesPerPacket;
    public uint BytesPerFrame;
    public uint ChannelsPerFrame;
    public uint BitsPerChannel;
    public uint Reserved;
}

/// <summary>
/// Collects the variable-sized buffers AudioQueue hands over and emits exactly
/// <see cref="MicGate.BlockBytes"/> byte blocks, keeping any remainder for the next buffer.
/// </summary>
internal sealed class BlockAssembler
{
    private readonly int _blockSize;
    private readonly byte[] _pending;
    private int _pendingCount;

    public BlockAssembler(int blockSize = MicGate.BlockBytes)
    {
        if (blockSize <= 0)
        {
            throw new ArgumentOutOfRangeException(nameof(blockSize));
        }

        _blockSize = blockSize;
        _pending = new byte[blockSize];
    }

    public int BlockSize => _blockSize;

    public int PendingBytes => _pendingCount;

    public IReadOnlyList<byte[]> Push(ReadOnlySpan<byte> chunk)
    {
        if (chunk.IsEmpty)
        {
            return Array.Empty<byte[]>();
        }

        var blocks = new List<byte[]>();
        var offset = 0;
        if (_pendingCount > 0)
        {
            var take = Math.Min(_blockSize - _pendingCount, chunk.Length);
            chunk[..take].CopyTo(_pending.AsSpan(_pendingCount));
            _pendingCount += take;
            offset += take;
            if (_pendingCount == _blockSize)
            {
                blocks.Add(_pending.ToArray());
                _pendingCount = 0;
            }
        }

        while (chunk.Length - offset >= _blockSize)
        {
            blocks.Add(chunk.Slice(offset, _blockSize).ToArray());
            offset += _blockSize;
        }

        if (offset < chunk.Length)
        {
            chunk[offset..].CopyTo(_pending.AsSpan(_pendingCount));
            _pendingCount += chunk.Length - offset;
        }

        return blocks;
    }
}

/// <summary>
/// macOS' default microphone, recorded with an AudioToolbox input queue. AudioQueue
/// converts the hardware format to the same 10 ms, 44.1 kHz, 16-bit mono blocks that
/// <see cref="WaveInMicSource"/> produces on Windows.
/// </summary>
[SupportedOSPlatform("macos")]
public sealed class AudioQueueMicSource : IMicSource
{
    private const int BufferCount = 16;
    private const int AuthorizationNotDetermined = 0;
    private const int AuthorizationRestricted = 1;
    private const int AuthorizationDenied = 2;
    private const int AuthorizationAuthorized = 3;
    private const int AuthorizationUnavailable = int.MinValue;

    private static readonly TimeSpan DeviceCheckInterval = TimeSpan.FromSeconds(2);

    // A Bluetooth headset first has to change from music to calls.
    private static readonly TimeSpan FirstSoundLimit = TimeSpan.FromSeconds(8);
    private static readonly TimeSpan PermissionWaitLimit = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan PumpWait = TimeSpan.FromMilliseconds(500);

    private static readonly AudioQueueInputCallback InputCallback = OnInputBuffer;
    private static readonly IntPtr InputCallbackPointer = Marshal.GetFunctionPointerForDelegate(InputCallback);

    public MicFault Record(Action<string> onOpened, Action<byte[]> onBlock, CancellationToken ct)
    {
        var permission = EnsurePermission(ct);
        if (ct.IsCancellationRequested)
        {
            return MicFault.None;
        }

        if (permission != MicFault.None)
        {
            return permission;
        }

        var device = Native.DefaultInputDevice();
        if (device.Id == 0)
        {
            return MicFault.NoMicrophone;
        }

        var state = new RecordingState(Environment.TickCount64);
        var userData = GCHandle.Alloc(state, GCHandleType.Normal);
        var queue = IntPtr.Zero;
        try
        {
            var format = AudioQueueFormat.Create();
            var status = Native.AudioQueueNewInput(ref format, InputCallbackPointer,
                GCHandle.ToIntPtr(userData), IntPtr.Zero, IntPtr.Zero, 0, out queue);
            if (status != 0)
            {
                queue = IntPtr.Zero;
                return AudioQueueFaults.FromStatus(status);
            }

            for (var i = 0; i < BufferCount; i++)
            {
                status = Native.AudioQueueAllocateBuffer(queue, (uint)MicGate.BlockBytes, out var buffer);
                if (status != 0)
                {
                    return AudioQueueFaults.FromStatus(status);
                }

                status = Native.AudioQueueEnqueueBuffer(queue, buffer, 0, IntPtr.Zero);
                if (status != 0)
                {
                    return AudioQueueFaults.FromStatus(status);
                }
            }

            status = Native.AudioQueueStart(queue, IntPtr.Zero);
            if (status != 0)
            {
                return AudioQueueFaults.FromStatus(status);
            }

            onOpened(device.Name);
            return Pump(state, device.Name, onBlock, ct);
        }
        finally
        {
            state.MarkStopping();
            try
            {
                if (queue != IntPtr.Zero)
                {
                    try
                    {
                        Native.AudioQueueStop(queue, 1);
                    }
                    finally
                    {
                        Native.AudioQueueDispose(queue, 1);
                    }
                }
            }
            finally
            {
                userData.Free();
                state.Dispose();
            }
        }
    }

    private static MicFault EnsurePermission(CancellationToken ct)
    {
        try
        {
            var status = Native.AuthorizationStatus();
            if (status == AuthorizationUnavailable)
            {
                return MicFault.None;
            }

            return status switch
            {
                AuthorizationAuthorized => MicFault.None,
                AuthorizationRestricted or AuthorizationDenied => MicFault.Blocked,
                AuthorizationNotDetermined => RequestPermission(ct),
                _ => MicFault.Failed
            };
        }
        catch
        {
            return MicFault.Failed;
        }
    }

    private static MicFault RequestPermission(CancellationToken ct)
    {
        var waiter = new PermissionWaiter();
        var handle = GCHandle.Alloc(waiter, GCHandleType.Normal);
        try
        {
            var block = Native.CreateAccessBlock(GCHandle.ToIntPtr(handle));
            Native.RequestAccess(block);
        }
        catch
        {
            // No callback can arrive, so release the waiter ourselves.
            try
            {
                handle.Free();
            }
            catch
            {
                // Best effort.
            }

            return MicFault.Failed;
        }

        try
        {
            if (waiter.Result.Task.Wait(PermissionWaitLimit, ct))
            {
                return waiter.Result.Task.Result ? MicFault.None : MicFault.Blocked;
            }

            return PermissionAfterTimeout();
        }
        catch (OperationCanceledException)
        {
            return MicFault.None;
        }
        catch
        {
            return MicFault.Failed;
        }
    }

    private static MicFault PermissionAfterTimeout()
    {
        try
        {
            return Native.AuthorizationStatus() switch
            {
                AuthorizationAuthorized => MicFault.None,
                AuthorizationRestricted or AuthorizationDenied => MicFault.Blocked,
                _ => MicFault.Failed
            };
        }
        catch
        {
            return MicFault.Failed;
        }
    }

    private static MicFault Pump(RecordingState state, string name, Action<byte[]> onBlock, CancellationToken ct)
    {
        var waits = new[] { state.Ready, ct.WaitHandle };
        var checkedAt = Environment.TickCount64;
        var heardAt = checkedAt;
        var heard = false;
        while (true)
        {
            WaitHandle.WaitAny(waits, (int)PumpWait.TotalMilliseconds);
            if (ct.IsCancellationRequested)
            {
                return MicFault.None;
            }

            while (state.TryDequeue(out var block))
            {
                onBlock(block);
            }

            var failure = state.Failure;
            if (failure != 0)
            {
                return (MicFault)failure;
            }

            var now = Environment.TickCount64;
            var lastData = state.LastDataTick;
            if (lastData > heardAt)
            {
                heardAt = lastData;
                heard = true;
            }

            // An unplugged microphone can go quiet without reporting an error.
            if (now - heardAt > (heard ? DeviceCheckInterval : FirstSoundLimit).TotalMilliseconds)
            {
                return MicFault.NoMicrophone;
            }

            if (now - checkedAt > DeviceCheckInterval.TotalMilliseconds)
            {
                checkedAt = now;
                var device = Native.DefaultInputDevice();
                if (device.Id == 0)
                {
                    return MicFault.NoMicrophone;
                }

                if (!string.Equals(device.Name, name, StringComparison.Ordinal))
                {
                    return MicFault.None; // The default microphone changed: open the new one.
                }
            }
        }
    }

    /// <summary>Native callback. Must never let a managed exception cross the C boundary.</summary>
    private static void OnInputBuffer(
        IntPtr userData,
        IntPtr queue,
        IntPtr buffer,
        IntPtr startTime,
        uint numberPacketDescriptions,
        IntPtr packetDescs)
    {
        RecordingState? state = null;
        try
        {
            if (userData != IntPtr.Zero)
            {
                state = GCHandle.FromIntPtr(userData).Target as RecordingState;
            }

            if (state is null)
            {
                return;
            }

            var info = Marshal.PtrToStructure<Native.AudioQueueBuffer>(buffer);
            var length = (int)Math.Min(info.AudioDataBytesCapacity, info.AudioDataByteSize);
            if (length > 0 && info.AudioData != IntPtr.Zero)
            {
                var chunk = new byte[length];
                Marshal.Copy(info.AudioData, chunk, 0, chunk.Length);
                state.AcceptAudio(chunk);
            }
        }
        catch
        {
            try
            {
                state?.Fail(MicFault.Failed);
            }
            catch
            {
                // Never throw across the native boundary.
            }
        }

        try
        {
            if (state is not null && state.TryEnqueue(queue, buffer, out var status) && status != 0)
            {
                state.Fail(AudioQueueFaults.FromStatus(status));
            }
        }
        catch
        {
            try
            {
                state?.Fail(MicFault.Failed);
            }
            catch
            {
                // Never throw across the native boundary.
            }
        }

        try
        {
            state?.Signal();
        }
        catch
        {
            // Never throw across the native boundary.
        }
    }

    private sealed class RecordingState : IDisposable
    {
        private readonly object _gate = new();
        // Its own lock: teardown must not stop the queue while an enqueue is in flight.
        private readonly object _enqueueGate = new();
        private readonly Queue<byte[]> _blocks = new();
        private readonly BlockAssembler _assembler = new(MicGate.BlockBytes);
        private readonly AutoResetEvent _ready = new(false);
        private long _lastDataTick;
        private int _failure;
        private volatile bool _stopping;

        public RecordingState(long startTick) => _lastDataTick = startTick;

        public WaitHandle Ready => _ready;

        public long LastDataTick => Volatile.Read(ref _lastDataTick);

        public int Failure => Volatile.Read(ref _failure);

        public void MarkStopping()
        {
            lock (_enqueueGate)
            {
                _stopping = true;
            }
        }

        public bool TryEnqueue(IntPtr queue, IntPtr buffer, out int status)
        {
            lock (_enqueueGate)
            {
                if (_stopping)
                {
                    status = AudioQueueFaults.NoError;
                    return false;
                }

                status = Native.AudioQueueEnqueueBuffer(queue, buffer, 0, IntPtr.Zero);
                return true;
            }
        }

        public void AcceptAudio(ReadOnlySpan<byte> data)
        {
            lock (_gate)
            {
                foreach (var block in _assembler.Push(data))
                {
                    _blocks.Enqueue(block);
                }
            }

            Volatile.Write(ref _lastDataTick, Environment.TickCount64);
        }

        public bool TryDequeue(out byte[] block)
        {
            lock (_gate)
            {
                if (_blocks.Count > 0)
                {
                    block = _blocks.Dequeue();
                    return true;
                }
            }

            block = Array.Empty<byte>();
            return false;
        }

        public void Fail(MicFault fault)
        {
            if (fault != MicFault.None)
            {
                Interlocked.CompareExchange(ref _failure, (int)fault, 0);
            }
        }

        public void Signal() => _ready.Set();

        public void Dispose() => _ready.Dispose();
    }

    private sealed class PermissionWaiter
    {
        public TaskCompletionSource<bool> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void AudioQueueInputCallback(
        IntPtr userData,
        IntPtr queue,
        IntPtr buffer,
        IntPtr startTime,
        uint numberPacketDescriptions,
        IntPtr packetDescs);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate void AccessBlockInvoke(IntPtr block, byte granted);

    private static class Native
    {
        private const string AudioToolboxPath = "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox";
        private const string CoreAudioPath = "/System/Library/Frameworks/CoreAudio.framework/CoreAudio";
        private const string CoreFoundationPath = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
        private const string AVFoundationPath = "/System/Library/Frameworks/AVFoundation.framework/AVFoundation";
        private const string ObjcPath = "/usr/lib/libobjc.A.dylib";
        private const string LibSystemPath = "/usr/lib/libSystem.B.dylib";

        // AudioObject property constants.
        private const uint SystemObject = 1;
        private const uint ScopeGlobal = 0x676C6F62;             // kAudioObjectPropertyScopeGlobal ('glob')
        private const uint ElementMain = 0;                      // kAudioObjectPropertyElementMain
        private const uint DefaultInputProperty = 0x64496E20;      // kAudioHardwarePropertyDefaultInputDevice ('dIn ')
        private const uint NameProperty = 0x6C6E616D;              // kAudioObjectPropertyName ('lnam')

        // Objective-C block layout (64-bit, BLOCK_IS_GLOBAL).
        private const int BlockFlagsOffset = 8;
        private const int BlockReservedOffset = 12;
        private const int BlockInvokeOffset = 16;
        private const int BlockDescriptorOffset = 24;
        private const int BlockCapturedOffset = 32;
        private const int BlockSize = 40;
        private const int BlockIsGlobal = 1 << 28;

        private static readonly IntPtr BlockClass = LoadBlockClass();
        private static readonly IntPtr BlockDescriptor = CreateBlockDescriptor();
        private static readonly AccessBlockInvoke AccessInvoke = OnAccessGranted;
        private static readonly IntPtr AccessInvokePointer = Marshal.GetFunctionPointerForDelegate(AccessInvoke);

        private static readonly IntPtr Objc = NativeLibrary.Load(ObjcPath);
        // Loads the framework that the class below comes from.
        private static readonly IntPtr MediaTypeAudio = LoadMediaTypeAudio();
        private static readonly IntPtr CaptureDeviceClass = objc_getClass("AVCaptureDevice");
        private static readonly IntPtr AuthorizationSelector =
            sel_registerName("authorizationStatusForMediaType:");
        private static readonly IntPtr RequestAccessSelector =
            sel_registerName("requestAccessForMediaType:completionHandler:");

        public static int AuthorizationStatus()
        {
            if (CaptureDeviceClass == IntPtr.Zero || MediaTypeAudio == IntPtr.Zero)
            {
                return AuthorizationUnavailable;
            }

            return (int)objc_msgSend_Authorization(CaptureDeviceClass, AuthorizationSelector, MediaTypeAudio);
        }

        public static void RequestAccess(IntPtr block)
        {
            if (CaptureDeviceClass == IntPtr.Zero || MediaTypeAudio == IntPtr.Zero)
            {
                throw new InvalidOperationException("AVCaptureDevice authorization is unavailable.");
            }

            objc_msgSend_RequestAccess(CaptureDeviceClass, RequestAccessSelector, MediaTypeAudio, block);
        }

        public static IntPtr CreateAccessBlock(IntPtr captured)
        {
            if (IntPtr.Size != 8)
            {
                throw new PlatformNotSupportedException("AudioQueueMicSource requires 64-bit macOS.");
            }

            var block = Marshal.AllocHGlobal(BlockSize);
            Marshal.WriteIntPtr(block, 0, BlockClass);
            Marshal.WriteInt32(block, BlockFlagsOffset, BlockIsGlobal);
            Marshal.WriteInt32(block, BlockReservedOffset, 0);
            Marshal.WriteIntPtr(block, BlockInvokeOffset, AccessInvokePointer);
            Marshal.WriteIntPtr(block, BlockDescriptorOffset, BlockDescriptor);
            Marshal.WriteIntPtr(block, BlockCapturedOffset, captured);
            return block;
        }

        public static (uint Id, string Name) DefaultInputDevice()
        {
            var address = new AudioObjectPropertyAddress
            {
                Selector = DefaultInputProperty,
                Scope = ScopeGlobal,
                Element = ElementMain
            };
            var size = 4u;
            var status = AudioObjectGetPropertyDataUInt32(
                SystemObject, ref address, 0, IntPtr.Zero, ref size, out var id);
            if (status != 0 || id == 0)
            {
                return (0, string.Empty);
            }

            return (id, DeviceNameFor(id));
        }

        private static string DeviceNameFor(uint id)
        {
            var address = new AudioObjectPropertyAddress
            {
                Selector = NameProperty,
                Scope = ScopeGlobal,
                Element = ElementMain
            };
            var size = (uint)IntPtr.Size;
            var status = AudioObjectGetPropertyDataPointer(
                id, ref address, 0, IntPtr.Zero, ref size, out var name);
            if (status != 0 || name == IntPtr.Zero)
            {
                return string.Empty;
            }

            try
            {
                var length = CFStringGetLength(name);
                if (length <= 0)
                {
                    return string.Empty;
                }

                var count = (int)Math.Min((long)length, 1024);
                var buffer = Marshal.AllocHGlobal(count * 2);
                try
                {
                    CFStringGetCharacters(name, new CFStringRange { Location = 0, Length = count }, buffer);
                    var chars = new char[count];
                    Marshal.Copy(buffer, chars, 0, count);
                    return new string(chars);
                }
                finally
                {
                    Marshal.FreeHGlobal(buffer);
                }
            }
            finally
            {
                CFRelease(name);
            }
        }

        private static IntPtr LoadFirst(string first, string second)
        {
            if (NativeLibrary.TryLoad(first, out var handle))
            {
                return handle;
            }

            return NativeLibrary.TryLoad(second, out handle) ? handle : NativeLibrary.Load(first);
        }

        private static IntPtr LoadBlockClass()
        {
            var library = LoadFirst(LibSystemPath, "/usr/lib/system/libsystem_blocks.dylib");
            return NativeLibrary.GetExport(library, "_NSConcreteGlobalBlock");
        }

        private static IntPtr LoadMediaTypeAudio()
        {
            var library = NativeLibrary.Load(AVFoundationPath);
            return Marshal.ReadIntPtr(NativeLibrary.GetExport(library, "AVMediaTypeAudio"));
        }

        private static IntPtr CreateBlockDescriptor()
        {
            var descriptor = Marshal.AllocHGlobal(IntPtr.Size * 2);
            Marshal.WriteIntPtr(descriptor, 0, IntPtr.Zero);
            Marshal.WriteIntPtr(descriptor, IntPtr.Size, new IntPtr(BlockSize));
            return descriptor;
        }

        private static void OnAccessGranted(IntPtr block, byte granted)
        {
            GCHandle handle = default;
            try
            {
                if (block == IntPtr.Zero)
                {
                    return;
                }

                var raw = Marshal.ReadIntPtr(block, BlockCapturedOffset);
                if (raw == IntPtr.Zero)
                {
                    return;
                }

                Marshal.WriteIntPtr(block, BlockCapturedOffset, IntPtr.Zero);
                handle = GCHandle.FromIntPtr(raw);
                if (handle.Target is PermissionWaiter waiter)
                {
                    waiter.Result.TrySetResult(granted != 0);
                }
            }
            catch
            {
                // Never throw across the Objective-C block boundary.
            }
            finally
            {
                try
                {
                    if (handle.IsAllocated)
                    {
                        handle.Free();
                    }
                }
                catch
                {
                    // Best effort.
                }
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        internal struct AudioQueueBuffer
        {
            public uint AudioDataBytesCapacity;
            public IntPtr AudioData;
            public uint AudioDataByteSize;
            public IntPtr UserData;
            public uint PacketDescriptionCapacity;
            public IntPtr PacketDescriptions;
            public uint PacketDescriptionCount;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct AudioObjectPropertyAddress
        {
            public uint Selector;
            public uint Scope;
            public uint Element;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CFStringRange
        {
            public nint Location;
            public nint Length;
        }

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueNewInput(
            ref AudioStreamBasicDescription format,
            IntPtr callback,
            IntPtr userData,
            IntPtr callbackRunLoop,
            IntPtr callbackRunLoopMode,
            uint flags,
            out IntPtr queue);

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueAllocateBuffer(IntPtr queue, uint bufferByteSize, out IntPtr buffer);

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueEnqueueBuffer(IntPtr queue, IntPtr buffer, uint numPacketDescs, IntPtr packetDescs);

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueStart(IntPtr queue, IntPtr startTime);

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueStop(IntPtr queue, byte immediate);

        [DllImport(AudioToolboxPath, CallingConvention = CallingConvention.Cdecl)]
        public static extern int AudioQueueDispose(IntPtr queue, byte immediate);

        [DllImport(CoreAudioPath, EntryPoint = "AudioObjectGetPropertyData", CallingConvention = CallingConvention.Cdecl)]
        private static extern int AudioObjectGetPropertyDataUInt32(
            uint objectId,
            ref AudioObjectPropertyAddress address,
            uint qualifierDataSize,
            IntPtr qualifierData,
            ref uint ioDataSize,
            out uint data);

        [DllImport(CoreAudioPath, EntryPoint = "AudioObjectGetPropertyData", CallingConvention = CallingConvention.Cdecl)]
        private static extern int AudioObjectGetPropertyDataPointer(
            uint objectId,
            ref AudioObjectPropertyAddress address,
            uint qualifierDataSize,
            IntPtr qualifierData,
            ref uint ioDataSize,
            out IntPtr data);

        [DllImport(CoreFoundationPath, CallingConvention = CallingConvention.Cdecl)]
        private static extern nint CFStringGetLength(IntPtr str);

        [DllImport(CoreFoundationPath, CallingConvention = CallingConvention.Cdecl)]
        private static extern void CFStringGetCharacters(IntPtr str, CFStringRange range, IntPtr buffer);

        [DllImport(CoreFoundationPath, CallingConvention = CallingConvention.Cdecl)]
        private static extern void CFRelease(IntPtr value);

        [DllImport(ObjcPath, CallingConvention = CallingConvention.Cdecl)]
        private static extern IntPtr objc_getClass([MarshalAs(UnmanagedType.LPUTF8Str)] string name);

        [DllImport(ObjcPath, CallingConvention = CallingConvention.Cdecl)]
        private static extern IntPtr sel_registerName([MarshalAs(UnmanagedType.LPUTF8Str)] string name);

        [DllImport(ObjcPath, EntryPoint = "objc_msgSend", CallingConvention = CallingConvention.Cdecl)]
        private static extern nint objc_msgSend_Authorization(
            IntPtr receiver,
            IntPtr selector,
            IntPtr mediaType);

        [DllImport(ObjcPath, EntryPoint = "objc_msgSend", CallingConvention = CallingConvention.Cdecl)]
        private static extern void objc_msgSend_RequestAccess(
            IntPtr receiver,
            IntPtr selector,
            IntPtr mediaType,
            IntPtr block);
    }
}
