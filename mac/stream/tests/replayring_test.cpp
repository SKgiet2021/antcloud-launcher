#include "streaming/replayring.h"

#include <cstdint>
#include <cstring>
#include <iostream>
#include <memory>
#include <vector>

using namespace antcloud;

namespace {

int failures = 0;

#define CHECK(condition) do { \
    if (!(condition)) { \
        std::cerr << "FAIL line " << __LINE__ << ": " #condition "\n"; \
        failures++; \
    } \
} while (0)

constexpr int64_t kSec = 1000000000LL;

struct FrameSource
{
    const std::vector<uint8_t>* sps = nullptr;
    const std::vector<uint8_t>* pps = nullptr;
    const std::vector<uint8_t>* picture = nullptr;
    bool key = false;
};

void emitFrameNals(void* context, void* sinkContext, ReplayNalSink sink)
{
    const FrameSource& source = *static_cast<FrameSource*>(context);
    if (source.key) {
        sink(sinkContext, source.sps->data(), source.sps->size(), 1);
        sink(sinkContext, source.pps->data(), source.pps->size(), 2);
    }
    sink(sinkContext, source.picture->data(), source.picture->size(), 0);
}

ReplayFrame makeFrame(int64_t timeNs, bool key, uint8_t version = 0, size_t pictureBytes = 16)
{
    ReplayFrameInfo info;
    info.timeNs = timeNs;
    info.frameNumber = static_cast<uint32_t>(timeNs / kSec);
    info.key = key ? 1 : 0;
    info.codec = 1;
    info.hdr = 0;
    info.colorspace = 1;

    std::vector<uint8_t> sps = {0, 0, 0, 1, 0x67, version, 0x10};
    std::vector<uint8_t> pps = {0, 0, 0, 1, 0x68, 0x20};
    std::vector<uint8_t> picture(4 + pictureBytes, 0x41);
    picture[0] = 0; picture[1] = 0; picture[2] = 0; picture[3] = 1;
    if (key) {
        picture[4] = 0x65;
    }

    FrameSource source;
    source.sps = &sps;
    source.pps = &pps;
    source.picture = &picture;
    source.key = key;
    size_t total = picture.size() + (key ? sps.size() + pps.size() : 0);
    const uint32_t count = key ? 3 : 1;
    return ReplayFrame::copy(info, count, total, &source, &emitFrameNals);
}

ReplayAudioChunk audioChunk(int64_t startNs, size_t frames, int16_t value)
{
    auto samples = std::make_shared<std::vector<int16_t>>(frames * 2, value);
    return makeReplayAudioChunk(startNs, samples);
}

void addFrame(ReplayRing& ring, ReplayFrame frame)
{
    ReplayDiscarded dropped = ring.appendVideo(std::move(frame));
    (void)dropped;
}

void testSchedule()
{
    KeyframeSchedule schedule;
    CHECK(!schedule.active());
    CHECK(!schedule.poll(1000));
    schedule.start(1000);
    CHECK(schedule.active());
    CHECK(schedule.poll(1000)); // immediately on arming
    CHECK(!schedule.poll(1000));
    CHECK(!schedule.poll(5999));
    CHECK(schedule.poll(6000)); // then every 5 seconds
    CHECK(!schedule.poll(10999));
    CHECK(schedule.poll(11000));
    schedule.markNeeded(11001);
    CHECK(schedule.poll(11001));
    schedule.stop();
    CHECK(!schedule.active());
    CHECK(!schedule.poll(100000));
}

void testStartsAtKeyframe()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(0, false));
    CHECK(ring.frameCount() == 0);
    CHECK(ring.waitingForKey());
    addFrame(ring, makeFrame(0, true));
    addFrame(ring, makeFrame(kSec, false));
    CHECK(ring.frameCount() == 2);
    CHECK(!ring.waitingForKey());

    ReplaySnapshot snapshot = ring.select(30 * kSec, kSec);
    CHECK(!snapshot.empty());
    CHECK(snapshot.startNs == 0);
    CHECK(snapshot.frames.front().key());
    CHECK(snapshot.seconds() == 2.0); // shorter than chosen while little has arrived
}

