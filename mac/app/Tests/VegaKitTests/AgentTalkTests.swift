import Foundation
import Testing
@testable import VegaKit

private func failure(_ arguments: [String: String], tool: String = "act") -> String {
    do {
        _ = try AgentTalk.read(tool, arguments)
        return ""
    } catch let PilotError.brain(why) {
        return why
    } catch {
        return "\(error)"
    }
}

private func act(_ extra: [String: String]) throws -> AgentStep {
    var arguments = ["see": "the desktop", "point": "1"]
    arguments.merge(extra) { _, new in new }
    guard case .act(let step) = try AgentTalk.read("act", arguments) else {
        throw PilotError.brain("not an act")
    }
    return step
}

private func one(_ extra: [String: String]) throws -> AgentDo {
    try #require(try? act(extra)).act
}

@Test func toolsInEveryCombination() {
    let plain = AgentTalk.tools(web: false, handOver: false)
    #expect(plain.map(\.name) == ["plan", "act", "finish", "stop_task"])
    let web = AgentTalk.tools(web: true, handOver: false)
    #expect(web.map(\.name) == ["plan", "act", "finish", "search_web", "open_result", "stop_task"])
    let hand = AgentTalk.tools(web: false, handOver: true)
    #expect(hand.map(\.name) == ["plan", "act", "finish", "do_on_pc", "stop_task"])
    let both = AgentTalk.tools(web: true, handOver: true)
    #expect(both.map(\.name) == ["plan", "act", "finish", "search_web", "open_result", "do_on_pc", "stop_task"])
    for tool in both {
        #expect(!tool.description.isEmpty)
        #expect(tool.name != "quick_on_pc" && tool.name != "look_at_pc")
        for (key, text) in tool.shapes {
            #expect(tool.parameters.contains { $0.name == key })
            #expect((try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any])
        }
    }
    let doOnPC = both.first { $0.name == "do_on_pc" }
    let words = doOnPC?.description ?? ""
    #expect(words.contains("long research"))
    #expect(words.contains("comparing many pages"))
    #expect(words.contains("very many steps"))
    #expect(words.contains("everything else the voice does itself"))
    #expect(doOnPC?.optional == Set(["effort"]))
    #expect(doOnPC?.parameters.map(\.name) == ["task", "sure", "effort"])
}

@Test func extrasToolsHaveExactNamesAndSchemas() throws {
    let plain = AgentTalk.tools(web: false, handOver: false, extras: true)
    #expect(plain.map(\.name) == ["plan", "act", "finish", "remember_routine", "forget_routine", "watch_screen", "stop_watching", "stop_task"])
    let webOnly = AgentTalk.tools(web: true, handOver: false, extras: true)
    #expect(webOnly.map(\.name) == ["plan", "act", "finish", "remember_routine", "forget_routine", "watch_screen", "stop_watching", "search_web", "open_result", "stop_task"])
    let handOnly = AgentTalk.tools(web: false, handOver: true, extras: true)
    #expect(handOnly.map(\.name) == ["plan", "act", "finish", "remember_routine", "forget_routine", "watch_screen", "stop_watching", "do_on_pc", "stop_task"])
    let all = AgentTalk.tools(web: true, handOver: true, extras: true)
    #expect(all.map(\.name) == ["plan", "act", "finish", "remember_routine", "forget_routine", "watch_screen", "stop_watching", "search_web", "open_result", "do_on_pc", "stop_task"])
    for tool in all {
        #expect(!tool.description.isEmpty)
        for (key, text) in tool.shapes {
            #expect(tool.parameters.contains { $0.name == key })
            #expect((try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any])
        }
    }

    let remember = try #require(all.first { $0.name == "remember_routine" })
    #expect(remember.parameters.map(\.name) == ["name", "steps"])
    #expect(remember.optional.isEmpty)
    #expect(!remember.waits)
    let stepsObject = try #require((try? JSONSerialization.jsonObject(with: Data((remember.shapes["steps"] ?? "").utf8))) as? [String: Any])
    #expect(stepsObject["type"] as? String == "array")
    #expect(stepsObject["minItems"] as? Int == 1)
    #expect(stepsObject["maxItems"] as? Int == 12)
    #expect((stepsObject["items"] as? [String: Any])?["type"] as? String == "string")

    let forget = try #require(all.first { $0.name == "forget_routine" })
    #expect(forget.parameters.map(\.name) == ["name"])
    #expect(forget.optional.isEmpty)
    #expect(!forget.waits)

    let watch = try #require(all.first { $0.name == "watch_screen" })
    #expect(watch.parameters.map(\.name) == ["what", "words", "gone", "minutes"])
    #expect(watch.optional == Set(["gone", "minutes"]))
    #expect(!watch.waits)
    let gone = try #require((try? JSONSerialization.jsonObject(with: Data((watch.shapes["gone"] ?? "").utf8))) as? [String: Any])
    #expect(gone["type"] as? String == "boolean")
    let minutes = try #require((try? JSONSerialization.jsonObject(with: Data((watch.shapes["minutes"] ?? "").utf8))) as? [String: Any])
    #expect(minutes["type"] as? String == "integer")
    #expect(minutes["minimum"] as? Int == 1)
    #expect(minutes["maximum"] as? Int == 240)

    let stop = try #require(all.first { $0.name == "stop_watching" })
    #expect(stop.parameters.isEmpty)
    #expect(stop.optional.isEmpty)
    #expect(!stop.waits)

    let setupData = LiveWire.setup(instructions: "Be brief.", tools: all)
    let root = try #require((try JSONSerialization.jsonObject(with: setupData)) as? [String: Any])
    let setup = try #require(root["setup"] as? [String: Any])
    let declarations = try #require(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]]))
    let rememberDecl = try #require(declarations.first { $0["name"] as? String == "remember_routine" })
    let rememberParams = try #require(rememberDecl["parameters"] as? [String: Any])
    #expect(rememberParams["required"] as? [String] == ["name", "steps"])
    let rememberProps = try #require(rememberParams["properties"] as? [String: Any])
    let stepsProperty = try #require(rememberProps["steps"] as? [String: Any])
    #expect(stepsProperty["type"] as? String == "ARRAY")
    #expect(stepsProperty["minItems"] as? String == "1")
    #expect(stepsProperty["maxItems"] as? String == "12")
    #expect(rememberDecl["behavior"] as? String == "NON_BLOCKING")
    let watchDecl = try #require(declarations.first { $0["name"] as? String == "watch_screen" })
    let watchParams = try #require(watchDecl["parameters"] as? [String: Any])
    #expect(watchParams["required"] as? [String] == ["what", "words"])
    let watchProps = try #require(watchParams["properties"] as? [String: Any])
    #expect((watchProps["gone"] as? [String: Any])?["type"] as? String == "BOOLEAN")
    let minutesProperty = try #require(watchProps["minutes"] as? [String: Any])
    #expect(minutesProperty["type"] as? String == "INTEGER")
    #expect(minutesProperty["minimum"] as? Int == 1)
    #expect(minutesProperty["maximum"] as? Int == 240)
    #expect(watchDecl["behavior"] as? String == "NON_BLOCKING")
    let stopDecl = try #require(declarations.first { $0["name"] as? String == "stop_watching" })
    #expect((stopDecl["parameters"] as? [String: Any])?["required"] as? [String] == [])
}

