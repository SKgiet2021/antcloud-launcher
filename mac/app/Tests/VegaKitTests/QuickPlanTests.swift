import Foundation
import Testing
@testable import VegaKit

private func one(_ step: String, task: String = "Do it") throws -> QuickAct {
    let plan = try QuickPlan.read(["steps": "[\(step)]", "task": task])
    return try #require(plan.steps.first)
}

private func stepsJSON(_ steps: [[String: Any]]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: steps), as: UTF8.self)
}

private func failure(_ arguments: [String: String]) -> String {
    do {
        _ = try QuickPlan.read(arguments)
        return ""
    } catch let PilotError.brain(why) {
        return why
    } catch {
        return "\(error)"
    }
}

@Test func parametersFitTheVoiceTool() {
    #expect(QuickPlan.parameters.map(\.name) == ["steps", "task", "sure"])
    let descriptions = Dictionary(uniqueKeysWithValues: QuickPlan.parameters.map { ($0.name, $0.description) })
    let steps = descriptions["steps"] ?? ""
    for act in ["open", "site", "folder", "show", "close", "volume", "mute", "unmute", "type", "press", "scroll_down", "scroll_up", "click", "double_click"] {
        #expect(steps.contains("\"do\":\"\(act)\"") || steps.contains("\(act) "))
    }
    #expect(steps.contains("Notepad"))
    #expect(steps.contains("lofi"))
    #expect(steps.contains("ctrl+t"))
    #expect(steps.contains("Play"))
    #expect(steps.contains("do_on_pc"))
    let sure = descriptions["sure"] ?? ""
    #expect(sure.contains("\"yes\""))
    #expect(sure.contains("\"no\""))
    #expect(!(descriptions["task"] ?? "").isEmpty)
}

@Test func shapesDescribeStepsSchema() throws {
    let schema = try #require(QuickPlan.shapes["steps"])
    let root = try #require((try JSONSerialization.jsonObject(with: Data(schema.utf8))) as? [String: Any])
    #expect(root["type"] as? String == "array")
    #expect(root["minItems"] as? Int == 1)
    #expect(root["maxItems"] as? Int == 4)
    let items = try #require(root["items"] as? [String: Any])
    #expect(items["type"] as? String == "object")
    #expect(items["required"] as? [String] == ["do"])
    let properties = try #require(items["properties"] as? [String: Any])
    #expect(Set(properties.keys) == ["do", "name", "words", "keys", "enter", "percent", "pages"])
    let acts = try #require((properties["do"] as? [String: Any])?["enum"] as? [String])
    #expect(Set(acts) == ["open", "site", "folder", "show", "close", "volume", "mute", "unmute", "type", "press", "scroll_down", "scroll_up", "click", "double_click"])
    let types = ["do": "string", "name": "string", "words": "string", "keys": "string", "enter": "boolean", "percent": "integer", "pages": "integer"]
    for (name, type) in types {
        let property = try #require(properties[name] as? [String: Any])
        #expect(property["type"] as? String == type)
        #expect(!((property["description"] as? String) ?? "").isEmpty)
    }
}

@Test func readsEveryAct() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    #expect(try one(#"{"do":"open","name":"Notepad"}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"site","name":"YouTube","words":"lofi"}"#) == .site("YouTube", search: "lofi"))
    #expect(try one(#"{"do":"site","name":"YouTube"}"#) == .site("YouTube", search: nil))
    #expect(try one(#"{"do":"folder","name":"Downloads"}"#) == .folder("Downloads"))
    #expect(try one(#"{"do":"show","name":"Notepad"}"#) == .show("Notepad"))
    #expect(try one(#"{"do":"close","name":"Steam"}"#) == .close("Steam"))
    #expect(try one(#"{"do":"volume","percent":30}"#) == .volume(30))
    #expect(try one(#"{"do":"mute"}"#) == .mute(true))
    #expect(try one(#"{"do":"unmute"}"#) == .mute(false))
    #expect(try one(#"{"do":"type","words":"hello"}"#) == .type("hello", enter: false))
    #expect(try one(#"{"do":"type","words":"hello","enter":true}"#) == .type("hello", enter: true))
    #expect(try one(#"{"do":"press","keys":"ctrl+t"}"#) == .press(controlT))
    #expect(try one(#"{"do":"scroll_down"}"#) == .scroll(down: true, pages: 1))
    #expect(try one(#"{"do":"scroll_up","pages":3}"#) == .scroll(down: false, pages: 3))
    #expect(try one(#"{"do":"click","words":"Play"}"#) == .click("Play", double: false))
    #expect(try one(#"{"do":"double_click","words":"Steam"}"#) == .click("Steam", double: true))
}

