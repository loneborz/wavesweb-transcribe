// swift-tools-version: 6.2
import PackageDescription

// Test foundation only: `swift test` compiles the pure, Apple-Speech-free files
// that already live in the app's folder (no copy, no Xcode project change, no
// test code in the app target). The app itself is built by the Xcode project.
let package = Package(
    name: "TranscriptCore",
    platforms: [.macOS(.v26)],
    // The app's WhisperKit pin (Xcode Package.resolved: 1.2.0, a2e6e622), for
    // the local tokenizer's parity and fail-closed tests.
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.2.0"),
    ],
    targets: [
        .target(
            name: "TranscriptCore",
            dependencies: [.product(name: "WhisperKit", package: "argmax-oss-swift")],
            path: "LocalTranscriber",
            // ModelStore.swift is
            // Foundation-only and here for its install and removal tests.
            // WhisperLocalTokenizer.swift is here for its tokenizer tests.
            // WaveformLoader.swift is here so its AVAssetReader settings are tested on real files,
            // AudioTrackWriter.swift so a recording's timing is, LiveAudioFeed.swift so live text's is.
            exclude: [
                "Assets.xcassets", "AudioReviewPlayer.swift", "BatchQueue.swift", "ContentView.swift", "Credits.rtf",
                "LibraryStore.swift", "MyApp.swift", "OutputDestination.swift", "Recorder.swift", "RecordingCloseGuard.swift",
                "ProcessingSidebar.swift", "RecordingRecovery.swift",
                "SettingsView.swift", "Theme.swift", "TranscriptReviewView.swift",
                "TranscriptionService.swift", "ModelDeveloperMenu.swift", "WhisperTranscriptionService.swift", "CohereTranscriptionService.swift",
                "WorkspaceSidebar.swift", "FolderIconSheet.swift", "NotesEditor.swift", "StagingView.swift", "DemoScene.swift",
                "LiveSession.swift", "LiveView.swift", "RecordingTitler.swift", "RetranscribeSheet.swift",
            ],
            sources: ["Transcript", "ModelStore.swift", "WhisperLocalTokenizer.swift", "WaveformLoader.swift", "AudioTrackWriter.swift", "LiveAudioFeed.swift"],
            // Same as the app target (SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor).
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "TranscriptCoreTests",
            dependencies: ["TranscriptCore", .product(name: "WhisperKit", package: "argmax-oss-swift")],
            path: "Tests/TranscriptCoreTests",
            exclude: ["Fixtures"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ],
    swiftLanguageModes: [.v5]
)
