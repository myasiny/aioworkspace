import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuickLookUI

extension Color {
    static let jrSidebar = adaptive(0x00295C, 0x0B192B)
    static let jrHeading = adaptive(0x00295C, 0xECF4FF)
    static let jrBlue = adaptive(0x0052BA, 0x8BC4FF)
    static let jrActionBlue = adaptive(0x0052BA, 0x2765B4)
    static let jrSky = Color(red: 0.40, green: 0.77, blue: 0.96)
    static let jrCanvas = adaptive(0xF2F7FC, 0x111B29)
    static let jrSurface = adaptive(0xFFFFFF, 0x1B293B)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: Double((value >> 16) & 0xFF) / 255,
                    green: Double((value >> 8) & 0xFF) / 255,
                    blue: Double(value & 0xFF) / 255,
                    alpha: 1)
        }
        let lightColor = rgb(light)
        let darkColor = rgb(dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        })
    }
}

struct YasinJrApp: App {
    @StateObject private var model = AppModel()
    @State private var settingsAfterSetup = false
    @AppStorage("darkAppearance") private var darkAppearance = false

    private var appearance: ColorScheme {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--preview") { return arguments.contains("--dark-preview") ? .dark : .light }
        return darkAppearance ? .dark : .light
    }

    var body: some Scene {
        Window("YasinJr", id: "main") {
            Group {
                if let library = model.library {
                    WorkspaceView(model: model, library: library, recorder: model.recorder, darkAppearance: $darkAppearance)
                        .frame(minWidth: 1080, minHeight: 740)
                } else {
                    VStack(spacing: 16) {
                        Image(systemName: "bolt.fill").font(.largeTitle)
                        Text("YasinJr could not open its settings")
                        Text(model.error ?? "").textSelection(.enabled)
                        Button("Setup Details") { model.showSetup = true }
                    }.padding(40)
                }
            }
            .tint(.jrBlue).preferredColorScheme(appearance)
            .background(WorkspaceWindowRegistration())
            .sheet(isPresented: $model.showSetup, onDismiss: {
                if settingsAfterSetup {
                    settingsAfterSetup = false
                    model.showSettings = true
                }
            }) {
                SetupView(issues: model.setupIssues, checking: model.checkingSetup,
                          settings: model.library == nil ? nil : {
                    settingsAfterSetup = true
                    model.showSetup = false
                }, recheck: { Task { await model.checkSetup() } }, close: { model.showSetup = false })
            }
        }.defaultSize(width: 1280, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) { Button("New Codex Project…") { model.splitSource = nil; model.showNewProject = true }.keyboardShortcut("n") }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { model.showSettings = true }.keyboardShortcut(",") }
            CommandGroup(replacing: .appTermination) { Button("Quit YasinJr") { Task { await model.recorder.stop(); NSApp.terminate(nil) } }.keyboardShortcut("q").disabled(model.recorder.state == .stopping) }
        }
        MenuBarExtra {
            MenuPanel(model: model, recorder: model.recorder).preferredColorScheme(appearance)
        } label: { RecordingMenuLabel(recorder: model.recorder, model: model) }.menuBarExtraStyle(.window)
    }
}
struct WorkspaceWindowRegistration: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowObserver { WindowObserver() }
    func updateNSView(_ view: WindowObserver, context: Context) {}

    final class WindowObserver: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            guard let window else { return }
            NSApp.setActivationPolicy(.regular)
            NotificationCenter.default.addObserver(self, selector: #selector(workspaceClosed(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
        }

        @objc private func workspaceClosed(_ notification: Notification) { NSApp.setActivationPolicy(.accessory) }
    }
}

struct RecordingMenuLabel: View {
    @ObservedObject var recorder: RecordingController
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: recorder.active ? "bolt.circle.fill" : "bolt.fill")
            .accessibilityLabel(recorder.active ? "YasinJr transcribing" : "YasinJr")
            .onChange(of: model.showSetup, initial: true) { _, show in
                if show { openWindow(id: "main"); NSApp.activate() }
            }
            .task {
                if ProcessInfo.processInfo.arguments.contains("--snapshot") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
            }
    }
}
struct MenuPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var recorder: RecordingController
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("YasinJr", systemImage: "bolt.fill").font(.title3.bold())
                .foregroundStyle(Color.jrHeading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let library = model.library { MenuProjectPicker(library: library, model: model, disabled: recorder.active) }
            Text(recorder.active ? recorder.message : model.processingTitle.map { "Organizing: \($0)" } ?? model.status).font(.caption).foregroundStyle(.secondary)
            if let start = recorder.started, recorder.state == .recording { Text(start, style: .timer).font(.title2).monospacedDigit() }
            Button {
                Task {
                    if recorder.state == .recording { await recorder.stop() }
                    else { await model.startCapture() }
                }
            } label: { Label(recorder.state == .recording ? "Stop & Prepare Notes" : "Start Transcription", systemImage: recorder.state == .recording ? "stop.fill" : "mic.fill").frame(maxWidth: .infinity) }
            .buttonStyle(JRPrimaryButtonStyle()).tint(.jrBlue).controlSize(.large)
            .disabled(model.managingProjects || model.library?.project == nil || model.library?.project?.archived == true || recorder.state == .preparing || recorder.state == .stopping)
            Text("Your mic starts off. Speech stays local; notes use Codex.").font(.caption2).foregroundStyle(.secondary)
            if recorder.state == .recording {
                Button { Task { await recorder.toggleMicrophone() } } label: { Label(recorder.micEnabled ? "Mute My Microphone" : "Include My Voice (Mic Is Off)", systemImage: recorder.micEnabled ? "mic.fill" : "mic.slash.fill") }.disabled(recorder.micChanging)
                Button("Show Capture Controls") { model.showCaptureControls() }
            }
            if let error = recorder.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(5) }
            if recorder.needsCapturePermission { CapturePermissionButton() }
            if !model.setupIssues.isEmpty {
                Button { model.showSetup = true; showWindow() } label: {
                    Label("Setup needs attention", systemImage: "exclamationmark.circle")
                }
            }
            Divider()
            Button { model.splitSource = nil; model.showNewProject = true; showWindow() } label: { Label("New Codex Project…", systemImage: "folder.badge.plus") }.disabled(recorder.active)
            Button { showWindow() } label: { Label("Open Workspace", systemImage: "rectangle.split.2x1") }
            HStack {
                Button("Settings…") { model.showSettings = true; showWindow() }
                Spacer()
                Button("Quit") { Task { await recorder.stop(); NSApp.terminate(nil) } }.disabled(recorder.state == .stopping)
            }.font(.caption)
        }.padding(20).frame(width: 350)
    }
    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate()
    }
}
struct MenuProjectPicker: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var model: AppModel
    let disabled: Bool
    private var activeSelection: String? { library.project?.archived == false ? library.selectedID : nil }
    var body: some View {
        Picker("Codex Project", selection: Binding(get: { activeSelection }, set: { library.select($0); model.saveSelection() })) {
            if activeSelection == nil {
                Text(library.projects.contains { !$0.archived } ? "Choose a project" : "No active projects").tag(nil as String?)
            }
            ForEach(library.projectsByRecency.filter { !$0.archived }) { p in
                Text(p.host.isLocal ? p.name : "\(p.name) · \(p.host.name)").tag(Optional(p.id))
            }
        }.disabled(disabled || model.managingProjects)
    }
}

