#include "macreplay.h"

#include "macrecorder.h"
#include "macwriteerror.h"
#include "replayring.h"
#include "session.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <exception>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <cerrno>
#include <fcntl.h>
#include <stdio.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

using namespace antcloud;

namespace {

constexpr int64_t kNsPerMs = 1000000LL;
constexpr int64_t kNsPerSecond = 1000000000LL;
constexpr int64_t kMaxReplaySeconds = 120;
constexpr int64_t kReplayMarginSeconds = 6;
constexpr uint64_t kHardCapBytes = 1000000000ULL;
constexpr uint64_t kMinFreeHeadroom = 100ULL * 1024 * 1024;
constexpr int kAudioSampleRate = 48000;
constexpr int kAudioChunkFrames = 4800;
constexpr int kCodecUnknown = 0;
constexpr int kCodecH264 = 1;
constexpr int kCodecHevc = 2;
constexpr int kCodecUnsupported = 3;

int64_t nowNs()
{
    const double seconds = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
    return static_cast<int64_t>(std::llround(seconds * 1e9));
}

int codecFromVideoFormat(int videoFormat)
{
    if (videoFormat & VIDEO_FORMAT_MASK_H264) {
        return kCodecH264;
    }
    if (videoFormat & VIDEO_FORMAT_MASK_H265) {
        return kCodecHevc;
    }
    if (videoFormat & VIDEO_FORMAT_MASK_AV1) {
        return kCodecUnsupported;
    }
    return kCodecUnknown;
}

struct DecodeUnitSource
{
    PDECODE_UNIT du = nullptr;
};

void emitDecodeUnitNals(void* sourceContext, void* sinkContext, ReplayNalSink sink)
{
    PDECODE_UNIT du = static_cast<DecodeUnitSource*>(sourceContext)->du;
    for (PLENTRY entry = du->bufferList; entry != nullptr; entry = entry->next) {
        if (entry->length > 0 && entry->data != nullptr) {
            sink(sinkContext, reinterpret_cast<const uint8_t*>(entry->data),
                 static_cast<size_t>(entry->length), static_cast<uint8_t>(entry->bufferType));
        }
    }
}

void showNote(NSString* text)
{
    if (text == nil || text.length == 0) {
        return;
    }
    Session::postNote(QString::fromNSString(text));
}

uint64_t physicalCapBytes()
{
    const unsigned long long memory = [[NSProcessInfo processInfo] physicalMemory];
    if (memory == 0) {
        return kHardCapBytes;
    }
    return std::min<uint64_t>(kHardCapBytes, memory / 8);
}

uint64_t freeBytesAtPath(NSString* path)
{
    struct statfs info;
    if (statfs(path.fileSystemRepresentation, &info) != 0) {
        return UINT64_MAX;
    }
    return static_cast<uint64_t>(info.f_bavail) * static_cast<uint64_t>(info.f_bsize);
}

enum ReplayWriteResult
{
    WriteOk,
    WriteDiskFull,
    WriteFailed,
};

ReplayWriteResult writeKindForError(NSError* error)
{
    return isDiskFull(error) ? WriteDiskFull : WriteFailed;
}

struct CFReleaser
{
    CFTypeRef ref = nullptr;

    explicit CFReleaser(CFTypeRef value = nullptr) : ref(value) {}
    ~CFReleaser()
    {
        if (ref != nullptr) {
            CFRelease(ref);
        }
    }
    CFReleaser(const CFReleaser&) = delete;
    CFReleaser& operator=(const CFReleaser&) = delete;

    template <typename T>
    T get() const { return reinterpret_cast<T>(ref); }
    explicit operator bool() const { return ref != nullptr; }
};

CMFormatDescriptionRef makeVideoFormat(const ReplayFrame& frame, const ReplaySampleParts& parts)
{
    if (parts.config.empty()) {
        return nullptr;
    }

    std::vector<const uint8_t*> pointers;
    std::vector<size_t> sizes;
    pointers.reserve(parts.config.size());
    sizes.reserve(parts.config.size());
    for (const ReplayNal& nal : parts.config) {
        pointers.push_back(nal.data);
        sizes.push_back(nal.length);
    }

    CMFormatDescriptionRef description = nullptr;
    OSStatus status = noErr;
    if (frame.info.codec == kCodecH264) {
        status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            kCFAllocatorDefault, pointers.size(), pointers.data(), sizes.data(), 4, &description);
    }
    else if (frame.info.codec == kCodecHevc) {
        NSMutableDictionary* extensions = [NSMutableDictionary dictionary];
        if (frame.info.hdr) {
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_ColorPrimaries] =
                (__bridge NSString*)kCMFormatDescriptionColorPrimaries_ITU_R_2020;
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_TransferFunction] =
                (__bridge NSString*)kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ;
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_YCbCrMatrix] =
                (__bridge NSString*)kCMFormatDescriptionYCbCrMatrix_ITU_R_2020;
        }
        else {
            const bool rec2020 = frame.info.colorspace == COLORSPACE_REC_2020;
            const bool rec601 = frame.info.colorspace == COLORSPACE_REC_601;
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_ColorPrimaries] =
                (__bridge NSString*)(rec2020 ? kCMFormatDescriptionColorPrimaries_ITU_R_2020 :
                                     rec601 ? kCMFormatDescriptionColorPrimaries_SMPTE_C :
                                              kCMFormatDescriptionColorPrimaries_ITU_R_709_2);
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_TransferFunction] =
                (__bridge NSString*)kCMFormatDescriptionTransferFunction_ITU_R_709_2;
            extensions[(__bridge NSString*)kCMFormatDescriptionExtension_YCbCrMatrix] =
                (__bridge NSString*)(rec2020 ? kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 :
                                     rec601 ? kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 :
                                              kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2);
        }
        status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            kCFAllocatorDefault, pointers.size(), pointers.data(), sizes.data(), 4,
            (__bridge CFDictionaryRef)extensions, &description);
    }
    else {
        return nullptr;
    }

    if (status != noErr) {
        if (description != nullptr) {
            CFRelease(description);
        }
        return nullptr;
    }
    return description;
}

