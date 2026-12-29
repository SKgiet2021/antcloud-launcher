#pragma once

#include <QString>

#include <Limelight.h>
#include <cstdint>

// Instant replay for the Mac stream: keeps the last chosen seconds of the
// already encoded video and the stream's decoded sound in a memory ring, and
// writes them to an MP4 in the background when the shortcut is pressed.
//
// All functions are safe to call from any thread. Nothing is captured while
// instant replay is off, and no keyframe requests are made then either.
class MacReplay
{
public:
    static void configure(bool enabled, int seconds, const QString& folder);
    static void setVisible(bool visible);
    static void submitVideo(PDECODE_UNIT du, int videoFormat);
    static void submitAudio(const void* samples, int frames, int channels, bool isFloat);
    static bool needsAudio();

    // Called from the stream loop. Returns true when the loop should ask the
    // host for a keyframe now. Only active while instant replay is on and the
    // stream is visible.
    static bool wantsTick();
    static bool tick(uint64_t nowMs);

    static void save();
    static bool isSaving();

    // Stops accepting saves and waits (up to timeoutMs) for one in progress.
    static void finish(int timeoutMs);
    static void reset();
};
