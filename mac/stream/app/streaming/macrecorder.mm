// Nasty hack to avoid conflict between AVFoundation and
// libavutil both defining AVMediaType
#define AVMediaType AVMediaType_FFmpeg
extern "C" {
#include <libavutil/frame.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>
}
#undef AVMediaType

#include "macrecorder.h"
#include "macwriteerror.h"

#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>
#import <os/lock.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <deque>
#include <memory>
#include <mutex>
#include <vector>

namespace {

const int kSampleRate = 48000;

// Pictures and sound wait this long before they are written, so that late
// network packets still land in their right place.
const double kVideoHoldSeconds = 0.12;
const double kAudioHoldSeconds = 0.25;

// Sound further than this from its expected place is moved there.
const int kAudioResyncFrames = kSampleRate * 60 / 1000;
const int kAudioRingFrames = kSampleRate * 4;

// Pictures that may wait for the recorder's queue, about half a second at 4K.
const int64_t kMaxWaitingBytes = 512LL * 1024 * 1024;

std::atomic<MacRecorder::Reporter> s_Reporter{nullptr};
std::atomic<bool> s_Active{false};
std::atomic<bool> s_Busy{false};
std::atomic<int64_t> s_WaitingBytes{0};
std::atomic<int> s_Refused{0};

double nowSeconds()
{
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

// The encoder and the screenshot read their colours from the picture itself.
void tagColors(CVPixelBufferRef picture, MacRecorder::ColorSpace colorSpace, bool hdr)
{
    CFTypeRef known = CVBufferCopyAttachment(picture, kCVImageBufferYCbCrMatrixKey, nullptr);
    if (known != nullptr) {
        CFRelease(known);
        return;
    }

    using ColorSpace = MacRecorder::ColorSpace;
    CFStringRef matrix = colorSpace == ColorSpace::Rec2020 ? kCVImageBufferYCbCrMatrix_ITU_R_2020 :
                         colorSpace == ColorSpace::Rec601 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 :
                         kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    CFStringRef primaries = colorSpace == ColorSpace::Rec2020 ? kCVImageBufferColorPrimaries_ITU_R_2020 :
                            colorSpace == ColorSpace::Rec601 ? kCVImageBufferColorPrimaries_SMPTE_C :
                            kCVImageBufferColorPrimaries_ITU_R_709_2;
    CFStringRef transfer = hdr ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ :
                           kCVImageBufferTransferFunction_ITU_R_709_2;
    CVBufferSetAttachment(picture, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(picture, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(picture, kCVImageBufferTransferFunctionKey, transfer, kCVAttachmentMode_ShouldPropagate);
}

std::mutex s_CopyLock;
CVPixelBufferPoolRef s_CopyPool = nullptr;
SwsContext* s_Copier = nullptr;

// Copies a picture from ordinary memory into one that the Mac's video encoder
// and Core Image take: NV12, or P010 for 10 bit.
CVPixelBufferRef copySoftwarePicture(const AVFrame* frame, bool fullRange)
{
    AVPixelFormat from = (AVPixelFormat)frame->format;
    const AVPixFmtDescriptor* description = av_pix_fmt_desc_get(from);
    if (description == nullptr || (description->flags & AV_PIX_FMT_FLAG_HWACCEL)) {
        return nullptr;
    }
    // The range is passed on below. These old names would change it once more.
    from = from == AV_PIX_FMT_YUVJ420P ? AV_PIX_FMT_YUV420P : from == AV_PIX_FMT_YUVJ444P ? AV_PIX_FMT_YUV444P : from;

    const bool tenBit = description->comp[0].depth > 8;
    const OSType format = tenBit
        ? (fullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        : (fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    NSDictionary* wanted = @{
        (__bridge NSString*)kCVPixelBufferWidthKey: @(frame->width),
        (__bridge NSString*)kCVPixelBufferHeightKey: @(frame->height),
        (__bridge NSString*)kCVPixelBufferPixelFormatTypeKey: @(format),
        (__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };

    std::lock_guard<std::mutex> lock(s_CopyLock);
    if (s_CopyPool == nullptr ||
            ![(__bridge NSDictionary*)CVPixelBufferPoolGetPixelBufferAttributes(s_CopyPool) isEqualToDictionary:wanted]) {
        CVPixelBufferPoolRelease(s_CopyPool);
        s_CopyPool = nullptr;
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (__bridge CFDictionaryRef)wanted, &s_CopyPool);
    }

    s_Copier = sws_getCachedContext(s_Copier, frame->width, frame->height, from,
                                    frame->width, frame->height, tenBit ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12,
                                    SWS_BILINEAR, nullptr, nullptr, nullptr);
    CVPixelBufferRef picture = nullptr;
    if (s_Copier == nullptr || s_CopyPool == nullptr ||
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, s_CopyPool, &picture) != kCVReturnSuccess) {
        return nullptr;
    }
    const int* coefficients = sws_getCoefficients(SWS_CS_DEFAULT);
    sws_setColorspaceDetails(s_Copier, coefficients, fullRange, coefficients, fullRange, 0, 1 << 16, 1 << 16);

    CVPixelBufferLockBaseAddress(picture, 0);
    uint8_t* const planes[] = { (uint8_t*)CVPixelBufferGetBaseAddressOfPlane(picture, 0),
                                (uint8_t*)CVPixelBufferGetBaseAddressOfPlane(picture, 1), nullptr, nullptr };
    const int strides[] = { (int)CVPixelBufferGetBytesPerRowOfPlane(picture, 0),
                            (int)CVPixelBufferGetBytesPerRowOfPlane(picture, 1), 0, 0 };
    const int rows = sws_scale(s_Copier, frame->data, frame->linesize, 0, frame->height, planes, strides);
    CVPixelBufferUnlockBaseAddress(picture, 0);
    if (rows <= 0) {
        CVPixelBufferRelease(picture);
        return nullptr;
    }
    return picture;
}

void releaseCopyPool()
{
    std::lock_guard<std::mutex> lock(s_CopyLock);
    CVPixelBufferPoolRelease(s_CopyPool);
    s_CopyPool = nullptr;
}

struct QueuedPicture
{
    CVPixelBufferRef buffer = nullptr;
    int64_t slot = 0;
};

// One sound source (the stream or the microphone) on the video's clock.
struct AudioTrackCursor
{
    int64_t next = -1;
    // The smallest lag behind the clock since checkedAt, in frames.
    int64_t lag = INT64_MAX;
    int64_t checkedAt = 0;
};

} // namespace

@interface AntcloudRecorder : NSObject
{
@public
    dispatch_queue_t _queue;
    dispatch_source_t _timer;

    os_unfair_lock _latestLock;
    // The newest picture is one of these two.
    CVPixelBufferRef _latest;
    AVFrame* _latestFrame;
    // When the newest picture arrived, on the host clock's timebase in seconds.
    double _latestAt;
    MacRecorder::ColorSpace _latestColorSpace;
    bool _latestHdr;
    bool _latestFullRange;

    // Everything below belongs to _queue.
    NSString* _state;
    NSString* _path;
    NSString* _warning;
    NSString* _error;
    MacRecorder::Options _options;
    bool _usesHardware;
    int _width;
    int _height;

    AVAssetWriter* _writer;
    AVAssetWriterInput* _videoInput;
    AVAssetWriterInputPixelBufferAdaptor* _videoAdaptor;
    AVAssetWriterInput* _audioInput;
    CMAudioFormatDescriptionRef _audioFormat;

    double _startedAt;
    double _pausedAt;
    double _pausedTotal;

    bool _hostClockSet;
    double _hostOffset;
    int64_t _nextSlot;
    int64_t _lastSlot;   // where the newest picture went
    double _lastExact;   // and where its time alone would have put it
    int64_t _lost;       // pictures this Mac had no time for
    std::deque<QueuedPicture> _pending;
    CVPixelBufferRef _shown;

    std::vector<float> _ring;
    int64_t _audioWritten;
    AudioTrackCursor _streamCursor;
    AudioTrackCursor _micCursor;
    bool _streamSound;
    bool _micSound;

    AudioQueueRef _micQueue;
    id<NSObject> _activity;
    dispatch_group_t _done;
}
@end

@implementation AntcloudRecorder

+ (AntcloudRecorder*)shared
{
    static AntcloudRecorder* instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[AntcloudRecorder alloc] init]; });
    return instance;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _queue = dispatch_queue_create("com.antcloud.recorder",
                                       dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        _latestLock = OS_UNFAIR_LOCK_INIT;
        _state = @"Idle";
        _done = dispatch_group_create();
    }
    return self;
}

#pragma mark Reporting

- (void)report
{
    MacRecorder::Reporter reporter = s_Reporter.load(std::memory_order_acquire);
    if (reporter == nullptr) {
        return;
    }

    QJsonObject message;
    message.insert("type", "recording");
    message.insert("state", QString::fromNSString(_state));
    message.insert("path", QString::fromNSString(_path ?: @""));
    message.insert("width", _width);
    message.insert("height", _height);
    message.insert("hardware", _usesHardware);
    message.insert("audio", _streamSound && _micSound ? "system+mic" :
                            _streamSound ? "system" : _micSound ? "mic" : "none");
    if (_warning != nil) {
        message.insert("warning", QString::fromNSString(_warning));
    }
    if (_error != nil) {
        message.insert("error", QString::fromNSString(_error));
    }
    reporter(message);
}

- (void)setState:(NSString*)state
{
    _state = state;
    [self report];
}

- (void)failWithMessage:(NSString*)message
{
    NSLog(@"Recording failed: %@", message);
    _error = message;
    [self tearDown];
    [self setState:@"Error"];
}

#pragma mark Clock

- (double)timelineAt:(double)now
{
    const double end = _pausedAt > 0 ? _pausedAt : now;
    return std::max(0.0, end - _startedAt - _pausedTotal);
}

- (bool)isRunning
{
    return [_state isEqualToString:@"Recording"];
}

- (bool)isOpen
{
    return _writer != nil && ([_state isEqualToString:@"Recording"] || [_state isEqualToString:@"Paused"]);
}

// The caller releases it. Null if no picture has arrived yet.
- (CVPixelBufferRef)copyLatestPicture
{
    return [self copyLatestPictureAt:nullptr];
}

- (CVPixelBufferRef)copyLatestPictureAt:(double*)arrival
{
    os_unfair_lock_lock(&_latestLock);
    CVPixelBufferRef picture = _latest != nullptr ? CVPixelBufferRetain(_latest) : nullptr;
    AVFrame* frame = _latestFrame != nullptr ? av_frame_clone(_latestFrame) : nullptr;
    const double latestAt = _latestAt;
    const MacRecorder::ColorSpace colorSpace = _latestColorSpace;
    const bool hdr = _latestHdr;
    const bool fullRange = _latestFullRange;
    os_unfair_lock_unlock(&_latestLock);

    if (arrival != nullptr) {
        *arrival = latestAt;
    }
    if (frame != nullptr) {
        picture = copySoftwarePicture(frame, fullRange);
        av_frame_free(&frame);
        if (picture != nullptr) {
            tagColors(picture, colorSpace, hdr);
        }
    }
    return picture;
}

#pragma mark Start

- (void)startWithOptions:(MacRecorder::Options)options
{
    if (![_state isEqualToString:@"Idle"] && ![_state isEqualToString:@"Error"]) {
        [self report];
        return;
    }

    _options = options;
    _path = options.path.toNSString();
    _warning = nil;
    _error = nil;
    _streamSound = options.systemAudio;
    _micSound = false;

    CVPixelBufferRef first = [self copyLatestPicture];
    os_unfair_lock_lock(&_latestLock);
    const MacRecorder::ColorSpace colorSpace = _latestColorSpace;
    const bool hdr = _latestHdr;
    os_unfair_lock_unlock(&_latestLock);

    if (first == nullptr) {
        [self failWithMessage:@"No picture has arrived from your PC yet. Try again in a moment."];
        return;
    }

    _width = (int)CVPixelBufferGetWidth(first);
    _height = (int)CVPixelBufferGetHeight(first);

    NSError* error = nil;
    if (![self openWriterWithColorSpace:colorSpace hdr:hdr picture:first error:&error]) {
        CVPixelBufferRelease(first);
        [self failWithMessage:plainError(error)];
        return;
    }

    _startedAt = nowSeconds();
    _pausedAt = 0;
    _pausedTotal = 0;
    _hostClockSet = false;
    _nextSlot = 0;
    _lastSlot = 0;
    _lastExact = 0;
    _lost = 0;
    s_Refused.store(0, std::memory_order_relaxed);
    _shown = first;
    _ring.assign(kAudioRingFrames * 2, 0.0f);
    _audioWritten = 0;
    _streamCursor = AudioTrackCursor();
    _micCursor = AudioTrackCursor();

    dispatch_group_enter(_done);
    s_Active.store(true, std::memory_order_release);
    s_Busy.store(true, std::memory_order_release);

    // Without this macOS may slow the process down while its window is hidden.
    _activity = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                                                               reason:@"Recording the stream"];

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC, 5 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(_timer, ^{ [self write:false]; });
    dispatch_resume(_timer);