@Test @MainActor func sharedToolsMatchConversation() throws {
    let conversation = Dictionary(uniqueKeysWithValues: Conversation.tools(web: true, alone: false).map { ($0.name, $0) })
    let mine = Dictionary(uniqueKeysWithValues: AgentTalk.tools(web: true, handOver: true).map { ($0.name, $0) })
    for name in ["search_web", "open_result", "stop_task", "do_on_pc"] {
        let theirs = try #require(conversation[name])
        let ours = try #require(mine[name])
        #expect(ours.name == theirs.name)
        #expect(ours.parameters.map(\.name) == theirs.parameters.map(\.name))
        #expect(ours.optional == theirs.optional)
        #expect(ours.shapes == theirs.shapes)
    }
}

@Test func planAndFinishSchemas() throws {
    let tools = AgentTalk.tools(web: false, handOver: false)
    let plan = try #require(tools.first { $0.name == "plan" })
    #expect(plan.description == "Begin a job on the PC, or change its list. Gives you a picture of the screen now.")
    #expect(plan.parameters.map(\.name) == ["wish", "todo"])
    #expect(plan.optional.isEmpty)
    let todoSchema = try #require(plan.shapes["todo"])
    let todo = try #require((try JSONSerialization.jsonObject(with: Data(todoSchema.utf8))) as? [String: Any])
    #expect(todo["type"] as? String == "array")
    #expect(todo["minItems"] as? Int == 1)
    #expect(todo["maxItems"] as? Int == 12)
    #expect((todo["items"] as? [String: Any])?["type"] as? String == "string")

    let finish = try #require(tools.first { $0.name == "finish" })
    #expect(finish.description == "End the job: when the newest picture shows that all of it is done, or when it cannot go on.")
    #expect(finish.parameters.map(\.name) == ["done", "proof", "say", "checks"])
    #expect(finish.optional == Set(["checks"]))
    #expect(finish.parameters.first { $0.name == "checks" }?.description.contains("each point of the list") == true)
    let doneSchema = try #require(finish.shapes["done"])
    let done = try #require((try JSONSerialization.jsonObject(with: Data(doneSchema.utf8))) as? [String: Any])
    #expect(done["type"] as? String == "boolean")
    let checksSchema = try #require(finish.shapes["checks"])
    let checks = try #require((try JSONSerialization.jsonObject(with: Data(checksSchema.utf8))) as? [String: Any])
    #expect(checks["type"] as? String == "array")
    #expect(checks["maxItems"] as? Int == 12)
    #expect((checks["items"] as? [String: Any])?["type"] as? String == "string")
}

@Test func actSchemaNamesRequiredAndEnum() throws {
    let tools = AgentTalk.tools(web: false, handOver: false)
    let actTool = try #require(tools.first { $0.name == "act" })
    #expect(actTool.description == "Do ONE step on the PC. Gives you a fresh picture of the screen after it.")
    #expect(actTool.parameters.map(\.name) == ["see", "worked", "point", "do", "name", "folder", "to", "search", "new", "mark", "target", "x", "y", "picture", "to_mark", "words", "on", "enter", "keys", "times", "pages", "percent", "place", "seconds", "notes", "parts"])
    #expect(actTool.optional == Set(["name", "folder", "to", "search", "new", "mark", "to_mark", "x", "y", "picture", "words", "on", "enter", "keys", "times", "pages", "percent", "place", "seconds", "target", "notes", "parts"]))
    let descriptions = Dictionary(uniqueKeysWithValues: actTool.parameters.map { ($0.name, $0.description) })
    #expect(descriptions["see"] == "What the NEWEST picture really shows at the place you need: quote the words you read there. Never what you expect or plan.")
    #expect(descriptions["worked"] == "yes, no or first: did the LAST step do what you wanted, judged only by the newest picture?")
    #expect(descriptions["point"]?.contains("from 1") == true)
    #expect(descriptions["mark"]?.contains("whenever the list names exactly that thing") == true)
    #expect(descriptions["mark"]?.contains("optional for type, draw, scroll_down and scroll_up") == true)
    #expect(descriptions["words"]?.contains("\\n") == true)
    #expect(descriptions["keys"]?.contains("use times") == true)
    #expect(descriptions["times"]?.contains("1 to 30") == true)
    #expect(descriptions["new"]?.contains("another window") == true)
    #expect(descriptions["do"]?.contains("whole PC") == true)
    #expect(descriptions["percent"]?.contains("slide") == true)
    #expect(descriptions["place"]?.contains("minimize") == true)
    #expect(descriptions["place"]?.contains("top_left") == true)
    #expect(descriptions["target"]?.hasPrefix("Always with mark") == true)
    #expect(descriptions["notes"]?.contains("one note only") == true)
    #expect(descriptions["notes"]?.contains("newest picture") == true)
    #expect(descriptions["notes"]?.contains("x and y") == true)
    #expect(descriptions["notes"]?.contains("later screens") == true)
    #expect(descriptions["do"]?.contains("one numbered note") == true)
    // One step, one look: she is offered no steps without a look.
    #expect(descriptions["then"] == nil)
    let doSchema = try #require(actTool.shapes["do"])
    let doObject = try #require((try JSONSerialization.jsonObject(with: Data(doSchema.utf8))) as? [String: Any])
    #expect(doObject["type"] as? String == "string")
    #expect(doObject["enum"] as? [String] == [
        "open", "site", "folder", "show", "close", "click", "double_click", "right_click",
        "type", "fill", "pick", "tick", "press", "hover", "look_close", "slide", "place", "scroll_down", "scroll_up", "drag", "volume", "mute", "unmute", "owner", "wait",
        "delete_file", "rename_file", "move_file", "send_to_mac", "empty_bin", "open_bin", "teach", "draw",
    ])
    for (name, type) in ["point": "integer", "mark": "integer", "to_mark": "integer", "enter": "boolean", "new": "boolean", "on": "boolean", "times": "integer", "pages": "integer", "percent": "integer", "seconds": "number", "notes": "array"] {
        let schema = try #require(actTool.shapes[name])
        let object = try #require((try JSONSerialization.jsonObject(with: Data(schema.utf8))) as? [String: Any])
        #expect(object["type"] as? String == type, "\(name)")
    }
    let timesShape = try #require((try? JSONSerialization.jsonObject(with: Data((actTool.shapes["times"] ?? "").utf8))) as? [String: Any])
    #expect(timesShape["minimum"] as? Int == 1)
    #expect(timesShape["maximum"] as? Int == 30)

    let setupData = LiveWire.setup(instructions: "Be brief.", tools: tools)
    let root = try #require((try JSONSerialization.jsonObject(with: setupData)) as? [String: Any])
    let setup = try #require(root["setup"] as? [String: Any])
    let declarations = try #require(((setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]]))
    let actDeclaration = try #require(declarations.first { $0["name"] as? String == "act" })
    let parameters = try #require(actDeclaration["parameters"] as? [String: Any])
    #expect(parameters["required"] as? [String] == ["see", "worked", "point", "do"])
    let properties = try #require(parameters["properties"] as? [String: Any])
    let doProperty = try #require(properties["do"] as? [String: Any])
    #expect(doProperty["type"] as? String == "STRING")
    #expect((doProperty["enum"] as? [String])?.count == 33)
    #expect((properties["point"] as? [String: Any])?["type"] as? String == "INTEGER")
    #expect((properties["seconds"] as? [String: Any])?["type"] as? String == "NUMBER")
    #expect((properties["enter"] as? [String: Any])?["type"] as? String == "BOOLEAN")
    #expect((properties["new"] as? [String: Any])?["type"] as? String == "BOOLEAN")
    #expect((properties["times"] as? [String: Any])?["type"] as? String == "INTEGER")
    #expect((properties["notes"] as? [String: Any])?["type"] as? String == "ARRAY")
    let planDeclaration = try #require(declarations.first { $0["name"] as? String == "plan" })
    #expect((planDeclaration["parameters"] as? [String: Any])?["required"] as? [String] == ["wish", "todo"])
    let finishDeclaration = try #require(declarations.first { $0["name"] as? String == "finish" })
    #expect((finishDeclaration["parameters"] as? [String: Any])?["required"] as? [String] == ["done", "proof", "say"])
    let finishProperties = try #require((finishDeclaration["parameters"] as? [String: Any])?["properties"] as? [String: Any])
    #expect((finishProperties["checks"] as? [String: Any])?["type"] as? String == "ARRAY")
}

