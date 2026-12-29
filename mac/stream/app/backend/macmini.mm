#include "macmini.h"

#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>

namespace {

const CGFloat kMinWidth = 240.0;
const CGFloat kDefaultWidth = 480.0;
const CGFloat kMargin = 16.0;
const CGFloat kEdge = 8.0;
NSString* const kFrameKey = @"miniStreamFrame";

enum {
    HandleNone = 0,
    HandleLeft = 1 << 0,
    HandleRight = 1 << 1,
    HandleBottom = 1 << 2,
    HandleTop = 1 << 3,
    HandleMove = 1 << 4,
};

// The small window belongs to SDL; it lives until SDL_DestroyWindow().
NSWindow* s_Window = nil;
bool s_Applied = false;
// AppKit tells only the window's delegate, which is SDL's, when a full screen change failed.
// It takes about a second, so stop waiting after this many.
const NSTimeInterval kFullScreenWait = 4.0;
bool s_PendingEnter = false;
CGFloat s_Aspect = 16.0 / 9.0;

NSInteger s_SavedLevel = NSNormalWindowLevel;
NSWindowCollectionBehavior s_SavedBehavior = NSWindowCollectionBehaviorDefault;
NSWindowStyleMask s_SavedStyle = NSWindowStyleMaskTitled;
BOOL s_SavedMovableByWindowBackground = NO;
NSString* s_SavedTitle = nil;
BOOL s_SavedTitlebarAppearsTransparent = NO;
NSWindowTitleVisibility s_SavedTitleVisibility = NSWindowTitleVisible;
NSTitlebarSeparatorStyle s_SavedSeparatorStyle = NSTitlebarSeparatorStyleAutomatic;
BOOL s_SavedCloseHidden = NO;
BOOL s_SavedMiniHidden = NO;
BOOL s_SavedZoomHidden = NO;
NSRect s_SavedFrame = NSZeroRect;

void (*s_DoubleClickCallback)() = nullptr;
void (*s_PendingEnteredCallback)(bool) = nullptr;
void (*s_FullScreenCallback)(bool) = nullptr;
id s_Monitor = nil;
id s_ScreenObserver = nil;
id s_PendingExitObserver = nil;
NSTimer* s_PendingFailTimer = nil;
id s_FullScreenObserver = nil;
NSTimer* s_FullScreenFailTimer = nil;

NSWindow* s_PendingWindow = nil;
int s_PendingWidth = 0;
int s_PendingHeight = 0;
void (*s_PendingDoubleClick)() = nullptr;

int s_DragMode = HandleNone;
NSRect s_DragStartFrame = NSZeroRect;
NSPoint s_DragStartMouse = NSZeroPoint;

// While the stream is small, another app has the keyboard. This one shortcut still has to
// reach the stream, or it could shrink it but not bring it back.
EventHotKeyRef s_HotKey = nullptr;
EventHandlerRef s_HotKeyHandler = nullptr;
bool s_HotKeyDown = false;
bool s_HotKeyHeldBefore = false;
NSTimeInterval s_HotKeySince = 0;

const EventHotKeyID kHotKeyId = {'ACms', 1};

OSStatus hotKeyEvent(EventHandlerCallRef, EventRef event, void*)
{
    EventHotKeyID pressed = {};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr,
                          sizeof(pressed), nullptr, &pressed) != noErr ||
            pressed.signature != kHotKeyId.signature || pressed.id != kHotKeyId.id) {
        return eventNotHandledErr;
    }
    if (GetEventKind(event) == kEventHotKeyPressed) {
        // The press that made the stream small may still be held and repeat.
        if (s_HotKeyHeldBefore &&
                CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,
                                                       kCGEventKeyUp) >
                    [[NSProcessInfo processInfo] systemUptime] - s_HotKeySince) {
            return noErr;
        }
        s_HotKeyHeldBefore = false;
        s_HotKeyDown = true;
    }
    else if (s_HotKeyDown) {
        // Act on release: a key still held would repeat into the big stream.
        s_HotKeyDown = false;
        if (s_DoubleClickCallback != nullptr) {
            s_DoubleClickCallback();
        }
    }
    return noErr;
}