    if (options.mic) {
        [self startMicWithPermission];
    }

    [self setState:@"Recording"];
}

- (bool)openWriterWithColorSpace:(MacRecorder::ColorSpace)colorSpace
                             hdr:(bool)hdr
                         picture:(CVPixelBufferRef)picture
                           error:(NSError**)error
{
    const OSType format = CVPixelBufferGetPixelFormatType(picture);
    const bool tenBit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                        format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                        format == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange ||
                        format == kCVPixelFormatType_444YpCbCr10BiPlanarFullRange;

    // H.264 plays everywhere. It has no HDR, and at 4K it needs far more data.
    const bool hevc = tenBit || _width > 2560 || _height > 1600;

    NSMutableDictionary* compression = [@{
        AVVideoAverageBitRateKey: @(_options.bitrateKbps * 1000LL),
        AVVideoExpectedSourceFrameRateKey: @(_options.fps),
        AVVideoMaxKeyFrameIntervalDurationKey: @2,
        AVVideoAllowFrameReorderingKey: @NO,
    } mutableCopy];
    if (hevc) {
        compression[AVVideoProfileLevelKey] = tenBit
            ? (__bridge NSString*)kVTProfileLevel_HEVC_Main10_AutoLevel
            : (__bridge NSString*)kVTProfileLevel_HEVC_Main_AutoLevel;
    }
    else {
        compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel;
        compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC;
    }

    NSDictionary* color;
    if (hdr) {
        color = @{ AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                   AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020 };
    }
    else if (colorSpace == MacRecorder::ColorSpace::Rec601) {
        color = @{ AVVideoColorPrimariesKey: AVVideoColorPrimaries_SMPTE_C,
                   AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_601_4 };
    }
    else {
        color = @{ AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                   AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2 };
    }

    NSDictionary* videoSettings = @{
        AVVideoCodecKey: hevc ? AVVideoCodecTypeHEVC : AVVideoCodecTypeH264,
        AVVideoWidthKey: @(_width),
        AVVideoHeightKey: @(_height),
        AVVideoCompressionPropertiesKey: compression,
        AVVideoColorPropertiesKey: color,
        AVVideoEncoderSpecificationKey: @{
            (__bridge NSString*)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: @(_options.hardware),
        },
    };
    _usesHardware = _options.hardware;

    [[NSFileManager defaultManager] createDirectoryAtPath:_path.stringByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil];

    _writer = [[AVAssetWriter alloc] initWithURL:[NSURL fileURLWithPath:_path] fileType:AVFileTypeMPEG4 error:error];
    if (_writer == nil) {
        return false;
    }

    // A crash or power cut loses at most the last few seconds, and even a
    // recording that had only just begun can still be played.
    _writer.initialMovieFragmentInterval = CMTimeMake(1, 1);
    _writer.movieFragmentInterval = CMTimeMake(5, 1);

    _videoInput = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:videoSettings];
    _videoInput.expectsMediaDataInRealTime = YES;
    _videoInput.mediaTimeScale = _options.fps * 1000;
    _videoAdaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:_videoInput
                                                                                     sourcePixelBufferAttributes:nil];
    [_writer addInput:_videoInput];

    if (_options.systemAudio || _options.mic) {
        AudioStreamBasicDescription pcm = {};
        pcm.mSampleRate = kSampleRate;
        pcm.mFormatID = kAudioFormatLinearPCM;
        pcm.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
        pcm.mChannelsPerFrame = 2;
        pcm.mBitsPerChannel = 32;
        pcm.mBytesPerFrame = 8;
        pcm.mFramesPerPacket = 1;
        pcm.mBytesPerPacket = 8;
        CMAudioFormatDescriptionCreate(kCFAllocatorDefault, &pcm, 0, nullptr, 0, nullptr, nullptr, &_audioFormat);

        _audioInput = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:@{
            AVFormatIDKey: @(kAudioFormatMPEG4AAC),
            AVNumberOfChannelsKey: @2,
            AVSampleRateKey: @(kSampleRate),
            AVEncoderBitRateKey: @192000,
        } sourceFormatHint:_audioFormat];
        _audioInput.expectsMediaDataInRealTime = YES;
        [_writer addInput:_audioInput];
    }

    if (![_writer startWriting]) {
        *error = _writer.error;
        return false;
    }
    [_writer startSessionAtSourceTime:kCMTimeZero];
    return true;
}

