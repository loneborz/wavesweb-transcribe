import SwiftUI
import AppKit

// What the window can do for the job. The Processing section only draws; saving,
// copying and dismissing need the window (panels, notices, confirmation).
struct ProcessingActions {
    var save: (TranscriptionJob) -> Void
    // Returns whether the pasteboard accepted the text.
    var copy: (TranscriptionJob) -> Bool
    var retry: (TranscriptionJob) -> Void
    var dismiss: (TranscriptionJob) -> Void
    // Stops the running job (LTR-81).
    var cancel: (TranscriptionJob) -> Void
}

// The sidebar's Queue section (LTR-106): the inputs that wait for their language
// (`waiting`, drawn by the sidebar), then the job the app is working on, the jobs that
// wait their turn (their language is chosen, LTR-72) and those that need attention.
// Every job is one selectable row that opens its Transcribing view; its actions are
// also in the row's context menu. The section is there only while any of these are.
struct ProcessingSection<Waiting: View>: View {
    let queue: BatchQueue
    let jobs: [TranscriptionJob]
    let actions: ProcessingActions
    @Binding var isExpanded: Bool
    let selection: SidebarSelection?
    let select: (SidebarSelection) -> Void
    @ViewBuilder let waiting: Waiting

    var body: some View {
        SidebarDisclosureHeader(isExpanded: $isExpanded) { header }
        if isExpanded {
            waiting
            ForEach(jobs) { job in
                let tag = SidebarSelection.job(job.id)
                ProcessingRow(job: job)
                    .modifier(SidebarPill(isActive: selection == tag) { select(tag) })
                    .contextMenu { JobActionsMenu(job: job, actions: actions) }
                    .id(tag)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("Queue")
                if queue.isProcessing {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Processing")
                }
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textCase(nil)
                .lineLimit(2)
        }
        .frame(minWidth: 0, alignment: .leading)
    }

    private var summary: String {
        var parts: [String] = []
        let choosing = queue.pending.count
        if choosing > 0 { parts.append(choosing == 1 ? "1 needs a language" : "\(choosing) need a language") }
        if jobs.contains(where: { !$0.isWaiting && !$0.isSettled }) { parts.append("1 running") }
        let waiting = jobs.filter(\.isWaiting).count
        if waiting > 0 { parts.append("\(waiting) waiting") }
        let settled = jobs.filter(\.isSettled)
        if !settled.isEmpty {
            parts.append(
                settled.allSatisfy { $0.savedTranscriptURL != nil } ? "Saved, with a warning"
                    : settled.allSatisfy { $0.status == .cancelled } ? "Cancelled"
                    : "Needs attention")
        }
        return parts.joined(separator: " · ")
    }
}

// A job's actions, for its row's context menu (the Transcribing view has the same).
private struct JobActionsMenu: View {
    let job: TranscriptionJob
    let actions: ProcessingActions

    var body: some View {
        if case .complete = job.state {
            Button("Copy Transcript") { _ = actions.copy(job) }
            if job.saveError != nil, job.savedTranscriptURL == nil {
                Button("Save Transcript…") { actions.save(job) }
            }
            Divider()
        }
        if job.canRetry {
            Button("Retry") { actions.retry(job) }
            Divider()
        }
        switch job.source {
        case .file(let url): RevealButton(url: url)
        }
        Divider()
        if job.status.canDismiss {
            Button("Dismiss") { actions.dismiss(job) }
        } else {
            Button("Cancel") { actions.cancel(job) }.disabled(job.cancelRequested)
        }
    }
}

// One job in the Queue: status, name, language and stage, and a wine progress bar while
// it runs. Every part truncates, so the sidebar never grows past its width.
private struct ProcessingRow: View {
    let job: TranscriptionJob

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            statusIcon
                .frame(width: 14, height: 14)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(job.title)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(job.languageTitle) · \(Text(job.stage).foregroundStyle(job.isFailure ? Color.red : Color.secondary))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if case .transcribing = job.state {
                    Group {
                        if let progress = job.progress {
                            ProgressView(value: progress.coverage)
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    .controlSize(.small)
                    .tint(Theme.wine)
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .help(job.displayName)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.state {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .transcribing:
            Image(systemName: "waveform").foregroundStyle(Theme.wine)
        case .complete:
            job.savedTranscriptURL == nil
                ? Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                : Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "stop.circle").foregroundStyle(.secondary)
        }
    }
}

// How a job is named and described in the Queue and its Transcribing view.
extension TranscriptionJob {
    // A transcript made again by its title, a recording by its entry's name, without
    // ".m4a"; a file by its own name.
    var title: String {
        if let replacing { return replacing.item.title }
        return recording != nil ? (displayName as NSString).deletingPathExtension : displayName
    }

