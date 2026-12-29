#include "replayring.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace antcloud {

namespace {

constexpr int kSampleRate = 48000;
constexpr int64_t kNsPerSecond = 1000000000LL;
// Sound this far from the clock is moved; less is only the network.
constexpr int64_t kAudioResyncFrames = kSampleRate * 60 / 1000;
constexpr int64_t kAudioLookNs = kNsPerSecond / 2;
// A picture that comes out this little before the last one only has a shaky clock.
constexpr int64_t kSmallStepBackNs = kNsPerSecond / 2;
// A full picture is asked for every 5 seconds, so a longer silence is an interruption.
constexpr int64_t kMaxGapNs = 15 * kNsPerSecond;
// How much longer than its limit the ring may get while no new full picture comes.
constexpr int64_t kGroupGraceNs = 60 * kNsPerSecond;

uint64_t fnv1a(const uint8_t* data, size_t length, uint64_t hash)
{
    for (size_t i = 0; i < length; i++) {
        hash ^= data[i];
        hash *= 1099511628211ULL;
    }
    return hash;
}

bool isStartCodeAt(const uint8_t* data, size_t length, size_t at, size_t& codeLength)
{
    if (at + 3 > length) {
        return false;
    }
    if (data[at] == 0 && data[at + 1] == 0) {
        if (data[at + 2] == 1) {
            codeLength = 3;
            return true;
        }
        if (at + 4 <= length && data[at + 2] == 0 && data[at + 3] == 1) {
            codeLength = 4;
            return true;
        }
    }
    return false;
}

uint64_t configHashOfFrame(const ReplayFrame& frame)
{
    // Parameter sets, codec and colour mode must all match to reuse a format description.
    uint64_t hash = 1469598103934665603ULL;
    hash = fnv1a(&frame.info.codec, 1, hash);
    hash = fnv1a(&frame.info.hdr, 1, hash);
    hash = fnv1a(&frame.info.colorspace, 1, hash);
    const uint8_t* data = frame.payload();
    for (size_t i = 0; i < frame.nalCount; i++) {
        const ReplayNalSpan span = frame.spanAt(i);
        if (span.type == 0 || data == nullptr) {
            continue;
        }
        hash = fnv1a(data + span.offset, span.length, hash);
    }
    return hash;
}

} // namespace

namespace {

struct CopyState
{
    std::vector<uint8_t>* block = nullptr;
    size_t headerBytes = 0;
    uint32_t nalCount = 0;
    size_t payloadBytes = 0;
    size_t index = 0;
    size_t offset = 0;
};

void writeNal(void* context, const uint8_t* data, size_t length, uint8_t type)
{
    CopyState& state = *static_cast<CopyState*>(context);
    if (state.index >= state.nalCount || state.offset + length > state.payloadBytes) {
        return;
    }

    ReplayNalSpan span;
    span.offset = static_cast<uint32_t>(state.offset);
    span.length = static_cast<uint32_t>(length);
    span.type = type;
    std::memcpy(state.block->data() + state.index * sizeof(ReplayNalSpan), &span, sizeof(span));
    if (length > 0 && data != nullptr) {
        std::memcpy(state.block->data() + state.headerBytes + state.offset, data, length);
    }
    state.offset += length;
    state.index++;
}

} // namespace

ReplayFrame ReplayFrame::copy(const ReplayFrameInfo& info, uint32_t nalCount,
                              size_t payloadBytes, void* sourceContext, ReplayNalSource source)
{
    ReplayFrame frame;
    frame.info = info;
    frame.nalCount = nalCount;
    const size_t headerBytes = static_cast<size_t>(nalCount) * sizeof(ReplayNalSpan);
    auto block = std::make_shared<std::vector<uint8_t>>(headerBytes + payloadBytes);
    frame.storage = block;

    CopyState state;
    state.block = block.get();
    state.headerBytes = headerBytes;
    state.nalCount = nalCount;
    state.payloadBytes = payloadBytes;
    if (source != nullptr) {
        source(sourceContext, &state, &writeNal);
    }
    return frame;
}

