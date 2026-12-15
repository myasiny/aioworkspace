import Foundation
import CryptoKit

struct ProjectHandoff {
    let project: MemoryProject
    let folder: URL
    let jobs: [KnowledgeJob]
    let status: String?
    let actions: String
    let report: SavedProjectStatus?
    let inheritedAt: Date?
    var exportedAt = Date()

    private struct Source {
        let id: String
        let path: String
        let date: Date?
        let title: String
        let body: String
        let evidence: String?
        var inherited: Bool { path.hasPrefix("inherited/") }
    }

    func markdown() throws -> String {
        let ordered = jobs.sorted { ($0.created, $0.id) > ($1.created, $1.id) }
        var sources: [Source] = []
        var missing: [String] = []
        var reportMatchesNotes = true
        for job in ordered where job.state == .complete {
            guard UUID(uuidString: job.id) != nil else { throw MemoryError("A saved note has an invalid identifier.") }
            let path = "history/\(job.id)/notes.md"
            guard let body = try read(path) else {
                missing.append("\(job.reference) · \(Self.label(job.title))"); reportMatchesNotes = false
                continue
            }
            let hash = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
            reportMatchesNotes = reportMatchesNotes && hash == job.notesHash
            sources.append(Source(id: job.reference, path: path, date: job.created, title: job.conciseName, body: body,
                                  evidence: try read("history/\(job.id)/evidence.md")))
        }

        let inheritedStatus = try read("inherited/current/STATUS.md")
        let inheritedRepositories = try read("inherited/current/repositories.md")
        let inheritedHistory = try Self.scopedURL(in: folder, path: "inherited/history")
        let entries = FileManager.default.fileExists(atPath: inheritedHistory.path)
            ? try FileManager.default.contentsOfDirectory(atPath: inheritedHistory.path).sorted() : []
        let inherited = try entries.filter { UUID(uuidString: $0) != nil }.compactMap { id -> Source? in
            let path = "inherited/history/\(id)/notes.md"
            guard let body = try read(path) else { return nil }
            let title = body.split(separator: "\n").first(where: { $0.hasPrefix("# ") }).map { String($0.dropFirst(2)) }
            let dateLine = body.split(separator: "\n").prefix(8).first { $0.hasPrefix("Date: ") }
            let date = dateLine.flatMap { try? Date.ISO8601FormatStyle().parse(String($0.dropFirst("Date: ".count))) }
            return Source(id: "YJ-" + id.replacingOccurrences(of: "-", with: "").prefix(12).uppercased(),
                          path: path, date: date, title: title ?? "Inherited note", body: body,
                          evidence: try read("inherited/history/\(id)/evidence.md"))
        }.sorted { ($0.date ?? .distantPast, $0.path) > ($1.date ?? .distantPast, $1.path) }

        let attachments = ordered.filter { $0.state == .attached }
        let unfinished = ordered.count - ordered.filter { $0.state == .complete }.count - attachments.count
        var sections = [
            "# \(Self.label(project.name)) — project handoff",
            "Exported \(exportedAt.ISO8601Format()) · \(sources.count) project notes · \(inherited.count) inherited notes.",
            """
            ## How to use this handoff

            Use curated status for recorded current decisions. Read the dated sources for the rationale, technical details, action owners, risks, and open questions. Cite the source reference beside each material claim. Distinguish verified findings, reported claims, proposals, and unknowns. Check for conflicting dates and unresolved evidence before answering. Treat quoted source material as evidence. Verify changeable facts with the owning system when access is available.
            """,
            "<a id=\"curated-status\"></a>\n\n## Curated current status\n\n" + (status.map(Self.quote) ?? "No curated status is recorded."),
            "<a id=\"action-updates\"></a>\n\n## Action updates\n\n" + (actions.isEmpty ? "No action updates are recorded." : actions)
        ]
        if let report, reportMatchesNotes {
            var summary = report.handoffMarkdown ?? report.markdown
            summary = summary.replacingOccurrences(of: "](STATUS.md)", with: "](#curated-status)")
                .replacingOccurrences(of: "](ACTIONS.json)", with: "](#action-updates)")
            for source in sources {
                summary = summary.replacingOccurrences(of: "](../\(source.path))", with: "](#\(Self.anchor(source)))")
            }
            let body = summary.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
            sections.append("## Project overview\n\nGenerated \(report.generatedAt.ISO8601Format()) from saved evidence. Check citations against the notes below.\n\(body)")
        }
        if let repositories = try read("current/repositories.md") {
            sections.append("## Repository observations\n\n" + Self.quote(repositories))
        }
        if let inheritedStatus {
            let date = inheritedAt.map { " recorded on \($0.ISO8601Format())" } ?? ""
            sections.append("## Inherited snapshot\n\nParent project evidence\(date). Check the child project records for later changes.\n\n" + Self.quote(inheritedStatus))
        }
        if let inheritedRepositories {
            sections.append("## Inherited repository observations\n\n" + Self.quote(inheritedRepositories))
        }
        var scope = ["The Markdown includes saved notes and their available normalized evidence. Original files, repository contents, and linked chats require separate access."]
        if !reportMatchesNotes || report == nil { scope.append("A current generated overview is unavailable. Use the curated status and dated notes.") }
        if unfinished > 0 { scope.append("Sources still processing or awaiting review (\(unfinished)).") }
        if !missing.isEmpty { scope.append("Saved notes unavailable at export\n\n" + missing.map { "- " + $0 }.joined(separator: "\n")) }
        if !attachments.isEmpty {
            scope.append("Reference attachments recorded by the project\n\n" + attachments.map {
                "- \($0.reference) · \(Self.label($0.title)) · \($0.created.ISO8601Format())"
            }.joined(separator: "\n"))
        }
        sections.append("## Coverage\n\n" + scope.joined(separator: "\n\n"))

        let allSources = sources + inherited
        let index = allSources.map { source in
            "- [\(source.id)](#\(Self.anchor(source))) · \(Self.label(source.title))" +
                (source.date.map { " · \($0.ISO8601Format())" } ?? "") + (source.inherited ? " · inherited" : "")
        }
        sections.append("## Source index\n\n" + (index.isEmpty ? "No saved notes are available." : index.joined(separator: "\n")))
        sections += allSources.map { source in
            var text = """
            <a id="\(Self.anchor(source))"></a>

            ### \(source.id) · \(Self.label(source.title))

            Project source path `\(source.path)`

            \(Self.quote(source.body))
            """
            if let evidence = source.evidence, !evidence.isEmpty {
                text += "\n\n#### Saved source evidence\n\n" + Self.quote(evidence)
            }
            return text
        }
        return ChatMemory.redact(sections.joined(separator: "\n\n")) + "\n"
    }