constexpr int64_t kWriteStallNs = 20 * kNsPerSecond;

/// Shared by the two threads that feed one video. Either can end the other,
/// and a writer that takes nothing for a while ends both.
struct WriteFeed {
    std::atomic<bool> stopped { false };
    std::atomic<int64_t> lastProgressNs { nowNs() };

    void progressed() { lastProgressNs.store(nowNs()); }
};

bool waitForInput(AVAssetWriterInput* input, AVAssetWriter* writer, WriteFeed& feed)
{
    while (!input.readyForMoreMediaData) {
        if (feed.stopped.load() || writer.status != AVAssetWriterStatusWriting) {
            return false;
        }
        if (nowNs() - feed.lastProgressNs.load() > kWriteStallNs) {
            NSLog(@"Replay: the writer stopped taking data");
            return false;
        }
        [NSThread sleepForTimeInterval:0.002];
    }
    return !feed.stopped.load();
}

bool appendVideoFrame(AVAssetWriterInput* input, AVAssetWriter* writer, WriteFeed& feed,
                      CMFormatDescriptionRef format, const std::vector<uint8_t>& bytes,
                      int64_t ptsNs, int64_t durationNs, bool key)
{
    if (bytes.empty() || !waitForInput(input, writer, feed)) {
        return false;
    }

    const size_t size = bytes.size();
    CMBlockBufferRef block = nullptr;
    if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, size, kCFAllocatorDefault,
                                           nullptr, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr ||
            block == nullptr) {
        return false;
    }

    char* destination = nullptr;
    if (CMBlockBufferGetDataPointer(block, 0, nullptr, nullptr, &destination) != noErr ||
            destination == nullptr) {
        CFRelease(block);
        return false;
    }
    std::memcpy(destination, bytes.data(), size);

    CMSampleTimingInfo timing = {};
    timing.duration = CMTimeMake(durationNs > 0 ? durationNs : 1, 1000000000);
    timing.presentationTimeStamp = CMTimeMake(ptsNs < 0 ? 0 : ptsNs, 1000000000);
    timing.decodeTimeStamp = kCMTimeInvalid;

    CMSampleBufferRef sample = nullptr;
    const size_t sampleSize = size;
    const OSStatus made = CMSampleBufferCreateReady(kCFAllocatorDefault, block, format, 1, 1, &timing, 1,
                                                    &sampleSize, &sample);
    CFRelease(block);
    if (made != noErr || sample == nullptr) {
        return false;
    }

    if (!key) {
        // Players jump to full pictures only; without this every frame counts as one.
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
        if (attachments != nullptr && CFArrayGetCount(attachments) > 0) {
            CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                                 kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
        }
    }

    const BOOL appended = [input appendSampleBuffer:sample];
    CFRelease(sample);
    feed.progressed();
    return appended == YES;
}

bool appendAudioFrames(AVAssetWriterInput* input, AVAssetWriter* writer, WriteFeed& feed,
                       CMAudioFormatDescriptionRef format, const std::vector<int16_t>& pcm,
                       size_t startFrame, size_t frames)
{
    if (frames == 0) {
        return true;
    }
    if (!waitForInput(input, writer, feed)) {
        return false;
    }

    const size_t bytes = frames * 2 * sizeof(float);
    CMBlockBufferRef block = nullptr;
    if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, bytes, kCFAllocatorDefault,
                                           nullptr, 0, bytes, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr ||
            block == nullptr) {
        return false;
    }

    char* destination = nullptr;
    if (CMBlockBufferGetDataPointer(block, 0, nullptr, nullptr, &destination) != noErr ||
            destination == nullptr) {
        CFRelease(block);
        return false;
    }
    float* out = reinterpret_cast<float*>(destination);
    for (size_t i = 0; i < frames; i++) {
        out[i * 2] = static_cast<float>(pcm[(startFrame + i) * 2]) / 32768.0f;
        out[i * 2 + 1] = static_cast<float>(pcm[(startFrame + i) * 2 + 1]) / 32768.0f;
    }

    CMSampleBufferRef sample = nullptr;
    const OSStatus made = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        kCFAllocatorDefault, block, format, static_cast<CMItemCount>(frames),
        CMTimeMake(static_cast<int64_t>(startFrame), kAudioSampleRate), nullptr, &sample);
    CFRelease(block);
    if (made != noErr || sample == nullptr) {
        return false;
    }

    const BOOL appended = [input appendSampleBuffer:sample];
    CFRelease(sample);
    feed.progressed();
    return appended == YES;
}