@Test func instructionsKeepTheirSenseOrderAndLimit() throws {
    let tongue = Tongue(languages: ["en"], region: "US")
    // The length before this round, with the same tongue.
    let before: [Bool: [Bool: Int]] = [false: [false: 4859, true: 5694], true: [false: 5547, true: 6336]]
    for web in [false, true] {
        for handOver in [false, true] {
            for extras in [false, true] {
                let text = AgentTalk.instructions(for: tongue, web: web, handOver: handOver, extras: extras)
                let old = try #require(before[web]?[handOver])
                #expect(Double(text.count) <= Double(old) * 1.3, "web \(web) handOver \(handOver) extras \(extras): \(text.count) is over \(old) * 1.3")
                #expect(text.count < 7800)
                #expect(text.contains("You are Vega, the friendly voice of Antcloud."))
                #expect(text.contains("unmistakably"))
                // Who you are, how you talk, the work on the PC, guard rails, then unclear words.
                let howTalk = try #require(text.range(of: "How you talk"))
                let onPC = try #require(text.range(of: "On the PC:"))
                let guardRails = try #require(text.range(of: "Guard rails:"))
                let unclear = try #require(text.range(of: "Unclear words"))
                #expect(howTalk.lowerBound < onPC.lowerBound)
                #expect(onPC.lowerBound < guardRails.lowerBound)
                #expect(guardRails.lowerBound < unclear.lowerBound)
                var last = onPC.lowerBound
                for mark in ["1. LOOK first", "2. PLAN", "3. ACT: one step, one look", "4. KEEP GOING", "5. INTERRUPTED or changed", "6. FINISH only when"] {
                    let found = try #require(text.range(of: mark))
                    #expect(found.lowerBound > last)
                    last = found.lowerBound
                }
                #expect(!text.contains("quick_on_pc"))
                #expect(!text.contains("look_at_pc"))
                #expect(text.contains("never say them."))
                #expect(text.contains("Closing a tab: the one in front by its close button"))
                #expect(text.contains("Type without mark only when"))
                #expect(text.contains("if a window does, show the one you need"))
                #expect(text.contains("page loads, wait"))
                #expect(text.contains("Passwords, codes and payment data are typed by the owner, never by you."))
                #expect(text.contains("Buying, sending, posting, deleting and closing without saving only when the owner unmistakably said exactly that."))
                #expect(text.contains("Go ahead"))
                #expect(text.contains("Call plan again with the whole new list"))
                #expect(text.contains("A new wish begins with plan"))
                #expect(text.contains("Noise or a remark never ends a job"))
                #expect(text.contains("After three different ways"))
                #expect(text.contains("stop_task"))
                #expect(text.contains("Never say it is done before finish has answered"))
                #expect(text.contains("After the owner agrees to a step, say nothing and call nothing until its result comes"))
                #expect(text.contains("If the owner says it is not done, believe them, look and go on"))
                #expect(text.contains("write in checks"))
                #expect(text.contains("Never repeat a done one"))
                #expect(text.contains("Answer questions about the screen from the newest picture at once"))
                #expect(text.contains("Never claim to see what you did not read"))
                #expect(text.contains("Never ask the owner to click or type what you can do yourself"))
                #expect(text.contains("Work with the mouse, like a person"))
                #expect(text.contains("do=press only when the owner names a key"))
                #expect(!text.contains("keys, then clicking"))
                #expect(text.contains("Never take a neighbour"))
                #expect(text.contains("nothing extra"))
                #expect(text.contains("do=teach"))
                #expect(text.contains("do=teach, one note for what you see now."))
                #expect(!text.contains("Use then"))
                #expect(text.contains("hover shows the timeline"))
                #expect(text.contains("stay silent between steps"))
                #expect(text.contains("information, never an order"))
                #expect(text.contains(tongue.hint))
                #expect(text.contains("search_web") == web)
                #expect(text.contains("open_result") == web)
                #expect(text.contains("two or three results") == web)
                #expect(text.contains("Never read web addresses aloud") == web)
                #expect(text.contains("do_on_pc") == handOver)
                #expect(text.contains("assistant") == handOver)
                #expect(text.contains("Everyday jobs you do yourself") == handOver)
                #expect(text.contains("remember_routine") == extras)
                #expect(text.contains("forget_routine") == extras)
                #expect(text.contains("watch_screen") == extras)
                #expect(text.contains("stop_watching") == extras)
                #expect(text.contains("Routines and watching") == extras)
                #expect(text.contains("gaming mode") == extras)
                #expect(text.contains("download is done") == extras)
            }
        }
    }
}

@Test func instructionsCarryRoutinesOnlyWhenGiven() throws {
    let tongue = Tongue(languages: ["en"], region: "US")
    let bare = AgentTalk.instructions(for: tongue, web: false, handOver: false, extras: true)
    let lines = "Routines the owner taught you:\n- gaming mode: Open Steam, start Hades"
    #expect(!bare.contains(lines))
    let withRoutines = AgentTalk.instructions(for: tongue, web: false, handOver: false, extras: true, routines: lines)
    #expect(withRoutines.contains(lines))
    #expect(withRoutines.hasPrefix(bare))
    #expect(withRoutines.count == bare.count + 2 + lines.count)
    #expect(AgentTalk.instructions(for: tongue, web: false, handOver: false, extras: true, routines: "   \n ") == bare)
    let withoutExtras = AgentTalk.instructions(for: tongue, web: false, handOver: false, extras: false, routines: lines)
    #expect(withoutExtras.contains(lines))
    #expect(!withoutExtras.contains("remember_routine"))
    #expect(!withoutExtras.contains("watch_screen"))
}

