import SwiftUI

struct ProjectActionsButton: View {
    @ObservedObject var library: LibraryStore
    let assignee: ActionAssignee
    let open: (ProjectAction) -> String?
    let resolve: (ProjectAction, ActionDisposition) throws -> Void
    let reopen: (ActionResolution, MemoryProject) throws -> Void
    @State private var showing = false
    @State private var projectID: String?

    var body: some View {
        Button { showing.toggle() } label: {
            Label("Project actions", systemImage: "checklist").labelStyle(.iconOnly)
        }
        .help("Project actions")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ProjectActionsPopover(library: library, assignee: assignee, projectID: $projectID, open: { action in
                let message = open(action)
                if message == nil { showing = false }
                return message
            }, resolve: resolve, reopen: reopen)
        }
    }
}

struct ProjectActionsPopover: View {
    @ObservedObject var library: LibraryStore
    let assignee: ActionAssignee
    @Binding var projectID: String?
    let open: (ProjectAction) -> String?
    let resolve: (ProjectAction, ActionDisposition) throws -> Void
    let reopen: (ActionResolution, MemoryProject) throws -> Void

    @State private var lists: [ProjectActionList] = []
    @State private var filter = ActionFilter.open
    @State private var search = ""
    @State private var readFailure = false
    @State private var error: String?
    @State private var confirmation: String?

    private enum ActionFilter: String, CaseIterable {
        case open = "Open", done = "Done", ignored = "Ignored"

        var disposition: ActionDisposition? {
            switch self {
            case .open: nil
            case .done: .done
            case .ignored: .ignored
            }
        }

        var emptyMessage: String {
            switch self {
            case .open: "No open actions."
            case .done: "No actions marked done."
            case .ignored: "No ignored actions."
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                projectSidebar
                Divider()
                actionLists
            }
            Divider()
            footer
        }
        .frame(width: 760, height: 540)
        .background(Color.jrSurface)
        .tint(.jrBlue)
        .onAppear(perform: reload)
        .onChange(of: library.actionRevision) { reload() }
        .onChange(of: library.projects) { reload() }
        .onChange(of: assignee) { reload() }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Label("Project actions", systemImage: "checklist")
                .font(.headline).foregroundStyle(Color.jrHeading)
            Spacer()
            Picker("Action status", selection: $filter) {
                ForEach(ActionFilter.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(value)
                }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 214)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search projects or actions", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7).frame(width: 216)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var projectSidebar: some View {
        VStack(spacing: 4) {
            projectRow("All projects", icon: "square.grid.2x2", id: nil, count: lists.reduce(0) { $0 + count(in: $1) })
                .padding(.horizontal, 8)
            Divider().padding(.horizontal, 12)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(lists.filter { projectMatches($0) || $0.id == projectID || count(in: $0) > 0 }) { list in
                        projectRow(list.project.name, icon: "folder", id: list.id, count: count(in: list))
                    }
                }.padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .padding(.top, 10).frame(width: 206)
        .background(Color.primary.opacity(0.035))
    }