struct WorkspaceView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryStore
    @ObservedObject var recorder: RecordingController
    @Binding var darkAppearance: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var tab = "Notes"
    @State private var selectedJob: String?
    @State private var noteToDelete: KnowledgeJob?
    @State private var search = ""
    @State private var showArchived = false
    @State private var projectPage = 0
    @State private var notePage = 0
    @State private var showUsage = false
    @State private var showCopyright = false
    @State private var showNote = false
    @State private var noteTitle = ""
    @State private var noteText = ""
    @State private var exportingHandoff = false
    @State private var conversation: ProjectConversation?
    @State private var revealRequest = 0
    @State private var reportRevealRequest = 0
    @State private var documentationExpanded = false
    @State private var settingsRepositoryID: String?
    var selection: KnowledgeJob? { library.jobs.first { $0.id == selectedJob } }
    private var visibleProjects: [MemoryProject] {
        library.projectsByRecency.filter { showArchived || !$0.archived }
    }
    private func matchingJobs(search: String) -> [KnowledgeJob] {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return library.jobs }
        return library.jobs.filter { job in
            let fields = [job.reference, job.id, job.conciseName, job.briefSummary ?? "", job.title]
            return fields.contains(where: { $0.localizedCaseInsensitiveContains(search) })
                || (job.state == .complete && library.read(job).localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 235)
            VStack(spacing: 0) {
                topbar
                if let project = library.project {
                    VStack(alignment: .leading, spacing: 12) {
                        projectHeader(project)
                        workspaceTools
                        if tab == "Current" {
                            ScrollView { currentPanel }.defaultScrollAnchor(.top).id("\(project.id):\(reportRevealRequest)")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            inboxPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        errorBanner
                    }.padding(.horizontal, 24).padding(.vertical, 14)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        emptyWorkspace
                        errorBanner
                        Spacer()
                    }.padding(24)
                }
            }.background(Color.jrCanvas)
        }
        .sheet(isPresented: $model.showNewProject) { CreateProjectView(model: model, parent: model.splitSource) }
        .sheet(isPresented: $model.showSettings, onDismiss: { settingsRepositoryID = nil }) {
            SettingsView(model: model, library: library, repositoryID: settingsRepositoryID)
        }
        .sheet(isPresented: $showNote) { noteSheet }
        .sheet(item: $conversation) { ProjectConversationView(conversation: $0) }
        .sheet(item: $model.projectToDelete) { RemoveProjectView(model: model, project: $0) }
        .alert("Delete note?", isPresented: Binding(get: { noteToDelete != nil }, set: { if !$0 { noteToDelete = nil } }),
               presenting: noteToDelete) { job in
            Button("Move to Trash", role: .destructive) { model.deleteNote(job) }
            Button("Cancel", role: .cancel) {}
        } message: { job in
            Text("Move YasinJr’s local copy of “\(job.conciseName)” to Trash. This applies only to the note in YasinJr.")
        }
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--preview") {
                selectedJob = library.jobs.first?.id
                if args.contains("--current-preview") { tab = "Current" }
                documentationExpanded = args.contains("--current-expanded-preview")
                if args.contains("--usage-preview") { showUsage = true }
            }
            if ProcessInfo.processInfo.arguments.contains("--settings") || ProcessInfo.processInfo.arguments.contains("--project-settings") { model.showSettings = true }
            WindowSnapshot.scheduleIfRequested()
        }
        .onChange(of: library.selectedID, initial: true) { _, id in
            let page = WorkspacePage(count: visibleProjects.count, index: projectPage)
            projectPage = visibleProjects.firstIndex { $0.id == id }.map(WorkspacePage.index(containing:)) ?? page.index
            if let index = library.jobs.firstIndex(where: { $0.id == selectedJob }) {
                notePage = WorkspacePage.index(containing: index)
            } else {
                selectedJob = library.jobs.first?.id
                notePage = 0
            }
            if !search.isEmpty { search = "" }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let project = library.project, !project.archived else { return false }
            guard !model.importing, !model.managingProjects else { return false }
            model.importFiles(urls, project: project); return true
        }
    }
    var sidebar: some View {
        let projects = visibleProjects
        let page = WorkspacePage(count: projects.count, index: projectPage)
        return VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) { Image(systemName: "bolt.fill").foregroundStyle(Color.jrSky).font(.title); Text("YasinJr").font(.system(size: 23, weight: .bold)) }.padding(.top, 18)
            HStack(spacing: 8) {
                Text("All-in-One Workspace").font(.system(size: 9, weight: .semibold)).tracking(1.6)
                Button { showCopyright = true } label: {
                    Label("Copyright", systemImage: "c.circle").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .help("Copyright")
                .popover(isPresented: $showCopyright) {
                    Text("© 2026 YasinJr")
                        .font(.callout).textSelection(.enabled).padding(16)
                }
            }.foregroundStyle(.white.opacity(0.72))
            HStack(spacing: 8) {
                Text("Codex Projects").font(.subheadline.bold())
                Spacer(minLength: 0)
                Button {
                    Task { await model.refresh() }
                } label: {
                    Group {
                        if model.refreshing { ProgressView().controlSize(.mini).tint(.white) }
                        else { Image(systemName: "arrow.clockwise") }
                    }.frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(model.refreshing)
                    .accessibilityLabel("Refresh Projects")
                    .help("Refresh Projects")
                Button {
                    showArchived.toggle()
                    projectPage = visibleProjects.firstIndex { $0.id == library.selectedID }
                        .map(WorkspacePage.index(containing:)) ?? 0
                    if !showArchived, library.project?.archived == true {
                        library.select(library.projectsByRecency.first(where: { !$0.archived })?.id)
                        model.saveSelection()
                    }
                } label: {
                    Image(systemName: showArchived ? "archivebox.fill" : "archivebox")
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                        .foregroundStyle(showArchived ? Color.jrSky : .white)
                }.buttonStyle(.plain)
                    .disabled(recorder.active || model.managingProjects)
                    .accessibilityLabel(showArchived ? "Hide Archived Projects" : "Show Archived Projects")
                    .help(showArchived ? "Hide Archived Projects" : "Show Archived Projects")
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(projects[page.range]) { p in
                        HStack(spacing: 0) {
                            Button { library.select(p.id); model.saveSelection() } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: p.archived ? "archivebox" : p.host.isLocal ? "folder" : "network")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                                        if let updated = library.lastUpdated(p) {
                                            Text("Updated \(updated.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.68))
                                                .help(updated.formatted(date: .abbreviated, time: .shortened))
                                        }
                                        if p.archived || !p.host.isLocal {
                                            Text(p.archived ? "Archived" : p.host.name).font(.system(size: 10)).opacity(0.6)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(recorder.active || model.managingProjects)
                            ProjectActionsMenu(model: model, project: p).padding(.trailing, 8)
                        }.background(library.selectedID == p.id ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .id(page.index)
            .onChange(of: projects.map(\.id)) { oldIDs, newIDs in
                let oldPage = WorkspacePage(count: oldIDs.count, index: projectPage)
                let newPage = WorkspacePage(count: newIDs.count, index: projectPage)
                if let id = library.selectedID, oldIDs[oldPage.range].contains(id) {
                    projectPage = newIDs.firstIndex(of: id).map(WorkspacePage.index(containing:)) ?? newPage.index
                } else { projectPage = newPage.index }
            }
            if page.count > 1 {
                WorkspacePagination(page: page, name: "Projects") { projectPage = $0 }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.processing) { organizingCard($0) }
                VStack(alignment: .leading, spacing: 14) {
                    Button { model.splitSource = nil; model.showNewProject = true } label: { Label("New Project", systemImage: "plus") }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).disabled(recorder.active || model.managingProjects)
                    Divider().overlay(.white.opacity(0.15))
                    Button { model.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }.buttonStyle(.plain)
                }
            }
        }.padding(20).foregroundStyle(.white).background(Color.jrSidebar)
    }

    private func organizingCard(_ activity: AppModel.ProcessingActivity) -> some View {
        Button { revealProcessingNote(activity.job) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text(activity.job.state == .complete ? "Finishing note" : "Organizing")
                    Spacer(minLength: 4)
                    Text(activity.started, style: .timer).monospacedDigit().lineLimit(1)
                }.font(.caption.weight(.semibold))
                Text(activity.job.title).font(.caption).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 46)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.active || model.managingProjects)
        .accessibilityHint("Opens the note in progress")
        .help("Show the note in progress")
    }

    private func revealProcessingNote(_ job: KnowledgeJob) {
        guard let project = library.projects.first(where: { $0.includesRecord(job.project.id) }) else { return }
        revealNote(job.id, in: project)
    }

    private func revealNote(_ id: String, in project: MemoryProject) {
        selectForNotification(project)
        search = ""
        tab = "Notes"
        selectedJob = id
        if let index = library.jobs.firstIndex(where: { $0.id == id }) {
            notePage = WorkspacePage.index(containing: index)
        }
        revealRequest += 1
    }

    private func selectForNotification(_ project: MemoryProject) {
        if project.archived { showArchived = true }
        if let index = visibleProjects.firstIndex(where: { $0.id == project.id }) {
            projectPage = WorkspacePage.index(containing: index)
        }
        if library.selectedID != project.id {
            library.select(project.id)
            model.saveSelection()
        }
    }

    private func openNotification(_ entry: ActivityEntry) -> String? {
        guard let project = library.projects.first(where: { $0.includesRecord(entry.projectID) }) else {
            return "This project is unavailable."
        }
        if recorder.active, library.selectedID != project.id { return "Stop capture before switching projects." }
        if model.managingProjects { return "Wait for the project change to finish." }
        switch entry.destination {
        case .note(let id):
            guard (try? library.allJobs(for: project).contains { $0.id == id }) == true else {
                return "This note is unavailable."
            }
            revealNote(id, in: project)
        case .report:
            selectForNotification(project)
            tab = "Current"
            reportRevealRequest += 1
        case .repository(let id):
            guard (try? library.settings(for: project).repositories.contains { $0.id == id }) == true else {
                return "This repository is unavailable."
            }
            selectForNotification(project)
            settingsRepositoryID = id
            model.showSettings = true
        case nil:
            return "This notification has no linked item."
        }
        return nil
    }

    private func openAction(_ action: ProjectAction) -> String? {
        if action.proofSource == "Confirmed status" {
            let source = library.folder(action.project).appendingPathComponent("current/STATUS.md")
            return NSWorkspace.shared.open(source) ? nil : "This source is unavailable."
        }
        let key = action.noteID.map { "note:" + $0 } ?? "report:\(action.project.id)"
        return openNotification(ActivityEntry(key: key, projectID: action.project.id, projectName: action.project.name,
                                              state: .completed, title: action.text, date: Date()))
    }

    var topbar: some View {
        HStack {
            HStack(spacing: 6) { Circle().fill(model.error == nil ? Color.green : Color.orange).frame(width: 6, height: 6); Text(model.lastFileSync == nil ? model.status : "Project files sync with Codex").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            if !model.setupIssues.isEmpty {
                Button { model.showSetup = true } label: { Label("Setup", systemImage: "exclamationmark.circle") }
                    .font(.caption)
            }
            Spacer()
            Button { showUsage = true } label: { Label("Usage", systemImage: "gauge.with.dots.needle.50percent") }
                .popover(isPresented: $showUsage) { UsageSummaryView(model: model, job: selection) }
            ActivityButton(activity: library.activity, open: openNotification, retryRepository: model.retryRepository)
            ProjectActionsButton(library: library, assignee: model.actionAssignee, open: openAction,
                                 resolve: model.resolveAction, reopen: model.reopenAction)
            Button { darkAppearance.toggle() } label: {
                Label(colorScheme == .dark ? "Switch to Light Theme" : "Switch to Dark Theme",
                      systemImage: colorScheme == .dark ? "sun.max" : "moon")
                    .labelStyle(.iconOnly)
            }.help(colorScheme == .dark ? "Switch to Light Theme" : "Switch to Dark Theme")
        }.padding(.horizontal, 28).frame(height: 48).background(Color.jrSurface)
    }
    private func projectHeader(_ project: MemoryProject) -> some View {
        HStack(spacing: 10) {
            Text(project.name).font(.system(size: 24, weight: .semibold)).foregroundStyle(Color.jrHeading)
                .lineLimit(1).help(project.name)
            if project.archived { Text("Archived").font(.caption.bold()).foregroundStyle(.orange) }
            Spacer()
            if recorder.active {
                if let started = recorder.started, recorder.state == .recording {
                    Text(started, style: .timer).font(.caption.monospacedDigit())
                }
                Button("Capture Controls") { model.showCaptureControls() }.font(.caption)
                    .disabled(recorder.state != .recording)
            }
            if recorder.needsCapturePermission { CapturePermissionButton() }
            Button {
                do { conversation = try model.projectConversation(in: project) }
                catch { model.error = error.localizedDescription }
            } label: {
                Label("Start Chat", systemImage: "bubble.left.and.text.bubble.right")
            }
            .buttonStyle(JRPrimaryButtonStyle())
            .disabled(project.archived || project.root == nil || model.managingProjects)
            .help("Start a Codex chat with this project’s current references")
            Button {
                Task {
                    if recorder.state == .recording { await recorder.stop() }
                    else { await model.startCapture() }
                }
            } label: {
                Label(recorder.state == .recording ? "Stop & Prepare Notes" : "Start Transcription",
                      systemImage: recorder.state == .recording ? "stop.fill" : "mic.fill")
            }.buttonStyle(JRPrimaryButtonStyle())
                .disabled(model.managingProjects || recorder.state == .preparing || recorder.state == .stopping || project.archived)
        }
    }

    var workspaceTools: some View {
        HStack {
            Picker("View", selection: $tab) { Text(library.pendingCount > 0 ? "Notes · \(library.pendingCount) pending" : "Notes").tag("Notes"); Text("Current Status").tag("Current") }.pickerStyle(.segmented).labelsHidden().frame(width: 290)
            Spacer()
            Button { showNote = true } label: { Label("Add Note", systemImage: "square.and.pencil") }.disabled(library.project?.archived == true)
            Button { chooseFiles() } label: { Label(model.importing ? "Importing…" : "Import Files or Folders", systemImage: "tray.and.arrow.down") }
                .disabled(library.project?.archived == true || model.importing || model.managingProjects)
            Button { if let project = library.project { saveHandoff(for: project) } } label: {
                if exportingHandoff { ProgressView().controlSize(.small).accessibilityLabel("Preparing handoff") }
                else { Label("Handoff", systemImage: "square.and.arrow.up") }
            }
            .disabled(exportingHandoff || library.project?.root == nil || model.managingProjects)
            .help("Save the project’s knowledge as Markdown")
        }.controlSize(.regular)
    }
    var inboxPanel: some View {
        let jobs = matchingJobs(search: search)
        let ids = jobs.map(\.id)
        let page = WorkspacePage(count: jobs.count, index: notePage)
        return HSplitView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Search Project Knowledge", text: Binding(get: { search }, set: searchNotes))
                            .textFieldStyle(.roundedBorder)
                        Button {
                            if let selectedJob, let index = ids.firstIndex(of: selectedJob) {
                                notePage = WorkspacePage.index(containing: index)
                                revealRequest += 1
                            }
                        } label: { Image(systemName: "scope") }
                            .disabled(selectedJob.map(ids.contains) != true)
                            .accessibilityLabel("Show Selected Note")
                            .help("Show Selected Note")
                        Button {
                            Task { await model.syncChats(force: true) }
                        } label: {
                            Group {
                                if model.syncingChats { ProgressView().controlSize(.mini) }
                                else { Image(systemName: "arrow.clockwise") }
                            }.frame(width: 16, height: 16)
                        }
                        .disabled(model.syncingChats || model.managingProjects || library.project?.archived == true)
                        .accessibilityLabel(model.syncingChats ? "Syncing Codex chats" : "Refresh Codex Chats")
                        .help("Check Codex chats now. Active chats wait for a quiet window.")
                    }.padding(.horizontal, 12).padding(.top, 12)
                    Text(jobs.count == 1 && library.jobs.count == 1 ? "1 note" : jobs.count == library.jobs.count ? "\(jobs.count) notes" : "\(jobs.count) of \(library.jobs.count) notes")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                    if let project = library.project, let progress = model.noteQueueStatus(for: project, jobs: library.jobs) {
                        Text(progress).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                    }
                    if jobs.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: library.jobs.isEmpty ? "tray" : "magnifyingglass").font(.title2)
                            Text(library.jobs.isEmpty ? "No notes yet" : "No matching notes").font(.callout)
                            if !search.isEmpty { Button("Clear Search") { searchNotes("") }.font(.caption) }
                        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(selection: $selectedJob) {
                            ForEach(jobs[page.range]) { job in
                                noteRow(job).tag(job.id).id(job.id)
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if page.count > 1 {
                            WorkspacePagination(page: page, name: "Notes") { index in
                                notePage = index
                                let nextPage = WorkspacePage(count: jobs.count, index: index)
                                selectedJob = jobs[nextPage.range].first?.id
                                revealRequest += 1
                            }.padding([.horizontal, .bottom], 12)
                        }
                    }
                }
                .onChange(of: ids, initial: true) { _, ids in
                    if let selectedJob, let index = ids.firstIndex(of: selectedJob) {
                        notePage = WorkspacePage.index(containing: index)
                    } else {
                        let page = WorkspacePage(count: ids.count, index: notePage)
                        notePage = page.index
                        selectedJob = ids[page.range].first
                    }
                }
                .onChange(of: revealRequest, initial: true) { _, request in
                    if request > 0, let selectedJob {
                        DispatchQueue.main.async { proxy.scrollTo(selectedJob, anchor: .center) }
                    }
                }
            }.frame(minWidth: 220, idealWidth: 280, maxWidth: 380, maxHeight: .infinity)
            Group {
                if let job = selection {
                    VStack(alignment: .leading, spacing: 10) { preview(job) }
                        .id(job.id)
                } else {
                    ContentUnavailableView("Select a Note", systemImage: "doc.text.magnifyingglass")
                }
            }.padding(18).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func searchNotes(_ query: String) {
        search = query
        notePage = 0
        let firstPage = matchingJobs(search: query).prefix(WorkspacePage.size)
        if !firstPage.contains(where: { $0.id == selectedJob }) { selectedJob = firstPage.first?.id }
        revealRequest += 1
    }

    private func noteRow(_ job: KnowledgeJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon(job)).foregroundStyle(job.state == .failed ? Color.orange : Color.jrBlue)
                    .accessibilityLabel(job.importedFileKind?.rawValue ?? job.kind)
                    .help(job.importedFileKind?.rawValue ?? job.kind)
                Text(job.conciseName).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if job.id == selectedJob {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
                Menu { noteActions(job) } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Note Actions")
                .help("Note Actions")
            }
            if let summary = job.briefSummary { Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            Text(job.reference).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
            HStack {
                Text(job.created.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text(job.moveInProgress != nil ? "Moving…" : job.state == .attached ? "Attachment" : job.state.rawValue.capitalized)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }.padding(.vertical, 5)
            .listRowBackground(job.id == selectedJob ? Color.jrBlue.opacity(0.1) : Color.clear)
            .contextMenu { noteActions(job) }
    }

    @ViewBuilder private func noteActions(_ job: KnowledgeJob) -> some View {
        let destinations = library.projectsByRecency.filter {
            !$0.archived && $0.root != nil && ProjectCatalog.key($0) != ProjectCatalog.key(job.project)
        }
        Menu("Move to Another Project") {
            ForEach(destinations) { project in
                Button(project.host.isLocal ? project.name : "\(project.name) · \(project.host.name)") {
                    Task { await model.moveNote(job, to: project) }
                }
            }
        }.disabled(destinations.isEmpty || !model.canDeleteNote(job))
        if job.state == .paused {
            Button("Resume Processing") { model.retry(job) }
                .disabled(!model.canDeleteNote(job) || library.project?.archived == true)
        } else {
            Button("Stop Pending") { model.stopPendingNote(job) }
                .disabled(job.state != .pending || !model.canDeleteNote(job))
        }
        Button("Delete Note…", role: .destructive) { noteToDelete = job }
            .disabled(!model.canDeleteNote(job))
    }
    func icon(_ job: KnowledgeJob) -> String {
        if let kind = job.importedFileKind { return kind.icon }
        if job.state == .attached { return "paperclip" }
        switch job.kind {
        case "Codex chat": return "bubble.left.and.bubble.right"
        case "Note": return "note.text"
        case "Transcript": return "waveform"
        case "Repository update": return "point.3.connected.trianglepath.dotted"
        default: return "doc.text"
        }
    }
    @ViewBuilder func preview(_ job: KnowledgeJob) -> some View {
        let source = library.sourceURL(job)
        let hasSource = FileManager.default.fileExists(atPath: source.path)
        let type = UTType(filenameExtension: source.pathExtension)
        let filePreview = job.state == .attached || type?.conforms(to: .image) == true ||
            type?.conforms(to: .audiovisualContent) == true || source.pathExtension.lowercased() == "pdf" ||
            ["doc", "docx", "pptx", "xlsx", "rtf"].contains(source.pathExtension.lowercased())
        HStack(spacing: 12) {
            Text((job.importedFileKind?.rawValue ?? job.kind).uppercased())
                .font(.system(size: 9, weight: .bold)).tracking(1.2).foregroundStyle(Color.jrBlue)
            JobReferenceView(job: job)
            Spacer(minLength: 0)
            if let id = job.sourceChatID, let url = URL(string: "codex://threads/\(id)") {
                Link("Source Chat", destination: url).font(.caption)
            }
            if job.threadID != nil {
                Button("Open Chat") { model.openChat(job) }.font(.caption).disabled(job.state == .processing)
            }
            Button { noteToDelete = job } label: {
                Label("Delete Note", systemImage: "trash").labelStyle(.iconOnly)
            }
            .help("Delete Note…")
            .disabled(!model.canDeleteNote(job))
        }
        if job.state == .complete {
            let markdown = job.includingOriginalFile(in: library.read(job))
            if job.notesEdited == true {
                Label("Updated in Codex or Your Editor", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(Color.jrBlue)
            }
            KnowledgePreview(note: NoteReadingContent(markdown: markdown, fallbackTitle: job.conciseName),
                             date: job.created, baseURL: URL(fileURLWithPath: library.historyURL(job).path, isDirectory: true),
                             projectSources: library.jobs.filter { $0.state == .complete })
        } else {
            Text(job.title).font(.title3.bold()).foregroundStyle(Color.jrHeading)
            if hasSource && filePreview {
                if job.state == .attached {
                    Label(job.extractionNotice ?? "Saved as a reference attachment.", systemImage: "paperclip")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Group {
                    if type?.conforms(to: .image) == true, source.pathExtension.lowercased() != "svg" {
                        SourceImagePreview(url: source)
                    } else { SourceQuickLook(url: source) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
            } else {
                PendingSourcePreview(job: job, library: library).layoutPriority(1)
            }
            if let path = job.originalPath { NoteCompanyContext(originalPath: path) }
        }
        if let error = job.error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        HStack {
            if [.failed, .pending, .paused].contains(job.state) {
                Button(job.state == .paused ? "Resume Processing" : job.state == .pending ? "Create AI Notes" : "Retry") { model.retry(job) }
                    .disabled(!model.canDeleteNote(job) || library.project?.archived == true)
            }
            if job.state == .complete, job.extractionComplete, job.cleanupPending || job.error != nil, FileManager.default.fileExists(atPath: library.stageURL(job).path) { Button("Retry Cleanup") { do { var copy = job; copy.cleanupPending = true; try library.update(copy); model.runQueue() } catch { model.error = error.localizedDescription } } }
            if job.state == .complete, !job.extractionComplete { Button("Reviewed — Remove Originals") { do { try library.confirmReviewed(job) } catch { model.error = error.localizedDescription } } }
            Spacer()
            if job.state == .attached && job.cleanupPending {
                Button("Retry Cleanup") { model.retryAttachmentCleanup(job) }
            }
            if hasSource { Button("Show Source in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source]) } }
        }.font(.caption)
    }
    @ViewBuilder var currentPanel: some View {
        if let project = library.project {
            let saved = library.savedProjectStatus(for: project)
            let documentation = saved?.handoffMarkdown
            VStack(alignment: .leading, spacing: 14) {
                projectStatusCard(project, saved: saved)
                DisclosureGroup(isExpanded: $documentationExpanded) {
                    if let documentation {
                        VStack(alignment: .leading, spacing: 12) {
                            if saved?.usesProjectDocumentation != true {
                                Text("Refresh Report to update this documentation.").font(.callout).foregroundStyle(.secondary)
                            }
                            reportWithReferences(documentation, project: project, formattedBlocks: true)
                        }
                    } else {
                        Text("Available after the next report update.").foregroundStyle(.secondary)
                    }
                } label: {
                    Label("Project Documentation", systemImage: "list.bullet.rectangle")
                }
                .disclosureGroupStyle(StatusDisclosureStyle(copyText: documentation))
            }
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)
        }
    }

    private func projectStatusCard(_ project: MemoryProject, saved: SavedProjectStatus?) -> some View {
        let busy = model.reportingProjectID == project.id
        let queued = model.requestedReports[project.id] != nil
        let hasEvidence = library.jobs.contains { $0.state == .complete } || library.confirmedStatus(for: project) != nil
        let stale = saved.map { $0.revision != library.projectStatusRevision(for: project, jobs: library.jobs) } ?? false
        let summary = saved?.quickSummaryMarkdown.flatMap { $0.isEmpty ? nil : QuickSummaryContent(markdown: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Project Briefing", systemImage: "text.bubble")
                        .font(.title3.bold()).foregroundStyle(Color.jrHeading)
                        .accessibilityAddTraits(.isHeader)
                    if let saved {
                        Text("\(saved.sourceCount) sources · \(saved.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                if busy { ProgressView().controlSize(.small) }
                Button(busy ? "Updating Report…" : queued ? "Report Queued" : saved == nil ? "Generate Report" : "Refresh Report") {
                    model.requestProjectStatus(project, requested: true)
                }
                .fixedSize()
                .disabled(busy || queued || !hasEvidence || project.archived || model.managingProjects)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .background(Color.jrBlue.opacity(0.08))

            Divider()

            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Quick Summary", systemImage: "bolt.fill")
                            .font(.headline).foregroundStyle(Color.jrHeading)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let summary {
                            ReportCopyButton(title: "Copy Quick Summary", text: summary.clipboardText)
                        }
                    }
                    if stale {
                        Label(busy || queued ? "New evidence will be included in the updated report." : "New evidence is available.",
                              systemImage: "clock.arrow.circlepath")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let summary {
                        reportMarkdown(summary.bodyMarkdown, project: project)
                        if !summary.references.isEmpty {
                            Divider().padding(.top, 4)
                            quickSummaryReferences(summary.references, project: project)
                        }
                    } else if busy || queued {
                        Text("Preparing the summary…").foregroundStyle(.secondary)
                    } else if hasEvidence && saved?.quickSummaryMarkdown == nil {
                        Text("Available after the next report refresh.").foregroundStyle(.secondary)
                    } else {
                        Text("Add source notes to build a summary.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color.jrBlue.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                if let saved {
                    Divider()
                    Text("Project Status Report")
                        .font(.headline).foregroundStyle(Color.jrHeading)
                        .accessibilityAddTraits(.isHeader)
                    reportWithReferences(saved.markdown, project: project)
                } else {
                    Text(busy ? "Reading saved project evidence." : queued ? "The report will update after the note queue." : "Add a note or sync a completed chat to build the report.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
        .statusCard()
        .onAppear {
            if hasEvidence { model.requestProjectStatus(project) }
        }
    }

    private func reportWithReferences(_ markdown: String, project: MemoryProject, formattedBlocks: Bool = false) -> some View {
        let report = QuickSummaryContent(markdown: markdown)
        return VStack(alignment: .leading, spacing: 12) {
            reportMarkdown(report.bodyMarkdown, project: project, formattedBlocks: formattedBlocks)
            if !report.references.isEmpty {
                Divider()
                quickSummaryReferences(report.references, project: project)
            }
        }
    }

    private func quickSummaryReferences(_ references: [String], project: MemoryProject) -> some View {
        let folder = library.folder(project)
        return ReferencesFooter(links: references.joined(separator: " · "),
                                baseURL: folder.appendingPathComponent("current", isDirectory: true))
            .environment(\.openURL, reportSourceOpening(for: folder))
    }

    private func reportMarkdown(_ text: String, project: MemoryProject, formattedBlocks: Bool = false) -> some View {
        let folder = library.folder(project)
        let labels = [
            "## Where things stand": "## Where Things Stand", "## What got done": "## What Got Done",
            "## What’s blocked": "## What’s Blocked", "## What to do next": "## What to Do Next",
            "## Workstream progress": "## Workstream Progress", "## Decisions and rationale": "## Decisions and Rationale",
            "## Risks and open questions": "## Risks and Open Questions", "## Handoff and next actions": "## Handoff and Next Actions"
        ]
        let quickLabels = [
            "Technical readiness": "Technical Readiness", "Delivery and approval": "Delivery and Approval",
            "Next action": "Next Action", "Waiting on": "Waiting On", "Decision needed": "Decision Needed"
        ]
        let body = text.split(separator: "\n", omittingEmptySubsequences: false)
            .drop(while: { $0.hasPrefix("# ") || $0.isEmpty })
            .map { line -> String in
                if let label = labels[String(line)] { return label }
                if let (old, new) = quickLabels.first(where: { line.hasPrefix("- **\($0.key)**") }) {
                    return "- **\(new)**" + line.dropFirst("- **\(old)**".count)
                }
                return String(line)
            }.joined(separator: "\n")
        return MarkdownNotes(text: body, scrollable: false, baseURL: folder.appendingPathComponent("current", isDirectory: true),
                             readingLayout: true, formattedBlocks: formattedBlocks)
            .environment(\.openURL, reportSourceOpening(for: folder))
    }

    private func reportSourceOpening(for folder: URL) -> OpenURLAction {
        OpenURLAction { url in
            guard url.isFileURL else { return .discarded }
            let destination = url.standardizedFileURL.resolvingSymlinksInPath()
            let projectFolder = folder.resolvingSymlinksInPath().path
            guard destination.path == projectFolder + "/current/STATUS.md"
                || destination.path == projectFolder + "/current/ACTIONS.json"
                || (destination.path.hasPrefix(projectFolder + "/history/") && destination.lastPathComponent == "notes.md") else { return .discarded }
            return NSWorkspace.shared.open(destination) ? .handled : .discarded
        }
    }
    var emptyWorkspace: some View {
        VStack(alignment: .leading, spacing: 18) { Image(systemName: "bolt.fill").font(.system(size: 40)).foregroundStyle(Color.jrBlue); Text("Your projects. Connected.").font(.title.bold()).foregroundStyle(Color.jrHeading); Text("Connect to Codex to see your projects, or create a new project to begin collecting knowledge.").foregroundStyle(.secondary); Button("Create a Codex Project") { model.splitSource = nil; model.showNewProject = true }.buttonStyle(JRPrimaryButtonStyle()); Button("Connection Settings") { model.showSettings = true } }.frame(maxWidth: .infinity, minHeight: 300, alignment: .leading).padding(30).background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 14))
    }
    @ViewBuilder var errorBanner: some View {
        if let error = model.error ?? library.error ?? recorder.error {
            HStack(alignment: .top) {
                Image(systemName: "exclamationmark.circle")
                Text(error).lineLimit(3).textSelection(.enabled).help(error)
                Spacer()
                Button("Dismiss") { model.error = nil; library.error = nil; recorder.error = nil }
            }.font(.caption).foregroundStyle(.orange)
        }
    }
    var noteSheet: some View {
        VStack(alignment: .leading, spacing: 18) { Text("Add to Project Knowledge").font(.title2.bold()).foregroundStyle(Color.jrHeading); TextField("Note Title", text: $noteTitle).textFieldStyle(.roundedBorder); TextEditor(text: $noteText).font(.body).border(Color.gray.opacity(0.2)); Text("Codex will organize this note in a new project chat, then remove the temporary text.").font(.caption).foregroundStyle(.secondary); HStack { Button("Cancel") { showNote = false }; Spacer(); Button("Organize Note") { do { _ = try library.addText(title: noteTitle, text: noteText); showNote = false; noteTitle = ""; noteText = "" } catch { model.error = error.localizedDescription } }.buttonStyle(JRPrimaryButtonStyle()).disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }.padding(28).frame(width: 650, height: 480)
    }
    func chooseFiles() { guard let p = library.project else { return }; let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.prompt = "Import"; if panel.runModal() == .OK { model.importFiles(panel.urls, project: p) } }

    private func saveHandoff(for project: MemoryProject) {
        let name = project.name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines)).joined(separator: " ")
        guard let url = ProjectExportPanel.destination(name: "\(String(name.prefix(100))) Handoff.md", title: "Save project handoff",
                                                       message: "Includes saved project notes and their available source evidence.") else { return }
        exportingHandoff = true
        Task {
            defer { exportingHandoff = false }
            do {
                let handoff = try library.handoff(for: project)
                try ProjectExportPanel.checkDestination(url, knowledgeFolder: handoff.folder)
                try await Task.detached(priority: .userInitiated) { try Disk.write(handoff.markdown(), url) }.value
            } catch { model.error = error.localizedDescription }
        }
    }
}

private struct WorkspacePagination: View {
    let page: WorkspacePage
    let name: String
    let navigate: (Int) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button { navigate(page.index - 1) } label: {
                Label("Previous Page", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .disabled(page.index == 0)
            .help("Previous Page")
            Spacer(minLength: 0)
            Text("Page \(page.index + 1) of \(page.count)").monospacedDigit()
                .accessibilityLabel("\(name), Page \(page.index + 1) of \(page.count)")
            Spacer(minLength: 0)
            Button { navigate(page.index + 1) } label: {
                Label("Next Page", systemImage: "chevron.right").labelStyle(.iconOnly)
            }
            .disabled(page.index + 1 == page.count)
            .help("Next Page")
        }.font(.caption)
    }
}

struct KnowledgePreview: View {
    let note: NoteReadingContent
    let date: Date
    let baseURL: URL
    let projectSources: [KnowledgeJob]
    @State private var view = "TL;DR"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(note.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Color.jrHeading)
                .lineLimit(2).help(note.title)
            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            Picker("Note View", selection: $view) {
                Text("TL;DR").tag("TL;DR")
                Text("Details").tag("Details")
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if view == "TL;DR" {
                        section("Key Points", markdown: note.keyPoints, empty: "No key points were saved.")
                        section("Project Context", markdown: note.projectContext,
                                empty: "No project interpretation was saved for this note.")
                        let links = projectSources.compactMap { source in
                            note.projectContext.range(of: source.reference, options: .caseInsensitive)
                                .map { _ in "[\(source.reference)](../\(source.id)/notes.md)" }
                        }
                        if !links.isEmpty {
                            Divider()
                            ReferencesFooter(links: links.joined(separator: " · "), baseURL: baseURL)
                        }
                    } else {
                        section("Source Summary", markdown: note.sourceSummary, empty: "No source summary was saved.")
                        section("Company Context", markdown: note.companyContext, empty: "No company search was recorded.")
                        if !note.references.isEmpty {
                            Divider()
                            ReferencesFooter(links: note.references.components(separatedBy: "\n").joined(separator: " · "),
                                             baseURL: baseURL)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(view).frame(maxHeight: .infinity).layoutPriority(1)
        }
    }

    private func section(_ title: String, markdown: String, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(Color.jrHeading).accessibilityAddTraits(.isHeader)
            if markdown.isEmpty {
                Text(empty).font(.callout).foregroundStyle(.secondary)
            } else {
                MarkdownNotes(text: markdown, scrollable: false, baseURL: baseURL, readingLayout: true, formattedBlocks: true)
            }
        }
    }
}

private struct ReferencesFooter: View {
    let links: String
    let baseURL: URL

    var body: some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let text = (try? AttributedString(markdown: links, options: options, baseURL: baseURL))
            ?? AttributedString(links)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("References").fontWeight(.semibold).foregroundStyle(.secondary)
            Text(text).lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.font(.caption)
    }
}

struct NoteCompanyContext: View {
    let originalPath: String?

    var body: some View {
        if let originalPath {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Label("Company Context", systemImage: "building.2").font(.caption.bold()).foregroundStyle(Color.jrBlue)
                Text("Original File · \(originalPath)").textSelection(.enabled)
            }.font(.caption)
        }
    }
}

private struct ReportCopyButton: View {
    let title: String
    let text: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Label(title, systemImage: "doc.on.doc").labelStyle(.iconOnly)
        }
        .help(title)
    }
}

private struct StatusDisclosureStyle: DisclosureGroupStyle {
    let copyText: String?

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    HStack(spacing: 12) {
                        configuration.label.font(.headline).foregroundStyle(Color.jrHeading)
                        Spacer()
                        Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(Color.jrBlue)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")

                if let copyText, !copyText.isEmpty {
                    ReportCopyButton(title: "Copy Project Documentation", text: copyText)
                }
            }
            .padding(.horizontal, 22)
            .background(Color.jrBlue.opacity(0.08))
            if configuration.isExpanded {
                Divider()
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(22)
            }
        }
        .statusCard()
    }
}

private extension View {
    func statusCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return background(Color.jrSurface, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.jrBlue.opacity(0.18)).allowsHitTesting(false) }
    }
}

struct MarkdownNotes: View {
    let text: String
    var scrollable = true
    var baseURL: URL? = nil
    var readingLayout = false
    var formattedBlocks = false

    private enum Block {
        case line(String)
        case code(String)
        case table([[String]])
    }

    var body: some View {
        if scrollable {
            ScrollView { content }.frame(minHeight: 200, maxHeight: 430)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: readingLayout ? 10 : 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { offset, block in
                switch block {
                case .line(let line):
                    textLine(line, offset: offset)
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(code).font(.system(.callout, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(10).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 6))
                case .table(let rows):
                    ScrollView(.horizontal) {
                        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 7) {
                            ForEach(rows.indices, id: \.self) { row in
                                GridRow {
                                    ForEach(rows[row].indices, id: \.self) { column in
                                        paragraph(rows[row][column]).fontWeight(row == 0 ? .semibold : .regular)
                                            .frame(idealWidth: 145, maxWidth: 225, alignment: .leading)
                                    }
                                }
                                if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                            }
                        }.padding(8)
                    }
                }
            }
        }
        .frame(maxWidth: readingLayout ? 820 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private var blocks: [Block] {
        let lines = text.components(separatedBy: "\n")
        guard formattedBlocks else { return lines.filter { !readingLayout || !$0.isEmpty }.map(Block.line) }

        func cells(_ line: String) -> [String] {
            let row = line.trimmingCharacters(in: .whitespaces)
            guard row.hasPrefix("|"), row.hasSuffix("|") else { return [] }
            let marker = "\u{001F}"
            return row.dropFirst().dropLast().replacingOccurrences(of: "\\|", with: marker)
                .components(separatedBy: "|").map {
                    $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: marker, with: "|")
                }
        }
        var result: [Block] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, marker == "`" || marker == "~",
               trimmed.prefix(while: { $0 == marker }).count >= 3 {
                let length = trimmed.prefix(while: { $0 == marker }).count
                var code: [String] = []
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    if next.count >= length, next.allSatisfy({ $0 == marker }) { index += 1; break }
                    code.append(lines[index])
                    index += 1
                }
                result.append(.code(code.joined(separator: "\n")))
            } else if !trimmed.isEmpty {
                let header = cells(line)
                let separator = index < lines.count ? cells(lines[index]) : []
                if !header.isEmpty, header.count == separator.count,
                   separator.allSatisfy({ $0.contains("-") && $0.allSatisfy { $0 == "-" || $0 == ":" } }) {
                    var rows = [header]
                    index += 1
                    while index < lines.count {
                        let row = cells(lines[index])
                        guard row.count == header.count else { break }
                        rows.append(row)
                        index += 1
                    }
                    result.append(.table(rows))
                } else { result.append(.line(line)) }
            }
        }
        return result
    }

    @ViewBuilder private func textLine(_ line: String, offset: Int) -> some View {
        if line.hasPrefix("# ") {
            Text(String(line.dropFirst(2))).font(.title3.bold()).foregroundStyle(Color.jrHeading)
        } else if line.hasPrefix("## ") {
            if readingLayout && offset > 0 { Divider().padding(.top, 6) }
            Text(String(line.dropFirst(3))).font(.headline).foregroundStyle(Color.jrHeading)
                .padding(.top, readingLayout ? (offset == 0 ? 0 : 4) : 8)
                .accessibilityAddTraits(.isHeader)
        } else if readingLayout && line.hasPrefix("### ") {
            Text(String(line.dropFirst(4))).font(.subheadline.bold()).foregroundStyle(Color.jrHeading)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        } else if line.hasPrefix("| ") {
            Text(line).font(.system(.caption, design: .monospaced))
        } else if readingLayout && line.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text("•").foregroundStyle(Color.jrBlue).accessibilityHidden(true)
                paragraph(String(line.dropFirst(2)))
            }
        } else if scrollable || !line.isEmpty {
            paragraph(line)
        }
    }

    private func paragraph(_ line: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: readingLayout || baseURL != nil ? .inlineOnlyPreservingWhitespace : .full
        )
        return Text((try? AttributedString(markdown: line, options: options, baseURL: baseURL)) ?? AttributedString(line))
            .font(readingLayout ? .body : .callout)
            .lineSpacing(readingLayout ? 4 : 0)
            .fixedSize(horizontal: false, vertical: readingLayout)
    }
}

