import CoreGraphics
import Foundation
import Testing
import VegaKit
@testable import Vega

// MARK: - Where the stream window is

@Suite struct StreamPlaceTests {
    private let mainHeight: CGFloat = 1440
    private let bar: CGFloat = 28

    @Test func coreGraphicsRectanglesBecomeAppKitOnes() {
        // The main display: CoreGraphics counts y down from its top, AppKit up from its bottom.
        let window = CGRect(x: 300, y: 200, width: 1280, height: 748)
        #expect(StreamPlace.appKit(from: window, mainHeight: mainHeight) == CGRect(x: 300, y: 1440 - 948, width: 1280, height: 748))

        // A full-screen window on the main display fills it in either system.
        let full = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        #expect(StreamPlace.appKit(from: full, mainHeight: mainHeight) == full)
    }

    /// The numbers of a real MacBook with a camera strip, while Vega's bar had the keys and the Mac listed its menu bar.
    @Test func aFullScreenStreamHasNoTitleBarEvenWhenTheMacListsAMenuBar() {
        let mac = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        let view = LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 0, y: 39, width: 2056, height: 1290))
        let bar = LayeredWindow(owner: 7, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 39, width: 2056, height: 32))
        func top(_ windows: [LayeredWindow]) -> CGFloat? {
            StreamPlace.locate(pid: 7, windows: windows, mainHeight: 1329, displays: [mac], menuBar: true, bar: 28)?.picture.map { 1329 - $0.maxY }
        }
        #expect(top([bar, view]) == 105)
        // A zoomed window of that size keeps its title bar inside: the picture sits half a bar lower.
        #expect(top([view]) == 119)
        // Another program's thin window says nothing about this one.
        #expect(top([LayeredWindow(owner: 8, layer: 0, alpha: 0, bounds: bar.bounds), view]) == 119)
    }

    @Test func aSecondDisplayBesideTheMainOneConvertsTheSameWay() {
        // A display to the left of the main one: CoreGraphics starts it at y 360 when it sits lower, AppKit at y 0.
        let left = CGRect(x: -1920, y: 360, width: 1920, height: 1080)
        #expect(StreamPlace.appKit(from: left, mainHeight: mainHeight) == CGRect(x: -1920, y: 0, width: 1920, height: 1080))
        // Aligned with the top of the main display instead.
        let top = CGRect(x: 2560, y: 0, width: 1920, height: 1080)
        #expect(StreamPlace.appKit(from: top, mainHeight: mainHeight) == CGRect(x: 2560, y: 360, width: 1920, height: 1080))
    }

    @Test func theLargestNormalOnScreenWindowOfTheStreamCounts() {
        let windows = [
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300)),
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 100, y: 100, width: 1280, height: 748)),
            LayeredWindow(owner: 8, layer: 0, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            LayeredWindow(owner: 7, layer: 3, bounds: CGRect(x: 0, y: 0, width: 3000, height: 2000)),
            LayeredWindow(owner: 7, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 2000, height: 1500)),
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 0, y: 0, width: 200, height: 150)),
        ]
        #expect(StreamPlace.window(of: 7, in: windows) == CGRect(x: 100, y: 100, width: 1280, height: 748))
        #expect(StreamPlace.window(of: 9, in: windows) == nil)
    }

    @Test func thePictureLosesTheTitleBarOfANormalWindow() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let window = CGRect(x: 300, y: 200, width: 1280, height: 748)
        #expect(StreamPlace.picture(of: window, displays: [display], menuBar: true, bar: bar) == CGRect(x: 300, y: 228, width: 1280, height: 720))
    }

    @Test func thePictureOfAFullScreenWindowIsTheWholeDisplay() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let window = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        #expect(StreamPlace.picture(of: window, displays: [display], menuBar: true, bar: bar) == window)
    }

    @Test func thePictureGetsBlackBarsWhenTheWindowIsNotSixteenToNine() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        // Wider than the picture: bars on the sides, centred.
        let wide = CGRect(x: 40, y: 60, width: 1800, height: 828)
        #expect(StreamPlace.picture(of: wide, displays: [display], menuBar: true, bar: bar) == CGRect(x: 228, y: 88, width: 1423, height: 800))
        // Taller than the picture: bars above and below, centred.
        let tall = CGRect(x: 500, y: 100, width: 900, height: 828)
        #expect(StreamPlace.picture(of: tall, displays: [display], menuBar: true, bar: bar) == CGRect(x: 500, y: 274, width: 900, height: 507))
    }

    @Test func thePictureOfAStreamOnAnotherDisplayIsFound() {
        let first = CGRect(x: 0, y: 0, width: 2056, height: 1329), second = CGRect(x: 2056, y: 0, width: 1920, height: 1080)
        let window = CGRect(x: 2056, y: 0, width: 1920, height: 1080)
        #expect(StreamPlace.picture(of: window, displays: [first, second], menuBar: true, bar: bar) == window)
    }

    @Test func locateGivesTheFrameAndPictureInAppKitCoordinates() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let windows = [
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 300, y: 200, width: 1280, height: 748)),
            LayeredWindow(owner: 7, layer: 0, bounds: CGRect(x: 10, y: 10, width: 320, height: 240)),
        ]
        let found = StreamPlace.locate(pid: 7, windows: windows, mainHeight: mainHeight, displays: [display], menuBar: true, bar: bar)
        #expect(found?.frame == CGRect(x: 300, y: 492, width: 1280, height: 748))
        // The picture in CoreGraphics coordinates starts at y 228; in AppKit that is 1440 - (228 + 720) = 492.
        #expect(found?.picture == CGRect(x: 300, y: 492, width: 1280, height: 720))

        #expect(StreamPlace.locate(pid: nil, windows: windows, mainHeight: mainHeight, displays: [display], menuBar: true, bar: bar) == nil)
        #expect(StreamPlace.locate(pid: 8, windows: windows, mainHeight: mainHeight, displays: [display], menuBar: true, bar: bar) == nil)
    }

    @Test func aWindowMostlyOffTheScreenHasNoPicture() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let off = CGRect(x: 100, y: 1350, width: 1280, height: 748)
        #expect(StreamPlace.picture(of: off, displays: [display], menuBar: true, bar: bar) == nil)
        #expect(StreamPlace.picture(of: CGRect(x: 9000, y: 0, width: 1280, height: 748), displays: [display], menuBar: true, bar: bar) == nil)
    }

    @Test func theMenuBarIsOnlyLookedUpWhenItCanTellFullScreenFromZoomed() {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        var lookedUp = false
        func menuBar() -> Bool { lookedUp = true; return true }
        // A window narrower than the display is never full screen: no need to look at the window list again.
        let normal = CGRect(x: 300, y: 200, width: 1280, height: 748)
        #expect(StreamPlace.picture(of: normal, displays: [display], menuBar: menuBar(), bar: bar) != nil)
        #expect(!lookedUp)
        // As wide as the display and a bit short: only the menu bar tells a zoomed window from a full-screen one.
        let zoomed = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        #expect(StreamPlace.picture(of: zoomed, displays: [display], menuBar: menuBar(), bar: bar) != nil)
        #expect(lookedUp)
        // Through locate the same rule holds.
        lookedUp = false
        let windows = [LayeredWindow(owner: 7, layer: 0, bounds: normal)]
        #expect(StreamPlace.locate(pid: 7, windows: windows, mainHeight: mainHeight, displays: [display], menuBar: menuBar(), bar: bar) != nil)
        #expect(!lookedUp)
    }
}