#pragma mark Pictures

// Turns the capture time on the cloud PC into a place in the video. The two
// clocks are matched slowly, so network jitter does not reach the video.
- (double)placeForHostTime:(int64_t)hostTimeMs arrivedAt:(double)arrival
{
    const double host = hostTimeMs / 1000.0;
    if (!_hostClockSet || fabs(arrival - (host + _hostOffset)) > 0.35) {
        _hostClockSet = true;
        _hostOffset = arrival - host;
    }
    else {
        _hostOffset += (arrival - (host + _hostOffset)) * 0.002;
    }
    return std::max(0.0, host + _hostOffset);
}

- (void)addPicture:(CVPixelBufferRef)picture hostTime:(int64_t)hostTimeMs arrival:(double)arrival
{
    if (![self isRunning]) {
        CVPixelBufferRelease(picture);
        return;
    }

    const double place = [self placeForHostTime:hostTimeMs arrivedAt:[self timelineAt:arrival]];
    QueuedPicture item;
    item.buffer = picture;

    // Times come in whole milliseconds and the two computers' clocks drift, so
    // a picture can fall right between two slots for minutes. Rounding each one
    // alone would then repeat one picture and drop the next, over and over.
    // Pictures that follow each other evenly get slots that do so too.
    const double exact = place * _options.fps;
    const double step = exact - _lastExact;
    const int64_t steady = _lastSlot + llround(step);
    item.slot = llround(exact);
    if (step > 0.75 && fabs(step - llround(step)) < 0.25 && fabs(exact - steady) < 0.75) {
        item.slot = steady;
    }
    item.slot = std::max(_nextSlot, item.slot);
    _lastExact = exact;
    _lastSlot = item.slot;

    // The newest picture wins when two share a slot, as with a 120 FPS stream
    // recorded at 60 FPS.
    if (!_pending.empty() && _pending.back().slot >= item.slot) {
        item.slot = _pending.back().slot;
        CVPixelBufferRelease(_pending.back().buffer);
        _pending.pop_back();
    }
    _pending.push_back(item);
}

