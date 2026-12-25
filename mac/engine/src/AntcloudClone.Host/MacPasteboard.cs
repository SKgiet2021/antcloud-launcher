using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace AntcloudClone.Host;

/// <summary>
/// Native side of <see cref="MacPasteboard"/>. Tests supply their own fake so
/// the real pasteboard is never touched.
/// </summary>
internal interface IPasteboardNative
{
    long GetChangeCount();

    bool RespondsToAccessBehavior();

    long GetAccessBehavior();

    string? ReadText();

    void WriteText(string text);
}

/// <summary>
/// macOS NSPasteboard backend for <see cref="ClipboardSync"/> using objc_msgSend
/// P/Invoke. Every call runs inside its own autorelease pool, polling reads only
/// the change count, and pasteboards marked concealed or transient (password
/// managers) are never read as text. Clipboard text is never logged.
/// </summary>
[SupportedOSPlatform("macos")]
public sealed class MacPasteboard : IClipboardAccess
{
    private readonly IPasteboardNative _native;
    private volatile string _clipboardAccess = "ok";

    public MacPasteboard()
        : this(new NativePasteboard())
    {
    }

    internal MacPasteboard(IPasteboardNative native)
    {
        _native = native ?? throw new ArgumentNullException(nameof(native));
    }

    /// <summary>
    /// The last access answer seen before reading text: "ok", "ask" or "denied".
    /// Reading this never touches the clipboard.
    /// </summary>
    public string ClipboardAccess => _clipboardAccess;

    public Task<long> GetChangeCountAsync(CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        return Task.FromResult(_native.GetChangeCount());
    }

    public Task<string?> ReadTextAsync(CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();

        // macOS 15.4 and later ask before reading the clipboard unless the person
        // already chose. Older systems have no accessBehavior selector.
        var access = _native.RespondsToAccessBehavior()
            ? MapAccessBehavior(_native.GetAccessBehavior())
            : "ok";
        _clipboardAccess = access;
        if (access == "denied")
        {
            return Task.FromResult<string?>(null);
        }

        return Task.FromResult(_native.ReadText());
    }

    public Task WriteTextAsync(string text, CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(text);
        ct.ThrowIfCancellationRequested();
        _native.WriteText(text);
        return Task.CompletedTask;
    }

    private static string MapAccessBehavior(long behavior) => behavior switch
    {
        1 => "ask",
        3 => "denied",
        _ => "ok"
    };

    private sealed class NativePasteboard : IPasteboardNative
    {
        private const string ObjCLib = "/usr/lib/libobjc.A.dylib";
        private const string AppKitPath = "/System/Library/Frameworks/AppKit.framework/AppKit";
        private const string StringType = "public.utf8-plain-text";
        private static readonly string[] PrivateTypes =
        {
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType"
        };

        private static readonly IntPtr PasteboardClass;
        private static readonly IntPtr StringClass;
        private static readonly IntPtr SelGeneralPasteboard;
        private static readonly IntPtr SelChangeCount;
        private static readonly IntPtr SelTypes;
        private static readonly IntPtr SelContainsObject;
        private static readonly IntPtr SelStringForType;
        private static readonly IntPtr SelUtf8String;
        private static readonly IntPtr SelStringWithUtf8String;
        private static readonly IntPtr SelClearContents;
        private static readonly IntPtr SelSetStringForType;
        private static readonly IntPtr SelRespondsToSelector;
        private static readonly IntPtr SelAccessBehavior;

        static NativePasteboard()
        {
            if (!OperatingSystem.IsMacOS())
            {
                throw new PlatformNotSupportedException("MacPasteboard requires macOS.");
            }

            // NSPasteboard and NSString live in AppKit/Foundation; make sure the
            // frameworks are loaded in this headless process before objc_getClass.
            NativeLibrary.TryLoad(AppKitPath, out _);

            PasteboardClass = objc_getClass("NSPasteboard");
            StringClass = objc_getClass("NSString");
            if (PasteboardClass == IntPtr.Zero || StringClass == IntPtr.Zero)
            {
                throw new PlatformNotSupportedException("NSPasteboard is not available.");
            }

            SelGeneralPasteboard = sel_registerName("generalPasteboard");
            SelChangeCount = sel_registerName("changeCount");
            SelTypes = sel_registerName("types");
            SelContainsObject = sel_registerName("containsObject:");
            SelStringForType = sel_registerName("stringForType:");
            SelUtf8String = sel_registerName("UTF8String");
            SelStringWithUtf8String = sel_registerName("stringWithUTF8String:");
            SelClearContents = sel_registerName("clearContents");
            SelSetStringForType = sel_registerName("setString:forType:");
            SelRespondsToSelector = sel_registerName("respondsToSelector:");
            SelAccessBehavior = sel_registerName("accessBehavior");
        }