@Test func readsListAndWrappedForms() throws {
    let list = try QuickPlan.read(["steps": #"[{"do":"open","name":"Notepad"},{"do":"type","words":"hello"}]"#, "task": "Write hello"])
    #expect(list.steps == [.open("Notepad"), .type("hello", enter: false)])
    let single = try QuickPlan.read(["steps": #"{"do":"open","name":"Notepad"}"#, "task": "Open Notepad"])
    #expect(single.steps == [.open("Notepad")])
    let wrapped = try QuickPlan.read(["steps": #"{"steps":[{"do":"mute"}]}"#, "task": "Mute"])
    #expect(wrapped.steps == [.mute(true)])
    let capital = try QuickPlan.read(["steps": #"{"Steps":[{"do":"unmute"}]}"#, "task": "Unmute"])
    #expect(capital.steps == [.mute(false)])
}

@Test func stripsCodeFences() throws {
    let fenced = "```json\n[{\"do\":\"open\",\"name\":\"Notepad\"}]\n```"
    #expect(try QuickPlan.read(["steps": fenced]).steps == [.open("Notepad")])
    let inline = "```json [{\"do\":\"mute\"}] ```"
    #expect(try QuickPlan.read(["steps": inline]).steps == [.mute(true)])
    let plain = "```\n{\"steps\":[{\"do\":\"unmute\"}]}\n```"
    #expect(try QuickPlan.read(["steps": plain]).steps == [.mute(false)])
}

@Test func readsLooseTypesAndCase() throws {
    #expect(try one(#"{"do":"volume","percent":"30"}"#) == .volume(30))
    #expect(try one(#"{"do":"scroll_down","pages":"2"}"#) == .scroll(down: true, pages: 2))
    #expect(try one(#"{"do":"type","words":"hello","enter":"true"}"#) == .type("hello", enter: true))
    #expect(try one(#"{"do":"type","words":"hello","enter":"false"}"#) == .type("hello", enter: false))
    #expect(try one(#"{"do":"Scroll Down","pages":"3"}"#) == .scroll(down: true, pages: 3))
    #expect(try one(#"{"DO":"DOUBLE CLICK","query":"Steam"}"#) == .click("Steam", double: true))
    #expect(try one(#"{"do":" open ","name":"Notepad"}"#) == .open("Notepad"))
}

@Test func readsSynonyms() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    let enterKey = try #require(KeyPress("enter"))
    #expect(try one(#"{"do":"open_app","app":"Notepad"}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"open_game","name":"Steam"}"#) == .open("Steam"))
    #expect(try one(#"{"do":"open_web","url":"youtube.com","query":"lofi"}"#) == .site("youtube.com", search: "lofi"))
    #expect(try one(#"{"do":"website","name":"YouTube"}"#) == .site("YouTube", search: nil))
    #expect(try one(#"{"do":"open_folder","folder":"Downloads"}"#) == .folder("Downloads"))
    #expect(try one(#"{"do":"focus","target":"Notepad"}"#) == .show("Notepad"))
    #expect(try one(#"{"do":"show_window","title":"Notepad"}"#) == .show("Notepad"))
    #expect(try one(#"{"do":"quit","name":"Steam"}"#) == .close("Steam"))
    #expect(try one(#"{"do":"exit","app":"Steam"}"#) == .close("Steam"))
    #expect(try one(#"{"do":"close_app","name":"Steam"}"#) == .close("Steam"))
    #expect(try one(#"{"do":"key","hotkey":"enter"}"#) == .press(enterKey))
    #expect(try one(#"{"do":"hotkey","key":"ctrl+t"}"#) == .press(controlT))
    #expect(try one(#"{"do":"write","text":"hello"}"#) == .type("hello", enter: false))
}

@Test func readsNearKeysAndTrimsNames() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    #expect(try one(#"{"do":"open","app":"  Notepad  "}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"open","title":"Notepad"}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"open","target":"Notepad"}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"open","url":"Notepad"}"#) == .open("Notepad"))
    #expect(try one(#"{"do":"type","text":"hello"}"#) == .type("hello", enter: false))
    #expect(try one(#"{"do":"type","query":"hello"}"#) == .type("hello", enter: false))
    #expect(try one(#"{"do":"click","text":"Play"}"#) == .click("Play", double: false))
    #expect(try one(#"{"do":"click","query":"  Play  "}"#) == .click("Play", double: false))
    #expect(try one(#"{"do":"press","key":"ctrl+t"}"#) == .press(controlT))
    #expect(try one(#"{"do":"site","title":"  YouTube  ","text":"  lofi  "}"#) == .site("YouTube", search: "lofi"))
}

@Test func keepsTypedTextExactly() throws {
    let exact = "line one\n  two spaces  \n\nend"
    let plan = try QuickPlan.read(["steps": try stepsJSON([["do": "type", "words": exact]])])
    #expect(plan.steps == [.type(exact, enter: false)])
    let spaced = try QuickPlan.read(["steps": try stepsJSON([["do": "type", "text": "  hello  "]])])
    #expect(spaced.steps == [.type("  hello  ", enter: false)])
}

@Test func rejectsBadStepsAndBlamesTheStep() {
    #expect(failure(["steps": ""]).contains("steps"))
    #expect(failure([:]).contains("steps"))
    #expect(!failure(["steps": "not json"]).isEmpty)
    #expect(!failure(["steps": "[]"]).isEmpty)
    #expect(!failure(["steps": "42"]).isEmpty)
    let missingDo = failure(["steps": #"[{"name":"Notepad"}]"#])
    #expect(missingDo.contains("Step 1"))
    #expect(missingDo.contains("do"))
    let unknown = failure(["steps": #"[{"do":"open","name":"Notepad"},{"do":"fly"}]"#])
    #expect(unknown.contains("Step 2"))
    #expect(unknown.contains("fly"))
    #expect(failure(["steps": #"[{"do":"open"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"open","name":"   "}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"type","words":""}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"type","words":"  \n "}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"site","words":"lofi"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"press"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"click"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"["open"]"#]).contains("Step 1"))
}

@Test func asksForPilotWhenTooManySteps() throws {
    let four = try QuickPlan.read(["steps": try stepsJSON(Array(repeating: ["do": "mute"], count: 4))])
    #expect(four.steps.count == 4)
    let why = failure(["steps": try stepsJSON(Array(repeating: ["do": "mute"], count: 5))])
    #expect(why.contains("do_on_pc"))
    #expect(why.contains("longer"))
}

@Test func readsOnlyWholeJSONNumbers() throws {
    #expect(try one(#"{"do":"volume","percent":30.0}"#) == .volume(30))
    #expect(failure(["steps": #"[{"do":"volume","percent":30.5}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"volume","percent":1e300}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"scroll_down","pages":1e300}]"#]).contains("Step 1"))
}

@Test func checksVolumeAndPages() throws {
    #expect(failure(["steps": #"[{"do":"volume","percent":-1}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"volume","percent":101}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"volume","percent":"loud"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"volume"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"scroll_down","pages":0}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"scroll_up","pages":11}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"scroll_up","pages":"many"}]"#]).contains("Step 1"))
    let edges = try QuickPlan.read(["steps": #"[{"do":"volume","percent":0},{"do":"volume","percent":100},{"do":"scroll_up","pages":10}]"#])
    #expect(edges.steps == [.volume(0), .volume(100), .scroll(down: false, pages: 10)])
}

@Test func checksTextAndNameLengths() throws {
    let longName = String(repeating: "a", count: 201)
    let whyName = failure(["steps": try stepsJSON([["do": "open", "name": longName]])])
    #expect(whyName.contains("Step 1"))
    #expect(whyName.contains("200"))
    let okName = String(repeating: "a", count: 200)
    let named = try QuickPlan.read(["steps": try stepsJSON([["do": "open", "name": okName]])])
    #expect(named.steps == [.open(okName)])
    let longText = String(repeating: "b", count: 4001)
    let whyText = failure(["steps": try stepsJSON([["do": "type", "words": longText]])])
    #expect(whyText.contains("Step 1"))
    #expect(whyText.contains("4000"))
    let okText = String(repeating: "b", count: 4000)
    let typed = try QuickPlan.read(["steps": try stepsJSON([["do": "type", "words": okText]])])
    #expect(typed.steps == [.type(okText, enter: false)])
}

@Test func checksPressKeys() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    let altF4 = try #require(KeyPress("alt+f4"))
    let enterKey = try #require(KeyPress("enter"))
    #expect(failure(["steps": #"[{"do":"press","keys":"ctrl+shift"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"press","keys":"banana"}]"#]).contains("Step 1"))
    #expect(failure(["steps": #"[{"do":"press","keys":"   "}]"#]).contains("Step 1"))
    #expect(try one(#"{"do":"press","keys":" ctrl+t "}"#) == .press(controlT))
    #expect(try one(#"{"do":"press","keys":"alt+f4"}"#) == .press(altF4))
    #expect(try one(#"{"do":"press","keys":"ENTER"}"#) == .press(enterKey))
}

@Test func buildsTaskFromStepsWhenMissing() throws {
    let two = try QuickPlan.read(["steps": #"[{"do":"open","name":"Notepad"},{"do":"type","words":"hello"}]"#])
    #expect(two.task == "Open Notepad, Type \"hello\"")
    let blank = try QuickPlan.read(["steps": #"[{"do":"mute"}]"#, "task": "   "])
    #expect(blank.task == "Mute the sound")
    let given = try QuickPlan.read(["steps": #"[{"do":"mute"}]"#, "task": "  Mute the sound on the PC  "])
    #expect(given.task == "Mute the sound on the PC")
    let long = String(repeating: "z", count: 60)
    let typed = try QuickPlan.read(["steps": try stepsJSON([["do": "type", "words": long]])])
    #expect(typed.task == "Type \"\(long)\"")
}

@Test func describesActsInPlainEnglish() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    let altF4 = try #require(KeyPress("alt+f4"))
    let enterKey = try #require(KeyPress("enter"))
    #expect(QuickAct.open("Notepad").text == "Open Notepad")
    #expect(QuickAct.site("YouTube", search: "lofi").text == "Search YouTube for \"lofi\"")
    #expect(QuickAct.site("YouTube", search: nil).text == "Open YouTube")
    #expect(QuickAct.folder("Downloads").text == "Open folder Downloads")
    #expect(QuickAct.show("Notepad").text == "Show Notepad")
    #expect(QuickAct.close("Steam").text == "Close Steam")
    #expect(QuickAct.volume(30).text == "Set the volume to 30%")
    #expect(QuickAct.mute(true).text == "Mute the sound")
    #expect(QuickAct.mute(false).text == "Unmute the sound")
    #expect(QuickAct.type("hello", enter: false).text == "Type \"hello\"")
    #expect(QuickAct.type("hello", enter: true).text == "Type \"hello\" and press Enter")
    #expect(QuickAct.press(controlT).text == "Press Ctrl+T")
    #expect(QuickAct.press(altF4).text == "Press Alt+F4")
    #expect(QuickAct.press(enterKey).text == "Press Enter")
    #expect(QuickAct.scroll(down: true, pages: 1).text == "Scroll down")
    #expect(QuickAct.scroll(down: false, pages: 2).text == "Scroll up 2 pages")
    #expect(QuickAct.click("Play", double: false).text == "Click \"Play\"")
    #expect(QuickAct.click("Steam", double: true).text == "Double-click \"Steam\"")
}

@Test func cutsLongTypedTextInLabels() {
    let long = String(repeating: "x", count: 60)
    #expect(QuickAct.type(long, enter: false).text == "Type \"\(String(repeating: "x", count: 40))\"")
    let plan = QuickPlan(steps: [.open("Notepad"), .type("hello", enter: false)], task: "Open Notepad and type hello")
    #expect(plan.text == "Open Notepad, Type \"hello\"")
    let short = String(repeating: "y", count: 40)
    #expect(QuickAct.type(short, enter: true).text == "Type \"\(short)\" and press Enter")
}
