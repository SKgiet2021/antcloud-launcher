using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using AntcloudClone.Core.Contracts;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Api;
using AntcloudClone.Infrastructure.Client;
using AntcloudClone.Infrastructure.Games;
using AntcloudClone.Infrastructure.Host;
using AntcloudClone.Infrastructure.Mic;
using AntcloudClone.Infrastructure.Socket;
using AntcloudClone.Infrastructure.Storage;
using AntcloudClone.Infrastructure.Tailscale;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace AntcloudClone.Desktop;

public partial class MainWindow : Window
{
    private const string BridgeScript = """
        (function () {
          if (window.nova) return;
          const pending = new Map();
          const handlers = new Map();
          let nextId = 1;

          window.chrome.webview.addEventListener('message', (event) => {
            const message = event.data;
            if (!message || typeof message !== 'object') return;
            if (message.__nova_response) {
              const entry = pending.get(message.id);
              if (!entry) return;
              pending.delete(message.id);
              if (message.error) entry.reject(new Error(String(message.error)));
              else entry.resolve(message.result);
              return;
            }
            if (message.__nova_event) {
              const list = handlers.get(message.event);
              if (!list) return;
              for (const handler of list.slice()) {
                try { handler(message.payload); } catch (error) { console.error(error); }
              }
            }
          });

          window.nova = {
            invoke(method, payload) {
              return new Promise((resolve, reject) => {
                const id = nextId++;
                pending.set(id, { resolve, reject });
                window.chrome.webview.postMessage({ __nova_call: true, id, method, payload });
              });
            },
            on(event, handler) {
              const list = handlers.get(event) || [];
              list.push(handler);
              handlers.set(event, list);
              return () => {
                const current = handlers.get(event) || [];
                handlers.set(event, current.filter((h) => h !== handler));
              };
            }
          };
        })();
        """;

    private readonly bool _devTools;
    private SessionController? _controller;
    private WebViewEventSink? _sink;
    private NovaBridgeService? _bridge;
    private IRecordingService? _recording;
    private ClipboardSyncService? _clipboard;
    private AntcloudLinkHost? _link;
    private MicService? _mic;
    private GameService? _games;
    private bool _initialized;

