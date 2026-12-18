import SwiftUI
import AppKit

struct CreateProjectView: View {
    @ObservedObject var model: AppModel
    let parent: MemoryProject?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var hostID = "local"
    @State private var branch = "dev"
    @State private var busy = false
    @State private var error: String?
    @State private var savedName: String?
    @State private var copiedName = false

    var body: some View {
        Group {
            if let savedName {
                VStack(alignment: .leading, spacing: 16) {
                    Label(savedName, systemImage: "checkmark.circle.fill")
                        .font(.title2.bold()).foregroundStyle(Color.jrHeading).textSelection(.enabled)
                    Text("Project saved. If the Codex sidebar shows the folder name, open its project menu and choose Edit project. Enter the name above.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button(copiedName ? "Name copied" : "Copy Project Name") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(savedName, forType: .string)
                            copiedName = true
                        }
                        Spacer()
                        Button("Done") { dismiss() }.buttonStyle(JRPrimaryButtonStyle())
                    }
                }
            } else { form }
        }.padding(28).frame(width: 650).tint(.jrBlue)
            .onAppear { if let parent { name = parent.name + " — new branch"; hostID = parent.host.id } }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(parent == nil ? "New Codex Project" : "Split into a New Project", systemImage: parent == nil ? "folder.badge.plus" : "arrow.triangle.branch").font(.title2.bold()).foregroundStyle(Color.jrHeading)
            Text(parent == nil ? "This creates a real project in Codex and connects its folder to YasinJr." : "Copy a dated knowledge snapshot into a separate project. Future notes and repository checkouts stay independent.").font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("Project name", text: $name)
                if !model.settings.hosts.allSatisfy(\.isLocal) {
                    Picker("Codex Host", selection: $hostID) {
                        ForEach(model.settings.hosts) { Text($0.isLocal ? "Local" : $0.name).tag($0.id) }
                    }
                }
                HStack { TextField("Project Folder", text: $path); if hostID == "local" { Button("Choose…") { chooseFolder() } } }
                if parent != nil { TextField("Repository branch", text: $branch); Text("Repository entries are copied with this branch; GitHub secrets are not copied.").font(.caption).foregroundStyle(.secondary) }
            }.formStyle(.grouped).disabled(busy)
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }.disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(parent == nil ? "Create in Codex" : "Split Project") { create() }
                    .buttonStyle(JRPrimaryButtonStyle()).disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || path.isEmpty)
            }
        }
    }

    private func create() {
        busy = true
        error = nil
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = (path as NSString).expandingTildeInPath
        Task {
            defer { busy = false }
            do {
                guard let host = model.settings.hosts.first(where: { $0.id == hostID }) else { throw MemoryError("Select a connected host.") }
                try await model.createProject(name: name, path: path, host: host, splitFrom: parent, branch: branch)
                let folderName = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().lastPathComponent
                if host.isLocal, name != folderName { savedName = name }
                else { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.prompt = "Use Project Folder"
        if panel.runModal() == .OK, let url = panel.url { path = url.path; if name.isEmpty { name = url.lastPathComponent } }
    }
}

struct RemoveProjectView: View {
    @ObservedObject var model: AppModel
    let project: MemoryProject
    @Environment(\.dismiss) private var dismiss
    @State private var deleteChats = false
    @State private var trashFolder = false
    @State private var chatIDs: Set<String>?
    @State private var loadingChats = false
    @State private var busy = false
    @State private var removed = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(removed ? "Removed \(project.name)" : "Remove \(project.name)?")
                .font(.title2.bold()).foregroundStyle(Color.jrHeading)
            if removed {
                Text("To clear the folder entry from the Codex desktop sidebar, open its project menu and choose Remove.")
                HStack {
                    Button("Open Codex") { if let url = URL(string: "codex://") { NSWorkspace.shared.open(url) } }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Remove this project from YasinJr and the Codex registry. Choose Archive from the project menu to put it on hold.")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Permanently Delete Assigned Codex Chats", isOn: $deleteChats)
                    if deleteChats {
                        if loadingChats { ProgressView("Checking assigned chats…").controlSize(.small) }
                        if let chatIDs {
                            Text("\(chatIDs.count) assigned chats in this account. Deletion also removes their subagent and attached chats.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    switch Result(catching: { try model.projectFolderForTrash(project) }) {
                    case .success(let folder):
                        Toggle("Move the Project Folder to Trash", isOn: $trashFolder)
                        Text("Includes notes, checkouts, and other files in \(folder.path).")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    case .failure(let error):
                        Toggle("Move the Project Folder to Trash", isOn: .constant(false)).disabled(true)
                        Text(error.localizedDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }.disabled(busy)
                if let blocker = model.projectActionBlocker(project), !busy {
                    Text(blocker).font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Remove Project", role: .destructive) { remove() }
                        .disabled(busy || model.projectActionBlocker(project) != nil || (deleteChats && (loadingChats || chatIDs == nil)))
                }
            }
        }
        .padding(26).frame(width: 510)
        .interactiveDismissDisabled(busy)
        .task(id: deleteChats) {
            chatIDs = nil; error = nil; loadingChats = false
            guard deleteChats else { return }
            loadingChats = true
            do {
                let ids = try await model.assignedChatIDs(for: project)
                guard !Task.isCancelled else { return }
                chatIDs = ids
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loadingChats = false
        }
    }

    private func remove() {
        busy = true; error = nil
        let confirmed = deleteChats ? chatIDs : nil
        Task {
            defer { busy = false }
            do {
                try await model.deleteProject(project, confirmedChatIDs: confirmed, trashFolder: trashFolder)
                if project.host.isLocal { removed = true }
                else { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryStore
    var repositoryID: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var section = "App"
    @State private var appDraft = AppSettings()
    @State private var appBaseline = AppSettings()
    @State private var draft = ProjectSettings()
    @State private var baseline = ProjectSettings()
    @State private var feedback = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Label("Settings", systemImage: "bolt.fill").font(.title2.bold()).foregroundStyle(Color.jrHeading)
                Spacer()
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Settings", selection: $section) { Text("App").tag("App"); Text("Project").tag("Project") }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if section == "App" { appSettings }
                        else { projectSettings }
                        if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(Color.jrBlue).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: section == "Project" ? draft.repositories.map(\.id) : [], initial: true) { _, ids in
                    if let repositoryID, ids.contains(repositoryID) {
                        DispatchQueue.main.async { scroll.scrollTo(repositoryID, anchor: .top) }
                    }
                }
            }
        }.padding(28).frame(width: 820, height: 720).background(Color.jrSurface).tint(.jrBlue)
        .onAppear {
            if repositoryID != nil || ProcessInfo.processInfo.arguments.contains("--project-settings") { section = "Project" }
            appDraft = model.settings; appBaseline = model.settings; loadProject()
            Task { await model.refreshConnections() }
        }
        .task(id: library.selectedID) { await model.refreshAI(for: library.project?.host ?? .local, cwd: library.project?.root) }
        .onChange(of: section) { _, _ in feedback = "" }
        .onChange(of: library.selectedID) { _, _ in loadProject() }
        .onChange(of: library.projectSettings) { _, value in if userSettings(draft) == userSettings(baseline) { draft = value; baseline = value } }
        .onChange(of: model.settings) { _, value in if appDraft == appBaseline { appDraft = value; appBaseline = value } }
    }
    var appSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Defaults for Every Project").font(.headline).foregroundStyle(Color.jrHeading)
            AISettingsEditor(model: $appDraft.aiModel, effort: $appDraft.aiEffort, catalog: model.modelCatalogs["local"] ?? [], defaults: model.codexDefaults["local"] ?? AIConfiguration())
            CredentialEditor(account: CredentialAccess.appAccount, inheritedAccount: nil).id(CredentialAccess.appAccount)
            assignedActionName
            HStack { Text("Repository Updates"); Spacer(); Picker("Repository Updates", selection: $appDraft.syncFrequency) { ForEach(SyncFrequency.allCases) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 180) }
            Divider()
            VStack(alignment: .leading, spacing: 13) {
                Picker("Speech Language", selection: $appDraft.localeID) { ForEach(model.locales.isEmpty ? [appDraft.localeID] : model.locales, id: \.self) { locale in Text(Locale.current.localizedString(forIdentifier: locale) ?? locale).tag(locale) } }
                Toggle("Include Mac Call Audio", isOn: $appDraft.includeCallAudio)
                Toggle("Suggestions During Calls", isOn: $appDraft.liveCallSuggestions)
                if appDraft.liveCallSuggestions {
                    Text("New captures can send short transcript excerpts and matching project notes to Codex. Use Keep to include a suggestion in the transcript.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Include Related Projects in Call Suggestions", isOn: $appDraft.relatedProjectCallSuggestions)
                    Text("Allow short excerpts from relevant projects on the same Codex host to inform suggestions in new captures.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Create AI Notes After Capture or Import", isOn: $appDraft.autoProcess)
                Toggle("Include Completed Codex Chats in Project Knowledge", isOn: $appDraft.includeCodexChats)
                Text("Checks every minute while open. Imports completed messages and research results into dated notes; original chats stay in Codex. Existing knowledge is kept when disabled.").font(.caption).foregroundStyle(.secondary)
                Text("Your mic always starts off. Enable it explicitly from the floating capture controls. This control is independent of your call app’s mute control. Summaries use your Codex account.").font(.caption).foregroundStyle(.secondary)
            }.disabled(model.recorder.active)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text("Company Knowledge").font(.headline).foregroundStyle(Color.jrHeading); Spacer(); Button("Manage in Codex") { model.openCodex() }.font(.caption) }
                if let account = model.account { Label(account.signedIn ? "\(account.workspace) · signed in" : "Not signed in", systemImage: "person.crop.circle.badge.checkmark").font(.caption).foregroundStyle(.secondary) }
                Toggle("Use Connected Mail, Teams, and Company Documents", isOn: $appDraft.useCompanyKnowledge)
                if model.checkingConnections { HStack { ProgressView().controlSize(.mini); Text("Checking source access…").font(.caption).foregroundStyle(.secondary) } }
                else { Text(model.companyConnectionStatus).font(.caption).foregroundStyle(.secondary) }
                ForEach(model.companyConnections) { connection in HStack { Image(systemName: connection.accessible && connection.enabled ? "checkmark.circle.fill" : "circle").foregroundStyle(connection.accessible && connection.enabled ? .green : .secondary); Text(connection.name); Spacer(); Text(connection.accessible && connection.enabled ? "Available" : "Needs connection").foregroundStyle(.secondary) }.font(.caption) }
                Text("Uses sources available to Codex. Notes show what was searched and cite the results. Copilot access is only used if an actual connector is available.").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Advanced Connection Settings") {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Codex executable (blank = automatic)", text: $appDraft.codexExecutable).textFieldStyle(.roundedBorder)
                    ForEach($appDraft.hosts) { $host in
                        if host.id != "local" {
                            HStack { TextField("Name", text: $host.name); TextField("SSH alias", text: $host.ssh); Button { appDraft.hosts.removeAll { $0.id == host.id } } label: { Image(systemName: "minus.circle") } }
                            TextField("Remote Codex executable", text: $host.executable)
                        }
                    }
                    Button("Add Remote Codex Host") { appDraft.hosts.append(CodexHost(name: "Remote host", ssh: "user@host")) }
                }.padding(.top, 10).font(.caption)
            }.font(.caption)
            Button("Save App Settings") { saveApp() }.buttonStyle(JRPrimaryButtonStyle())
        }
    }
    private var assignedActionName: some View {
        let suggested = model.actionAssignee(override: "")
        let usesDefault = appDraft.actionOwner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            Text("Name for Assigned Actions").font(.headline).foregroundStyle(Color.jrHeading)
            Text("YasinJr uses this name to find tasks assigned to you in Project Actions.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if let accountName = suggested.accountName {
                    Text("\(usesDefault ? "Using Codex account name" : "Suggested from your Codex account") · \(accountName)")
                } else if model.checkingConnections && model.account == nil {
                    Text("Reading your Codex account…")
                } else if !suggested.name.isEmpty {
                    Text("\(usesDefault ? "Using your Mac account name" : "Suggested from this Mac") · \(suggested.name)")
                }
                if !usesDefault {
                    Spacer()
                    Button(suggested.accountName == nil ? "Use Automatic Name" : "Use Codex Account Name") {
                        appDraft.actionOwner = ""
                    }
                }
            }.font(.caption).foregroundStyle(.secondary)
            TextField("Name for Assigned Actions", text: $appDraft.actionOwner, prompt: Text("Enter a different name"))
                .textFieldStyle(.roundedBorder)
        }
    }
    @ViewBuilder var projectSettings: some View {
        if let p = library.project {
            VStack(alignment: .leading, spacing: 5) { Text(p.name).font(.headline).foregroundStyle(Color.jrHeading); Text("Overrides apply only to this project.").font(.caption).foregroundStyle(.secondary) }
            AISettingsEditor(model: Binding(get: { draft.aiModel ?? "@app" }, set: { draft.aiModel = $0 == "@app" ? nil : $0 }), effort: Binding(get: { draft.aiEffort ?? "@app" }, set: { draft.aiEffort = $0 == "@app" ? nil : $0 }), catalog: model.modelCatalogs[p.host.id] ?? [], defaults: model.codexDefaults[p.host.id] ?? AIConfiguration(), inherited: AIConfiguration(model: model.settings.aiModel, effort: model.settings.aiEffort))
            CredentialEditor(account: p.id, inheritedAccount: CredentialAccess.appAccount, aliasAccounts: p.recordIDs.filter { $0 != p.projectID }.map { p.host.id + ":" + $0 }).id(p.id)
            HStack { Text("Repository Updates"); Spacer(); Picker("Repository Updates", selection: $draft.syncFrequency) { Text("App default · \(model.settings.syncFrequency.label)").tag(nil as SyncFrequency?); ForEach(SyncFrequency.allCases) { Text($0.label).tag(Optional($0)) } }.labelsHidden().frame(width: 230) }
            Toggle("Keep This Project’s Repositories Up to Date", isOn: $draft.autoSync)
            Picker("Codex Chat Knowledge", selection: $draft.includeCodexChats) { Text("App default · \(model.settings.includeCodexChats ? "Include" : "Exclude")").tag(nil as Bool?); Text("Include").tag(Optional(true)); Text("Exclude").tag(Optional(false)) }
            HStack { Text("Repositories").font(.headline).foregroundStyle(Color.jrHeading); Spacer(); Button { draft.repositories.append(RepositoryConfig(name: "", location: "")) } label: { Image(systemName: "plus"); Text("Add") } }
            if draft.repositories.isEmpty { Text("Add a repository URL or local folder. Branch defaults to dev.").font(.caption).foregroundStyle(.secondary) }
            ForEach($draft.repositories) { $repo in
                RepositoryEditor(repo: $repo, model: model, library: library, project: p,
                                 remove: { draft.repositories.removeAll { $0.id == repo.id } })
                    .overlay {
                        if repo.id == repositoryID { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.jrBlue, lineWidth: 1) }
                    }
                    .id(repo.id)
            }
            TextField("Company Search Terms (Optional)", text: $draft.companySearch).textFieldStyle(.roundedBorder)
            DisclosureGroup("Files & Project Actions") {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("Move Originals to Trash After Successful Import", isOn: $draft.removeImportedOriginals)
                    Text("Changed files and incomplete extractions are kept. History stays in the project.").font(.caption).foregroundStyle(.secondary)
                    HStack { Button("Split Project…") { model.splitSource = p; dismiss(); Task { try? await Task.sleep(for: .milliseconds(350)); model.showNewProject = true } }; Button(p.archived ? "Resume Project" : "Archive Project") { Task { await model.setArchived(p, archived: !p.archived) } } }.disabled(model.recorder.active)
                }.padding(.top, 10)
            }.font(.caption)
            HStack { Button("Save Project Settings") { saveProject(p) }.buttonStyle(JRPrimaryButtonStyle()); Spacer(); Button(model.syncing ? "Updating…" : "Update Repositories Now") { if saveProject(p) { Task { await model.syncProject(p) } } }.font(.caption).disabled(model.syncing) }
        } else { Text("Choose a Codex project first.").foregroundStyle(.secondary) }
    }
    func loadProject() { draft = library.projectSettings; baseline = draft; feedback = "" }
    func userSettings(_ value: ProjectSettings) -> ProjectSettings {
        var value = value
        value.repositories = value.repositories.map { var r = $0; r.lastSync = nil; r.commit = nil; r.message = nil; return r }
        return value
    }
    func saveApp() {
        do { try AIConfiguration(model: appDraft.aiModel, effort: appDraft.aiEffort).validate(models: model.modelCatalogs["local"] ?? [], defaultModel: model.codexDefaults["local"]?.model ?? "") }
        catch { feedback = error.localizedDescription; return }
        let reconnect = model.settings.hosts != appDraft.hosts || model.settings.codexExecutable != appDraft.codexExecutable
        var expected = appBaseline, current = model.settings; expected.selectedProject = nil; current.selectedProject = nil
        guard current == expected else { feedback = "App settings changed elsewhere. Close and reopen Settings to load them."; return }
        appDraft.selectedProject = model.settings.selectedProject; model.settings = appDraft; model.saveSettings(); appBaseline = appDraft
        model.runQueue(); feedback = "App defaults saved."
        Task { if reconnect { await model.reconnect() } else { await model.checkSetup() } }
    }
    @discardableResult func saveProject(_ p: MemoryProject) -> Bool {
        do {
            try AIConfiguration.effective(app: model.settings, project: draft).validate(models: model.modelCatalogs[p.host.id] ?? [], defaultModel: model.codexDefaults[p.host.id]?.model ?? "")
            let latest = try library.settings(for: p)
            guard userSettings(latest) == userSettings(baseline) else { throw MemoryError("Project settings changed in Codex. Reopen Settings before saving to preserve those changes.") }
            var value = draft
            for i in value.repositories.indices {
                let repo = value.repositories[i]; try RepositoryService(library: library).validate(repo)
                if let old = latest.repositories.first(where: { $0.id == repo.id }), old.branch == repo.branch, old.location == repo.location {
                    value.repositories[i].lastSync = old.lastSync; value.repositories[i].message = old.message; value.repositories[i].commit = old.commit
                } else { value.repositories[i].lastSync = nil; value.repositories[i].message = nil; value.repositories[i].commit = nil }
                if value.repositories[i].name.isEmpty { value.repositories[i].name = URL(fileURLWithPath: repo.location).lastPathComponent.replacingOccurrences(of: ".git", with: "") }
            }
            try library.saveSettings(value, for: p); draft = value; baseline = value; feedback = "Project settings saved."; return true
        } catch { feedback = error.localizedDescription; return false }
    }
}

