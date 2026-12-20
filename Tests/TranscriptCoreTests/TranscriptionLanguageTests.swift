import WhisperKit
import XCTest
@testable import TranscriptCore

final class TranscriptionLanguageTests: XCTestCase {
    // CohereSpeechModel.supportedLanguageCodes in AnySpeechRecognizer 0.4.1 (not linked here).
    private let cohere: Set = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]
    private let whisper = Set(Constants.languages.values)
    private typealias Language = TranscriptionLanguage
    private let all = Set(TranscriptionLanguage.allCases)

    private func supports(_ codes: Set<String>) -> (TranscriptionLanguage) -> Bool {
        { TranscriptionEngine.languageCode(for: $0.rawValue, supported: codes) != nil }
    }

    func testSeventeenLanguagesInAlphabeticalOrder() {
        XCTAssertEqual(Language.allCases.map(\.title), [
            "Arabic", "Chinese (Mandarin)", "Dutch", "English", "French", "German", "Greek", "Italian", "Japanese",
            "Korean", "Polish", "Portuguese", "Russian", "Spanish", "Swedish", "Turkish", "Vietnamese",
        ])
    }

    func testEachLocaleGivesTheEngineCode() {
        XCTAssertEqual(Language.allCases.map { TranscriptionEngine.languageCode(for: $0.rawValue, supported: whisper) },
                       ["ar", "zh", "nl", "en", "fr", "de", "el", "it", "ja", "ko", "pl", "pt", "ru", "es", "sv", "tr", "vi"])
        XCTAssertEqual(Constants.languages["mandarin"], "zh")
    }

    func testWhisperOffersAllAndCohereFourteen() {
        XCTAssertEqual(Language.menu(enabled: all, recent: [], isSupported: supports(whisper)).others, Language.allCases)
        let offered = Language.menu(enabled: all, recent: [], isSupported: supports(cohere)).others
        XCTAssertEqual(offered.count, 14)
        XCTAssertEqual(Set(Language.allCases).subtracting(offered), [.russian, .swedish, .turkish])
    }

    // LTR-129: only where the loss was measured.
    func testOnlyDutchWithAppleSpeechHasACaution() {
        for engine in TranscriptionEngine.allCases {
            XCTAssertEqual(Language.allCases.filter { engine.caution(for: $0) != nil }, engine == .appleSpeech ? [.dutch] : [])
        }
        XCTAssertEqual(TranscriptionEngine.appleSpeech.caution(for: .dutch), "May miss words. Cohere Transcribe 2 is more complete.")
    }

    func testLiveTipsReTranscribeOnlyWhereCohereCanDoIt() {
        let tip = "Notice any words missing? Re-transcribe with Cohere Transcribe 2 (or Nano) for best results."
        let tipped = Language.allCases.filter { Language.liveTip(for: $0, cohereSupports: supports(cohere)) != nil }
        XCTAssertEqual(tipped.count, 14)
        XCTAssertEqual(all.subtracting(tipped), [.russian, .swedish, .turkish])
        XCTAssertEqual(Language.liveTip(for: .dutch, cohereSupports: supports(cohere)), tip)
        XCTAssertNil(Language.liveTip(for: nil, cohereSupports: { _ in true }))
    }

    // What macOS answers decides the Apple Speech menu, for instance on an older version.
    func testAppleSpeechOffersOnlyWhatMacOSReports() {
        let reported: Set<Language> = [.english, .japanese, .arabic]
        let menu = Language.menu(enabled: all, recent: [.greek, .japanese], isSupported: reported.contains)
        XCTAssertEqual(menu.recent + menu.others, [.arabic, .english, .japanese])
    }

    func testRecentLanguagesComeFirstAndAreNotRepeated() {
        let menu = Language.menu(enabled: all, recent: [.vietnamese, .dutch, .arabic], isSupported: supports(whisper))
        XCTAssertEqual(menu.recent, [.vietnamese, .dutch, .arabic])
        XCTAssertEqual(menu.others.count, 14)
        XCTAssertEqual(menu.others, Language.allCases.filter { !menu.recent.contains($0) })
    }

    // From Whisper to Cohere after Russian: the newest language Cohere has leads.
    func testAnEngineSwitchDropsWhatTheNewEngineLacks() {
        let recent: [Language] = [.russian, .dutch, .english]
        XCTAssertEqual(Language.menu(enabled: all, recent: recent, isSupported: supports(whisper)).recent, recent)
        let menu = Language.menu(enabled: all, recent: recent, isSupported: supports(cohere))
        XCTAssertEqual(menu.recent, [.dutch, .english])
        XCTAssertFalse(menu.others.contains(.russian))
        XCTAssertEqual(Language.menu(enabled: all, recent: [.russian], isSupported: supports(cohere)).others.count, 14)
    }

    // Recent languages are stored as raw values, so these must never change.
    func testRecentLanguagesSurviveStorage() {
        let recent = RecentChoices.choosing(Language.chinese, in: [.dutch, .russian, .english])
        XCTAssertEqual(recent.map(\.rawValue), ["zh-CN", "nl-NL", "ru-RU"])
        XCTAssertEqual(recent.map(\.rawValue).compactMap(Language.init), recent)
    }

    // MARK: Settings › Languages

    func testNothingStoredMeansAllAndACustomListIsKept() throws {
        XCTAssertEqual(Language.enabled(from: nil), all)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }
        var stored: String?
        for language in Language.allCases where ![.dutch, .english, .russian].contains(language) {
            stored = Language.toggling(language, in: stored)
        }
        defaults.set(stored, forKey: Language.enabledKey)
        XCTAssertEqual(defaults.string(forKey: Language.enabledKey), "nl-NL,en-US,ru-RU")
        XCTAssertEqual(Language.enabled(from: defaults.string(forKey: Language.enabledKey)), [.dutch, .english, .russian])
    }

    func testCheckingEveryLanguageAgainIsTheDefault() {
        let without = Language.toggling(.greek, in: nil)
        XCTAssertEqual(Language.enabled(from: without), all.subtracting([.greek]))
        XCTAssertNil(Language.toggling(.greek, in: without))
    }

    func testTheLastEnabledLanguageStaysOn() {
        XCTAssertEqual(Language.toggling(.russian, in: "ru-RU"), "ru-RU")
        XCTAssertEqual(Language.toggling(.dutch, in: "ru-RU"), "nl-NL,ru-RU")
    }

    func testUnknownStoredLanguagesNeverLeaveAnEmptyList() {
        XCTAssertEqual(Language.enabled(from: "xx-XX"), all)
        XCTAssertEqual(Language.enabled(from: ""), all)
        XCTAssertEqual(Language.enabled(from: "xx-XX,nl-NL"), [.dutch])
    }

    func testTheMenuListsEnabledLanguagesTheEngineSupports() {
        let enabled: Set<Language> = [.dutch, .english, .russian]
        XCTAssertEqual(Language.menu(enabled: enabled, recent: [], isSupported: supports(whisper)).others, [.dutch, .english, .russian])
        XCTAssertEqual(Language.menu(enabled: enabled, recent: [], isSupported: supports(cohere)).others, [.dutch, .english])
    }

    func testNoOverlapListsAllTheEngineSupports() {
        let menu = Language.menu(enabled: [.russian], recent: [.russian, .dutch], isSupported: supports(cohere))
        XCTAssertEqual(menu.recent, [.dutch])
        XCTAssertEqual(menu.others.count, 13)
    }

    func testRecentLanguagesAreSplitOffFromSixOn() {
        let five: Set<Language> = [.arabic, .dutch, .english, .french, .german]
        let short = Language.menu(enabled: five, recent: [.german, .dutch], isSupported: supports(whisper))
        XCTAssertEqual(short.recent, [])
        XCTAssertEqual(short.others, [.arabic, .dutch, .english, .french, .german])
        // Six enabled, of which Cohere has five: what the menu shows decides.
        let six = five.union([.russian])
        XCTAssertEqual(Language.menu(enabled: six, recent: [.german], isSupported: supports(cohere)).recent, [])
        let long = Language.menu(enabled: six, recent: [.german, .greek, .dutch], isSupported: supports(whisper))
        XCTAssertEqual(long.recent, [.german, .dutch], "a recent language that is switched off is left out")
        XCTAssertEqual(long.others, [.arabic, .english, .french, .russian])
    }

    // MARK: text without spaces between words

    private func line(_ texts: [String]) -> [String] {
        let units = texts.enumerated().map { index, text in
            RecognitionUnit(text: text, kind: RecognitionUnit.classify(text), start: Double(index) / 10, end: Double(index + 1) / 10)
        }
        return ReviewLines.group(TimedRecognition(results: [RecognitionResult(start: 0, end: 9, units: units)])).map(\.text)
    }

    func testChineseAndJapaneseLinesGetNoSpacesAndEndAtFullWidthMarks() {
        XCTAssertEqual(line(["你好", "，", "世界", "。", "再见", "！"]), ["你好，世界。", "再见！"])
        XCTAssertEqual(line(["これ", "は", "ペン", "です", "。"]), ["これはペンです。"])
        XCTAssertEqual(line(["我用", " ", "iPhone", " ", "拍"]), ["我用 iPhone 拍"], "a space the engine gave is kept")
        // The pieces Cohere Transcribe 2 Nano gave for spoken Chinese.
        XCTAssertEqual(line(["用", "i", "P", "h", "one", "拍", "照", ",", "算", "是", "2", "5", "万", "元", "。"]), ["用iPhone拍照,算是25万元。"])
    }

    func testOtherScriptsKeepTheirSpaces() {
        XCTAssertEqual(line(["안녕하세요", "여러분", "."]), ["안녕하세요 여러분."])
        XCTAssertEqual(line(["كيف", "حالك", "؟", "بخير"]), ["كيف حالك؟", "بخير"])
        XCTAssertEqual(line(["Xin", "chào", "."]), ["Xin chào."])
    }

    // Whisper's Chinese pieces have no leading space: each keeps its own time, and the
    // written Markdown still matches the sidecar.
    func testWhisperChineseKeepsWordTimesAndMatchesReview() throws {
        let words = ["你", "好", "。", "今天", "10", "月", "。"].enumerated().map { WhisperWord(text: $1, start: Float($0), end: Float($0) + 1) }
        let mapped = WhisperRecognition.map([
            WhisperSegment(start: 0, end: 7, text: "", words: words),
            WhisperSegment(start: 7, end: 8, text: "", words: [WhisperWord(text: "再见", start: 7, end: 8)]),
        ], duration: 8)
        XCTAssertEqual(mapped.recognition.results[0].units.map(\.text), words.map(\.text))
        let transcript = Transcript(sourceURL: URL(fileURLWithPath: "/tmp/a.m4a"), localeIdentifier: "zh-CN", transcriber: .whisperLargeV3Turbo,
                                    duration: 8, segments: mapped.segments, recognition: mapped.recognition)
        let markdown = TranscriptMarkdownRenderer.render(transcript)
        XCTAssertTrue(markdown.hasSuffix("\n\n你好。今天10月。再见\n"), markdown)
        let parsed = try XCTUnwrap(TranscriptMarkdown.parse(markdown))
        let sidecar = try TranscriptSidecar(recognition: transcript.recognition, transcriber: transcript.transcriber, locale: "zh-CN",
                                            duration: 8, markdownFileName: "a.md", markdown: Data(markdown.utf8)).encoded()
        let (state, lines) = TranscriptReview.classify(markdown: Data(markdown.utf8), blocks: parsed.blocks, sidecar: sidecar)
        XCTAssertEqual(state, .valid)
        XCTAssertEqual(lines.map(\.text), ["你好。", "今天10月。", "再见"])
    }
}