ReplayNalSpan ReplayFrame::spanAt(size_t index) const
{
    ReplayNalSpan span;
    if (!storage || index >= nalCount) {
        return span;
    }
    std::memcpy(&span, storage->data() + index * sizeof(ReplayNalSpan), sizeof(span));
    return span;
}

const uint8_t* ReplayFrame::payload() const
{
    if (!storage || nalCount == 0) {
        return nullptr;
    }
    return storage->data() + static_cast<size_t>(nalCount) * sizeof(ReplayNalSpan);
}

std::vector<ReplayNal> splitAnnexBNals(const uint8_t* data, size_t length)
{
    std::vector<ReplayNal> out;
    if (data == nullptr || length == 0) {
        return out;
    }

    size_t pos = 0;
    size_t codeLength = 0;
    // Leading bytes before the first start code are not part of the stream.
    while (pos < length && !isStartCodeAt(data, length, pos, codeLength)) {
        pos++;
    }
    if (pos >= length) {
        out.push_back({data, length});
        return out;
    }

    pos += codeLength;
    while (pos < length) {
        const size_t start = pos;
        size_t nextCode = 0;
        size_t at = pos;
        while (at < length && !isStartCodeAt(data, length, at, nextCode)) {
            at++;
        }
        if (at > start) {
            out.push_back({data + start, at - start});
        }
        if (at >= length) {
            break;
        }
        pos = at + nextCode;
    }
    return out;
}

ReplaySampleParts buildReplaySample(const ReplayFrame& frame)
{
    ReplaySampleParts parts;
    if (!frame.valid()) {
        return parts;
    }

    const uint8_t* payload = frame.payload();
    for (size_t i = 0; i < frame.nalCount;) {
        const ReplayNalSpan span = frame.spanAt(i++);
        size_t length = span.length;
        // Parameter sets come whole. Picture data comes in network packets that end
        // anywhere, even inside a start code, so it is joined before it is split.
        while (span.type == 0 && i < frame.nalCount) {
            const ReplayNalSpan next = frame.spanAt(i);
            if (next.type != 0 || next.offset != span.offset + length) {
                break;
            }
            length += next.length;
            i++;
        }

        for (const ReplayNal& nal : splitAnnexBNals(payload + span.offset, length)) {
            if (nal.length == 0) {
                continue;
            }
            if (span.type != 0) {
                parts.config.push_back(nal);
                continue;
            }
            const uint32_t size = static_cast<uint32_t>(nal.length);
            const uint8_t header[4] = {
                uint8_t(size >> 24), uint8_t(size >> 16),
                uint8_t(size >> 8), uint8_t(size)
            };
            parts.sample.insert(parts.sample.end(), header, header + 4);
            parts.sample.insert(parts.sample.end(), nal.data, nal.data + nal.length);
        }
    }
    return parts;
}

ReplayAudioChunk makeReplayAudioChunk(int64_t startNs, std::shared_ptr<const std::vector<int16_t>> samples)
{
    ReplayAudioChunk chunk;
    chunk.startNs = startNs;
    chunk.samples = std::move(samples);
    const uint64_t frames = chunk.samples ? chunk.samples->size() / 2 : 0;
    chunk.endNs = startNs + static_cast<int64_t>(frames * kNsPerSecond / kSampleRate);
    return chunk;
}

size_t ReplaySnapshot::bytes() const
{
    size_t total = 0;
    for (const ReplayFrame& frame : frames) {
        total += frame.bytes();
    }
    for (const ReplayAudioChunk& chunk : audio) {
        total += chunk.bytes();
    }
    return total;
}

