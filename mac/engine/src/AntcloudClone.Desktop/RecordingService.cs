using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Media.Imaging;
using AntcloudClone.Infrastructure.Host;
using Microsoft.Win32;
using ScreenRecorderLib;
using DrawingImageFormat = System.Drawing.Imaging.ImageFormat;
using PixelFormat = System.Drawing.Imaging.PixelFormat;

namespace AntcloudClone.Desktop;

/// <summary>
/// Built-in recorder for the streaming client window. Video is captured with
/// Windows Graphics Capture through ScreenRecorderLib (hardware H.264 when the
/// GPU allows it); audio records the client's playback loopback plus the PC
/// microphone. Pause/resume is handled by the encoder so paused time is not
/// written into the file.
/// </summary>
internal sealed class RecordingService : IRecordingService
{
    private const string Idle = "Idle";
    private const string Recording = "Recording";
    private const string Paused = "Paused";
    private const string Finalizing = "Finalizing";
    private const string Error = "Error";

    private readonly object _gate = new();
    private readonly string? _clientPath;
    private readonly Func<int?>? _excludedProcessId;
    private readonly string _outputDirectory;
    private readonly DriveInfo? _outputDrive;

    private Recorder? _recorder;
    private Timer? _ticker;
    private string _state = Idle;
    private string? _filePath;
    private bool _filePathOwned;
    private string? _error;
    private DateTimeOffset? _startedAt;
    private DateTimeOffset? _pausedAt;
    private DateTimeOffset? _stoppedAt;
    private TimeSpan _pausedTotal;
    private int _width;
    private int _height;
    private int _fps = 60;
    private int _bitrateKbps = 20_000;
    private bool _hardware = true;
    private long _lastCpuTicks;
    private DateTimeOffset _lastCpuAt;
    private IntPtr _handle;
    private string _audioMode = "none";
    private string? _warning;
    private string _screenshotFormat = "PNG";
    private string _recorderSnapshotFormat = "PNG";
    private TaskCompletionSource<bool>? _completion;

    public RecordingService(string? clientPath, Func<int?>? excludedProcessId = null)
    {
        _clientPath = string.IsNullOrWhiteSpace(clientPath) ? null : clientPath;
        _excludedProcessId = excludedProcessId;
        var videos = Environment.GetFolderPath(Environment.SpecialFolder.MyVideos);
        if (string.IsNullOrWhiteSpace(videos))
        {
            videos = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Videos");
        }

        _outputDirectory = Path.Combine(videos, "Antcloud");
        try
        {
            Directory.CreateDirectory(_outputDirectory);
            _outputDrive = new DriveInfo(Path.GetPathRoot(_outputDirectory) ?? "C:\\");
        }
        catch
        {
            _outputDrive = null;
        }
    }

    public event EventHandler<UiRecordingStatus>? Changed;

    public UiRecordingStatus Status
    {
        get
        {
            lock (_gate)
            {
                return BuildStatus();
            }
        }
    }