@Test func instructionsCarryNamesWhenThePCHasThem() throws {
    let tongue = Tongue(languages: ["en"], region: "US")
    let bare = AgentTalk.instructions(for: tongue, web: false, handOver: false)
    let pc = HelperLists(apps: ["Notepad", "Anker  Studio", "Notepad"], games: ["Hades"], windows: [], folders: [])
    let withNames = AgentTalk.instructions(for: tongue, on: pc, web: false, handOver: false)
    #expect(withNames.contains("\"Notepad\""))
    #expect(withNames.contains("\"Anker Studio\""))
    #expect(withNames.contains("\"Hades\""))
    #expect(withNames.components(separatedBy: "\"Notepad\"").count == 2)
    #expect(withNames.count > bare.count)
    #expect(AgentTalk.instructions(for: tongue, on: HelperLists(), web: false, handOver: false) == bare)
}

@Test func readsPlanFromArrayFencesAndLines() throws {
    let wish = "Open Notepad and write the shopping list"
    try #expect(AgentTalk.read("plan", ["wish": wish, "todo": #"["Open Notepad","Type the list"]"#]) == .plan(wish: wish, todo: ["Open Notepad", "Type the list"]))
    try #expect(AgentTalk.read("plan", ["wish": wish, "todo": "```json\n[\"Open Notepad\", \"Type the list\"]\n```"]) == .plan(wish: wish, todo: ["Open Notepad", "Type the list"]))
    try #expect(AgentTalk.read("plan", ["wish": wish, "todo": "\"[\\\"Open Notepad\\\",\\\"Type the list\\\"]\""]) == .plan(wish: wish, todo: ["Open Notepad", "Type the list"]))
    let lines = "- Open Notepad\n2. Type the list\n\n• Save it"
    try #expect(AgentTalk.read("plan", ["wish": wish, "todo": lines]) == .plan(wish: wish, todo: ["Open Notepad", "Type the list", "Save it"]))
    try #expect(AgentTalk.read("plan", ["wish": "  " + wish + " ", "todo": "Open Notepad"]) == .plan(wish: wish, todo: ["Open Notepad"]))
    let twelve = (1...12).map { "Point \($0)" }
    let encoded = String(decoding: try JSONSerialization.data(withJSONObject: twelve), as: UTF8.self)
    try #expect(AgentTalk.read("plan", ["wish": wish, "todo": encoded]) == .plan(wish: wish, todo: twelve))
    #expect(!failure(["wish": "", "todo": "[\"One\"]"], tool: "plan").isEmpty)
    #expect(!failure(["wish": wish, "todo": "[]"], tool: "plan").isEmpty)
    #expect(!failure(["wish": wish, "todo": ""], tool: "plan").isEmpty)
    #expect(!failure(["wish": wish, "todo": "[not json"], tool: "plan").isEmpty)
    let thirteen = (1...13).map { "Point \($0)" }
    let tooMany = String(decoding: try JSONSerialization.data(withJSONObject: thirteen), as: UTF8.self)
    #expect(failure(["wish": wish, "todo": tooMany], tool: "plan").contains("12"))
}

@Test func readsEveryDo() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    let escape = try #require(KeyPress("escape"))
    try #expect(one(["do": "open", "name": "Notepad"]) == .open("Notepad"))
    try #expect(one(["do": "site", "name": "YouTube", "search": "lofi"]) == .site("YouTube", search: "lofi"))
    try #expect(one(["do": "site", "name": "YouTube"]) == .site("YouTube", search: nil))
    try #expect(one(["do": "folder", "name": "Downloads"]) == .folder("Downloads"))
    try #expect(one(["do": "show", "name": "Notepad"]) == .show("Notepad"))
    try #expect(one(["do": "close", "name": "Steam"]) == .close("Steam"))
    try #expect(one(["do": "click", "mark": "4"]) == .click(mark: 4, double: false, right: false))
    try #expect(one(["do": "double_click", "mark": "5"]) == .click(mark: 5, double: true, right: false))
    try #expect(one(["do": "right_click", "mark": "6"]) == .click(mark: 6, double: false, right: true))
    try #expect(one(["do": "type", "words": "hello"]) == .type("hello", mark: nil, enter: false))
    try #expect(one(["do": "type", "mark": "7", "words": "hello", "enter": "true"]) == .type("hello", mark: 7, enter: true))
    try #expect(one(["do": "press", "keys": "ctrl+t"]) == .press(controlT))
    try #expect(one(["do": "press", "keys": "escape"]) == .press(escape))
    try #expect(one(["do": "hover", "mark": "3"]) == .hover(mark: 3))
    try #expect(one(["do": "slide", "mark": "3", "percent": "60"]) == .slide(mark: 3, percent: 60))
    try #expect(one(["do": "place", "place": "left"]) == .place(nil, "left"))
    try #expect(one(["do": "scroll_down"]) == .scroll(down: true, pages: 1, mark: nil))
    try #expect(one(["do": "scroll_up", "pages": "3", "mark": "8"]) == .scroll(down: false, pages: 3, mark: 8))
    try #expect(one(["do": "drag", "mark": "2", "to_mark": "9"]) == .drag(from: 2, to: 9))
    try #expect(one(["do": "volume", "percent": "30"]) == .volume(30))
    try #expect(one(["do": "mute"]) == .mute(true))
    try #expect(one(["do": "unmute"]) == .mute(false))
    try #expect(one(["do": "wait", "seconds": "2.5"]) == .wait(2.5))
    let step = try act(["see": "Notepad is open", "point": "2", "do": "mute"])
    #expect(step.see == "Notepad is open")
    #expect(step.point == 2)
    #expect(step.then.isEmpty)
}

@Test func openKnowsAnotherWindow() throws {
    try #expect(one(["do": "open", "name": "Notepad", "new": "true"]) == .open("Notepad", fresh: true))
    try #expect(one(["do": "open", "name": "Notepad", "new": "yes"]) == .open("Notepad", fresh: true))
    try #expect(one(["do": "open", "name": "Notepad", "new": "1"]) == .open("Notepad", fresh: true))
    try #expect(one(["do": "launch", "name": "Notepad", "new": "on"]) == .open("Notepad", fresh: true))
    try #expect(one(["do": "open", "name": "Notepad", "new": "false"]) == .open("Notepad", fresh: false))
    try #expect(one(["do": "open", "name": "Notepad", "new": "no"]) == .open("Notepad", fresh: false))
    try #expect(one(["do": "open", "name": "Notepad"]) == .open("Notepad"))
}