@MainActor enum WindowSnapshot {
    static func scheduleIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--snapshot"), args.indices.contains(index + 1) else { return }
        let path = args[index + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let title = args.contains("--capture-preview") ? "YasinJr capture controls" : "YasinJr"
            guard let window = NSApp.windows.first(where: { $0.title == title }), let view = (args.contains("--settings") || args.contains("--project-settings") ? window.attachedSheet?.contentView : window.contentView),
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { if args.contains("--preview") { exit(0) } else { NSApp.terminate(nil) }; return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
            if args.contains("--preview") { exit(0) } else { NSApp.terminate(nil) }
        }
    }
}

struct JRPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(enabled ? Color.jrActionBlue.opacity(configuration.isPressed ? 0.75 : 1) : Color.gray.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct CapturePermissionButton: View {
    var body: some View {
        Button("Open Screen & System Audio Settings…") {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            NSWorkspace.shared.open(CapturePermission.settingsURL)
        }.font(.caption)
        .help("Re-add the selected YasinJr.app if the existing enabled entry is stale")
    }
}

private struct PendingSourcePreview: View {
    let job: KnowledgeJob
    let library: LibraryStore
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .task(id: job.state) {
            let preview = await Task.detached(priority: .utility) {
                let source = library.read(job)
                let end = source.index(source.startIndex, offsetBy: 24_000, limitedBy: source.endIndex) ?? source.endIndex
                if end == source.endIndex { return source }
                return String(source[..<end]) + "\n\nPreview truncated. Use Show Source in Finder to read the full file."
            }.value
            if !Task.isCancelled { text = preview }
        }
    }
}