// MARK: - Where Vega may be seen

@Suite struct VegaHomeTests {
    private let stream = CGRect(x: 100, y: 100, width: 1280, height: 748)
    private let antcloud = CGRect(x: 0, y: 0, width: 900, height: 700)

    @Test func theBarLivesOverTheStreamWhenTheStreamOrAntcloudIsInFront() {
        #expect(VegaController.home(stream: stream, antcloud: antcloud, front: .stream) == stream)
        #expect(VegaController.home(stream: stream, antcloud: antcloud, front: .antcloud) == stream)
    }

    @Test func anotherAppHidesEverything() {
        #expect(VegaController.home(stream: stream, antcloud: antcloud, front: .other) == nil)
        #expect(VegaController.home(stream: nil, antcloud: antcloud, front: .other) == nil)
    }

    @Test func withoutAStreamWindowTheBarLivesOverAntcloudsOwnWindow() {
        #expect(VegaController.home(stream: nil, antcloud: antcloud, front: .antcloud) == antcloud)
        // No main window on screen either: nothing to sit over.
        #expect(VegaController.home(stream: nil, antcloud: nil, front: .antcloud) == nil)
        // The stream in front without its window on this desktop has nothing to sit over.
        #expect(VegaController.home(stream: nil, antcloud: antcloud, front: .stream) == nil)
    }
}

@Suite struct VegaFrontAppTests {
    private let streamBundle = "com.antcloud-clone.stream"

    @Test func theMainStreamInFrontIsTheStream() {
        #expect(VegaController.frontApp(frontBundle: streamBundle, frontPid: 42, streamPid: 42, ownPid: 1, secondDisplay: false) == .stream)
        // The main stream itself, even if a question about its arguments ever said otherwise.
        #expect(VegaController.frontApp(frontBundle: streamBundle, frontPid: 42, streamPid: 42, ownPid: 1, secondDisplay: true) == .stream)
    }