        public long GetChangeCount()
        {
            var pool = objc_autoreleasePoolPush();
            try
            {
                var pasteboard = GeneralPasteboard();
                return ObjCMsgSend_Long(pasteboard, SelChangeCount);
            }
            finally
            {
                objc_autoreleasePoolPop(pool);
            }
        }

        public bool RespondsToAccessBehavior()
        {
            var pool = objc_autoreleasePoolPush();
            try
            {
                var pasteboard = GeneralPasteboard();
                return ObjCMsgSend_Byte(pasteboard, SelRespondsToSelector, SelAccessBehavior) != 0;
            }
            finally
            {
                objc_autoreleasePoolPop(pool);
            }
        }

        public long GetAccessBehavior()
        {
            var pool = objc_autoreleasePoolPush();
            try
            {
                var pasteboard = GeneralPasteboard();
                return ObjCMsgSend_Long(pasteboard, SelAccessBehavior);
            }
            finally
            {
                objc_autoreleasePoolPop(pool);
            }
        }

        public string? ReadText()
        {
            var pool = objc_autoreleasePoolPush();
            try
            {
                var pasteboard = GeneralPasteboard();

                // Password managers mark secret clipboard entries with these types.
                var types = ObjCMsgSend_Ptr(pasteboard, SelTypes);
                if (types != IntPtr.Zero)
                {
                    foreach (var marker in PrivateTypes)
                    {
                        var markerString = NewString(marker);
                        if (ObjCMsgSend_Byte(types, SelContainsObject, markerString) != 0)
                        {
                            return null;
                        }
                    }
                }

                var stringType = NewString(StringType);
                var value = ObjCMsgSend_PtrPtr(pasteboard, SelStringForType, stringType);
                if (value == IntPtr.Zero)
                {
                    return null;
                }

                var utf8 = ObjCMsgSend_Ptr(value, SelUtf8String);
                return utf8 == IntPtr.Zero ? null : Marshal.PtrToStringUTF8(utf8);
            }
            finally
            {
                objc_autoreleasePoolPop(pool);
            }
        }

        public void WriteText(string text)
        {
            var pool = objc_autoreleasePoolPush();
            try
            {
                var pasteboard = GeneralPasteboard();
                ObjCMsgSend_Long(pasteboard, SelClearContents);
                ObjCMsgSend_VoidPtrPtr(
                    pasteboard,
                    SelSetStringForType,
                    NewString(text),
                    NewString(StringType));
            }
            finally
            {
                objc_autoreleasePoolPop(pool);
            }
        }

        private static IntPtr GeneralPasteboard()
        {
            var pasteboard = ObjCMsgSend_Ptr(PasteboardClass, SelGeneralPasteboard);
            if (pasteboard == IntPtr.Zero)
            {
                throw new InvalidOperationException("NSPasteboard.generalPasteboard returned nil.");
            }

            return pasteboard;
        }

        private static IntPtr NewString(string value)
        {
            var utf8 = Marshal.StringToCoTaskMemUTF8(value);
            try
            {
                return ObjCMsgSend_PtrPtr(StringClass, SelStringWithUtf8String, utf8);
            }
            finally
            {
                Marshal.FreeCoTaskMem(utf8);
            }
        }

        [DllImport(ObjCLib)]
        private static extern IntPtr objc_getClass(string name);

        [DllImport(ObjCLib)]
        private static extern IntPtr sel_registerName(string name);

        [DllImport(ObjCLib)]
        private static extern IntPtr objc_autoreleasePoolPush();

        [DllImport(ObjCLib)]
        private static extern void objc_autoreleasePoolPop(IntPtr pool);

        [DllImport(ObjCLib, EntryPoint = "objc_msgSend")]
        private static extern IntPtr ObjCMsgSend_Ptr(IntPtr receiver, IntPtr selector);

        [DllImport(ObjCLib, EntryPoint = "objc_msgSend")]
        private static extern long ObjCMsgSend_Long(IntPtr receiver, IntPtr selector);

        [DllImport(ObjCLib, EntryPoint = "objc_msgSend")]
        private static extern IntPtr ObjCMsgSend_PtrPtr(IntPtr receiver, IntPtr selector, IntPtr arg);

        [DllImport(ObjCLib, EntryPoint = "objc_msgSend")]
        private static extern byte ObjCMsgSend_Byte(IntPtr receiver, IntPtr selector, IntPtr arg);

        [DllImport(ObjCLib, EntryPoint = "objc_msgSend")]
        private static extern void ObjCMsgSend_VoidPtrPtr(IntPtr receiver, IntPtr selector, IntPtr arg1, IntPtr arg2);
    }
}