void installHotKey()
{
    if (s_HotKey != nullptr) {
        return;
    }
    if (s_HotKeyHandler == nullptr) {
        const EventTypeSpec types[] = {
            {kEventClassKeyboard, kEventHotKeyPressed},
            {kEventClassKeyboard, kEventHotKeyReleased},
        };
        InstallApplicationEventHandler(&hotKeyEvent, 2, types, nullptr, &s_HotKeyHandler);
    }
    s_HotKeyDown = false;
    s_HotKeyHeldBefore = CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, kVK_ANSI_P);
    s_HotKeySince = [[NSProcessInfo processInfo] systemUptime];
    if (RegisterEventHotKey(kVK_ANSI_P, controlKey | optionKey | shiftKey, kHotKeyId,
                            GetApplicationEventTarget(), 0, &s_HotKey) != noErr) {
        s_HotKey = nullptr;
        NSLog(@"Small stream: another app uses its shortcut");
    }
}

void removeHotKey()
{
    if (s_HotKey != nullptr) {
        UnregisterEventHotKey(s_HotKey);
        s_HotKey = nullptr;
    }
    s_HotKeyDown = false;
}

NSRect safeVisibleRect(NSScreen* screen)
{
    if (screen == nil) {
        return NSZeroRect;
    }

    NSRect visible = screen.visibleFrame;
    if (@available(macOS 12.0, *)) {
        // Keep clear of a camera notch and rounded corners too.
        NSEdgeInsets insets = screen.safeAreaInsets;
        NSRect frame = screen.frame;
        CGFloat minX = MAX(NSMinX(visible), NSMinX(frame) + insets.left);
        CGFloat maxX = MIN(NSMaxX(visible), NSMaxX(frame) - insets.right);
        CGFloat minY = MAX(NSMinY(visible), NSMinY(frame) + insets.bottom);
        CGFloat maxY = MIN(NSMaxY(visible), NSMaxY(frame) - insets.top);
        if (maxX > minX && maxY > minY) {
            visible = NSMakeRect(minX, minY, maxX - minX, maxY - minY);
        }
    }
    return visible;
}

NSScreen* screenForFrame(NSRect frame, NSWindow* window)
{
    NSScreen* best = nil;
    CGFloat bestArea = 0.0;
    for (NSScreen* screen in NSScreen.screens) {
        NSRect intersection = NSIntersectionRect(frame, screen.frame);
        CGFloat area = intersection.size.width * intersection.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = screen;
        }
    }
    if (best != nil) {
        return best;
    }
    return window.screen ?: NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

NSScreen* screenContainingPoint(NSPoint point)
{
    for (NSScreen* screen in NSScreen.screens) {
        if (NSPointInRect(point, screen.frame)) {
            return screen;
        }
    }
    return NSScreen.mainScreen ?: NSScreen.screens.firstObject;
}

void saveMiniFrame(NSWindow* window)
{
    if (window == nil) {
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:NSStringFromRect(window.frame) forKey:kFrameKey];
}

BOOL readStoredFrame(NSRect* out)
{
    NSString* text = [[NSUserDefaults standardUserDefaults] stringForKey:kFrameKey];
    if (text.length == 0) {
        return NO;
    }
    NSRect frame = NSRectFromString(text);
    if (frame.size.width <= 0.0 || frame.size.height <= 0.0) {
        return NO;
    }
    *out = frame;
    return YES;
}

NSRect defaultMiniFrame(NSWindow* window, CGFloat aspect)
{
    NSScreen* screen = window.screen ?: NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSRect safe = safeVisibleRect(screen);
    if (safe.size.width <= 0.0 || safe.size.height <= 0.0) {
        return window.frame;
    }

    CGFloat width = MIN(kDefaultWidth, safe.size.width * 0.40);
    width = MAX(width, MIN(kMinWidth, safe.size.width));
    CGFloat height = width / aspect;
    CGFloat maxHeight = safe.size.height * 0.60;
    if (height > maxHeight) {
        height = maxHeight;
        width = height * aspect;
    }
    width = round(width);
    height = round(height);
    return NSMakeRect(round(NSMaxX(safe) - kMargin - width),
                      round(NSMinY(safe) + kMargin),
                      width, height);
}

