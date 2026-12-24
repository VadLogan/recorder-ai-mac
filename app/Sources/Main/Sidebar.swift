import SwiftUI

/// Design 046 Sidebar: search, the Recordings and Meetings sections grouped by day, the footer and the pages.
struct SidebarView: View {
    let nav: MainNav
    let library: Library
    let agent: AgentMonitor
    let permissions: Permissions
    let sections: [SidebarSection]
    let allItems: [SidebarItem]
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchRow
            if nav.showsFilter { filterMenu }
            if !nav.query.trimmingCharacters(in: .whitespaces).isEmpty && sections.isEmpty {
                Text("Nothing matches “\(nav.query)”.")
                    .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            list
            if nav.selecting && nav.confirming { confirm } else if nav.selecting { selectBar } else if !nav.lastTrashed.isEmpty { undoBar } else { footer }
            pages
        }
        .frame(width: 280)
        .background(Palette.titleBar)
        .onChange(of: nav.focusSearch) { searchFocused = true }
    }

    // MARK: Search

    private var searchRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.tertiary)
                TextField("Search titles and transcripts", text: Binding(get: { nav.query }, set: { nav.query = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onExitCommand { nav.query = ""; searchFocused = false }
                    .accessibilityLabel("Search recordings and meetings")
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
            Button { nav.toggleSelecting() } label: {
                Text(nav.selecting ? "Done" : "Select").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(nav.selecting ? .white : Palette.cream)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(nav.selecting ? Palette.blue : Palette.control, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(nav.selecting ? "Leave select mode" : "Select items to delete")
            .accessibilityAddTraits(nav.selecting ? .isSelected : [])
            SidebarToggle(nav: nav, size: 32)
        }
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
    }

    /// 021/08: which project's items to show, each choice with its number of items.
    private var filterMenu: some View {
        let title = switch nav.filter {
        case .all: "All projects"
        case .none: "No project"
        case let .project(path): nav.projects?.project(at: path)?.name ?? ""
        }
        func choice(_ name: String, _ filter: ProjectFilter) -> some View {
            Toggle(name, isOn: Binding(get: { nav.filter == filter }, set: { _ in nav.projectFilter = filter }))
                .badge(Text("\(allItems.filter { filter.shows(nav.projects?.project(of: $0.id)?.path) }.count)"))
        }
        return Menu {
            choice("All projects", .all)
            Divider()
            ForEach(nav.projects?.projects ?? []) { choice($0.name, .project($0.path)) }
            Divider()
            choice("No project", .none)
        } label: {
            PopupLabel(title: title, size: 12.5, height: 30)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("Show project: \(title)")
        .padding(EdgeInsets(top: 2, leading: 12, bottom: 4, trailing: 12))
    }

    // MARK: List

    /// B-051: each heading sits outside the scrolling rows, so both stay in view: Recordings on top; Meetings right under
    /// the last recording when they fit, else at the bottom of the list area; with Meetings open, right under Recordings.
    /// An open section's rows scroll in their own area, no taller than they are, so a short list leaves no gap.
    private var list: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                if allItems.isEmpty {
                    Text("No recordings yet. Start one with ⌃⌥R.")
                        .font(.system(size: 13)).foregroundStyle(Palette.tertiary)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                }
                ForEach(Array(sections.enumerated()), id: \.element.kind) { index, section in
                    if index > 0 { Rectangle().fill(Palette.line).frame(height: 1) }
                    heading(section).padding(EdgeInsets(top: index > 0 ? 2 : 4, leading: 8, bottom: 2, trailing: 8))
                    if nav.selecting { pickAllBox(section).padding(.horizontal, 8) }
                    if nav.isOpen(section.kind) {
                        ScrollView {
                            rows(section)
                                .padding(EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 8))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[section.kind] = $0 }
                        }
                        .frame(maxHeight: heights[section.kind] ?? .infinity)
                        .layoutPriority(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { nav.move(-1, in: visibleIDs); return .handled }
            .onKeyPress(.downArrow) { nav.move(1, in: visibleIDs); return .handled }
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                nav.askDelete(open: rows.first { $0.id == nav.selectedID })
                return .handled
            }
            .onChange(of: nav.selectedID) { _, id in
                // After the section opens (a selection from outside), so the row exists to scroll to.
                if let id { DispatchQueue.main.async { proxy.scrollTo(id) } }
            }
        }
    }

    /// Each open section's rows' height, so its scroll area is no taller than they are.
    @State private var heights: [PackageKind: CGFloat] = [:]
    private var visibleIDs: [String] { SidebarModel.visibleIDs(sections, open: nav.openKinds) }
    /// Every listed row in order, for ⇧-click ranges and the next item after a delete.
    private var rows: [SidebarItem] { sections.flatMap(\.items) }

    private func heading(_ section: SidebarSection) -> some View {
        let open = nav.isOpen(section.kind)
        return Button { withAnimation(.easeOut(duration: 0.15)) { nav.toggle(section.kind) } } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .heavy))
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(section.title.uppercased()).font(.system(size: 12, weight: .bold)).tracking(0.6)
                Spacer()
                Text("\(section.items.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.tertiary)
            }
            .padding(.horizontal, 8).frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(section.title), \(section.items.count)")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ section: SidebarSection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(section.days, id: \.title) { day in
                Text(day.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.tertiary)
                    .padding(EdgeInsets(top: 6, leading: 28, bottom: 2, trailing: 10))
                    .accessibilityAddTraits(.isHeader)
                ForEach(day.items) { item in
                    // A Stop with the window open: the new row slides into the top.
                    row(item).id(item.id).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }

    @ViewBuilder private func row(_ item: SidebarItem) -> some View {
        if nav.selecting { pickRow(item) } else { browseRow(item) }
    }

    private func browseRow(_ item: SidebarItem) -> some View {
        let selected = nav.selectedID == item.id
        let read = agent.snapshot.lastRead(of: item.id) != nil
        return Button {
            // ⌘-click and ⇧-click pick several items without the Select button.
            let flags = NSEvent.modifierFlags
            if flags.contains(.command) {
                if let open = rows.first(where: { $0.id == nav.selectedID }), open.canDelete { nav.pick(open) }
                nav.pick(item)
            } else if flags.contains(.shift) {
                nav.pickRange(to: item, in: rows)
            } else {
                nav.lastTrashed = []
                nav.destination = .item(item.id)
            }
            listFocused = true
        } label: {
            SidebarRow(item: item, read: read, project: nav.showsFilter && nav.filter == .all ? nav.projects?.project(of: item.id)?.name ?? "No project" : nil)
                .padding(.horizontal, 10).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Select mode: a checkbox instead of the icon; an item being processed or secured is dimmed and can't be picked.
    private func pickRow(_ item: SidebarItem) -> some View {
        let picked = nav.picked.contains(item.id)
        return Button {
            if NSEvent.modifierFlags.contains(.shift) { nav.pickRange(to: item, in: rows) } else { nav.pick(item) }
            listFocused = true
        } label: {
            HStack(alignment: .top, spacing: 10) {
                PickBox(state: picked ? .all : .none).padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    Text(item.createdAt.formatted(date: .omitted, time: .shortened) + " · " + Self.pickMeta(item))
                        .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(picked ? Palette.picked : .clear, in: RoundedRectangle(cornerRadius: 8))
            .opacity(item.canDelete ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.canDelete)
        .accessibilityLabel(item.title)
        .accessibilityValue(!item.canDelete ? "Processing, can’t delete yet" : picked ? "Selected" : "Not selected")
        .accessibilityAddTraits(.isToggle)
    }

    static func pickMeta(_ item: SidebarItem) -> String {
        switch item.state {
        case _ where !item.canDelete: "Processing, can’t delete yet"
        case .processing: "" // never deletable
        case .failed: "Failed"
        case .ready: formatDuration(item.durationSec) + " · " + (item.marks?.text ?? item.sizeBytes.formatted(.byteCount(style: .file)))
        }
    }

    /// "All recordings 2 of 5": empty, checked or a dash.
    private func pickAllBox(_ section: SidebarSection) -> some View {
        let (state, text) = nav.pickState(section)
        let label = "All \(section.title.lowercased())"
        return Button { nav.pickAll(section) } label: {
            HStack(spacing: 10) {
                PickBox(state: state)
                Text(label).font(.system(size: 12.5, weight: .semibold))
                Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.tertiary)
            }
            .padding(.horizontal, 10).frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue("\(text) selected")
    }

    // MARK: Footer and pages

    /// 007 / B-022: count and total size, below the list (never over it).
    private var footer: some View {
        Text(SidebarModel.footer(allItems, filter: nav.filter, shows: nav.shows))
            .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }

    /// Select mode: "3 selected" and Delete….
    private var selectBar: some View {
        HStack(spacing: 8) {
            Text(nav.pickedText).font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Button { nav.askDelete() } label: {
                Text("Delete…").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Palette.onRed)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(nav.picked.isEmpty ? Palette.redDisabled : Palette.red, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(nav.picked.isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Palette.bar)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }

    /// "Move 3 items to the Trash?" in place of the bar.
    private var confirm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(nav.confirmTitle).font(.system(size: 13, weight: .semibold))
            Text("Their folders go to the macOS Trash and leave the list. Agents can no longer read them. Empty the Trash to delete them for good.")
                .font(.system(size: 12)).lineSpacing(2).foregroundStyle(Palette.confirmText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button { nav.confirming = false } label: {
                    Text("Cancel").font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Palette.control, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.controlBorder))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Button { nav.confirmDelete(rows) } label: {
                    Text("Move to Trash").font(.system(size: 12.5, weight: .bold)).foregroundStyle(Palette.onRed)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Palette.red, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .background(Palette.confirm)
        .overlay(alignment: .top) { Palette.red.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Confirm delete")
    }

    /// After a delete, until the next action: "Moved 3 items to the Trash" and Undo.
    private var undoBar: some View {
        HStack(spacing: 8) {
            Text(nav.undoText).font(.system(size: 12)).foregroundStyle(Palette.cream)
            Spacer()
            Button { nav.undoTrash() } label: {
                Text("Undo").font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Palette.control, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.controlBorder))
            }
            .buttonStyle(.plain)
        }
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 10))
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
        .accessibilityElement(children: .contain)
    }

    private var pages: some View {
        VStack(spacing: 2) {
            ForEach(SidebarPage.allCases, id: \.self) { page in
                let selected = nav.destination == page.destination
                let note = page.note(permissions: permissions, agent: agent)
                Button { nav.lastTrashed = []; nav.destination = page.destination } label: {
                    HStack(spacing: 10) {
                        page.icon(agent: agent).frame(width: 22)
                        Text(page.title).font(.system(size: 13, weight: .medium))
                        Spacer()
                        if let note {
                            HStack(spacing: 4) {
                                if page == .permissions, !permissions.allGranted {
                                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                                }
                                if page == .agent { AgentDotView(state: agent.state, size: 7) }
                                Text(note.text)
                            }
                            .font(.system(size: 11.5)).foregroundStyle(note.color)
                        }
                    }
                    .padding(.horizontal, 10).frame(minHeight: 36)
                    .background(selected ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(note.map { "\(page.title), \($0.text)" } ?? page.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(8)
        .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }
}

/// A checkbox drawn as in the design: empty, red with a tick, or red with a dash.
struct PickBox: View {
    let state: MainNav.PickState

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(state == .none ? Color.clear : Palette.red)
            .overlay {
                if state == .none { RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.boxBorder, lineWidth: 1.5) }
                if state == .all { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) }
                if state == .some { Capsule().fill(.white).frame(width: 8, height: 2) }
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

/// A row: kind icon, title, then the time, length (or step, or Failed), marks or size, and Read.
struct SidebarRow: View {
    let item: SidebarItem
    let read: Bool
    /// 021: with items of every project listed, a ready row's project in place of its size.
    var project: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SidebarItemIcon(item: item)
                .frame(width: 22, height: 22)
                .background(Palette.control, in: RoundedRectangle(cornerRadius: 6))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 6) {
                    Text(item.createdAt.formatted(date: .omitted, time: .shortened))
                    meta
                    if read { Text("Read").foregroundStyle(Palette.green).fixedSize() }
                    if let project, item.state == .ready, item.secure == nil {
                        Text("· \(project)").foregroundStyle(Palette.secondary).truncationMode(.tail).layoutPriority(-1)
                    }
                }
                .lineLimit(1)
                .font(.system(size: 11.5)).foregroundStyle(Palette.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var meta: some View {
        switch item.state {
        case _ where item.secure != nil:
            Text(SecureReview.status(item.secure!)).monospacedDigit().foregroundStyle(Palette.yellow)
        case let .processing(step):
            Text(step).foregroundStyle(Palette.yellow)
        case .failed:
            Text("Failed").foregroundStyle(Palette.redText)
        case .ready:
            HStack(spacing: 0) {
                Text(formatDuration(item.durationSec)).monospacedDigit()
                    .foregroundStyle(LengthLevel(seconds: item.durationSec).sidebarColor)
                if let detail = item.marks?.text ?? (project == nil ? item.sizeBytes.formatted(.byteCount(style: .file)) : nil) {
                    Text(" · " + detail)
                }
            }
        }
    }
}

/// Waveform for a meeting, a yellow ring while processing, the mark state for a recording with marks, a warning when
/// failed, else a video icon.
struct SidebarItemIcon: View {
    let item: SidebarItem
    var size: CGFloat = 13

    var body: some View {
        Group {
            if !item.canDelete { // processing or being secured
                Circle().strokeBorder(Palette.yellow, lineWidth: 2).frame(width: 10, height: 10)
            } else if item.state == .failed {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.redText)
            } else if item.kind == .meeting {
                Image(systemName: "waveform").foregroundStyle(Palette.meeting)
            } else if let marks = item.marks {
                Image(systemName: marks.symbol).foregroundStyle(Palette.yellow)
            } else {
                Image(systemName: "play.rectangle").foregroundStyle(Palette.secondary)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .accessibilityHidden(true)
    }
}

extension LengthLevel {
    /// The length rule's colour on the main window (yellow after 5 min, red after 10).
    var sidebarColor: Color {
        switch self { case .ok: Palette.tertiary; case .warn: Palette.yellow; case .over: Palette.redText }
    }
}

/// The pages under the list.
enum SidebarPage: CaseIterable {
    case permissions, agent, settings, about

    var destination: Destination {
        switch self { case .permissions: .permissions; case .agent: .agent; case .settings: .settings; case .about: .about }
    }

    var title: String {
        switch self { case .permissions: "Permissions"; case .agent: "Agent"; case .settings: "Settings"; case .about: "About" }
    }

    struct Note { let text: String; let color: Color }

    /// "2 of 3 allowed" in amber (grey "3 of 3" when all are), the agent's sessions or state, "⌘," for Settings.
    @MainActor func note(permissions: Permissions, agent: AgentMonitor) -> Note? {
        switch self {
        case .permissions:
            let n = permissions.grantedCount, m = Permissions.Kind.allCases.count
            return permissions.allGranted ? Note(text: "\(n) of \(m)", color: Palette.tertiary)
                                          : Note(text: "\(n) of \(m) allowed", color: Palette.yellow)
        case .agent:
            switch agent.state {
            case .none: return Note(text: "Not connected", color: Palette.tertiary)
            case .connected: return Note(text: AgentPage.sessions(agent.snapshot.processes.count), color: Palette.green)
            case .reading: return Note(text: "Reading", color: Palette.blueText)
            }
        case .settings: return Note(text: "⌘,", color: Palette.tertiary)
        case .about: return nil
        }
    }

    /// The rail's tooltip: "Permissions: 2 of 3 allowed".
    @MainActor func railLabel(permissions: Permissions, agent: AgentMonitor) -> String {
        guard self != .settings, let note = note(permissions: permissions, agent: agent) else { return title }
        return "\(title): \(note.text)"
    }

    @MainActor @ViewBuilder func icon(agent: AgentMonitor) -> some View {
        switch self {
        case .permissions: Image(systemName: "shield").font(.system(size: 14, weight: .semibold))
        case .agent:
            BotGlyph(state: agent.state)
        case .settings: Image(systemName: "slider.horizontal.3").font(.system(size: 14, weight: .semibold))
        case .about: Image(systemName: "info.circle").font(.system(size: 14, weight: .semibold))
        }
    }
}

/// The macOS sidebar symbol: hides the sidebar to the rail, or shows it again (⌃⌘S).
struct SidebarToggle: View {
    let nav: MainNav
    var size: CGFloat

    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { nav.collapsed.toggle() } } label: {
            Image(systemName: "sidebar.left").font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.secondary)
                .frame(width: size, height: size)
                .background(Palette.control, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.controlBorder))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(nav.collapsed ? "Show sidebar · ⌃⌘S" : "Hide sidebar · ⌃⌘S")
        .accessibilityLabel(nav.collapsed ? "Show sidebar" : "Hide sidebar")
        .accessibilityValue(nav.collapsed ? "Collapsed" : "Expanded")
    }
}

/// Design 046/09: the sidebar collapsed to a 64 pt rail.
struct SidebarRail: View {
    let nav: MainNav
    let agent: AgentMonitor
    let permissions: Permissions
    let sections: [SidebarSection]

    var body: some View {
        VStack(spacing: 4) {
            SidebarToggle(nav: nav, size: 40)
            ForEach(SidebarModel.kinds, id: \.self) { kind in
                let items = sections.first { $0.kind == kind }?.items ?? []
                let title = kind == .meeting ? "Meetings" : "Recordings"
                Palette.line.frame(width: 40, height: 1).padding(.vertical, 6)
                Button { withAnimation(.easeOut(duration: 0.2)) { nav.expand(on: kind) } } label: {
                    Image(systemName: kind == .meeting ? "waveform" : "play.rectangle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(kind == .meeting ? Palette.meeting : Palette.cream)
                        .frame(width: 40, height: 40)
                        .background(items.contains { $0.id == nav.selectedID } ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            Text("\(items.count)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(Palette.blue, in: Capsule())
                                .offset(x: -1, y: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(title) · \(items.count)")
                .accessibilityLabel("\(title): \(items.count). Expands the sidebar on \(title.lowercased())")
                Text(kind == .meeting ? "MEET" : "REC").font(.system(size: 10, weight: .bold)).tracking(0.4)
                    .foregroundStyle(Palette.tertiary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            Palette.line.frame(width: 40, height: 1).padding(.vertical, 4)
            ForEach(SidebarPage.allCases, id: \.self) { page in
                let label = page.railLabel(permissions: permissions, agent: agent)
                Button { nav.destination = page.destination } label: {
                    page.icon(agent: agent)
                        .frame(width: 40, height: 40)
                        .background(nav.destination == page.destination ? Palette.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            if page == .permissions, !permissions.allGranted {
                                Circle().fill(Palette.yellow).frame(width: 8, height: 8)
                                    .overlay(Circle().strokeBorder(Palette.titleBar, lineWidth: 2))
                                    .offset(x: -7, y: 7)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(nav.destination == page.destination ? .isSelected : [])
            }
        }
        .foregroundStyle(Palette.cream)
        .padding(EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0))
        .frame(width: 64)
        .frame(maxHeight: .infinity)
        .background(Palette.titleBar)
    }
}
