#if DEBUG
import AppKit
import SwiftUI

// Debug builds only: installs a model from a local folder (one that holds
// the folder named in its manifest), so tests reuse a verified copy instead of
// downloading. The files go through the same staging and checksum
// verification as the download in Settings.
struct ModelDeveloperMenu: Commands {
    var body: some Commands {
        CommandMenu("Developer") {
            ForEach(TranscriptionEngine.allCases.filter { $0 != .appleSpeech }) { engine in
                Button("Install \(engine.title) from Folder…") {
                    guard let store = ModelStore.store(for: engine) else { return }
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.message = "Choose a folder that contains \(store.manifest.name)"
                    guard panel.runModal() == .OK, let source = panel.url else { return }
                    store.install(fromFolder: source)
                }
            }
        }
    }
}
#endif