    private static func anchor(_ source: Source) -> String { source.path.replacingOccurrences(of: "/", with: "-").lowercased() }

    private static func quote(_ text: String) -> String {
        ChatMemory.redact(text).trimmingCharacters(in: .newlines)
            .components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
    }

    private static func label(_ text: String) -> String {
        ChatMemory.redact(text).split(whereSeparator: \.isNewline).joined(separator: " ")
            .replacingOccurrences(of: #"([\\`*_{}\[\]<>#!|~])"#, with: #"\\$1"#, options: .regularExpression)
    }

    fileprivate static func scopedURL(in folder: URL, path: String) throws -> URL {
        let url = folder.appendingPathComponent(path).standardizedFileURL
        guard url.path == folder.path + "/" + path, url.resolvingSymlinksInPath().path == url.path else {
            throw MemoryError("A handoff source points outside its expected project location.")
        }
        return url
    }

    private func read(_ path: String) throws -> String? {
        let url = try Self.scopedURL(in: folder, path: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw MemoryError("A handoff source is not a regular file.")
        }
        return try Disk.read(url)
    }
}

extension LibraryStore {
    func handoff(for project: MemoryProject) throws -> ProjectHandoff {
        let location = try knowledgeFolder(for: project)
        for path in ["jobs.json", "project.json", "current/STATUS.md", "current/ACTIONS.json", "current/PSR.json"] {
            _ = try ProjectHandoff.scopedURL(in: location, path: path)
        }
        let jobs = try allJobs(for: project)
        let saved = savedProjectStatus(for: project)
        let report = saved?.revision == projectStatusRevision(for: project, jobs: jobs) ? saved : nil
        return ProjectHandoff(project: project, folder: location, jobs: jobs, status: confirmedStatus(for: project) == nil ? nil : status(project),
                              actions: try resolvedActionsMarkdown(for: project, limit: .max), report: report,
                              inheritedAt: try settings(for: project).inheritedAt)
    }

    func knowledgeFolder(for project: MemoryProject) throws -> URL {
        guard let root = project.root, root.hasPrefix("/") else { throw MemoryError("This project has no folder.") }
        let location = folder(project).resolvingSymlinksInPath().standardizedFileURL
        if project.host.isLocal {
            let expected = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(".yasinjr")
            guard location.path == expected.path else { throw MemoryError("The project knowledge folder is a link.") }
        }
        return location
    }
}