NSRect restoredMiniFrame(NSWindow* window, CGFloat aspect)
{
    NSRect saved;
    if (!readStoredFrame(&saved)) {
        return defaultMiniFrame(window, aspect);
    }

    // A frame from a display that is no longer here starts again in the corner.
    BOOL onScreen = NO;
    for (NSScreen* screen in NSScreen.screens) {
        NSRect intersection = NSIntersectionRect(saved, screen.frame);
        if (intersection.size.width >= 1.0 && intersection.size.height >= 1.0) {
            onScreen = YES;
            break;
        }
    }
    if (!onScreen) {
        return defaultMiniFrame(window, aspect);
    }

    NSScreen* screen = screenForFrame(saved, window);
    NSRect safe = safeVisibleRect(screen);
    if (safe.size.width <= 0.0 || safe.size.height <= 0.0) {
        return defaultMiniFrame(window, aspect);
    }

    CGFloat width = saved.size.width;
    if (width < kMinWidth) {
        width = kMinWidth;
    }
    CGFloat maxWidth = MIN(safe.size.width, safe.size.height * aspect);
    if (width > maxWidth) {
        width = maxWidth;
    }
    if (width < kMinWidth && maxWidth >= kMinWidth) {
        width = kMinWidth;
    }
    CGFloat height = width / aspect;
    if (height > safe.size.height) {
        height = safe.size.height;
        width = height * aspect;
    }
    width = round(width);
    height = round(height);

    CGFloat maxX = NSMaxX(safe) - width;
    CGFloat maxY = NSMaxY(safe) - height;
    CGFloat x = maxX < NSMinX(safe)
        ? NSMinX(safe)
        : MIN(MAX(saved.origin.x, NSMinX(safe)), maxX);
    CGFloat y = maxY < NSMinY(safe)
        ? NSMinY(safe)
        : MIN(MAX(saved.origin.y, NSMinY(safe)), maxY);
    return NSMakeRect(round(x), round(y), width, height);
}

NSRect clampFrame(NSRect frame, NSWindow* window, CGFloat aspect)
{
    NSScreen* screen = screenForFrame(frame, window);
    NSRect safe = safeVisibleRect(screen);
    if (safe.size.width <= 0.0 || safe.size.height <= 0.0) {
        return frame;
    }

    if (frame.size.width > safe.size.width || frame.size.height > safe.size.height) {
        CGFloat width = MIN(frame.size.width, MIN(safe.size.width, safe.size.height * aspect));
        width = MAX(width, MIN(kMinWidth, safe.size.width));
        frame.size.width = round(width);
        frame.size.height = round(width / aspect);
    }

    CGFloat maxX = NSMaxX(safe) - frame.size.width;
    CGFloat maxY = NSMaxY(safe) - frame.size.height;
    frame.origin.x = maxX < NSMinX(safe)
        ? NSMinX(safe)
        : MIN(MAX(frame.origin.x, NSMinX(safe)), maxX);
    frame.origin.y = maxY < NSMinY(safe)
        ? NSMinY(safe)
        : MIN(MAX(frame.origin.y, NSMinY(safe)), maxY);
    return frame;
}

NSRect moveFrame(NSRect frame, NSPoint pointer)
{
    NSScreen* screen = screenContainingPoint(pointer);
    NSRect safe = safeVisibleRect(screen);
    if (safe.size.width <= 0.0 || safe.size.height <= 0.0) {
        return frame;
    }

    // On a smaller display it shrinks to fit, about the point it is held at.
    const CGFloat width = MIN(frame.size.width, MIN(safe.size.width, safe.size.height * s_Aspect));
    if (width < frame.size.width) {
        const CGFloat part = width / frame.size.width;
        const CGFloat height = round(width / s_Aspect);
        frame.origin.x = pointer.x - (pointer.x - frame.origin.x) * part;
        frame.origin.y = pointer.y - (pointer.y - frame.origin.y) * part;
        frame.size = NSMakeSize(round(width), height);
    }

    CGFloat maxX = NSMaxX(safe) - frame.size.width;
    CGFloat maxY = NSMaxY(safe) - frame.size.height;
    frame.origin.x = maxX < NSMinX(safe)
        ? NSMinX(safe)
        : MIN(MAX(frame.origin.x, NSMinX(safe)), maxX);
    frame.origin.y = maxY < NSMinY(safe)
        ? NSMinY(safe)
        : MIN(MAX(frame.origin.y, NSMinY(safe)), maxY);
    return frame;
}