std::vector<int16_t> buildReplayAudioPcm(const ReplaySnapshot& snapshot)
{
    if (snapshot.endNs <= snapshot.startNs) {
        return {};
    }

    const long double sampleNs = 1e9L / kSampleRate;
    const size_t totalFrames = static_cast<size_t>(
        std::llround(static_cast<long double>(snapshot.endNs - snapshot.startNs) / sampleNs));
    std::vector<int16_t> pcm(totalFrames * 2, 0);

    const std::vector<ReplayAudioChunk>& chunks = snapshot.audio;
    auto framesIn = [&](size_t index) -> int64_t {
        return chunks[index].samples ? static_cast<int64_t>(chunks[index].samples->size() / 2) : 0;
    };
    auto clockAt = [&](size_t index) -> int64_t {
        return std::llround((static_cast<long double>(chunks[index].startNs) - snapshot.startNs) / sampleNs);
    };
    // How far the sound that starts here at `next` stays behind the clock, at the least,
    // over the next half second. Sound held up by the network comes in a burst that fills
    // its own gap, so only what lasts is really missing.
    auto lastingLag = [&](size_t index, int64_t next) -> int64_t {
        int64_t lag = INT64_MAX;
        for (size_t i = index; i < chunks.size() &&
                chunks[i].startNs - chunks[index].startNs <= kAudioLookNs; i++) {
            lag = std::min(lag, clockAt(i) - next);
            next += framesIn(i);
        }
        return lag;
    };

    // The pieces are only 5 ms long and arrive unevenly. Each placed at its own time would
    // leave a crack between any two, so each follows the one before it.
    int64_t next = 0;
    bool placed = false;
    for (size_t index = 0; index < chunks.size(); index++) {
        const ReplayAudioChunk& chunk = chunks[index];
        const int64_t frames = framesIn(index);
        if (frames == 0) {
            continue;
        }
        const int64_t clock = clockAt(index);
        if (!placed) {
            next = clock + lastingLag(index, clock);
            placed = true;
        }
        else if (clock - next > kAudioResyncFrames) {
            const int64_t lag = lastingLag(index, next);
            if (lag > kAudioResyncFrames) {
                next += lag;
            }
        }
        else if (next - clock > kAudioResyncFrames) {
            // A burst that would overlap what is already there.
            continue;
        }

        const int64_t first = next;
        next += frames;
        for (int64_t i = 0; i < frames; i++) {
            const int64_t target = first + i;
            if (target < 0 || static_cast<size_t>(target) >= totalFrames) {
                continue;
            }
            pcm[static_cast<size_t>(target) * 2] = (*chunk.samples)[i * 2];
            pcm[static_cast<size_t>(target) * 2 + 1] = (*chunk.samples)[i * 2 + 1];
        }
    }
    return pcm;
}

ReplayRing::ReplayRing() = default;

void ReplayRing::setLimits(int64_t maxSpanNs, uint64_t maxBytes)
{
    m_MaxSpanNs = std::max<int64_t>(0, maxSpanNs);
    m_MaxBytes = maxBytes;
}

uint64_t ReplayRing::configHash(const ReplayFrame& frame) const
{
    return configHashOfFrame(frame);
}

void ReplayRing::moveFrontFrame(ReplayDiscarded& out)
{
    if (m_Frames.empty()) {
        return;
    }
    m_VideoBytes -= std::min<uint64_t>(m_VideoBytes, m_Frames.front().bytes());
    out.frames.push_back(std::move(m_Frames.front()));
    m_Frames.pop_front();
}

void ReplayRing::moveFrontAudio(ReplayDiscarded& out)
{
    if (m_Audio.empty()) {
        return;
    }
    m_AudioBytes -= std::min<uint64_t>(m_AudioBytes, m_Audio.front().bytes());
    out.audio.push_back(std::move(m_Audio.front()));
    m_Audio.pop_front();
}

void ReplayRing::dropAll(ReplayDiscarded& out)
{
    while (!m_Frames.empty()) {
        moveFrontFrame(out);
    }
    while (!m_Audio.empty()) {
        moveFrontAudio(out);
    }
    m_WaitingForKey = true;
    m_HasConfig = false;
}

