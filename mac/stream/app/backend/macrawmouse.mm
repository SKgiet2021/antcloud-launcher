#include "macrawmouse.h"

#import <Foundation/Foundation.h>
#import <GameController/GameController.h>

#include <chrono>

namespace {

using Clock = std::chrono::steady_clock;

// Everything here belongs to the main thread
std::function<void(int, int)> s_Moved;
id s_Observer;
id s_GoneObserver;
bool s_Seen;
Clock::time_point s_LastMove;
float s_RestX, s_RestY;
int s_HeldX, s_HeldY, s_HeldCount;

// A mouse reports at least every 8 ms while it moves
constexpr auto k_StillMoving = std::chrono::milliseconds(100);
// So many pointer movements without a raw one can't come from a mouse
constexpr int k_SurelyTrackpad = 3;

void forgetMouse()
{
    s_Seen = false;
    s_RestX = s_RestY = 0;
    s_HeldX = s_HeldY = s_HeldCount = 0;
}

void listenTo(GCMouse* mouse)
{
    mouse.mouseInput.mouseMovedHandler = ^(GCMouseInput*, float deltaX, float deltaY) {
        s_Seen = true;
        s_LastMove = Clock::now();
        s_HeldX = s_HeldY = s_HeldCount = 0;

        // Up is positive here, and down in the stream
        s_RestX += deltaX;
        s_RestY -= deltaY;
        int dx = (int)s_RestX;
        int dy = (int)s_RestY;
        s_RestX -= dx;
        s_RestY -= dy;

        if (s_Moved && (dx != 0 || dy != 0)) {
            s_Moved(dx, dy);
        }
    };
}

}

void macStartRawMouse(std::function<void(int, int)> moved)
{
    macStopRawMouse();
    s_Moved = std::move(moved);

    s_Observer = [[NSNotificationCenter.defaultCenter addObserverForName:GCMouseDidConnectNotification
                                                                 object:nil
                                                                  queue:NSOperationQueue.mainQueue
                                                             usingBlock:^(NSNotification* note) {
        listenTo((GCMouse*)note.object);
    }] retain];
    // Without a mouse the trackpad's movements are all there is
    s_GoneObserver = [[NSNotificationCenter.defaultCenter addObserverForName:GCMouseDidDisconnectNotification
                                                                      object:nil
                                                                       queue:NSOperationQueue.mainQueue
                                                                  usingBlock:^(NSNotification* note) {
        for (GCMouse* mouse in GCMouse.mice) {
            if (mouse != note.object) {
                return;
            }
        }
        forgetMouse();
    }] retain];
    for (GCMouse* mouse in GCMouse.mice) {
        listenTo(mouse);
    }
}

void macStopRawMouse()
{
    if (s_Observer) {
        [NSNotificationCenter.defaultCenter removeObserver:s_Observer];
        [s_Observer release];
        s_Observer = nil;
        [NSNotificationCenter.defaultCenter removeObserver:s_GoneObserver];
        [s_GoneObserver release];
        s_GoneObserver = nil;
        for (GCMouse* mouse in GCMouse.mice) {
            mouse.mouseInput.mouseMovedHandler = nil;
        }
    }
    s_Moved = nullptr;
    forgetMouse();
}

bool macIsPointerMovementOnly(int* dx, int* dy)
{
    if (!s_Seen) {
        return true;
    }
    if (Clock::now() - s_LastMove < k_StillMoving) {
        return false;
    }

    // The pointer's report of a movement can come just before the mouse's own
    if (s_HeldCount < k_SurelyTrackpad) {
        s_HeldX += *dx;
        s_HeldY += *dy;
        if (++s_HeldCount < k_SurelyTrackpad) {
            return false;
        }
        *dx = s_HeldX;
        *dy = s_HeldY;
    }
    return true;
}
