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
        let items = SidebarModel.items(recordings: capture.secure.recordings, meetings: capture.secure.meetings,
                                       jobs: capture.jobs, securing: capture.secure.jobs, runs: capture.runs.states)
        let sections = SidebarModel.sections(items, query: nav.query, text: { library.transcriptText($0.url) }, shows: nav.shows)
        let isGlass = if case .item = nav.destination, let detail = nav.detail { capture.runs.isGlass(detail.job.itemID) } else { false }
        HStack(spacing: 0) {
            Group {
                if nav.collapsed {
                    SidebarRail(nav: nav, agent: agent, permissions: permissions,
                                sections: SidebarModel.sections(items))
                } else {
                    SidebarView(nav: nav, library: library, agent: agent, permissions: permissions,
                                sections: sections, allItems: items)
                }
            }
            .overlay(alignment: .trailing) { Palette.line.frame(width: 1) }
            detail(items)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isGlass ? .clear : Palette.window)
        }
        .onChange(of: isGlass) { capture.mainWindow().isGlass = isGlass }
        // Nothing is behind a window in full screen; pressing Glass there leaves it.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) {
            if $0.object is MainWindow { capture.runs.isGlass = false }
        }
        .foregroundStyle(Palette.cream)
        .background { shortcuts }
        // The selected item may only now be listed (library refreshed) or gone.
        .onChange(of: library.recordings) { nav.updateDetail() }
        .onChange(of: library.meetings) { nav.updateDetail() }
        .onAppear { nav.updateDetail() }
    }

    /// Window-wide keys: ⌘, Settings, ⌘F search, ⌃⌘S the sidebar.
    private var shortcuts: some View {
        ZStack {
            Button("Settings") { nav.destination = .settings }.keyboardShortcut(",", modifiers: .command)
            Button("Search") {
                nav.collapsed = false
                nav.focusSearch += 1
            }
            .keyboardShortcut("f", modifiers: .command)
            Button("Toggle Sidebar") { withAnimation(.easeOut(duration: 0.2)) { nav.collapsed.toggle() } }
                .keyboardShortcut("s", modifiers: [.control, .command])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func detail(_ items: [SidebarItem]) -> some View {
        switch nav.destination {
        case .item:
            if let detail = nav.detail {
                AfterRecordingView(job: detail.job, player: detail.player, library: library, agent: agent, secure: capture.secure, projects: capture.projects, runs: capture.runs,
                                   recordNext: { capture.start(kind: detail.job.isMeeting ? .meeting : .video) },
                                   delete: { trash(detail.id, items: items) })
                    .id(detail.token)
            } else {
                empty
            }
        case .list:
            empty
        case .permissions: PermissionsPage(permissions: permissions)
        case .agent: AgentPage(agent: agent, library: library, nav: nav, projects: capture.projects, items: items)
        case .settings: SettingsPage(library: library, installer: installer)
        case .about: AboutPage()
        }
    }

    private var empty: some View {
        Text("No recordings yet. Start one with ⌃⌥R.")
            .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The detail's Delete (it asked already): the same path as bulk delete, with Undo and the next item opening.
    private func trash(_ id: String, items: [SidebarItem]) {
        // The next item opens from the rows the filter shows, unless the open one isn't among them.
        let all = SidebarModel.sections(items).flatMap(\.items), shown = all.filter { nav.shows($0.id) }
        let rows = shown.contains { $0.id == id } ? shown : all
        nav.trash(rows.filter { $0.id == id }, list: rows)
    }
}

