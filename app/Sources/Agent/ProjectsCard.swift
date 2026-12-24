import SwiftUI

/// Design 021/07: the Agent page's projects, last used first: sessions, items, and Rename, Show in Finder and Remove.
struct ProjectsCard: View {
    let projects: ProjectStore
    let nav: MainNav
    let items: [SidebarItem]
    /// The chosen folder that isn't a project, until another one is chosen.
    @State var folder: ProjectFolder?
    @State private var renaming: String?
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @State private var removing: Project?

    /// "Used today", "Used yesterday", "Used 28 Nov".
    static func used(_ date: Date, now: Date = .now) -> String {
        let day = SidebarModel.day(date, now: now)
        return "Used " + (["Today", "Yesterday"].contains(day) ? day.lowercased() : date.formatted(.dateTime.day().month(.abbreviated)))
    }

    static func count(_ n: Int) -> String { n == 0 ? "No items" : MainNav.items(n) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Projects").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add Folder…", action: choose).buttonStyle(DarkButton())
            }
            Note(projects.projects.isEmpty ? "No projects yet. Use Claude Code with the Recorder plugin in a folder, or add one."
                                           : "Folders where you use Claude Code with the Recorder plugin show up here by themselves.")
                .padding(.top, 6)
            if let folder {
                FolderWarning(folder: folder, anyway: "Add Anyway", choose: choose) { projects.add($0); self.folder = nil }
                    .padding(.top, 14)
            }
            if !projects.projects.isEmpty {
                VStack(spacing: 0) {
                    ForEach(projects.projects) { project in
                        Palette.line.frame(height: 1)
                        row(project)
                    }
                }
                .padding(.top, 14)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
        .confirmationDialog("Remove “\(removing?.name ?? "")” from Recorder?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { project in
            Button("Remove", role: .destructive) { projects.remove(project.path) }
        } message: { _ in
            Text("Its recordings and meetings stay, without a project. No files are deleted. It comes back when a new Claude Code session starts there.")
        }
    }

    private func row(_ project: Project) -> some View {
        let exists = project.exists, sessions = projects.sessions(in: project.path)
        let count = items.filter { projects.project(of: $0.id)?.path == project.path }.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if renaming == project.path {
                    TextField("Name", text: $name)
                        .textFieldStyle(.plain).font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Palette.field, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.controlBorder))
                        .focused($nameFocused)
                        .onSubmit { projects.rename(project.path, to: name); renaming = nil }
                        .onExitCommand { renaming = nil }
                        .accessibilityLabel("Name of \(project.name)")
                } else {
                    Text(project.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(exists ? Palette.cream : Palette.tertiary)
                }
                Text(exists ? project.shortPath : "Folder not found · \(project.shortPath)")
                    .font(.system(size: 12)).foregroundStyle(exists ? Palette.tertiary : Palette.redText)
                    .truncationMode(.middle).help(project.path)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(sessions > 0 ? "● \(AgentPage.sessions(sessions))" : Self.used(project.lastUsedAt))
                .font(.system(size: 12.5)).foregroundStyle(sessions > 0 ? Palette.green : Palette.tertiary)
                .accessibilityLabel(sessions > 0 ? AgentPage.sessions(sessions) : Self.used(project.lastUsedAt))
                .frame(width: 128, alignment: .leading)
            Button(Self.count(count)) {
                nav.projectFilter = .project(project.path)
                nav.collapsed = false
            }
            .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Palette.blueText)
            .help("Show only these in the sidebar")
            .accessibilityLabel("\(Self.count(count)) in \(project.name)")
            .frame(width: 104, alignment: .leading)
            Menu {
                Button("Rename") {
                    name = project.name
                    renaming = project.path
                    DispatchQueue.main.async { nameFocused = true } // once the field is there
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)]) }
                    .disabled(!exists)
                Button("Remove from Recorder…", role: .destructive) { removing = project }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.secondary)
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("Actions for \(project.name)")
        }
        .padding(.vertical, 10)
    }

    private func choose() {
        folder = nil
        guard let url = projects.pickFolder() else { return }
        let check = ProjectFolder.check(url.path)
        if case let .project(path) = check { projects.add(path) } else { folder = check }
    }
}
