#pragma once

#include <QJsonObject>
#include <QString>

#include <cstdint>
#include <functional>

typedef struct __CVBuffer* CVPixelBufferRef;
struct AVFrame;

// Records the stream to an MP4 file from the pictures and sound this process
// has already decoded. Nothing on the screen is captured, so macOS needs no
// Screen Recording permission and overlays never end up in the video.
//
// All functions are safe to call from any thread.
class MacRecorder
{
public:
    struct Options
    {
        QString path;
        int fps = 60;
        int bitrateKbps = 20000;
        bool hardware = true;
        bool systemAudio = true;
        bool mic = false;
    };

    enum class ColorSpace
    {
        Rec601,
        Rec709,
        Rec2020
    };

    // Receives {"type":"recording",...} and {"type":"screenshot",...} messages
    // on a background thread.
    typedef void (*Reporter)(const QJsonObject& message);
    static void setReporter(Reporter reporter);

    static void start(const Options& options);
    static void pause();
    static void resume();
    static void stop();
    static void screenshot(const QString& id, const QString& path, bool jpeg);

    // Takes the newest picture as a JPEG for Vega, on the recorder's queue.
    // Waits up to 3 seconds for a picture to arrive. The completion always
    // runs on a background queue, never on the caller's thread.
    typedef std::function<void(const QString& jpegBase64, int width, int height,
                               int64_t ageMs, const QString& error)> LookCallback;
    static void look(int maxWidth, double quality, LookCallback completion);

    // Drops the newest picture, because it is from before the pictures stopped.
    static void forgetPicture();

    // True from start() until the video has been handed to the file writer.
    static bool isActive();

    // True while a recording is starting, running, paused or still finishing.
    static bool isBusy();

    // Stops a running recording and waits until its file is complete.
    static void finish(int timeoutMs);

    // hostTimeMs is when the cloud PC captured the picture. It gives the video
    // even motion when the network delivers pictures in bursts.
    static void submitVideo(CVPixelBufferRef picture, int64_t hostTimeMs,
                            ColorSpace colorSpace, bool hdr);

    // The same for a picture that the processor decoded into ordinary memory. It
    // is copied only when a recording or a screenshot needs it.
    static void submitSoftwareVideo(const AVFrame* frame, int64_t hostTimeMs,
                                    ColorSpace colorSpace, bool hdr, bool fullRange);

    // Interleaved samples at 48 kHz. Must be called before they are played.
    static void submitAudio(const void* samples, int frames, int channels, bool isFloat);

    // Forgets the last picture when the stream ends.
    static void releasePicture();
};