    @Test func theSecondDisplayInFrontIsTreatedLikeAWindowOfOurs() {
        // Same bundle id and another pid: the second display. It is not the stream and not another app.
        #expect(VegaController.frontApp(frontBundle: streamBundle, frontPid: 43, streamPid: 42, ownPid: 1, secondDisplay: true) == .antcloud)
        // Also when the main stream's window is not on screen.
        #expect(VegaController.frontApp(frontBundle: streamBundle, frontPid: 43, streamPid: nil, ownPid: 1, secondDisplay: true) == .antcloud)
        // The bar stays over the main stream's window while it is on screen, and over Antcloud's own otherwise.
        let stream = CGRect(x: 100, y: 100, width: 1280, height: 748), antcloud = CGRect(x: 0, y: 0, width: 900, height: 700)
        #expect(VegaController.home(stream: stream, antcloud: antcloud, front: .antcloud) == stream)
        #expect(VegaController.home(stream: nil, antcloud: antcloud, front: .antcloud) == antcloud)
        #expect(VegaController.home(stream: nil, antcloud: nil, front: .antcloud) == nil)
    }

    @Test func antcloudItselfAndOtherApps() {
        #expect(VegaController.frontApp(frontBundle: "com.antcloud-clone.app", frontPid: 1, streamPid: 42, ownPid: 1, secondDisplay: false) == .antcloud)
        #expect(VegaController.frontApp(frontBundle: "com.apple.Safari", frontPid: 9, streamPid: 42, ownPid: 1, secondDisplay: false) == .other)
        #expect(VegaController.frontApp(frontBundle: nil, frontPid: 42, streamPid: 42, ownPid: 1, secondDisplay: false) == .stream)
        #expect(VegaController.frontApp(frontBundle: nil, frontPid: 9, streamPid: nil, ownPid: 1, secondDisplay: false) == .other)
    }
}

// MARK: - Where the bar and the icon keep their place

@Suite struct VegaSeatTests {
    @Test func theFreeSeatMayBeClickedIntoButNeverTakesTheKeyboard() {
        // The owner took the mouse or keyboard: typing is meant for the PC.
        let shown = VegaController.seatMove(.free, hidden: false, shrunk: false)
        #expect(shown == VegaController.SeatMove(mayType: true, keyWhenShown: false, show: false, fromIcon: false, handBack: false))
        // The icon stays the icon, and a hidden bar stays hidden.
        let icon = VegaController.seatMove(.free, hidden: true, shrunk: true)
        #expect(icon == VegaController.SeatMove(mayType: true, keyWhenShown: false, show: false, fromIcon: false, handBack: false))
        // The bar seat still opens keyed, growing out of the icon.
        let bar = VegaController.seatMove(.bar, hidden: true, shrunk: true)
        #expect(bar == VegaController.SeatMove(mayType: true, keyWhenShown: true, show: true, fromIcon: true, handBack: false))
        // The shared seat gives the keyboard back only while the bar is on screen.
        let shared = VegaController.seatMove(.shared, hidden: false, shrunk: false)
        #expect(shared == VegaController.SeatMove(mayType: false, keyWhenShown: false, show: false, fromIcon: false, handBack: true))
        #expect(!VegaController.seatMove(.shared, hidden: true, shrunk: false).handBack)
        #expect(!VegaController.seatMove(.shared, hidden: false, shrunk: true).handBack)
    }

    @Test func aBarThatIsNotOnScreenKeepsNoNewPlace() {
        let home = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let frame = CGRect(x: 50, y: 40, width: 660, height: 54)
        // An icon-only bar whose panel is ordered out must not overwrite the place hide() saved.
        #expect(VegaController.barPlace(panelVisible: false, placed: true, frame: frame, home: home) == nil)
        #expect(VegaController.barPlace(panelVisible: true, placed: false, frame: frame, home: home) == nil)
        #expect(VegaController.barPlace(panelVisible: true, placed: true, frame: frame, home: nil) == nil)
        #expect(VegaController.barPlace(panelVisible: true, placed: true, frame: frame, home: home) == PanelAnchor.of(frame, in: home))
    }
}

@Suite struct PanelAnchorTests {
    private let window = CGRect(x: 100, y: 50, width: 1920, height: 1080)
    private let bar = CGSize(width: 660, height: 54)
    private let icon = CGSize(width: 52, height: 52)

    @Test func theDefaultPlaceIsBottomMiddleOfTheWindow() {
        let origin = PanelAnchor.bottomMiddle.origin(of: bar, in: window)
        #expect(origin == CGPoint(x: 730, y: 50))
        #expect(origin.x + bar.width / 2 == window.midX)
        // Wholly inside.
        let rect = CGRect(origin: origin, size: bar)
        #expect(window.contains(rect))
    }

