import Foundation

// A running app that the Record bar can capture audio from.
nonisolated struct RunningApp: Identifiable, Hashable, Sendable {
    let id: String // bundle identifier
    let name: String
}

// How the App Audio menu orders the running apps (LTR-130): apps playing sound now
// first, then known call apps and browsers, then everything else.
nonisolated enum AppAudioChoices {
    struct Groups: Equatable, Sendable {
        var playing: [RunningApp] = []
        var calls: [RunningApp] = []
        var other: [RunningApp] = []
    }

    // UserDefaults key of the last app chosen in the menu.
    static let rememberedKey = "recordAppAudioBundleID"

    // Call apps and browsers. Safari is here because its sound plays through
    // com.apple.WebKit.GPU, so it never shows as playing.
    static let callApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.webex.meetingmanager",
        "Cisco-Systems.Spark", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.FaceTime",
        "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop", "ru.keepcoder.Telegram",
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "com.microsoft.edgemac",
        "org.mozilla.firefox", "com.brave.Browser",
    ]

    // Wavesweb Transcribe and Wavesweb Transcribe Dev never record each other.
    static func isOwn(_ bundleID: String) -> Bool {
        bundleID.hasPrefix("nl.wavesweb.LocalTranscriber")
    }

    // An app's own process, or a helper such as "<bundle id>.helper". Capture uses the same rule.
    static func belongs(_ process: String, to app: String) -> Bool {
        process == app || process.hasPrefix(app + ".")
    }

    // `playing` holds the bundle ids of processes playing sound now, helpers included.
    static func groups(_ apps: [RunningApp], playing: Set<String>) -> Groups {
        var groups = Groups()
        for app in apps.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            if playing.contains(where: { belongs($0, to: app.id) }) {
                groups.playing.append(app)
            } else if callApps.contains(app.id) {
                groups.calls.append(app)
            } else {
                groups.other.append(app)
            }
        }
        return groups
    }

    // The app to select: the current choice while it runs, else the remembered one while it runs.
    static func selection(current: String?, remembered: String?, among apps: [RunningApp]) -> String? {
        [current, remembered].compactMap { $0 }.first { id in apps.contains { $0.id == id } }
    }
}