void testUpToFiveSecondsLonger()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    for (int i = 0; i <= 20; i++) {
        addFrame(ring, makeFrame(i * kSec, i % 5 == 0));
    }
    for (int chosen = 5; chosen <= 20; chosen++) {
        ReplaySnapshot snapshot = ring.select(chosen * kSec, kSec);
        CHECK(!snapshot.empty());
        CHECK(snapshot.frames.front().key());
        CHECK(snapshot.seconds() + 1e-9 >= chosen);
        CHECK(snapshot.seconds() <= chosen + 5.0 + 1e-9);
    }
}

void testRetainsChosenPlusSixSeconds()
{
    ReplayRing ring;
    ring.setLimits(16 * kSec, 1000000000ULL); // chosen 10 + 6
    for (int i = 0; i <= 25; i++) {
        addFrame(ring, makeFrame(i * kSec, i % 5 == 0));
    }
    CHECK(ring.frameCount() == 16); // frames 10..25; the 0..9 GOPs (0 and 5) were dropped
    ReplaySnapshot snapshot = ring.select(10 * kSec, kSec);
    CHECK(!snapshot.empty());
    CHECK(snapshot.startNs == 15 * kSec);
    CHECK(snapshot.seconds() == 11.0);
}

void testCapDropsWholeGops()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 4500);
    // Two 2-frame GOPs fit; the third keyframe pushes the oldest GOP out intact.
    addFrame(ring, makeFrame(0, true, 0, 1000));
    addFrame(ring, makeFrame(kSec, false, 0, 1000));
    addFrame(ring, makeFrame(2 * kSec, true, 0, 1000));
    addFrame(ring, makeFrame(3 * kSec, false, 0, 1000));
    CHECK(ring.frameCount() == 4);
    CHECK(ring.totalBytes() <= 4500);
    addFrame(ring, makeFrame(4 * kSec, true, 0, 1000));
    CHECK(ring.frameCount() == 3);
    CHECK(ring.totalBytes() <= 4500);
    CHECK(!ring.empty() && ring.waitingForKey() == false);
    ReplaySnapshot snapshot = ring.select(36 * kSec, kSec);
    CHECK(snapshot.frames.front().key());
    CHECK(snapshot.frames.front().info.timeNs == 2 * kSec);

    // A single GOP larger than the cap is refused whole, and the next keyframe starts again.
    ReplayRing small;
    small.setLimits(36 * kSec, 1500);
    addFrame(small, makeFrame(0, true, 0, 1000));
    addFrame(small, makeFrame(kSec, false, 0, 1000));
    CHECK(small.frameCount() == 0);
    CHECK(small.waitingForKey());
    addFrame(small, makeFrame(2 * kSec, false, 0, 100));
    CHECK(small.frameCount() == 0);
    addFrame(small, makeFrame(3 * kSec, true, 0, 100));
    CHECK(small.frameCount() == 1);
}

void testOldSoundDoesNotEvictTheNewPicture()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1250);
    addFrame(ring, makeFrame(0, true, 0, 100));
    ring.appendAudio(audioChunk(0, 100, 1));
    addFrame(ring, makeFrame(kSec, true, 0, 1000));
    CHECK(ring.totalBytes() <= 1250);
    CHECK(ring.audioCount() == 0);
    CHECK(ring.frameCount() == 1);
    CHECK(!ring.waitingForKey());
}