/// Ends and joins the sound's thread, whichever way its scope is left.
struct FeedThread {
    WriteFeed& feed;
    std::thread thread;

    ~FeedThread()
    {
        if (thread.joinable()) {
            feed.stopped.store(true);
            thread.join();
        }
    }
};

NSString* freeReplayPath(NSString* folder, NSString* stem)
{
    NSFileManager* files = [NSFileManager defaultManager];
    NSString* path = [folder stringByAppendingPathComponent:[stem stringByAppendingString:@".mp4"]];
    for (int suffix = 2; [files fileExistsAtPath:path]; suffix++) {
        path = [folder stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-%d.mp4", stem, suffix]];
    }
    return path;
}

/// Gives the finished file its name and never takes the place of another file.
bool publishReplay(NSString* partPath, NSString* folder, NSString* stem)
{
    for (int attempt = 0; attempt < 20; attempt++) {
        NSString* finalPath = freeReplayPath(folder, stem);
        const char* from = partPath.fileSystemRepresentation;
        const char* to = finalPath.fileSystemRepresentation;
        if (renamex_np(from, to, RENAME_EXCL) == 0) {
            return true;
        }
        if (errno == EEXIST) {
            continue;
        }
        // Some disks from other systems cannot promise it; the name was free a moment ago.
        return (errno == ENOTSUP || errno == EINVAL) && rename(from, to) == 0;
    }
    return false;
}

/// True when everything written has reached the disk.
bool syncFile(NSString* path)
{
    const int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        return false;
    }
    const bool ok = fsync(fd) == 0 || errno == ENOTSUP || errno == EINVAL;
    close(fd);
    return ok;
}

