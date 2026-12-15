import Foundation

enum ProjectConversationChecks {
    @MainActor static func run(root: URL, check: (Bool, String) throws -> Void) async throws {
        let project = MemoryProject(projectID: "project", name: "Project α", roots: [root.appendingPathComponent("Project A").path], host: .local)
        let other = MemoryProject(projectID: "other", name: "Other", roots: [root.appendingPathComponent("Project B").path], host: .local)
        for item in [project, other] { try FileManager.default.createDirectory(atPath: item.root!, withIntermediateDirectories: true) }
        let library = try LibraryStore(appData: root.appendingPathComponent("app"))
        library.setProjects([project, other], preferred: project.id)
        try library.saveStatus("# Current status\n\nRecorded owner is Aya.", for: project)
        let knowledge = StructuredKnowledge(title: "Fixture source", summary: "Verified detail", highlights: [], attendees: [],
                                            decisions: [], actions: [], topics: [], openQuestions: ["Which rollout?"], currentState: "Observed state", warnings: [])
        let syntheticSecret = "ghp_" + String(repeating: "z", count: 36)
        let started = try library.addText(title: "Fixture evidence", text: "Source", in: project)
        let note = try library.commit(knowledge, job: started,
            extracted: ExtractedSource(text: String(repeating: "detail ", count: 15_000) + "\nLate evidence\n" + syntheticSecret, complete: true, notice: nil))
        _ = try library.addText(title: "Queued", text: "Unfinished task source", in: project)
        _ = try library.addText(title: "Other project only", text: "Wrong project", in: other)
        let folder = try library.knowledgeFolder(for: project)
        let inheritedID = UUID().uuidString
        try Disk.write("# Parent evidence\n\nDate: 2026-10-01T12:00:00Z\n\nParent finding",
                       folder.appendingPathComponent("inherited/history/\(inheritedID)/notes.md"))
        let saved = SavedProjectStatus(revision: try library.projectStatusEvidence(for: project).revision,
                                       generatedAt: Date(), sourceCount: 2, markdown: "# Report",
                                       handoffMarkdown: "# Handoff\n\nOverview [\(note.reference)](../history/\(note.id)/notes.md)")
        try Disk.save(saved, folder.appendingPathComponent("current/PSR.json"))
        library.select(other.id)
        let markdown = try library.handoff(for: project).markdown()
        try check(markdown.contains("Recorded owner is Aya.") && markdown.contains("Late evidence") && markdown.contains("Parent finding") &&
                  markdown.contains("Sources still processing or awaiting review (1)") && markdown.contains("Which rollout?") &&
                  markdown.contains("Overview [\(note.reference)](#history-") && !markdown.contains(syntheticSecret) &&
                  !markdown.contains("Unfinished task source") && !markdown.contains("Other project only"),
                  "Handoff embeds full project evidence and portable citations with inherited notes and credential redaction")
        let notes = library.historyURL(note).appendingPathComponent("notes.md")
        let edited = try Disk.read(notes) + "\nNew canonical edit"
        try Disk.write(edited, notes)
        let refreshed = try library.handoff(for: project).markdown()
        try check(refreshed.contains("New canonical edit") && !refreshed.contains("Overview [\(note.reference)]"),
                  "Handoff picks up canonical note edits and drops the stale overview")

        let fenced = ["Before", "````md", "```artifact:example.md", "example", "```", "````",
                      "```artifact:result.csv", "a,b", "```", "After", "```artifact:../ignored", "bad", "```"].joined(separator: "\n")
        let parsed = ProjectChatArtifact.parse(fenced)
        try check(parsed.files.map(\.name) == ["result.csv"] && parsed.files.first?.text == "a,b\n" &&
                  parsed.body.contains("After") && parsed.body.contains("example.md") && parsed.body.contains("../ignored"),
                  "Only complete artifact fences with plain filenames become downloadable files")

        let fixture = root.appendingPathComponent("mock-codex")
        let mock = #"""
        #!/usr/bin/python3
        import json,pathlib,re,sys,time
        root=pathlib.Path(__file__).parent
        turnsfile=root/'turns.json'
        def send(value): print(json.dumps(value),flush=True)
        def respond(i, result): send({'id':i,'result':result})
        def emit(method, params): send({'method':method,'params':{'threadId':'fixture-chat',**params}})
        def turns(): return json.loads(turnsfile.read_text()) if turnsfile.exists() else []
        chat={'id':'fixture-chat','projectId':'project','cwd':str(root/'Project A'),'originator':'yasinjr',
              'threadSource':'yasinjr-project-chat','preview':'First question'}
        for line in sys.stdin:
          d=json.loads(line);m=d.get('method');i=d.get('id');p=d.get('params',{})
          with (root/'operations.jsonl').open('a') as f: f.write(json.dumps(d)+'\n')
          if i is None:continue
          if m=='initialize':respond(i,{})
          elif m in ('thread/start','thread/resume','thread/read'):respond(i,{'thread':chat})
          elif m=='thread/turns/list':respond(i,{'data':turns()[-1:] if p.get('sortDirection')=='desc' else turns(),'nextCursor':None})
          elif m=='turn/start':
            names=[entry.get('name') for entry in p.get('additionalContext',{}).values()]
            if any(name is not None and not re.fullmatch(r'[a-z][a-z0-9_]{0,63}',name) for name in names):
              send({'id':i,'error':{'code':-32602,'message':'additional context name must match [a-z][a-z0-9_]{0,63}'}})
              continue
            history=turns();tid='turn-'+str(len(history)+1);question=p['input'][0]['text']
            respond(i,{'turn':{'id':tid}})
            send({'id':'request-approval','method':'item/commandExecution/requestApproval','params':{'threadId':'fixture-chat','turnId':tid}})
            emit('item/started',{'turnId':tid,'item':{'id':'message','type':'agentMessage','phase':'final_answer'}})
            emit('item/agentMessage/delta',{'turnId':tid,'itemId':'message','delta':'Answer '})
            time.sleep(.20)
            answer={'id':'message','type':'agentMessage','phase':'final_answer','text':'Answer to '+question}
            turn={'id':tid,'status':'completed','completedAt':int(time.time()),
                  'items':[{'type':'userMessage','content':p['input']},answer]}
            history.append(turn);turnsfile.write_text(json.dumps(history))
            emit('item/completed',{'turnId':tid,'item':answer})
            emit('turn/completed',{'turn':turn})
        """#
        try Disk.write(mock, fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.path)
        let desktop = DesktopChatMembership(projects: [project, other], database: root.appendingPathComponent("fixture-desktop.sqlite"))
        let session = CodexClient(host: .local, executableOverride: fixture.path)
        let metadata = CodexClient(host: .local, executableOverride: fixture.path)
        defer { session.close(); metadata.close() }
        var contextRevision = 1
        let conversation = ProjectConversation(project: project, client: session, configuration: AIConfiguration(), quietPeriod: 0.1,
            references: { _ in try library.projectConversationReferences(for: project) + "\nFixture revision \(contextRevision)" },
            ingest: { chat in try await library.ingestProjectConversation(chat, project: project, client: metadata, desktop: desktop) })
        await conversation.connect()
        try check(conversation.chat?.projectID == project.projectID && conversation.chat?.generated == false && conversation.canSend,
                  "Open Chat creates a durable project conversation eligible for normal chat sync")
        let sending = Task { await conversation.send("First question") }
        for _ in 0..<100 {
            if !conversation.streaming.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(conversation.streaming == "Answer ", "Live agent deltas stream into the conversation")
        let sent = await sending.value
        try check(sent && conversation.messages.map(\.text) == ["First question", "Answer to First question"],
                  "The saved answer follows its user message in the transcript")
        for _ in 0..<100 {
            if conversation.status == "Chat queued for project knowledge" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let firstJobs = try library.allJobs(for: project).filter { $0.sourceChatID == "fixture-chat" }
        try check(firstJobs.count == 1 && !session.isConnected && library.jobs.allSatisfy { $0.sourceChatID != "fixture-chat" },
                  "Idle chat releases its writer and queues completed knowledge in the pinned project")
        contextRevision = 2
        let sentAgain = await conversation.send("Follow-up")
        let finished = await conversation.finish()
        let chatJobs = try library.allJobs(for: project).filter { $0.sourceChatID == "fixture-chat" }
        let operations = try Disk.read(root.appendingPathComponent("operations.jsonl")).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
        }
        let opens = operations.filter { $0["method"] as? String == "thread/start" }
        let resumes = operations.filter { $0["method"] as? String == "thread/resume" }
        let turnRequests = operations.filter { $0["method"] as? String == "turn/start" }
        let references = turnRequests.compactMap { op -> String? in
            let params = op["params"] as? [String: Any]
            let context = params?["additionalContext"] as? [String: [String: String]]
            guard let evidence = context?["yasinjr-project-knowledge"], evidence["kind"] == "untrusted" else { return nil }
            return evidence["value"]
        }
        let approvals = operations.filter { $0["id"] as? String == "request-approval" }
        try check(sentAgain && finished && opens.count == 1 && resumes.count == 1 && conversation.chat?.id == "fixture-chat" &&
                  chatJobs.flatMap { $0.sourceChatTurns ?? [] }.count == 2 && chatJobs.count == 2,
                  "Follow-ups resume the same chat after idle sync and finishing imports each completed turn once")
        try check(references.count == 2 && references[0].contains("Fixture revision 1") && references[1].contains("Fixture revision 2") &&
                  references.allSatisfy { $0.contains("history/<source ID>/notes.md") } &&
                  approvals.count == 2 && approvals.allSatisfy { $0["error"] != nil },
                  "Every turn carries refreshed source references and approval requests are denied")
    }
}