- (void)writePicturesUntil:(double)time
{
    const int64_t last = (int64_t)floor(time * _options.fps);
    while (_nextSlot <= last) {
        const bool ready = _videoInput.readyForMoreMediaData;
        if (!ready && last - _nextSlot > _options.fps / 2) {
            // Give up on slots the encoder cannot catch up with. The picture
            // before them simply stays longer.
            const int64_t next = last - _options.fps / 4;
            _lost += next - _nextSlot;
            _nextSlot = next;
        }

        // Also while the encoder is busy: the pictures of slots that were given
        // up would otherwise pile up in memory.
        while (!_pending.empty() && _pending.front().slot <= _nextSlot) {
            CVPixelBufferRelease(_shown);
            _shown = _pending.front().buffer;
            _pending.pop_front();
        }
        if (!ready) {
            return;
        }

        if (![_videoAdaptor appendPixelBuffer:_shown
                         withPresentationTime:CMTimeMake(_nextSlot * 1000, _options.fps * 1000)]) {
            return;
        }
        _nextSlot++;
    }
}

#pragma mark Sound

- (void)addSound:(const float*)stereo frames:(int)frames cursor:(AudioTrackCursor*)cursor endsAt:(double)place
{
    if (_audioInput == nil) {
        return;
    }

    const int64_t expected = std::max<int64_t>(0, llround(place * kSampleRate) - frames);
    if (cursor->next < 0) {
        *cursor = AudioTrackCursor();
        cursor->next = expected;
        cursor->checkedAt = expected;
    }

    // Sound held up by the network arrives in a burst that fills its own gap, so
    // a lag only counts once it has lasted. Then the sound is really missing.
    cursor->lag = std::min(cursor->lag, expected - cursor->next);
    if (expected - cursor->checkedAt > kSampleRate / 2) {
        if (cursor->lag > kAudioResyncFrames) {
            cursor->next += cursor->lag;
        }
        cursor->lag = INT64_MAX;
        cursor->checkedAt = expected;
    }

    if (cursor->next - expected > kAudioResyncFrames) {
        // A burst that would overlap what is already there.
        return;
    }
    cursor->next = std::max(cursor->next, _audioWritten);

    if (cursor->next + frames - _audioWritten > kAudioRingFrames) {
        return;
    }
    for (int i = 0; i < frames; i++) {
        const size_t at = (size_t)((cursor->next + i) % kAudioRingFrames) * 2;
        _ring[at] += stereo[i * 2];
        _ring[at + 1] += stereo[i * 2 + 1];
    }
    cursor->next += frames;
}

- (void)writeSoundUntil:(double)time
{
    if (_audioInput == nil) {
        return;
    }

    const int64_t last = llround(time * kSampleRate);
    while (_audioWritten < last && _audioInput.readyForMoreMediaData) {
        const int frames = (int)std::min<int64_t>(last - _audioWritten, 4800);

        CMBlockBufferRef block = nullptr;
        CMSampleBufferRef sample = nullptr;
        const size_t bytes = (size_t)frames * 2 * sizeof(float);
        if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, nullptr, bytes, kCFAllocatorDefault, nullptr,
                                               0, bytes, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr) {
            return;
        }
        char* data = nullptr;
        CMBlockBufferGetDataPointer(block, 0, nullptr, nullptr, &data);
        float* out = (float*)data;
        for (int i = 0; i < frames; i++) {
            const size_t at = (size_t)((_audioWritten + i) % kAudioRingFrames) * 2;
            out[i * 2] = std::clamp(_ring[at], -1.0f, 1.0f);
            out[i * 2 + 1] = std::clamp(_ring[at + 1], -1.0f, 1.0f);
            _ring[at] = 0;
            _ring[at + 1] = 0;
        }

        const OSStatus made = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            kCFAllocatorDefault, block, _audioFormat, frames, CMTimeMake(_audioWritten, kSampleRate), nullptr, &sample);
        CFRelease(block);
        if (made != noErr) {
            return;
        }
        [_audioInput appendSampleBuffer:sample];
        CFRelease(sample);
        _audioWritten += frames;
    }
}