void testAudioAlignmentAndSilence()
{
    ReplaySnapshot snapshot;
    snapshot.startNs = 2 * kSec;
    snapshot.endNs = 6 * kSec;
    snapshot.audio.push_back(audioChunk(2 * kSec, 48000, 1000));
    snapshot.audio.push_back(audioChunk(5 * kSec, 48000, 2000));

    const std::vector<int16_t> pcm = buildReplayAudioPcm(snapshot);
    CHECK(pcm.size() == 4ULL * 48000 * 2);
    CHECK(pcm[0] == 1000);
    CHECK(pcm[47999 * 2] == 1000);
    CHECK(pcm[48000 * 2] == 0); // silence after the first second
    CHECK(pcm[(3 * 48000 - 1) * 2] == 0); // up to the last second
    CHECK(pcm[3 * 48000 * 2] == 2000); // last second
    CHECK(pcm[(4 * 48000 - 1) * 2 + 1] == 2000);

    // A chunk starting before the clip is cut to the clip's first sample.
    ReplaySnapshot shifted;
    shifted.startNs = 1 * kSec;
    shifted.endNs = 2 * kSec;
    shifted.audio.push_back(audioChunk(0, 96000, 500)); // two seconds, 0..2
    const std::vector<int16_t> half = buildReplayAudioPcm(shifted);
    CHECK(half.size() == 48000 * 2);
    CHECK(half[0] == 500);
    CHECK(half[47999 * 2] == 500);
}

// Five-millisecond pieces of a rising ramp, so that any hole or overlap shows.
ReplaySnapshot unevenSound(int pieces, int64_t (*lateNs)(int))
{
    constexpr int kPiece = 240;
    ReplaySnapshot snapshot;
    snapshot.startNs = 0;
    snapshot.endNs = pieces * 5000000LL;
    for (int i = 0; i < pieces; i++) {
        auto samples = std::make_shared<std::vector<int16_t>>();
        for (int s = 0; s < kPiece; s++) {
            const int16_t value = static_cast<int16_t>((i * kPiece + s) % 30000 + 1);
            samples->push_back(value);
            samples->push_back(value);
        }
        snapshot.audio.push_back(makeReplayAudioChunk(i * 5000000LL + lateNs(i), samples));
    }
    return snapshot;
}

// Samples that do not follow the one before them.
int breaksIn(const std::vector<int16_t>& pcm)
{
    int breaks = 0;
    for (size_t i = 1; i < pcm.size() / 2; i++) {
        const int before = pcm[(i - 1) * 2];
        breaks += pcm[i * 2] != before % 30000 + 1;
    }
    return breaks;
}

void testUnevenArrivalMakesNoCracks()
{
    // Up to 8 ms late, all the time.
    std::vector<int16_t> pcm = buildReplayAudioPcm(unevenSound(2000, [](int i) -> int64_t {
        return (i * 7919 % 9) * 1000000LL;
    }));
    CHECK(pcm[0] == 1);
    CHECK(breaksIn(pcm) == 0);

    // Held up for 200 ms, then all of it at once.
    pcm = buildReplayAudioPcm(unevenSound(2000, [](int i) -> int64_t {
        return i >= 1000 && i < 1040 ? (1040 - i) * 5000000LL : 0;
    }));
    CHECK(breaksIn(pcm) == 0);
    CHECK(pcm[1040 * 240 * 2] == 1040 * 240 % 30000 + 1);

    // The first pieces are the late ones.
    pcm = buildReplayAudioPcm(unevenSound(2000, [](int i) -> int64_t {
        return i < 10 ? (10 - i) * 5000000LL : 0;
    }));
    CHECK(pcm[0] == 1);
    CHECK(breaksIn(pcm) == 0);

    // From the middle on, 300 ms are really missing: one hole, and then in step again.
    pcm = buildReplayAudioPcm(unevenSound(2000, [](int i) -> int64_t {
        return i >= 1000 ? 300000000LL : 0;
    }));
    CHECK(pcm[(1000 * 240 + 100) * 2] == 0);
    CHECK(pcm[(1060 * 240) * 2] == 1000 * 240 % 30000 + 1);
}