ReplayWriteResult writeReplayFile(const ReplaySnapshot& snapshot, NSString* partPath, NSString* folder, NSString* stem)
{
    if (snapshot.empty()) {
        return WriteFailed;
    }

    @autoreleasepool {
        const std::vector<int16_t> pcm = buildReplayAudioPcm(snapshot);
        const size_t audioFrames = pcm.size() / 2;

        ReplaySampleParts firstParts = buildReplaySample(snapshot.frames.front());
        CFReleaser videoFormat(makeVideoFormat(snapshot.frames.front(), firstParts));
        if (!videoFormat) {
            NSLog(@"Replay: the first keyframe has no usable video format");
            return WriteFailed;
        }

        AudioStreamBasicDescription pcmDescription = {};
        pcmDescription.mSampleRate = kAudioSampleRate;
        pcmDescription.mFormatID = kAudioFormatLinearPCM;
        pcmDescription.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
        pcmDescription.mChannelsPerFrame = 2;
        pcmDescription.mBitsPerChannel = 32;
        pcmDescription.mBytesPerFrame = 8;
        pcmDescription.mFramesPerPacket = 1;
        pcmDescription.mBytesPerPacket = 8;

        CMFormatDescriptionRef audioFormatRaw = nullptr;
        if (CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &pcmDescription, 0, nullptr, 0, nullptr,
                                           nullptr, &audioFormatRaw) != noErr ||
                audioFormatRaw == nullptr) {
            return WriteFailed;
        }
        CFReleaser audioFormat(audioFormatRaw);
        CMAudioFormatDescriptionRef audioFmt = audioFormat.get<CMAudioFormatDescriptionRef>();

        NSError* error = nil;
        AVAssetWriter* writer = [[AVAssetWriter alloc] initWithURL:[NSURL fileURLWithPath:partPath]
                                                           fileType:AVFileTypeMPEG4
                                                              error:&error];
        if (writer == nil) {
            return writeKindForError(error);
        }

        writer.initialMovieFragmentInterval = CMTimeMake(1, 1);
        writer.movieFragmentInterval = CMTimeMake(5, 1);

        AVAssetWriterInput* videoInput = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                                                           outputSettings:nil
                                                                        sourceFormatHint:videoFormat.get<CMFormatDescriptionRef>()];
        videoInput.expectsMediaDataInRealTime = NO;
        if (![writer canAddInput:videoInput]) {
            return WriteFailed;
        }
        [writer addInput:videoInput];

        AVAssetWriterInput* audioInput = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
                                                                           outputSettings:@{
                                                                               AVFormatIDKey: @(kAudioFormatMPEG4AAC),
                                                                               AVNumberOfChannelsKey: @2,
                                                                               AVSampleRateKey: @(kAudioSampleRate),
                                                                               AVEncoderBitRateKey: @192000,
                                                                           }
                                                                        sourceFormatHint:audioFmt];
        audioInput.expectsMediaDataInRealTime = NO;
        if (![writer canAddInput:audioInput]) {
            return WriteFailed;
        }
        [writer addInput:audioInput];

        if (![writer startWriting]) {
            return writeKindForError(writer.error);
        }
        [writer startSessionAtSourceTime:kCMTimeZero];

        // The writer keeps the two tracks level by refusing one until it has enough of
        // the other. Each needs its own thread: a single one could wait for the track
        // that is full while the writer waits for the other, forever.
        WriteFeed feed;
        std::atomic<bool> audioOk { true };
        FeedThread audio { feed, std::thread([&] {
            @autoreleasepool {
                for (size_t written = 0; written < audioFrames && audioOk.load();) {
                    const size_t chunk = std::min<size_t>(kAudioChunkFrames, audioFrames - written);
                    audioOk.store(appendAudioFrames(audioInput, writer, feed, audioFmt, pcm, written, chunk));
                    written += chunk;
                }
                if (audioOk.load() && writer.status == AVAssetWriterStatusWriting) {
                    [audioInput markAsFinished];
                    feed.progressed();
                }
                else {
                    feed.stopped.store(true);
                }
            }
        }) };

        bool videoOk = true;
        for (size_t i = 0; i < snapshot.frames.size() && videoOk; i++) {
            @autoreleasepool {
                const ReplayFrame& frame = snapshot.frames[i];
                const ReplaySampleParts parts = (i == 0) ? firstParts : buildReplaySample(frame);
                if (parts.sample.empty()) {
                    continue; // nothing to show in it
                }
                const int64_t pts = std::max<int64_t>(0, frame.info.timeNs - snapshot.startNs);
                int64_t end = snapshot.endNs - snapshot.startNs;
                if (i + 1 < snapshot.frames.size()) {
                    end = snapshot.frames[i + 1].info.timeNs - snapshot.startNs;
                }
                const int64_t duration = std::max<int64_t>(1, end - pts);
                videoOk = appendVideoFrame(videoInput, writer, feed, videoFormat.get<CMFormatDescriptionRef>(),
                                           parts.sample, pts, duration, frame.key());
            }
        }
        if (videoOk && writer.status == AVAssetWriterStatusWriting) {
            [videoInput markAsFinished];
            feed.progressed();
        }
        else {
            feed.stopped.store(true);
        }
        audio.thread.join();
        const bool ok = videoOk && audioOk.load();

        if (!ok || writer.status == AVAssetWriterStatusFailed) {
            NSError* failure = writer.error;
            NSLog(@"Replay: writing failed: %@", plainError(failure));
            [writer cancelWriting];
            [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
            return writeKindForError(failure);
        }

        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, kWriteStallNs)) != 0) {
            NSLog(@"Replay: finishing took too long");
            [writer cancelWriting];
            [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
            return WriteFailed;
        }

        if (writer.status != AVAssetWriterStatusCompleted) {
            NSError* failure = writer.error;
            NSLog(@"Replay: finishing failed: %@", plainError(failure));
            [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
            return writeKindForError(failure);
        }

        if (!syncFile(partPath) || !publishReplay(partPath, folder, stem)) {
            NSLog(@"Replay: storing the finished video failed: %s", strerror(errno));
            [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
            return WriteFailed;
        }
        return WriteOk;
    }
}

NSString* replayStem()
{
    NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [NSString stringWithFormat:@"Antcloud-Replay-%@", [formatter stringFromDate:[NSDate date]]];
}

/// The unfinished files of this app: exactly its own names, never a folder, and only once
/// nothing has been written to them for a while. Another stream may be saving right now.
constexpr time_t kStalePartSeconds = 10 * 60;

bool isStalePart(NSString* folder, NSString* name)
{
    static NSRegularExpression* const pattern = [NSRegularExpression
        regularExpressionWithPattern:@"^Antcloud-Replay-[0-9]{8}-[0-9]{6}(-[0-9A-F]+)?\\.mp4\\.part$"
                             options:0 error:nil];
    if ([pattern numberOfMatchesInString:name options:0 range:NSMakeRange(0, name.length)] == 0) {
        return false;
    }
    struct stat info;
    return lstat([folder stringByAppendingPathComponent:name].fileSystemRepresentation, &info) == 0 &&
        S_ISREG(info.st_mode) && time(nullptr) - info.st_mtime > kStalePartSeconds;
}

} // namespace

