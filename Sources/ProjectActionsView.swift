import SwiftUI

struct ProjectActionsButton: View {
    @ObservedObject var library: LibraryStore
    let owner: String
    let open: (ProjectAction) -> String?
    let resolve: (ProjectAction, ActionDisposition) throws -> Void
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Label("Project actions", systemImage: "checklist").labelStyle(.iconOnly)
        }
        .help("Project actions")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ProjectActionsPopover(library: library, owner: owner, open: { action in
                let message = open(action)
                if message == nil { showing = false }
                return message
            }, resolve: resolve)
        }
    }
}

struct ProjectActionsPopover: View {
    @ObservedObject var library: LibraryStore
    let owner: String
    let open: (ProjectAction) -> String?
    let resolve: (ProjectAction, ActionDisposition) throws -> Void
    @State private var groups: [ActionGroup] = []
    @State private var readFailure = false
    @State private var message: String?

    private struct ActionGroup: Identifiable {
        let project: MemoryProject
        let actions: [ProjectAction]
        var id: String { project.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Project actions").font(.headline).foregroundStyle(Color.jrHeading)
            Text("Report priorities and actions assigned to \(owner)")
                .font(.caption).foregroundStyle(.secondary)
            if readFailure { Text("Some project actions couldn’t be loaded.").font(.caption).foregroundStyle(.orange) }
            if let message { Text(message).font(.caption).foregroundStyle(.orange) }
            if groups.isEmpty {
                Divider()
                Text("No open actions.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.project.name).font(.subheadline.bold()).foregroundStyle(Color.jrHeading)
                                ForEach(group.actions) { action in
                                    actionRow(action)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 440, alignment: .topLeading)
        .onAppear(perform: reload)
        .onChange(of: library.actionRevision) { reload() }
        .onChange(of: library.projects) { reload() }
        .onChange(of: owner) { reload() }
    }

    private func actionRow(_ action: ProjectAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(action.text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            let details = [action.owner, action.due].filter { !$0.isEmpty }
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 9) {
                Button(action.noteID == nil ? "Open report" : "Open note") {
                    message = open(action)
                }.buttonStyle(.link)
                Spacer()
                Button("Ignore") { apply(.ignored, to: action) }
                    .help("Dismiss this action without marking it as done")
                Button("Mark done") { apply(.done, to: action) }.buttonStyle(.bordered)
            }.font(.caption).controlSize(.small)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reload() {
        var failed = false
        groups = library.projectsByRecency.compactMap { project in
            do {
                let actions = try library.openActions(in: project, owner: owner)
                return actions.isEmpty ? nil : ActionGroup(project: project, actions: actions)
            } catch {
                failed = true
                return nil
            }
        }
        readFailure = failed
    }

    private func apply(_ disposition: ActionDisposition, to action: ProjectAction) {
        do {
            try resolve(action, disposition)
            message = nil
            reload()
        } catch { message = error.localizedDescription }
    }
}