void testSmallStepBackKeepsTheRing()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(kSec, true));
    addFrame(ring, makeFrame(2 * kSec, false));
    addFrame(ring, makeFrame(2 * kSec - 3000000, false));
    CHECK(ring.frameCount() == 3);
    ReplaySnapshot snapshot = ring.select(30 * kSec, kSec);
    CHECK(snapshot.frames[2].info.timeNs > snapshot.frames[1].info.timeNs);

    // Far back is another clock: start again with the next full picture.
    addFrame(ring, makeFrame(kSec, false));
    CHECK(ring.frameCount() == 0);
    CHECK(ring.waitingForKey());
    addFrame(ring, makeFrame(5 * kSec, true));
    addFrame(ring, makeFrame(6 * kSec, false));
    addFrame(ring, makeFrame(2 * kSec, true));
    CHECK(ring.frameCount() == 1);
    CHECK(!ring.waitingForKey());
}

void testTakeAllAndFormatChange()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(0, true));
    addFrame(ring, makeFrame(kSec, false));
    (void)ring.appendAudio(audioChunk(0, 48000, 10));
    CHECK(ring.frameCount() == 2);
    CHECK(ring.audioCount() == 1);

    std::unique_ptr<ReplayDiscarded> all = ring.takeAll();
    CHECK(all->frames.size() == 2);
    CHECK(all->audio.size() == 1);
    CHECK(ring.frameCount() == 0);
    CHECK(ring.audioCount() == 0);
    CHECK(ring.waitingForKey());
    addFrame(ring, makeFrame(2 * kSec, false));
    CHECK(ring.frameCount() == 0);

    addFrame(ring, makeFrame(3 * kSec, true, 0));
    addFrame(ring, makeFrame(4 * kSec, false, 0));
    (void)ring.appendAudio(audioChunk(3 * kSec, 48000, 10));
    // New parameter sets at the next keyframe cannot reuse the old format description.
    ReplayDiscarded removed = ring.appendVideo(makeFrame(5 * kSec, true, 1));
    CHECK(removed.frames.size() == 2);
    CHECK(removed.audio.size() == 1);
    CHECK(ring.frameCount() == 1);
    CHECK(ring.audioCount() == 0);
    ReplaySnapshot snapshot = ring.select(kSec, kSec);
    CHECK(snapshot.frames.front().info.timeNs == 5 * kSec);
}

struct SampleSource
{
    const std::vector<uint8_t>* entries[3];
    uint8_t types[3];
    int count;
};

void emitSampleNals(void* context, void* sinkContext, ReplayNalSink sink)
{
    const SampleSource& source = *static_cast<SampleSource*>(context);
    for (int i = 0; i < source.count; i++) {
        sink(sinkContext, source.entries[i]->data(), source.entries[i]->size(), source.types[i]);
    }
}

void testAnnexBToLengthPrefixes()
{
    const std::vector<uint8_t> sps = {0, 0, 0, 1, 0x67, 1, 2};
    const std::vector<uint8_t> pps = {0, 0, 1, 0x68, 3};
    const std::vector<uint8_t> picture = {
        0, 0, 0, 1, 0x65, 9, 9,
        0, 0, 1, 0x41, 7
    };
    ReplayFrameInfo info;
    info.timeNs = 0;
    info.key = 1;
    info.codec = 1;
    SampleSource source = {{&sps, &pps, &picture}, {1, 0, 0}, 3};
    // One entry may hold more than one NAL; all of them become length-prefixed.
    ReplayFrame frame = ReplayFrame::copy(info, 3, sps.size() + pps.size() + picture.size(),
                                          &source, &emitSampleNals);

    const ReplaySampleParts parts = buildReplaySample(frame);
    CHECK(parts.config.size() == 1);
    CHECK(parts.config[0].length == 3);
    CHECK(parts.config[0].data[0] == 0x67);
    const std::vector<uint8_t> expected = {
        0, 0, 0, 2, 0x68, 3,
        0, 0, 0, 3, 0x65, 9, 9,
        0, 0, 0, 2, 0x41, 7
    };
    CHECK(parts.sample == expected);

    const auto none = splitAnnexBNals(nullptr, 0);
    CHECK(none.empty());
    const uint8_t raw[] = {1, 2, 3};
    const auto plain = splitAnnexBNals(raw, sizeof(raw));
    CHECK(plain.size() == 1 && plain[0].length == 3);
}

} // namespace

