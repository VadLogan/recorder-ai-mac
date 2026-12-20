import SwiftUI

/// Spec 046: the main window's content: the sidebar on the left, the selected thing on the right.
struct MainView: View {
    let nav: MainNav
    let capture: CaptureController
    let library: Library
    let agent: AgentMonitor
    let permissions: Permissions
    let installer: ModelInstaller

    var body: some View {
        HStack(spacing: 0) {
            SidebarPlaceholder(nav: nav, capture: capture, library: library)
                .frame(width: 280)
                .background(Palette.titleBar)
                .overlay(alignment: .trailing) { Palette.line.frame(width: 1) }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.window)
        }
        .foregroundStyle(Palette.cream)
        // The selected item may only now be listed (library refreshed) or gone.
        .onChange(of: library.recordings) { nav.updateDetail() }
        .onChange(of: library.meetings) { nav.updateDetail() }
        .onAppear { nav.updateDetail() }
    }

    @ViewBuilder private var detail: some View {
        switch nav.destination {
        case .item:
            if let detail = nav.detail {
                AfterRecordingView(job: detail.job, player: detail.player, library: library, agent: agent,
                                   recordNext: { capture.start(kind: detail.job.isMeeting ? .meeting : .video) },
                                   delete: { trash(detail.job) })
                    .id(ObjectIdentifier(detail))
            } else {
                empty
            }
        case .list:
            empty
        case .permissions, .agent, .settings, .about:
            ScrollView { SettingsView(permissions: permissions, library: library, installer: installer, agent: agent) }
        }
    }

    private var empty: some View {
        Text("No recordings yet. Start one with ⌃⌥R.")
            .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func trash(_ job: ProcessingJob) {
        try? library.trash(at: job.folder)
        nav.destination = .list
    }
}

/// Task 1 stand-in for the sidebar: every item, newest first.
private struct SidebarPlaceholder: View {
    let nav: MainNav
    let capture: CaptureController
    let library: Library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(nav.listIDs(), id: \.self) { id in
                    Button(title(id)) { nav.destination = .item(id) }
                        .buttonStyle(.plain)
                        .padding(8)
                        .background(nav.selectedID == id ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach([("Permissions", Destination.permissions), ("Agent", .agent), ("Settings", .settings), ("About", .about)], id: \.0) {
                    let d = $0.1
                    Button($0.0) { nav.destination = d }.buttonStyle(.plain).padding(8)
                }
            }
            .padding(8)
        }
        .onChange(of: capture.jobs.count) {}
    }

    private func title(_ id: String) -> String {
        library.recordings.first { $0.id == id }?.manifest.title ?? library.meetings.first { $0.id == id }?.manifest.title ?? "Processing…"
    }
}
