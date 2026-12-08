import AppKit
import SwiftUI

/// State of one post-Stop run, shown by ProcessingView.
@Observable @MainActor
final class ProcessingJob {
    var step: PackageWriter.Step?
    var manifest: Manifest?
    var error: String?
    var url: URL?
}

/// The floating panel that shows a ProcessingJob. Panels hide when the app deactivates and come back on the next
/// activation, so once the job is finished the panel closes instead: a stale "Ready" never reappears (B-013).
final class ProcessingPanel: NSPanel {
    let job: ProcessingJob

    init(job: ProcessingJob) {
        self.job = job
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Recorder"
        isReleasedWhenClosed = false
        level = .floating
        let host = NSHostingController(rootView: ProcessingView(job: job))
        host.sizingOptions = .preferredContentSize
        contentViewController = host
        NotificationCenter.default.addObserver(self, selector: #selector(appDidResignActive),
                                               name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func appDidResignActive() {
        if job.manifest != nil || job.error != nil { close() }
    }
}

/// Canvas 5.1: processing → ready, then the hand-off to Claude Code.
struct ProcessingView: View {
    let job: ProcessingJob

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(job.manifest != nil ? "Ready for Claude Code" : job.error != nil ? "Processing failed" : "Preparing the package…")
                .font(.title3.bold())

            VStack(alignment: .leading, spacing: 6) {
                row("Video saved", done: true)
                row("Key frames", step: .frames)
                row("Transcript, on this Mac", step: .transcript)
                row("Package written", step: .package)
            }

            if let m = job.manifest {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 2) {
                    GridRow {
                        Text(formatDuration(m.durationSec)).font(.headline).monospacedDigit()
                        Text("\(m.counts.frames)").font(.headline)
                        Text("\(m.counts.clicks)").font(.headline)
                        Text("≈ \(TokenEstimator.format(Double(m.tokenEstimate)))").font(.headline)
                    }
                    GridRow {
                        Text("length"); Text("key frames"); Text("clicks"); Text("tokens")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("In Claude Code, run")
                    Text("/recorder:last").monospaced()
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("/recorder:last", forType: .string)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }

            if let error = job.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }

            if let url = job.url {
                // ponytail: Finder until the Recordings window lands in A4.
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        .padding(24)
        .frame(width: 440, alignment: .leading)
    }

    private func row(_ label: String, step: PackageWriter.Step? = nil, done: Bool = false) -> some View {
        let isDone = done || job.manifest != nil || (step != nil && (job.step?.rawValue ?? -1) > step!.rawValue)
        let isCurrent = step != nil && job.step == step && job.manifest == nil && job.error == nil
        return HStack(spacing: 8) {
            if isCurrent {
                ProgressView().controlSize(.small).frame(width: 16)
            } else {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isDone ? .green : .secondary).frame(width: 16)
            }
            Text(label).foregroundStyle(isDone || isCurrent ? .primary : .secondary)
        }
    }
}