struct SourceImagePreview: View {
    let url: URL
    @State private var image: CGImage?
    @State private var loaded = false

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .accessibilityLabel("Source image")
            } else if loaded { SourceQuickLook(url: url) }
            else { ProgressView().controlSize(.small) }
        }
        .task(id: url) {
            let thumbnail = await Task.detached(priority: .utility) { Extraction.previewImage(url) }.value
            guard !Task.isCancelled else { return }
            image = thumbnail
            loaded = true
        }
    }
}

struct SourceQuickLook: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.shouldCloseWithWindow = false
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) != (url as NSURL) { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

struct ProjectActionsMenu: View {
    @ObservedObject var model: AppModel
    let project: MemoryProject
    var body: some View {
        Menu {
            Button(project.archived ? "Resume Project" : "Archive Project") { Task { await model.setArchived(project, archived: !project.archived) } }
                .disabled(model.projectActionBlocker(project) != nil)
            if let reason = model.projectActionBlocker(project) { Text(reason).font(.caption) }
            Divider()
            Button("Remove Project…", role: .destructive) { model.projectToDelete = project }
        } label: { Image(systemName: "ellipsis").foregroundStyle(.white).frame(width: 18, height: 24) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.white).fixedSize()
        .help("Archive or remove project")
        .disabled(model.managingProjects)
    }
}
