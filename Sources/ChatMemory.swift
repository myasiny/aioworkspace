import Foundation
import CryptoKit
import SQLite3

struct ChatTurnReference: Codable, Hashable {
    var turnID: String
    var digest: String
    var part: Int
}
struct ProjectChat: Identifiable {
    static let conversationSource = "yasinjr-project-chat"
    var id: String
    var title: String
    var projectID: String?
    var cwd: String
    var updated: Date
    var archived: Bool
    var generated: Bool
    var active: Bool
    init(_ value: [String: Any], archived: Bool) throws {
        guard let id = value["id"] as? String, id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { throw MemoryError("Codex returned an invalid chat ID.") }
        let source = value["threadSource"] as? String
        self.id = id
        let preview = source == Self.conversationSource ? (value["preview"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(120)) } : nil
        title = ChatMemory.redact(value["name"] as? String ?? preview ?? "Untitled Codex chat")
        projectID = value["projectId"] as? String; cwd = value["cwd"] as? String ?? ""
        updated = Date(timeIntervalSince1970: (value["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
        self.archived = archived
        active = (value["status"] as? [String: Any])?["type"] as? String == "active"
        generated = value["parentThreadId"] as? String != nil || (source != Self.conversationSource &&
            [value["originator"], value["threadSource"]].contains { ($0 as? String)?.lowercased().hasPrefix("yasinjr") == true })
    }
}
struct ChatTurnHead: Equatable {
    let id: String
    let status: String
    let completedAt: Date?
    let startedAt: Date?
    var activity: Date? { completedAt ?? startedAt }

    init?(_ value: [String: Any]) {
        guard let id = value["id"] as? String, let status = value["status"] as? String else { return nil }
        self.id = id; self.status = status
        completedAt = (value["completedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        startedAt = (value["startedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
    }

    var active: Bool { status == "inProgress" }
}

struct CompletedChatTurn {
    var id: String
    var date: Date
    var text: String
    var digest: String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    init?(_ value: [String: Any], fallback: Date) {
        guard value["status"] as? String == "completed", let id = value["id"] as? String else { return nil }
        var messages: [String] = []
        for item in value["items"] as? [[String: Any]] ?? [] {
            if item["type"] as? String == "userMessage" {
                let text = (item["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                if !text.isEmpty { messages.append("### User\n\n" + text) }
            } else if item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary", let text = item["text"] as? String, !text.isEmpty {
                messages.append("### Assistant result (a claim, not independent verification)\n\n" + text)
            }
        }
        guard !messages.isEmpty else { return nil }
        self.id = id
        date = (value["completedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? fallback
        text = ChatMemory.redact(messages.joined(separator: "\n\n"))
    }
}
enum ChatMemory {
    static func redact(_ text: String) -> String {
        var text = text
        for pattern in [#"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"#, #"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#, #"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b"#, #"(?i)\bBearer\s+[A-Za-z0-9._~+/-]{20,}=*"#, #"(?i)(?:password|api[_-]?key|access[_-]?token|client[_-]?secret)\s*[\"']?\s*[:=]\s*[\"']?[^\s\"',;]{6,}"#,
                        #"(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
                        #"(?i)(https?://)[^/\s@]+:[^/\s@]+@"#] {
            text = text.replacingOccurrences(of: pattern, with: "[credential redacted]", options: .regularExpression)
        }
        return text
    }
    private static func path(_ value: String, local: Bool) -> String {
        var url = URL(fileURLWithPath: value).standardizedFileURL
        guard local else { return url.path }
        url = url.resolvingSymlinksInPath()
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
        let sensitive = (try? probe.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
        return sensitive ? url.path : url.path.lowercased()
    }
    static func project(for chat: ProjectChat, host: CodexHost, projects: [MemoryProject], desktop: [String: DesktopChatOwner] = [:]) -> MemoryProject? {
        let projects = projects.filter { $0.host.id == host.id }
        if host.isLocal, let owner = desktop[chat.id] {
            if case .project(let id) = owner { return projects.first { $0.id == id } }
            return nil
        }
        if let id = chat.projectID { return projects.first { $0.recordIDs.contains(id) } }
        guard !chat.cwd.isEmpty else { return nil }
        let cwd = path(chat.cwd, local: host.isLocal)
        let matches = projects.flatMap { project in project.roots.compactMap { root -> (MemoryProject, Int)? in
            let root = path(root, local: host.isLocal)
            return cwd == root || cwd.hasPrefix(root == "/" ? "/" : root + "/") ? (project, root.count) : nil
        } }.sorted { $0.1 > $1.1 }
        // A shared or ambiguous root must never mix two projects' evidence.
        if matches.count > 1, matches[0].1 == matches[1].1, matches[0].0.id != matches[1].0.id { return nil }
        return matches.first?.0
    }
}

enum DesktopChatOwner: Equatable {
    case project(String)
    case excluded
}

// Codex Desktop can store a sidebar move without changing thread/read metadata.
// Read only the assignment rows, and resolve folder identity against the live registry.
final class DesktopChatMembership {
    private struct Assignment: Decodable { let projectKind: String; let projectId: String }
    private struct DesktopProject: Decodable { let rootPaths: [String] }
    private let database: URL
    private let projects: [MemoryProject]
    private var observed: [Date?]?
    private var owners: [String: DesktopChatOwner] = [:]

    init(projects: [MemoryProject], database: URL? = nil) {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        self.database = database ?? home.appendingPathComponent(".codex-global-state.sqlite")
        self.projects = projects.filter { $0.host.isLocal }
    }

    func snapshot() throws -> [String: DesktopChatOwner] {
        let wal = URL(fileURLWithPath: database.path + "-wal")
        let stamp = [database, wal].map { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        if observed == stamp { return owners }
        let rows = try readRows()
        func decode<T: Decodable>(_ type: T.Type, key: String, fallback: T) throws -> T {
            guard let value = rows[key] else { return fallback }
            do { return try JSONDecoder().decode(type, from: value) }
            catch { throw MemoryError("Codex Desktop chat metadata changed format. Existing knowledge was kept.") }
        }
        let assignments = try decode([String: Assignment].self, key: "thread-project-assignments", fallback: [:])
        let hosts = try decode([String: String].self, key: "thread-project-membership-host-ids", fallback: [:])
        let desktopProjects = try decode([String: DesktopProject].self, key: "local-projects", fallback: [:])
        let projectless = try decode([String].self, key: "projectless-thread-ids", fallback: [])
        var keys = [String: String]()
        for project in projects { keys[ProjectCatalog.key(project)] = project.id }
        let byDesktopID = desktopProjects.compactMapValues { row -> String? in
            guard !row.rootPaths.isEmpty, row.rootPaths.allSatisfy({ $0.hasPrefix("/") }) else { return nil }
            let folder = MemoryProject(projectID: "", name: "", roots: row.rootPaths, host: .local)
            return keys[ProjectCatalog.key(folder)]
        }
        var next = [String: DesktopChatOwner]()
        for id in projectless where hosts[id] == nil || hosts[id] == CodexHost.local.id { next[id] = .excluded }
        for (id, assignment) in assignments {
            if assignment.projectKind == "local", hosts[id] == nil || hosts[id] == CodexHost.local.id,
               let project = byDesktopID[assignment.projectId] {
                next[id] = .project(project)
            } else { next[id] = .excluded }
        }
        owners = next
        observed = stamp
        return owners
    }

    private func readRows() throws -> [String: Data] {
        guard FileManager.default.fileExists(atPath: database.path) else { return [:] }
        let failure = MemoryError("Could not read Codex Desktop chat assignments. Existing knowledge was kept.")
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK, let connection else { throw failure }
        sqlite3_busy_timeout(connection, 150)
        let sql = """
            SELECT key, value FROM settings WHERE scope = 'global'
            AND key IN ('local-projects', 'thread-project-assignments', 'thread-project-membership-host-ids', 'projectless-thread-ids')
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
        defer { sqlite3_finalize(statement) }
        var result: [String: Data] = [:]
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            guard let key = sqlite3_column_text(statement, 0), let value = sqlite3_column_blob(statement, 1) else { throw failure }
            result[String(cString: key)] = Data(bytes: value, count: Int(sqlite3_column_bytes(statement, 1)))
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else { throw failure }
        return result
    }
}

extension CodexClient {
    func listKnowledgeChats(projectID: String? = nil) async throws -> [ProjectChat] {
        try await connect()
        var chats: [ProjectChat] = []
        for archived in [false, true] {
            var cursor: String?; var cursors = Set<String>()
            repeat {
                var params: [String: Any] = ["limit": 100, "archived": archived, "sortKey": "updated_at", "currentAccountOnly": true,
                    "modelProviders": [], "sourceKinds": ["cli", "vscode", "appServer", "exec", "unknown"]]
                if let projectID {
                    params["projectId"] = projectID
                    params.removeValue(forKey: "sourceKinds")
                }
                if let cursor { params["cursor"] = cursor }
                let page = try await request("thread/list", params)
                guard let rows = page["data"] as? [[String: Any]] else { throw MemoryError("Codex did not return a chat list.") }
                if projectID != nil, rows.contains(where: { ($0["status"] as? [String: Any])?["type"] as? String == "active" }) {
                    throw MemoryError("Finish active Codex chats before deleting project chats.")
                }
                chats += try rows.map { try ProjectChat($0, archived: archived) }
                let next = page["nextCursor"] as? String
                if let next, !cursors.insert(next).inserted { throw MemoryError("Codex repeated a chat-list cursor; chat sync will retry.") }
                cursor = next
            } while cursor != nil
        }
        var seen = Set<String>()
        return chats.filter { seen.insert($0.id).inserted }
    }
    func knowledgeChat(_ chat: ProjectChat) async throws -> ProjectChat {
        let response = try await request("thread/read", ["threadId": chat.id, "includeTurns": false])
        guard let value = response["thread"] as? [String: Any] else { throw MemoryError("Codex did not return chat metadata.") }
        return try ProjectChat(value, archived: chat.archived)
    }
    func latestChatTurn(_ chat: ProjectChat) async throws -> ChatTurnHead? {
        let page = try await request("thread/turns/list", [
            "threadId": chat.id, "limit": 1, "itemsView": "notLoaded", "sortDirection": "desc"
        ])
        guard let rows = page["data"] as? [[String: Any]] else { throw MemoryError("Codex did not return chat turns.") }
        return rows.first.flatMap(ChatTurnHead.init)
    }
    func chatHistory(_ chat: ProjectChat) async throws -> (turns: [CompletedChatTurn], head: ChatTurnHead?) {
        // These APIs read persisted history without resuming or subscribing.
        var turns: [CompletedChatTurn] = []; var cursor: String?; var cursors = Set<String>()
        var head: ChatTurnHead?
        repeat {
            var params: [String: Any] = ["threadId": chat.id, "limit": 10, "itemsView": "full", "sortDirection": "asc"]
            if let cursor { params["cursor"] = cursor }
            let page = try await request("thread/turns/list", params)
            guard let rows = page["data"] as? [[String: Any]] else { throw MemoryError("Codex did not return chat turns.") }
            turns += rows.compactMap { CompletedChatTurn($0, fallback: chat.updated) }
            if let last = rows.last { head = ChatTurnHead(last) }
            let next = page["nextCursor"] as? String
            if let next, !cursors.insert(next).inserted { throw MemoryError("Codex repeated a turn cursor; chat sync will retry.") }
            cursor = next
        } while cursor != nil
        return (turns, head)
    }
}

extension LibraryStore {
    @discardableResult func stageChat(_ chat: ProjectChat, turns: [CompletedChatTurn], in project: MemoryProject) throws -> Int {
        try prepare(project)
        var jobs = try allJobs(for: project)
        let removedTurns = Set(try deletedNotes(for: project).filter { $0.sourceChatID == chat.id }
            .flatMap { $0.sourceChatTurns ?? [] })
        var seen: [String: String] = [:]
        for job in jobs where job.sourceChatID == chat.id && (job.state == .complete || FileManager.default.fileExists(atPath: stageURL(job).path)) {
            for ref in job.sourceChatTurns ?? [] where seen["\(ref.turnID):\(ref.part)"] == nil { seen["\(ref.turnID):\(ref.part)"] = ref.digest }
        }
        struct Part { var text: String; var reference: ChatTurnReference; var date: Date }
        var parts: [Part] = []
        for turn in turns {
            let digest = turn.digest
            var start = turn.text.startIndex; var part = 0
            while start < turn.text.endIndex {
                let end = turn.text.index(start, offsetBy: 40_000, limitedBy: turn.text.endIndex) ?? turn.text.endIndex
                let reference = ChatTurnReference(turnID: turn.id, digest: digest, part: part)
                if seen["\(turn.id):\(part)"] != digest && !removedTurns.contains(reference) {
                    let text = "## Turn \(turn.id) · \(turn.date.ISO8601Format()) · part \(part + 1)\n\n" + String(turn.text[start..<end])
                    parts.append(Part(text: text, reference: reference, date: turn.date))
                    seen["\(turn.id):\(part)"] = digest
                }
                start = end; part += 1
            }
        }
        guard !parts.isEmpty else { return 0 }
        var batches: [[Part]] = []; var batch: [Part] = []; var size = 0
        for part in parts {
            if !batch.isEmpty && size + part.text.count > 80_000 { batches.append(batch); batch = []; size = 0 }
            batch.append(part); size += part.text.count
        }
        if !batch.isEmpty { batches.append(batch) }
        for (index, batch) in batches.enumerated() {
            var job = KnowledgeJob(title: chat.title + (batches.count > 1 ? " · \(index + 1)/\(batches.count)" : ""), kind: "Codex chat", project: project, stagedName: "source.txt")
            job.created = batch.map(\.date).max() ?? chat.updated
            job.sourceChatID = chat.id; job.sourceChatTurns = batch.map(\.reference)
            let text = "# Codex chat evidence\n\nChat: codex://threads/\(chat.id)\nTitle: \(chat.title)\nObserved: \(Date().ISO8601Format())\n\nOnly completed user messages and final assistant results are included. Tool output, reasoning, live turns, and audio are excluded. Assistant statements are evidence of what the chat reported, not proof an action happened. Check source dates and verify claims before promoting them to current status. This is a new or changed excerpt, not the whole chat. Earlier revisions remain in history. Original chat stays in Codex.\n\n" + batch.map(\.text).joined(separator: "\n\n")
            try Disk.write(text, stageURL(job)); job.originalHash = try Extraction.hash(stageURL(job))
            jobs.insert(job, at: 0)
        }
        // The durable job itself is the checkpoint: never advance a separate
        // cursor before the complete, retryable source and references are saved.
        try saveJobs(project, jobs); onQueue?()
        return batches.count
    }
    func chatReport(_ project: MemoryProject) -> String {
        (try? Disk.read(folder(project).appendingPathComponent("current/chats.md"))) ?? "Codex chat activity has not been checked yet."
    }
    func saveChatReport(_ chats: [ProjectChat], for project: MemoryProject, waiting: Set<String> = [], failures: [String] = []) throws {
        try writeChatReport(chats, for: project, waiting: waiting, failures: failures)
        try refreshContext(for: project)
        updateChatActivity(chats, for: project, failures: failures)
    }

    func saveChatReportInBackground(_ chats: [ProjectChat], for project: MemoryProject, waiting: Set<String>, failures: [String]) async throws {
        try await Task.detached(priority: .utility) {
            try self.writeChatReport(chats, for: project, waiting: waiting, failures: failures)
        }.value
        try await refreshContextInBackground(for: project)
        updateChatActivity(chats, for: project, failures: failures)
    }

    private nonisolated func writeChatReport(_ chats: [ProjectChat], for project: MemoryProject, waiting: Set<String>, failures: [String]) throws {
        let jobs = try allJobs(for: project)
        var text = "## Codex chat activity\n\nChecked: \(Date().ISO8601Format())\n\nCompleted messages feed dated knowledge notes after two quiet minutes. This activity report does not establish current facts or completed actions.\n"
        if !failures.isEmpty { text += "\nSync incomplete. Retry is automatic; existing evidence is kept.\n" + failures.map { "- " + $0 }.joined(separator: "\n") + "\n" }
        if chats.isEmpty { text += "\nNo matching Codex chats found. Chats outside this project's folders or explicit assignment are not imported.\n" }
        for chat in chats.sorted(by: { $0.updated > $1.updated }) {
            let linked = jobs.filter { $0.sourceChatID == chat.id }
            let ready = linked.filter { $0.state == .complete }.count
            let pending = linked.filter { $0.state == .pending || $0.state == .processing }.count
            let failed = linked.filter { $0.state == .failed }.count
            let title = chat.title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            let deferred = waiting.contains(chat.id) ? " · waiting for chat to settle" : ""
            text += "\n- [\(title)](codex://threads/\(chat.id))\(chat.archived ? " · archived" : "") · last activity \(chat.updated.ISO8601Format())\(deferred) · \(ready) notes ready, \(pending) pending, \(failed) need retry.\n"
        }
        try Disk.write(text, folder(project).appendingPathComponent("current/chats.md"))
    }

    private func updateChatActivity(_ chats: [ProjectChat], for project: MemoryProject, failures: [String]) {
        if failures.isEmpty { recordChatActivity(chats.filter { !$0.archived }.map(\.updated).max(), for: project) }
        if selectedID == project.id { objectWillChange.send() }
    }
}

struct ChatSyncResult: Equatable {
    var imported = 0
    var waiting = 0
}

@MainActor final class ChatSyncTiming {
    private enum Observation { case active, idle(Date) }
    private var observations: [String: Observation] = [:]

    func sawActivity(_ key: String) { observations[key] = .active }

    // Some persisted turns have no completion timestamp. Use the first observed idle scan after activity.
    func firstIdle(_ key: String, head: ChatTurnHead?, now: Date) -> Date? {
        guard head?.completedAt == nil else { observations[key] = nil; return nil }
        switch observations[key] {
        case .active:
            observations[key] = .idle(now)
            return now
        case .idle(let since):
            return since
        case nil:
            return nil
        }
    }

    func clear(_ key: String) { observations[key] = nil }
}

@MainActor enum ChatSync {
    nonisolated static let quietPeriod: TimeInterval = 120

    private static func isQuiet(_ chat: ProjectChat, turn: ChatTurnHead? = nil, observedIdle: Date? = nil, at now: Date) -> Bool {
        let activity = max(chat.updated, turn?.activity ?? .distantPast, observedIdle ?? .distantPast)
        return !chat.active && turn?.active != true && now.timeIntervalSince(activity) >= quietPeriod
    }

    private static func isBusyRead(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        if message.contains("open in another app") || message.contains("open in another session") { return true }
        guard message.contains("thread") || message.contains("turn") else { return false }
        return ["already in use", "already active", "currently active", "turn in progress", "turn is in progress",
                "has an active turn", "thread is locked", "thread is busy"].contains(where: message.contains)
    }

    // Passing an explicit project list keeps archived, disabled and overlapping
    // roots in ownership resolution, even when they are excluded from syncing.
    static func run(client: CodexClient, host: CodexHost, projects: [MemoryProject], library: LibraryStore, appDefault: Bool,
                    desktop: DesktopChatMembership? = nil, timing: ChatSyncTiming? = nil, now: Date = Date()) async throws -> ChatSyncResult {
        let enabled = try projects.filter { project in
            guard project.host.id == host.id, !project.archived else { return false }
            return try library.settings(for: project).includeCodexChats ?? appDefault
        }
        guard !enabled.isEmpty else { return ChatSyncResult() }
        var excluded = Set<String>()
        for project in projects where project.host.id == host.id {
            excluded.formUnion(try library.allJobs(for: project).compactMap(\.threadID))
            excluded.formUnion(try library.deletedNotes(for: project).compactMap(\.threadID))
        }
        let chats = try await client.listKnowledgeChats().filter { !$0.generated && !excluded.contains($0.id) }
        var matched: [String: [ProjectChat]] = [:]
        var waiting: [String: Set<String>] = [:]
        var failures: [String: [String]] = [:]
        var result = ChatSyncResult()
        var assignments = try desktop?.snapshot() ?? [:]
        for chat in chats {
            guard let project = ChatMemory.project(for: chat, host: host, projects: projects, desktop: assignments),
                  enabled.contains(where: { $0.id == project.id }) else { continue }
            func deferImport(_ current: ProjectChat) {
                matched[project.id, default: []].append(current)
                waiting[project.id, default: []].insert(current.id)
                result.waiting += 1
            }
            let key = "\(host.id):\(chat.id)"
            if chat.active { timing?.sawActivity(key) }
            guard isQuiet(chat, at: now) else { deferImport(chat); continue }
            let current: ProjectChat
            let history: (turns: [CompletedChatTurn], head: ChatTurnHead?)
            do {
                let head = try await client.latestChatTurn(chat)
                if head?.active == true { timing?.sawActivity(key); deferImport(chat); continue }
                let observedIdle = timing?.firstIdle(key, head: head, now: now)
                guard isQuiet(chat, turn: head, observedIdle: observedIdle, at: now) else { deferImport(chat); continue }
                history = try await client.chatHistory(chat)
                current = try await client.knowledgeChat(chat)
                assignments = try desktop?.snapshot() ?? [:]
                guard !current.generated,
                      ChatMemory.project(for: current, host: host, projects: projects, desktop: assignments)?.id == project.id else { continue }
                // A turn added while paginating invalidates this snapshot, even if thread metadata is unchanged.
                guard history.head == head, isQuiet(current, turn: history.head, at: now) else {
                    timing?.sawActivity(key); deferImport(current); continue
                }
                timing?.clear(key)
            } catch {
                if isBusyRead(error) { timing?.sawActivity(key); deferImport(chat); continue }
                matched[project.id, default: []].append(chat)
                failures[project.id, default: []].append("Chat \(chat.id): \(error.localizedDescription)")
                continue
            }
            matched[project.id, default: []].append(current)
            do { result.imported += try library.stageChat(current, turns: history.turns, in: project) }
            catch { failures[project.id, default: []].append("Chat \(chat.id): \(error.localizedDescription)") }
        }
        for project in enabled {
            try await library.saveChatReportInBackground(matched[project.id] ?? [], for: project, waiting: waiting[project.id] ?? [],
                                       failures: failures[project.id] ?? [])
        }
        if !failures.isEmpty { throw MemoryError("Some Codex chats could not be imported; see the project's chat activity report. Imported sources are kept for processing.") }
        return result
    }
}
