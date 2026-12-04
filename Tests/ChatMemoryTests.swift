import Foundation

@MainActor enum ChatMemoryChecks {
    static func run(root: URL, check: (Bool, String) throws -> Void) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let alpha = MemoryProject(projectID: "alpha", name: "Alpha", roots: [root.appendingPathComponent("Alpha").path], host: .local, aliasProjectIDs: ["old-alpha"])
        let beta = MemoryProject(projectID: "beta", name: "Beta", roots: [root.appendingPathComponent("Beta").path], host: .local)
        let child = MemoryProject(projectID: "child", name: "Child", roots: [root.appendingPathComponent("Alpha/Child").path], host: .local)
        let projects = [alpha, beta, child]
        let library = try LibraryStore(appData: root.appendingPathComponent("app"))
        library.setProjects(projects, preferred: beta.id)
        for p in projects { try library.prepare(p) }
        func header(_ id: String, cwd: String, projectID: String? = nil, generated: Bool = false) -> [String: Any] {
            var value: [String: Any] = ["id": id, "name": "Research \(id)", "cwd": cwd, "updatedAt": 1_700_000_000, "originator": generated ? "yasinjr" : "codex_desktop"]
            if let projectID { value["projectId"] = projectID }
            return value
        }
        let chat = try ProjectChat(header("direct-chat", cwd: alpha.root!), archived: false)
        try check(ChatMemory.project(for: chat, host: .local, projects: projects)?.id == alpha.id, "Unassigned Codex chats belong to their exact project folder")
        let explicit = try ProjectChat(header("explicit", cwd: beta.root!, projectID: "old-alpha"), archived: false)
        try check(ChatMemory.project(for: explicit, host: .local, projects: projects)?.id == alpha.id, "Explicit project assignments and aliases take precedence over folders")
        let unknown = try ProjectChat(header("unknown", cwd: alpha.root!, projectID: "elsewhere"), archived: false)
        try check(ChatMemory.project(for: unknown, host: .local, projects: projects) == nil, "An unknown explicit project cannot leak into a matching local folder")
        let nested = try ProjectChat(header("nested", cwd: child.root! + "/research"), archived: false)
        try check(ChatMemory.project(for: nested, host: .local, projects: projects)?.id == child.id, "Nested projects own their chats instead of leaking to a parent project")
        let sibling = try ProjectChat(header("sibling", cwd: alpha.root! + "-other"), archived: false)
        try check(ChatMemory.project(for: sibling, host: .local, projects: projects) == nil && ChatMemory.project(for: chat, host: CodexHost(id: "other", name: "Other", ssh: "fixture"), projects: projects) == nil, "Folder prefixes and other hosts never mix project chats")
        func turn(_ id: String, text: String, status: String = "completed") -> [String: Any] {
            ["id": id, "status": status, "completedAt": 1_700_000_001, "items": [
                ["type": "userMessage", "content": [["type": "text", "text": "Research request"], ["type": "localImage", "path": "/private/never-read.png"]]],
                ["type": "agentMessage", "phase": "commentary", "text": "COMMENTARY_SENTINEL"],
                ["type": "reasoning", "text": "REASONING_SENTINEL"],
                ["type": "commandExecution", "aggregatedOutput": "TOOL_SENTINEL"],
                ["type": "agentMessage", "phase": "final_answer", "text": text]
            ]]
        }
        let raw = turn("turn-one", text: "Verified research link https://example.invalid/source ghp_" + String(repeating: "x", count: 30))
        let first = CompletedChatTurn(raw, fallback: chat.updated)!
        try check(!first.text.contains("SENTINEL") && !first.text.contains("never-read") && first.text.contains("https://example.invalid/source"), "Chat memory keeps completed messages and source links while excluding tools, reasoning, commentary, and attachments")
        try check(!first.text.contains("ghp_") && first.text.contains("[credential redacted]"), "Recognizable credentials are removed before staging chat text")
        try check(CompletedChatTurn(turn("live", text: "unfinished", status: "inProgress"), fallback: chat.updated) == nil, "An in-progress turn cannot be imported as a completed result")
        let count = try library.stageChat(chat, turns: [first], in: alpha)
        let original = try library.allJobs(for: alpha).first!
        try check(count == 1 && library.jobs.isEmpty && original.project.id == alpha.id && original.sourceChatID == chat.id, "Chat imports stay pinned to their project even when another project is selected")
        let reopened = try LibraryStore(appData: root.appendingPathComponent("app"))
        try check(try reopened.stageChat(chat, turns: [first], in: alpha) == 0, "Durable chat checkpoints prevent duplicate imports after restart")
        let revised = CompletedChatTurn(turn("turn-one", text: "Corrected research conclusion"), fallback: chat.updated)!
        try check(try library.stageChat(chat, turns: [revised], in: alpha) == 1 && (try Disk.read(library.stageURL(original))).contains("Verified research"), "Edited turns create dated revisions and retain the earlier evidence")
        let long = CompletedChatTurn(turn("long", text: String(repeating: "😀", count: 120_001) + "TAIL_SENTINEL"), fallback: chat.updated)!
        _ = try library.stageChat(chat, turns: [long], in: alpha)
        let chunks = try library.allJobs(for: alpha).filter { $0.sourceChatTurns?.contains(where: { $0.turnID == "long" }) == true }
        let texts = try chunks.map { try Disk.read(library.stageURL($0)) }
        try check(chunks.flatMap { $0.sourceChatTurns ?? [] }.count >= 4 && texts.allSatisfy { $0.count < 85_000 } && texts.contains(where: { $0.contains("TAIL_SENTINEL") }), "Long Unicode conversations are split without silently discarding their tail")
        try check(try library.stageChat(chat, turns: [long], in: alpha) == 0, "Chunked imports are idempotent")
        let doc = StructuredKnowledge(title: "Research", summary: "Dated research finding.", highlights: [], attendees: [], decisions: [], actions: [], topics: [], openQuestions: [], currentState: "Research reported at source date.", warnings: [])
        var done = try library.commit(doc, job: original, extracted: ExtractedSource(text: first.text, complete: true, notice: nil))
        done = try library.cleanup(done)
        try check(done.sourceChatID == chat.id && (try Disk.read(library.historyURL(done).appendingPathComponent("notes.md"))).contains("codex://threads/direct-chat") && FileManager.default.fileExists(atPath: library.historyURL(done).appendingPathComponent("evidence.md").path), "Saved chat notes preserve original-chat provenance and dated evidence after staging cleanup")

