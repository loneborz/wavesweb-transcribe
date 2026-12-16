#if DEBUG
import AppKit
import CoreMedia

// One fixed state of the window for the website's captures (scripts/capture-hero.py).
// Debug builds only, and only with `-demoScene` on the command line: every value
// comes from launch arguments, which override the preferences without changing them.
// The views are the real ones; nothing is recorded and no permission is asked.
@MainActor
struct DemoScene {
    enum Step: String { case record, review, read, note }

    // Levels of the demo audio, one per source every `interval` seconds, on LiveLevel's scale.
    private struct Levels: Decodable {
        var interval: Double
        var microphone: [Float]
        var app: [Float]
    }

    static let current = DemoScene()

    let step: Step
    let library: URL
    let title: String
    // Where the recording is (`record`), as the clock reads it, and its one bookmark.
    let since: Date
    let bookmark: BookmarksFile
    // Where the playhead rests and what is searched (`read`, `note`).
    let playhead: Double
    let query: String
    private let height: Double
    private let levels: Levels

    private init?() {
        let defaults = UserDefaults.standard
        guard let step = Step(rawValue: defaults.string(forKey: "demoScene") ?? "") else { return nil }
        // A bookmark made outside the sandbox carries access to its folder until it is released.
        var isStale = false
        guard let data = defaults.data(forKey: "demoLibrary"),
              let library = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale),
              let file = try? Data(contentsOf: library.appendingPathComponent(".levels.json")),
              let levels = try? JSONDecoder().decode(Levels.self, from: file)
        else { fatalError("demo library can't be read") }
        self.step = step
        self.library = library
        self.levels = levels
        title = defaults.string(forKey: "demoTitle") ?? ""
        since = Date(timeIntervalSince1970: defaults.double(forKey: "demoSince"))
        bookmark = BookmarksFile(recordingID: UUID()).adding(milliseconds: defaults.integer(forKey: "demoBookmark")).file
        playhead = defaults.double(forKey: "demoPlayhead")
        query = defaults.string(forKey: "demoQuery") ?? ""
        height = defaults.double(forKey: "demoHeight")
    }

    func levelsNow() -> SourceLevels {
        let index = Int(Date.now.timeIntervalSince(since) / levels.interval)
        guard levels.app.indices.contains(index) else { return SourceLevels() }
        return SourceLevels(microphone: levels.microphone[index], app: levels.app[index])
    }

    // At the smallest width, on a Retina display, without remembering that place.
    func placeWindow() {
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
        window.setFrameAutosaveName("")
        let screen = (NSScreen.screens.first { $0.backingScaleFactor == 2 } ?? window.screen)?.visibleFrame ?? .zero
        let size = NSSize(width: window.minSize.width, height: height)
        window.setFrame(NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
        window.makeFirstResponder(nil)
    }
}
#endif