NSRect resizedFrame(NSRect start, int mode, CGFloat dx, CGFloat dy)
{
    NSScreen* screen = screenContainingPoint([NSEvent mouseLocation]);
    NSRect safe = safeVisibleRect(screen);
    if (safe.size.width <= 0.0 || safe.size.height <= 0.0) {
        return start;
    }

    const BOOL fromRight = (mode & HandleRight) != 0;
    const BOOL fromLeft = (mode & HandleLeft) != 0;
    const BOOL fromTop = (mode & HandleTop) != 0;
    const BOOL fromBottom = (mode & HandleBottom) != 0;
    CGFloat newWidth = start.size.width;
    CGFloat newHeight = start.size.height;

    if ((fromLeft || fromRight) && (fromTop || fromBottom)) {
        if (fabs(dx) >= fabs(dy) * s_Aspect) {
            newWidth = fromRight ? start.size.width + dx : start.size.width - dx;
            newHeight = newWidth / s_Aspect;
        }
        else {
            newHeight = fromTop ? start.size.height + dy : start.size.height - dy;
            newWidth = newHeight * s_Aspect;
        }
    }
    else if (fromLeft || fromRight) {
        newWidth = fromRight ? start.size.width + dx : start.size.width - dx;
        newHeight = newWidth / s_Aspect;
    }
    else {
        newHeight = fromTop ? start.size.height + dy : start.size.height - dy;
        newWidth = newHeight * s_Aspect;
    }

    CGFloat minWidth = MIN(kMinWidth, safe.size.width);
    CGFloat maxWidth = MIN(safe.size.width, safe.size.height * s_Aspect);
    if (maxWidth < minWidth) {
        maxWidth = minWidth;
    }
    newWidth = MAX(minWidth, MIN(newWidth, maxWidth));
    newHeight = newWidth / s_Aspect;

    NSRect frame = start;
    frame.size = NSMakeSize(round(newWidth), round(newHeight));
    if (fromLeft) {
        frame.origin.x = NSMaxX(start) - frame.size.width;
    }
    else if (fromRight) {
        frame.origin.x = start.origin.x;
    }
    else {
        frame.origin.x = start.origin.x + (start.size.width - frame.size.width) / 2.0;
    }
    if (fromBottom) {
        frame.origin.y = NSMaxY(start) - frame.size.height;
    }
    else if (fromTop) {
        frame.origin.y = start.origin.y;
    }
    else {
        frame.origin.y = start.origin.y + (start.size.height - frame.size.height) / 2.0;
    }

    if (frame.size.width <= safe.size.width) {
        if (frame.origin.x < NSMinX(safe)) {
            frame.origin.x = NSMinX(safe);
        }
        else if (NSMaxX(frame) > NSMaxX(safe)) {
            frame.origin.x = NSMaxX(safe) - frame.size.width;
        }
    }
    else {
        frame.origin.x = NSMinX(safe);
    }
    if (frame.size.height <= safe.size.height) {
        if (frame.origin.y < NSMinY(safe)) {
            frame.origin.y = NSMinY(safe);
        }
        else if (NSMaxY(frame) > NSMaxY(safe)) {
            frame.origin.y = NSMaxY(safe) - frame.size.height;
        }
    }
    else {
        frame.origin.y = NSMinY(safe);
    }
    frame.origin.x = round(frame.origin.x);
    frame.origin.y = round(frame.origin.y);
    return frame;
}

void removeMonitor()
{
    if (s_Monitor != nil) {
        [NSEvent removeMonitor:s_Monitor];
        [s_Monitor release];
        s_Monitor = nil;
    }
    s_DragMode = HandleNone;
}

