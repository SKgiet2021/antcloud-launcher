#include "macvisibility.h"
#include "seconddisplay.h"

#import <Cocoa/Cocoa.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>
#include <objc/runtime.h>
#include <unistd.h>

static bool s_Hidden = false;

static void applyAppVisibility(void* context)
{
    const bool visible = *static_cast<bool*>(context);
    NSApplication* app = [NSApplication sharedApplication];

    if (visible && !s_Hidden) {
        // Already there. Don't pull it in front of what the user does now.
        return;
    }

    static bool observing = false;
    if (!observing) {
        observing = true;
        NSNotificationCenter* center = [NSNotificationCenter defaultCenter];

        // Without a Dock icon and a place in Command-Tab nobody can bring the
        // hidden stream back by accident. Leaving full screen takes a moment, so
        // this waits until the app is really hidden.
        [center addObserverForName:NSApplicationDidHideNotification object:app queue:nil
                        usingBlock:^(NSNotification*) {
                            if (s_Hidden) {
                                [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
                            }
                        }];

        // "Show All" in any app's menu brings back every hidden app. Nothing is
        // decoded for a hidden stream, so it would show a frozen picture.
        [center addObserverForName:NSApplicationDidUnhideNotification object:app queue:nil
                        usingBlock:^(NSNotification*) {
                            if (s_Hidden) {
                                [app hide:nil];
                            }
                        }];

        // SDL raises its window above everything when the Space goes away while
        // hidden. In a new Space that would cover notifications and the volume.
        [center addObserverForName:NSWindowDidEnterFullScreenNotification object:nil queue:nil
                        usingBlock:^(NSNotification* note) {
                            [(NSWindow*)[note object] setLevel:NSNormalWindowLevel];
                        }];
    }
    s_Hidden = !visible;

    if (visible) {
        // Unhide first; activating then brings the stream window back in front.
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app unhide:nil];
        [app activateIgnoringOtherApps:YES];
    }
    else {
        // A window that opens while the app is hidden shows up all the same, and
        // hiding once more does nothing. The observer above hides it as well.
        if ([app isHidden]) {
            for (NSWindow* window in [app windows]) {
                if ([window isVisible]) {
                    [app unhideWithoutActivation];
                    break;
                }
            }
        }

        // Hiding the application keeps the stream, audio session and process
        // running while removing the window immediately.
        [app hide:nil];

        if (![app isRunning]) {
            // Still starting: keep even the Dock icon from showing up.
            [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        }
    }
}

static IMP s_FailedToExitFullScreen = nullptr;

static void failedToExitFullScreen(id listener, SEL selector, NSWindow* window)
{
    if ([window styleMask] & NSWindowStyleMaskFullScreen) {
        ((void (*)(id, SEL, NSWindow*))s_FailedToExitFullScreen)(listener, selector, window);
    }
}

void macFixFullScreenExit(void* nsWindow)
{
    // While another Space is in front, macOS takes the window out of full screen
    // at once, without its animation. It reports that as a failure first and as
    // done right after. SDL 2 believes the first, toggles once more and so goes
    // back into full screen. SDL 3 waits for the second, and so does this.
    if (s_FailedToExitFullScreen != nullptr) {
        return;
    }
    Method method = class_getInstanceMethod([(id)[(NSWindow*)nsWindow delegate] class],
                                            @selector(windowDidFailToExitFullScreen:));
    if (method != nullptr) {
        s_FailedToExitFullScreen = method_setImplementation(method, (IMP)failedToExitFullScreen);
    }
}

void macYieldToLauncher()
{
    [[NSApplication sharedApplication] yieldActivationToApplicationWithBundleIdentifier:@"com.antcloud-clone.app"];
}

void macPassVegaShortcut()
{
    if (SecondDisplay::isEnabled()) {
        return;
    }
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:@"com.antcloud-clone.vega-shortcut"
                                                                   object:nil
                                                                 userInfo:nil
                                                       deliverImmediately:YES];
}

bool macAcceptSystemQuit()
{
    NSAppleEventManager* events = [NSAppleEventManager sharedAppleEventManager];
    if ([[events currentAppleEvent] attributeDescriptorForKeyword:kAEQuitReason] == nil) {
        return false;
    }

    // Qt answers every request to quit with "cancelled" and leaves a moment
    // later. macOS would stop the logout because of that answer. Without one it
    // waits until this app is gone.
    [events suspendCurrentAppleEvent];
    return true;
}

