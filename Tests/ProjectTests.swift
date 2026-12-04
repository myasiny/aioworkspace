import Foundation

@MainActor enum ProjectChecks {
    static func run(root: URL, check: (Bool, String) throws -> Void) throws {
        let folder = root.appendingPathComponent("TEST")
        let other = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let old = MemoryProject(projectID: "old", name: "Test", roots: [folder.path], host: .local)
        let current = MemoryProject(projectID: "new", name: "TEST", roots: [folder.path], host: .local)
        let distinct = MemoryProject(projectID: "separate", name: "TEST", roots: [other.path], host: .local)
        let list = ProjectCatalog.unique([old, current, distinct])
        try check(list.count == 2 && list[0].name == "TEST", "Test and TEST collapse by folder while different folders stay separate")
        try check(list[0].recordIDs == ["new", "old"], "Canonical projects retain legacy record IDs")
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = older.addingTimeInterval(100)
        var first = current; first.updatedAt = older
        var legacy = old; legacy.updatedAt = newer
        try check(ProjectCatalog.unique([first, legacy]).first?.updatedAt == newer, "Merged projects retain their newest Codex activity")
        var recent = distinct; recent.updatedAt = newer
        let activityStore = try LibraryStore(appData: root.appendingPathComponent("activity-app-data"))
        activityStore.setProjects([first, recent], preferred: first.id)
        try check(activityStore.projectsByRecency.map(\.id) == [recent.id, first.id] && activityStore.selectedID == first.id,
                  "Recent projects sort first while the open project stays selected")
        let chatDate = newer.addingTimeInterval(200)
        let moved = try ProjectChat(["id":"activity-fixture", "name":"Chat", "updatedAt":chatDate.timeIntervalSince1970], archived: false)
        try activityStore.saveChatReport([moved], for: first)
        try check(activityStore.projectsByRecency.first?.id == first.id && activityStore.lastUpdated(first) == chatDate,
                  "Codex chat activity updates sidebar order using the chat date")
        try activityStore.saveChatReport([moved], for: first)
        try check(activityStore.lastUpdated(first) == chatDate, "Polling the same chat activity does not update the displayed date")
        _ = try activityStore.addText(title: "New input", text: "Latest local update", in: recent)
        try check(activityStore.projectsByRecency.first?.id == recent.id && activityStore.selectedID == first.id,
                  "New local knowledge reorders the projects without switching the open project")
        let alias = root.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let symlink = MemoryProject(projectID: "link", name: "Link", roots: [alias.path], host: .local)
        try check(ProjectCatalog.unique([current, symlink]).count == 1, "Symlink aliases cannot create duplicate project rows")
        let caseAlias = MemoryProject(projectID: "case", name: "Test", roots: [root.appendingPathComponent("Test").path], host: .local)
        if FileManager.default.fileExists(atPath: caseAlias.root!) {
            try check(ProjectCatalog.unique([current, caseAlias]).count == 1, "Case variants of the same local folder are deduplicated")
        }
        let remote = MemoryProject(projectID: "remote", name: "TEST", roots: current.roots, host: CodexHost(id: "other-host", name: "Remote", ssh: "unit@example.invalid"))
        try check(ProjectCatalog.unique([current, remote]).count == 2, "Projects on separate hosts never merge")
        let chatFolder = root.appendingPathComponent("Research + Q&A #2 ü")
        var chatProject = current; chatProject.roots = [chatFolder.path]
        let route = CodexDesktopLink.newChat(in: chatProject)
        let parts = route.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        let query = parts?.queryItems ?? []
        try check(parts?.scheme == "codex" && parts?.host == "new" &&
                  query.first(where: { $0.name == "projectId" })?.value == chatProject.projectID &&
                  query.first(where: { $0.name == "path" })?.value == chatFolder.path &&
                  query.first(where: { $0.name == "mode" })?.value == "codex" &&
                  parts?.percentEncodedQuery?.contains("%2B") == true && !query.contains { $0.name == "prompt" },
                  "Start Chat targets the selected project and safely encodes folder names without a prefilled message")
        var held = chatProject; held.metadata["yasinjr.archived"] = "true"
        try check(CodexDesktopLink.newChat(in: remote) == nil && CodexDesktopLink.newChat(in: held) == nil,
                  "Start Chat is available for active local projects")
        let empty1 = MemoryProject(projectID: "empty-1", name: "Empty", roots: [], host: .local)
        let empty2 = MemoryProject(projectID: "empty-2", name: "Empty", roots: [], host: .local)
        try check(ProjectCatalog.unique([empty1, empty2]).count == 2 && ProjectCatalog.removalKey(empty1) != ProjectCatalog.removalKey(empty2), "Projects without a folder remain separate for archive and deletion")
        var archived = old; archived.metadata["yasinjr.archived"] = "true"
        try check(ProjectCatalog.unique([current, archived])[0].archived, "An archived alias cannot reappear as an active duplicate")
        let library = try LibraryStore(appData: root.appendingPathComponent("archive-app-data"))
        library.setProjects([archived], preferred: nil)
        try check(library.selectedID == nil && library.projects.count == 1, "Archived-only workspaces stay hidden until explicitly selected")
        library.select(archived.id)
        try check(library.selectedID == archived.id, "An archived project remains available for inspection and resuming")
        let deleted = ProjectCatalog.visible([old, current, distinct], deletedKeys: [ProjectCatalog.removalKey(current)])
        try check(deleted.count == 1 && deleted[0].projectID == distinct.projectID, "Deleted folders stay removed even if a duplicate registry row reappears")
        var settings = AppSettings(); settings.deletedProjectKeys = [ProjectCatalog.removalKey(current)]
        let saved = try Disk.decoder.decode(AppSettings.self, from: Disk.encoder.encode(settings))
        try check(saved.deletedProjectKeys == settings.deletedProjectKeys, "Project removal survives app settings reload")
        let gone = root.appendingPathComponent("Gone")
        try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
        let missing = MemoryProject(projectID: "missing", name: "Gone", roots: [gone.path], host: .local)
        let removed = ProjectCatalog.removalKey(missing)
        try FileManager.default.removeItem(at: gone)
        try check(ProjectCatalog.visible([missing], deletedKeys: [removed]).isEmpty, "A removed project stays removed if its folder is later deleted")
        let store = try LibraryStore(appData: root.appendingPathComponent("project-checks-app"))
        store.setProjects([old], preferred: old.id)
        let note = try store.addText(title: "Existing source", text: "Keep this project knowledge")
        store.setProjects([old, current], preferred: old.id)
        try check(store.selectedID == current.id && store.items.count == 1, "A selected legacy ID follows its canonical project without losing sources")
        try check(store.read(note).contains("Keep this"), "Duplicate consolidation preserves the existing project folder and knowledge")
    }
}