void installMonitor()
{
    removeMonitor();
    NSEventMask mask = NSEventMaskLeftMouseDown | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp;
    s_Monitor = [[NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent*(NSEvent* event) {
        NSWindow* window = s_Window;
        if (!s_Applied || window == nil) {
            return event;
        }

        const NSEventType type = event.type;
        if (type == NSEventTypeLeftMouseDown) {
            if (event.window != window) {
                return event;
            }
            // The click is swallowed below, so make sure it still puts the app
            // and window in front; the shortcut then works after one click.
            if (![[NSApplication sharedApplication] isActive]) {
                [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
            }
            if (![window isKeyWindow]) {
                [window makeKeyAndOrderFront:nil];
            }
            if (event.clickCount >= 2) {
                s_DragMode = HandleNone;
                if (s_DoubleClickCallback != nullptr) {
                    s_DoubleClickCallback();
                }
                return nil;
            }

            NSPoint point = [event locationInWindow];
            NSRect bounds = NSMakeRect(0, 0, window.frame.size.width, window.frame.size.height);
            int mode = HandleNone;
            if (point.x <= kEdge) {
                mode |= HandleLeft;
            }
            else if (point.x >= bounds.size.width - kEdge) {
                mode |= HandleRight;
            }
            if (point.y <= kEdge) {
                mode |= HandleBottom;
            }
            else if (point.y >= bounds.size.height - kEdge) {
                mode |= HandleTop;
            }
            if (mode == HandleNone) {
                mode = HandleMove;
            }
            s_DragStartFrame = window.frame;
            s_DragStartMouse = [NSEvent mouseLocation];
            s_DragMode = mode;
            return nil;
        }

        if (type == NSEventTypeLeftMouseDragged) {
            if (s_DragMode == HandleNone) {
                return event;
            }
            NSPoint point = [NSEvent mouseLocation];
            const CGFloat dx = point.x - s_DragStartMouse.x;
            const CGFloat dy = point.y - s_DragStartMouse.y;
            NSRect frame;
            if (s_DragMode == HandleMove) {
                frame = s_DragStartFrame;
                frame.origin.x += dx;
                frame.origin.y += dy;
                frame = moveFrame(frame, point);
            }
            else {
                frame = resizedFrame(s_DragStartFrame, s_DragMode, dx, dy);
            }
            [window setFrame:frame display:YES];
            return nil;
        }

        if (type == NSEventTypeLeftMouseUp) {
            if (s_DragMode == HandleNone && event.window != window) {
                return event;
            }
            s_DragMode = HandleNone;
            saveMiniFrame(window);
            return nil;
        }
        return event;
    }] retain];
}

void removeScreenObserver()
{
    if (s_ScreenObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:s_ScreenObserver];
        [s_ScreenObserver release];
        s_ScreenObserver = nil;
    }
}

void installScreenObserver()
{
    removeScreenObserver();
    s_ScreenObserver = [[[NSNotificationCenter defaultCenter]
        addObserverForName:NSApplicationDidChangeScreenParametersNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification* note) {
        if (!s_Applied || s_Window == nil) {
            return;
        }
        [s_Window setFrame:clampFrame(s_Window.frame, s_Window, s_Aspect) display:YES];
        saveMiniFrame(s_Window);
    }] retain];
}

void removePendingObservers()
{
    if (s_PendingExitObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:s_PendingExitObserver];
        [s_PendingExitObserver release];
        s_PendingExitObserver = nil;
    }
    if (s_PendingFailTimer != nil) {
        [s_PendingFailTimer invalidate];
        [s_PendingFailTimer release];
        s_PendingFailTimer = nil;
    }
    s_PendingEnter = false;
    s_PendingWindow = nil;
    s_PendingWidth = s_PendingHeight = 0;
    s_PendingDoubleClick = nullptr;
    s_PendingEnteredCallback = nullptr;
}

void removeFullScreenObservers()
{
    if (s_FullScreenObserver != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:s_FullScreenObserver];
        [s_FullScreenObserver release];
        s_FullScreenObserver = nil;
    }
    if (s_FullScreenFailTimer != nil) {
        [s_FullScreenFailTimer invalidate];
        [s_FullScreenFailTimer release];
        s_FullScreenFailTimer = nil;
    }
    s_FullScreenCallback = nullptr;
}