        // Isolated protocol fixture: no real Codex session, chat or model call.
        var childSettings = ProjectSettings(); childSettings.includeCodexChats = false
        try library.saveSettings(childSettings, for: child)
        var generatedJob = try library.addText(title: "Fixture normalization", text: "fixture", in: alpha)
        generatedJob.threadID = "known-processor"; try library.update(generatedJob)
        let headers = [header("rpc-chat", cwd: alpha.root!), header("generated", cwd: alpha.root!, generated: true), header("known-processor", cwd: alpha.root!), header("foreign", cwd: beta.root! + "-outside"), header("disabled-child", cwd: child.root!), header("wrong-assignment", cwd: alpha.root!, projectID: "unknown")]
        try JSONSerialization.data(withJSONObject: headers).write(to: root.appendingPathComponent("headers.json"))
        try JSONSerialization.data(withJSONObject: ["rpc-chat": [turn("rpc-one", text: "First finding"), turn("rpc-two", text: "Second finding")], "archived-chat": [turn("old-one", text: "Historical finding")]]).write(to: root.appendingPathComponent("turns.json"))
        let archived = header("archived-chat", cwd: alpha.root!)
        try JSONSerialization.data(withJSONObject: archived).write(to: root.appendingPathComponent("archived.json"))
        let script = #"""
        #!/usr/bin/python3
        import json,sys,pathlib
        root=pathlib.Path(__file__).parent
        def send(x):print(json.dumps(x),flush=True)
        for line in sys.stdin:
          d=json.loads(line);i=d.get('id');m=d.get('method');p=d.get('params',{})
          if i is None:continue
          with (root/'chat-operations.jsonl').open('a') as f:f.write(json.dumps({'method':m,'params':p})+'\n')
          headers=json.loads((root/'headers.json').read_text()); archived=json.loads((root/'archived.json').read_text())
          if m=='initialize':r={}
          elif m=='thread/list':
            if p.get('archived'):r={'data':[archived],'nextCursor':None}
            elif p.get('cursor'):r={'data':headers[2:],'nextCursor':None}
            else:r={'data':headers[:2],'nextCursor':'second'}
          elif m=='thread/read':
            current=dict(next(x for x in headers+[archived] if x['id']==p['threadId']))
            if (root/'move-one').exists() and p['threadId']=='rpc-chat':current['cwd']=str(root/'Beta')
            r={'thread':current}
          elif m=='thread/turns/list':
            if (root/'fail-one').exists() and p['threadId']=='rpc-chat':
              send({'id':i,'error':{'code':-32000,'message':'Fixture unavailable'}});continue
            if (root/'busy-one').exists() and p['threadId']=='rpc-chat':
              send({'id':i,'error':{'code':-32000,'message':'Thread is already open in another app'}});continue
            turns=json.loads((root/'turns.json').read_text()).get(p['threadId'],[])
            if p.get('sortDirection')=='desc':
              r={'data':turns[-1:],'nextCursor':None}
            else:
              if (root/'race-one').exists() and p['threadId']=='rpc-chat':
                turns.append({'id':'new-during-read','status':'inProgress','items':[]})
              if not p.get('cursor') and len(turns)>1:r={'data':turns[:1],'nextCursor':'more'}
              else:r={'data':turns[1:] if p.get('cursor') else turns,'nextCursor':None}
          else:
            send({'id':i,'error':{'code':-32601,'message':'Forbidden mutating method'}});continue
          send({'id':i,'result':r})
        """#
        let mock = root.appendingPathComponent("chat-codex")
        try Disk.write(script, mock); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)
        let client = CodexClient(host: .local, executableOverride: mock.path); defer { client.close() }
        let beforeStatus = library.status(alpha)
        let imported = try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true).imported
        let after = try library.allJobs(for: alpha)
        try check(imported == 2 && after.contains(where: { $0.sourceChatID == "rpc-chat" }) && after.contains(where: { $0.sourceChatID == "archived-chat" }), "Chat and turn pagination includes current and archived research")
        try check(!after.contains(where: { ["generated", "known-processor", "foreign", "disabled-child", "wrong-assignment"].contains($0.sourceChatID ?? "") }), "Generated chats, disabled nested projects, and unrelated assignments are excluded without feedback loops")
        try check(try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true).imported == 0, "Polling unchanged chats does not queue duplicate AI notes")
        try check(library.status(alpha) == beforeStatus && library.chatReport(alpha).contains("archived-chat") && (try Disk.read(library.folder(alpha).appendingPathComponent("current/CONTEXT.md"))).contains("Codex chat activity"), "Chat activity joins shared context without rewriting curated current status")
        var turns = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("turns.json"))) as! [String: [[String: Any]]]
        turns["rpc-chat"]!.append(turn("rpc-three", text: "A completed follow-up"))
        try JSONSerialization.data(withJSONObject: turns).write(to: root.appendingPathComponent("turns.json"))
        try check(try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true).imported == 1, "Newly completed turns are detected even when thread metadata time does not change")
        turns["rpc-chat"]!.append(turn("rpc-four", text: "Moved-chat finding"))
        try JSONSerialization.data(withJSONObject: turns).write(to: root.appendingPathComponent("turns.json"))
        try Disk.write("move", root.appendingPathComponent("move-one"))
        try check(try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true).imported == 0, "A chat moved during sync is not imported into its former project")
        try FileManager.default.removeItem(at: root.appendingPathComponent("move-one"))
        try check(try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: false).imported == 0, "The app chat-knowledge switch disables inherited project imports")
        var override = try library.settings(for: alpha); override.includeCodexChats = true; try library.saveSettings(override, for: alpha)
        try check(try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: false).imported == 1, "A project override enables chat knowledge and a skipped turn remains recoverable")
        try Disk.write("fail", root.appendingPathComponent("fail-one"))
        var failed = false
        do { _ = try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true).imported } catch { failed = true }
        try check(failed && library.chatReport(alpha).contains("Sync incomplete") && (try library.allJobs(for: alpha)).count >= after.count, "A read failure preserves existing jobs and reports incomplete chat sync")
        try FileManager.default.removeItem(at: root.appendingPathComponent("fail-one"))

        let turnsFile = root.appendingPathComponent("turns.json")
        let headersFile = root.appendingPathComponent("headers.json")
        let firstReplyAt = 1_700_000_600
        let timing = ChatSyncTiming()
        func scan(at unixTime: Int) async throws -> ChatSyncResult {
            try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true,
                                   timing: timing, now: Date(timeIntervalSince1970: TimeInterval(unixTime)))
        }
        var activeHeaders = headers
        activeHeaders[0]["status"] = ["type": "active"]
        try JSONSerialization.data(withJSONObject: activeHeaders).write(to: headersFile)
        try check(try await scan(at: firstReplyAt) == ChatSyncResult(imported: 0, waiting: 1),
                  "A chat is deferred when the thread list reports it as active")
        try JSONSerialization.data(withJSONObject: headers).write(to: headersFile)
        turns["rpc-chat"]!.append(turn("reply-one", text: "Still writing", status: "inProgress"))
        try JSONSerialization.data(withJSONObject: turns).write(to: turnsFile)
        let liveScan = try await scan(at: firstReplyAt)
        try check(liveScan == ChatSyncResult(imported: 0, waiting: 1) &&
                  library.chatReport(alpha).contains("waiting for chat to settle") &&
                  !library.chatReport(alpha).contains("Sync incomplete"),
                  "An active newest turn waits even when another app's thread status is unavailable")
        var reply = turn("reply-one", text: "First completed reply")
        reply["completedAt"] = firstReplyAt
        turns["rpc-chat"]![turns["rpc-chat"]!.count - 1] = reply
        try JSONSerialization.data(withJSONObject: turns).write(to: turnsFile)
        try check(try await scan(at: firstReplyAt + 119) == ChatSyncResult(imported: 0, waiting: 1),
                  "A completion timestamp starts the quiet window even with stale thread metadata")
        var followUp = turn("reply-two", text: "Follow-up reply")
        followUp["completedAt"] = firstReplyAt + 90
        turns["rpc-chat"]!.append(followUp)
        try JSONSerialization.data(withJSONObject: turns).write(to: turnsFile)
        try check(try await scan(at: firstReplyAt + 120) == ChatSyncResult(imported: 0, waiting: 1),
                  "A follow-up reply restarts the quiet window")
        try Disk.write("race", root.appendingPathComponent("race-one"))
        try check(try await scan(at: firstReplyAt + 210) == ChatSyncResult(imported: 0, waiting: 1),
                  "A new turn during pagination invalidates the snapshot")
        try FileManager.default.removeItem(at: root.appendingPathComponent("race-one"))
        try Disk.write("busy", root.appendingPathComponent("busy-one"))
        try check(try await scan(at: firstReplyAt + 210) == ChatSyncResult(imported: 0, waiting: 1),
                  "A chat open in another app is deferred without failing the import")
        try FileManager.default.removeItem(at: root.appendingPathComponent("busy-one"))
        let settled = try await scan(at: firstReplyAt + 210)
        let batched = try library.allJobs(for: alpha).filter { $0.sourceChatTurns?.contains { $0.turnID == "reply-one" } == true }
        try check(settled == ChatSyncResult(imported: 1, waiting: 0) && batched.count == 1 &&
                  Set(batched[0].sourceChatTurns?.map(\.turnID) ?? []) == ["reply-one", "reply-two"],
                  "After two quiet minutes related replies are imported in a single batch")
        var undated = turn("undated", text: "Working", status: "inProgress")
        undated.removeValue(forKey: "completedAt")
        turns["rpc-chat"]!.append(undated)
        try JSONSerialization.data(withJSONObject: turns).write(to: turnsFile)
        _ = try await scan(at: firstReplyAt + 300)
        undated["status"] = "completed"
        turns["rpc-chat"]![turns["rpc-chat"]!.count - 1] = undated
        try JSONSerialization.data(withJSONObject: turns).write(to: turnsFile)
        let firstIdle = try await scan(at: firstReplyAt + 360)
        let beforeQuiet = try await scan(at: firstReplyAt + 479)
        try check([firstIdle, beforeQuiet].allSatisfy { $0 == ChatSyncResult(imported: 0, waiting: 1) },
                  "An observed active turn without a completion timestamp waits from the first idle check")
        try check(try await scan(at: firstReplyAt + 480) == ChatSyncResult(imported: 1, waiting: 0),
                  "A quiet chat with an undated turn can still be imported")

        let recovery = MemoryProject(projectID: "recovery", name: "Recovery",
                                     roots: [root.appendingPathComponent("Recovery").path], host: .local)
        _ = try library.stageChat(chat, turns: [first], in: recovery)
        _ = try library.stageChat(chat, turns: [revised], in: recovery)
        var interrupted = try library.allJobs(for: recovery)
        interrupted[0].state = .processing
        interrupted[0].threadID = "processing-copy"
        interrupted[0].turnID = "processing-turn"
        interrupted[1].state = .failed
        interrupted[1].error = "The app ended before this job completed. Retry to recover its saved chat or process the remaining source."
        try library.saveJobs(recovery, interrupted)
        let restarted = try LibraryStore(appData: library.appData)
        try restarted.recoverInterruptedJobs(for: recovery)
        let recovered = try restarted.allJobs(for: recovery)
        try check(recovered.count == 2 && recovered.allSatisfy { $0.state == .pending && $0.error == nil &&
                  FileManager.default.fileExists(atPath: restarted.stageURL($0).path) } &&
                  recovered[0].threadID == "processing-copy" && recovered[0].turnID == "processing-turn",
                  "Interrupted chat jobs return to the queue with their staged sources and processing IDs")

        let desktopOnly = header("desktop-moved", cwd: root.appendingPathComponent("Old working folder").path)
        let otherHost = header("other-host", cwd: beta.root!)
        try JSONSerialization.data(withJSONObject: headers + [desktopOnly, otherHost]).write(to: root.appendingPathComponent("headers.json"))
        turns["desktop-moved"] = [turn("moved-one", text: "Research moved in Codex Desktop")]
        turns["other-host"] = [turn("remote-one", text: "Different host")]
        try JSONSerialization.data(withJSONObject: turns).write(to: root.appendingPathComponent("turns.json"))
        let desktopDB = root.appendingPathComponent("desktop-membership.sqlite")
        func sqlite(_ sql: String) async throws {
            let output = try await Commands.run("/usr/bin/sqlite3", [desktopDB.path], input: Data(sql.utf8))
            guard output.status == 0 else { throw MemoryError(output.text) }
        }
        func valueSQL(_ value: Any) throws -> String {
            "'" + String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
                .replacingOccurrences(of: "'", with: "''") + "'"
        }
        let projectValue = try valueSQL(["desktop-beta": ["name": "Different sidebar name", "rootPaths": beta.roots]])
        let assigned = try valueSQL([
            "desktop-moved": ["projectKind": "local", "projectId": "desktop-beta"],
            "other-host": ["projectKind": "local", "projectId": "desktop-beta"]
        ])
        let hostValue = try valueSQL(["desktop-moved": "local", "other-host": "a-remote-host"])
        try await sqlite("""
            CREATE TABLE settings (scope TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (scope,key));
            INSERT INTO settings VALUES
              ('global','local-projects',\(projectValue)),
              ('global','thread-project-assignments',\(assigned)),
              ('global','thread-project-membership-host-ids',\(hostValue));
            """)
        let desktop = DesktopChatMembership(projects: projects, database: desktopDB)
        var manual = try library.addText(title: "Manual note in flight", text: "Keep this job unchanged", in: beta)
        manual.state = .processing; try library.update(manual)
        let moved = try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true, desktop: desktop).imported
        let destination = try library.allJobs(for: beta)
        try check(moved == 1 && destination.contains(where: { $0.sourceChatID == "desktop-moved" && $0.project.id == beta.id }) &&
                  !destination.contains(where: { $0.sourceChatID == "other-host" }),
                  "Desktop-only project moves import into the new folder despite the chat's old working directory and different project IDs")
        try check(destination.contains(where: { $0.id == manual.id && $0.state == .processing }) &&
                  library.chatReport(beta).contains("codex://threads/desktop-moved") && !library.chatReport(alpha).contains("desktop-moved"),
                  "The moved chat appears in the destination report while a running note stays intact")
        let repeatSync = try await ChatSync.run(client: client, host: .local, projects: projects, library: library, appDefault: true, desktop: desktop).imported
        try check(repeatSync == 0, "Moved chats are not restaged on repeated polling")
        try await sqlite("INSERT INTO settings VALUES ('global','projectless-thread-ids','[\"desktop-moved\"]'); DELETE FROM settings WHERE key='thread-project-assignments';")
        let changedOwners = try desktop.snapshot()
        try check(changedOwners["desktop-moved"] == .excluded, "Desktop membership snapshots refresh after a chat is moved out")
        let operations = try Disk.read(root.appendingPathComponent("chat-operations.jsonl")).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        try check(operations.allSatisfy { ["initialize", "thread/list", "thread/read", "thread/turns/list"].contains($0["method"] as? String ?? "") }, "Chat synchronization never resumes, locks, changes, or deletes original chats")
        let deletion = MemoryProject(projectID: "deletion", name: "Deletion",
                                     roots: [root.appendingPathComponent("Deletion").path], host: .local)
        _ = try library.stageChat(chat, turns: [first], in: deletion)
        var noteToDelete = try library.allJobs(for: deletion)[0]
        noteToDelete.threadID = "generated-note-chat"
        var deleted = try library.commit(doc, job: noteToDelete, extracted: ExtractedSource(text: first.text, complete: true, notice: nil))
        deleted = try library.cleanup(deleted)
        let statusEvidence = try library.projectStatusEvidence(for: deletion)
        let status = ProjectStatusReport(standing: [.init(text: "Fixture report", sources: [deleted.reference])], completed: [], blocked: [], next: [])
        try library.saveProjectStatus(status, evidence: statusEvidence, for: deletion)
        let projectStorage = library.folder(deletion).resolvingSymlinksInPath().standardizedFileURL
        let expectedHistory = library.historyURL(deleted).resolvingSymlinksInPath().standardizedFileURL
        var trash: [URL] = []
        func trashFixture(_ file: URL) throws {
            guard file.standardizedFileURL.path.hasPrefix(projectStorage.path + "/") else {
                throw MemoryError("Deletion attempted to touch a source outside the fixture")
            }
            trash.append(file)
            try FileManager.default.removeItem(at: file)
        }
        try library.deleteNote(deleted, trash: trashFixture)
        let afterDeletion = try library.allJobs(for: deletion)
        let afterContext = try Disk.read(library.folder(deletion).appendingPathComponent("current/CONTEXT.md"))
        let receipts = try library.deletedNotes(for: deletion)
        try check(afterDeletion.isEmpty && trash.count == 1 && trash[0].standardizedFileURL.path == expectedHistory.path &&
                  !afterContext.contains(deleted.reference) && library.savedProjectStatus(for: deletion) == nil &&
                  !library.activity.timeline.contains { $0.destination == .note(deleted.id) },
                  "Deleting a completed note removes its history folder, citations, report, and notifications")
        try check(receipts.count == 1 && receipts[0].title.isEmpty && receipts[0].sourceChatID == chat.id &&
                  receipts[0].threadID == "generated-note-chat",
                  "Deleted notes retain only the checkpoints needed to avoid reimporting chat evidence")
        let deletionRestart = try LibraryStore(appData: library.appData)
        let unchanged = try deletionRestart.stageChat(chat, turns: [first], in: deletion)
        let changed = try deletionRestart.stageChat(chat, turns: [revised], in: deletion)
        try check(unchanged == 0 && changed == 1 && deletionRestart.deletedNotes(for: deletion).count == 1,
                  "Deleting a chat note suppresses the same excerpt across restart and allows revised evidence")

        let originalFile = root.appendingPathComponent("original-file.txt")
        try Disk.write("Original fixture", originalFile)
        let pending = try library.stageFile(originalFile, in: deletion)
        try library.deleteNote(pending, trash: trashFixture)
        try check(FileManager.default.fileExists(atPath: originalFile.path) &&
                  !FileManager.default.fileExists(atPath: library.stageURL(pending).path),
                  "Deleting a queued document moves only its staged copy")
        var busyNote = try library.addText(title: "Busy fixture", text: "Fixture", in: deletion)
        busyNote.state = .processing
        try library.update(busyNote)
        var blockedDeletion = false
        do { try library.deleteNote(busyNote, trash: trashFixture) }
        catch { blockedDeletion = true }
        try check(blockedDeletion && FileManager.default.fileExists(atPath: library.stageURL(busyNote).path),
                  "A note being processed cannot be deleted until the job finishes")

        let app = try Disk.decoder.decode(AppSettings.self, from: Data("{}".utf8))
        let oldProject = try Disk.decoder.decode(ProjectSettings.self, from: Data("{}".utf8))
        try check(app.includeCodexChats && oldProject.includeCodexChats == nil, "Older settings inherit the app chat-knowledge default")
    }
}