    @Test func aPlaceIsKeptRelativeToTheWindow() {
        // The bar dropped in the top right corner of the window.
        let dropped = CGRect(x: window.maxX - bar.width, y: window.maxY - bar.height, width: bar.width, height: bar.height)
        let anchor = PanelAnchor.of(dropped, in: window)
        #expect(anchor == PanelAnchor(x: 1, y: 1))
        // The window moves: the bar moves with it.
        let moved = window.offsetBy(dx: -150, dy: 60)
        #expect(anchor.origin(of: bar, in: moved) == CGPoint(x: dropped.minX - 150, y: dropped.minY + 60))
        // A place at a quarter from the left and a third from the bottom.
        let quarter = CGRect(x: window.minX + (window.width - bar.width) / 4, y: window.minY + (window.height - bar.height) / 3, width: bar.width, height: bar.height)
        let relative = PanelAnchor.of(quarter, in: window)
        #expect(abs(relative.x - 0.25) < 0.001 && abs(relative.y - 1.0 / 3) < 0.001)
        // The window shrinks: the bar is still where it was, relative to it, and wholly inside.
        let smaller = CGRect(x: window.minX, y: window.minY, width: 1000, height: 700)
        let inside = CGRect(origin: relative.origin(of: bar, in: smaller), size: bar)
        #expect(smaller.contains(inside))
    }

    @Test func aPlaceDraggedOverAnEdgeIsBroughtBackInside() {
        let far = CGRect(x: window.maxX + 500, y: window.minY - 300, width: bar.width, height: bar.height)
        let anchor = PanelAnchor.of(far, in: window)
        #expect(anchor == PanelAnchor(x: 1, y: 0))
        let rect = CGRect(origin: anchor.origin(of: bar, in: window), size: bar)
        #expect(window.contains(rect))
        #expect(rect.maxX == window.maxX)
        #expect(rect.minY == window.minY)
    }

    @Test func aWindowSmallerThanTheBarCentresIt() {
        let tiny = CGRect(x: 10, y: 20, width: 400, height: 40)
        let origin = PanelAnchor(x: 1, y: 1).origin(of: bar, in: tiny)
        #expect(origin == CGPoint(x: tiny.midX - bar.width / 2, y: tiny.midY - bar.height / 2))
    }

    @Test func newSavedPlacesAreReadBack() {
        for anchor in [PanelAnchor.bottomMiddle, PanelAnchor(x: 0.25, y: 0.75), PanelAnchor(x: 1, y: 1)] {
            let text = VegaController.savedText(anchor)
            #expect(VegaController.savedAnchor(text, in: window, size: bar) == anchor)
        }
        // What a saved place may not be: outside the window or not numbers at all.
        #expect(VegaController.savedAnchor("rel:2,-1", in: window, size: bar) == PanelAnchor(x: 1, y: 0))
        #expect(VegaController.savedAnchor("rel:left,top", in: window, size: bar) == nil)
        #expect(VegaController.savedAnchor("", in: window, size: bar) == nil)
        #expect(VegaController.savedAnchor(nil, in: window, size: bar) == nil)
    }

    @Test func oldAbsolutePlacesStillLandInsideTheWindow() {
        // Saved by an older version as a whole frame on some screen.
        let old = "{{1500, 100}, {660, 54}}"
        let anchor = VegaController.savedAnchor(old, in: window, size: bar)
        #expect(anchor != nil)
        let rect = CGRect(origin: anchor!.origin(of: bar, in: window), size: bar)
        #expect(window.contains(rect))
        // On a window that is here, it stays where it was put.
        let home = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let kept = VegaController.savedAnchor("{{100, 200}, {660, 54}}", in: home, size: bar)
        #expect(kept?.origin(of: bar, in: home) == CGPoint(x: 100, y: 200))
        // From a screen that is gone now: clamped to the edge, never off the window.
        let stranded = VegaController.savedAnchor("{{9000, 5000}, {660, 54}}", in: home, size: bar)
        let inside = CGRect(origin: stranded!.origin(of: bar, in: home), size: bar)
        #expect(home.contains(inside))
        // Nonsense is ignored.
        #expect(VegaController.savedAnchor("not a place", in: home, size: bar) == nil)
        #expect(VegaController.savedAnchor("{{0, 0}, {0, 0}}", in: home, size: bar) == nil)
    }

    @Test func theIconKeepsItsOwnPlaceInsideTheWindowToo() {
        let dropped = CGRect(x: window.maxX - icon.width, y: window.minY, width: icon.width, height: icon.height)
        let anchor = PanelAnchor.of(dropped, in: window)
        #expect(anchor == PanelAnchor(x: 1, y: 0))
        #expect(anchor.origin(of: icon, in: window) == dropped.origin)
        // The window shrinks a lot: the icon is pushed back inside.
        let small = CGRect(x: 200, y: 100, width: 600, height: 400)
        let rect = CGRect(origin: anchor.origin(of: icon, in: small), size: icon)
        #expect(small.contains(rect))
    }
}