- (void)startMicWithPermission
{
    const AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (status == AVAuthorizationStatusAuthorized) {
        [self startMic];
    }
    else if (status == AVAuthorizationStatusNotDetermined) {
        // The recording runs while the person answers. The microphone joins later.
        // The answer may come after this recording has ended and another began.
        AVAssetWriter* const asked = _writer;
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
            dispatch_async(self->_queue, ^{
                if (![self isOpen] || self->_writer != asked) {
                    return;
                }
                if (granted) {
                    [self startMic];
                }
                else {
                    [self warnAboutMic:@"Microphone access is off in System Settings"];
                }
                [self report];
            });
        }];
    }
    else {
        [self warnAboutMic:@"Microphone access is off in System Settings"];
    }
}

- (void)warnAboutMic:(NSString*)reason
{
    _micSound = false;
    [self addWarning:[NSString stringWithFormat:@"%@. Recording %@.", reason,
                      _options.systemAudio ? @"the stream's sound only" : @"the picture only"]];
}

- (void)addWarning:(NSString*)text
{
    _warning = _warning == nil ? text : [_warning stringByAppendingFormat:@" %@", text];
}

static void micBufferReady(void* context, AudioQueueRef queue, AudioQueueBufferRef buffer,
                           const AudioTimeStamp*, UInt32, const AudioStreamPacketDescription*)
{
    AntcloudRecorder* self = (__bridge AntcloudRecorder*)context;
    const double arrival = nowSeconds();
    const int frames = (int)(buffer->mAudioDataByteSize / sizeof(float));
    const float* mono = (const float*)buffer->mAudioData;
    auto stereo = std::make_shared<std::vector<float>>((size_t)frames * 2);
    for (int i = 0; i < frames; i++) {
        (*stereo)[(size_t)i * 2] = mono[i];
        (*stereo)[(size_t)i * 2 + 1] = mono[i];
    }
    AudioQueueEnqueueBuffer(queue, buffer, 0, nullptr);

    dispatch_async(self->_queue, ^{
        if ([self isRunning] && self->_micQueue != nullptr) {
            [self addSound:stereo->data() frames:frames cursor:&self->_micCursor endsAt:[self timelineAt:arrival]];
        }
    });
}

- (void)startMic
{
    AudioStreamBasicDescription pcm = {};
    pcm.mSampleRate = kSampleRate;
    pcm.mFormatID = kAudioFormatLinearPCM;
    pcm.mFormatFlags = kAudioFormatFlagsNativeFloatPacked;
    pcm.mChannelsPerFrame = 1;
    pcm.mBitsPerChannel = 32;
    pcm.mBytesPerFrame = 4;
    pcm.mFramesPerPacket = 1;
    pcm.mBytesPerPacket = 4;

    AudioQueueRef queue = nullptr;
    OSStatus status = AudioQueueNewInput(&pcm, micBufferReady, (__bridge void*)self, nullptr, nullptr, 0, &queue);
    if (status == noErr) {
        for (int i = 0; i < 4 && status == noErr; i++) {
            AudioQueueBufferRef buffer = nullptr;
            status = AudioQueueAllocateBuffer(queue, kSampleRate / 50 * 4, &buffer);
            if (status == noErr) {
                status = AudioQueueEnqueueBuffer(queue, buffer, 0, nullptr);
            }
        }
        if (status == noErr) {
            status = AudioQueueStart(queue, nullptr);
        }
    }
    if (status != noErr) {
        if (queue != nullptr) {
            AudioQueueDispose(queue, true);
        }
        [self warnAboutMic:@"Your microphone could not be used"];
        return;
    }
    _micQueue = queue;
    _micSound = true;
}

- (void)stopMic
{
    if (_micQueue != nullptr) {
        AudioQueueRef queue = _micQueue;
        _micQueue = nullptr;
        AudioQueueStop(queue, true);
        AudioQueueDispose(queue, true);
    }
}

#pragma mark Writing and ending

- (void)write:(bool)everything
{
    if (_writer == nil) {
        return;
    }
    if (_writer.status == AVAssetWriterStatusFailed) {
        [self failWithMessage:plainError(_writer.error)];
        return;
    }
    if (_pausedAt > 0 && !everything) {
        return;
    }
    const double time = [self timelineAt:nowSeconds()];
    const bool keptUp = _lost < _options.fps;
    _lost += s_Refused.exchange(0, std::memory_order_relaxed);
    [self writePicturesUntil:time - (everything ? 0 : kVideoHoldSeconds)];
    [self writeSoundUntil:time - (everything ? 0 : kAudioHoldSeconds)];

    // One short hitch is nothing to talk about, a second in all is.
    if (keptUp && _lost >= _options.fps) {
        [self addWarning:_options.hardware
            ? @"This Mac can't keep up, so the video skips pictures."
            : @"This Mac can't keep up, so the video skips pictures. Turn on \"Use the video hardware\" in Settings."];
        [self report];
    }
}

- (void)pause
{
    if (![self isRunning]) {
        [self report];
        return;
    }
    _pausedAt = nowSeconds();
    [self write:true];
    if (_writer == nil) {
        return;
    }
    [self setState:@"Paused"];
}