    public Task<UiRecordingStatus> StartAsync(UiRecordingRequest? request, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        lock (_gate)
        {
            if (_state is Recording or Paused or Finalizing)
            {
                return Task.FromResult(BuildStatus());
            }

            var handle = FindClientWindow();
            if (handle == IntPtr.Zero)
            {
                throw new InvalidOperationException("The streaming window is not open. Start a stream first.");
            }

            _handle = handle;
            var wantsMic = request?.IncludeMic ?? true;
            var includeMic = wantsMic && CanUseMicrophone();
            var includeSystemAudio = request?.IncludeSystemAudio ?? true;
            if (!string.IsNullOrWhiteSpace(request?.ScreenshotFormat))
            {
                _screenshotFormat = RecordingRules.ResolveScreenshotFormat(request.ScreenshotFormat, _screenshotFormat);
            }
            _warning = wantsMic && !includeMic
                ? includeSystemAudio
                    ? "Microphone access is blocked by Windows privacy settings — recording system audio only."
                    : "Microphone access is blocked by Windows privacy settings — recording video only."
                : !wantsMic && !includeSystemAudio
                    ? "Audio capture is off — recording video only."
                    : null;

            _fps = Math.Clamp(request?.Fps ?? 60, 1, 240);
            _bitrateKbps = Math.Clamp(request?.BitrateKbps ?? 20_000, 1_000, 200_000);
            _hardware = request?.Hardware ?? true;
            _width = 0;
            _height = 0;
            GetClientRect(handle, out var client);
            if (client.Right > 0 && client.Bottom > 0)
            {
                _width = client.Right - client.Left;
                _height = client.Bottom - client.Top;
            }

            _filePath = RecordingRules.CreateUniqueRecordingPath(_outputDirectory, DateTime.Now);
            _filePathOwned = false;
            _error = null;
            _startedAt = DateTimeOffset.UtcNow;
            _pausedAt = null;
            _stoppedAt = null;
            _pausedTotal = TimeSpan.Zero;
            _lastCpuTicks = Process.GetCurrentProcess().TotalProcessorTime.Ticks;
            _lastCpuAt = _startedAt.Value;
            _completion = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);

            try
            {
                StartCore(handle, includeMic: includeMic, includeSystemAudio: includeSystemAudio);
                _state = Recording;
                _ticker ??= new Timer(_ => RaiseChanged(), null, TimeSpan.Zero, TimeSpan.FromMilliseconds(500));
                return Task.FromResult(BuildStatus());
            }
            catch (Exception micError)
            {
                try
                {
                    _warning = includeSystemAudio
                        ? "Microphone unavailable — recording system audio only."
                        : "Microphone unavailable — recording video only.";
                    StartCore(handle, includeMic: false, includeSystemAudio: includeSystemAudio);
                    _state = Recording;
                    _ticker ??= new Timer(_ => RaiseChanged(), null, TimeSpan.Zero, TimeSpan.FromMilliseconds(500));
                    return Task.FromResult(BuildStatus());
                }
                catch
                {
                    try
                    {
                        _warning = "Audio unavailable — recording video only. (" + micError.Message + ")";
                        StartCore(handle, includeMic: false, includeSystemAudio: false);
                        _state = Recording;
                        _ticker ??= new Timer(_ => RaiseChanged(), null, TimeSpan.Zero, TimeSpan.FromMilliseconds(500));
                        return Task.FromResult(BuildStatus());
                    }
                    catch (Exception ex)
                    {
                        _state = Error;
                        _error = RecordingRules.DescribeFailure(ex.Message);
                        _startedAt = null;
                        _stoppedAt = null;
                        _recorder?.Dispose();
                        _recorder = null;
                        return Task.FromResult(BuildStatus());
                    }
                }
            }
        }
    }

    /// <summary>Build and start one recorder attempt. Called under the lock.</summary>
    private void StartCore(IntPtr handle, bool includeMic, bool includeSystemAudio)
    {
        try
        {
            if (_filePathOwned && !string.IsNullOrWhiteSpace(_filePath) && File.Exists(_filePath))
            {
                File.Delete(_filePath);
            }
        }
        catch
        {
            // Leave the partial file for the next attempt.
        }

        var source = new WindowRecordingSource(handle)
        {
            IsCursorCaptureEnabled = true,
            IsBorderRequired = false
        };

        var audioSources = new List<AudioSourceBase>();
        if (includeSystemAudio)
        {
            audioSources.Add(LoopbackAudioSource.Default);
        }

        if (includeMic)
        {
            audioSources.Add(CaptureAudioSource.Default);
        }

        var options = new RecorderOptions
        {
            SourceOptions = new SourceOptions
            {
                RecordingSources = new List<RecordingSourceBase> { source }
            },
            OutputOptions = new OutputOptions
            {
                RecorderMode = RecorderMode.Video
            },
            VideoEncoderOptions = new VideoEncoderOptions
            {
                Framerate = _fps,
                Bitrate = _bitrateKbps * 1000,
                IsHardwareEncodingEnabled = _hardware,
                IsFixedFramerate = true,
                IsLowLatencyEnabled = false,
                IsMp4FastStartEnabled = true,
                Encoder = new H264VideoEncoder
                {
                    EncoderProfile = H264Profile.High,
                    BitrateMode = H264BitrateControlMode.Quality
                }
            },
            AudioOptions = new AudioOptions
            {
                IsAudioEnabled = includeSystemAudio || includeMic,
                AudioSources = audioSources,
                Bitrate = AudioBitrate.bitrate_192kbps,
                Channels = AudioChannels.Stereo
            },
            SnapshotOptions = new SnapshotOptions
            {
                SnapshotFormat = _screenshotFormat == "JPEG" ? ImageFormat.JPEG : ImageFormat.PNG,
                SnapshotsDirectory = _outputDirectory
            }
        };

        DetachAndDisposeRecorder();
        try
        {
            var recorder = Recorder.CreateRecorder(options);
            recorder.OnRecordingComplete += OnRecordingComplete;
            recorder.OnRecordingFailed += OnRecordingFailed;
            _recorder = recorder;
            _filePathOwned = true;
            recorder.Record(_filePath);
            _audioMode = RecordingRules.ResolveAudioLabel(includeMic, includeSystemAudio);
            _recorderSnapshotFormat = _screenshotFormat;
        }
        catch
        {
            DetachAndDisposeRecorder();
            throw;
        }
    }

    /// <summary>Detach events before disposing so a failed recorder cannot call
    /// back into a replacement attempt.</summary>
    private void DetachAndDisposeRecorder(bool deferDispose = false)
    {
        var recorder = _recorder;
        _recorder = null;
        if (recorder is null)
        {
            return;
        }

        try
        {
            recorder.OnRecordingComplete -= OnRecordingComplete;
            recorder.OnRecordingFailed -= OnRecordingFailed;
        }
        catch
        {
            // Events may already be gone.
        }

        if (deferDispose)
        {
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    recorder.Dispose();
                }
                catch
                {
                    // Disposal is best effort.
                }
            });
            return;
        }

        try
        {
            recorder.Dispose();
        }
        catch
        {
            // Disposal is best effort.
        }
    }

    public UiRecordingStatus Pause()
    {
        lock (_gate)
        {
            if (_state != Recording || _recorder is null)
            {
                return BuildStatus();
            }

            try
            {
                _recorder.Pause();
                _state = Paused;
                _pausedAt = DateTimeOffset.UtcNow;
            }
            catch (Exception ex)
            {
                Fail(ex);
            }

            return BuildStatus();
        }
    }

    public UiRecordingStatus Resume()
    {
        lock (_gate)
        {
            if (_state != Paused || _recorder is null)
            {
                return BuildStatus();
            }

            try
            {
                _recorder.Resume();
                if (_pausedAt is not null)
                {
                    _pausedTotal += DateTimeOffset.UtcNow - _pausedAt.Value;
                }

                _pausedAt = null;
                _state = Recording;
            }
            catch (Exception ex)
            {
                Fail(ex);
            }

            return BuildStatus();
        }
    }

    public UiRecordingStatus Stop()
    {
        lock (_gate)
        {
            if (_recorder is null || _state is Idle or Finalizing or Error)
            {
                return BuildStatus();
            }

            try
            {
                _stoppedAt = DateTimeOffset.UtcNow;
                _state = Finalizing;
                _recorder.Stop();
            }
            catch (Exception ex)
            {
                Fail(ex);
            }

            return BuildStatus();
        }
    }

    public UiScreenshotResult Screenshot(string? format = null)
    {
        lock (_gate)
        {
            _screenshotFormat = RecordingRules.ResolveScreenshotFormat(format, _screenshotFormat);
            var wantedFormat = _screenshotFormat;
            var activeRecording = _recorder is not null && _state is Recording or Paused;
            var handle = activeRecording ? _handle : FindClientWindow();
            if (handle == IntPtr.Zero)
            {
                handle = _handle;
            }

            if (handle == IntPtr.Zero)
            {
                return new UiScreenshotResult { Ok = false, Error = "The streaming window is not open." };
            }

            var extension = wantedFormat == "JPEG" ? "jpg" : "png";
            var path = Path.Combine(_outputDirectory, $"Antcloud-{DateTime.Now:yyyyMMdd-HHmmss-fff}.{extension}");

            if (activeRecording)
            {
                return CaptureRecordingSnapshot(_recorder!, path, wantedFormat);
            }

            return CaptureWindow(handle, path);
        }
    }

    private UiScreenshotResult CaptureRecordingSnapshot(Recorder recorder, string path, string wantedFormat)
    {
        var recorderFormat = _recorderSnapshotFormat == "JPEG" ? "JPEG" : "PNG";
        try
        {
            if (string.Equals(recorderFormat, wantedFormat, StringComparison.OrdinalIgnoreCase))
            {
                var ok = recorder.TakeSnapshot(path);
                return new UiScreenshotResult
                {
                    Ok = ok,
                    Path = ok ? path : null,
                    Error = ok ? null : "The recorder did not return a snapshot."
                };
            }

            var recorderExtension = recorderFormat == "JPEG" ? "jpg" : "png";
            var tempPath = Path.Combine(_outputDirectory, $".Antcloud-snapshot-{Guid.NewGuid():N}.{recorderExtension}");
            try
            {
                var ok = recorder.TakeSnapshot(tempPath);
                if (!ok)
                {
                    return new UiScreenshotResult { Ok = false, Error = "The recorder did not return a snapshot." };
                }

                ReencodeSnapshot(tempPath, path, wantedFormat);
                return new UiScreenshotResult { Ok = true, Path = path };
            }
            finally
            {
                try { File.Delete(tempPath); } catch { }
            }
        }
        catch (Exception ex)
        {
            return new UiScreenshotResult { Ok = false, Error = ex.Message };
        }
    }

    /// <summary>The recorder may still be writing the snapshot when TakeSnapshot returns.</summary>
    private static FileStream OpenFinishedFile(string path)
    {
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None);
                if (file.Length > 0 || attempt >= 40)
                {
                    return file;
                }

                file.Dispose();
            }
            catch (IOException) when (attempt < 40)
            {
                // Not written yet, or still open in the recorder.
            }

            Thread.Sleep(25);
        }
    }

    private static void ReencodeSnapshot(string sourcePath, string destinationPath, string format)
    {
        BitmapFrame frame;
        using (var input = OpenFinishedFile(sourcePath))
        {
            var decoder = BitmapDecoder.Create(input, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            frame = BitmapFrame.Create(decoder.Frames[0]);
        }

        BitmapEncoder encoder = string.Equals(format, "JPEG", StringComparison.OrdinalIgnoreCase)
            ? new JpegBitmapEncoder { QualityLevel = 90 }
            : new PngBitmapEncoder();
        encoder.Frames.Add(frame);
        using var output = File.Create(destinationPath);
        encoder.Save(output);
    }

    /// <summary>
    /// Capture the client window without an active recorder. PrintWindow works
    /// for the Direct3D-rendered stream window even when it is behind another
    /// application, so the screenshot action is independent of recording.
    /// </summary>
    private UiScreenshotResult CaptureWindow(IntPtr handle, string path)
    {
        try
        {
            if (!GetClientRect(handle, out var client))
            {
                return new UiScreenshotResult { Ok = false, Error = "Could not measure the streaming window." };
            }

            var width = client.Right - client.Left;
            var height = client.Bottom - client.Top;
            if (width <= 0 || height <= 0)
            {
                return new UiScreenshotResult { Ok = false, Error = "The streaming window has no drawable area." };
            }

            using var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            using var graphics = Graphics.FromImage(bitmap);
            var hdc = graphics.GetHdc();
            bool captured;
            try
            {
                captured = PrintWindow(handle, hdc, 3);
            }
            finally
            {
                graphics.ReleaseHdc(hdc);
            }

            if (!captured)
            {
                return new UiScreenshotResult { Ok = false, Error = "Windows did not return a snapshot for the stream window." };
            }

            bitmap.Save(path, Path.GetExtension(path).Equals(".jpg", StringComparison.OrdinalIgnoreCase)
                ? DrawingImageFormat.Jpeg
                : DrawingImageFormat.Png);

            return new UiScreenshotResult { Ok = true, Path = path };
        }
        catch (Exception ex)
        {
            return new UiScreenshotResult { Ok = false, Error = ex.Message };
        }
    }

    public void Dispose()
    {
        Task? completion = null;
        lock (_gate)
        {
            _ticker?.Dispose();
            _ticker = null;
            if (_recorder is not null && _state is Recording or Paused)
            {
                try
                {
                    _stoppedAt = DateTimeOffset.UtcNow;
                    _state = Finalizing;
                    completion = _completion?.Task;
                    _recorder.Stop();
                }
                catch (Exception ex)
                {
                    Fail(ex);
                    completion = null;
                }
            }
            else if (_recorder is not null && _state == Finalizing)
            {
                completion = _completion?.Task;
            }
        }

        if (completion is not null)
        {
            _ = completion.Wait(TimeSpan.FromSeconds(10));
        }

        lock (_gate)
        {
            DetachAndDisposeRecorder();
        }
    }

    private void OnRecordingComplete(object? sender, RecordingCompleteEventArgs e)
    {
        TaskCompletionSource<bool>? completion;
        lock (_gate)
        {
            if (!string.IsNullOrWhiteSpace(e.FilePath))
            {
                _filePath = e.FilePath;
            }

            _state = Idle;
            // The times stay until the next start, so the finished video keeps its length.
            _stoppedAt ??= DateTimeOffset.UtcNow;
            _warning = null;
            _ticker?.Dispose();
            _ticker = null;
            DetachAndDisposeRecorder(deferDispose: true);
            completion = _completion;
        }

        RaiseChanged();
        completion?.TrySetResult(true);
    }

    private void OnRecordingFailed(object? sender, RecordingFailedEventArgs e)
    {
        var message = string.IsNullOrWhiteSpace(e.Error) ? "Recording failed." : e.Error;
        TaskCompletionSource<bool>? completion;
        lock (_gate)
        {
            if (!string.IsNullOrWhiteSpace(e.FilePath))
            {
                _filePath = e.FilePath;
            }

            Fail(new InvalidOperationException(message));
            completion = _completion;
        }

        RaiseChanged();
        completion?.TrySetResult(false);
    }

    private static bool CanUseMicrophone()
    {
        try
        {
            const string subKey = @"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";
            using (var user = Registry.CurrentUser.OpenSubKey(subKey))
            {
                if (string.Equals(user?.GetValue("Value") as string, "Deny", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
            }

            using (var machine = Registry.LocalMachine.OpenSubKey(subKey))
            {
                if (string.Equals(machine?.GetValue("Value") as string, "Deny", StringComparison.OrdinalIgnoreCase))
                {
                    return false;
                }
            }

            return Recorder.GetSystemAudioCaptureDevices().Any();
        }
        catch
        {
            return false;
        }
    }

    private void Fail(Exception ex)
    {
        _state = Error;
        _error = RecordingRules.DescribeFailure(ex.Message);
        _startedAt = null;
        _pausedAt = null;
        _stoppedAt = null;
        _pausedTotal = TimeSpan.Zero;
        _ticker?.Dispose();
        _ticker = null;
        DetachAndDisposeRecorder(deferDispose: true);
    }

    private void RaiseChanged()
    {
        UiRecordingStatus status;
        lock (_gate)
        {
            status = BuildStatus();
        }

        try
        {
            Changed?.Invoke(this, status);
        }
        catch
        {
            // A dead UI must not break the recorder.
        }
    }

    private UiRecordingStatus BuildStatus()
    {
        var now = DateTimeOffset.UtcNow;
        var elapsed = TimeSpan.Zero;
        if (_startedAt is not null)
        {
            elapsed = RecordingRules.ComputeElapsed(_startedAt.Value, _pausedAt, _pausedTotal, now, _stoppedAt);
        }

        var process = Process.GetCurrentProcess();
        var cpuPercent = 0d;
        try
        {
            var cpu = process.TotalProcessorTime;
            var wall = (now - _lastCpuAt).TotalMilliseconds;
            if (wall > 0)
            {
                cpuPercent = Math.Max(0, (cpu.Ticks - _lastCpuTicks) / (double)TimeSpan.TicksPerMillisecond / wall / Environment.ProcessorCount * 100);
                _lastCpuTicks = cpu.Ticks;
                _lastCpuAt = now;
            }
        }
        catch
        {
            // Process metrics are optional.
        }

        long diskFree = 0;
        try
        {
            diskFree = _outputDrive?.AvailableFreeSpace ?? 0;
        }
        catch
        {
            // Drive may have been removed.
        }

        long fileBytes = 0;
        try
        {
            fileBytes = _filePath is not null && File.Exists(_filePath) ? new FileInfo(_filePath).Length : 0;
        }
        catch
        {
            // The size is only for show.
        }

        return new UiRecordingStatus
        {
            State = _state,
            FilePath = _filePath,
            ElapsedMs = (long)Math.Max(0, elapsed.TotalMilliseconds),
            Width = _width,
            Height = _height,
            Fps = _fps,
            BitrateKbps = _bitrateKbps,
            Hardware = _hardware,
            Audio = _audioMode,
            Warning = _warning,
            Error = _error,
            ProcessCpuPercent = Math.Round(cpuPercent, 1),
            WorkingSetBytes = process.WorkingSet64,
            DiskFreeBytes = diskFree,
            FileBytes = fileBytes
        };
    }

    private IntPtr FindClientWindow()
        => ClientWindowFinder.FindStreamWindow(_clientPath, _excludedProcessId);

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    private static extern bool GetClientRect(IntPtr hWnd, out Rect rect);

    [DllImport("user32.dll")]
    private static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
}