void applyEnter(NSWindow* window, int streamWidth, int streamHeight, void (*onDoubleClick)())
{
    if (window == nil) {
        return;
    }

    s_Window = window;
    s_Aspect = (streamHeight > 0) ? (CGFloat)streamWidth / (CGFloat)streamHeight : 16.0 / 9.0;
    if (s_Aspect <= 0.0) {
        s_Aspect = 16.0 / 9.0;
    }
    s_DoubleClickCallback = onDoubleClick;

    // Save what we change so the old window can come back exactly.
    s_SavedLevel = window.level;
    s_SavedBehavior = window.collectionBehavior;
    s_SavedStyle = window.styleMask & ~NSWindowStyleMaskFullScreen;
    s_SavedMovableByWindowBackground = window.isMovableByWindowBackground;
    s_SavedTitle = [window.title copy];
    s_SavedTitlebarAppearsTransparent = window.titlebarAppearsTransparent;
    s_SavedTitleVisibility = window.titleVisibility;
    if (@available(macOS 11.0, *)) {
        s_SavedSeparatorStyle = window.titlebarSeparatorStyle;
    }

    NSButton* close = [window standardWindowButton:NSWindowCloseButton];
    NSButton* mini = [window standardWindowButton:NSWindowMiniaturizeButton];
    NSButton* zoom = [window standardWindowButton:NSWindowZoomButton];
    s_SavedCloseHidden = close != nil ? close.hidden : NO;
    s_SavedMiniHidden = mini != nil ? mini.hidden : NO;
    s_SavedZoomHidden = zoom != nil ? zoom.hidden : NO;
    s_SavedFrame = window.frame;

    // Keep the titled style: NSWindow's own canBecomeKeyWindow says YES for a
    // titled window, so the shortcut works after one click on the picture. Hide
    // the title bar and its buttons instead of changing to borderless. Drop the
    // resizable style because resizing is handled here with an ordinary arrow.
    [window setStyleMask:(s_SavedStyle & ~NSWindowStyleMaskResizable) | NSWindowStyleMaskFullSizeContentView];
    window.titlebarAppearsTransparent = YES;
    window.titleVisibility = NSWindowTitleHidden;
    if (@available(macOS 11.0, *)) {
        window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    }
    window.movableByWindowBackground = NO;
    window.title = @"Small stream";
    if (close != nil) {
        close.hidden = YES;
    }
    if (mini != nil) {
        mini.hidden = YES;
    }
    if (zoom != nil) {
        zoom.hidden = YES;
    }
    window.level = NSFloatingWindowLevel;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorStationary;

    // Changing the style mask may move the frame; set it afterwards.
    [window setFrame:restoredMiniFrame(window, s_Aspect) display:YES];
    [window orderFrontRegardless];
    s_Applied = true;
    installMonitor();
    installHotKey();
    installScreenObserver();
}

} // namespace

void macPrepareMiniWindow(void (*onShortcut)())
{
    s_DoubleClickCallback = onShortcut;
    installHotKey();
}

void macEnterMiniWindow(void* nsWindow, int streamWidth, int streamHeight,
                        void (*onDoubleClick)(), void (*onEntered)(bool))
{
    NSWindow* window = (NSWindow*)nsWindow;
    if (window == nil || s_Applied || s_PendingEnter) {
        if (!s_Applied && !s_PendingEnter) {
            removeHotKey();
            s_DoubleClickCallback = nullptr;
        }
        if (onEntered != nullptr) {
            onEntered(false);
        }
        return;
    }

    if (([window styleMask] & NSWindowStyleMaskFullScreen) != 0) {
        // SDL leaves a Space asynchronously. Wait until AppKit says it has left
        // before changing the style and frame, so the two do not fight.
        s_PendingEnter = true;
        s_PendingWindow = window;
        s_PendingWidth = streamWidth;
        s_PendingHeight = streamHeight;
        s_PendingDoubleClick = onDoubleClick;
        s_PendingEnteredCallback = onEntered;

        s_PendingExitObserver = [[[NSNotificationCenter defaultCenter]
            addObserverForName:NSWindowDidExitFullScreenNotification
                        object:window
                         queue:nil
                    usingBlock:^(NSNotification* note) {
            void (*done)(bool) = s_PendingEnteredCallback;
            NSWindow* pending = s_PendingWindow;
            int width = s_PendingWidth;
            int height = s_PendingHeight;
            void (*doubleClick)() = s_PendingDoubleClick;
            removePendingObservers();
            applyEnter(pending, width, height, doubleClick);
            if (!s_Applied) {
                removeHotKey();
                s_DoubleClickCallback = nullptr;
            }
            if (done != nullptr) {
                done(s_Applied);
            }
        }] retain];

        s_PendingFailTimer = [[NSTimer scheduledTimerWithTimeInterval:kFullScreenWait
                repeats:NO block:^(NSTimer* timer) {
            void (*done)(bool) = s_PendingEnteredCallback;
            removePendingObservers();
            removeHotKey();
            s_DoubleClickCallback = nullptr;
            if (done != nullptr) {
                done(false);
            }
        }] retain];
    }
    else {
        applyEnter(window, streamWidth, streamHeight, onDoubleClick);
        if (!s_Applied) {
            removeHotKey();
            s_DoubleClickCallback = nullptr;
        }
        if (onEntered != nullptr) {
            onEntered(s_Applied);
        }
    }
}

