import Foundation

private final class MemoryVault: SecretVault {
    var values: [String: String] = [:]
    var locked = false
    func value(account: String) throws -> String? { if locked { throw MemoryError("Locked") }; return values[account] }
    func set(_ value: String?, account: String) throws { if locked { throw MemoryError("Locked") }; values[account] = value }
}
@MainActor enum RevisionChecks {
    static func run(library: LibraryStore, project: MemoryProject, job: KnowledgeJob, other: KnowledgeJob, check: (Bool, String) throws -> Void) throws {
        let vault = MemoryVault(), access = CredentialAccess(vault: MemoryVault())
        let credentials = CredentialAccess(vault: vault)
        try check(try access.effective(project: "empty") == nil, "No saved credential is reported as absent")
        try vault.set("fixture-app-token-1234", account: CredentialAccess.appAccount)
        try check(try credentials.effective(project: "project") == "fixture-app-token-1234", "Project uses the app GitHub credential by default")
        try vault.set("fixture-project-token-5678", account: "project")
        try check(try credentials.effective(project: "project") == "fixture-project-token-5678", "Project credential overrides the app credential")
        try check(try credentials.mask(account: "project") == "••••••••5678", "Saved credentials display a mask, not the token")
        try check(try credentials.effective(project: "canonical", aliases: ["project"]) == "fixture-project-token-5678", "Folder aliases retain their existing project credential override")
        try vault.set(nil, account: "project")
        try check(try credentials.effective(project: "project") == "fixture-app-token-1234", "Removing an override restores the app credential")
        try vault.set(nil, account: CredentialAccess.appAccount)
        try check(try credentials.effective(project: "project") == nil, "Removing the app credential removes inherited access")
        vault.locked = true; var locked = false
        do { _ = try credentials.effective(project: "project") } catch { locked = true }
        try check(locked, "Keychain errors are surfaced instead of silently changing credentials")
        let oldApp = try Disk.decoder.decode(AppSettings.self, from: Data(#"{"localeID":"en-GB","companyFolders":["/legacy"]}"#.utf8))
        let oldProject = try Disk.decoder.decode(ProjectSettings.self, from: Data(#"{"syncMinutes":5,"repositories":[]}"#.utf8))
        let optedIn = try Disk.decoder.decode(AppSettings.self, from: Data(#"{"useCompanyKnowledge":true}"#.utf8))
        try check(oldApp.localeID == "en-GB" && oldApp.syncFrequency == .hourly && !oldApp.useCompanyKnowledge, "Older settings use safe defaults")
        try check(!AppSettings().useCompanyKnowledge && optedIn.useCompanyKnowledge, "Company search starts off and preserves an explicit opt-in")
        try check(oldProject.syncFrequency == nil, "Old five-minute project settings now inherit the app schedule")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let january = ISO8601DateFormatter().date(from: "2027-01-31T12:00:00Z")!
        let february = SyncFrequency.monthly.next(after: january, calendar: calendar)
        try check(calendar.component(.month, from: february) == 2 && calendar.component(.day, from: february) == 28, "Monthly updates follow the calendar, including short months")
        try check(SyncFrequency.hourly.next(after: january).timeIntervalSince(january) == 3600 && SyncFrequency.weekly.next(after: january, calendar: calendar).timeIntervalSince(january) == 604800, "Hourly and weekly schedules use the requested intervals")
        try library.reloadFromDiskIfChanged(for: project, force: true)
        let notes = library.historyURL(job).appendingPathComponent("notes.md")
        let external = "# Edited in Codex\n\nThe launch date is now Monday.\n"
        try Disk.write(external, notes)
        try library.reloadFromDiskIfChanged(for: project)
        try check(try library.allJobs(for: project).first(where: { $0.id == job.id })?.notesEdited == true, "Codex note edits are detected and shown as current notes")
        let context = library.folder(project).appendingPathComponent("current/CONTEXT.md")
        try check(try Disk.read(context).contains("now Monday"), "Codex note edits refresh the shared project context")
        let versions = try FileManager.default.contentsOfDirectory(atPath: library.historyURL(job).appendingPathComponent("versions").path)
        try check(versions.count >= 2, "Previous notes remain available when Codex edits the current note")
        try Disk.write("# Status\nNew owner from Codex", library.folder(project).appendingPathComponent("current/STATUS.md"))
        try library.reloadFromDiskIfChanged(for: project)
        try check(library.status(project).contains("New owner") && (try Disk.read(context)).contains("New owner"), "Codex status edits appear in the app and its generated context")
        var doc = try Disk.load(StructuredKnowledge.self, library.historyURL(other).appendingPathComponent("knowledge.json"))
        doc.summary = "Structured note updated in Codex."
        try Disk.save(doc, library.historyURL(other).appendingPathComponent("knowledge.json"))
        try library.reloadFromDiskIfChanged(for: project)
        try check(try Disk.read(library.historyURL(other).appendingPathComponent("notes.md")).contains("updated in Codex"), "A structured JSON edit refreshes unchanged Markdown notes")
        var conflict = try Disk.load(StructuredKnowledge.self, library.historyURL(job).appendingPathComponent("knowledge.json"))
        conflict.summary = "A conflicting JSON edit"
        try Disk.save(conflict, library.historyURL(job).appendingPathComponent("knowledge.json"))
        try library.reloadFromDiskIfChanged(for: project)
        try check(try Disk.read(notes) == external, "Structured edits cannot overwrite manually edited notes")
        var settings = try library.settings(for: project); settings.syncFrequency = .weekly
        try Disk.save(settings, library.folder(project).appendingPathComponent("project.json"))
        try library.reloadFromDiskIfChanged(for: project)
        try check(library.projectSettings.syncFrequency == .weekly, "Project settings edited in Codex reload into the app")
    }
    static func keychain(check: (Bool, String) throws -> Void) throws {
        let vault = KeychainVault(service: "local.yasinjr.fixture." + UUID().uuidString)
        defer { try? vault.set(nil, account: "fixture") }
        try vault.set("fixture-value-one", account: "fixture")
        try check(try vault.value(account: "fixture") == "fixture-value-one", "Real macOS Keychain saves a new isolated credential")
        try vault.set("fixture-value-two", account: "fixture")
        try check(try vault.value(account: "fixture") == "fixture-value-two", "Real macOS Keychain replaces a saved credential")
        try vault.set(nil, account: "fixture")
        try check(try vault.value(account: "fixture") == nil, "Real macOS Keychain removes a saved credential")
        try vault.set(nil, account: "fixture")
        try check(try vault.value(account: "fixture") == nil, "Removing an absent credential is safe")
    }
}
