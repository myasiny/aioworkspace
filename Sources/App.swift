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
                        Button("Setup details") { model.showSetup = true }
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
            CommandGroup(replacing: .newItem) { Button("New Codex project…") { model.splitSource = nil; model.showNewProject = true }.keyboardShortcut("n") }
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
                    else if let library = model.library { await recorder.start(library: library, localeID: model.settings.localeID, callAudio: model.settings.includeCallAudio, title: "") }
                }
            } label: { Label(recorder.state == .recording ? "Stop & prepare notes" : "Start transcription", systemImage: recorder.state == .recording ? "stop.fill" : "mic.fill").frame(maxWidth: .infinity) }
            .buttonStyle(JRPrimaryButtonStyle()).tint(.jrBlue).controlSize(.large)
            .disabled(model.managingProjects || model.library?.project == nil || model.library?.project?.archived == true || recorder.state == .preparing || recorder.state == .stopping)
            Text("Your mic starts off. Speech stays local; notes use Codex.").font(.caption2).foregroundStyle(.secondary)
            if recorder.state == .recording {
                Button { Task { await recorder.toggleMicrophone() } } label: { Label(recorder.micEnabled ? "Mute my microphone" : "Include my voice (mic is off)", systemImage: recorder.micEnabled ? "mic.fill" : "mic.slash.fill") }.disabled(recorder.micChanging)
                Button("Show capture controls") { model.showCaptureControls() }
            }
            if let error = recorder.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(5) }
            if recorder.needsCapturePermission { CapturePermissionButton() }
            if !model.setupIssues.isEmpty {
                Button { model.showSetup = true; showWindow() } label: {
                    Label("Setup needs attention", systemImage: "exclamationmark.circle")
                }
            }
            Divider()
            Button { model.splitSource = nil; model.showNewProject = true; showWindow() } label: { Label("New Codex project…", systemImage: "folder.badge.plus") }.disabled(recorder.active)
            Button { showWindow() } label: { Label("Open workspace", systemImage: "rectangle.split.2x1") }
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
        Picker("Codex project", selection: Binding(get: { activeSelection }, set: { library.select($0); model.saveSelection() })) {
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
    @State private var showUsage = false
    @State private var showCopyright = false
    @State private var showNote = false
    @State private var noteTitle = ""
    @State private var noteText = ""
    @State private var callTitle = ""
    @State private var showCaptureOptions = false
    @State private var revealRequest = 0
    @State private var reportRevealRequest = 0
    @State private var sourceNotesExpanded = false
    @State private var settingsRepositoryID: String?
    var selection: KnowledgeJob? { library.jobs.first { $0.id == selectedJob } }
    func matchingJobs() -> [KnowledgeJob] {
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
                sourceNotesExpanded = args.contains("--current-expanded-preview")
                if args.contains("--usage-preview") { showUsage = true }
            }
            if ProcessInfo.processInfo.arguments.contains("--settings") || ProcessInfo.processInfo.arguments.contains("--project-settings") { model.showSettings = true }
            WindowSnapshot.scheduleIfRequested()
        }
        .onChange(of: library.selectedID) { _, _ in
            search = ""
            if selection == nil { selectedJob = library.jobs.first?.id }
            showCaptureOptions = false
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let project = library.project, !project.archived else { return false }
            guard !model.importing, !model.managingProjects else { return false }
            model.importFiles(urls, project: project); return true
        }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) { Image(systemName: "bolt.fill").foregroundStyle(Color.jrSky).font(.title); Text("YasinJr").font(.system(size: 23, weight: .bold)) }.padding(.top, 18)
            HStack(spacing: 8) {
                Text("All-in-one workspace")
                    .font(.system(size: 9, weight: .semibold)).tracking(1.8)
                Button { showCopyright = true } label: {
                    Label("Copyright", systemImage: "c.circle").labelStyle(.iconOnly)
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("Copyright")
                .popover(isPresented: $showCopyright) {
                    Text("© 2026 YasinJr")
                        .font(.callout).foregroundStyle(.primary).textSelection(.enabled).padding(16)
                }
            }.foregroundStyle(.white.opacity(0.68))
            HStack(spacing: 8) {
                Text("Codex projects").font(.subheadline.bold())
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
                    .accessibilityLabel("Refresh projects")
                    .help("Refresh projects")
                Button {
                    showArchived.toggle()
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
                    .accessibilityLabel(showArchived ? "Hide archived projects" : "Show archived projects")
                    .help(showArchived ? "Hide archived projects" : "Show archived projects")
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(library.projectsByRecency.filter { showArchived || !$0.archived }) { p in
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

            VStack(alignment: .leading, spacing: 8) {
                SidebarWork(activity: library.activity, note: model.processing,
                            recording: recorder.active, disabled: recorder.active || model.managingProjects,
                            openNote: revealProcessingNote, openActivity: { entry in
                    if let error = openNotification(entry) { model.error = error }
                }, queueHelp: model.processingQueueHelp)
                VStack(alignment: .leading, spacing: 14) {
                    Button { model.splitSource = nil; model.showNewProject = true } label: { Label("New project", systemImage: "plus") }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).disabled(recorder.active || model.managingProjects)
                    Divider().overlay(.white.opacity(0.15))
                    Button { model.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }.buttonStyle(.plain)
                }
            }
        }.padding(20).foregroundStyle(.white).background(Color.jrSidebar)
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
        revealRequest += 1
    }

    private func selectForNotification(_ project: MemoryProject) {
        if project.archived { showArchived = true }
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
        let key = action.noteID.map { "note:" + $0 } ?? "report:\(action.project.id)"
        return openNotification(ActivityEntry(key: key, projectID: action.project.id, projectName: action.project.name,
                                              state: .completed, title: action.text, date: Date()))
    }

    var topbar: some View {
        HStack {
            HStack(spacing: 10) {
                Button { if let p = library.project { model.openProject(p) } } label: { Label("Open in Codex", systemImage: "arrow.up.right") }
                    .buttonStyle(.plain).font(.caption)
                Circle().fill(model.error == nil ? Color.green : Color.orange).frame(width: 4, height: 4).accessibilityHidden(true)
                Text(model.lastFileSync == nil ? model.status : "Project files sync with Codex")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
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
                Label(colorScheme == .dark ? "Switch to Light theme" : "Switch to Dark theme",
                      systemImage: colorScheme == .dark ? "sun.max" : "moon")
                    .labelStyle(.iconOnly)
            }.help(colorScheme == .dark ? "Switch to Light theme" : "Switch to Dark theme")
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
                Button("Capture controls") { model.showCaptureControls() }.font(.caption)
                    .disabled(recorder.state != .recording)
            }
            if recorder.needsCapturePermission { CapturePermissionButton() }
            Button { model.startChat(in: project) } label: { Label("Start Chat", systemImage: "bubble.left.and.text.bubble.right") }
                .buttonStyle(JRPrimaryButtonStyle())
                .disabled(model.managingProjects || CodexDesktopLink.newChat(in: project) == nil)
                .help(project.host.isLocal ? "Open a new chat in this project" : "Start remote project chats in Codex")
            Button {
                Task {
                    if recorder.state == .recording { await recorder.stop() }
                    else { await recorder.start(library: library, localeID: model.settings.localeID, callAudio: model.settings.includeCallAudio, title: callTitle) }
                }
            } label: {
                Label(recorder.state == .recording ? "Stop & prepare notes" : "Start transcription",
                      systemImage: recorder.state == .recording ? "stop.fill" : "mic.fill")
            }.buttonStyle(JRPrimaryButtonStyle())
                .disabled(model.managingProjects || recorder.state == .preparing || recorder.state == .stopping || project.archived)
            Button { showCaptureOptions = true } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Capture options")
                .help("Capture options")
                .popover(isPresented: $showCaptureOptions) { captureOptions }
        }
    }

    private var captureOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capture options").font(.headline)
            if recorder.active {
                Text(recorder.message).font(.caption)
                if recorder.state == .recording {
                    Button(recorder.micEnabled ? "Mute my mic" : "Include my voice") {
                        Task { await recorder.toggleMicrophone() }
                    }.disabled(recorder.micChanging)
                }
            } else {
                TextField("Conversation title (optional)", text: $callTitle)
                    .textFieldStyle(.roundedBorder)
                Label(model.settings.localeID, systemImage: "globe").font(.caption)
                Text(model.settings.includeCallAudio ? "Mac audio is included. Your mic starts off." : "Your mic starts off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width: 300)
    }
    var workspaceTools: some View {
        HStack {
            Picker("View", selection: $tab) { Text(library.pendingCount > 0 ? "Notes · \(library.pendingCount) pending" : "Notes").tag("Notes"); Text("Current status").tag("Current") }.pickerStyle(.segmented).labelsHidden().frame(width: 290)
            Spacer()
            Button { showNote = true } label: { Label("Add note", systemImage: "square.and.pencil") }.disabled(library.project?.archived == true)
            Button { chooseFiles() } label: { Label(model.importing ? "Importing…" : "Import files or folders", systemImage: "tray.and.arrow.down") }
                .disabled(library.project?.archived == true || model.importing || model.managingProjects)
        }.controlSize(.regular)
    }
    var inboxPanel: some View {
        let jobs = matchingJobs()
        let ids = jobs.map(\.id)
        return HSplitView {
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Search project knowledge", text: $search).textFieldStyle(.roundedBorder)
                        Button {
                            if let selectedJob { proxy.scrollTo(selectedJob, anchor: .center) }
                        } label: { Image(systemName: "scope") }
                            .disabled(selectedJob == nil)
                            .accessibilityLabel("Show selected note")
                            .help("Show selected note")
                        Button {
                            Task { await model.syncChats(force: true) }
                        } label: {
                            Group {
                                if model.syncingChats { ProgressView().controlSize(.mini) }
                                else { Image(systemName: "arrow.clockwise") }
                            }.frame(width: 16, height: 16)
                        }
                        .disabled(model.syncingChats || model.managingProjects || library.project?.archived == true)
                        .accessibilityLabel(model.syncingChats ? "Syncing Codex chats" : "Refresh Codex chats")
                        .help("Check Codex chats now. Active chats wait for a quiet window.")
                    }.padding(.horizontal, 12).padding(.top, 12)
                    Text(jobs.count == 1 && library.jobs.count == 1 ? "1 note" : jobs.count == library.jobs.count ? "\(jobs.count) notes" : "\(jobs.count) of \(library.jobs.count) notes")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                    if jobs.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: library.jobs.isEmpty ? "tray" : "magnifyingglass").font(.title2)
                            Text(library.jobs.isEmpty ? "No notes yet" : "No matching notes").font(.callout)
                            if !search.isEmpty { Button("Clear search") { search = "" }.font(.caption) }
                        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(selection: $selectedJob) {
                            ForEach(jobs) { job in
                                noteRow(job).tag(job.id).id(job.id)
                            }
                        }.listStyle(.inset).scrollContentBackground(.hidden)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .onChange(of: ids, initial: true) { _, ids in
                    if selectedJob.map(ids.contains) != true { selectedJob = ids.first }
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
                    ContentUnavailableView("Select a note", systemImage: "doc.text.magnifyingglass")
                }
            }.padding(18).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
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
            }
            if let summary = job.briefSummary { Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            Text(job.reference).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
            HStack {
                Text(job.created.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text(job.state == .attached ? "Attachment" : job.state.rawValue.capitalized)
            }.font(.system(size: 9)).foregroundStyle(.secondary)
        }.padding(.vertical, 5)
            .listRowBackground(job.id == selectedJob ? Color.jrBlue.opacity(0.1) : Color.clear)
            .contextMenu {
                Button("Delete Note…", role: .destructive) { noteToDelete = job }
                    .disabled(!model.canDeleteNote(job))
            }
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
                Link("Source chat", destination: url).font(.caption)
            }
            if job.threadID != nil {
                Button("Open chat") { model.openChat(job) }.font(.caption).disabled(job.state == .processing)
            }
            Button { noteToDelete = job } label: {
                Label("Delete Note", systemImage: "trash").labelStyle(.iconOnly)
            }
            .help("Delete Note…")
            .disabled(!model.canDeleteNote(job))
        }
        if job.state == .complete, let result = try? Disk.load(StructuredKnowledge.self, library.historyURL(job).appendingPathComponent("knowledge.json")) {
            if job.notesEdited == true {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Updated in Codex or your editor", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(Color.jrBlue)
                    sourceTextPreview(job.includingOriginalFile(in: library.read(job)), markdown: true)
                }
            } else { KnowledgePreview(document: result, date: job.created, originalPath: job.originalPath) }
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
                sourceTextPreview(library.read(job))
            }
            if let path = job.originalPath { NoteCompanyContext(originalPath: path) }
        }
        if let error = job.error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
        HStack {
            if job.state == .failed || job.state == .pending { Button(job.state == .pending ? "Create AI notes" : "Retry") { model.retry(job) }.disabled(model.processingTitle != nil) }
            if job.state == .complete, job.extractionComplete, job.cleanupPending || job.error != nil, FileManager.default.fileExists(atPath: library.stageURL(job).path) { Button("Retry cleanup") { do { var copy = job; copy.cleanupPending = true; try library.update(copy); model.runQueue() } catch { model.error = error.localizedDescription } } }
            if job.state == .complete, !job.extractionComplete { Button("Reviewed — remove originals") { do { try library.confirmReviewed(job) } catch { model.error = error.localizedDescription } } }
            Spacer()
            if job.state == .attached && job.cleanupPending {
                Button("Retry cleanup") { model.retryAttachmentCleanup(job) }
            }
            if job.state == .complete, job.notesEdited == true {
                Button("Show note in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([library.historyURL(job).appendingPathComponent("notes.md")])
                }
            } else if hasSource {
                Button("Show source in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source]) }
            }
        }.font(.caption)
    }

    private func sourceTextPreview(_ text: String, markdown: Bool = false) -> some View {
        let excerpt = SourceTextExcerpt(text)
        return VStack(alignment: .leading, spacing: 8) {
            if excerpt.isTruncated {
                Text("Showing the beginning. Find the full text in Finder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                if markdown {
                    MarkdownNotes(text: excerpt.text, scrollable: false)
                } else {
                    Text(excerpt.text).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxHeight: .infinity).layoutPriority(1)
    }

    @ViewBuilder var currentPanel: some View {
        if let project = library.project {
            let saved = library.savedProjectStatus(for: project)
            VStack(alignment: .leading, spacing: 14) {
                projectStatusCard(project, saved: saved)
                DisclosureGroup {
                    if let handoff = saved?.handoffMarkdown {
                        reportMarkdown(handoff, project: project)
                    } else {
                        Text("Available after the next report update.").foregroundStyle(.secondary)
                    }
                } label: {
                    Label("Detailed project handoff", systemImage: "list.bullet.rectangle")
                }
                DisclosureGroup(isExpanded: $sourceNotesExpanded) {
                    MarkdownNotes(text: library.briefing(project), scrollable: false, readingLayout: true)
                } label: {
                    Label("Recent source notes", systemImage: "doc.on.doc")
                }
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(model.chatSyncStatus).font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button(model.syncingChats ? "Checking…" : "Sync chats now") {
                                Task { await model.syncChats(force: true) }
                            }.fixedSize().disabled(model.syncingChats || model.managingProjects)
                        }
                        Divider()
                        let text = library.chatReport(project).replacingOccurrences(of: "## Codex chat activity\n\n", with: "")
                        MarkdownNotes(text: text, scrollable: false, readingLayout: true)
                    }
                } label: {
                    Label("Codex chat activity", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .disclosureGroupStyle(StatusDisclosureStyle())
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
                    Label("Project briefing", systemImage: "text.bubble")
                        .font(.title3.bold()).foregroundStyle(Color.jrHeading)
                        .accessibilityAddTraits(.isHeader)
                    if let saved {
                        Text("\(saved.sourceCount) sources · \(saved.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                if busy { ProgressView().controlSize(.small) }
                Button(busy ? "Updating report…" : queued ? "Report queued" : saved == nil ? "Generate report" : "Refresh report") {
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
                        Label("Quick summary", systemImage: "bolt.fill")
                            .font(.headline).foregroundStyle(Color.jrHeading)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let summary {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(summary.clipboardText, forType: .string)
                            } label: {
                                Label("Copy Quick summary", systemImage: "doc.on.doc")
                                    .labelStyle(.iconOnly)
                            }
                            .help("Copy Quick summary")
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
                    Text("Project status report")
                        .font(.headline).foregroundStyle(Color.jrHeading)
                        .accessibilityAddTraits(.isHeader)
                    reportMarkdown(saved.markdown, project: project)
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

    private func quickSummaryReferences(_ references: [String], project: MemoryProject) -> some View {
        let folder = library.folder(project)
        let links = references.joined(separator: " · ")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let text = (try? AttributedString(markdown: links, options: options,
                                          baseURL: folder.appendingPathComponent("current", isDirectory: true)))
            ?? AttributedString(links)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("References").fontWeight(.semibold).foregroundStyle(.secondary)
            Text(text).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, reportSourceOpening(for: folder))
        }
        .font(.caption)
    }

    private func reportMarkdown(_ text: String, project: MemoryProject) -> some View {
        let folder = library.folder(project)
        let body = text.split(separator: "\n", omittingEmptySubsequences: false).drop(while: { $0.hasPrefix("# ") || $0.isEmpty })
            .joined(separator: "\n")
        return MarkdownNotes(text: body, scrollable: false, baseURL: folder.appendingPathComponent("current", isDirectory: true),
                             readingLayout: true)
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
        VStack(alignment: .leading, spacing: 18) { Image(systemName: "bolt.fill").font(.system(size: 40)).foregroundStyle(Color.jrBlue); Text("Your projects. Connected.").font(.title.bold()).foregroundStyle(Color.jrHeading); Text("Connect to Codex to see your projects, or create a new project to begin collecting knowledge.").foregroundStyle(.secondary); Button("Create a Codex project") { model.splitSource = nil; model.showNewProject = true }.buttonStyle(JRPrimaryButtonStyle()); Button("Connection settings") { model.showSettings = true } }.frame(maxWidth: .infinity, minHeight: 300, alignment: .leading).padding(30).background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 14))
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
        VStack(alignment: .leading, spacing: 18) { Text("Add to project knowledge").font(.title2.bold()).foregroundStyle(Color.jrHeading); TextField("Note title", text: $noteTitle).textFieldStyle(.roundedBorder); TextEditor(text: $noteText).font(.body).border(Color.gray.opacity(0.2)); Text("Codex will organize this note in a new project chat, then remove the temporary text.").font(.caption).foregroundStyle(.secondary); HStack { Button("Cancel") { showNote = false }; Spacer(); Button("Organize note") { do { _ = try library.addText(title: noteTitle, text: noteText); showNote = false; noteTitle = ""; noteText = "" } catch { model.error = error.localizedDescription } }.buttonStyle(JRPrimaryButtonStyle()).disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }.padding(28).frame(width: 650, height: 480)
    }
    func chooseFiles() { guard let p = library.project else { return }; let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = true; panel.prompt = "Import"; if panel.runModal() == .OK { model.importFiles(panel.urls, project: p) } }
}

private struct SidebarWork: View {
    @ObservedObject var activity: ActivityStore
    let note: AppModel.ProcessingActivity?
    let recording: Bool
    let disabled: Bool
    let openNote: (KnowledgeJob) -> Void
    let openActivity: (ActivityEntry) -> Void
    let queueHelp: () -> String
    @State private var help = ""

    var body: some View {
        if let note {
            card(note.job.state == .complete ? "Finishing note" : "Organizing",
                 detail: note.job.title, since: note.started) { openNote(note.job) }
        } else if let entry = activity.live.first(where: { $0.state == .processing }) {
            switch entry.destination {
            case .report:
                card("Updating report", detail: entry.projectName, since: entry.date) { openActivity(entry) }
            case .repository:
                let name = entry.title.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
                card("Checking repository", detail: name.isEmpty ? entry.projectName : name, since: entry.date) { openActivity(entry) }
            case .note, nil:
                card(recording ? "Recording" : "Organizing", detail: entry.title, since: entry.date) { openActivity(entry) }
            }
        }
    }

    private func card(_ title: String, detail: String, since: Date, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text(title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(since, style: .timer).monospacedDigit().lineLimit(1)
                }.font(.caption.weight(.semibold))
                Text(detail).font(.caption).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 46)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityHint("Opens the current activity")
        .help(help)
        .onHover { if $0 { help = queueHelp() } }
    }
}

struct KnowledgePreview: View {
    let document: StructuredKnowledge
    let date: Date
    let originalPath: String?
    @State private var view = "TL;DR"
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(document.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Color.jrHeading)
                .lineLimit(2).help(document.title)
            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            Picker("Notes view", selection: $view) { Text("TL;DR").tag("TL;DR"); Text("Next steps").tag("Next steps"); Text("Details").tag("Details") }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if view == "TL;DR" {
                        let points = document.tldr?.isEmpty == false ? document.tldr! : Array(document.highlights.prefix(3))
                        if points.isEmpty { Text(document.summary).font(.callout).textSelection(.enabled) }
                        else { bullets(Array(points.prefix(3))) }
                        if let first = document.suggestions?.first { VStack(alignment: .leading, spacing: 8) { Label("Suggested next step", systemImage: "arrow.right.circle").font(.caption.bold()).foregroundStyle(Color.jrBlue); Text(first).font(.callout).textSelection(.enabled) }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 10)) }
                    } else if view == "Next steps" {
                        if let suggestions = document.suggestions, !suggestions.isEmpty { section("Suggestions", values: Array(suggestions.prefix(3))) }
                        if document.actions.isEmpty { Text("No action items were agreed in this source.").font(.caption).foregroundStyle(.secondary) }
                        else {
                            Text("Agreed actions").font(.headline).foregroundStyle(Color.jrHeading)
                            ForEach(Array(document.actions.enumerated()), id: \.offset) { _, action in
                                VStack(alignment: .leading, spacing: 6) { Text(action.task).font(.callout.weight(.medium)); Text("\(action.owner) · \(action.due)").font(.caption).foregroundStyle(.secondary); Text(action.evidence).font(.caption2).foregroundStyle(.secondary) }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        section("Open questions", values: document.openQuestions)
                    } else {
                        Text(document.summary).font(.callout).textSelection(.enabled)
                        section("Decisions", values: document.decisions.map { "\($0.text) — \($0.evidence)" })
                        if !document.attendees.isEmpty {
                            Text("Attendees").font(.headline).foregroundStyle(Color.jrHeading)
                            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                                GridRow { Text("NAME"); Text("ROLE") }.font(.caption2.bold()).foregroundStyle(.secondary)
                                ForEach(Array(document.attendees.enumerated()), id: \.offset) { _, a in GridRow { Text(a.name); Text(a.role) }.font(.caption) }
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 8))
                        }
                        ForEach(Array(document.topics.enumerated()), id: \.offset) { _, topic in VStack(alignment: .leading, spacing: 8) { Text(topic.heading).font(.headline).foregroundStyle(Color.jrHeading); Text(topic.body).font(.caption).textSelection(.enabled); Text(topic.evidence).font(.caption2).foregroundStyle(.secondary) } }
                        section("Caveats", values: document.warnings)
                    }
                    NoteCompanyContext(originalPath: originalPath, status: document.companyStatus,
                                       sources: document.companySources ?? [])
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(view).frame(maxHeight: .infinity).layoutPriority(1)
        }
    }
    func bullets(_ values: [String], small: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) { ForEach(Array(values.enumerated()), id: \.offset) { _, value in HStack(alignment: .top, spacing: 9) { Text("•").foregroundStyle(Color.jrBlue); Text(value).textSelection(.enabled) }.font(small ? .caption : .callout) } }
    }
    @ViewBuilder func section(_ title: String, values: [String]) -> some View { if !values.isEmpty { VStack(alignment: .leading, spacing: 10) { Text(title).font(.headline).foregroundStyle(Color.jrHeading); bullets(values, small: true) } } }
}
struct NoteCompanyContext: View {
    let originalPath: String?
    var status: String? = nil
    var sources: [String] = []