void macLeaveMiniWindow(void* nsWindow, bool activate)
{
    // SDL's window lives at least as long as the session that calls this.
    NSWindow* window = nsWindow != nullptr ? (NSWindow*)nsWindow : s_Window;
    removePendingObservers();
    removeFullScreenObservers();
    removeMonitor();
    removeHotKey();
    removeScreenObserver();
    s_DoubleClickCallback = nullptr;

    if (window != nil && window == s_Window && s_Applied) {
        saveMiniFrame(window);

        // Put the old window back, then set its frame after the style change.
        [window setStyleMask:s_SavedStyle];
        [window setTitlebarAppearsTransparent:s_SavedTitlebarAppearsTransparent];
        [window setTitleVisibility:s_SavedTitleVisibility];
        if (@available(macOS 11.0, *)) {
            [window setTitlebarSeparatorStyle:s_SavedSeparatorStyle];
        }
        [window setMovableByWindowBackground:s_SavedMovableByWindowBackground];
        [window setLevel:s_SavedLevel];
        [window setCollectionBehavior:s_SavedBehavior];
        if (s_SavedTitle != nil) {
            [window setTitle:s_SavedTitle];
        }

        NSButton* close = [window standardWindowButton:NSWindowCloseButton];
        NSButton* mini = [window standardWindowButton:NSWindowMiniaturizeButton];
        NSButton* zoom = [window standardWindowButton:NSWindowZoomButton];
        if (close != nil) {
            close.hidden = s_SavedCloseHidden;
        }
        if (mini != nil) {
            mini.hidden = s_SavedMiniHidden;
        }
        if (zoom != nil) {
            zoom.hidden = s_SavedZoomHidden;
        }
        [window setFrame:s_SavedFrame display:YES];
        if (activate) {
            [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
            [window makeKeyAndOrderFront:nil];
        }
    }

    if (s_SavedTitle != nil) {
        [s_SavedTitle release];
        s_SavedTitle = nil;
    }
    s_Applied = false;
    s_Window = nil;
    s_DragMode = HandleNone;
}

void macNotifyWhenEnteredFullScreen(void* nsWindow, void (*onDone)(bool))
{
    NSWindow* window = (NSWindow*)nsWindow;
    removeFullScreenObservers();
    if (window == nil || onDone == nullptr) {
        return;
    }
    if (([window styleMask] & NSWindowStyleMaskFullScreen) != 0) {
        onDone(true);
        return;
    }

    s_FullScreenCallback = onDone;
    s_FullScreenObserver = [[[NSNotificationCenter defaultCenter]
        addObserverForName:NSWindowDidEnterFullScreenNotification
                    object:window
                     queue:nil
                usingBlock:^(NSNotification* note) {
        void (*done)(bool) = s_FullScreenCallback;
        removeFullScreenObservers();
        if (done != nullptr) {
            done(true);
        }
    }] retain];
    s_FullScreenFailTimer = [[NSTimer scheduledTimerWithTimeInterval:kFullScreenWait
            repeats:NO block:^(NSTimer* timer) {
        void (*done)(bool) = s_FullScreenCallback;
        removeFullScreenObservers();
        if (done != nullptr) {
            done(false);
        }
    }] retain];
}

void macCleanupMiniWindow(void* nsWindow)
{
    // SDL's window lives at least as long as the session that calls this.
    NSWindow* window = nsWindow != nullptr ? (NSWindow*)nsWindow : s_Window;
    removePendingObservers();
    removeFullScreenObservers();
    removeMonitor();
    removeHotKey();
    removeScreenObserver();
    s_DoubleClickCallback = nullptr;

    if (window != nil && window == s_Window && s_Applied) {
        saveMiniFrame(window);
        // The window is about to be destroyed; keep AppKit's levels sane.
        [window setLevel:s_SavedLevel];
        [window setCollectionBehavior:s_SavedBehavior];
    }
    if (s_SavedTitle != nil) {
        [s_SavedTitle release];
        s_SavedTitle = nil;
    }
    s_Applied = false;
    s_Window = nil;
    s_DragMode = HandleNone;
}