struct Pieces
{
    std::vector<std::vector<uint8_t>> data;
};

void emitPieces(void* context, void* sinkContext, ReplayNalSink sink)
{
    for (const auto& piece : static_cast<Pieces*>(context)->data) {
        sink(sinkContext, piece.data(), piece.size(), 0);
    }
}

// The network cuts a frame into packets anywhere: inside a picture part and inside a start code.
void testPacketsAreJoined()
{
    Pieces pieces;
    pieces.data = {{0, 0, 0, 1, 0x41, 1, 2}, {3, 4, 5}, {6, 0, 0}, {1, 0x42, 7}, {8, 9}};
    size_t total = 0;
    for (const auto& piece : pieces.data) {
        total += piece.size();
    }

    ReplayFrameInfo info;
    info.codec = 1;
    const ReplayFrame frame = ReplayFrame::copy(info, static_cast<uint32_t>(pieces.data.size()), total,
                                                &pieces, &emitPieces);
    const std::vector<uint8_t> expected = {0, 0, 0, 7, 0x41, 1, 2, 3, 4, 5, 6, 0, 0, 0, 4, 0x42, 7, 8, 9};
    CHECK(buildReplaySample(frame).sample == expected);
}

void testLongInterruptionStartsOver()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(0, true));
    addFrame(ring, makeFrame(14 * kSec, false));
    CHECK(ring.frameCount() == 2);

    // Two hours later nothing old may be left, or the file would be two hours of silence.
    addFrame(ring, makeFrame(7200 * kSec, false));
    CHECK(ring.empty());
    CHECK(ring.waitingForKey());
    addFrame(ring, makeFrame(7201 * kSec, true));
    addFrame(ring, makeFrame(7202 * kSec, false));
    CHECK(ring.select(30 * kSec, 0).seconds() < 3.0);
}

void testNoNewKeyframeEndsTheGroup()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(0, true));
    for (int at = 1; at <= 96; at++) {
        addFrame(ring, makeFrame(at * kSec, false));
    }
    CHECK(ring.frameCount() == 97);
    addFrame(ring, makeFrame(97 * kSec, false));
    CHECK(ring.empty());
}

void testSoundOverAFrozenPictureIsLimited()
{
    ReplayRing ring;
    ring.setLimits(36 * kSec, 1000000000ULL);
    addFrame(ring, makeFrame(0, true));
    for (int at = 0; at < 600; at++) {
        ring.appendAudio(makeReplayAudioChunk(at * kSec, std::make_shared<std::vector<int16_t>>(96000)));
    }
    CHECK(ring.frameCount() == 1);
    CHECK(ring.audioCount() == 96);
}

int main()
{
    testSchedule();
    testStartsAtKeyframe();
    testUpToFiveSecondsLonger();
    testRetainsChosenPlusSixSeconds();
    testCapDropsWholeGops();
    testOldSoundDoesNotEvictTheNewPicture();
    testAudioAlignmentAndSilence();
    testUnevenArrivalMakesNoCracks();
    testSmallStepBackKeepsTheRing();
    testTakeAllAndFormatChange();
    testAnnexBToLengthPrefixes();
    testLongInterruptionStartsOver();
    testNoNewKeyframeEndsTheGroup();
    testSoundOverAFrozenPictureIsLimited();
    testPacketsAreJoined();

    if (failures != 0) {
        std::cerr << failures << " check(s) failed\n";
        return 1;
    }
    std::cout << "replayring tests passed\n";
    return 0;
}
