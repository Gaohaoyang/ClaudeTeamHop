import Foundation

/// The language the panel and the menu bar title speak: Chinese (the default) or English, as
/// the config's `language` says ("en" for English). Only what is drawn for the user changes:
/// logs, notifications and the command line stay in Chinese.
enum Lang {
    /// English while the panel or the menu bar title is filled for a config that asks for it.
    nonisolated(unsafe) static var en = false

    /// Runs `body` in the language `cfg` asks for.
    static func speaking<T>(_ cfg: Config, _ body: () -> T) -> T {
        let was = en
        en = cfg.english
        defer { en = was }
        return body()
    }
}

/// The text in the language the panel speaks. Work off the main thread (usage reads, switches)
/// writes its logs meanwhile, which stay in Chinese.
func L(_ zh: String, _ en: String) -> String { Lang.en && Thread.isMainThread ? en : zh }

/// A line said in both languages, for text made before the panel knows which one it speaks.
struct Words: Equatable, ExpressibleByStringLiteral {
    var zh: String
    var en: String

    init(_ zh: String, _ en: String) {
        self.zh = zh
        self.en = en
    }

    /// The same text in both (names, or text there is only one of).
    init(stringLiteral s: String) { self.init(s, s) }

    var text: String { L(zh, en) }
    var isEmpty: Bool { zh.isEmpty && en.isEmpty }
}
