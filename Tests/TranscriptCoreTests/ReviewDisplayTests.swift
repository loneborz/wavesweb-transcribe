import XCTest
@testable import TranscriptCore

final class ReviewDisplayTests: XCTestCase {
    // LTR-92: the timestamp column is as wide as this transcript's widest time.
    func testGutterTemplateFollowsTheWidestTimestamp() {
        XCTAssertEqual(ReviewDisplay.gutterTemplate(for: ["0:00", "0:12", "9:59"]), "0:00")
        XCTAssertEqual(ReviewDisplay.gutterTemplate(for: ["0:05", "12:40", nil]), "00:00")
        XCTAssertEqual(ReviewDisplay.gutterTemplate(for: ["59:59", "1:00:01"]), "0:00:00")
        XCTAssertEqual(ReviewDisplay.gutterTemplate(for: [nil, TimestampFormat.unavailable]), "--:--")
        XCTAssertEqual(ReviewDisplay.gutterTemplate(for: []), "0:00")
    }

    // LTR-102: minute headings drop the leading "00:" hours below one hour.
    func testHeadingLabelUsesTheReaderFormat() {
        XCTAssertEqual(ReviewDisplay.headingLabel("00:00:00"), "0:00")
        XCTAssertEqual(ReviewDisplay.headingLabel("00:01:15"), "1:15")
        XCTAssertEqual(ReviewDisplay.headingLabel("01:02:06"), "1:02:06")
        XCTAssertEqual(ReviewDisplay.headingLabel("Intro"), "Intro")
    }

    // LTR-104: a blank or missing part never leaves "· ·" in the subtitle.
    func testMetadataLineSkipsBlankParts() {
        XCTAssertEqual(ReviewDisplay.metadataLine(["Saved 1 Dec", "1:05", "Dutch (Netherlands)", ""]), "Saved 1 Dec · 1:05 · Dutch (Netherlands)")
        XCTAssertEqual(ReviewDisplay.metadataLine(["Saved 1 Dec", nil, "  ", "Whisper"]), "Saved 1 Dec · Whisper")
    }

    func testApprovedSizesAndDefaults() {
        XCTAssertEqual(ReviewTextSize.allCases.map(\.rawValue), ["small", "medium", "large"])
        XCTAssertEqual(ReviewTextSize.allCases.map(\.pointSize), [12, 14, 17])
        XCTAssertEqual(ReviewDisplay.defaultTextSize, .medium)
        XCTAssertTrue(ReviewDisplay.showsTimestampsByDefault)
        XCTAssertNotEqual(ReviewDisplay.textSizeKey, ReviewDisplay.timestampsKey)
    }

    func testTimeIsPresentedWithoutInventingASeekTarget() {
        let line = ReviewLine(text: "A line.", start: 3_605.75, end: 3_608)
        XCTAssertEqual(ReviewLineTimestamp(line, playableDuration: nil).text, "1:00:05")
        XCTAssertNil(ReviewLineTimestamp(line, playableDuration: nil).seekLabel)
        XCTAssertNil(ReviewLineTimestamp(line, playableDuration: 3_605.75).seekLabel)
        XCTAssertEqual(ReviewLineTimestamp(line, playableDuration: 3_610).seekLabel, "Play from 1:00:05")
    }

    func testUntimedRowHasNeitherATimeNorASeekAction() {
        let line = ReviewLine(text: "No timing.", start: nil, end: nil)
        let timestamp = ReviewLineTimestamp(line, playableDuration: 20)
        XCTAssertNil(timestamp.text)
        XCTAssertNil(timestamp.seekLabel)
    }
}
