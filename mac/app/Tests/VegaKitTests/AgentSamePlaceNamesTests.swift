import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import VegaKit

private let nameScreen = CGSize(width: 320, height: 180)

private func namePicture() -> Data {
    let w = 320, h = 180
    let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(gray: 0.92, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    context.setFillColor(gray: 0.2, alpha: 1)
    context.fill(CGRect(x: 60, y: 120, width: 120, height: 24))
    let image = context.makeImage()!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    _ = CGImageDestinationFinalize(destination)
    return data as Data
}

private func nameView(_ marks: [AgentMark], controls: [Control] = [], jpeg: Data, window: String = "Form") -> AgentView {
    var sight = Sight(jpeg: jpeg, size: nameScreen, words: [], thumb: [])
    if !controls.isEmpty { sight.controls = ControlList(window: window, all: controls) }
    return AgentView(jpeg: jpeg, marks: marks, window: window, sight: sight)
}

@Test func pixelsDoNotMakeARenamedFieldOrTickTheSameThing() throws {
    let jpeg = namePicture()
    let box = CGRect(x: 0.2, y: 0.2, width: 0.35, height: 0.1)
    let oldField = AgentMark(number: 1, kind: "field", name: "First name", box: box)
    let newField = AgentMark(number: 2, kind: "field", name: "Last name", box: box)
    let oldView = nameView([oldField], controls: [Control(id: 1, kind: "edit", name: "First name", box: box)], jpeg: jpeg)
    let newView = nameView([newField], controls: [Control(id: 1, kind: "edit", name: "Last name", box: box)], jpeg: jpeg)
    #expect(AgentHand.sameMark(oldField, in: newView, from: oldView) == nil)
    #expect(!AgentSamePlace.sameAfterClick(old: oldField, new: newField, oldView: oldView, newView: newView))

    // Equal pixels still mean the same field when nothing calls it another name.
    let sameNew = AgentMark(number: 3, kind: "field", name: "First name", box: box)
    let sameView = nameView([sameNew], controls: [Control(id: 1, kind: "edit", name: "First name", box: box)], jpeg: jpeg)
    #expect(AgentHand.sameMark(oldField, in: sameView, from: oldView) != nil)
    #expect(AgentSamePlace.sameAfterClick(old: oldField, new: sameNew, oldView: oldView, newView: sameView))

    // A helper control with another name rejects an unchanged-looking mark.
    let staleView = nameView([sameNew], controls: [Control(id: 1, kind: "edit", name: "Last name", box: box)], jpeg: jpeg)
    #expect(AgentHand.sameMark(oldField, in: staleView, from: oldView) == nil)
    #expect(!AgentSamePlace.sameAfterClick(old: oldField, new: sameNew, oldView: oldView, newView: staleView))

    // Tick boxes follow the same rule.
    let oldTick = AgentMark(number: 4, kind: "checkbox", name: "Email me", box: box, on: false)
    let newTick = AgentMark(number: 5, kind: "checkbox", name: "Share my data", box: box, on: false)
    let oldTickView = nameView([oldTick], jpeg: jpeg)
    let newTickView = nameView([newTick], jpeg: jpeg)
    #expect(AgentHand.sameMark(oldTick, in: newTickView, from: oldTickView) == nil)
    #expect(!AgentSamePlace.sameAfterClick(old: oldTick, new: newTick, oldView: oldTickView, newView: newTickView))

    // Unnamed marks keep working as before.
    let anonymous = AgentMark(number: 6, kind: "field", name: "", box: box)
    let anonymousView = nameView([anonymous], jpeg: jpeg)
    #expect(AgentHand.sameMark(anonymous, in: anonymousView, from: oldView) != nil)
}

private func fieldMark(_ number: Int, _ name: String, _ box: CGRect, byValue: Bool = false) -> AgentMark {
    AgentMark(number: number, kind: "field", name: name, box: box, byValue: byValue)
}

@Test func aFieldNamedByItsValueIsTheSameWhenTheRestStandsStill() {
    let jpeg = namePicture()
    let target = CGRect(x: 0.2, y: 0.2, width: 0.35, height: 0.1)
    let email = CGRect(x: 0.2, y: 0.35, width: 0.35, height: 0.1)
    let phone = CGRect(x: 0.2, y: 0.5, width: 0.35, height: 0.1)
    let oldMark = fieldMark(1, "Full Name*", target)
    let newMark = fieldMark(1, "Alex Taylor", target, byValue: true)
    let oldView = nameView([oldMark, fieldMark(2, "Email", email), fieldMark(3, "Phone", phone)], jpeg: jpeg)
    let newView = nameView([newMark, fieldMark(2, "Email", email), fieldMark(3, "Phone", phone)], jpeg: jpeg)
    #expect(AgentSamePlace.sameAfterClick(old: oldMark, new: newMark, oldView: oldView, newView: newView))
    #expect(!AgentSamePlace.fieldClearlyDiffers(newMark, old: oldMark, in: newView, from: oldView))
    #expect(AgentSamePlace.sameAfterClick(old: newMark, new: oldMark, oldView: newView, newView: oldView))
    // Without the older view the strict answer stays.
    #expect(AgentSamePlace.fieldClearlyDiffers(newMark, old: oldMark, in: newView))
    // Two marks that differ only in where the name came from are equal.
    #expect(fieldMark(1, "Alex Taylor", target) == fieldMark(1, "Alex Taylor", target, byValue: true))
}

@Test func aFieldOnAPageThatScrolledOneRowIsNotTheSame() {
    let jpeg = namePicture()
    let target = CGRect(x: 0.2, y: 0.2, width: 0.35, height: 0.1)
    let row1 = CGRect(x: 0.2, y: 0.35, width: 0.35, height: 0.1)
    let row2 = CGRect(x: 0.2, y: 0.5, width: 0.35, height: 0.1)
    let oldMark = fieldMark(1, "Alex Taylor", target, byValue: true)
    let newMark = fieldMark(1, "Full Name*", target)
    let oldView = nameView([oldMark, fieldMark(2, "Email", row1), fieldMark(3, "Phone", row2)], jpeg: jpeg)
    let newView = nameView([newMark, fieldMark(2, "Phone", row1), fieldMark(3, "City", row2)], jpeg: jpeg)
    #expect(AgentSamePlace.fieldClearlyDiffers(newMark, old: oldMark, in: newView, from: oldView))
    #expect(!AgentSamePlace.sameAfterClick(old: oldMark, new: newMark, oldView: oldView, newView: newView))

    // The field itself moved too, even though the rest stands still.
    let moved = CGRect(x: 0.55, y: 0.2, width: 0.35, height: 0.1)
    let movedMark = fieldMark(1, "Full Name*", moved)
    let movedView = nameView([movedMark, fieldMark(2, "Email", row1), fieldMark(3, "Phone", row2)], jpeg: jpeg)
    #expect(AgentSamePlace.fieldClearlyDiffers(movedMark, old: oldMark, in: movedView, from: oldView))
    #expect(!AgentSamePlace.sameAfterClick(old: oldMark, new: movedMark, oldView: oldView, newView: movedView))
}

@Test func aRealHelperNameThatDiffersStillDiffers() {
    let jpeg = namePicture()
    let target = CGRect(x: 0.2, y: 0.2, width: 0.35, height: 0.1)
    let email = CGRect(x: 0.2, y: 0.35, width: 0.35, height: 0.1)
    let phone = CGRect(x: 0.2, y: 0.5, width: 0.35, height: 0.1)
    let oldMark = fieldMark(1, "Full Name*", target)
    let newMark = fieldMark(1, "Alex Taylor", target, byValue: true)
    let marksOld = [oldMark, fieldMark(2, "Email", email), fieldMark(3, "Phone", phone)]
    let marksNew = [newMark, fieldMark(2, "Email", email), fieldMark(3, "Phone", phone)]
    let oldView = nameView(marksOld, jpeg: jpeg)
    let newView = nameView(marksNew, controls: [Control(id: 1, kind: "edit", name: "Last name", box: target)], jpeg: jpeg)
    #expect(AgentSamePlace.fieldClearlyDiffers(newMark, old: oldMark, in: newView, from: oldView))
    #expect(!AgentSamePlace.sameAfterClick(old: oldMark, new: newMark, oldView: oldView, newView: newView))

    // A helper name that agrees with the label does not stand in the way.
    let agreeing = nameView(marksNew, controls: [Control(id: 1, kind: "edit", name: "Full Name*", box: target)], jpeg: jpeg)
    #expect(!AgentSamePlace.fieldClearlyDiffers(newMark, old: oldMark, in: agreeing, from: oldView))
    #expect(AgentSamePlace.sameAfterClick(old: oldMark, new: newMark, oldView: oldView, newView: agreeing))
}