struct CredentialEditor: View {
    let account: String
    let inheritedAccount: String?
    var aliasAccounts: [String] = []
    @State private var input = ""
    @State private var savedMask: String?
    @State private var inheritedMask: String?
    @State private var message = ""
    @State private var failed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(inheritedAccount == nil ? "GitHub Credential" : "GitHub Credential Override").font(.subheadline.weight(.semibold)); Spacer(); if let savedMask { Label(savedMask, systemImage: "lock.fill").font(.system(.caption, design: .monospaced)).foregroundStyle(Color.jrBlue) } }
            if inheritedAccount != nil, savedMask == nil { Text(inheritedMask.map { "Using app credential \($0)" } ?? "Using app default · no credential saved").font(.caption).foregroundStyle(.secondary) }
            else if savedMask == nil { Text("No app credential saved").font(.caption).foregroundStyle(.secondary) }
            HStack {
                SecureField(savedMask == nil ? "GitHub token\(inheritedAccount == nil ? "" : " (optional)")" : "Replace saved token", text: $input).textFieldStyle(.roundedBorder)
                Button("Save") { save() }.disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if savedMask != nil { Button(inheritedAccount == nil ? "Remove" : "Use App Default") { remove() } }
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(failed ? .orange : .secondary) }
        }.padding(16).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 10)).onAppear { refresh() }.onChange(of: aliasAccounts) { _, _ in refresh() }
    }
    func refresh() {
        if ProcessInfo.processInfo.arguments.contains("--preview") { savedMask = nil; inheritedMask = nil; return }
        do { savedMask = nil; for key in [account] + aliasAccounts { if let mask = try Keychain.mask(account: key) { savedMask = mask; break } }; if savedMask == nil, let inheritedAccount { inheritedMask = try Keychain.mask(account: inheritedAccount) } else { inheritedMask = nil }; failed = false }
        catch { failed = true; message = error.localizedDescription }
    }
    func save() {
        guard !ProcessInfo.processInfo.arguments.contains("--preview") else { return }
        do {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw MemoryError("Enter the token without spaces or line breaks.") }
            try Keychain.save(value, account: account); input = ""; refresh()
            if !failed { message = "Saved in Keychain." }
        } catch { failed = true; message = error.localizedDescription }
    }
    func remove() {
        guard !ProcessInfo.processInfo.arguments.contains("--preview") else { return }
        do { for key in Set([account] + aliasAccounts) { try Keychain.save("", account: key) }; input = ""; refresh(); if !failed { message = inheritedAccount == nil ? "App credential removed." : "Override removed. Using app default." } }
        catch { failed = true; message = error.localizedDescription }
    }
}

