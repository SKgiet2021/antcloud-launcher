import Testing
@testable import VegaKit

@Test func guessDeepForExactingWords() {
    #expect(Effort.guess("Draw a house in Paint") == .deep)
    #expect(Effort.guess("paint the title red") == .deep)
    #expect(Effort.guess("edit the video") == .deep)
    #expect(Effort.guess("compare the two folders") == .deep)
    #expect(Effort.guess("sort the files by date") == .deep)
    #expect(Effort.guess("fill in the spreadsheet") == .deep)
    #expect(Effort.guess("set up my email") == .deep)
    #expect(Effort.guess("Set up the printer") == .deep)
    #expect(Effort.guess("troubleshoot the wifi") == .deep)
    #expect(Effort.guess("do it step by step") == .deep)
    #expect(Effort.guess("read the form carefully") == .deep)
    #expect(Effort.guess("think before you click") == .deep)
    #expect(Effort.guess("video edit karo") == .deep)
    #expect(Effort.guess("do files compare karo") == .deep)
    #expect(Effort.guess("dhyan se karo") == .deep)
    #expect(Effort.guess("कृपया ध्यान से करो") == .deep)
}

@Test func guessDeepForLongOrManyPartTasks() {
    #expect(Effort.guess("open Chrome and then close it and then open Steam") == .deep)
    #expect(Effort.guess("open Chrome; close Chrome; mute") == .deep)
    #expect(Effort.guess("1. open Chrome\n2. close it\n3. mute the sound") == .deep)
    #expect(Effort.guess("1) open Chrome 2) close it 3) mute") == .deep)
    #expect(Effort.guess(String(repeating: "a", count: 221)) == .deep)
    #expect(Effort.guess(String(repeating: "a", count: 220)) == .normal)
    #expect(Effort.guess("First do it; then check") == .normal)
}

@Test func guessQuickForShortPlainCommands() {
    #expect(Effort.guess("Open Notepad") == .quick)
    #expect(Effort.guess("close the window") == .quick)
    #expect(Effort.guess("Start Steam") == .quick)
    #expect(Effort.guess("show me the desktop") == .quick)
    #expect(Effort.guess("mute the sound") == .quick)
    #expect(Effort.guess("pause the video") == .quick)
    #expect(Effort.guess("play the next song") == .quick)
    #expect(Effort.guess("unmute the speakers") == .quick)
    #expect(Effort.guess("Open the folder on the desktop please now") == .normal)
    #expect(Effort.guess("open Chrome and close it") == .normal)
    #expect(Effort.guess("Notepad kholo") == .quick)
    #expect(Effort.guess("window band karo") == .quick)
    #expect(Effort.guess("Chrome chalao") == .quick)
    #expect(Effort.guess("photo dikhao") == .quick)
    #expect(Effort.guess("नोटपैड खोलो") == .quick)
    #expect(Effort.guess("विंडो बंद करो") == .quick)
    #expect(Effort.guess("notepad kholo aur type karo") == .normal)
    #expect(Effort.guess("folder banao") == .normal)
    #expect(Effort.guess("फ़ाइल बनाओ") == .normal)
}

@Test func guessNormalAndWholeWordsOnly() {
    #expect(Effort.guess("find my file") == .normal)
    #expect(Effort.guess("delete that file") == .normal)
    #expect(Effort.guess("write a short email") == .normal)
    #expect(Effort.guess("OpenNotepad") == .normal)
    #expect(Effort.guess("redraw the picture") == .normal)
    #expect(Effort.guess("resort booking") == .normal)
    #expect(Effort.guess("bandar") == .normal)
    #expect(Effort.guess("search for band shirts") == .normal)
    #expect(Effort.guess("") == .normal)
}