- (void)resume
{
    if (![_state isEqualToString:@"Paused"]) {
        [self report];
        return;
    }
    _pausedTotal += nowSeconds() - _pausedAt;
    _pausedAt = 0;
    _hostClockSet = false;
    _streamCursor = AudioTrackCursor();
    _micCursor = AudioTrackCursor();
    std::fill(_ring.begin(), _ring.end(), 0.0f);

    // A busy encoder may have left pictures from before the pause.
    for (QueuedPicture& item : _pending) {
        CVPixelBufferRelease(item.buffer);
    }
    _pending.clear();

    // The picture may have changed while paused.
    CVPixelBufferRef latest = [self copyLatestPicture];
    if (latest != nullptr) {
        CVPixelBufferRelease(_shown);
        _shown = latest;
    }
    [self setState:@"Recording"];
}

- (void)stop
{
    if (![self isOpen]) {
        [self report];
        return;
    }

    [self stopMic];
    [self write:true];
    if (_writer == nil) {
        return;
    }

    // The writer sometimes needs a moment to take the last pictures and sound.
    const double end = [self timelineAt:nowSeconds()];
    if (_pausedAt <= 0) {
        _pausedAt = nowSeconds();
    }
    for (int i = 0; i < 100 && (_nextSlot <= (int64_t)floor(end * _options.fps) ||
                                (_audioInput != nil && _audioWritten < llround(end * kSampleRate))); i++) {
        [NSThread sleepForTimeInterval:0.005];
        [self writePicturesUntil:end];
        [self writeSoundUntil:end];
        if (_writer.status == AVAssetWriterStatusFailed) {
            [self failWithMessage:plainError(_writer.error)];
            return;
        }
    }

    AVAssetWriter* writer = _writer;
    [_videoInput markAsFinished];
    [_audioInput markAsFinished];
    [writer endSessionAtSourceTime:CMTimeMakeWithSeconds(std::max(end, 1.0 / _options.fps), 90000)];
    [self setState:@"Finalizing"];

    // The queue is freed for screenshots while the file is completed.
    if (_timer != nil) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    s_Active.store(false, std::memory_order_release);
    [writer finishWritingWithCompletionHandler:^{
        dispatch_async(self->_queue, ^{
            if (self->_writer != writer) {
                return;
            }
            if (writer.status != AVAssetWriterStatusCompleted) {
                [self failWithMessage:plainError(writer.error)];
                return;
            }
            self->_warning = nil;
            [self tearDown];
            [self setState:@"Idle"];
        });
    }];
}

- (void)tearDown
{
    const bool wasOpen = _writer != nil && _activity != nil;

    s_Active.store(false, std::memory_order_release);
    s_Busy.store(false, std::memory_order_release);
    [self stopMic];
    if (_timer != nil) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    for (QueuedPicture& item : _pending) {
        CVPixelBufferRelease(item.buffer);
    }
    _pending.clear();
    CVPixelBufferRelease(_shown);
    _shown = nullptr;
    std::vector<float>().swap(_ring);
    if (_audioFormat != nullptr) {
        CFRelease(_audioFormat);
        _audioFormat = nullptr;
    }
    _videoInput = nil;
    _videoAdaptor = nil;
    _audioInput = nil;
    _writer = nil;
    releaseCopyPool();
    if (_activity != nil) {
        [[NSProcessInfo processInfo] endActivity:_activity];
        _activity = nil;
    }
    if (wasOpen) {
        dispatch_group_leave(_done);
    }
}

#pragma mark Screenshot

- (void)screenshotWithId:(NSString*)identifier path:(NSString*)path jpeg:(bool)jpeg
{
    CVPixelBufferRef picture = [self copyLatestPicture];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString* error = picture == nullptr ? @"No picture has arrived from your PC yet." : nil;
        if (picture != nullptr) {
            error = [AntcloudRecorder writePicture:picture toPath:path jpeg:jpeg];
            CVPixelBufferRelease(picture);
        }

        MacRecorder::Reporter reporter = s_Reporter.load(std::memory_order_acquire);
        if (reporter != nullptr) {
            QJsonObject message;
            message.insert("type", "screenshot");
            message.insert("id", QString::fromNSString(identifier));
            message.insert("ok", error == nil);
            if (error == nil) {
                message.insert("path", QString::fromNSString(path));
            }
            else {
                message.insert("error", QString::fromNSString(error));
            }
            reporter(message);
        }
    });
}

+ (NSString*)writePicture:(CVPixelBufferRef)picture toPath:(NSString*)path jpeg:(bool)jpeg
{
    @autoreleasepool {
        CIImage* image = [CIImage imageWithCVPixelBuffer:picture
                                                 options:@{ kCIImageToneMapHDRtoSDR: @YES }];
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CIContext* context = [CIContext context];
        CGImageRef rendered = [context createCGImage:image fromRect:image.extent format:kCIFormatRGBA8 colorSpace:srgb];
        CGColorSpaceRelease(srgb);
        if (rendered == nullptr) {
            return @"The picture could not be read.";
        }

        [[NSFileManager defaultManager] createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                  withIntermediateDirectories:YES attributes:nil error:nil];
        CGImageDestinationRef file = CGImageDestinationCreateWithURL(
            (__bridge CFURLRef)[NSURL fileURLWithPath:path],
            jpeg ? CFSTR("public.jpeg") : CFSTR("public.png"), 1, nullptr);
        bool saved = false;
        if (file != nullptr) {
            CGImageDestinationAddImage(file, rendered, (__bridge CFDictionaryRef)@{
                (__bridge NSString*)kCGImageDestinationLossyCompressionQuality: @0.9,
            });
            saved = CGImageDestinationFinalize(file);
            CFRelease(file);
        }
        CGImageRelease(rendered);
        return saved ? nil : @"The screenshot could not be saved.";
    }
}