    var languageTitle: String {
        TranscriptionLanguage.allCases.first { $0.locale == locale }?.title ?? locale.identifier
    }

    var isFailure: Bool {
        switch state {
        case .failed: true
        case .complete: savedTranscriptURL == nil
        default: false
        }
    }

    // The accurate stage, in the words of the processing steps.
    var stage: String {
        if cancelRequested && status == .running { return "Cancelling…" }
        return switch state {
        case .waiting: "Waiting"
        case .transcribing(let phase): phase?.label ?? "Transcribing…"
        case .complete: savedTranscriptURL == nil ? "Not saved" : "Saved, with a warning"
        case .failed(let stage, _): stage.failureTitle
        case .cancelled: "Cancelled"
        }
    }
}

// Shared by the per-job details so every figure is formatted one way.
enum MetricsFormat {
    // "12m processed in 1m 4s · 11.3× realtime".
    static func completion(for transcript: Transcript, processingDuration: Duration) -> String {
        let processingTime = Self.processingDuration(processingDuration)
        var text = "Processed in \(processingTime)"
        if let media = transcript.duration.flatMap(mediaDuration) {
            text = "\(media) processed in \(processingTime)"
        }
        if let speed = transcript.duration.flatMap({ realtimeSpeed(mediaDuration: $0, processingDuration: processingDuration) }) {
            text += " · \(speed) realtime"
        }
        return text
    }

    static func mediaDuration(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }

        if seconds < 60 {
            let tenths = (seconds * 10).rounded() / 10
            return "\(number(tenths, decimals: tenths.rounded() == tenths ? 0 : 1))s"
        }

        guard seconds < Double(Int.max) else { return nil }
        let wholeSeconds = Int(seconds)
        let hours = wholeSeconds / 3600
        let minutes = (wholeSeconds % 3600) / 60
        return hours > 0
            ? "\(hours)h \(twoDigits(minutes))m"
            : "\(minutes)m"
    }

    static func realtimeSpeed(mediaDuration: TimeInterval, processingDuration: Duration) -> String? {
        guard mediaDuration.isFinite, mediaDuration > 0 else { return nil }
        let elapsedSeconds = seconds(processingDuration)
        guard elapsedSeconds > 0 else { return nil }

        let speed = mediaDuration / elapsedSeconds
        guard speed.isFinite, speed > 0 else { return nil }

        let rounded = speed >= 20 ? speed.rounded() : (speed * 10).rounded() / 10
        let decimals = speed < 20 && rounded.rounded() != rounded ? 1 : 0
        return "\(number(rounded, decimals: decimals))×"
    }

    static func processingDuration(_ duration: Duration) -> String {
        let seconds = seconds(duration)
        if seconds < 60 {
            let tenths = (seconds * 10).rounded() / 10
            return "\(number(tenths, decimals: tenths.rounded() == tenths ? 0 : 1))s"
        }

        guard seconds < Double(Int.max) else { return "\(number(seconds, decimals: 0))s" }
        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 {
            return "\(hours)h \(twoDigits(minutes))m \(twoDigits(remainingSeconds))s"
        }
        return "\(minutes)m \(remainingSeconds)s"
    }

    private static func seconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private static func number(_ value: Double, decimals: Int) -> String {
        String(
            format: decimals == 0 ? "%.0f" : "%.1f",
            locale: Locale(identifier: "en_US_POSIX"),
            value
        )
    }

    private static func twoDigits(_ value: Int) -> String {
        String(format: "%02d", value)
    }
}
