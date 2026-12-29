import Testing
@testable import AntcloudKit

struct VegaMenuTests {
    @Test func nothingAboutVegaIsShownWhileItIsOff() {
        let off = VegaMenuState()
        #expect(!off.showsItems)
        #expect(!off.allows(.ask))
        #expect(!off.allows(.stop))
        let busyButOff = VegaMenuState(isOn: false, busy: true)
        #expect(!busyButOff.showsItems)
        #expect(!busyButOff.allows(.ask))
        #expect(!busyButOff.allows(.stop))
    }

    @Test func askingIsThereWhileVegaIsOn() {
        let on = VegaMenuState(isOn: true)
        #expect(on.showsItems)
        #expect(on.allows(.ask))
        #expect(!on.allows(.stop))
    }

    @Test func stoppingWaitsUntilVegaIsBusy() {
        let working = VegaMenuState(isOn: true, busy: true)
        #expect(working.showsItems)
        #expect(working.allows(.ask))
        #expect(working.allows(.stop))
    }

    @Test func theMenuTitlesSayWhatHappens() {
        #expect(VegaMenuCommand.allCases.map(\.title) == ["Ask Vega to Do Something…", "Stop Vega"])
        #expect(VegaMenuState.dockAskTitle == "Ask Vega…")
    }
}
