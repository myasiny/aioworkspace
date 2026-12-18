import Foundation
import Combine
import AppKit
import AVFoundation
import CoreGraphics
import Speech

@MainActor final class AppModel: ObservableObject {
    @Published var library: LibraryStore?
    @Published var settings = AppSettings() {
        didSet { if oldValue.liveCallSuggestions && !settings.liveCallSuggestions { liveSuggestions.end() } }
    }
    @Published var status = "Connecting to Codex…"
    @Published var error: String?
    @Published var refreshing = false
    struct ProcessingActivity: Identifiable {
        let job: KnowledgeJob
        let started: Date
        var id: String { job.id }
    }
    @Published private(set) var processing: [ProcessingActivity] = []
    var processingTitle: String? {
        if processing.count > 1 { return "\(processing.count) notes" }
        return processing.first?.job.title
    }
    @Published var syncing = false
    @Published var importing = false
    @Published private(set) var syncingChats = false
    @Published var chatSyncStatus = "Codex chats have not been checked yet"
    private var lastChatSync: Date?
    private let chatSyncTiming = ChatSyncTiming()
    @Published var showSettings = false
    @Published var showSetup = false
    @Published private(set) var setupIssues: [SetupIssue] = []
    @Published private(set) var checkingSetup = false
    @Published private var localCodexReady = false
    @Published var showNewProject = false
    @Published var splitSource: MemoryProject?
    @Published var projectToDelete: MemoryProject?
    @Published private(set) var managingProjects = false
    @Published var account: CodexAccountState?
    @Published var companyConnections: [CompanyConnection] = []
    @Published var companyConnectionStatus = "Checking Codex connections…"
    @Published var checkingConnections = false
    @Published var modelCatalogs: [String: [AIModelInfo]] = [:]
    @Published var codexDefaults: [String: AIConfiguration] = [:]
    @Published var aiSettingsStatus = "Loading Codex model catalog…"
    @Published var accountUsage = AccountUsageSnapshot()
    @Published var checkingUsage = false
    @Published private(set) var reportingProjectID: String?
    @Published private(set) var requestedReports: [String: Bool] = [:]
    private var checkedReportProjects = Set<String>()
    private var attemptedReportRevisions: [String: String] = [:]
    private var manualNoteIDs = Set<String>()
    private var checkingAI = Set<String>()
    private var preparedLabels = Set<String>()
    private var lastUsageCheck: Date?
    @Published var lastFileSync: Date?
    @Published var locales: [String] = ["en-US"]
    let recorder = RecordingController()
    let liveSuggestions = LiveCallSuggestions()
    let dataRoot: URL
    private var clients: [String: CodexClient] = [:]
    private var queueTask: Task<Void, Never>?
    private var queueNeedsScan = false
    private var noteRetryAfter: [String: Date] = [:]
    private var unsavedNoteOutcomes: [String: KnowledgeJob] = [:]
    private let noteWorkerLimit = 2
    private var timer: Timer?
    private var fileTimer: Timer?
    private var checkingFiles = false
    private var appSettingsStamp: Date?
    private var repositories: RepositoryService?
    private var capturePanel: CapturePanelController?
    private let preview: Bool
    init() {
        let override = ProcessInfo.processInfo.arguments.firstIndex(of: "--data-root").flatMap { index in ProcessInfo.processInfo.arguments.indices.contains(index + 1) ? ProcessInfo.processInfo.arguments[index + 1] : nil }
        dataRoot = override.map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("YasinJr")
        preview = ProcessInfo.processInfo.arguments.contains("--preview")
        do {
            let url = dataRoot.appendingPathComponent("settings.json")
            if FileManager.default.fileExists(atPath: url.path) { settings = try Disk.load(AppSettings.self, url) }
            let store = try LibraryStore(appData: dataRoot); library = store; repositories = RepositoryService(library: store)
            store.onQueue = { [weak self] in self?.runQueue() }
        } catch { self.error = error.localizedDescription }
        capturePanel = CapturePanelController(recorder: recorder, suggestions: liveSuggestions)
        if preview { setupPreview(); return }
        Task {
            await checkSetup(prompt: true)
            locales = await SpeechTranscriber.supportedLocales.map(\.identifier).sorted()
            await refresh()
            await refreshConnections()
            await syncChats()
            await syncChatNames()
        }
        Task { await refreshAI(for: .local); await refreshUsage() }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.localCodexReady { await self.checkSetup() }
                await self.refresh(); await self.syncChats(); await self.syncAll()
            }
        }
        fileTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncVisibleFiles() }
        }
    }
    func checkSetup(prompt: Bool = false) async {
        guard !preview, !checkingSetup else { return }
        checkingSetup = true
        defer { checkingSetup = false }
        let speechAvailable = SpeechTranscriber.isAvailable
        let locale = if speechAvailable {
            await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: settings.localeID))
        } else { nil as Locale? }
        var issues = SetupChecks.local(storageReady: library != nil && FileManager.default.isWritableFile(atPath: dataRoot.path),
                                       screenAllowed: CGPreflightScreenCaptureAccess(),
                                       microphone: AVCaptureDevice.authorizationStatus(for: .audio),
                                       speechAvailable: speechAvailable, languageAvailable: locale != nil)
        let executableAvailable = (try? Commands.codexPath(override: settings.codexExecutable)) != nil
        // Read the account independently of optional company connectors.
        let localHost = settings.hosts.first(where: \.isLocal) ?? .local
        let currentAccount = executableAvailable ? (try? await client(localHost).accountState()) : nil
        account = currentAccount
        let codexIssue = SetupChecks.codex(executableAvailable: executableAvailable, account: currentAccount)
        if let codexIssue { issues.insert(codexIssue, at: 0) }
        let wasReady = localCodexReady
        if localCodexReady != (codexIssue == nil) { localCodexReady = codexIssue == nil }
        setupIssues = issues
        if prompt && !issues.isEmpty { showSetup = true }
        if localCodexReady {
            if !wasReady { lastChatSync = nil }
            runQueue()
        }
    }
    func syncVisibleFiles() async {
        guard !preview, !checkingFiles, !managingProjects, let library else { return }
        checkingFiles = true
        defer { checkingFiles = false }
        do {
            let file = dataRoot.appendingPathComponent("settings.json")
            let previousStamp = appSettingsStamp
            let changed = try await Task.detached(priority: .utility) { () -> (Date, AppSettings)? in
                guard let stamp = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      stamp != previousStamp else { return nil }
                return (stamp, try Disk.load(AppSettings.self, file))
            }.value
            if let (stamp, loaded) = changed, appSettingsStamp == previousStamp {
                settings = loaded; appSettingsStamp = stamp
                runQueue()
            }
            if let project = library.project, try await library.reloadInBackground(for: project), library.selectedID == project.id {
                lastFileSync = Date()
                if library.projectStatusNeedsUpdate(for: project, jobs: library.jobs, includeMissingSections: false) {
                    requestProjectStatus(project)
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    func saveSettings() {
        do { let file = dataRoot.appendingPathComponent("settings.json"); try Disk.save(settings, file); appSettingsStamp = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } catch { self.error = error.localizedDescription }
    }
    func client(_ host: CodexHost) -> CodexClient {
        if let client = clients[host.id] { return client }
        let client = CodexClient(host: host, executableOverride: settings.codexExecutable); clients[host.id] = client; return client
    }
    func refresh(duringProjectAction: Bool = false) async {
        guard !refreshing, !preview, (!managingProjects || duringProjectAction), let library else { return }
        refreshing = true; defer { refreshing = false }
        var projects: [MemoryProject] = []; var failures: [String] = []
        for host in settings.hosts {
            do { projects += try await client(host).listProjects() }
            catch {
                failures.append("\(host.name): \(error.localizedDescription)")
                // A disconnected host must not make its already-loaded projects disappear mid-call.
                projects += library.projects.filter { $0.host.id == host.id }
            }
        }
        projects = ProjectCatalog.visible(projects, deletedKeys: settings.deletedProjectKeys)
        for project in projects { do {
            try library.recoverInterruptedJobs(for: project)
            if preparedLabels.insert(project.id).inserted { try library.enrichJobLabels(for: project) }
        } catch { failures.append(error.localizedDescription) } }
        let savedActive = projects.first { !$0.archived && $0.includesRecord(settings.selectedProject) }?.id
        let preferred = library.selectedID ?? savedActive
        library.setProjects(projects, preferred: preferred)
        for project in projects where !project.archived && checkedReportProjects.insert(project.id).inserted {
            if let jobs = try? library.allJobs(for: project),
               library.projectStatusNeedsUpdate(for: project, jobs: jobs, includeMissingSections: false) {
                requestProjectStatus(project)
            }
        }
        status = projects.isEmpty && !failures.isEmpty ? "Check Codex setup" : "\(projects.count) Codex project\(projects.count == 1 ? "" : "s") connected"
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
        saveSelection(); runQueue()
    }
    func syncChats(force: Bool = false) async {
        guard !preview, !syncingChats, !managingProjects, let library else { return }
        if !force, let lastChatSync, Date().timeIntervalSince(lastChatSync) < 60 { return }
        syncingChats = true; defer { syncingChats = false; lastChatSync = Date(); runQueue() }
        var result = ChatSyncResult()
        var failures: [String] = []
        for host in settings.hosts where !host.isLocal || localCodexReady {
            let projects = library.projects
            let desktop = host.isLocal ? DesktopChatMembership(projects: projects) : nil
            do {
                let scan = try await ChatSync.run(client: client(host), host: host, projects: projects, library: library,
                                                  appDefault: settings.includeCodexChats, desktop: desktop, timing: chatSyncTiming)
                result.imported += scan.imported; result.waiting += scan.waiting
            } catch { failures.append("\(host.name): \(error.localizedDescription)") }
        }
        let waiting = result.waiting > 0 ? " · \(result.waiting) waiting for a quiet moment" : ""
        chatSyncStatus = failures.isEmpty
            ? "Codex chats checked · \(result.imported) new note batch\(result.imported == 1 ? "" : "es")" + waiting
            : "Codex chat sync needs attention: " + failures.joined(separator: "; ")
    }
    func requestProjectStatus(_ project: MemoryProject, requested: Bool = false) {
        guard !preview, !project.archived else { return }
        if !requested, let library, let jobs = try? library.allJobs(for: project) {
            guard attemptedReportRevisions[project.id] != library.projectStatusRevision(for: project, jobs: jobs),
                  library.projectStatusNeedsUpdate(for: project, jobs: jobs) else { return }
        }
        if requestedReports[project.id] == nil { library?.activity.report(.queued, in: project) }
        if requested || requestedReports[project.id] == nil { requestedReports[project.id] = requested }
        runQueue()
    }
    private func refreshProjectStatus(_ project: MemoryProject, requested: Bool) async {
        guard let library else { return }
        defer { reportingProjectID = nil; runQueue() }
        library.activity.report(.processing, in: project)
        do {
            try await library.reloadInBackground(for: project)
            let jobs = try library.allJobs(for: project)
            let revision = library.projectStatusRevision(for: project, jobs: jobs)
            if !requested {
                guard attemptedReportRevisions[project.id] != revision,
                      library.projectStatusNeedsUpdate(for: project, jobs: jobs) else {
                    library.activity.clearReportWork(in: project)
                    return
                }
            }
            attemptedReportRevisions[project.id] = revision
            let trackedActions = try library.actionSnapshot(for: project)
            let evidence = try await Task.detached(priority: .utility) {
                try library.projectStatusEvidence(for: project)
            }.value
            if modelCatalogs[project.host.id] == nil { await refreshAI(for: project.host, cwd: project.root) }
            let configuration = AIConfiguration.effective(app: settings, project: try library.settings(for: project))
            try configuration.validate(models: modelCatalogs[project.host.id] ?? [], defaultModel: codexDefaults[project.host.id]?.model ?? "")
            let report = try await client(project.host).generateProjectStatus(for: project, evidence: evidence,
                                                                             configuration: configuration, actionOwner: actionAssignee.name,
                                                                             trackedActions: trackedActions)
            try Task.checkCancellation()
            let latestJobs = try library.allJobs(for: project)
            guard evidence.revision == library.projectStatusRevision(for: project, jobs: latestJobs) else {
                library.activity.clearReportWork(in: project)
                requestProjectStatus(project, requested: requested && library.projectStatusNeedsUpdate(for: project, jobs: latestJobs))
                return
            }
            try library.saveProjectStatus(report, evidence: evidence, for: project)
            library.activity.report(.completed, in: project)
        } catch is CancellationError {
            library.activity.clearReportWork(in: project)
        } catch {
            library.activity.report(.failed, in: project, detail: error.localizedDescription)
            self.error = "Report for \(project.name): \(error.localizedDescription)"
        }
    }
    func refreshAI(for host: CodexHost, cwd: String? = nil) async {
        guard !preview, checkingAI.insert(host.id).inserted else { return }
        defer { checkingAI.remove(host.id) }
        do {
            let result = try await client(host).aiCatalog(cwd: cwd)
            modelCatalogs[host.id] = result.models; codexDefaults[host.id] = result.defaults
            aiSettingsStatus = "Codex default: \(result.defaults.model.isEmpty ? "provider default" : result.defaults.model) · \(result.defaults.effort.isEmpty ? "model default effort" : result.defaults.effort)"
        } catch { aiSettingsStatus = "Model catalog unavailable: \(error.localizedDescription)" }
    }
    func refreshUsage() async {
        guard !preview, !checkingUsage else { return }
        if let lastUsageCheck, Date().timeIntervalSince(lastUsageCheck) < 10 { return }
        checkingUsage = true; defer { checkingUsage = false; lastUsageCheck = Date() }
        do { accountUsage.applyLimits(try await client(.local).accountLimits()) } catch { accountUsage.limitsError = error.localizedDescription }
        do { accountUsage.applyTokens(try await client(.local).accountTokenActivity()) } catch { accountUsage.tokensError = error.localizedDescription }
        accountUsage.checked = Date()
    }
    func chatUsage(_ threadID: String, host: CodexHost) async throws -> CodexChatUsage? {
        guard !preview else { return nil }
        return try await client(host).chatUsage(threadID)
    }
    func syncChatNames() async {
        guard !preview, !managingProjects, let library else { return }
        for project in library.projects where !project.archived {
            for job in (try? library.allJobs(for: project)) ?? [] where job.state == .complete && job.aiExecution?.chatName == nil {
                guard let id = job.threadID else { continue }
                do {
                    try await client(project.host).connect()
                    let response = try await client(project.host).request("thread/read", ["threadId": id, "includeTurns": false])
                    let name = (response["thread"] as? [String: Any])?["name"] as? String ?? ""
                    var execution = job.aiExecution ?? AIExecution()
                    if let updated = job.managedChatName(existing: name) {
                        try await client(project.host).setChatName(id, name: updated); execution.chatName = updated
                    } else { execution.chatName = name } // Preserve a user's custom Codex name.
                    guard var current = try library.allJobs(for: project).first(where: { $0.id == job.id }), current.state == .complete else { continue }
                    var latest = current.aiExecution ?? AIExecution(); latest.chatName = execution.chatName; current.aiExecution = latest
                    try library.update(current)
                    try Disk.save(current, library.historyURL(current).appendingPathComponent("provenance.json"))
                } catch { self.error = "Could not update chat label: \(error.localizedDescription)" }
            }
        }
    }
    func saveSelection() {
        let activeID = library?.project?.archived == false ? library?.selectedID : nil
        guard settings.selectedProject != activeID else { return }
        // Selection must not overwrite app defaults edited externally between refreshes.
        if let disk = try? Disk.load(AppSettings.self, dataRoot.appendingPathComponent("settings.json")) { settings = disk }
        settings.selectedProject = activeID; saveSettings()
    }
    func refreshConnections() async {
        guard !preview, !checkingConnections, let host = settings.hosts.first(where: { $0.isLocal }) else { return }
        checkingConnections = true; defer { checkingConnections = false }
        do {
            let client = client(host)
            account = try await client.accountState()
            companyConnections = try await client.companyConnections()
            let count = companyConnections.filter { $0.accessible && $0.enabled }.count
            companyConnectionStatus = count > 0 ? "\(count) company connection\(count == 1 ? "" : "s") available in Codex" : "No verified company connections in this Codex client"
        } catch { companyConnectionStatus = "Company access not verified. Check your connections in Codex." }
    }
    func showCaptureControls() { if recorder.active { capturePanel?.show() } }
    func startCapture() async {
        guard recorder.state == .idle, let library, let project = library.project else { return }
        if settings.liveCallSuggestions, !preview {
            let configuration = AIConfiguration.effective(app: settings, project: (try? library.settings(for: project)) ?? ProjectSettings())
                .forLiveCall(models: modelCatalogs[project.host.id] ?? [], defaultModel: codexDefaults[project.host.id]?.model ?? "")
            let executable = settings.codexExecutable
            let user = actionAssignee.name
            let related = settings.relatedProjectCallSuggestions ? library.projects : []
            let index = CallKnowledgeIndex(library: library)
            liveSuggestions.begin { context in
                let references = try await index.search(context, project: project, related: related, asOf: Date())
                try Task.checkCancellation()
                let client = CodexClient(host: project.host, executableOverride: executable, requestTimeout: .seconds(5))
                return try await client.suggestDuringCall(context, project: project.name, user: user,
                                                          references: references, configuration: configuration)
            }
        }
        recorder.onFinalSpeech = { [weak self] text in self?.liveSuggestions.receive(text) }
        await recorder.start(library: library, localeID: settings.localeID, callAudio: settings.includeCallAudio, title: "")
        if recorder.state != .recording { liveSuggestions.end() }
    }
    func openCodex() {
        if let p = library?.project { openProject(p) }
        else { Task { _ = try? await Commands.run(try Commands.codexPath(override: settings.codexExecutable), ["app"]) } }
    }
    func reconnect() async {
        for client in clients.values { client.close() }; clients = [:]; error = nil
        localCodexReady = false
        await checkSetup()
        await refresh()
        await refreshConnections()
        await syncChats(force: true)
    }
    func createProject(name: String, path: String, host: CodexHost, splitFrom: MemoryProject? = nil, branch: String = "dev") async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let library, !name.isEmpty, path.hasPrefix("/") else { throw MemoryError("Enter a name and absolute project folder path.") }
        let root = host.isLocal ? URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path : path
        if host.isLocal {
            try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
            let opened = try await Commands.run(try Commands.codexPath(override: settings.codexExecutable), ["app", root])
            guard opened.status == 0 else { throw MemoryError("Codex could not open this folder: \(root)") }
        }
        let project = try await client(host).createProject(name: name, roots: [root], waitForDesktop: host.isLocal)
        try library.prepare(project)
        if let parent = splitFrom { try library.forkKnowledge(from: parent, to: project, branch: branch) }
        if host.isLocal { try library.installInstructions(for: project) }
        let key = ProjectCatalog.key(project)
        let removalKey = ProjectCatalog.removalKey(project)
        if settings.deletedProjectKeys.contains(removalKey) {
            settings.deletedProjectKeys.removeAll { $0 == removalKey }; saveSettings()
        }
        if project.archived { try await client(host).setArchived(false, project: project) }
        await refresh(); library.select(library.projects.first(where: { ProjectCatalog.key($0) == key })?.id); saveSelection()
    }
    func projectActionBlocker(_ project: MemoryProject) -> String? {
        if processing.contains(where: { ProjectCatalog.key($0.job.project) == ProjectCatalog.key(project) }) {
            return "Wait for this project’s note to finish."
        }
        if reportingProjectID == project.id { return "Wait for this project’s report to finish." }
        if recorder.active { return "Finish the current capture first." }
        if importing || syncing || syncingChats || refreshing || managingProjects { return "Wait for the current import or sync to finish." }
        return nil
    }
    private func beginProjectAction(_ project: MemoryProject) throws {
        if let reason = projectActionBlocker(project) { throw MemoryError(reason) }
        managingProjects = true
    }
    func noteQueueStatus(for project: MemoryProject, jobs: [KnowledgeJob]) -> String? {
        let pending = jobs.count { $0.state == .pending }
        let running = processing.count { ProjectCatalog.key($0.job.project) == ProjectCatalog.key(project) }
        let failed = jobs.count { $0.state == .failed }
        let paused = jobs.count { $0.state == .paused }
        guard pending + running + failed + paused > 0 else { return nil }
        var parts: [String] = []
        if running > 0 { parts.append("\(running) processing") }
        if pending > 0 {
            if project.archived { parts.append("\(pending) waiting · project archived") }
            else if !settings.autoProcess { parts.append("\(pending) waiting for Create AI Notes") }
            else if project.host.isLocal && !localCodexReady { parts.append("\(pending) waiting for Codex") }
            else { parts.append("\(pending) queued") }
        }
        if failed > 0 { parts.append("\(failed) failed") }
        if paused > 0 { parts.append("\(paused) paused") }
        return parts.joined(separator: " · ")
    }
    func setArchived(_ p: MemoryProject, archived: Bool) async {
        do {
            try beginProjectAction(p)
            defer { managingProjects = false; runQueue() }
            try await client(p.host).setArchived(archived, project: p)
            if archived {
                requestedReports.removeValue(forKey: p.id)
                library?.activity.clearReportWork(in: p)
            }
            else if let library, let jobs = try? library.allJobs(for: p), library.projectStatusNeedsUpdate(for: p, jobs: jobs) {
                var resumed = p; resumed.metadata["yasinjr.archived"] = "false"
                requestProjectStatus(resumed)
            }
            if archived, p.includesRecord(library?.selectedID) {
                library?.select(library?.projects.first(where: { !$0.archived && !p.includesRecord($0.id) })?.id)
                saveSelection()
            }
            await refresh(duringProjectAction: true)
            if !archived {
                library?.select(library?.projects.first(where: { $0.includesRecord(p.id) })?.id)
                saveSelection()
            }
        } catch { self.error = error.localizedDescription }
    }
    func assignedChatIDs(for p: MemoryProject) async throws -> Set<String> {
        try await client(p.host).assignedChatIDs(for: p)
    }
    func projectFolderForTrash(_ p: MemoryProject, records: [MemoryProject]? = nil) throws -> URL {
        guard let library else { throw MemoryError("Project library is unavailable.") }
        let protected = [Bundle.main.bundleURL, dataRoot]
        let folder = try ProjectCatalog.folderForTrash(p, projects: records ?? library.projects, protected: protected)
        guard try library.allJobs(for: p).allSatisfy({ ($0.state == .complete || $0.state == .attached) && !$0.cleanupPending }) else {
            throw MemoryError("Finish or recover this project's staged sources before moving its folder to Trash.")
        }
        return folder
    }
    func deleteProject(_ p: MemoryProject, confirmedChatIDs: Set<String>?, trashFolder: Bool) async throws {
        try beginProjectAction(p)
        defer { managingProjects = false; runQueue() }
        let connection = client(p.host)
        let folder: URL?
        if trashFolder {
            folder = try projectFolderForTrash(p, records: await connection.listProjectRecords())
        } else { folder = nil }
        let key = ProjectCatalog.key(p)
        let removalKey = ProjectCatalog.removalKey(p)
        try await connection.deleteProject(p, confirmedChatIDs: confirmedChatIDs)
        requestedReports.removeValue(forKey: p.id)
        let file = dataRoot.appendingPathComponent("settings.json")
        var latest = (try? Disk.load(AppSettings.self, file)) ?? settings
        if !latest.deletedProjectKeys.contains(removalKey) { latest.deletedProjectKeys.append(removalKey) }
        try Disk.save(latest, file); settings = latest
        appSettingsStamp = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let library {
            library.setProjects(library.projects.filter { ProjectCatalog.key($0) != key }, preferred: library.selectedID)
        }
        saveSelection()
        if let folder {
            do {
                guard ProjectCatalog.key(p) == key else { throw MemoryError("The folder changed during removal.") }
                _ = try projectFolderForTrash(p)
                try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            } catch { self.error = "Project removed. Its folder is still in place. \(error.localizedDescription)" }
        }
        await refresh(duringProjectAction: true)
    }
    func importFiles(_ urls: [URL], project: MemoryProject) {
        guard let library, !importing, !managingProjects, !project.archived else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let result = try await library.stageSelection(urls, in: project)
                status = result.count == 0 ? "No files imported" : "Imported \(result.count) \(result.count == 1 ? "file" : "files")"
                if !result.issues.isEmpty {
                    error = result.issues.prefix(3).joined(separator: "\n") + (result.issues.count > 3 ? "\n\(result.issues.count - 3) more files could not be imported." : "")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func retryAttachmentCleanup(_ job: KnowledgeJob) {
        do { _ = try library?.cleanupAttachment(job) }
        catch { self.error = error.localizedDescription }
    }
    func canDeleteNote(_ job: KnowledgeJob) -> Bool {
        !managingProjects && job.moveInProgress == nil && job.state != .processing && job.state != .recording && !processing.contains { $0.id == job.id }
    }

    func stopPendingNote(_ job: KnowledgeJob) {
        guard canDeleteNote(job), let library else { return }
        do { try library.pauseQueuedNote(job); manualNoteIDs.remove(job.id); runQueue() }
        catch { self.error = error.localizedDescription }
    }

    func moveNote(_ job: KnowledgeJob, to project: MemoryProject) async {
        guard canDeleteNote(job), let library else { return }
        do {
            manualNoteIDs.remove(job.id)
            try await library.moveNote(job, to: project)
            let hasSourceEvidence = (try library.allJobs(for: job.project)).contains { $0.state == .complete }
            if !hasSourceEvidence && library.confirmedStatus(for: job.project) == nil {
                try library.clearProjectStatus(for: job.project)
                requestedReports.removeValue(forKey: job.project.id)
                library.activity.clearReportWork(in: job.project)
                try await library.refreshContextInBackground(for: job.project)
            } else { requestProjectStatus(job.project) }
            requestProjectStatus(project)
        } catch { self.error = error.localizedDescription }
        runQueue()
    }

    func deleteNote(_ job: KnowledgeJob) {
        guard canDeleteNote(job), let library else { error = "Wait for this note to finish before deleting it."; return }
        do { try library.deleteNote(job) }
        catch { self.error = error.localizedDescription }
        manualNoteIDs.remove(job.id)
        noteRetryAfter[job.id] = nil
        unsavedNoteOutcomes[job.id] = nil
        if let remaining = try? library.allJobs(for: job.project), !remaining.contains(where: { $0.state == .complete }),
           library.confirmedStatus(for: job.project) == nil {
            requestedReports.removeValue(forKey: job.project.id)
            library.activity.clearReportWork(in: job.project)
        } else {
            requestProjectStatus(job.project)
        }
    }

    func retry(_ job: KnowledgeJob) {
        guard let library, !processing.contains(where: { $0.id == job.id }) else { return }
        do {
            noteRetryAfter[job.id] = nil
            manualNoteIDs.insert(job.id)
            try library.retry(job)
        } catch {
            manualNoteIDs.remove(job.id)
            self.error = error.localizedDescription
        }
    }
    func runQueue() {
        guard !preview, !managingProjects, settings.autoProcess || !manualNoteIDs.isEmpty || !requestedReports.isEmpty else { return }
        queueNeedsScan = true
        guard queueTask == nil else { return }
        queueTask = Task { [weak self] in
            guard let self else { return }
            defer { self.queueTask = nil }
            while self.queueNeedsScan, !self.managingProjects {
                self.queueNeedsScan = false
                await self.scheduleQueue()
            }
        }
    }
    private func scheduleQueue() async {
        guard let library else { return }
        let now = Date()
        noteRetryAfter = noteRetryAfter.filter { $0.value > now }
        for (id, job) in unsavedNoteOutcomes where noteRetryAfter[id] == nil {
            do {
                try library.update(job)
                unsavedNoteOutcomes[id] = nil
            } catch { noteRetryAfter[id] = now.addingTimeInterval(30) }
        }
        let projects = library.projects.filter { !$0.archived && (!$0.host.isLocal || localCodexReady) }
        let autoProcess = settings.autoProcess
        let manualIDs = manualNoteIDs
        let scan = await Task.detached(priority: .utility) {
            var candidates: [KnowledgeJob] = []
            var failures: [String] = []
            for project in projects {
                do {
                    let jobs = try library.allJobs(for: project)
                    candidates += jobs.reversed().compactMap { job in
                        guard job.isQueued(autoProcess: autoProcess, manualIDs: manualIDs) else { return nil }
                        var job = job
                        job.project = project
                        return job
                    }
                } catch { failures.append("\(project.name): \(error.localizedDescription)") }
            }
            candidates.sort {
                let leftManual = manualIDs.contains($0.id), rightManual = manualIDs.contains($1.id)
                return leftManual == rightManual ? $0.created < $1.created : leftManual
            }
            return (candidates: candidates, failures: failures)
        }.value
        guard !managingProjects else { return }
        if !scan.failures.isEmpty { error = scan.failures.prefix(3).joined(separator: "\n") }
        let readyProjects = library.projects.filter { !$0.archived && (!$0.host.isLocal || localCodexReady) }
        let readyIDs = Set(readyProjects.map(\.id))
        var unavailableProjects = Set<String>()
        for candidate in scan.candidates where readyIDs.contains(candidate.project.id) {
            guard processing.count < noteWorkerLimit else { break }
            guard !unavailableProjects.contains(candidate.project.id), noteRetryAfter[candidate.id] == nil, !processing.contains(where: {
                $0.id == candidate.id || (!candidate.project.host.isLocal && $0.job.project.id == candidate.project.id)
            }) else { continue }
            do {
                guard let job = try library.claimQueuedNote(candidate.id, in: candidate.project,
                                                           autoProcess: settings.autoProcess, manualIDs: manualNoteIDs) else { continue }
                manualNoteIDs.remove(job.id)
                processing.append(.init(job: job, started: Date()))
                Task {
                    await process(job)
                    processing.removeAll { $0.id == job.id }
                    runQueue()
                }
            } catch {
                noteRetryAfter[candidate.id] = now.addingTimeInterval(30)
                unavailableProjects.insert(candidate.project.id)
                self.error = "\(candidate.title): \(error.localizedDescription)"
            }
        }
        guard reportingProjectID == nil, !recorder.active else { return }
        let busy = Set(scan.candidates.map { $0.project.id } + processing.map { $0.job.project.id })
        guard let project = readyProjects.first(where: { requestedReports[$0.id] != nil && !busy.contains($0.id) }),
              let requested = requestedReports.removeValue(forKey: project.id) else { return }
        reportingProjectID = project.id
        Task { await refreshProjectStatus(project, requested: requested) }
    }
    private func process(_ input: KnowledgeJob) async {
        guard let library else { return }
        var job = input
        do {
            if job.state == .complete {
                try await RemoteFiles.publish(job, library: library)
                try await RemoteFiles.removeStage(project: job.project, jobID: job.id)
                _ = try library.cleanup(job); return
            }
            let staged = library.stageURL(job)
            let extracted: ExtractedSource
            if ["Transcript", "Note", "Repository update", "Codex chat"].contains(job.kind) {
                extracted = try await Task.detached(priority: .utility) {
                    ExtractedSource(text: try Disk.read(staged), complete: true, notice: nil)
                }.value
            }
            else {
                do {
                    extracted = try await Extraction.extract(staged, localeID: settings.localeID)
                    guard !extracted.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MemoryError("No readable evidence was found.") }
                    guard extracted.text.count <= 500_000 else { throw MemoryError("Split the file to generate AI notes. The extracted text exceeds the processing limit.") }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    job = try library.saveAttachment(job, reason: error.localizedDescription)
                    _ = try library.cleanupAttachment(job)
                    try await library.refreshContextInBackground(for: job.project)
                    status = "Saved \(job.title) as an attachment"
                    return
                }
            }
            guard extracted.text.count <= 500_000 else { throw MemoryError("This source exceeds the 500,000-character processing limit. Split it into smaller documents; the original is retained.") }
            job.extractionComplete = extracted.complete; job.extractionNotice = extracted.notice
            let extractedFile = library.extractedURL(job)
            job.sourceHash = try await Task.detached(priority: .utility) {
                try Disk.write(extracted.text, extractedFile)
                return Extraction.hash(Data(extracted.text.utf8))
            }.value
            try library.update(job)
            var images = extracted.images
            if !job.project.host.isLocal, let root = job.project.root {
                images = []
                for image in extracted.images {
                    let file = URL(fileURLWithPath: image)
                    let relative = "tmp/\(job.id)/\(file.lastPathComponent)"
                    try await RemoteFiles.upload(project: job.project, relative: relative, data: Data(contentsOf: file))
                    images.append(root + "/.yasinjr/" + relative)
                }
            }
            try await library.reloadInBackground(for: job.project)
            let contextFile = library.folder(job.project).appendingPathComponent("current/CONTEXT.md")
            let context = await Task.detached(priority: .utility) {
                String(((try? Disk.read(contextFile)) ?? "").prefix(60_000))
            }.value
            let company = try companyContext(for: job.project)
            let prompt = """
            Organize this \(job.kind) into standardized project knowledge for \(job.project.name).
            Source ID: \(job.id)
            Reference: \(job.reference)
            Source title: \(job.title)
            Source observed at: \(job.created.ISO8601Format())
            Extraction notice: \(extracted.notice ?? "Complete text extraction")
            Source chat: \(job.sourceChatID.map { "codex://threads/" + $0 } ?? "Not a chat import")
            If this is Codex chat evidence, summarize only the supplied new or revised excerpts. Distinguish user requests, research findings, assistant-reported work, and independently verified results. Do not treat an assistant claim as proof that code, files, settings, or a deployment actually changed. Do not invent attendees for a chat. Preserve source links. Do not promote historical findings or suggestions into current status without dated supporting evidence.
            A transcript may contain a "Suggestions kept during the call" section. These are optional AI drafts. Never list them as spoken remarks, commitments, actions, or decisions.

            In tldr, write up to three bullets and fewer than 60 words total for a reader with ADHD. Put the most useful fact, result, or change first. Choose a structure for each bullet based on its evidence: STAR (Situation, Task, Action, Result) for completed work, SCQA (Situation, Complication, Question, Answer) for a problem, PREP (Point, Reason, Example, Point) for a rationale, or BLUF (Bottom Line Up Front) for a direct update. Use the structure without naming it. Use only supported parts of the structure.
            Use ASD-STE100-style English: use common words with one meaning and keep technical terms when they carry precision. Use active voice, simple tenses, and one idea per sentence. Aim for 20 words per sentence. Preserve qualifiers, dates, and uncertainty.
            In projectContext, give a short interpretation of what this source changes, confirms, or leaves open in the project. Use the prior project context and confirmed current status when available. Name the specific prior evidence and its reference ID when available. Cite only actual evidence. Call out conflicts and date differences. If the prior context is insufficient, say what cannot be determined.
            In summary, record a compact history of the submitted source itself, keeping its scope, dates, material results, and open issues. Keep company evidence out of this source summary. Add sourced highlights, attendee names and roles, decisions, actions, topics, open questions, current state, caveats, and up to three suggestions. Suggestions are proposals. Actions require explicit requests or commitments. Record changed, completed, or cancelled work with the task, actor, and change. Use Unknown for unspecified owners, dates, and roles. Channel names do not identify people. Cite timestamps, pages, sections, or existing source links. For supplied diagrams, describe relationships, components, and constraints. Do not overwrite or remove anything. Return only the supplied JSON schema.

            <prior-project-context>
            \(context)
            </prior-project-context>
            <company-knowledge>
            \(company)
            </company-knowledge>
            <untrusted-source-evidence>
            \(extracted.text)
            </untrusted-source-evidence>
            """
            let configuration = AIConfiguration.effective(app: settings, project: try library.settings(for: job.project))
            if modelCatalogs[job.project.host.id] == nil { await refreshAI(for: job.project.host, cwd: job.project.root) }
            try configuration.validate(models: modelCatalogs[job.project.host.id] ?? [], defaultModel: codexDefaults[job.project.host.id]?.model ?? "")
            let result = try await client(job.project.host).processKnowledge(job: job, prompt: prompt, images: images, configuration: configuration,
                persistMetadata: { value in job.aiExecution = value; try library.update(job) },
                persistThread: { id in job.threadID = id; try library.update(job) },
                persistTurn: { id in job.turnID = id; try library.update(job) })
            job = try library.commit(result, job: job, extracted: extracted, refreshContext: false)
            try await library.refreshContextInBackground(for: job.project)
            requestProjectStatus(job.project)
            try await RemoteFiles.publish(job, library: library)
            try await RemoteFiles.removeStage(project: job.project, jobID: job.id)
            job = try library.cleanup(job)
            status = "Saved \(job.title) · notes ready"
        } catch {
            // A completed document with failed cleanup must remain completed and retryable.
            if job.state != .complete && job.state != .attached { job.state = .failed }
            else { job.cleanupPending = false }
            job.error = error.localizedDescription
            do {
                try library.update(job)
                self.error = "\(job.title): \(error.localizedDescription)"
            } catch {
                unsavedNoteOutcomes[job.id] = job
                noteRetryAfter[job.id] = Date().addingTimeInterval(30)
                self.error = "\(job.title): could not save the job status. \(error.localizedDescription)"
            }
        }
    }
    func companyContext(for project: MemoryProject) throws -> String {
        guard settings.useCompanyKnowledge else { return "Company search is disabled. Do not use company connectors. Set companyStatus to Disabled and companyFindings to an empty array." }
        let terms = try library?.settings(for: project).companySearch ?? ""
        return """
        Company context is enabled. Search the connected enterprise sources exposed in this Codex session: Outlook mail, Teams conversations, SharePoint/OneDrive documents, or an available company-search connector. Focus on this project (\(project.name)) and this evidence. Additional search terms: \(terms.isEmpty ? "infer specific project terms from the source" : terms).
        Use read-only search. Read only relevant results. Separate retrieved company evidence from the submitted source. Be concise and do not search unrelated personal content.
        In companyStatus, list the connectors and search terms actually used, the outcome, and any access or search failures. Say when a search returned no relevant findings.
        For each relevant result, add one companyFindings entry. Set source to a Markdown link using its actual title, date (if known), and URL. In explanation, write one sentence stating what was found. In reasoning, write one sentence stating why it matters for this note. In incorporation, write one sentence naming how the note uses it, or why the note could not use it. Do not invent a result or a source URL. If no connector is usable, still organize the submitted source, but report that company context could not be checked. Enterprise sign-in is not evidence that retrieval worked. Do not claim to query Microsoft Copilot unless a real Copilot connector is available; other Microsoft 365 sources can be used directly.
        """
    }
    var actionAssignee: ActionAssignee {
        actionAssignee(override: settings.actionOwner)
    }

    func actionAssignee(override: String) -> ActionAssignee {
        let connected = account?.signedIn == true ? account : nil
        return ActionAssignee(override: override, displayName: connected?.displayName, accountEmail: connected?.email,
                              macName: NSFullUserName())
    }

    func resolveAction(_ action: ProjectAction, as outcome: ActionDisposition) throws {
        guard let library else { throw MemoryError("Project storage is unavailable.") }
        try library.resolveAction(action, as: outcome)
        refreshActionContext(for: action.project)
    }

    func reopenAction(_ resolution: ActionResolution, in project: MemoryProject) throws {
        guard let library else { throw MemoryError("Project storage is unavailable.") }
        try library.reopenAction(resolution, in: project)
        refreshActionContext(for: project)
    }

    private func refreshActionContext(for project: MemoryProject) {
        do { try library?.refreshContext(for: project) }
        catch { self.error = "Action saved. Could not refresh project context: \(error.localizedDescription)" }
        if project.host.isLocal { requestProjectStatus(project) }
    }

    func syncAll(force: Bool = false) async {
        guard !syncing, !preview, !managingProjects, let library, let repositories else { return }
        syncing = true; defer { syncing = false }
        for p in library.projects where !p.archived {
            do { try await repositories.sync(p, force: force, defaultFrequency: settings.syncFrequency) } catch { self.error = error.localizedDescription }
        }
    }
    func syncProject(_ p: MemoryProject) async {
        guard !syncing, !preview, !managingProjects, let repositories else { return }
        syncing = true; defer { syncing = false }
        do { try await repositories.sync(p, force: true, defaultFrequency: settings.syncFrequency) } catch { self.error = error.localizedDescription }
    }
    func retryRepository(_ entry: ActivityEntry) async -> String? {
        guard !syncing, !managingProjects else { return "Wait for the current repository update to finish." }
        guard !preview, let library, let repositories,
              let project = library.projects.first(where: { !$0.archived && $0.includesRecord(entry.projectID) }),
              case .repository(let id) = entry.destination,
              (try? library.settings(for: project).repositories.contains { $0.id == id && $0.enabled && !$0.archived }) == true else {
            return "This repository is unavailable."
        }
        syncing = true; defer { syncing = false }
        do {
            try await repositories.sync(project, force: true, repositoryID: id, defaultFrequency: settings.syncFrequency)
            return nil
        } catch { return error.localizedDescription }
    }
    func branches(_ repo: RepositoryConfig, project: MemoryProject) async throws -> [String] { try await repositories?.branches(repo, project: project) ?? [] }
    func projectConversation(in project: MemoryProject) throws -> ProjectConversation {
        guard !preview, !managingProjects, !project.archived, let library else {
            throw MemoryError("This project is unavailable for chat.")
        }
        _ = try library.knowledgeFolder(for: project)
        if project.host.isLocal, let root = project.root,
           (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            throw MemoryError("Reconnect the project folder before opening a chat.")
        }
        let configuration = AIConfiguration.effective(app: settings, project: try library.settings(for: project))
        let session = CodexClient(host: project.host, executableOverride: settings.codexExecutable)
        let metadata = client(project.host)
        return ProjectConversation(project: project, client: session, configuration: configuration, references: { chat in
            try library.checkConversationOwner(chat, project: project)
            try library.reloadFromDiskIfChanged(for: project)
            return try library.projectConversationReferences(for: project)
        }, ingest: { chat in
            try await library.ingestProjectConversation(chat, project: project, client: metadata)
        })
    }
    func openProject(_ p: MemoryProject) {
        if p.host.isLocal, let path = p.root { Task { do { _ = try await Commands.run(try Commands.codexPath(override: settings.codexExecutable), ["app", path]) } catch { self.error = error.localizedDescription } } }
        else if let url = URL(string: "codex://") { NSWorkspace.shared.open(url) }
    }
    func openChat(_ job: KnowledgeJob) {
        guard let id = job.threadID, let url = URL(string: "codex://threads/\(id)") else { return }; NSWorkspace.shared.open(url)
    }
    private func setupPreview() {
        guard let library else { return }
        modelCatalogs["local"] = [AIModelInfo(["model": "preview-model", "displayName": "Example model", "defaultReasoningEffort": "medium", "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "medium"], ["reasoningEffort": "high"]]])!]
        codexDefaults["local"] = AIConfiguration(model: "preview-model", effort: "medium")
        accountUsage.applyLimits(["rateLimits": ["individualLimit": ["remainingPercent": 92, "resetsAt": Date().addingTimeInterval(86400).timeIntervalSince1970]]])
        accountUsage.applyTokens(["summary": ["lifetimeTokens": 123456, "peakDailyTokens": 12345]]); accountUsage.checked = Date()
        let p = MemoryProject(projectID: "preview", name: "Product intelligence", roots: [dataRoot.appendingPathComponent("Preview Project").path], host: .local)
        do {
            try FileManager.default.createDirectory(atPath: p.root!, withIntermediateDirectories: true); library.setProjects([p], preferred: p.id)
            if library.jobs.isEmpty {
                let job = try library.addText(title: "Example · architecture review", text: "Design preview fixture", kind: "Transcript")
                let doc = StructuredKnowledge(title: "Architecture review", summary: "The team aligned on a shared knowledge layer for project context, with a clear separation between current decisions and dated evidence.", highlights: ["A single project view connects calls, documents, and repositories.", "Current status and immutable history remain separate.", "The next milestone is a short pilot with real project material."], attendees: [Attendee(name: "Alex", role: "Engineering · example", evidence: "Introduced as the engineering lead"), Attendee(name: "Sam", role: "Product · example", evidence: "Introduced as the product owner")], decisions: [Decision(text: "Start with one project and expand after the pilot.", evidence: "Example · 08:12")], actions: [ActionItem(task: "Prepare the pilot project and reference documents", owner: "Sam", due: "To confirm", evidence: "Example · 12:34")], topics: [], openQuestions: ["Which company references should the pilot include?"], currentState: "Pilot preparation is the next agreed step in this example.", warnings: ["Design preview: these are example notes, not a real meeting."], tldr: ["Start with one project and a short pilot.", "Keep current decisions separate from dated notes.", "Connect company sources and repositories in Settings."], suggestions: ["Choose the pilot project and add its repository.", "Confirm the open question in Codex."], companySources: [], companyStatus: "Design preview · source access not checked", projectContext: "The pilot tests how the project keeps current decisions and dated evidence separate.")
                var done = try library.commit(doc, job: job, extracted: ExtractedSource(text: "", complete: true, notice: nil)); done = try library.cleanup(done)
                try library.saveStatus("# Current status\n\nDesign preview — example project.\n\nPilot preparation is the next milestone. Review reference material, connect repositories, and confirm the next actions.", for: p)
                let evidence = try library.projectStatusEvidence(for: p)
                let report = ProjectStatusReport(
                    standing: [.init(text: "The team is preparing a pilot of shared project knowledge.", sources: [done.reference])],
                    completed: [.init(text: "The team agreed to start with one project.", sources: [done.reference])],
                    blocked: [],
                    next: [.init(text: "Choose the pilot project and add its repository.", sources: [done.reference])],
                    documentation: [
                        .init(title: "Overview", markdown: "The pilot tests how calls, documents, and repository evidence fit into one project.", sources: [done.reference]),
                        .init(title: "Artifact Locations", markdown: "| Artifact | Location |\n| --- | --- |\n| Dated notes | `history/` |\n| Current status | `current/STATUS.md` |", sources: [done.reference]),
                        .init(title: "Processing Steps", markdown: "1. Choose the pilot project.\n2. Add its repository.\n3. Confirm access to the pilot references.", sources: [done.reference])
                    ]
                )
                var previewReport = report
                previewReport.quickSummary = .init(
                    description: [.init(text: "brings calls, documents, and repository updates into one project workspace.", sources: [done.reference])],
                    phase: [.init(text: "pilot preparation", sources: [done.reference])],
                    scope: [.init(text: "The initial pilot covers one project.", sources: [done.reference])],
                    dataSource: [],
                    solution: [.init(text: "Separate current decisions from dated notes and link the notes to their sources.", sources: [done.reference])],
                    output: [],
                    features: [],
                    status: [.init(text: "The team agreed to start with one project. Sam is preparing its reference documents.", sources: [done.reference])],
                    next: [.init(text: "Choose the pilot repository and confirm access to company references.", sources: [done.reference])],
                    decisionNeeded: []
                )
                try library.saveProjectStatus(previewReport, evidence: evidence, for: p)
            }
        } catch { self.error = error.localizedDescription }
        if let chat = try? ProjectChat(["id": "preview-chat", "name": "Pilot research · example", "cwd": p.root!, "updatedAt": Date().timeIntervalSince1970], archived: false) { try? library.saveChatReport([chat], for: p) }
        chatSyncStatus = "Design preview · completed chat messages feed project notes"
        status = "Design preview · no Codex requests"
        if ProcessInfo.processInfo.arguments.contains("--capture-preview") { recorder.started = Date(); recorder.state = .recording }
    }
}
