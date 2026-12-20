import Foundation

// The languages the app offers, in the order the language menu lists them. The raw value
// is the exact locale Apple Speech is asked for and the one a transcript records; Whisper
// and Cohere get its language code (`TranscriptionEngine.languageCode`).
nonisolated enum TranscriptionLanguage: String, CaseIterable, Identifiable, Sendable {
    case arabic = "ar-SA"
    case chinese = "zh-CN"
    case dutch = "nl-NL"
    case english = "en-US"
    case french = "fr-FR"
    case german = "de-DE"
    case greek = "el-GR"
    case italian = "it-IT"
    case japanese = "ja-JP"
    case korean = "ko-KR"
    case polish = "pl-PL"
    case portuguese = "pt-BR"
    case russian = "ru-RU"
    case spanish = "es-ES"
    case swedish = "sv-SE"
    case turkish = "tr-TR"
    case vietnamese = "vi-VN"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }
    var title: String { self == .chinese ? "Chinese (Mandarin)" : "\(self)".capitalized }

    // MARK: the user's choice in Settings › Languages

    // The chosen languages' raw values, joined with commas. Nothing is stored while all are
    // chosen, so only an uncustomized list gains the languages a later version adds.
    static let enabledKey = "enabledLanguages"

    // Never empty: no stored choice, or none of it known to this version, means all.
    static func enabled(from stored: String?) -> Set<Self> {
        let known = Set((stored ?? "").split(separator: ",").compactMap { Self(rawValue: String($0)) })
        return known.isEmpty ? Set(allCases) : known
    }

    // What to store once `language` is switched. The last enabled language stays on.
    static func toggling(_ language: Self, in stored: String?) -> String? {
        let current = enabled(from: stored)
        let changed = current.symmetricDifference([language])
        guard !changed.isEmpty else { return stored }
        return changed.count == allCases.count ? nil : allCases.filter(changed.contains).map(\.rawValue).joined(separator: ",")
    }

    // MARK: Live (LTR-125)

    // The last language chosen in Live, for Live only.
    static let liveKey = "liveLanguage"

    // Live's language: the stored one while the menu still lists it, else none yet.
    static func live(stored: String?, menu: (recent: [Self], others: [Self])) -> Self? {
        stored.flatMap(Self.init).flatMap { (menu.recent + menu.others).contains($0) ? $0 : nil }
    }

    // The tip under Start (LTR-129). Live always uses Apple Speech, which can miss words;
    // only a language Cohere supports gets it, else nothing.
    static func liveTip(for language: Self?, cohereSupports: (Self) -> Bool) -> String? {
        language.flatMap { cohereSupports($0) ? "Notice any words missing? Re-transcribe with Cohere Transcribe 2 (or Nano) for best results." : nil }
    }

    // MARK: the language menu (LTR-72)

    // Up to this many languages are one plain list, without the recent ones on top.
    static let shortMenuLimit = 5

    // The enabled languages the engine supports, or all it supports when that leaves none:
    // the recent ones, newest first, then the others. Each is listed once. Nothing is ever
    // preselected, so an engine change cannot leave a language behind that the new engine lacks.
    static func menu(enabled: Set<Self>, recent: [Self], isSupported: (Self) -> Bool) -> (recent: [Self], others: [Self]) {
        let supported = allCases.filter(isSupported)
        let chosen = supported.filter(enabled.contains)
        let shown = chosen.isEmpty ? supported : chosen
        guard shown.count > shortMenuLimit else { return ([], shown) }
        let recent = recent.filter(shown.contains)
        return (recent, shown.filter { !recent.contains($0) })
    }
}