@interface AntcloudReplay : NSObject
{
@public
    std::mutex _lock;
    std::atomic<bool> _enabled;
    std::atomic<bool> _visible;
    std::atomic<bool> _capturing;
    std::atomic<bool> _saving;
    std::atomic<bool> _finishing;
    std::atomic<bool> _wantsTick;
    std::atomic<bool> _needRearm;
    std::atomic<int> _seconds;
    std::atomic<int> _codec;
    std::atomic<int64_t> _hostOffsetNs;
    std::atomic<bool> _hostClockSet;
    ReplayRing _ring;
    std::string _folder;
    KeyframeSchedule _schedule;
    uint64_t _maxBytes;
    // Grows with every new start, so that what was on its way before is not taken for new.
    std::atomic<uint64_t> _period;
    dispatch_group_t _done;
}
+ (AntcloudReplay*)shared;
- (void)configureEnabled:(BOOL)enabled seconds:(int)seconds folder:(NSString*)folder;
- (void)setVisible:(BOOL)visible;
- (void)submitVideo:(PDECODE_UNIT)du videoFormat:(int)videoFormat;
- (void)submitAudio:(const void*)samples frames:(int)frames channels:(int)channels isFloat:(BOOL)isFloat;
- (BOOL)needsAudio;
- (BOOL)tick:(uint64_t)nowMs;
- (void)requestSave;
- (void)finishWithTimeoutMs:(int)timeoutMs;
- (void)resetState;
- (void)removeStalePartsInFolder:(NSString*)folder;
- (BOOL)endAttempt:(dispatch_group_t)done;
- (std::unique_ptr<ReplayDiscarded>)startOver;
- (void)writeSnapshot:(std::shared_ptr<ReplaySnapshot>)snapshot chosen:(int)chosen
                   part:(NSString*)partPath folder:(NSString*)folder stem:(NSString*)stem
                   done:(dispatch_group_t)done;
@end

@implementation AntcloudReplay

+ (AntcloudReplay*)shared
{
    static AntcloudReplay* instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[AntcloudReplay alloc] init];
    });
    return instance;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _enabled = false;
        _visible = true;
        _capturing = false;
        _saving = false;
        _finishing = false;
        _wantsTick = false;
        _needRearm = true;
        _seconds = 60;
        _codec = kCodecUnknown;
        _hostOffsetNs = 0;
        _hostClockSet = false;
        _period = 0;
        _maxBytes = physicalCapBytes();
        _ring.setLimits((kMaxReplaySeconds + kReplayMarginSeconds) * kNsPerSecond, _maxBytes);
        _done = dispatch_group_create();
    }
    return self;
}

- (void)removeStalePartsInFolder:(NSString*)folder
{
    if (folder.length == 0) {
        return;
    }
    NSFileManager* files = [NSFileManager defaultManager];
    NSArray<NSString*>* names = [files contentsOfDirectoryAtPath:folder error:nil];
    for (NSString* name in names) {
        if (isStalePart(folder, name)) {
            [files removeItemAtPath:[folder stringByAppendingPathComponent:name] error:nil];
        }
    }
}

/// Empties the ring for a new start. Only with the lock held.
- (std::unique_ptr<ReplayDiscarded>)startOver
{
    _period.fetch_add(1);
    return _ring.takeAll();
}

- (void)configureEnabled:(BOOL)enabled seconds:(int)seconds folder:(NSString*)folder
{
    const int chosen = (seconds == 30 || seconds == 60 || seconds == 120) ? seconds : 60;
    std::unique_ptr<ReplayDiscarded> dropped;
    NSString* folderCopy = folder ?: @"";
    {
        std::lock_guard<std::mutex> lock(_lock);
        const bool wasEnabled = _enabled.load();
        _seconds.store(chosen);
        if (folderCopy.length > 0) {
            _folder = folderCopy.UTF8String ?: "";
        }
        _enabled.store(enabled);
        _ring.setLimits((static_cast<int64_t>(chosen) + kReplayMarginSeconds) * kNsPerSecond, _maxBytes);
        _wantsTick.store(enabled && _visible.load() && !_finishing.load());

        if (!enabled) {
            _capturing.store(false);
            _needRearm.store(false);
            _schedule.stop();
            dropped = [self startOver];
        }
        else if (!wasEnabled) {
            _capturing.store(false);
            _needRearm.store(true);
            _schedule.stop();
            dropped = [self startOver];
        }
        else if (!_capturing.load() || !_schedule.active()) {
            _needRearm.store(true);
            _schedule.stop();
            if (!_saving.load()) {
                dropped = [self startOver];
            }
        }
    }
    dropped.reset();
    if (enabled && folderCopy.length > 0 && !_saving.load()) {
        [self removeStalePartsInFolder:folderCopy];
    }
}

- (void)setVisible:(BOOL)visible
{
    std::unique_ptr<ReplayDiscarded> dropped;
    {
        std::lock_guard<std::mutex> lock(_lock);
        if (_visible.load() == visible) {
            return;
        }
        _visible.store(visible);
        _wantsTick.store(_enabled.load() && visible && !_finishing.load());
        if (!visible) {
            _capturing.store(false);
            _needRearm.store(_enabled.load());
            _schedule.stop();
            dropped = [self startOver];
        }
        else if (_enabled.load()) {
            _needRearm.store(true);
        }
    }
}

