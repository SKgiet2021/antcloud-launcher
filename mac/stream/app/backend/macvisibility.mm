#include "macvisibility.h"

#import <Cocoa/Cocoa.h>
#include <dispatch/dispatch.h>
#include <objc/runtime.h>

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