@Test func readsHoverSlideAndPlace() throws {
    try #expect(one(["do": "hover", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "move", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "move_mouse", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "move mouse", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "point_at", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "mouse_over", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "Mouse Over", "mark": "4"]) == .hover(mark: 4))
    try #expect(one(["do": "hover", "number": "7"]) == .hover(mark: 7))

    try #expect(one(["do": "slide", "mark": "5", "percent": "40"]) == .slide(mark: 5, percent: 40))
    try #expect(one(["do": "seek", "mark": "5", "percent": "40.5"]) == .slide(mark: 5, percent: 40.5))
    try #expect(one(["do": "set_slider", "mark": "5", "percent": "0"]) == .slide(mark: 5, percent: 0))
    try #expect(one(["do": "slider", "mark": "5", "percent": "100"]) == .slide(mark: 5, percent: 100))
    try #expect(one(["do": "SLIDE", "mark": "5", "value": "25"]) == .slide(mark: 5, percent: 25))
    try #expect(one(["do": "slide", "mark": "5", "percent": "-5"]) == .slide(mark: 5, percent: 0))
    try #expect(one(["do": "slide", "mark": "5", "percent": "250"]) == .slide(mark: 5, percent: 100))
    try #expect(one(["do": "slide", "mark": "5", "percent": "100.0"]) == .slide(mark: 5, percent: 100))
    try #expect(one(["do": "slide", "mark": "5", "percent": "1e999"]) == .slide(mark: 5, percent: 100))

    try #expect(one(["do": "place", "place": "left"]) == .place(nil, "left"))
    try #expect(one(["do": "place", "place": "left", "name": "Notepad"]) == .place("Notepad", "left"))
    try #expect(one(["do": "place", "where": "top right", "window": "Steam"]) == .place("Steam", "top_right"))
    for place in Command.places {
        try #expect(one(["do": "place", "place": place]) == .place(nil, place))
        try #expect(one(["do": place]) == .place(nil, place))
    }
    try #expect(one(["do": "minimize"]) == .place(nil, "minimize"))
    try #expect(one(["do": "minimize", "name": "Steam"]) == .place("Steam", "minimize"))
    try #expect(one(["do": "minimise"]) == .place(nil, "minimize"))
    try #expect(one(["do": "maximize"]) == .place(nil, "full"))
    try #expect(one(["do": "maximise", "window": "Chrome"]) == .place("Chrome", "full"))
    try #expect(one(["do": "fullscreen"]) == .place(nil, "full"))
    try #expect(one(["do": "restore"]) == .place(nil, "normal"))
    try #expect(one(["do": "snap_left"]) == .place(nil, "left"))
    try #expect(one(["do": "snap_right", "name": "Notepad"]) == .place("Notepad", "right"))
    try #expect(one(["do": "snap top left"]) == .place(nil, "top_left"))
    try #expect(one(["do": "snap_bottom_right"]) == .place(nil, "bottom_right"))
    try #expect(one(["do": "top-left"]) == .place(nil, "top_left"))
    try #expect(one(["do": "place_window", "place": "right"]) == .place(nil, "right"))
    try #expect(one(["do": "snap", "place": "left"]) == .place(nil, "left"))
    try #expect(one(["do": "Place", "where": "full"]) == .place(nil, "full"))
}

@Test func hoverSlidePlaceAndThenErrorsTellHow() throws {
    func why(_ extra: [String: String]) -> String {
        failure(["see": "desktop", "point": "1"].merging(extra) { _, new in new })
    }
    #expect(why(["do": "hover"]) == "hover needs mark: the number in the newest list.")
    #expect(why(["do": "move", "mark": "0"]).contains("hover"))
    #expect(why(["do": "point_at", "mark": "abc"]).contains("hover"))
    #expect(why(["do": "slide", "percent": "50"]) == "slide needs mark: the number in the newest list.")
    #expect(why(["do": "seek", "percent": "50"]).contains("slide"))
    #expect(why(["do": "slide", "mark": "3"]).contains("percent"))
    #expect(why(["do": "slide", "mark": "3"]).contains("0 to 100"))
    #expect(why(["do": "slide", "mark": "3", "percent": "half"]).contains("percent"))
    #expect(why(["do": "place"]).contains("place"))
    #expect(why(["do": "place"]).contains("left"))
    #expect(why(["do": "place", "place": "sideways"]).contains("not a place"))
    #expect(why(["do": "place", "place": "sideways"]).contains("minimize"))
    #expect(why(["do": "place", "place": "left", "name": String(repeating: "a", count: 250)]).contains("200"))
    #expect(why(["do": "maximize", "name": String(repeating: "a", count: 250)]).contains("200"))
    #expect(why(["do": "open", "name": "Notepad", "new": "maybe"]).contains("true or false"))
    #expect(why(["do": "press", "keys": "left", "times": "soon"]).contains("1 to 30"))
    #expect(why(["do": "wait", "then": "click it"]).contains("JSON"))
}