- (void)submitVideo:(PDECODE_UNIT)du videoFormat:(int)videoFormat
{
    const uint64_t period = _period.load();
    if (du == nullptr || du->bufferList == nullptr || !_capturing.load(std::memory_order_acquire)) {
        return;
    }

    const int codec = codecFromVideoFormat(videoFormat);
    if (codec == kCodecUnsupported) {
        _codec.store(kCodecUnsupported);
        _capturing.store(false);
        return;
    }
    if (codec == kCodecUnknown) {
        return;
    }
    _codec.store(codec);

    const int64_t arrivalNs = nowNs();
    const int64_t hostNs = static_cast<int64_t>(du->presentationTimeMs) * kNsPerMs;
    int64_t offset = _hostOffsetNs.load(std::memory_order_relaxed);
    bool jumped = false;
    if (!_hostClockSet.load(std::memory_order_acquire)) {
        offset = arrivalNs - hostNs;
        _hostOffsetNs.store(offset, std::memory_order_relaxed);
        _hostClockSet.store(true, std::memory_order_release);
    }
    else {
        const int64_t difference = arrivalNs - (hostNs + offset);
        // Late by less than this is only the network; a new clock on the PC is far off.
        if (std::llabs(difference) > 3 * kNsPerSecond) {
            offset = arrivalNs - hostNs;
            _hostOffsetNs.store(offset, std::memory_order_relaxed);
            jumped = true;
        }
        else {
            offset += difference * 2 / 1000;
            _hostOffsetNs.store(offset, std::memory_order_relaxed);
        }
    }

    const bool key = du->frameType == FRAME_TYPE_IDR;

    // Lost frames need nothing here: the depacketizer only hands over what the decoder can show,
    // and the file gets exactly the same.
    if (jumped) {
        std::unique_ptr<ReplayDiscarded> dropped;
        {
            std::lock_guard<std::mutex> lock(_lock);
            if (_capturing.load() && _period.load() == period) {
                dropped = _ring.takeAll();
            }
        }
        dropped.reset();
        if (!key) {
            return;
        }
    }

    size_t nalCount = 0;
    size_t payloadBytes = 0;
    for (PLENTRY entry = du->bufferList; entry != nullptr; entry = entry->next) {
        if (entry->length > 0 && entry->data != nullptr) {
            nalCount++;
            payloadBytes += static_cast<size_t>(entry->length);
        }
    }
    if (nalCount == 0) {
        return;
    }

    ReplayFrameInfo info;
    info.timeNs = hostNs + offset;
    info.frameNumber = static_cast<uint32_t>(du->frameNumber);
    info.key = key ? 1 : 0;
    info.codec = static_cast<uint8_t>(codec);
    info.hdr = du->hdrActive ? 1 : 0;
    info.colorspace = du->colorspace;

    DecodeUnitSource source;
    source.du = du;
    ReplayFrame frame = ReplayFrame::copy(info, static_cast<uint32_t>(nalCount), payloadBytes,
                                          &source, &emitDecodeUnitNals);

    ReplayDiscarded removed;
    {
        std::lock_guard<std::mutex> lock(_lock);
        if (!_capturing.load() || _period.load() != period) {
            return;
        }
        removed = _ring.appendVideo(std::move(frame));
    }
    removed = ReplayDiscarded();
}

- (void)submitAudio:(const void*)samples frames:(int)frames channels:(int)channels isFloat:(BOOL)isFloat
{
    const uint64_t period = _period.load();
    if (!_capturing.load(std::memory_order_acquire) || samples == nullptr || frames <= 0 || channels <= 0) {
        return;
    }

    const bool floatSamples = isFloat == YES;
    const int64_t startNs = nowNs();
    auto pcm = std::make_shared<std::vector<int16_t>>(static_cast<size_t>(frames) * 2);
    auto value = [&](int frame, int channel) -> float {
        const size_t at = static_cast<size_t>(frame) * channels + channel;
        return floatSamples ? static_cast<const float*>(samples)[at]
                            : static_cast<const short*>(samples)[at] / 32768.0f;
    };
    for (int i = 0; i < frames; i++) {
        float left = value(i, 0);
        float right = channels > 1 ? value(i, 1) : left;
        if (channels >= 6) {
            const float centre = value(i, 2) * 0.707f;
            float sideLeft = 0.0f;
            float sideRight = 0.0f;
            for (int c = 4; c + 1 < channels; c += 2) {
                sideLeft += value(i, c) * 0.5f;
                sideRight += value(i, c + 1) * 0.5f;
            }
            left = (left + centre + sideLeft) * 0.6f;
            right = (right + centre + sideRight) * 0.6f;
        }
        const float safeLeft = std::min(1.0f, std::max(-1.0f, left));
        const float safeRight = std::min(1.0f, std::max(-1.0f, right));
        (*pcm)[static_cast<size_t>(i) * 2] =
            static_cast<int16_t>(std::lround(safeLeft * 32767.0f));
        (*pcm)[static_cast<size_t>(i) * 2 + 1] =
            static_cast<int16_t>(std::lround(safeRight * 32767.0f));
    }

    ReplayAudioChunk chunk = makeReplayAudioChunk(startNs, std::move(pcm));
    ReplayDiscarded removed;
    {
        std::lock_guard<std::mutex> lock(_lock);
        if (!_capturing.load() || _period.load() != period) {
            return;
        }
        removed = _ring.appendAudio(std::move(chunk));
    }
}

