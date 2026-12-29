using System.Net;
using System.Net.Sockets;
using UdpSocket = System.Net.Sockets.Socket;

namespace AntcloudClone.Infrastructure.Mic;

/// <summary>What the page shows about the microphone.</summary>
/// <param name="State">"off", "waiting" (on, but no stream), "live" or "error".</param>
/// <param name="Error">"noMic", "blocked", "busy" or "failed".</param>
/// <param name="Hearing">Your voice is being sent right now.</param>
public sealed record UiMicStatus(bool On, string State, string? Error = null, string? Device = null, bool Hearing = false)
{
    public static readonly UiMicStatus Off = new(false, "off");
}

/// <summary>
/// Sends this PC's microphone to the cloud PC while a stream is on screen, the same way
/// Antcloud's own launcher does: plain sound by UDP to port 9002, where Antcloud's service
/// plays it into the virtual cable that Windows there uses as its microphone.
/// </summary>
public sealed class MicService : IDisposable
{
    public const int ReceiverPort = 9002;

    private readonly IMicSource _source;
    private readonly int _port;
    private readonly TimeSpan _retryDelay;
    private readonly Action<string>? _log;
    private readonly object _gate = new();
    private bool _on;
    private string? _target;
    private CancellationTokenSource? _run;
    private Task _worker = Task.CompletedTask;
    private UiMicStatus _status = UiMicStatus.Off;

    public MicService(IMicSource source, int port = ReceiverPort, TimeSpan? retryDelay = null, Action<string>? log = null)
    {
        _source = source;
        _port = port;
        _retryDelay = retryDelay ?? TimeSpan.FromSeconds(2);
        _log = log;
    }

    public event EventHandler<UiMicStatus>? Changed;

    public UiMicStatus Status
    {
        get
        {
            lock (_gate)
            {
                return _status;
            }
        }
    }

    /// <summary>The switch.</summary>
    public void SetOn(bool on) => Update(() => _on = on);

    /// <summary>Address of the cloud PC while its stream is on screen, otherwise null.</summary>
    public void SetTarget(string? vmIp) => Update(() => _target = vmIp);

    public void Dispose()
    {
        SetOn(false);
        try
        {
            _worker.Wait(TimeSpan.FromSeconds(2));
        }
        catch (AggregateException)
        {
            // The recorder is gone either way.
        }
    }

    private void Update(Action change)
    {
        UiMicStatus? changed = null;
        lock (_gate)
        {
            var (on, target) = (_on, _target);
            change();
            if (on == _on && target == _target)
            {
                return;
            }

            _run?.Cancel();
            _run = null;
            if (_on && IPAddress.TryParse(_target, out var address))
            {
                var run = _run = new CancellationTokenSource();
                // The previous recorder must have let go of the microphone first.
                _worker = _worker.ContinueWith(_ => Run(new IPEndPoint(address, _port), run),
                    CancellationToken.None, TaskContinuationOptions.LongRunning, TaskScheduler.Default);
            }

            var status = _on ? new UiMicStatus(true, "waiting") : UiMicStatus.Off;
            if (status != _status)
            {
                _status = changed = status;
            }
        }

        if (changed is not null)
        {
            Changed?.Invoke(this, changed);
        }
    }

    private void Run(IPEndPoint receiver, CancellationTokenSource run)
    {
        MicFault? lastFault = null;
        while (!run.IsCancellationRequested)
        {
            var fault = MicFault.Failed;
            try
            {
                using var socket = new UdpSocket(receiver.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
                var gate = new MicGate();
                fault = _source.Record(
                    device =>
                    {
                        lastFault = null;
                        _log?.Invoke("sending"); // without the device: its name is often its owner's
                        Report(run, new UiMicStatus(true, "live", Device: device));
                    },
                    block =>
                    {
                        foreach (var ready in gate.Push(block))
                        {
                            Send(socket, receiver, ready);
                        }

                        var status = Status;
                        if (status.State == "live" && status.Hearing != gate.IsOpen)
                        {
                            Report(run, status with { Hearing = gate.IsOpen });
                        }
                    },
                    run.Token);
            }
            catch (Exception ex)
            {
                _log?.Invoke("recorder failed: " + ex.Message);
            }

            if (run.IsCancellationRequested)
            {
                break;
            }

            if (fault == MicFault.None)
            {
                continue; // Windows switched to another microphone: open that one.
            }

            if (fault != lastFault)
            {
                lastFault = fault;
                _log?.Invoke("not working: " + fault);
            }

            Report(run, new UiMicStatus(true, "error", fault switch
            {
                MicFault.NoMicrophone => "noMic",
                MicFault.Blocked => "blocked",
                MicFault.Busy => "busy",
                _ => "failed"
            }));
            run.Token.WaitHandle.WaitOne(_retryDelay);
        }

        _log?.Invoke("stopped");
    }

    private static void Send(UdpSocket socket, IPEndPoint receiver, byte[] block)
    {
        try
        {
            socket.SendTo(block, receiver);
        }
        catch (SocketException)
        {
            // A lost block is a tiny gap; the stream itself reports a lost connection.
        }
    }

    /// <summary>Ignores a recorder that was stopped or replaced in the meantime.</summary>
    private void Report(CancellationTokenSource run, UiMicStatus status)
    {
        lock (_gate)
        {
            if (!ReferenceEquals(run, _run) || status == _status)
            {
                return;
            }

            _status = status;
        }

        Changed?.Invoke(this, status);
    }
}
