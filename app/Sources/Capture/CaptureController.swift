import AppKit
import SwiftUI

/// Idle → picking → recording → idle. Owns the picker, the session and its panels.
@Observable @MainActor
final class CaptureController {
    enum State { case idle, picking, recording(RecordingSession) }

    private(set) var state = State.idle
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let installer: ModelInstaller
    @ObservationIgnored private var panels: [NSPanel] = []
    @ObservationIgnored private var processingWindow: NSPanel?

    init(library: Library, installer: ModelInstaller) {
        self.library = library
        self.installer = installer
        HotKey.register { [weak self] in self?.toggle() }
    }

    /// Global hot key: start from idle, stop while recording, ignore while picking.
    func toggle() {
        switch state {
        case .idle: start()
        case .recording: stop()
        case .picking: break
        }
    }

    var session: RecordingSession? {
        if case .recording(let s) = state { s } else { nil }
    }

    var isIdle: Bool {
        if case .idle = state { true } else { false }
    }

    func start() {
        guard isIdle else { return }
        state = .picking
        Task {
            guard let target = await AreaPicker.pick() else { state = .idle; return }
            do {
                let session = try await RecordingSession(target: target, root: library.root)
                state = .recording(session)
                showPanels(for: session)
            } catch {
                state = .idle
                Self.alert("Couldn't start recording", error)
            }
        }
    }

    func stop() {
        guard let session else { return }
        end()
        Task {
            let partial: URL
            do { partial = try await session.stop() } catch {
                Self.alert("The recording didn't finish cleanly", error)
                return
            }
            await process(partial)
        }
    }

    /// Key frames, transcript, package; shows progress in the processing panel.
    private func process(_ partial: URL) async {
        let job = ProcessingJob()
        showProcessing(job)
        let transcribe: PackageWriter.Transcribe = { [installer] video, settings in
            let folder = try await installer.ensure(settings.model)
            return try await Transcriber.transcribe(audio: video, modelFolder: folder, language: settings.language)
        }
        do {
            let url = try await PackageWriter.process(partial: partial, transcribe: transcribe) { job.step = $0 }
            job.url = url
            job.manifest = try? Manifest.load(from: url)
        } catch {
            job.error = error.localizedDescription
            job.url = library.root
        }
        library.refresh()
    }

    private func showProcessing(_ job: ProcessingJob) {
        processingWindow?.close()
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Recorder"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        let host = NSHostingController(rootView: ProcessingView(job: job))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        panel.center()
        panel.orderFrontRegardless()
        processingWindow = panel
    }

    func discard() {
        guard let session else { return }
        end()
        Task { await session.discard() }
    }

    private func end() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        state = .idle
    }

    private func showPanels(for session: RecordingSession) {
        guard let screen = NSScreen.with(displayID: session.target.displayID) else { return }
        if session.target.mode == .area {
            // Red frame, light dim and label; ignores the mouse so the screen stays usable.
            let overlay = KeyPanel(frame: screen.frame, level: .floating)
            overlay.ignoresMouseEvents = true
            overlay.contentView = NSHostingView(rootView: AreaLockView(session: session, bounds: CGRect(origin: .zero, size: screen.frame.size)))
            overlay.orderFrontRegardless()
            panels.append(overlay)
        }
        let hud = KeyPanel(frame: .zero, level: .statusBar)
        let host = NSHostingView(rootView: HUDView(session: session, stop: { [weak self] in self?.stop() }))
        hud.contentView = host
        let size = host.fittingSize
        hud.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + 36, width: size.width, height: size.height), display: true)
        hud.orderFrontRegardless()
        panels.append(hud)
    }

    private static func alert(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}

extension LengthLevel {
    /// HUD colours on a dark background: white, yellow after 5 min, red after 10 min.
    var color: Color {
        switch self {
        case .ok: .white
        case .warn: Color(red: 1, green: 0.84, blue: 0.04)
        case .over: Color(red: 1, green: 0.41, blue: 0.38)
        }
    }
}

/// Canvas 4.1–4.2. Fixed width so a warning appearing later isn't clipped.
private struct HUDView: View {
    let session: RecordingSession
    let stop: () -> Void

    var body: some View {
        // Compact: no reserved width; long texts live in tooltips (the full warning is also in the menu).
        HStack(spacing: 12) {
            Circle().fill(.red).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(formatDuration(session.elapsed)).font(.title3.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(session.level.color)
                // "Over 5 min — consider wrapping up" → "Over 5 min"
                Text(session.level.warning.map { String($0.split(separator: " — ")[0]) } ?? "Recording")
                    .font(.caption).foregroundStyle(session.level.color.opacity(0.85))
            }
            // The panel is sized once at start; leave room for "10:00" and "Over 10 min" so nothing clips later.
            .frame(minWidth: 76, alignment: .leading)
            .help(session.level.warning ?? "")
            Capsule().fill(.white.opacity(0.2)).frame(width: 32, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(.green).frame(width: 32 * CGFloat(session.micLevel), height: 6) }
                .accessibilityLabel("Microphone level")
            VStack(alignment: .leading, spacing: 1) {
                Text("≈ \(TokenEstimator.format(session.tokens)) tokens").fontWeight(.semibold).monospacedDigit()
                Text("\(session.input.clicks.count) clicks").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .fixedSize()
            .help("Approximate cost of handing over the recording")
            Button("Stop", action: stop).buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(white: 0.11).opacity(0.95), in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}

/// Canvas 3.4: the area is locked while recording; everything outside is lightly dimmed but usable.
private struct AreaLockView: View {
    let session: RecordingSession
    let bounds: CGRect

    var body: some View {
        let r = session.target.rect
        ZStack(alignment: .topLeading) {
            Path { p in p.addRect(bounds); p.addRect(r) }.fill(.black.opacity(0.15), style: FillStyle(eoFill: true))
            Rectangle().strokeBorder(.red, lineWidth: 2).frame(width: r.width + 4, height: r.height + 4).offset(x: r.minX - 2, y: r.minY - 2)
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("\(formatDuration(session.elapsed))  Recording this area · \(Int(r.width)) × \(Int(r.height))").monospacedDigit()
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.white)
            .offset(x: r.minX, y: max(0, r.minY - 30))
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
    }
}