- (BOOL)needsAudio
{
    return _enabled.load() && _visible.load() && !_saving.load() && !_finishing.load() &&
           _codec.load() != kCodecUnsupported && !MacRecorder::isBusy();
}

- (BOOL)tick:(uint64_t)nowMs
{
    if (_wantsTick.load() == false) {
        return NO;
    }

    const bool busy = MacRecorder::isBusy();
    BOOL request = NO;
    std::unique_ptr<ReplayDiscarded> dropped;
    {
        std::lock_guard<std::mutex> lock(_lock);
        if (!_enabled.load() || !_visible.load() || _finishing.load()) {
            _schedule.stop();
            return NO;
        }
        if (busy || _saving.load()) {
            if (!_needRearm.load()) {
                _needRearm.store(true);
                _capturing.store(false);
                _schedule.stop();
                dropped = [self startOver];
            }
            return NO;
        }

        if (_needRearm.exchange(false)) {
            _capturing.store(false);
            dropped = [self startOver];
            _capturing.store(_codec.load() != kCodecUnsupported);
            _schedule.start(static_cast<int64_t>(nowMs));
        }
        if (_codec.load() == kCodecUnsupported) {
            _schedule.stop();
            _capturing.store(false);
            return NO;
        }
        if (!_capturing.load()) {
            _capturing.store(true);
        }
        if (_schedule.poll(static_cast<int64_t>(nowMs))) {
            request = YES;
        }
    }
    dropped.reset();
    return request;
}

- (void)requestSave
{
    if (!_enabled.load()) {
        showNote(@"Instant replay is off. Turn it on in Settings.");
        return;
    }
    if (MacRecorder::isBusy()) {
        showNote(@"Instant replay is paused while you record.");
        return;
    }
    const int codec = _codec.load();
    if (codec == kCodecUnsupported) {
        showNote(@"Instant replay needs H.264 or HEVC. Change the video format in Settings.");
        return;
    }

    // Look at the folder and the disk first: a save that cannot work must not cost the moment.
    std::string folder;
    uint64_t held = 0;
    bool canSave = false;
    {
        std::lock_guard<std::mutex> lock(_lock);
        folder = _folder;
        held = _ring.totalBytes();
        canSave = !_ring.empty() && !_saving.load();
    }
    NSString* folderPath = [[NSString alloc] initWithBytes:folder.data()
                                                    length:folder.size()
                                                  encoding:NSUTF8StringEncoding];
    if (canSave) {
        if (folderPath.length == 0 ||
                ![[NSFileManager defaultManager] createDirectoryAtPath:folderPath
                                            withIntermediateDirectories:YES
                                                             attributes:nil
                                                                  error:nil]) {
            showNote(@"Replay not saved: the recordings folder could not be opened.");
            return;
        }
        // What the ring holds is never less than the file: its sound is not packed yet.
        const uint64_t free = freeBytesAtPath(folderPath);
        if (free != UINT64_MAX && free < held + kMinFreeHeadroom) {
            showNote(@"Replay not saved: this Mac is low on disk space.");
            return;
        }
    }

    ReplaySnapshot snapshot;
    dispatch_group_t done = nil;
    int chosen = 60;
    std::unique_ptr<ReplayDiscarded> dropped;
    bool alreadySaving = false;
    bool notReady = false;
    bool hidden = false;
    {
        std::lock_guard<std::mutex> lock(_lock);
        if (_finishing.load()) {
            notReady = true;
        }
        else if (!_enabled.load() || !_visible.load()) {
            hidden = true;
        }
        else if (_saving.load()) {
            alreadySaving = true;
        }
        else if (codec == kCodecUnknown || codec == kCodecUnsupported || !_capturing.load()) {
            notReady = true;
        }
        else {
            chosen = _seconds.load();
            snapshot = _ring.select(static_cast<int64_t>(chosen) * kNsPerSecond, 16666667LL);
            if (snapshot.empty() || snapshot.seconds() < 1.0) {
                notReady = true;
            }
            else {
                _saving.store(true);
                _capturing.store(false);
                _needRearm.store(true);
                _schedule.stop();
                dropped = [self startOver];
                done = _done;
                dispatch_group_enter(done);
            }
        }
    }
    dropped.reset();

    if (hidden) {
        showNote(@"Instant replay is not ready yet. Try again in a moment.");
        return;
    }
    if (alreadySaving) {
        showNote(@"A replay is already saving.");
        return;
    }
    if (notReady) {
        showNote(@"Instant replay is not ready yet. Try again in a moment.");
        return;
    }

    NSString* stem = replayStem();
    // A name that no other save has, so that nobody else touches or finishes this file.
    NSString* partPath = [folderPath stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@-%08X.mp4.part", stem, arc4random()]];

    auto snapshotPtr = std::make_shared<ReplaySnapshot>(std::move(snapshot));
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self writeSnapshot:snapshotPtr chosen:chosen part:partPath folder:folderPath stem:stem done:done];
    });
}