    private const int WmDisplayChange = 0x007E;
    private const int WmHotKey = 0x0312;
    private const int LauncherHotKeyId = 0x4E4F5641;
    private const uint ModAlt = 0x0001;
    private const uint ModControl = 0x0002;
    private IntPtr _hwnd;
    private WindowBounds? _boundsBeforeFit;
    private WindowBounds? _fittedBounds;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    private const uint MonitorDefaultToNearest = 2;

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public int Left, Top, Right, Bottom;
        public int WorkLeft, WorkTop, WorkRight, WorkBottom;
        public uint Flags;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);

    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    private SecondDisplayController? _secondDisplay;

    public MainWindow(bool devTools = false)
    {
        _devTools = devTools;
        InitializeComponent();
        Loaded += OnLoaded;
        Closed += OnClosed;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        if (PresentationSource.FromVisual(this) is HwndSource source)
        {
            source.AddHook(WndProc);
            source.AddHook(HotKeyWndProc);
            source.AddHook(DisplayChangeWndProc);
        }

        _hwnd = new WindowInteropHelper(this).Handle;
        // Ctrl+Alt+N surfaces the launcher over a full-screen stream so the
        // second-display/clipboard controls are reachable mid-session.
        RegisterHotKey(_hwnd, LauncherHotKeyId, ModControl | ModAlt, 0x4E);
    }

    private IntPtr DisplayChangeWndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmDisplayChange)
        {
            // Run after Windows has updated the work area.
            Dispatcher.BeginInvoke(KeepOnScreen, DispatcherPriority.Background);
        }

        return IntPtr.Zero;
    }

    /// <summary>The work area of the monitor this window is on, in WPF units.</summary>
    private WindowBounds? NearestWorkArea()
    {
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        if (!GetMonitorInfo(MonitorFromWindow(_hwnd, MonitorDefaultToNearest), ref info) ||
            PresentationSource.FromVisual(this)?.CompositionTarget is not { } target)
        {
            return null;
        }

        var topLeft = target.TransformFromDevice.Transform(new Point(info.WorkLeft, info.WorkTop));
        var bottomRight = target.TransformFromDevice.Transform(new Point(info.WorkRight, info.WorkBottom));
        return new WindowBounds(topLeft.X, topLeft.Y, bottomRight.X - topLeft.X, bottomRight.Y - topLeft.Y);
    }

    private void KeepOnScreen()
    {
        if (WindowState != WindowState.Normal)
        {
            return;
        }

        var current = new WindowBounds(Left, Top, ActualWidth, ActualHeight);
        if (NearestWorkArea() is not { } area)
        {
            return;
        }

        // Go back to where the user had the window, unless they moved it since.
        var wanted = _boundsBeforeFit is { } before && _fittedBounds == current ? before : current;
        if (WindowFit.Fits(wanted, area))
        {
            _boundsBeforeFit = null;
            _fittedBounds = null;
        }
        else
        {
            _boundsBeforeFit = wanted;
            wanted = WindowFit.Into(wanted, area);
        }

        Width = wanted.Width;
        Height = wanted.Height;
        Left = wanted.Left;
        Top = wanted.Top;
        UpdateLayout();
        if (_boundsBeforeFit is not null)
        {
            _fittedBounds = new WindowBounds(Left, Top, ActualWidth, ActualHeight);
        }
    }

    private IntPtr HotKeyWndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == WmHotKey && wParam.ToInt32() == LauncherHotKeyId)
        {
            Show();
            if (WindowState == WindowState.Minimized)
            {
                WindowState = WindowState.Normal;
            }

            Activate();
            Topmost = true;
            Topmost = false;
            handled = true;
        }

        return IntPtr.Zero;
    }

    private async void OnLoaded(object sender, RoutedEventArgs e)
    {
        if (_initialized)
        {
            return;
        }

        _initialized = true;
        try
        {
            await InitializeWebViewAsync();
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, "Antcloud could not start its UI.\n\n" + ex.Message, "Antcloud", MessageBoxButton.OK, MessageBoxImage.Error);
            Close();
        }
    }

    private async Task InitializeWebViewAsync()
    {
        var webRoot = Path.Combine(AppContext.BaseDirectory, "web");
        if (!File.Exists(Path.Combine(webRoot, "index.html")))
        {
            throw new DirectoryNotFoundException("The web bundle was not found at " + webRoot);
        }

        var userData = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "NOVA",
            "WebView2");
        Directory.CreateDirectory(userData);

        var options = new CoreWebView2EnvironmentOptions();
        if (_devTools)
        {
            options.AdditionalBrowserArguments = "--remote-debugging-port=9222";
        }

        var environment = await CoreWebView2Environment.CreateAsync(userDataFolder: userData, options: options);
        await Web.EnsureCoreWebView2Async(environment);

        Web.DefaultBackgroundColor = System.Drawing.Color.FromArgb(0x0B, 0x0F, 0x14);
        Web.CoreWebView2.Settings.AreDevToolsEnabled = _devTools;
        Web.CoreWebView2.Settings.AreDefaultContextMenusEnabled = _devTools;
        Web.CoreWebView2.Settings.AreBrowserAcceleratorKeysEnabled = false;
        // Hide the remaining browser chrome/affordances so the bundled UI
        // behaves like a native desktop surface: no hover URL, zoom controls,
        // pull-to-refresh/swipe navigation, autofill/password prompts, browser
        // error pages or JS alert dialogs.
        Web.CoreWebView2.Settings.IsStatusBarEnabled = false;
        Web.CoreWebView2.Settings.IsZoomControlEnabled = false;
        Web.CoreWebView2.Settings.IsPinchZoomEnabled = false;
        Web.CoreWebView2.Settings.IsSwipeNavigationEnabled = false;
        Web.CoreWebView2.Settings.IsGeneralAutofillEnabled = false;
        Web.CoreWebView2.Settings.IsPasswordAutosaveEnabled = false;
        Web.CoreWebView2.Settings.IsBuiltInErrorPageEnabled = false;
        Web.CoreWebView2.Settings.AreDefaultScriptDialogsEnabled = false;

        Web.CoreWebView2.SetVirtualHostNameToFolderMapping(
            "app.local",
            webRoot,
            CoreWebView2HostResourceAccessKind.DenyCors);

        _sink = new WebViewEventSink(Web, Dispatcher);
        BuildServices();

        Web.CoreWebView2.WebMessageReceived += OnWebMessageReceived;
        Web.CoreWebView2.NavigationStarting += (_, args) =>
        {
            // The bridge is only for the bundled UI. Never expose it to a
            // navigated external document.
            if (!args.Uri.StartsWith("https://app.local/", StringComparison.OrdinalIgnoreCase))
            {
                args.Cancel = true;
            }
        };
        Web.CoreWebView2.NewWindowRequested += (_, args) =>
        {
            args.Handled = true;
        };
        // The UI never needs a browser permission (recording and clipboard are
        // native); deny so no Chromium permission prompt can appear.
        Web.CoreWebView2.PermissionRequested += (_, args) =>
        {
            args.State = CoreWebView2PermissionState.Deny;
        };
        // Use the native save dialog instead of WebView2's download surface.
        Web.CoreWebView2.DownloadStarting += (_, args) =>
        {
            var suggested = Path.GetFileName(args.ResultFilePath);
            if (string.IsNullOrWhiteSpace(suggested))
            {
                suggested = "download.bin";
            }

            var dialog = new Microsoft.Win32.SaveFileDialog
            {
                Title = "Save file",
                FileName = suggested,
                Filter = "All files (*.*)|*.*",
                AddExtension = true
            };

            if (dialog.ShowDialog(this) == true)
            {
                args.ResultFilePath = dialog.FileName;
                args.Handled = true;
            }
            else
            {
                args.Cancel = true;
            }
        };
        await Web.CoreWebView2.AddScriptToExecuteOnDocumentCreatedAsync(BridgeScript);
        // Cache-bust the shell document so a launcher upgrade always loads the
        // matching web bundle; the hashed assets remain cacheable.
        var shellVersion = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        Web.CoreWebView2.Navigate($"https://app.local/index.html?v={shellVersion}");
    }

    private void BuildServices()
    {
        var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        var api = new AntcloudApiClient(http);
        var clientPath = QtClientLocator.Find(QtClientLocator.DefaultCandidates());
        IClientLauncher launcher = clientPath is null
            ? new MissingClientLauncher()
            : new QtClientLauncher(clientPath);

        var tailscale = new TailscaleLocator();
        var extras = new AntcloudLinkLocator(tailscale);
        _controller = new SessionController(
            api,
            new SocketIoSession(),
            launcher,
            new DpapiTokenStore(),
            new SystemClock(),
            addressResolver: new TailscaleVmAddressResolver(tailscale),
            // Remember the live VM across restarts so Start can adopt it instead
            // of asking the vendor for a second session.
            heldSessions: new HeldSessionFileStore());

        // Ctrl+F9 with Keep-alive checked hides the stream client and asks the
        // controller to park it; bring the launcher forward so the PC is usable.
        _controller.KeepAliveRequested += (_, _) => Dispatcher.BeginInvoke(() =>
        {
            if (WindowState == WindowState.Minimized)
            {
                WindowState = WindowState.Normal;
            }

            Activate();
        });

        var settings = new HostSettingsStore();
        var history = new HostSessionHistoryStore();
        var logs = new HostLogBuffer(path: Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "NOVA", "bridge.log"));
        logs.Add("info", "Antcloud host started · client=" + (clientPath ?? "not found"));

        _clipboard = new ClipboardSyncService(extras, Dispatcher,
            message => logs.Add("info", "clipboard: " + message));
        _link = new AntcloudLinkHost(log: message => logs.Add("info", "link: " + message));
        // The link also carries the list of games, so it does not depend on the clipboard.
        _link.Start();
        if (settings.Current.ClipboardSync)
        {
            _clipboard.Start();
        }
        else
        {
            _clipboard.Stop();
        }

        settings.Changed += (_, updated) =>
        {
            if (updated.ClipboardSync)
            {
                _clipboard?.Start();
            }
            else
            {
                _clipboard?.Stop();
            }
        };

        var environment = new HostEnvironmentService(api, clientPath);
        SecondDisplayController? secondDisplay = null;
        int? SecondDisplayPid() => secondDisplay?.Status.Pid;
        var shell = new NativeShell(this, clientPath, SecondDisplayPid);
        _recording = new RecordingService(clientPath, SecondDisplayPid);

        if (clientPath is not null)
        {
            secondDisplay = new SecondDisplayController(
                extras,
                new MoonlightHostStore(),
                launcher,
                new ApolloControl(),
                new SystemClock());
            _secondDisplay = secondDisplay;
        }

        _mic = new MicService(new WaveInMicSource(), log: message => logs.Add("info", "mic: " + message));
        var link = _link;
        _games = new GameService(new HttpGameLink(() => link.Status), new GameStore(), new SystemClock(),
            log: message => logs.Add("info", "games: " + message));
        _bridge = new NovaBridgeService(
            _controller,
            settings,
            history,
            logs,
            environment,
            shell,
            new SystemClock(),
            _sink!,
            _recording,
            secondDisplay,
            link: _link,
            mic: _mic,
            games: _games);
    }

    private async void OnWebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(e.Source) ||
            !e.Source.StartsWith("https://app.local/", StringComparison.OrdinalIgnoreCase))
        {
            return;
        }

        long id = 0;
        var method = string.Empty;
        try
        {
            using var document = JsonDocument.Parse(e.WebMessageAsJson);
            var root = document.RootElement;
            if (!root.TryGetProperty("__nova_call", out var call) || call.ValueKind != JsonValueKind.True)
            {
                return;
            }

            id = root.GetProperty("id").GetInt64();
            method = root.GetProperty("method").GetString() ?? string.Empty;
            JsonElement? payload = null;
            if (root.TryGetProperty("payload", out var value) &&
                value.ValueKind is not JsonValueKind.Null and not JsonValueKind.Undefined)
            {
                payload = value.Clone();
            }

            if (_bridge is null)
            {
                PostResponse(id, null, "offline");
                return;
            }

            var result = await _bridge.InvokeAsync(method, payload);
            PostResponse(id, result, null);
        }
        catch (NovaBridgeException ex)
        {
            var isLogin = method.StartsWith("session.login", StringComparison.Ordinal) ||
                          method is "session.importSaved" or "session.sendOtp" or "session.forgotPassword";
            PostResponse(id, null, isLogin ? ex.Message : ex.Code);
        }
        catch (Exception ex)
        {
            PostResponse(id, null, ex.Message);
        }
    }

    private void PostResponse(long id, object? result, string? error)
    {
        var json = JsonSerializer.Serialize(new { __nova_response = true, id, result, error }, HostJson.Options);
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (Web.CoreWebView2 is not null)
            {
                Web.CoreWebView2.PostWebMessageAsJson(json);
            }
        });
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        const int WmNcHitTest = 0x0084;
        if (msg != WmNcHitTest || WindowState == System.Windows.WindowState.Maximized)
        {
            return IntPtr.Zero;
        }

        var value = lParam.ToInt64();
        var screen = new Point((short)(value & 0xFFFF), (short)((value >> 16) & 0xFFFF));
        var point = PointFromScreen(screen);
        const double edge = 7;
        var left = point.X <= edge;
        var right = point.X >= ActualWidth - edge;
        var top = point.Y <= edge;
        var bottom = point.Y >= ActualHeight - edge;

        var hit = 0;
        if (top && left) hit = 13;          // HTTOPLEFT
        else if (top && right) hit = 14;    // HTTOPRIGHT
        else if (bottom && left) hit = 16;  // HTBOTTOMLEFT
        else if (bottom && right) hit = 17; // HTBOTTOMRIGHT
        else if (left) hit = 10;            // HTLEFT
        else if (right) hit = 11;           // HTRIGHT
        else if (top) hit = 12;             // HTTOP
        else if (bottom) hit = 15;          // HTBOTTOM

        if (hit == 0)
        {
            return IntPtr.Zero;
        }

        handled = true;
        return new IntPtr(hit);
    }

    private void OnTitleBarMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left)
        {
            return;
        }

        if (e.ClickCount == 2)
        {
            ToggleMaximize();
            return;
        }

        try
        {
            DragMove();
        }
        catch (InvalidOperationException)
        {
            // The mouse was released before the drag started.
        }
    }

    private void OnMinimizeClick(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;

    private async void OnBackClick(object sender, RoutedEventArgs e)
    {
        try
        {
            if (Web?.CoreWebView2 is null)
            {
                return;
            }

            // The SPA owns route history, so let it decide where back goes.
            await Web.CoreWebView2.ExecuteScriptAsync(
                "window.dispatchEvent(new Event('nova-native-back'));");
        }
        catch
        {
            // Window chrome must never break on a navigation failure.
        }
    }

    private void OnMaximizeClick(object sender, RoutedEventArgs e) => ToggleMaximize();

    private void OnCloseClick(object sender, RoutedEventArgs e) => Close();

    private void OnWindowStateChanged(object? sender, EventArgs e)
    {
        if (MaximizeButton is null)
        {
            return;
        }

        var maximized = WindowState == System.Windows.WindowState.Maximized;
        MaximizeIcon.Data = Geometry.Parse(
            maximized
                ? "M 3,0 V 3 H 0 M 8,0 V 3 H 11 M 11,8 H 8 V 11 M 3,11 H 0 V 8"
                : "M 0,3 V 0 H 3 M 8,0 H 11 V 3 M 11,8 V 11 H 8 M 3,11 H 0 V 8");
        MaximizeButton.ToolTip = maximized ? "Restore" : "Maximize";
    }

    private void ToggleMaximize()
    {
        WindowState = WindowState == System.Windows.WindowState.Maximized
            ? System.Windows.WindowState.Normal
            : System.Windows.WindowState.Maximized;
    }

    /// <summary>
    /// Without this the VM keeps the virtual monitor attached. It needs the
    /// network, so closing waits only briefly for it.
    /// </summary>
    private void StopSecondDisplay()
    {
        if (_secondDisplay is not { } display)
        {
            return;
        }

        try
        {
            if (display.Status.Running)
            {
                Task.Run(() => display.StopAsync()).Wait(TimeSpan.FromSeconds(5));
            }
        }
        catch
        {
            // Closing must still finish.
        }

        display.Dispose();
    }

    private void OnClosed(object? sender, EventArgs e)
    {
        try
        {
            // Finalize the MP4 before the stream window goes away, then shut
            // the client down. Leaving a hidden hold client alive makes the
            // vendor see a second stream on the next launch and reset the session.
            _recording?.Dispose();
            _mic?.Dispose();
            _games?.Dispose();
            StopSecondDisplay();
            // Save this session's history and data usage while it is still known.
            _bridge?.Shutdown();
            _controller?.Shutdown();
            _clipboard?.Dispose();
            _link?.Dispose();
            if (_hwnd != IntPtr.Zero)
            {
                UnregisterHotKey(_hwnd, LauncherHotKeyId);
            }
        }
        catch
        {
            // Best effort on shutdown.
        }

        Web.Dispose();
    }
}

internal sealed class WebViewEventSink : INovaEventSink
{
    private readonly WebView2 _web;
    private readonly Dispatcher _dispatcher;

    public WebViewEventSink(WebView2 web, Dispatcher dispatcher)
    {
        _web = web;
        _dispatcher = dispatcher;
    }

    public void Emit(string eventName, object? payload)
    {
        var json = JsonSerializer.Serialize(new { __nova_event = true, @event = eventName, payload }, HostJson.Options);
        _ = _dispatcher.InvokeAsync(() =>
        {
            if (_web.CoreWebView2 is not null)
            {
                _web.CoreWebView2.PostWebMessageAsJson(json);
            }
        });
    }
}
