import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
import VegaKit
@testable import Vega

@Test func aHotKeyEventIsMineOnlyWithItsOwnSignatureAndNumber() {
    let signature: OSType = 0x5645_4741
    #expect(HotKey.isMine(EventHotKeyID(signature: signature, id: 7), signature: signature, id: 7))
    #expect(!HotKey.isMine(EventHotKeyID(signature: OSType(0x4E4F_5641), id: 7), signature: signature, id: 7))
    #expect(!HotKey.isMine(EventHotKeyID(signature: signature, id: 8), signature: signature, id: 7))
}

@Test func anOldAbsoluteBarPlaceIsKeptInsideTheWindowItLivesOver() {
    let window = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let size = CGSize(width: 660, height: 54)
    // Saved by an older version as a frame on the screen it was on.
    let saved = "{{100, 200}, {660, 54}}"
    let anchor = VegaController.savedAnchor(saved, in: window, size: size)
    #expect(anchor?.origin(of: size, in: window) == CGPoint(x: 100, y: 200))
    // A place from a screen that is gone now is brought back inside the window.
    let stranded = VegaController.savedAnchor("{{9000, 5000}, {660, 54}}", in: window, size: size)
    let rect = CGRect(origin: stranded!.origin(of: size, in: window), size: size)
    #expect(window.contains(rect))
    // Nothing usable was saved: bottom middle.
    #expect(VegaController.savedAnchor(nil, in: window, size: size) == nil)
    #expect(PanelAnchor.bottomMiddle.origin(of: size, in: window) == CGPoint(x: (1920 - 660) / 2, y: 0))
}

@Test @MainActor func whenVegaIsOffNothingOpensAndAskSaysSo() async {
    let controller = VegaController(
        settings: VegaSettings(enabled: false),
        keys: VegaKeys(runner: { _, _ in VegaKeys.Outcome(status: 1) })
    )
    #expect(!controller.isOn)
    #expect(!controller.busy)
    #expect(controller.ask("Open Settings", as: .pc) == "Vega is off. Turn it on in Settings, Vega.")
    #expect(!controller.busy)
}
