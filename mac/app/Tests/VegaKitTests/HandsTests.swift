import CoreGraphics
import Foundation
import Testing
@testable import VegaKit

// MARK: The owner's hand

@Test func theGracelessSecondEndsWhenVegaMoves() {
    var hand = Hand(start: 100), noticed: Int?
    for i in 1...20 where noticed == nil {
        // Vega already moves the pointer during the first second after Go.
        if hand.moves(to: CGPoint(x: Double(i) * 10, y: 0), by: 10, own: [CGPoint(x: -500, y: 0)], now: 100.1 + Double(i) * 0.008) { noticed = i }
    }
    #expect(noticed == 7)
}

@Test func theGraceDoesNotComeBackAfterVegasOwnMoveLeavesTheTrail() {
    var hand = Hand(start: 100), noticed: Int?
    for i in 1...300 where noticed == nil {
        // Vega's one move is visible only around event 6, then the half second trail is empty again.
        let own = i == 6 ? [CGPoint(x: -500, y: 0)] : []
        if hand.moves(to: CGPoint(x: Double(i) * 10, y: 0), by: 10, own: own, now: 100.1 + Double(i) * 0.008) { noticed = i }
    }
    #expect(noticed == 12)
}

// MARK: Keys

@Test func aTrailingPlusIsThePlusKey() throws {
    #expect(KeyPress("ctrl++")?.text == "ctrl+plus")
    #expect(KeyPress("ctrl+shift++")?.text == "ctrl+shift+plus")
    #expect(KeyPress("ctrl+plus")?.text == "ctrl+plus")
    #expect(KeyPress("ctrl+minus")?.text == "ctrl+minus")
    #expect(KeyPress("plus")?.text == "plus")
    #expect(KeyPress("minus")?.text == "minus")
    #expect(KeyPress("ctrl+shift") == nil && KeyPress("ctrl+ctrl") == nil && KeyPress("ctrl") == nil)
    #expect(KeyPress("win++")?.text == "win+plus")
    #expect(KeyPress("win")?.text == "win")
    let plus = try Keys.press(KeyPress("ctrl++")!), equal = try Keys.press(KeyPress("ctrl+=")!)
    #expect(plus.code == equal.code && plus.modifiers == ["ctrl"])
    #expect(throws: PilotError.self) { try Keys.press(KeyPress("win++")!) }
    let namedPlus = try Keys.press(KeyPress("plus")!), symbolEqual = try Keys.press(KeyPress("=")!)
    #expect(namedPlus.code == symbolEqual.code)
}

// MARK: Full screen and the title bar

@Test func aDisplaySizedWindowIsOnlyFullScreenWhenItSaysSo() {
    let display = CGRect(x: 0, y: 0, width: 2056, height: 1329)
    // Zoomed with both the menu bar and Dock hidden: still a titled window, so its title bar is taken off.
    #expect(!Spot.fills(display, display, menuBar: false, fullScreen: false))
    // Truly full screen, with the strip beside the camera left out.
    #expect(Spot.fills(CGRect(x: 0, y: 39, width: 2056, height: 1290), display, menuBar: false, fullScreen: true))
    // The old size rule stays when the window cannot tell us.
    #expect(Spot.fills(display, display, menuBar: false))
    #expect(!Spot.fills(CGRect(x: 60, y: 80, width: 1920, height: 1108), display, menuBar: false, fullScreen: true))
}

// MARK: What is in front of the PC

private let stream = 321, mine = 99
private let streamWindow = LayeredWindow(owner: 321, layer: 0, bounds: CGRect(x: 100, y: 100, width: 800, height: 500))

@Test func thePointMustBeOnTheStreamAndNothingAboveIt() {
    let point = CGPoint(x: 300, y: 300)
    #expect(Front.check(point, windows: [streamWindow], stream: stream, mine: mine) == .clear)

    // A Notification Center banner, Dock or popover sits above layer 8 and still blocks.
    let banner = LayeredWindow(owner: 555, layer: 25, bounds: CGRect(x: 200, y: 200, width: 400, height: 200))
    #expect(Front.check(point, windows: [banner, streamWindow], stream: stream, mine: mine) == .blocked)

    // Vega's own windows never block the PC.
    let bar = LayeredWindow(owner: mine, layer: 25, bounds: CGRect(x: 200, y: 200, width: 400, height: 200))
    #expect(Front.check(point, windows: [bar, streamWindow], stream: stream, mine: mine) == .clear)

    // A fully transparent screen-sized system helper (alpha 0) never blocks.
    let helper = LayeredWindow(owner: 129, layer: 0, alpha: 0, bounds: CGRect(x: 0, y: 0, width: 2000, height: 1200))
    #expect(Front.check(point, windows: [helper, streamWindow], stream: stream, mine: mine) == .clear)

    // A window below the stream does not block; a point outside the stream is refused.
    let below = LayeredWindow(owner: 555, layer: 25, bounds: CGRect(x: 200, y: 200, width: 400, height: 200))
    #expect(Front.check(point, windows: [streamWindow, below], stream: stream, mine: mine) == .clear)
    #expect(Front.check(CGPoint(x: 20, y: 20), windows: [streamWindow], stream: stream, mine: mine) == .notStream)
    #expect(Front.check(point, windows: [], stream: stream, mine: mine) == .missingStream)

    // Another window of the stream itself still lands on the stream.
    let extra = LayeredWindow(owner: stream, layer: 3, bounds: CGRect(x: 200, y: 200, width: 400, height: 200))
    #expect(Front.check(point, windows: [extra, streamWindow], stream: stream, mine: mine) == .clear)
}

// MARK: Hands on the modifiers

@Test func waitingForTheModifiersEndsAfterFifteenSeconds() {
    #expect(Hands.releaseWait == 15)
    #expect(!Hands.tooLong(after: 14.99))
    #expect(Hands.tooLong(after: 15))
}

@Test func handsDoNotTakeThePointerForAWindow() {
    let point = CGPoint(x: 300, y: 300)
    let pointer = LayeredWindow(owner: 679, layer: Int(CGWindowLevelForKey(.cursorWindow)), bounds: CGRect(x: point.x - 4, y: point.y - 4, width: 28, height: 40))
    #expect(Front.check(point, windows: [pointer, streamWindow], stream: stream, mine: mine) == .clear)
}
