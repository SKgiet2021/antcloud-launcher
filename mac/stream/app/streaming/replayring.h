#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <memory>
#include <vector>

namespace antcloud {

// One NAL entry copied from a Moonlight decode unit, still in Annex-B form.
struct ReplayNalSpan {
    uint32_t offset = 0;
    uint32_t length = 0;
    uint8_t type = 0;
};

struct ReplayFrameInfo {
    int64_t timeNs = 0;
    uint32_t frameNumber = 0;
    uint8_t key = 0;
    uint8_t codec = 0; // 1 H.264, 2 HEVC
    uint8_t hdr = 0;
    uint8_t colorspace = 0;
};

typedef void (*ReplayNalSink)(void* context, const uint8_t* data, size_t length, uint8_t type);
typedef void (*ReplayNalSource)(void* sourceContext, void* sinkContext, ReplayNalSink sink);

// Immutable copy of one encoded video frame. All NAL bytes and their small
// descriptors live in one allocation, made on the thread that receives it.
struct ReplayFrame {
    std::shared_ptr<const std::vector<uint8_t>> storage;
    ReplayFrameInfo info;
    uint32_t nalCount = 0;

    bool valid() const { return storage != nullptr && nalCount > 0; }
    bool key() const { return info.key != 0; }
    size_t bytes() const { return storage ? storage->size() : 0; }
    ReplayNalSpan spanAt(size_t index) const;
    const uint8_t* payload() const;

    // Copies the NALs emitted by `source` into one block of memory.
    static ReplayFrame copy(const ReplayFrameInfo& info, uint32_t nalCount,
                            size_t payloadBytes, void* sourceContext, ReplayNalSource source);
};

struct ReplayNal {
    const uint8_t* data = nullptr;
    size_t length = 0;
};

// Splits one Annex-B buffer into NAL payloads (start codes removed).
std::vector<ReplayNal> splitAnnexBNals(const uint8_t* data, size_t length);

struct ReplaySampleParts {
    std::vector<uint8_t> sample;   // picture NALs with 4-byte length prefixes
    std::vector<ReplayNal> config; // SPS/PPS (and VPS) for the format description
};

// Conversion for saving; called on the writer thread, never per received frame.
ReplaySampleParts buildReplaySample(const ReplayFrame& frame);

struct ReplayAudioChunk {
    int64_t startNs = 0;
    int64_t endNs = 0;
    std::shared_ptr<const std::vector<int16_t>> samples; // 48 kHz stereo, interleaved

    size_t bytes() const { return samples ? samples->size() * sizeof(int16_t) : 0; }
};

// 48 kHz stereo 16-bit PCM. Start is the local time of its first sample.
ReplayAudioChunk makeReplayAudioChunk(int64_t startNs, std::shared_ptr<const std::vector<int16_t>> samples);

struct ReplayDiscarded {
    std::deque<ReplayFrame> frames;
    std::deque<ReplayAudioChunk> audio;
};

struct ReplaySnapshot {
    std::vector<ReplayFrame> frames;
    std::vector<ReplayAudioChunk> audio;
    int64_t startNs = 0;
    int64_t endNs = 0;

    bool empty() const { return frames.empty(); }
    double seconds() const { return double(endNs - startNs) / 1e9; }
    size_t bytes() const;
};

// PCM for exactly [startNs, endNs), with silence where the ring has no sound.
std::vector<int16_t> buildReplayAudioPcm(const ReplaySnapshot& snapshot);

// The replay buffer. It holds whole GOPs from the newest backwards, capped by
// duration and bytes. A keyframe begins the data; gaps are handled by the caller.
class ReplayRing
{
public:
    ReplayRing();

    void setLimits(int64_t maxSpanNs, uint64_t maxBytes);
    int64_t maxSpanNs() const { return m_MaxSpanNs; }
    uint64_t maxBytes() const { return m_MaxBytes; }

    // Appends and trims. Anything removed is returned so the caller can free it
    // after releasing its lock.
    ReplayDiscarded appendVideo(ReplayFrame frame);
    ReplayDiscarded appendAudio(ReplayAudioChunk chunk);

    // Latest keyframe at or before newest - chosen, or the oldest keyframe if
    // the ring is shorter than chosen. Audio is the matching span.
    ReplaySnapshot select(int64_t chosenNs, int64_t fallbackFrameDurationNs) const;

    // Moves everything out (O(1) swap), leaving the ring waiting for a keyframe.
    std::unique_ptr<ReplayDiscarded> takeAll();

    bool empty() const { return m_Frames.empty(); }
    size_t frameCount() const { return m_Frames.size(); }
    size_t audioCount() const { return m_Audio.size(); }
    uint64_t totalBytes() const { return m_VideoBytes + m_AudioBytes; }
    bool waitingForKey() const { return m_WaitingForKey; }

private:
    uint64_t configHash(const ReplayFrame& frame) const;
    void moveFrontFrame(ReplayDiscarded& out);
    void moveFrontAudio(ReplayDiscarded& out);
    void trimLocked(ReplayDiscarded& out);
    void dropAll(ReplayDiscarded& out);

    std::deque<ReplayFrame> m_Frames;
    std::deque<ReplayAudioChunk> m_Audio;
    uint64_t m_VideoBytes = 0;
    uint64_t m_AudioBytes = 0;
    int64_t m_MaxSpanNs = 36LL * 1000000000LL;
    uint64_t m_MaxBytes = 1000000000ULL;
    bool m_WaitingForKey = true;
    bool m_HasConfig = false;
    uint64_t m_ConfigHash = 0;
};

// Asks for a keyframe immediately on start and then every 5 seconds.
class KeyframeSchedule
{
public:
    static constexpr int64_t IntervalMs = 5000;

    void start(int64_t nowMs);
    void stop();
    void markNeeded(int64_t nowMs);
    bool active() const { return m_Active; }
    bool poll(int64_t nowMs);

private:
    bool m_Active = false;
    int64_t m_NextMs = 0;
};

} // namespace antcloud