#pragma mark Vega look

// Renders a picture to JPEG the same way screenshots do, so HDR streams come
// out with their real colours in SDR.
+ (NSData*)jpegDataForPicture:(CVPixelBufferRef)picture
                     maxWidth:(int)maxWidth
                      quality:(double)quality
                        width:(int*)outWidth
                       height:(int*)outHeight
                        error:(QString*)outError
{
    @autoreleasepool {
        CIImage* image = [CIImage imageWithCVPixelBuffer:picture
                                                 options:@{ kCIImageToneMapHDRtoSDR: @YES }];
        if (image == nil) {
            *outError = QStringLiteral("The picture could not be read.");
            return nil;
        }
        // Shrink before rendering: a 4K frame at 1920 wide needs little memory.
        if (maxWidth > 0 && image.extent.size.width > maxWidth) {
            const CGFloat scale = (CGFloat)maxWidth / image.extent.size.width;
            image = [image imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
        }
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CIContext* context = [CIContext context];
        CGImageRef rendered = [context createCGImage:image fromRect:image.extent format:kCIFormatRGBA8 colorSpace:srgb];
        CGColorSpaceRelease(srgb);
        if (rendered == nullptr) {
            *outError = QStringLiteral("The picture could not be read.");
            return nil;
        }

        NSMutableData* data = [NSMutableData data];
        CGImageDestinationRef destination = CGImageDestinationCreateWithData(
            (__bridge CFMutableDataRef)data, CFSTR("public.jpeg"), 1, nullptr);
        if (destination == nullptr) {
            CGImageRelease(rendered);
            *outError = QStringLiteral("The picture could not be encoded.");
            return nil;
        }
        CGImageDestinationAddImage(destination, rendered, (__bridge CFDictionaryRef)@{
            (__bridge NSString*)kCGImageDestinationLossyCompressionQuality: @(std::clamp(quality, 0.0, 1.0)),
        });
        const bool saved = CGImageDestinationFinalize(destination);
        CFRelease(destination);
        if (outWidth != nullptr) {
            *outWidth = (int)CGImageGetWidth(rendered);
        }
        if (outHeight != nullptr) {
            *outHeight = (int)CGImageGetHeight(rendered);
        }
        CGImageRelease(rendered);
        if (!saved) {
            *outError = QStringLiteral("The picture could not be encoded.");
            return nil;
        }
        return data;
    }
}

- (void)attemptLookWithMaxWidth:(int)maxWidth
                        quality:(double)quality
                       deadline:(double)deadline
                     completion:(MacRecorder::LookCallback)completion
{
    double arrivedAt = 0;
    CVPixelBufferRef picture = [self copyLatestPictureAt:&arrivedAt];
    if (picture != nullptr) {
        QString base64;
        int width = 0, height = 0;
        QString error;
        NSData* jpeg = [AntcloudRecorder jpegDataForPicture:picture
                                                   maxWidth:maxWidth
                                                    quality:quality
                                                      width:&width
                                                     height:&height
                                                      error:&error];
        CVPixelBufferRelease(picture);
        int64_t ageMs = 0;
        if (jpeg != nil) {
            const QByteArray bytes((const char*)jpeg.bytes, (int)jpeg.length);
            base64 = QString::fromLatin1(bytes.toBase64());
            ageMs = (int64_t)llround(std::max(0.0, nowSeconds() - arrivedAt) * 1000.0);
        }
        completion(base64, width, height, ageMs, error);
        return;
    }

    const double now = nowSeconds();
    if (now >= deadline) {
        completion(QString(), 0, 0, 0, QStringLiteral("No picture has arrived from your PC yet."));
        return;
    }
    // Poll on the queue instead of sleeping on it, so recording keeps going.
    const double wait = std::min(0.05, deadline - now);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), _queue, ^{
        [self attemptLookWithMaxWidth:maxWidth quality:quality deadline:deadline completion:completion];
    });
}

- (void)lookWithMaxWidth:(int)maxWidth quality:(double)quality completion:(MacRecorder::LookCallback)completion
{
    const double deadline = nowSeconds() + 3.0;
    [self attemptLookWithMaxWidth:maxWidth quality:quality deadline:deadline completion:completion];
}

@end

#pragma mark Public functions

void MacRecorder::setReporter(Reporter reporter)
{
    s_Reporter.store(reporter, std::memory_order_release);
}

void MacRecorder::start(const Options& options)
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    Options safe = options;
    safe.fps = std::clamp(safe.fps, 1, 240);
    safe.bitrateKbps = std::clamp(safe.bitrateKbps, 1000, 200000);
    dispatch_async(recorder->_queue, ^{ [recorder startWithOptions:safe]; });
}

void MacRecorder::pause()
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    dispatch_async(recorder->_queue, ^{ [recorder pause]; });
}

void MacRecorder::resume()
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    dispatch_async(recorder->_queue, ^{ [recorder resume]; });
}

void MacRecorder::stop()
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    dispatch_async(recorder->_queue, ^{ [recorder stop]; });
}

void MacRecorder::screenshot(const QString& id, const QString& path, bool jpeg)
{
    [[AntcloudRecorder shared] screenshotWithId:id.toNSString() path:path.toNSString() jpeg:jpeg];
}

void MacRecorder::look(int maxWidth, double quality, LookCallback completion)
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    const int width = maxWidth > 0 ? std::clamp(maxWidth, 16, 8192) : 1920;
    const double q = std::isfinite(quality) ? std::clamp(quality, 0.0, 1.0) : 0.9;
    dispatch_async(recorder->_queue, ^{
        [recorder lookWithMaxWidth:width quality:q completion:completion];
    });
}

