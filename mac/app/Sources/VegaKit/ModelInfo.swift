import Foundation

/// What a model can take or give.
public enum ModelSense: String, Codable, Sendable, CaseIterable { case text, image, audio, video, file }

/// One model of a service, with what it can do. The page draws its small symbols from this.
public struct ModelInfo: Codable, Equatable, Sendable, Identifiable {
    /// chat: takes a question and answers in text. live: a spoken conversation. hears: speech to text.
    /// speaks: text to speech. other: nothing Vega can use, such as making pictures.
    public enum Kind: String, Codable, Sendable { case chat, live, hears, speaks, other }
    /// The name the service wants to be asked for.
    public var id: String
    /// The name for people. The same as id when the service gives none.
    public var name: String
    public var kind: Kind
    public var takes: [ModelSense]
    public var gives: [ModelSense]
    /// False: nobody told what it can do, so `kind`, `takes` and `gives` are only a guess from its name.
    public var known: Bool
    /// How much it can read at once, in tokens.
    public var context: Int?
    /// The jobs it can do for Vega.
    public var fits: [VegaJob]
    /// The jobs for which this app suggests it.
    public var suggested: [VegaJob]

    public init(id: String, name: String, kind: Kind, takes: [ModelSense], gives: [ModelSense], known: Bool, context: Int? = nil,
                fits: [VegaJob] = [], suggested: [VegaJob] = []) {
        self.id = id
        self.name = name
        self.kind = kind
        self.takes = takes
        self.gives = gives
        self.known = known
        self.context = context
        self.fits = fits
        self.suggested = suggested
    }
}