void ReplayRing::trimLocked(ReplayDiscarded& out)
{
    if (!m_Frames.empty()) {
        const int64_t newest = m_Frames.back().info.timeNs;
        const int64_t cutoff = newest - m_MaxSpanNs;

        // Keep from the earliest keyframe still inside the span. If every
        // keyframe is older, keep the newest GOP so a start is always possible.
        size_t keepFrom = 0;
        bool found = false;
        for (size_t i = 0; i < m_Frames.size(); i++) {
            if (m_Frames[i].key() && m_Frames[i].info.timeNs >= cutoff) {
                keepFrom = i;
                found = true;
                break;
            }
        }
        if (!found) {
            for (size_t i = m_Frames.size(); i > 0; i--) {
                if (m_Frames[i - 1].key()) {
                    keepFrom = i - 1;
                    break;
                }
            }
        }
        while (keepFrom > 0) {
            moveFrontFrame(out);
            keepFrom--;
        }
        if (newest - m_Frames.front().info.timeNs > m_MaxSpanNs + kGroupGraceNs) {
            dropAll(out);
        }
    }

    // The ring never holds more than its byte limit. Whole GOPs go first; a
    // single GOP larger than the limit cannot be cut, so it is dropped too.
    while (totalBytes() > m_MaxBytes && !m_Frames.empty()) {
        // Sound before the first remaining picture cannot be part of the replay.
        while (!m_Audio.empty() && m_Audio.front().endNs <= m_Frames.front().info.timeNs) {
            moveFrontAudio(out);
        }
        if (totalBytes() <= m_MaxBytes) {
            break;
        }
        size_t nextKey = 0;
        bool hasNextGop = false;
        for (size_t i = 1; i < m_Frames.size(); i++) {
            if (m_Frames[i].key()) {
                nextKey = i;
                hasNextGop = true;
                break;
            }
        }
        if (!hasNextGop) {
            while (!m_Frames.empty()) {
                moveFrontFrame(out);
            }
            m_WaitingForKey = true;
            m_HasConfig = false;
            break;
        }
        for (size_t i = 0; i < nextKey; i++) {
            moveFrontFrame(out);
        }
    }

    // Sound follows the oldest video still present, or the duration span when
    // no picture is held yet.
    int64_t keepAudioAfter = 0;
    bool hasAudioFloor = false;
    if (!m_Frames.empty()) {
        keepAudioAfter = m_Frames.front().info.timeNs;
        if (!m_Audio.empty()) {
            // The picture can stand still while the sound goes on.
            keepAudioAfter = std::max(keepAudioAfter, m_Audio.back().endNs - m_MaxSpanNs - kGroupGraceNs);
        }
        hasAudioFloor = true;
    } else if (!m_Audio.empty()) {
        keepAudioAfter = m_Audio.back().endNs - m_MaxSpanNs;
        hasAudioFloor = true;
    }
    if (hasAudioFloor) {
        while (!m_Audio.empty() && m_Audio.front().endNs <= keepAudioAfter) {
            moveFrontAudio(out);
        }
    }
    while (totalBytes() > m_MaxBytes && !m_Audio.empty()) {
        moveFrontAudio(out);
    }
}

ReplayDiscarded ReplayRing::appendVideo(ReplayFrame frame)
{
    ReplayDiscarded out;
    if (!frame.valid()) {
        return out;
    }

    const bool isKey = frame.key();
    if (!isKey && m_WaitingForKey) {
        return out;
    }
    if (!m_Frames.empty() && frame.info.timeNs <= m_Frames.back().info.timeNs) {
        const int64_t last = m_Frames.back().info.timeNs;
        if (last - frame.info.timeNs < kSmallStepBackNs) {
            frame.info.timeNs = last + kNsPerSecond / 1000;
        }
        else {
            dropAll(out);
        }
    }
    else if (!m_Frames.empty() && frame.info.timeNs - m_Frames.back().info.timeNs > kMaxGapNs) {
        dropAll(out);
    }
    if (!isKey && m_WaitingForKey) {
        return out;
    }
    if (isKey) {
        const uint64_t hash = configHash(frame);
        const bool formatChanged = m_HasConfig && hash != m_ConfigHash;
        if (formatChanged) {
            // A new format cannot be decoded with the old format description.
            dropAll(out);
        }
        m_HasConfig = true;
        m_ConfigHash = hash;
        m_WaitingForKey = false;
    }

    m_VideoBytes += frame.bytes();
    m_Frames.push_back(std::move(frame));
    trimLocked(out);
    return out;
}