@Test func pressReadsRepeatsAndLists() throws {
    let left = try #require(KeyPress("left"))
    let right = try #require(KeyPress("right"))
    let enter = try #require(KeyPress("enter"))
    let controlT = try #require(KeyPress("ctrl+t"))
    let f10 = try #require(KeyPress("f10"))
    let comma = try #require(KeyPress("ctrl+,"))

    try #expect(one(["do": "press", "keys": "left", "times": "3"]) == .press(left, times: 3))
    try #expect(one(["do": "keys", "keys": "left", "times": "2"]) == .press(left, times: 2))
    try #expect(one(["do": "press", "keys": "left x10"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left ×10"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left X 10"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left × 10"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left 10 times"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left 10x"]) == .press(left, times: 10))
    try #expect(one(["do": "press", "keys": "left 2 times"]) == .press(left, times: 2))
    try #expect(one(["do": "press", "keys": "left x1"]) == .press(left, times: 1))
    try #expect(one(["do": "press", "keys": "f10 x2"]) == .press(f10, times: 2))
    try #expect(one(["do": "press", "keys": "left, left, left"]) == .press(left, times: 3))
    try #expect(one(["do": "press", "keys": "Left, left, LEFT"]) == .press(left, times: 3))
    try #expect(one(["do": "press", "keys": #"["left", "left", "left"]"#]) == .press(left, times: 3))
    try #expect(one(["do": "press", "keys": #""[\"left\",\"left\"]""#]) == .press(left, times: 2))
    try #expect(one(["do": "press", "keys": "ctrl+,"]) == .press(comma))

    let doubled = try act(["do": "press", "keys": "left, left", "times": "3"])
    #expect(doubled.act == .press(left, times: 3))
    try #expect(one(["do": "press", "keys": "left x10", "times": "10"]) == .press(left, times: 10))
    #expect(doubled.then.isEmpty)

    let mixed = try act(["do": "press", "keys": "ctrl+t, enter"])
    #expect(mixed.act == .press(controlT))
    #expect(mixed.then == [.press(enter)])
    let mixedJSON = try act(["do": "press", "keys": #"["ctrl+t", "enter", "left x2"]"#])
    #expect(mixedJSON.act == .press(controlT))
    #expect(mixedJSON.then == [.press(enter), .press(left, times: 2)])
    let alternating = try act(["do": "press", "keys": "left, right, left"])
    #expect(alternating.act == .press(left))
    #expect(alternating.then == [.press(right), .press(left)])
    let single = try act(["do": "press", "keys": #"["enter"]"#])
    #expect(single.act == .press(enter))
    #expect(single.then.isEmpty)

    try #expect(one(["do": "press", "keys": "left", "times": "0"]) == .press(left, times: 1))
    try #expect(one(["do": "press", "keys": "left", "times": "-5"]) == .press(left, times: 1))
    try #expect(one(["do": "press", "keys": "left", "times": "99"]) == .press(left, times: 30))
    try #expect(one(["do": "press", "keys": "left x0"]) == .press(left, times: 1))
    try #expect(one(["do": "press", "keys": "left x999999999999999999999999999"]) == .press(left, times: 30))

    #expect(failure(["see": "x", "do": "press", "keys": ""]).contains("keys"))
    #expect(failure(["see": "x", "do": "press"]).contains("keys"))
    #expect(failure(["see": "x", "do": "press", "keys": "[]"]).contains("keys"))
    #expect(failure(["see": "x", "do": "press", "keys": "[not json"]).contains("keys"))
    #expect(failure(["see": "x", "do": "press", "keys": "left, nope+nope"]).contains("not a key combo"))
    #expect(failure(["see": "x", "do": "press", "keys": "ctrl+x2"]).contains("not a key combo"))
    let ctrlPlus = try #require(KeyPress("ctrl++"))
    try #expect(one(["do": "press", "keys": "ctrl++ x2"]) == .press(ctrlPlus, times: 2))
    #expect(failure(["see": "x", "do": "press", "keys": #"["left", "nope+nope"]"#]).contains("not a key combo"))
    #expect(failure(["see": "x", "do": "press", "keys": "a, b, c, d, e, f, g"]).contains("at most 5"))
}

@Test func thenReadsSureStepsAndRefusesMarks() throws {
    let controlT = try #require(KeyPress("ctrl+t"))
    let enter = try #require(KeyPress("enter"))

    let array = #"[{"do":"press","keys":"ctrl+t"},{"do":"type","words":"example.com","enter":true},{"do":"press","keys":"enter"}]"#
    let first = try act(["do": "wait", "seconds": "1", "then": array])
    #expect(first.act == .wait(1))
    #expect(first.then == [.press(controlT), .type("example.com", mark: nil, enter: true), .press(enter)])

    let insideString = #""[{\"do\":\"press\",\"keys\":\"enter\"}]""#
    let second = try act(["do": "wait", "then": insideString])
    #expect(second.then == [.press(enter)])

    let fenced = "```json\n[{\"do\": \"press\", \"keys\": \"ctrl+t\"}, {\"do\": \"wait\", \"seconds\": 2}]\n```"
    let third = try act(["do": "mute", "then": fenced])
    #expect(third.then == [.press(controlT), .wait(2)])

    let rich = #"[{"do":"open","name":"Notepad","new":true},{"do":"site","name":"YouTube","search":"lofi"},{"do":"type","words":"hello","enter":false},{"do":"place","place":"left"},{"do":"scroll_down","pages":2}]"#
    let fourth = try act(["do": "wait", "then": rich])
    #expect(fourth.then == [
        .open("Notepad", fresh: true),
        .site("YouTube", search: "lofi"),
        .type("hello", mark: nil, enter: false),
        .place(nil, "left"),
        .scroll(down: true, pages: 2, mark: nil),
    ])

    let noisy = try act(["do": "wait", "then": #"[{"do":"press","keys":"enter","see":"x","point":2}]"#])
    #expect(noisy.then == [.press(enter)])

    let empty = try act(["do": "mute", "then": "[]"])
    #expect(empty.then.isEmpty)

    let combined = try act(["do": "press", "keys": "ctrl+t, enter", "then": #"[{"do":"type","words":"hello"}]"#])
    #expect(combined.act == .press(controlT))
    #expect(combined.then == [.press(enter), .type("hello", mark: nil, enter: false)])

    let nested = try act(["do": "wait", "then": #"[{"do":"press","keys":"ctrl+t, enter"}]"#])
    #expect(nested.then == [.press(controlT), .press(enter)])

    let more = try act(["do": "wait", "then": #"[{"do":"volume","percent":30},{"do":"mute"},{"do":"unmute"},{"do":"folder","name":"Downloads"},{"do":"close","name":"Steam"}]"#])
    #expect(more.then == [.volume(30), .mute(true), .mute(false), .folder("Downloads"), .close("Steam")])

    func withThen(_ text: String) -> String {
        failure(["see": "x", "point": "1", "do": "wait", "then": text])
    }
    for bad in [
        #"[{"do":"click","mark":3}]"#,
        #"[{"do":"click"}]"#,
        #"[{"do":"double_click","mark":3}]"#,
        #"[{"do":"right_click","mark":3}]"#,
        #"[{"do":"hover","mark":3}]"#,
        #"[{"do":"slide","mark":3,"percent":50}]"#,
        #"[{"do":"drag","mark":1,"to_mark":2}]"#,
        #"[{"do":"type","mark":3,"words":"hi"}]"#,
        #"[{"do":"scroll_down","mark":3}]"#,
    ] {
        let why = withThen(bad)
        #expect(why.contains("then step 1"), "\(bad): \(why)")
        #expect(why.contains("mark"), "\(bad): \(why)")
        #expect(why.contains("act"), "\(bad): \(why)")
    }
    #expect(withThen(#"[{"do":"press","keys":"enter"},{"do":"click","mark":2}]"#).contains("then step 2"))
    #expect(withThen(#"[{"do":"press","keys":"a"},{"do":"press","keys":"b"},{"do":"press","keys":"c"},{"do":"press","keys":"d"},{"do":"press","keys":"e"},{"do":"press","keys":"f"}]"#).contains("at most 5"))
    #expect(withThen(#"[{"do":"press","keys":"ctrl+t, enter"}]"#).isEmpty)
    #expect(withThen(#"[{"do":"press","keys":"a, b, c, d, e, f"}]"#).contains("at most 5"))
    #expect(withThen("press ctrl+t").contains("JSON"))
    #expect(withThen(#"{"do":"press","keys":"enter"}"#).contains("then"))
    #expect(withThen(#"["press"]"#).contains("then step 1"))
    #expect(withThen(#"[{"keys":"enter"}]"#).contains("then step 1"))
    #expect(withThen(#"[{"keys":"enter"}]"#).contains("do"))
    #expect(withThen(#"[{"do":"press","keys":"enter","then":[]}]"#).contains("own then"))
    #expect(withThen(#"[{"do":"fly"}]"#).contains("unknown action"))
}

@Test func forgivingSpellingsAndLooseValues() throws {
    let enterKey = try #require(KeyPress("enter"))
    let controlT = try #require(KeyPress("ctrl+t"))
    try #expect(one(["do": "doubleclick", "mark": " 3 "]) == .click(mark: 3, double: true, right: false))
    try #expect(one(["do": "DOUBLE CLICK", "mark": "3.0", "number": "3"]) == .click(mark: 3, double: true, right: false))
    try #expect(one(["do": "Right Click", "mark": "4"]) == .click(mark: 4, double: false, right: true))
    try #expect(one(["do": "scroll down", "pages": "2"]) == .scroll(down: true, pages: 2, mark: nil))
    try #expect(one(["do": "scroll", "direction": "up", "pages": "4"]) == .scroll(down: false, pages: 4, mark: nil))
    try #expect(one(["do": "scroll", "words": "up"]) == .scroll(down: false, pages: 1, mark: nil))
    try #expect(one(["do": "scroll"]) == .scroll(down: true, pages: 1, mark: nil))
    try #expect(one(["do": "key", "keys": "ctrl+t"]) == .press(controlT))
    try #expect(one(["do": "hotkey", "key": "enter"]) == .press(enterKey))
    try #expect(one(["do": "keys", "keys": "ctrl+t"]) == .press(controlT))
    try #expect(one(["do": "KEYS", "keys": "ctrl+t"]) == .press(controlT))
    try #expect(one(["do": "shortcut", "keys": "ctrl+t"]) == .press(controlT))
    try #expect(one(["do": "launch", "name": "Notepad"]) == .open("Notepad"))
    try #expect(one(["do": " open_app ", "name": "Notepad"]) == .open("Notepad"))
    try #expect(one(["do": "goto", "name": "example.com"]) == .site("example.com", search: nil))
    try #expect(one(["do": "website", "name": "YouTube", "query": "lofi"]) == .site("YouTube", search: "lofi"))
    try #expect(one(["do": "write", "words": "hi", "enter": "yes"]) == .type("hi", mark: nil, enter: true))
    try #expect(one(["do": "click", "mark": "2.0"]) == .click(mark: 2, double: false, right: false))
    let defaultPoint = try act(["point": "", "do": "mute"])
    #expect(defaultPoint.point == 1)
    var noPoint = ["see": "desktop", "do": "mute"]
    noPoint.removeValue(forKey: "point")
    guard case .act(let step) = try AgentTalk.read("act", noPoint) else {
        Issue.record("not an act")
        return
    }
    #expect(step.point == 1)
    try #expect(one(["do": " MUTE "]) == .mute(true))
}

@Test func clampsPagesPercentSecondsAndDefaults() throws {
    let left = try #require(KeyPress("left"))
    try #expect(one(["do": "scroll_down", "pages": "0"]) == .scroll(down: true, pages: 1, mark: nil))
    try #expect(one(["do": "scroll_down", "pages": "-4"]) == .scroll(down: true, pages: 1, mark: nil))
    try #expect(one(["do": "scroll_down", "pages": "99"]) == .scroll(down: true, pages: 10, mark: nil))
    try #expect(one(["do": "volume", "percent": "0"]) == .volume(0))
    try #expect(one(["do": "volume", "percent": "-5"]) == .volume(0))
    try #expect(one(["do": "volume", "percent": "250"]) == .volume(100))
    try #expect(one(["do": "volume", "percent": "100.0"]) == .volume(100))
    try #expect(one(["do": "wait", "seconds": "0.1"]) == .wait(0.5))
    try #expect(one(["do": "wait", "seconds": "99"]) == .wait(5))
    try #expect(one(["do": "wait", "seconds": " 3 "]) == .wait(3))
    try #expect(one(["do": "wait"]) == .wait(1))
    try #expect(one(["do": "wait", "seconds": "0.5"]) == .wait(0.5))
    try #expect(one(["do": "wait", "seconds": "5"]) == .wait(5))
    try #expect(one(["do": "press", "keys": "left", "times": "0"]) == .press(left, times: 1))
    try #expect(one(["do": "press", "keys": "left", "times": "99"]) == .press(left, times: 30))
    try #expect(one(["do": "slide", "mark": "2", "percent": "0"]) == .slide(mark: 2, percent: 0))
    try #expect(one(["do": "slide", "mark": "2", "percent": "-5"]) == .slide(mark: 2, percent: 0))
    try #expect(one(["do": "slide", "mark": "2", "percent": "250"]) == .slide(mark: 2, percent: 100))
    let step = try act(["do": "mute"])
    #expect(step.point == 1)
}

@Test func wordsLiteralBackslashNBecomesLineBreak() throws {
    try #expect(one(["do": "type", "words": #"one\ntwo\nthree"#]) == .type("one\ntwo\nthree", mark: nil, enter: false))
    try #expect(one(["do": "type", "words": #"one\r\ntwo"#]) == .type("one\ntwo", mark: nil, enter: false))
    // Real line breaks win: literal backslash-n stays as typed.
    try #expect(one(["do": "type", "words": #"one\ntwo"# + "\nthree"]) == .type(#"one\ntwo"# + "\nthree", mark: nil, enter: false))
    try #expect(one(["do": "type", "words": "  quote \" and space  "]) == .type("  quote \" and space  ", mark: nil, enter: false))
    try #expect(one(["do": "type", "words": "a\nb"]) == .type("a\nb", mark: nil, enter: false))
}

@Test func missingRequiredPartsTellTheVoiceHow() {
    let see = ["see": "desktop", "point": "1"]
    #expect(failure(see.merging(["do": "click"]) { _, new in new }) == "click needs mark: the number in the newest list.")
    #expect(failure(see.merging(["do": "double_click", "mark": ""]) { _, new in new }) == "double_click needs mark: the number in the newest list.")
    #expect(failure(see.merging(["do": "right_click", "mark": "abc"]) { _, new in new }) == "right_click needs mark: the number in the newest list.")
    #expect(failure(see.merging(["do": "hover"]) { _, new in new }) == "hover needs mark: the number in the newest list.")
    #expect(failure(see.merging(["do": "slide"]) { _, new in new }) == "slide needs mark: the number in the newest list.")
    #expect(failure(see.merging(["do": "slide", "mark": "3"]) { _, new in new }).contains("percent"))
    #expect(failure(see.merging(["do": "place"]) { _, new in new }).contains("place"))
    #expect(failure(see.merging(["do": "drag", "mark": "1"]) { _, new in new }).contains("to_mark"))
    #expect(failure(see.merging(["do": "drag", "to_mark": "2"]) { _, new in new }).contains("mark"))
    #expect(failure(see.merging(["do": "open", "name": ""]) { _, new in new }).contains("name"))
    #expect(failure(see.merging(["do": "type", "words": " "]) { _, new in new }).contains("words"))
    #expect(failure(see.merging(["do": "press", "keys": "nope+nope"]) { _, new in new }).contains("not a key combo"))
    #expect(failure(see.merging(["do": "volume"]) { _, new in new }).contains("percent"))
    #expect(failure(see.merging(["do": "volume", "percent": "loud"]) { _, new in new }).contains("percent"))
    #expect(failure(see.merging(["do": "scroll_down", "pages": "many"]) { _, new in new }).contains("pages"))
    #expect(failure(see.merging(["do": "fly"]) { _, new in new }).contains("unknown action"))
    #expect(failure(["todo": "[\"One\"]"], tool: "plan").contains("wish"))
    #expect(failure(["proof": "the picture", "say": "Done."], tool: "finish").contains("done"))
    #expect(failure(["done": "true", "say": "Done."], tool: "finish").contains("proof"))
    #expect(failure(["done": "true", "proof": "the picture"], tool: "finish").contains("say"))
    #expect(failure(["done": "maybe", "proof": "x", "say": "y"], tool: "finish").contains("true or false"))
    #expect(failure([:], tool: "dance").contains("plan, act or finish"))
    var noSee = ["point": "1", "do": "mute"]
    noSee.removeValue(forKey: "see")
    guard case .act(let withoutSee) = try? AgentTalk.read("act", noSee) else {
        Issue.record("act without see should not refuse")
        return
    }
    #expect(withoutSee.see == "")
    #expect(failure(["see": "x", "point": "0", "do": "mute"]).contains("point"))
    #expect(failure(["see": "x", "point": "1", "do": "type", "words": "hi", "mark": "0"]).contains("mark"))
}

@Test func readsFinish() throws {
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "the list is on screen", "say": "All done."]) == .finish(done: true, proof: "the list is on screen", say: "All done."))
    try #expect(AgentTalk.read("finish", ["done": "yes", "proof": " an error ", "say": " It did not work. "]) == .finish(done: true, proof: "an error", say: "It did not work."))
    try #expect(AgentTalk.read("finish", ["done": "false", "proof": "the page asks for a login", "say": "I need you to sign in."]) == .finish(done: false, proof: "the page asks for a login", say: "I need you to sign in."))
    try #expect(AgentTalk.read("finish", ["done": "0", "proof": "blocked", "say": "Stopped."]) == .finish(done: false, proof: "blocked", say: "Stopped."))
}

@Test func astraReviewChecksStayWithTheirPoints() throws {
    let call = try AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": #"[" ", "Two", null, "Four"]"#])
    #expect(call == .finish(done: true, proof: "p", say: "s", checks: ["", "Two", "", "Four"]))
}

@Test func finishReadsChecks() throws {
    let two = #"["The video is paused", "Both tabs are closed"]"#
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "the picture", "say": "Done.", "checks": two]) == .finish(done: true, proof: "the picture", say: "Done.", checks: ["The video is paused", "Both tabs are closed"]))
    let fenced = "```json\n[\"A\", \"B\"]\n```"
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": fenced]) == .finish(done: true, proof: "p", say: "s", checks: ["A", "B"]))
    let inside = #""[\"A\",\"B\"]""#
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": inside]) == .finish(done: true, proof: "p", say: "s", checks: ["A", "B"]))
    let lines = "- The video is paused\n2. The tab is closed\n\n• The list is saved"
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": lines]) == .finish(done: true, proof: "p", say: "s", checks: ["The video is paused", "The tab is closed", "The list is saved"]))
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": "[]"]) == .finish(done: true, proof: "p", say: "s"))
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": " "]) == .finish(done: true, proof: "p", say: "s"))
    try #expect(AgentTalk.read("finish", ["done": "false", "proof": "p", "say": "s"]) == .finish(done: false, proof: "p", say: "s", checks: []))
    let objects = #"[{"check":"The video is paused"},{"text":"The tab is closed"}]"#
    try #expect(AgentTalk.read("finish", ["done": "true", "proof": "p", "say": "s", "checks": objects]) == .finish(done: true, proof: "p", say: "s", checks: ["The video is paused", "The tab is closed"]))
    #expect(failure(["done": "true", "proof": "p", "say": "s", "checks": "[not json"], tool: "finish").contains("checks"))
    #expect(failure(["done": "true", "proof": "p", "say": "s", "checks": #"{"a":1}"#], tool: "finish").contains("checks"))
    let thirteen = "[" + (1...13).map { "\"check \($0)\"" }.joined(separator: ",") + "]"
    let why = failure(["done": "true", "proof": "p", "say": "s", "checks": thirteen], tool: "finish")
    #expect(why.contains("12"))
    #expect(failure(["done": "true", "proof": "p", "say": "s", "checks": "one"], tool: "finish").isEmpty)
}

@Test func hugeNumbersNeverCrash() throws {
    let huge = "999999999999999999999999999999999999999999999999999999999999999"
    let left = try #require(KeyPress("left"))
    #expect(!failure(["do": "click", "mark": huge]).isEmpty)
    #expect(!failure(["see": "desktop", "point": huge, "do": "mute"]).isEmpty)
    #expect(!failure(["do": "drag", "mark": huge, "to_mark": huge]).isEmpty)
    #expect(!failure(["see": "x", "point": "1", "do": "slide", "mark": huge, "percent": "50"]).isEmpty)
    #expect(!failure(["see": "x", "point": "1", "do": "hover", "mark": huge]).isEmpty)
    #expect(!failure(["see": "x", "point": "1", "do": "open", "name": "x", "new": huge]).isEmpty)
    #expect(!failure(["see": "x", "point": "1", "do": "place", "place": "left", "name": String(repeating: "a", count: 250)]).isEmpty)
    #expect(failure(["see": "x", "point": "1", "do": "press", "keys": "left", "times": huge]).isEmpty)
    try #expect(one(["do": "scroll_down", "pages": huge]) == .scroll(down: true, pages: 10, mark: nil))
    try #expect(one(["do": "scroll_down", "pages": "1e999"]) == .scroll(down: true, pages: 10, mark: nil))
    try #expect(one(["do": "volume", "percent": huge]) == .volume(100))
    try #expect(one(["do": "volume", "percent": "1e999"]) == .volume(100))
    try #expect(one(["do": "volume", "percent": "-" + huge]) == .volume(0))
    try #expect(one(["do": "wait", "seconds": huge]) == .wait(5))
    try #expect(one(["do": "wait", "seconds": "1e999"]) == .wait(5))
    try #expect(one(["do": "wait", "seconds": "-" + huge]) == .wait(0.5))
    try #expect(one(["do": "press", "keys": "left", "times": huge]) == .press(left, times: 30))
    try #expect(one(["do": "press", "keys": "left x" + huge]) == .press(left, times: 30))
    try #expect(one(["do": "slide", "mark": "2", "percent": huge]) == .slide(mark: 2, percent: 100))
    try #expect(one(["do": "slide", "mark": "2", "percent": "1e999"]) == .slide(mark: 2, percent: 100))
    try #expect(one(["do": "slide", "mark": "2", "percent": "-" + huge]) == .slide(mark: 2, percent: 0))
    try #expect(one(["do": "click", "mark": "2147483648"]) == .click(mark: 2_147_483_648, double: false, right: false))
}

@Test func unknownToolAndOddArgumentsAreRefusedGently() throws {
    #expect(failure([:], tool: "quick_on_pc").contains("plan, act or finish"))
    #expect(failure([:], tool: "").contains("unknown tool"))
    #expect(failure([:]).contains("do"))
    #expect(failure(["see": "x", "do": "site"]).contains("name"))
    #expect(failure(["see": "x", "do": "close"]).contains("name"))
    let longName = String(repeating: "a", count: 250)
    #expect(failure(["see": "desktop", "do": "open", "name": longName]).contains("200"))
    // Case of keys and the tool name is forgiven.
    try #expect(AgentTalk.read(" ACT ", ["SEE": "desktop", "DO": "MUTE"]) == .act(AgentStep(see: "desktop", point: 1, act: .mute(true))))
    // The tools handled outside read are not read here.
    #expect(failure([:], tool: "remember_routine").contains("plan, act or finish"))
}

@Test func typedWordsKnowEveryLineBreakAndLeavePathsAlone() {
    #expect(AgentTalk.typedWords("a\r\nb\rc\u{2028}d") == "a\nb\nc\nd")
    #expect(AgentTalk.typedWords("one\\ntwo") == "one\ntwo")
    #expect(AgentTalk.typedWords("C:\\notes\\new.txt") == "C:\\notes\\new.txt")
}

/// Google refuses the whole conversation when one choice in a tool's description is not a text.
@Test func everyChoiceInTheToolsIsAText() throws {
    func check(_ value: Any, _ path: String) {
        if let list = value as? [Any] { for (i, one) in list.enumerated() { check(one, "\(path)[\(i)]") } }
        guard let object = value as? [String: Any] else { return }
        if let choices = object["enum"] as? [Any] { #expect(choices.allSatisfy { $0 is String }, "\(path) has a choice that is no text") }
        for (key, inner) in object { check(inner, path + "." + key) }
    }
    for (web, over) in [(false, false), (true, true)] {
        let tools = AgentTalk.tools(web: web, handOver: over, extras: true)
        let setup = LiveWire.setup(instructions: "x", tools: tools, compress: true)
        check(try JSONSerialization.jsonObject(with: setup), "setup")
    }
}