    var body: some View {
        let items = (originalPath.map { ["Original file · \($0)"] } ?? []) + sources
        if status?.isEmpty == false || !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Label("Company context", systemImage: "building.2").font(.caption.bold()).foregroundStyle(Color.jrBlue)
                if let status, !status.isEmpty { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 9) {
                        Text("•").foregroundStyle(Color.jrBlue)
                        Text(item).textSelection(.enabled)
                    }
                }
            }.font(.caption)
        }
    }
}

private struct StatusDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
                .padding(.horizontal, 22)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.jrBlue.opacity(0.08))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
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

    var body: some View {
        if scrollable {
            ScrollView { content }.frame(minHeight: 200, maxHeight: 430)
        } else {
            content
        }
    }

    private var content: some View {
        let lines = text.components(separatedBy: "\n")
        let visible = readingLayout ? lines.filter { !$0.isEmpty } : lines
        return VStack(alignment: .leading, spacing: readingLayout ? 10 : 8) {
            ForEach(Array(visible.enumerated()), id: \.offset) { offset, line in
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
        }
        .frame(maxWidth: readingLayout ? 820 : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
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
        Button("Open screen & system audio settings…") {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            NSWorkspace.shared.open(CapturePermission.settingsURL)
        }.font(.caption)
        .help("Re-add the selected YasinJr.app if the existing enabled entry is stale")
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
            Button(project.archived ? "Resume project" : "Archive project") { Task { await model.setArchived(project, archived: !project.archived) } }
                .disabled(model.projectActionBlocker(project) != nil)
            if let reason = model.projectActionBlocker(project) { Text(reason).font(.caption) }
            Divider()
            Button("Remove project…", role: .destructive) { model.projectToDelete = project }
        } label: { Image(systemName: "ellipsis").foregroundStyle(.white).frame(width: 18, height: 24) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.white).fixedSize()
        .help("Archive or remove project")
        .disabled(model.managingProjects)
    }
}
