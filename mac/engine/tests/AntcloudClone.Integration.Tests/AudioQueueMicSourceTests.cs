using System.Runtime.InteropServices;
using AntcloudClone.Infrastructure.Mic;

namespace AntcloudClone.Integration.Tests;

public class AudioQueueMicSourceTests
{
    private static readonly byte[] Nothing = [];

    [Fact]
    public void Audio_queue_errors_map_to_the_same_faults_as_windows()
    {
        Assert.Equal(MicFault.None, AudioQueueFaults.FromStatus(AudioQueueFaults.NoError));
        Assert.Equal(MicFault.Blocked, AudioQueueFaults.FromStatus(AudioQueueFaults.QueuePermissions));
        Assert.Equal(MicFault.NoMicrophone, AudioQueueFaults.FromStatus(AudioQueueFaults.QueueInvalidDevice));
        Assert.Equal(MicFault.NoMicrophone, AudioQueueFaults.FromStatus(AudioQueueFaults.QueueInvalidated));
        Assert.Equal(MicFault.NoMicrophone, AudioQueueFaults.FromStatus(AudioQueueFaults.HardwareBadObject));
        Assert.Equal(MicFault.NoMicrophone, AudioQueueFaults.FromStatus(AudioQueueFaults.HardwareBadDevice));
        Assert.Equal(MicFault.NoMicrophone, AudioQueueFaults.FromStatus(AudioQueueFaults.HardwareNotRunning));
    }

    [Theory]
    [InlineData(AudioQueueFaults.QueueCannotStart)]
    [InlineData(-1)]
    [InlineData(-50)]
    [InlineData(0x77686F3F)] // 'who?'
    public void Unexpected_errors_are_reported_as_failed(int status)
    {
        Assert.Equal(MicFault.Failed, AudioQueueFaults.FromStatus(status));
    }

    [Fact]
    public void Input_format_is_44_1_khz_16_bit_mono_little_endian_pcm()
    {
        var format = AudioQueueFormat.Create();
        var expectedFlags = AudioQueueFormat.SignedInteger | AudioQueueFormat.Packed |
                            (BitConverter.IsLittleEndian ? 0u : AudioQueueFormat.BigEndian);

        Assert.Equal(MicGate.SampleRate, format.SampleRate);
        Assert.Equal(AudioQueueFormat.LinearPcm, format.FormatId);
        Assert.Equal(expectedFlags, format.FormatFlags);
        Assert.Equal(2u, format.BytesPerPacket);
        Assert.Equal(1u, format.FramesPerPacket);
        Assert.Equal(2u, format.BytesPerFrame);
        Assert.Equal(1u, format.ChannelsPerFrame);
        Assert.Equal(16u, format.BitsPerChannel);
        Assert.Equal(0u, format.Reserved);
        Assert.Equal(40, Marshal.SizeOf<AudioStreamBasicDescription>());
        Assert.Equal(882, MicGate.BlockBytes);
    }

    [Fact]
    public void A_complete_buffer_becomes_one_block_unchanged()
    {
        var assembler = new BlockAssembler();
        var input = Pattern(MicGate.BlockBytes);

        var blocks = assembler.Push(input);

        Assert.Single(blocks);
        Assert.Equal(input, blocks[0]);
        Assert.Equal(0, assembler.PendingBytes);
    }

    [Fact]
    public void Chunks_smaller_than_a_block_are_joined_across_callbacks()
    {
        var assembler = new BlockAssembler();
        var input = Pattern(MicGate.BlockBytes);
        var split = new[] { 1, 100, 281, 500 };

        var produced = new List<byte[]>();
        var offset = 0;
        foreach (var length in split)
        {
            produced.AddRange(assembler.Push(input.AsSpan(offset, length)));
            offset += length;

            if (offset < MicGate.BlockBytes)
            {
                Assert.Empty(produced);
                Assert.Equal(offset, assembler.PendingBytes);
            }
        }

        Assert.Equal(MicGate.BlockBytes, offset);
        Assert.Single(produced);
        Assert.Equal(input, produced[0]);
        Assert.Equal(0, assembler.PendingBytes);
    }

    [Fact]
    public void A_large_buffer_is_split_into_consecutive_blocks()
    {
        var assembler = new BlockAssembler();
        var size = MicGate.BlockBytes;
        var input = Pattern(size * 3 + 100);

        var blocks = assembler.Push(input);

        Assert.Equal(3, blocks.Count);
        for (var i = 0; i < blocks.Count; i++)
        {
            Assert.Equal(input.AsSpan(i * size, size).ToArray(), blocks[i]);
        }

        Assert.Equal(100, assembler.PendingBytes);
    }

    [Fact]
    public void Leftover_bytes_are_carried_into_the_next_block()
    {
        var assembler = new BlockAssembler();
        var size = MicGate.BlockBytes;
        var input = Pattern(size * 2);

        var first = assembler.Push(input.AsSpan(0, size + 441));
        Assert.Single(first);
        Assert.Equal(input.AsSpan(0, size).ToArray(), first[0]);
        Assert.Equal(441, assembler.PendingBytes);

        var second = assembler.Push(input.AsSpan(size + 441));
        Assert.Single(second);
        Assert.Equal(input.AsSpan(size, size).ToArray(), second[0]);
        Assert.Equal(0, assembler.PendingBytes);
    }

    [Fact]
    public void Empty_chunks_do_not_disturb_pending_bytes()
    {
        var assembler = new BlockAssembler();
        var input = Pattern(MicGate.BlockBytes);

        Assert.Empty(assembler.Push(input.AsSpan(0, 400)));
        Assert.Empty(assembler.Push(Nothing));
        Assert.Equal(400, assembler.PendingBytes);

        var blocks = assembler.Push(input.AsSpan(400));
        Assert.Single(blocks);
        Assert.Equal(input, blocks[0]);
        Assert.Equal(0, assembler.PendingBytes);
    }

    [Fact]
    public void Assembly_can_use_a_smaller_block_size()
    {
        var assembler = new BlockAssembler(4);
        var input = Pattern(14);

        var first = assembler.Push(input.AsSpan(0, 6));
        Assert.Single(first);
        Assert.Equal(input.AsSpan(0, 4).ToArray(), first[0]);
        Assert.Equal(2, assembler.PendingBytes);

        var second = assembler.Push(input.AsSpan(6));
        Assert.Equal(2, second.Count);
        Assert.Equal(input.AsSpan(4, 4).ToArray(), second[0]);
        Assert.Equal(input.AsSpan(8, 4).ToArray(), second[1]);
        Assert.Equal(2, assembler.PendingBytes);
    }

    private static byte[] Pattern(int length)
        => Enumerable.Range(0, length).Select(i => (byte)(i * 31 + 7)).ToArray();
}