ReplayDiscarded ReplayRing::appendAudio(ReplayAudioChunk chunk)
{
    ReplayDiscarded out;
    if (!chunk.samples || chunk.samples->size() < 2) {
        return out;
    }
    m_AudioBytes += chunk.bytes();
    m_Audio.push_back(std::move(chunk));
    trimLocked(out);
    return out;
}

ReplaySnapshot ReplayRing::select(int64_t chosenNs, int64_t fallbackFrameDurationNs) const
{
    ReplaySnapshot snapshot;
    if (m_Frames.empty()) {
        return snapshot;
    }

    const ReplayFrame& newest = m_Frames.back();
    int64_t lastDuration = fallbackFrameDurationNs > 0 ? fallbackFrameDurationNs : 16666667LL;
    if (m_Frames.size() >= 2) {
        const int64_t delta = newest.info.timeNs - m_Frames[m_Frames.size() - 2].info.timeNs;
        if (delta > 0 && delta <= kNsPerSecond) {
            lastDuration = delta;
        }
    }

    const int64_t endNs = newest.info.timeNs + lastDuration;
    const int64_t target = endNs - chosenNs;
    size_t startIndex = m_Frames.size();
    for (size_t i = 0; i < m_Frames.size(); i++) {
        if (m_Frames[i].key() && m_Frames[i].info.timeNs <= target) {
            startIndex = i;
        }
    }
    if (startIndex == m_Frames.size()) {
        for (size_t i = 0; i < m_Frames.size(); i++) {
            if (m_Frames[i].key()) {
                startIndex = i;
                break;
            }
        }
    }
    if (startIndex == m_Frames.size()) {
        return snapshot;
    }

    snapshot.startNs = m_Frames[startIndex].info.timeNs;
    snapshot.endNs = endNs;
    snapshot.frames.reserve(m_Frames.size() - startIndex);
    for (size_t i = startIndex; i < m_Frames.size(); i++) {
        snapshot.frames.push_back(m_Frames[i]);
    }
    for (const ReplayAudioChunk& chunk : m_Audio) {
        if (chunk.endNs > snapshot.startNs && chunk.startNs < snapshot.endNs) {
            snapshot.audio.push_back(chunk);
        }
    }
    return snapshot;
}

std::unique_ptr<ReplayDiscarded> ReplayRing::takeAll()
{
    std::unique_ptr<ReplayDiscarded> out(new ReplayDiscarded());
    out->frames.swap(m_Frames);
    out->audio.swap(m_Audio);
    m_VideoBytes = 0;
    m_AudioBytes = 0;
    m_WaitingForKey = true;
    m_HasConfig = false;
    m_ConfigHash = 0;
    return out;
}

constexpr int64_t KeyframeSchedule::IntervalMs;

void KeyframeSchedule::start(int64_t nowMs)
{
    m_Active = true;
    m_NextMs = nowMs;
}

void KeyframeSchedule::stop()
{
    m_Active = false;
    m_NextMs = 0;
}

void KeyframeSchedule::markNeeded(int64_t nowMs)
{
    if (m_Active) {
        m_NextMs = nowMs;
    }
}

bool KeyframeSchedule::poll(int64_t nowMs)
{
    if (!m_Active || nowMs < m_NextMs) {
        return false;
    }
    m_NextMs = nowMs + IntervalMs;
    return true;
}

} // namespace antcloud
