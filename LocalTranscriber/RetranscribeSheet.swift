import SwiftUI

// Re-transcribe… (LTR-120, doc-3 Addendum 22): the engine and the language for this one
// run. Settings are read for the starting choice and never changed.
struct RetranscribeSheet: View {
    let item: LibraryTranscript
    // The languages the menu lists for an engine, and whether it supports one at all.
    let languages: (TranscriptionEngine) -> [TranscriptionLanguage]
    let supports: (TranscriptionEngine, TranscriptionLanguage) -> Bool
    let openModels: () -> Void
    let start: (TranscriptionEngine, TranscriptionLanguage) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var engine: TranscriptionEngine
    // Kept while the engine changes, so a language comes back with an engine that supports it.
    @State private var chosen: TranscriptionLanguage?
    private let original: TranscriptionLanguage?

    init(item: LibraryTranscript, preferred: TranscriptionEngine,
         languages: @escaping (TranscriptionEngine) -> [TranscriptionLanguage],
         supports: @escaping (TranscriptionEngine, TranscriptionLanguage) -> Bool,
         openModels: @escaping () -> Void, start: @escaping (TranscriptionEngine, TranscriptionLanguage) -> Void) {
        (self.item, self.languages, self.supports) = (item, languages, supports)
        (self.openModels, self.start) = (openModels, start)
        let original = item.header.language.flatMap(TranscriptionLanguage.init)
        self.original = original
        _chosen = State(initialValue: original)
        _engine = State(initialValue: Retranscription.engine(
            preferred: preferred, madeBy: item.header.transcriber.flatMap(TranscriptionEngine.engine(forTranscriber:))
        ) { engine in Self.isInstalled(engine) && original.map { supports(engine, $0) } ?? true })
    }

    private static func isInstalled(_ engine: TranscriptionEngine) -> Bool {
        engine.canStartJob { ModelStore.store(for: $0)?.isInstalled == true }
    }

    private var language: TranscriptionLanguage? { chosen.flatMap { supports(engine, $0) ? $0 : nil } }

    private var choices: [TranscriptionLanguage] {
        Retranscription.languages(listed: languages(engine), original: original) { supports(engine, $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Re-transcribe “\(item.title)”")
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Engine").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Picker("Engine", selection: $engine) {
                        ForEach(TranscriptionEngine.allCases.filter { Self.isInstalled($0) }) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Text("Language").foregroundStyle(.secondary)
                    Picker("Language", selection: Binding(get: { language }, set: { chosen = $0 })) {
                        if language == nil { Text("Choose Language").tag(TranscriptionLanguage?.none) }
                        ForEach(choices) { Text($0.title).tag(TranscriptionLanguage?.some($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if let chosen, language == nil {
                Text("\(engine.title) doesn’t support \(chosen.title).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Replaces the transcript when it is done; the current one goes to the Trash. The title, audio, notes and bookmarks stay.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings › Models", action: openModels)
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Download or remove engines")
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Re-transcribe") {
                    if let language { start(engine, language) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(language == nil || !Self.isInstalled(engine))
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// The queue did not take the job.
struct RetranscribeRefusal: LocalizedError {
    let engine: TranscriptionEngine

    var errorDescription: String? {
        "\(engine.title) isn’t installed, or this transcript is already being transcribed again."
    }
}
