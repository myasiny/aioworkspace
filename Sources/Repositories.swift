import Foundation

@MainActor final class RepositoryService {
    let library: LibraryStore
    private var syncing: Set<String> = []
    init(library: LibraryStore) { self.library = library }
    private func destination(_ repo: RepositoryConfig, project: MemoryProject) -> URL {
        library.folder(project).appendingPathComponent("repos/\(repo.id)")
    }
    func checkout(_ repo: RepositoryConfig, project: MemoryProject) -> URL? {
        let folder = destination(repo, project: project)
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) ? folder : nil
    }
    static func gitHubHTTPS(for location: String) -> String? {
        let prefix = "git@github.com:"
        guard location.hasPrefix(prefix) else { return nil }
        let path = String(location.dropFirst(prefix.count))
        guard path.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else { return nil }
        return "https://github.com/" + path
    }
    func validate(_ repo: RepositoryConfig) throws {
        guard !repo.branch.isEmpty, !repo.branch.hasPrefix("-"), !repo.branch.contains(".."),
              repo.branch.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !repo.branch.contains(":"), !repo.branch.contains("\\"), !repo.branch.contains("@{"),
              !repo.branch.contains("~"), !repo.branch.contains("^"), !repo.branch.contains("?") else { throw MemoryError("Enter a valid Git branch name.") }
        let source = repo.sourceLocation
        if source.hasPrefix("/") { return }
        if source.hasPrefix("git@"), !source.contains(" "), !source.contains("\n") { return }
        guard let url = URLComponents(string: source), ["https", "ssh"].contains(url.scheme ?? ""), url.host != nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme != "https" || url.user == nil else { throw MemoryError("Use a local path, HTTPS URL without a token, or SSH repository URL.") }
    }
    private func git(_ args: [String], project: MemoryProject, repo: RepositoryConfig, timeout: TimeInterval = 180) async throws -> String {
        let aliases = project.recordIDs.filter { $0 != project.projectID }.map { project.host.id + ":" + $0 }
        let aliasesJSON = String(decoding: try JSONSerialization.data(withJSONObject: aliases), as: UTF8.self)
        let helper = "!" + Commands.shellQuote(Bundle.main.executableURL!.path) + " --git-credential " + Commands.shellQuote(project.id) + " " + Commands.shellQuote(repo.credentialHost) + " " + Commands.shellQuote(aliasesJSON)
        let result = try await Commands.run("/usr/bin/git", ["-c", "credential.helper=", "-c", "credential.helper=\(helper)", "-c", "core.hooksPath=/dev/null"] + args,
            environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=15"], timeout: timeout)
        guard result.status == 0 else { throw MemoryError(String(result.text.suffix(2500))) }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func branches(_ repo: RepositoryConfig, project: MemoryProject) async throws -> [String] {
        try validate(repo)
        let output = try await git(["ls-remote", "--heads", "--", repo.sourceLocation], project: project, repo: repo)
        return output.split(separator: "\n").compactMap { line in line.split(separator: "\t").last.map(String.init)?.replacingOccurrences(of: "refs/heads/", with: "") }.sorted()
    }
    func sync(_ project: MemoryProject, force: Bool = false, repositoryID: String? = nil, defaultFrequency: SyncFrequency = .hourly) async throws {
        guard !project.archived, !syncing.contains(project.id) else { return }
        syncing.insert(project.id); defer { syncing.remove(project.id) }
        try library.prepare(project)
        var settings = try library.settings(for: project)
        library.activity.observeRepositories(settings.repositories, in: project)
        guard force || settings.autoSync else { return }
        for index in settings.repositories.indices {
            var repo = settings.repositories[index]
            guard repo.enabled, !repo.archived, repositoryID == nil || repositoryID == repo.id else { continue }
            if !force, let last = repo.lastSync, Date() < (settings.syncFrequency ?? defaultFrequency).next(after: last) { continue }
            let previous = repo
            library.activity.checking(repo, in: project)
            defer { library.activity.repositoryFinished(repo, previous: previous, in: project) }
            do {
                try validate(repo)
                let destination = destination(repo, project: project)
                let source = repo.sourceLocation
                if checkout(repo, project: project) == nil {
                    if FileManager.default.fileExists(atPath: destination.path) { throw MemoryError("A partial checkout already exists. Remove or rename it before retrying: \(destination.path)") }
                    _ = try await git(["clone", "--single-branch", "--branch", repo.branch, "--", source, destination.path], project: project, repo: repo)
                } else {
                    let dirty = try await git(["-C", destination.path, "status", "--porcelain"], project: project, repo: repo)
                    guard dirty.isEmpty else { throw MemoryError("Checkout has local edits. Sync paused; your edits were kept.") }
                    let origin = try await git(["-C", destination.path, "config", "--get", "remote.origin.url"], project: project, repo: repo)
                    _ = try await git(["-C", destination.path, "fetch", "--", source, "+refs/heads/\(repo.branch):refs/remotes/origin/\(repo.branch)"], project: project, repo: repo)
                    let localBranch = try await git(["-C", destination.path, "branch", "--show-current"], project: project, repo: repo)
                    if localBranch != repo.branch {
                        let exists = try await git(["-C", destination.path, "branch", "--list", repo.branch], project: project, repo: repo)
                        if exists.isEmpty { _ = try await git(["-C", destination.path, "checkout", "-b", repo.branch, "--track", "origin/\(repo.branch)"], project: project, repo: repo) }
                        else { _ = try await git(["-C", destination.path, "checkout", repo.branch], project: project, repo: repo) }
                    }
                    _ = try await git(["-C", destination.path, "merge", "--ff-only", "origin/\(repo.branch)"], project: project, repo: repo)
                    if origin != source {
                        _ = try await git(["-C", destination.path, "remote", "set-url", "origin", source], project: project, repo: repo)
                    }
                }
                let commit = try await git(["-C", destination.path, "rev-parse", "HEAD"], project: project, repo: repo)
                let changed = commit != repo.commit
                if changed {
                    let log = try await git(["-C", destination.path, "log", "-15", "--date=iso-strict", "--format=%h %ad %s"], project: project, repo: repo)
                    let inventory = try await git(["-C", destination.path, "ls-files"], project: project, repo: repo)
                    var source = "# Repository snapshot\n\nName: \(repo.name)\nLocation: \(repo.location)\nBranch: \(repo.branch)\nPrevious commit: \(repo.commit ?? "first sync")\nCurrent commit: \(commit)\nLocal checkout: \(destination.path)\nObserved: \(Date().ISO8601Format())\n\n## Recent commits\n\n\(log)\n\n## File inventory\n\n\(String(inventory.prefix(30_000)))\n"
                    let readme = destination.appendingPathComponent("README.md")
                    if let text = try? Disk.read(readme) { source += "\n## README evidence\n\n\(String(text.prefix(30_000)))" }
                    _ = try library.addText(title: "\(repo.name) · \(repo.branch) · \(commit.prefix(8))", text: source, kind: "Repository update", in: project)
                    try Disk.write(source, library.folder(project).appendingPathComponent("sync-history/\(repo.id)-\(UUID().uuidString).md"))
                }
                repo.commit = commit; repo.lastSync = Date(); repo.message = "Up to date · \(commit.prefix(8))"
            } catch { repo.message = error.localizedDescription; repo.lastSync = Date() }
            settings.repositories[index] = repo
            // Merge only sync metadata so edits made in Settings during a fetch are preserved.
            var latest = try library.settings(for: project)
            if let position = latest.repositories.firstIndex(where: { $0.id == repo.id && $0.branch == repo.branch && $0.location == repo.location }) {
                latest.repositories[position].lastSync = repo.lastSync
                latest.repositories[position].message = repo.message
                latest.repositories[position].commit = repo.commit
                try library.saveSettings(latest, for: project)
            }
        }
        let latest = try library.settings(for: project)
        var index = "# Repository state\n\nObserved: \(Date().ISO8601Format())\n\n"
        for repo in latest.repositories {
            index += "## \(repo.name)\n\nSource: \(repo.location)\nBranch: \(repo.branch)\nState: \(repo.archived ? "Archived" : repo.enabled ? "Active" : "Disabled")\nCommit: \(repo.commit ?? "not synced")\nLast check: \(repo.lastSync?.ISO8601Format() ?? "never")\nStatus: \(repo.message ?? "not synced")\nCheckout: repos/\(repo.id)\n\n"
        }
        try Disk.write(index, library.folder(project).appendingPathComponent("current/repositories.md")); try library.refreshContext(for: project)
    }
}

enum RemoteFiles {
    static func upload(project: MemoryProject, relative: String, data: Data) async throws {
        guard !project.host.isLocal else { return }
        guard let root = project.root, !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { throw MemoryError("Invalid remote knowledge path.") }
        let script = """
        import sys,json,os,base64,tempfile
        d=json.load(sys.stdin)
        base=os.path.realpath(os.path.join(d['root'],'.yasinjr'))
        root=os.path.realpath(d['root'])
        if os.path.commonpath([root,base])!=root:raise RuntimeError('Invalid knowledge root')
        path=os.path.join(base,d['path'])
        if os.path.commonpath([base,os.path.realpath(path)])!=base:raise RuntimeError('Invalid path')
        os.makedirs(os.path.dirname(path),exist_ok=True)
        fd,tmp=tempfile.mkstemp(dir=os.path.dirname(path))
        with os.fdopen(fd,'wb') as f:f.write(base64.b64decode(d['data']))
        os.replace(tmp,path)
        """
        let payload = try JSONSerialization.data(withJSONObject: ["root": root, "path": relative, "data": data.base64EncodedString()])
        let result = try await Commands.run("/usr/bin/ssh", ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "--", project.host.ssh, "python3 -c " + Commands.shellQuote(script)], input: payload)
        guard result.status == 0 else { throw MemoryError("Remote publish failed: \(result.text). The local staged source was kept.") }
    }
    static func removeStage(project: MemoryProject, jobID: String) async throws {
        guard !project.host.isLocal, let root = project.root, UUID(uuidString: jobID) != nil else { return }
        let script = "import sys,json,os,shutil;d=json.load(sys.stdin);base=os.path.realpath(os.path.join(d['root'],'.yasinjr','tmp'));p=os.path.join(base,d['id']);assert os.path.commonpath([base,os.path.realpath(p)])==base;shutil.rmtree(p,ignore_errors=True)"
        let payload = try JSONSerialization.data(withJSONObject: ["root": root, "id": jobID])
        let result = try await Commands.run("/usr/bin/ssh", ["-T", "-o", "BatchMode=yes", "--", project.host.ssh, "python3 -c " + Commands.shellQuote(script)], input: payload)
        guard result.status == 0 else { throw MemoryError("Remote temporary source could not be removed; retry cleanup.") }
    }
    @MainActor static func publish(_ job: KnowledgeJob, library: LibraryStore) async throws {
        guard !job.project.host.isLocal else { return }
        for name in ["knowledge.json", "notes.md", "provenance.json", "evidence.md"] {
            let file = library.historyURL(job).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { try await upload(project: job.project, relative: "history/\(job.id)/\(name)", data: Data(contentsOf: file)) }
        }
        for name in ["CONTEXT.md", "STATUS.md", "PSR.md", "HANDOFF.md", "BRIEFING.md", "repositories.md", "chats.md"] {
            let file = library.folder(job.project).appendingPathComponent("current/\(name)")
            if FileManager.default.fileExists(atPath: file.path) { try await upload(project: job.project, relative: "current/\(name)", data: Data(contentsOf: file)) }
        }
    }
}