bool MacRecorder::isActive()
{
    return s_Active.load(std::memory_order_acquire);
}

bool MacRecorder::isBusy()
{
    return s_Busy.load(std::memory_order_acquire);
}

void MacRecorder::finish(int timeoutMs)
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    dispatch_sync(recorder->_queue, ^{
        if ([recorder isOpen]) {
            [recorder stop];
        }
    });
    dispatch_group_wait(recorder->_done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeoutMs * NSEC_PER_MSEC));

    // Let the last report leave the queue.
    dispatch_sync(recorder->_queue, ^{});
}

void MacRecorder::submitVideo(CVPixelBufferRef picture, int64_t hostTimeMs, ColorSpace colorSpace, bool hdr)
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    tagColors(picture, colorSpace, hdr);

    CVPixelBufferRetain(picture);
    const double receivedAt = nowSeconds();
    os_unfair_lock_lock(&recorder->_latestLock);
    CVPixelBufferRef old = recorder->_latest;
    AVFrame* oldFrame = recorder->_latestFrame;
    recorder->_latest = picture;
    recorder->_latestFrame = nullptr;
    recorder->_latestAt = receivedAt;
    recorder->_latestColorSpace = colorSpace;
    recorder->_latestHdr = hdr;
    os_unfair_lock_unlock(&recorder->_latestLock);
    CVPixelBufferRelease(old);
    av_frame_free(&oldFrame);

    if (isActive()) {
        const int64_t bytes = (int64_t)CVPixelBufferGetDataSize(picture);
        if (s_WaitingBytes.load(std::memory_order_relaxed) + bytes > kMaxWaitingBytes) {
            s_Refused.fetch_add(1, std::memory_order_relaxed);
            return;
        }
        s_WaitingBytes.fetch_add(bytes, std::memory_order_relaxed);

        const double arrival = nowSeconds();
        CVPixelBufferRetain(picture);
        dispatch_async(recorder->_queue, ^{
            s_WaitingBytes.fetch_sub(bytes, std::memory_order_relaxed);
            [recorder addPicture:picture hostTime:hostTimeMs arrival:arrival];
        });
    }
}

void MacRecorder::submitSoftwareVideo(const AVFrame* frame, int64_t hostTimeMs, ColorSpace colorSpace, bool hdr, bool fullRange)
{
    if (isActive()) {
        // The decoder's thread has no pool of its own.
        @autoreleasepool {
            CVPixelBufferRef picture = copySoftwarePicture(frame, fullRange);
            if (picture != nullptr) {
                submitVideo(picture, hostTimeMs, colorSpace, hdr);
                CVPixelBufferRelease(picture);
            }
        }
        return;
    }

    // Holding on to the frame costs nothing. It is copied if someone asks for it.
    AVFrame* latest = av_frame_clone(frame);
    if (latest == nullptr) {
        return;
    }
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    const double receivedAt = nowSeconds();
    os_unfair_lock_lock(&recorder->_latestLock);
    CVPixelBufferRef old = recorder->_latest;
    AVFrame* oldFrame = recorder->_latestFrame;
    recorder->_latest = nullptr;
    recorder->_latestFrame = latest;
    recorder->_latestAt = receivedAt;
    recorder->_latestColorSpace = colorSpace;
    recorder->_latestHdr = hdr;
    recorder->_latestFullRange = fullRange;
    os_unfair_lock_unlock(&recorder->_latestLock);
    CVPixelBufferRelease(old);
    av_frame_free(&oldFrame);
}

void MacRecorder::submitAudio(const void* samples, int frames, int channels, bool isFloat)
{
    if (!isActive() || frames <= 0 || channels <= 0) {
        return;
    }

    const double arrival = nowSeconds();
    auto stereo = std::make_shared<std::vector<float>>((size_t)frames * 2);
    auto value = [&](int frame, int channel) -> float {
        const size_t at = (size_t)frame * channels + channel;
        return isFloat ? ((const float*)samples)[at] : ((const short*)samples)[at] / 32768.0f;
    };
    for (int i = 0; i < frames; i++) {
        float left = value(i, 0);
        float right = channels > 1 ? value(i, 1) : left;
        if (channels >= 6) {
            // Order: front left, front right, centre, bass, then the surround pairs.
            const float centre = value(i, 2) * 0.707f;
            float sideLeft = 0, sideRight = 0;
            for (int c = 4; c + 1 < channels; c += 2) {
                sideLeft += value(i, c) * 0.5f;
                sideRight += value(i, c + 1) * 0.5f;
            }
            left = (left + centre + sideLeft) * 0.6f;
            right = (right + centre + sideRight) * 0.6f;
        }
        (*stereo)[(size_t)i * 2] = left;
        (*stereo)[(size_t)i * 2 + 1] = right;
    }

    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    dispatch_async(recorder->_queue, ^{
        if ([recorder isRunning] && recorder->_options.systemAudio) {
            const double end = [recorder timelineAt:arrival] + (double)frames / kSampleRate;
            [recorder addSound:stereo->data() frames:frames cursor:&recorder->_streamCursor endsAt:end];
        }
    });
}

void MacRecorder::forgetPicture()
{
    AntcloudRecorder* recorder = [AntcloudRecorder shared];
    os_unfair_lock_lock(&recorder->_latestLock);
    CVPixelBufferRef old = recorder->_latest;
    AVFrame* oldFrame = recorder->_latestFrame;
    recorder->_latest = nullptr;
    recorder->_latestFrame = nullptr;
    recorder->_latestAt = 0;
    os_unfair_lock_unlock(&recorder->_latestLock);
    CVPixelBufferRelease(old);
    av_frame_free(&oldFrame);
}

void MacRecorder::releasePicture()
{
    forgetPicture();
    releaseCopyPool();
}
