namespace AntcloudClone.Infrastructure.Mic;

/// <summary>
/// Decides which 10 ms blocks are worth sending. The receiver on the cloud PC only shortens
/// its waiting line while nothing arrives, so a microphone that never pauses would slowly
/// build up to half a second of delay. Silence is therefore not sent at all.
/// </summary>
public sealed class MicGate
{
    public const int SampleRate = 44_100;
    public const int BlockBytes = SampleRate / 100 * 2;

    // The receiver takes 100 ms at a time; the extra 40 ms rides out network jitter.
    private const int PreRollBlocks = 14;
    private const int HoldBlocks = 50;
    private const int BlocksPerSlot = 100;
    private const double QuietestThreshold = -65;
    private const double LoudestThreshold = -45;
    private const double MarginDb = 10;

    // Hum, fans and the constant offset of cheap sound chips sit below 200 Hz, speech above.
    // Two such filters in a row are only used for judging loudness, never on what is sent.
    private const double HighPass = 0.9723;

    private readonly Queue<byte[]> _preRoll = new();
    private readonly double[] _slotFloors = new double[8];
    private int _slot;
    private int _slotFill;
    private int _hold;
    private double _lastIn1, _lastOut1, _lastIn2, _lastOut2;
    private double _power;

    public MicGate() => Array.Fill(_slotFloors, double.PositiveInfinity);

    /// <summary>Loudness of the last 30 ms or so, in dB below the loudest possible.</summary>
    public double Level { get; private set; } = -100;

    /// <summary>True while blocks are being passed on.</summary>
    public bool IsOpen => _hold > 0;

    /// <summary>Takes one block and returns the blocks to send now, oldest first.</summary>
    public IReadOnlyList<byte[]> Push(byte[] block)
    {
        Level = MeasureDb(block);
        TrackFloor(Level);

        var wasOpen = IsOpen;
        if (Level > Threshold())
        {
            _hold = HoldBlocks;
        }
        else if (_hold > 0)
        {
            _hold--;
        }

        if (wasOpen && IsOpen)
        {
            return [block];
        }

        _preRoll.Enqueue(block);
        if (_preRoll.Count > PreRollBlocks)
        {
            _preRoll.Dequeue();
        }

        if (!IsOpen)
        {
            return [];
        }

        var burst = _preRoll.ToArray();
        _preRoll.Clear();
        return burst;
    }

    private double MeasureDb(ReadOnlySpan<byte> pcm)
    {
        var samples = System.Runtime.InteropServices.MemoryMarshal.Cast<byte, short>(pcm);
        double squares = 0;
        foreach (var sample in samples)
        {
            var value = sample / 32768.0;
            _lastOut1 = HighPass * (_lastOut1 + value - _lastIn1);
            _lastIn1 = value;
            _lastOut2 = HighPass * (_lastOut2 + _lastOut1 - _lastIn2);
            _lastIn2 = _lastOut1;
            squares += _lastOut2 * _lastOut2;
        }

        // Louder counts at once; quieter fades over a few blocks, so noise does not flicker.
        var power = squares / Math.Max(1, samples.Length);
        _power = power > _power ? (power + _power) / 2 : _power * 0.7 + power * 0.3;
        return Math.Max(-100, 10 * Math.Log10(_power + 1e-12));
    }

    private double Threshold()
        => Math.Clamp(_slotFloors.Min() + MarginDb, QuietestThreshold, LoudestThreshold);

    /// <summary>The quietest moment of the last eight seconds is the room's own noise.</summary>
    private void TrackFloor(double level)
    {
        if (_slotFill == BlocksPerSlot)
        {
            _slot = (_slot + 1) % _slotFloors.Length;
            _slotFloors[_slot] = double.PositiveInfinity;
            _slotFill = 0;
        }

        _slotFill++;
        _slotFloors[_slot] = Math.Min(_slotFloors[_slot], level);
    }
}