- (BOOL)endAttempt:(dispatch_group_t)done
{
    std::lock_guard<std::mutex> lock(_lock);
    if (done != _done) {
        return NO;
    }
    _saving.store(false);
    _capturing.store(false);
    _needRearm.store(_enabled.load() && !_finishing.load());
    return YES;
}

- (void)writeSnapshot:(std::shared_ptr<ReplaySnapshot>)snapshot chosen:(int)chosen
                   part:(NSString*)partPath folder:(NSString*)folder stem:(NSString*)stem
                   done:(dispatch_group_t)done
{
    ReplayWriteResult result = WriteFailed;
    try {
        result = writeReplayFile(*snapshot, partPath, folder, stem);
    }
    catch (const std::exception& error) {
        // Out of memory, or no more threads. The stream goes on without this replay.
        NSLog(@"Replay: writing stopped: %s", error.what());
        [[NSFileManager defaultManager] removeItemAtPath:partPath error:nil];
    }
    NSString* note = nil;
    if (result == WriteOk) {
        const int seconds = static_cast<int>(snapshot->seconds());
        note = seconds < chosen ? [NSString stringWithFormat:@"Replay saved (%d seconds)", seconds]
                                : @"Replay saved";
    }
    else if (result == WriteDiskFull) {
        note = @"Replay not saved: this Mac has run out of disk space.";
    }
    else {
        note = @"Replay not saved.";
    }

    const BOOL current = [self endAttempt:done];
    dispatch_group_leave(done);
    if (current) {
        showNote(note);
    }
}

- (void)finishWithTimeoutMs:(int)timeoutMs
{
    std::unique_ptr<ReplayDiscarded> dropped;
    dispatch_group_t done;
    {
        std::lock_guard<std::mutex> lock(_lock);
        done = _done;
        _finishing.store(true);
        _capturing.store(false);
        _wantsTick.store(false);
        _needRearm.store(false);
        _schedule.stop();
        dropped = [self startOver];
    }
    dropped.reset();
    if (timeoutMs <= 0) {
        return;
    }
    const dispatch_time_t limit = dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(timeoutMs) * NSEC_PER_MSEC);
    dispatch_group_wait(done, limit);
}

- (void)resetState
{
    std::unique_ptr<ReplayDiscarded> dropped;
    {
        std::lock_guard<std::mutex> lock(_lock);
        _capturing.store(false);
        // A timed-out writer keeps its own group and cannot rearm the next stream.
        if (_saving.exchange(false)) {
            _done = dispatch_group_create();
        }
        _finishing.store(false);
        _needRearm.store(false);
        _wantsTick.store(false);
        _schedule.stop();
        _hostClockSet.store(false);
        _codec.store(kCodecUnknown);
        dropped = [self startOver];
    }
    dropped.reset();
}

@end

#pragma mark Public functions

void MacReplay::configure(bool enabled, int seconds, const QString& folder)
{
    NSString* path = folder.toNSString();
    [[AntcloudReplay shared] configureEnabled:enabled ? YES : NO seconds:seconds folder:path];
}

void MacReplay::setVisible(bool visible)
{
    [[AntcloudReplay shared] setVisible:visible ? YES : NO];
}

void MacReplay::submitVideo(PDECODE_UNIT du, int videoFormat)
{
    [[AntcloudReplay shared] submitVideo:du videoFormat:videoFormat];
}

void MacReplay::submitAudio(const void* samples, int frames, int channels, bool isFloat)
{
    [[AntcloudReplay shared] submitAudio:samples frames:frames channels:channels isFloat:isFloat];
}

bool MacReplay::needsAudio()
{
    return [[AntcloudReplay shared] needsAudio] == YES;
}

bool MacReplay::wantsTick()
{
    AntcloudReplay* replay = [AntcloudReplay shared];
    return replay->_wantsTick.load() == true;
}

bool MacReplay::tick(uint64_t nowMs)
{
    return [[AntcloudReplay shared] tick:nowMs] == YES;
}

void MacReplay::save()
{
    [[AntcloudReplay shared] requestSave];
}

bool MacReplay::isSaving()
{
    AntcloudReplay* replay = [AntcloudReplay shared];
    return replay->_saving.load() == true;
}

void MacReplay::finish(int timeoutMs)
{
    [[AntcloudReplay shared] finishWithTimeoutMs:timeoutMs];
}

void MacReplay::reset()
{
    [[AntcloudReplay shared] resetState];
}