struct RepositoryEditor: View {
    @Binding var repo: RepositoryConfig
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryStore
    let project: MemoryProject
    let remove: () -> Void
    private var saved: RepositoryConfig? {
        library.projectSettings.repositories.first { $0.id == repo.id && $0.location == repo.location && $0.branch == repo.branch }
    }
    @State private var branches: [String] = []
    @State private var loading = false
    @State private var error: String?
    var state: Binding<String> { Binding(get: { repo.archived ? "archived" : repo.enabled ? "active" : "paused" }, set: { repo.archived = $0 == "archived"; repo.enabled = $0 == "active" }) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { TextField("Repository Name", text: $repo.name).textFieldStyle(.roundedBorder); Picker("State", selection: state) { Text("Active").tag("active"); Text("Paused").tag("paused"); Text("Archived").tag("archived") }.labelsHidden().frame(width: 110); Button(action: remove) { Image(systemName: "minus.circle") }.buttonStyle(.plain) }
            HStack { TextField("Repository URL or local folder", text: $repo.location).textFieldStyle(.roundedBorder); Button { let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; if panel.runModal() == .OK { repo.location = panel.url!.path } } label: { Image(systemName: "folder") } }
            HStack { Text("Branch").font(.caption).foregroundStyle(.secondary); TextField("dev", text: $repo.branch).textFieldStyle(.roundedBorder).frame(width: 180); Menu { ForEach(branches, id: \.self) { branch in Button(branch) { repo.branch = branch } }; Button(loading ? "Loading…" : "Load Branches") { loading = true; Task { do { branches = try await model.branches(repo, project: project); error = nil } catch { self.error = error.localizedDescription }; loading = false } }.disabled(loading || repo.location.isEmpty) } label: { Image(systemName: "chevron.down") }.fixedSize(); Spacer() }
            HStack {
                Group {
                    if repo.archived { Text("Archived") }
                    else if !repo.enabled { Text("Paused") }
                    else if let lastSync = saved?.lastSync {
                        Text("Last checked \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                    } else { Text(saved == nil ? "Save project settings to start syncing" : "Waiting for first sync") }
                }.font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let saved, let checkout = RepositoryService(library: library).checkout(saved, project: project) {
                    Button("Show Checkout in Finder") { NSWorkspace.shared.activateFileViewerSelecting([checkout]) }
                        .font(.caption)
                }
            }
            if let message = saved?.message {
                if message.contains("Host key verification failed") {
                    Text("SSH could not verify the server’s host key. Verify the host in your SSH setup or use HTTPS with your saved GitHub credential.")
                        .font(.caption).foregroundStyle(.orange)
                    if let https = RepositoryService.gitHubHTTPS(for: repo.location) {
                        Button("Use GitHub HTTPS URL") { repo.location = https }.font(.caption)
                    }
                } else {
                    Text(message).font(.caption).foregroundStyle(message.hasPrefix("Up to date") ? Color.secondary : Color.orange)
                        .textSelection(.enabled)
                }
            }
            if let error { Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(3) }
            DisclosureGroup("GitHub Enterprise") { TextField("Credential host", text: $repo.credentialHost).textFieldStyle(.roundedBorder).font(.caption).padding(.top, 6) }.font(.caption2).foregroundStyle(.secondary)
        }.padding(14).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 10))
    }
}
