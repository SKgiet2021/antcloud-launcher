import Foundation

/// What the bundled catalogue knows about models, and what their names tell us when it does not.
public enum ModelCatalogue {
    /// What a service itself said about a model. A missing part falls to the catalogue or a guess.
    public struct Told: Sendable, Equatable {
        public var takes: [ModelSense]?
        public var gives: [ModelSense]?
        public var live: Bool?
        public init(takes: [ModelSense]? = nil, gives: [ModelSense]? = nil, live: Bool? = nil) {
            self.takes = takes
            self.gives = gives
            self.live = live
        }
    }

    /// The same rule as scripts/model-catalogue.py: lowercase, the part after the last "/", without a trailing ":tag".
    public static func plain(_ name: String) -> String {
        let lower = name.lowercased()
        let tail = lower.components(separatedBy: "/").last ?? lower
        return tail.replacingOccurrences(of: #":[a-z0-9.\-]+$"#, with: "", options: .regularExpression)
    }

    /// Facts we have checked ourselves, so they win over the open catalogue.
    private static let corrections: [String: (takes: [ModelSense], gives: [ModelSense])] = [
        "deepseek-v4.1-flash": ([.text, .image], [.text]),
    ]

    /// Plain model name to what it takes and gives, built once from the generated list.
    private static let catalogue: [String: (takes: [ModelSense], gives: [ModelSense])] = {
        var table: [String: (takes: [ModelSense], gives: [ModelSense])] = [:]
        for (sort, names) in known {
            let halves = sort.components(separatedBy: ">")
            guard halves.count == 2 else { continue }
            let takes = senses(halves[0]), gives = senses(halves[1])
            for name in names.split(separator: " ") {
                table[String(name)] = (takes, gives)
            }
        }
        return table
    }()

    /// Letters from the generated list to what a model can take or give, in a steady order.
    private static func senses(_ letters: String) -> [ModelSense] {
        let map: [(Character, ModelSense)] = [("t", .text), ("i", .image), ("a", .audio), ("v", .video), ("p", .file)]
        let chosen = Set(letters)
        return map.filter { chosen.contains($0.0) }.map(\.1)
    }

    /// The row for a plain name: the exact name first, then without a trailing date or line tag.
    private static func row(_ name: String) -> (takes: [ModelSense], gives: [ModelSense])? {
        var candidates = [name]
        var stripped = name
        while let cut = stripTrailingTag(stripped) {
            stripped = cut
            candidates.append(stripped)
        }
        for candidate in candidates {
            if let fixed = corrections[candidate] { return fixed }
            if let found = catalogue[candidate] { return found }
        }
        return nil
    }

    /// "-20260304", "-2026-03-04", "-1017", "-latest" and "-preview" say nothing about ability.
    private static func stripTrailingTag(_ name: String) -> String? {
        let patterns = [#"-\d{8}$"#, #"-\d{4}-\d{2}-\d{2}$"#, #"-\d{4}$"#, #"-latest$"#, #"-preview$"#]
        for pattern in patterns {
            guard let range = name.range(of: pattern, options: .regularExpression), range.upperBound == name.endIndex else { continue }
            let cut = String(name[..<range.lowerBound])
            if !cut.isEmpty { return cut }
        }
        return nil
    }

    /// Everything the app knows about one model of one service.
    public static func info(id: String, name: String?, context: Int?, told: Told?, service: VegaService) -> ModelInfo {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let display = trimmedName.isEmpty ? id : trimmedName
        let plainName = plain(id)
        let parts = Set(plainName.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        var takes = told?.takes.map(canonical)
        var gives = told?.gives.map(canonical)
        var known = takes != nil || gives != nil
        let toldLive = told?.live ?? false
        if takes == nil || gives == nil, let found = row(plainName) {
            if takes == nil { takes = found.takes }
            if gives == nil { gives = found.gives }
            known = true
        }

        let hearsName = parts.contains("transcribe") || parts.contains("whisper") || parts.contains("stt") || parts.contains("asr")
            || (plainName.contains("voxtral") && plainName.contains("transcribe"))
        let speaksName = parts.contains("tts") || plainName.contains("speech")
        let hasLiveWord = parts.contains("live") || parts.contains("realtime")
        let liveInName = plainName.contains("live") || plainName.contains("realtime")
        let otherName = ["embed", "rerank", "moderation", "guard"].contains { plainName.contains($0) }

        var ruleKind: ModelInfo.Kind?
        if otherName {
            ruleKind = .other
        } else if hearsName {
            ruleKind = .hears
            takes = [.audio]
            gives = [.text]
        } else if speaksName {
            ruleKind = .speaks
            takes = [.text]
            gives = [.audio]
        } else if plainName.contains("translate") && (liveInName || toldLive) {
            ruleKind = .other
        } else if hasLiveWord || toldLive {
            ruleKind = .live
        }
        if ruleKind == .live {
            if takes == nil { takes = [.text, .audio] }
            if gives == nil { gives = [.text, .audio] }
        }
        if ruleKind != nil { known = true }

        let resolvedTakes = canonical(takes ?? [.text])
        let resolvedGives = canonical(gives ?? [.text])
        let kind = ruleKind ?? kindFor(takes: resolvedTakes, gives: resolvedGives)

        var fits: [VegaJob] = []
        if kind == .chat {
            if !known || (resolvedTakes.contains(.image) && resolvedGives.contains(.text)) {
                fits.append(.brain)
            }
        }
        if kind == .hears && service.format == .openai && !liveInName {
            fits.append(.hearing)
        }
        if kind == .speaks && service.format == .openai {
            fits.append(.speaking)
        }
        if kind == .live, let line = service.liveKind {
            switch line {
            case .openai:
                if plainName.hasPrefix("gpt-realtime") { fits.append(.live) }
            case .gemini:
                if !plainName.contains("duplex") { fits.append(.live) }
            }
        }

        var suggested: [VegaJob] = []
        let address = ServiceAddress(service.address)
        let host = address?.base.host()?.lowercased() ?? ""
        let local = address?.isLocal ?? false
        if fits.contains(.brain) {
            let wanted: Bool
            if local {
                wanted = plainName.hasPrefix("qwen3-vl")
            } else {
                switch host {
                case "api.openai.com": wanted = plainName == "gpt-6.2-sol"
                case "api.anthropic.com", "anthropic.com": wanted = plainName == "claude-sonnet-5-6"
                case "generativelanguage.googleapis.com": wanted = plainName == "gemini-3.8-flash"
                case "api.commandcode.ai": wanted = plainName == "deepseek-v4.1-flash"
                default: wanted = false
                }
            }
            if wanted { suggested.append(.brain) }
        }
        if fits.contains(.hearing) && plainName == "gpt-transcribe" { suggested.append(.hearing) }
        if fits.contains(.live) && (plainName == "gpt-realtime-2.1" || plainName == "gemini-4-live") { suggested.append(.live) }

        return ModelInfo(id: id, name: display, kind: kind, takes: resolvedTakes, gives: resolvedGives, known: known,
                         context: context, fits: fits, suggested: suggested)
    }

    /// The kind the modalities alone point to, when no name rule decided it.
    private static func kindFor(takes: [ModelSense], gives: [ModelSense]) -> ModelInfo.Kind {
        let heard = Set(takes), said = Set(gives)
        if said == [.audio] { return .speaks }
        if heard == [.audio] && said == [.text] { return .hears }
        if said.contains(.text) { return .chat }
        return .other
    }

    /// Senses in a steady order, without repeats.
    private static func canonical(_ senses: [ModelSense]) -> [ModelSense] {
        let chosen = Set(senses)
        return ModelSense.allCases.filter { chosen.contains($0) }
    }
}
