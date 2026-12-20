import XCTest
@testable import TranscriptCore

// LTR-130: the App Audio menu's groups, the own-app filter and the remembered app.
final class AppAudioChoicesTests: XCTestCase {
    private let finder = RunningApp(id: "com.apple.finder", name: "Finder")
    private let chrome = RunningApp(id: "com.google.Chrome", name: "Google Chrome")
    private let safari = RunningApp(id: "com.apple.Safari", name: "Safari")
    private let zoom = RunningApp(id: "us.zoom.xos", name: "zoom.us")
    private let music = RunningApp(id: "com.apple.Music", name: "Music")

    func testPlayingAppsComeFirstThenCallAppsThenTheRest() {
        let groups = AppAudioChoices.groups([zoom, finder, safari, music, chrome], playing: ["com.apple.Music"])
        XCTAssertEqual(groups.playing, [music])
        XCTAssertEqual(groups.calls, [chrome, safari, zoom])
        XCTAssertEqual(groups.other, [finder])
    }

    func testAHelperPlayingCountsForItsApp() {
        let groups = AppAudioChoices.groups([chrome, finder], playing: ["com.google.Chrome.helper"])
        XCTAssertEqual(groups.playing, [chrome])
        XCTAssertEqual(groups.calls, [])
    }

    func testASimilarBundleIDIsNotAHelper() {
        XCTAssertFalse(AppAudioChoices.belongs("com.google.ChromeX", to: "com.google.Chrome"))
        XCTAssertEqual(AppAudioChoices.groups([chrome], playing: ["com.google.ChromeX"]).playing, [])
    }

    func testEitherBuildOfThisAppIsOwn() {
        XCTAssertTrue(AppAudioChoices.isOwn("nl.wavesweb.LocalTranscriber"))
        XCTAssertTrue(AppAudioChoices.isOwn("nl.wavesweb.LocalTranscriberDev"))
        XCTAssertFalse(AppAudioChoices.isOwn("nl.wavesweb.Other"))
    }

    func testTheCurrentChoiceWinsWhileItRuns() {
        XCTAssertEqual(AppAudioChoices.selection(current: zoom.id, remembered: chrome.id, among: [zoom, chrome]), zoom.id)
    }

    func testTheRememberedAppIsSelectedWhenItRuns() {
        XCTAssertNil(AppAudioChoices.selection(current: nil, remembered: zoom.id, among: [finder]))
        XCTAssertEqual(AppAudioChoices.selection(current: nil, remembered: zoom.id, among: [finder, zoom]), zoom.id)
        // A chosen app that quit falls back to the remembered one.
        XCTAssertEqual(AppAudioChoices.selection(current: chrome.id, remembered: zoom.id, among: [zoom]), zoom.id)
        XCTAssertNil(AppAudioChoices.selection(current: nil, remembered: nil, among: [zoom]))
    }
}