void macKeepStreamRunning(bool on)
{
    static id<NSObject> activity = nil;
    NSProcessInfo* process = [NSProcessInfo processInfo];

    if (on && activity == nil) {
        activity = [[process beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                                               reason:@"Your cloud PC is streaming"] retain];
    }
    else if (!on && activity != nil) {
        [process endActivity:activity];
        [activity release];
        activity = nil;
    }
}

void macGuardShortcuts(bool (*streamHasKeyboard)())
{
    static id monitor = nil;

    if (monitor != nil) {
        [NSEvent removeMonitor:monitor];
        [monitor release];
        monitor = nil;
    }
    if (streamHasKeyboard != nullptr) {
        // SDL has already seen the key when this runs, so the stream gets it.
        monitor = [[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent* event) {
            const bool command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
            return command && streamHasKeyboard() ? nil : event;
        }] retain];
    }
}

void macSetAppVisible(bool visible)
{
    if ([NSThread isMainThread]) {
        applyAppVisibility(&visible);
    }
    else {
        // AppKit must only be touched on the main thread.
        dispatch_sync_f(dispatch_get_main_queue(), &visible, applyAppVisibility);
    }
}

bool macSecondDisplayTargetDisplay(int* outX, int* outY)
{
    uint32_t count = 0;
    if (CGGetActiveDisplayList(0, nullptr, &count) != kCGErrorSuccess || count == 0) {
        return false;
    }
    if (count > 16) {
        count = 16;
    }
    CGDirectDisplayID displays[16];
    if (CGGetActiveDisplayList(count, displays, &count) != kCGErrorSuccess || count == 0) {
        return false;
    }

    const CGDirectDisplayID mainDisplay = CGMainDisplayID();
    CGDirectDisplayID target = 0;

    if (count == 1) {
        target = displays[0];
    }
    else {
        // The main stream is another instance of this same app bundle.
        CGDirectDisplayID streamDisplay = 0;
        NSArray<NSRunningApplication*>* apps =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:[[NSBundle mainBundle] bundleIdentifier]];
        const pid_t self = getpid();
        CFArrayRef windowInfo = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
        if (windowInfo != nullptr) {
            NSArray* windows = (NSArray*)windowInfo;
            CGFloat bestArea = 0.0;
            CGRect bestFrame = CGRectNull;
            for (NSRunningApplication* app in apps) {
                if (app.processIdentifier == self || app.isTerminated) {
                    continue;
                }
                for (NSDictionary* window in windows) {
                    NSNumber* owner = window[(id)kCGWindowOwnerPID];
                    NSNumber* layer = window[(id)kCGWindowLayer];
                    NSNumber* alpha = window[(id)kCGWindowAlpha];
                    if (owner.intValue != app.processIdentifier || layer.intValue != 0 ||
                            alpha.doubleValue <= 0.0) {
                        continue;
                    }
                    CGRect frame = CGRectZero;
                    if (!CGRectMakeWithDictionaryRepresentation(
                                (CFDictionaryRef)window[(id)kCGWindowBounds], &frame)) {
                        continue;
                    }
                    if (frame.size.width <= 300.0 || frame.size.height <= 200.0) {
                        continue;
                    }
                    const CGFloat area = frame.size.width * frame.size.height;
                    if (area > bestArea) {
                        bestArea = area;
                        bestFrame = frame;
                    }
                }
            }
            CFRelease(windowInfo);

            if (bestArea > 0.0) {
                CGFloat bestShared = 0.0;
                for (uint32_t i = 0; i < count; i++) {
                    const CGRect bounds = CGDisplayBounds(displays[i]);
                    const CGRect both = CGRectIntersection(bounds, bestFrame);
                    const CGFloat shared = CGRectIsNull(both) ? 0.0 : both.size.width * both.size.height;
                    if (shared > bestShared) {
                        bestShared = shared;
                        streamDisplay = displays[i];
                    }
                }
            }
        }

        if (streamDisplay == mainDisplay) {
            for (uint32_t i = 0; i < count && target == 0; i++) {
                if (displays[i] != mainDisplay) {
                    target = displays[i];
                }
            }
        }
        else if (streamDisplay != 0) {
            target = mainDisplay;
        }
        else {
            // A full-screen main stream lives in its own Space and is not in the
            // window list: take a display that is not the main one.
            for (uint32_t i = 0; i < count && target == 0; i++) {
                if (displays[i] != mainDisplay) {
                    target = displays[i];
                }
            }
        }
        if (target == 0) {
            target = mainDisplay;
        }
    }

    const CGPoint origin = CGDisplayBounds(target).origin;
    if (outX != nullptr) {
        *outX = (int)origin.x;
    }
    if (outY != nullptr) {
        *outY = (int)origin.y;
    }
    return true;
}
