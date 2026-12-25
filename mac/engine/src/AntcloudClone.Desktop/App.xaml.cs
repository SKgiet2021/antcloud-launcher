using System.IO;
using System.Windows;
using AntcloudClone.Core.Services;
using AntcloudClone.Infrastructure.Storage;

namespace AntcloudClone.Desktop;

public partial class App : Application
{
    private Mutex? _singleInstance;
    private bool _ownsInstance;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstance = new Mutex(true, "Antcloud.Desktop.Launcher", out _ownsInstance);
        if (!_ownsInstance)
        {
            MessageBox.Show("Antcloud is already running.", "Antcloud", MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }

        // Keep tokens, logs and diagnostics out of broad sandbox-readable
        // inherited ACLs on %LOCALAPPDATA%.
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var tokenDir = Path.Combine(local, "AntcloudClone");
        var novaDir = Path.Combine(local, "NOVA");
        AppDataAcl.SecureDirectory(tokenDir, recursive: true);
        AppDataAcl.SecureDirectory(novaDir);
        AppDataAcl.SecureFile(Path.Combine(tokenDir, "refresh.token"));
        AppDataAcl.SecureFile(Path.Combine(novaDir, "bridge.log"));
        AppDataAcl.SecureFile(Path.Combine(novaDir, "bridge.log.1"));
        AppDataAcl.SecureFile(Path.Combine(novaDir, "client.log"));
        AppDataAcl.SecureFile(Path.Combine(novaDir, "client.log.1"));

        // Older builds logged raw Proxmox endpoints. Scrub existing logs once
        // before the new redacting writer appends anything else.
        Redactor.SanitizeFile(Path.Combine(novaDir, "bridge.log"));
        Redactor.SanitizeFile(Path.Combine(novaDir, "bridge.log.1"));
        Redactor.SanitizeFile(Path.Combine(novaDir, "client.log"));
        Redactor.SanitizeFile(Path.Combine(novaDir, "client.log.1"));

        // CDP exposes every native bridge method to any local process. Only
        // honour --devtools when the developer explicitly opts in.
        var devTools = e.Args.Any(a => string.Equals(a, "--devtools", StringComparison.OrdinalIgnoreCase)) &&
                       string.Equals(Environment.GetEnvironmentVariable("ANTCLOUD_DEVTOOLS"), "1", StringComparison.Ordinal);
        var window = new MainWindow(devTools);
        window.Show();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        if (_ownsInstance)
        {
            _singleInstance?.ReleaseMutex();
        }

        _singleInstance?.Dispose();
        base.OnExit(e);
    }
}