    private func projectRow(_ name: String, icon: String, id: String?, count: Int) -> some View {
        let selected = projectID == id
        return Button {
            projectID = id
            error = nil
            confirmation = nil
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 16).foregroundStyle(selected ? Color.jrBlue : Color.secondary)
                Text(name).font(.callout.weight(selected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text(count.formatted()).monospacedDigit().font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal, 8).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color.jrBlue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue("\(count) \(filter.rawValue.lowercased())")
    }

    private var actionLists: some View {
        let visible = lists.filter { list in
            if let projectID { return list.id == projectID }
            return count(in: list) > 0 || (filter == .open && list.blocked != nil && projectMatches(list))
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 19) {
                if visible.isEmpty {
                    Text(query.isEmpty ? filter.emptyMessage : "No matches.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(visible) { list in
                    VStack(alignment: .leading, spacing: 9) {
                        projectHeader(list)
                        if filter == .open {
                            ForEach(openRows(in: list)) { action in actionRow(action, resolution: nil) }
                        } else {
                            ForEach(closedRows(in: list), id: \.resolution.id) { row in
                                actionRow(row.action, resolution: row.resolution)
                            }
                        }
                        if count(in: list) == 0 && projectID != nil {
                            Text(query.isEmpty ? filter.emptyMessage : "No matches.")
                                .font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19).padding(.vertical, 15)
        }
        .id(projectID)
    }

    private func projectHeader(_ list: ProjectActionList) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(list.project.name).font(.subheadline.bold()).foregroundStyle(Color.jrHeading)
                Spacer()
                if filter == .open, let date = list.reportDate {
                    Button { error = open(ProjectAction(project: list.project, text: "Project report")) } label: {
                        Text("Report · \(date.formatted(date: .abbreviated, time: .omitted))")
                    }.buttonStyle(.link).font(.caption)
                        .help("Open project report from \(date.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            if filter == .open, let current = list.current {
                contextLine("Current", text: current, color: .jrBlue)
            }
            if filter == .open, let blocked = list.blocked {
                contextLine("Blocked", text: blocked, color: .orange)
            }
        }
    }

    private func contextLine(_ label: String, text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actionRow(_ action: ProjectAction, resolution: ActionResolution?) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Circle().fill(resolution == nil ? (action.owner.isEmpty ? Color.secondary : .jrBlue) :
                                   (resolution?.outcome == .done ? .green : .secondary))
                .frame(width: 6, height: 6).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(action.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                let kind = action.owner.isEmpty ? "Report priority" : "Assigned to you"
                let date = resolution?.at.formatted(date: .abbreviated, time: .omitted)
                let due = action.match.due.isEmpty ? nil : "Due \(action.due)"
                let detail = [date ?? kind, due, action.evidenceCount > 1 ? "\(action.evidenceCount) sources" : nil].compactMap { $0 }
                HStack(spacing: 8) {
                    Text(detail.joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action.noteID == nil ? "Report" : "Note") { error = open(action) }
                        .buttonStyle(.link).help("Open the evidence for this action")
                    if let resolution {
                        Button("Reopen") {
                            update("Reopened this action.") { try reopen(resolution, action.project) }
                        }.buttonStyle(.bordered)
                    } else {
                        Button("Ignore") {
                            update("Moved to Ignored. You can reopen it there.") { try resolve(action, .ignored) }
                        }.buttonStyle(.plain).help("Dismiss this action. It stays in Ignored until reopened.")
                        Button {
                            update("Moved to Done. You can reopen it there.") { try resolve(action, .done) }
                        } label: {
                            Label("Done", systemImage: "checkmark")
                        }.buttonStyle(.bordered).help("Record completion. It stays in Done until reopened.")
                    }
                }.font(.caption).controlSize(.small)
            }
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }

    private var footer: some View {
        let status = error ?? (readFailure ? "Some projects couldn’t be loaded." : confirmation)
        return HStack(spacing: 8) {
            Image(systemName: error != nil || readFailure ? "exclamationmark.circle" : "info.circle").accessibilityHidden(true)
            Text(status ?? "Done records completion. Ignore dismisses an action. Both stay closed after new processing.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption).foregroundStyle(error != nil || readFailure ? Color.orange : .secondary)
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func projectMatches(_ list: ProjectActionList) -> Bool {
        query.isEmpty || list.project.name.localizedStandardContains(query)
    }
    private func matches(_ action: ProjectAction) -> Bool {
        query.isEmpty || action.text.localizedStandardContains(query) ||
            action.aliases.contains { $0.text.localizedStandardContains(query) }
    }
    private func openRows(in list: ProjectActionList) -> [ProjectAction] {
        let actions = projectMatches(list) ? list.open : list.open.filter(matches)
        return actions.filter { !$0.owner.isEmpty } + actions.filter { $0.owner.isEmpty }
    }
    private func closedRows(in list: ProjectActionList) -> [(resolution: ActionResolution, action: ProjectAction)] {
        list.closed.filter { $0.resolution.outcome == filter.disposition && (projectMatches(list) || matches($0.action)) }
    }
    private func count(in list: ProjectActionList) -> Int {
        filter == .open ? openRows(in: list).count : closedRows(in: list).count
    }

    private func reload() {
        let projects = library.projects.filter { !$0.archived }
        if !projects.contains(where: { $0.id == projectID }) { projectID = nil }
        var failed = false
        lists = projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { project in
            do { return try library.projectActions(in: project, assignee: assignee) }
            catch {
                failed = true
                return ProjectActionList(project: project)
            }
        }
        readFailure = failed
    }

    private func update(_ message: String, operation: () throws -> Void) {
        do {
            try operation()
            error = nil
            confirmation = message
            reload()
        } catch { self.error = error.localizedDescription }
    }
}
