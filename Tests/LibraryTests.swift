import Foundation
import AppKit

@main struct YasinJrTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var count = 0
        func check(_ condition: Bool, _ text: String) throws {
            guard condition else { throw MemoryError("FAIL: " + text) }; count += 1; print("PASS: " + text)
        }
        if CommandLine.arguments.contains("--project-conversation-only") {
            try await ProjectConversationChecks.run(root: root, check: check)
            print("\(count) project knowledge checks passed"); return
        }
        try CaptureRegression.timing(check: check)
        if CommandLine.arguments.contains("--audio-only") {
            try await CaptureRegression.engine(check: check)
            print("\(count) audio checks passed"); return
        }
        let reader = CodexJSONLines()
        var fragmentCount = reader.decode(Data("{\"result\":\"".utf8)).count
        let chunk = Data(repeating: 97, count: 4096)
        for _ in 0..<2048 { fragmentCount += reader.decode(chunk).count }
        let replies = reader.decode(Data("\"}\ninvalid response\n{\"id\":2}\n".utf8))
        try check(fragmentCount == 0 && replies.count == 2 && (replies[0]["result"] as? String)?.utf8.count == 8_388_608 &&
                  replies[1]["id"] as? Int == 2, "Codex framing preserves a large fragmented reply and the following valid message")
        let suggestions = LiveCallSuggestions()
        let defaultSettings = try Disk.decoder.decode(AppSettings.self, from: Data("{}".utf8))
        try check(!defaultSettings.liveCallSuggestions && !AppSettings().liveCallSuggestions &&
                  !defaultSettings.relatedProjectCallSuggestions && !AppSettings().relatedProjectCallSuggestions,
                  "Live call suggestions and cross-project retrieval default off for new and existing settings")
        var calls = 0
        suggestions.begin { context in
            calls += 1
            guard context.trigger.line.text.contains("deployment") else { return nil }
            return CallSuggestion(kind: .ask, text: "Which deployment is approved?", source: "STATUS")
        }
        suggestions.receive(.init(seconds: 0, channel: "Call", text: "Good morning, everyone."))
        suggestions.receive(.init(seconds: 27, channel: "Call", text: "Which deployment has sign-off?"))
        for _ in 0..<30 where !suggestions.visible { try await Task.sleep(for: .milliseconds(100)) }
        try check(calls == 1 && suggestions.visible && suggestions.current?.source == "STATUS",
                  "A live speech cue produces one grounded card after the debounce")
        if let suggestion = suggestions.current {
            let recording = RecordingController()
            recording.state = .recording
            recording.setKept(suggestion, keep: true)
            try check(recording.keptSuggestions == [suggestion], "Keep adds the suggestion to the capture’s saved selection")
            recording.setKept(suggestion, keep: false)
            try check(recording.keptSuggestions.isEmpty, "Undo removes a kept suggestion")
        }
        suggestions.end()
        try check(!suggestions.visible && suggestions.history.isEmpty, "Closing capture clears the in-memory suggestion session")
        try await CallSuggestionReplay.run(at: root.appendingPathComponent("call-replay"), check: check)
        try await ProjectConversationChecks.run(root: root.appendingPathComponent("project-conversation-fixtures"), check: check)
        func project(_ id: String) -> MemoryProject {
            MemoryProject(projectID: id, name: id, roots: [root.appendingPathComponent(id).path], host: .local)
        }
        let alpha = project("Alpha Türkçe"), beta = project("Beta")
        for p in [alpha, beta] { try FileManager.default.createDirectory(atPath: p.root!, withIntermediateDirectories: true) }
        let library = try LibraryStore(appData: root.appendingPathComponent("app-data"))
        library.setProjects([alpha, beta], preferred: alpha.id)
        let movable = try library.addText(title: "Move fixture", text: "Move evidence", in: alpha)
        try library.pauseQueuedNote(movable)
        let pausedClaim = try library.claimQueuedNote(movable.id, in: alpha, autoProcess: true, manualIDs: [movable.id])
        try check(pausedClaim == nil, "A stopped pending note cannot be claimed even during automatic processing")
        try await library.moveNote(movable, to: beta)
        let moved = try library.allJobs(for: beta).first { $0.id == movable.id }
        try check(try library.allJobs(for: alpha).isEmpty && moved?.state == .paused &&
                  moved.map { library.read($0) } == "Move evidence", "Moving a stopped note keeps its ID, pause state, and source bytes")
        if let moved {
            let restart = try LibraryStore(appData: library.appData)
            try restart.recoverInterruptedJobs(for: beta)
            let claim = try restart.claimQueuedNote(moved.id, in: beta, autoProcess: true, manualIDs: [])
            try check(claim == nil, "A stopped note remains stopped after reopening the library")
            try restart.retry(moved)
            let resumed = try restart.claimQueuedNote(moved.id, in: beta, autoProcess: true, manualIDs: [])
            try check(resumed?.project.id == beta.id, "Resuming the moved note claims it in the destination project")
            if var resumed {
                resumed.state = .paused
                try restart.update(resumed)
                try restart.deleteNote(resumed) { try FileManager.default.removeItem(at: $0) }
            }
        }
        let note = try library.addText(title: "Decision 🌱", text: "Çağrı confirmed a Friday launch.")
        try check(library.read(note).contains("Çağrı"), "Unicode evidence survives staging")
        try check(library.stageURL(note).path.contains("Alpha Türkçe/.yasinjr/tmp/"), "Temporary source lives under its Codex project")
        library.select(beta.id)
        try library.replaceText(note, text: "Pinned to Alpha", in: alpha)
        try check((try? Disk.read(library.stageURL(note))) == "Pinned to Alpha" && library.jobs.isEmpty, "Pinned writes cannot leak across project selections")
        library.select(alpha.id)
        var settings = library.projectSettings; settings.removeImportedOriginals = false
        try library.saveSettings(settings, for: alpha)
        var job = note; job.threadID = "fixture-chat"
        let document = StructuredKnowledge(title: "Launch decision", summary: "Friday launch confirmed.", highlights: ["Friday target"], attendees: [Attendee(name: "Çağrı", role: "Unknown", evidence: "Source names Çağrı")], decisions: [Decision(text: "Launch Friday", evidence: "Source sentence 1")], actions: [], topics: [], openQuestions: [], currentState: "Confirmed Friday launch as of this note.", warnings: [])
        job = try library.commit(document, job: job, extracted: ExtractedSource(text: "Pinned to Alpha", complete: true, notice: nil))
        try check(FileManager.default.fileExists(atPath: library.stageURL(job).path), "Saving notes precedes source cleanup")
        job = try library.cleanup(job)
        try check(!FileManager.default.fileExists(atPath: library.stageURL(job).path), "Verified success removes the temporary source")
        try check(library.read(job).contains("| Name | Role | Evidence |"), "Standardized notes contain an attendee table")
        let saved = try Disk.load(StructuredKnowledge.self, library.historyURL(job).appendingPathComponent("knowledge.json"))
        try check(saved == document, "Structured JSON round trip preserves all knowledge fields")
        try check(FileManager.default.fileExists(atPath: library.historyURL(job).appendingPathComponent("evidence.md").path), "Imported note evidence is retained in standardized history")
        let transcript = try library.addText(title: "Call", text: "[00:01] You: Hello", kind: "Transcript")
        try library.finishRecording(transcript.id, in: alpha, error: nil)
        var transcriptDone = try library.commit(document, job: transcript, extracted: ExtractedSource(text: "Hello", complete: true, notice: nil))
        transcriptDone = try library.cleanup(transcriptDone)
        try check(!FileManager.default.fileExists(atPath: library.historyURL(transcriptDone).appendingPathComponent("evidence.md").path) && !FileManager.default.fileExists(atPath: library.stageURL(transcriptDone).path), "Raw transcript is removed, with no duplicate raw transcript in history")
        let failed = try library.addText(title: "Will fail", text: "Important source")
        var invalid = document; invalid.summary = ""
        var rejectedInvalid = false
        do { _ = try library.commit(invalid, job: failed, extracted: ExtractedSource(text: "Important source", complete: true, notice: nil)) } catch { rejectedInvalid = true }
        try check(rejectedInvalid, "Incomplete structured output is rejected")
        try check(FileManager.default.fileExists(atPath: library.stageURL(failed).path), "Invalid model output cannot remove source evidence")
        let readback = try LibraryStore(appData: library.appData); readback.setProjects([alpha, beta], preferred: alpha.id)
        try check(readback.jobs.count == 3, "Job queue and saved history reopen after restart")
        let source = root.appendingPathComponent("input.txt"); try Disk.write("Version 1", source)
        var imported = try library.stageFile(source, in: alpha)
        imported = try library.commit(document, job: imported, extracted: ExtractedSource(text: "Version 1", complete: true, notice: nil))
        try Disk.write("Version 2", source)
        settings.removeImportedOriginals = true; try library.saveSettings(settings, for: alpha)
        imported = try library.cleanup(imported)
        try check((try? Disk.read(source)) == "Version 2" && imported.error?.contains("changed") == true, "Changed originals are never removed using an older snapshot")
        let same1 = try library.stageFile(source, in: alpha), same2 = try library.stageFile(source, in: alpha)
        try check(library.stageURL(same1) != library.stageURL(same2), "Duplicate filenames have independent staging paths")
        var incomplete = same1; incomplete.extractionComplete = false; incomplete.extractionNotice = "Diagram needs review"
        incomplete = try library.commit(document, job: incomplete, extracted: ExtractedSource(text: "OCR", complete: false, notice: "Diagram needs review"))
        incomplete = try library.cleanup(incomplete)
        try check(FileManager.default.fileExists(atPath: library.stageURL(incomplete).path), "Incomplete extraction retains the original for review")
        let context = try Disk.read(library.folder(alpha).appendingPathComponent("current/CONTEXT.md"))
        try check(context.contains("Launch decision") && context.contains("history/") && context.contains("dated view"), "Current context references dated history and states its limits")
        try library.saveStatus("# Status\nOwner: Çağrı", for: alpha)
        try library.saveStatus("# Status\nOwner: Yasin", for: alpha)
        let history = try FileManager.default.contentsOfDirectory(atPath: library.folder(alpha).appendingPathComponent("sync-history").path)
        try check(history.filter { $0.hasPrefix("status-") }.count == 2, "Editing current status preserves previous versions")
        try library.forkKnowledge(from: alpha, to: beta, branch: "feature/search")
        let betaSettings = try library.settings(for: beta)
        try check(betaSettings.inheritedFrom == alpha.id && FileManager.default.fileExists(atPath: library.folder(beta).appendingPathComponent("inherited/history").path), "Project split creates an independent dated knowledge snapshot")
        try library.installInstructions(for: alpha)
        try library.installInstructions(for: alpha)
        let instructions = try Disk.read(URL(fileURLWithPath: alpha.root!).appendingPathComponent("AGENTS.md"))
        try check(instructions.components(separatedBy: "<!-- YasinJr knowledge -->").count == 2, "Installing knowledge instructions is idempotent")
        let unrecognized = root.appendingPathComponent("binary.bin"); try Data([0, 1, 2, 3]).write(to: unrecognized)
        var rejectedBinary = false
        do { _ = try await Extraction.extract(unrecognized) } catch { rejectedBinary = true }
        try check(rejectedBinary, "Unsupported binary extraction fails explicitly")
        try check(FileManager.default.fileExists(atPath: unrecognized.path), "Unsupported binary sources remain intact")
        let fileTypes: [(String, ImportedFileKind)] = [
            ("scan.PNG", .image), ("diagram.svg", .image), ("reader.pdf", .pdf), ("letter.docx", .word),
            ("deck.pptx", .slides), ("sheet.xlsx", .spreadsheet), ("cells.ipynb", .notebook), ("script.py", .code),
            ("guide.md", .markdown), ("readme.txt", .text), ("voice.mp3", .audio), ("demo.mp4", .video),
            ("bundle.zip", .archive), ("unknown.yasinjrfixture", .file)
        ]
        try check(fileTypes.allSatisfy { ImportedFileKind(path: "/fixture/" + $0.0) == $0.1 } &&
                  Set(fileTypes.map { $0.1.icon }).count == Set(fileTypes.map { $0.1 }).count,
                  "Imported file families use distinct icons across supported formats")
        let pathFixture = root.appendingPathComponent("Source [archived].txt")
        try Disk.write("Path evidence", pathFixture)
        var withPath = try library.stageFile(pathFixture, in: beta)
        withPath = try library.commit(document, job: withPath, extracted: ExtractedSource(text: "Path evidence", complete: true, notice: nil))
        withPath = try library.cleanup(withPath)
        if FileManager.default.fileExists(atPath: pathFixture.path) { try FileManager.default.removeItem(at: pathFixture) }
        let storedPath = try library.allJobs(for: beta).first { $0.id == withPath.id }!
        let noteWithPath = library.read(storedPath)
        try check(storedPath.originalPath == pathFixture.path && !FileManager.default.fileExists(atPath: pathFixture.path) &&
                  noteWithPath.contains("## Company context") && noteWithPath.contains("- Original file · ") &&
                  noteWithPath.contains(#"Source \[archived\].txt"#) &&
                  storedPath.includingOriginalFile(in: noteWithPath) == noteWithPath,
                  "The saved note retains the full original path under Company context after the file is removed")
        let repoService = RepositoryService(library: library)
        var rejectedCredential = false
        do { try repoService.validate(RepositoryConfig(name: "Bad", location: "https://token:secret@github.com/org/repo")) } catch { rejectedCredential = true }
        try check(rejectedCredential, "Repository configuration rejects credentials embedded in URLs")
        let httpsRepo = RepositoryConfig(name: "HTTPS", location: "https://github.com/example/repo.git")
        let sshRepo = RepositoryConfig(name: "SSH", location: "ssh://git@github.com/example/repo.git")
        let homeRepo = RepositoryConfig(name: "Home", location: "~/repos/example")
        try repoService.validate(httpsRepo)
        try repoService.validate(sshRepo)
        try repoService.validate(homeRepo)
        try check(httpsRepo.sourceLocation == httpsRepo.location && sshRepo.sourceLocation == sshRepo.location
                  && homeRepo.sourceLocation == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("repos/example").path,
                  "Git URL validation preserves remote slashes and still expands local home paths")
        let imageURL = root.appendingPathComponent("ocr.png")
        let image = NSImage(size: NSSize(width: 1200, height: 240), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill()
            ("PROJECT APOLLO LAUNCH FRIDAY" as NSString).draw(at: NSPoint(x: 40, y: 90), withAttributes: [.font: NSFont.systemFont(ofSize: 52), .foregroundColor: NSColor.black]); return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!; try rep.representation(using: .png, properties: [:])!.write(to: imageURL)
        let thumbnail = Extraction.previewImage(imageURL)
        try check(thumbnail?.width == 1200 && thumbnail?.height == 240, "PNG preview decodes pixels for inline rendering")
        let ocr = try await Extraction.extract(imageURL)
        try check(ocr.text.contains("APOLLO") && ocr.images == [imageURL.path], "On-device image OCR preserves words and supplies the image for visual interpretation")
        let incoming = root.appendingPathComponent("incoming")
        let archive = incoming.appendingPathComponent("nested/data.zip")
        let notebook = incoming.appendingPathComponent("analysis.ipynb")
        try Disk.write("ZIP fixture", archive)
        try Disk.write(#"{"cells":[{"cell_type":"code","source":["print(1)"],"outputs":[{"text":["1"],"data":{"image/png":"omit"}}]}]}"#, notebook)
        try Disk.write("Ignore hidden files", incoming.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(at: incoming.appendingPathComponent("external"), withDestinationURL: unrecognized)
        let staged = try await library.stageSelection([incoming], in: beta)
        let imports = try library.allJobs(for: beta).filter { $0.keepOriginal == true }
        try check(staged.count == 2 && staged.issues.isEmpty && imports.allSatisfy { $0.keepOriginal == true } &&
                  imports.contains { $0.title == "incoming/nested/data.zip" }, "Folder import includes nested files, skips hidden files and links, and keeps originals")
        guard let archivedFile = imports.first(where: { $0.title.hasSuffix("data.zip") }) else { throw MemoryError("Missing ZIP fixture.") }
        let paused = try library.claimQueuedNote(archivedFile.id, in: beta, autoProcess: false, manualIDs: [])
        let claimed = try library.claimQueuedNote(archivedFile.id, in: beta, autoProcess: false, manualIDs: [archivedFile.id])
        let duplicate = try library.claimQueuedNote(archivedFile.id, in: beta, autoProcess: true, manualIDs: [])
        try check(paused == nil && claimed?.state == .processing && duplicate == nil,
                  "Queue claims respect manual mode and persist ownership before another worker can start")
        let reopened = try LibraryStore(appData: library.appData)
        try reopened.recoverInterruptedJobs(for: beta)
        let resumed = try reopened.claimQueuedNote(archivedFile.id, in: beta, autoProcess: true, manualIDs: [])
        try check(resumed?.project.id == beta.id && FileManager.default.fileExists(atPath: library.stageURL(archivedFile).path),
                  "An interrupted folder import is automatically reclaimable after restart in its original project")
        guard let resumed else { throw MemoryError("Missing recovered ZIP fixture.") }
        let attachment = try library.saveAttachment(resumed, reason: "ZIP retained")
        let savedHash = try Extraction.hash(library.sourceURL(attachment))
        try check(attachment.state == .attached && savedHash == attachment.originalHash &&
                  FileManager.default.fileExists(atPath: library.stageURL(attachment).path), "Attachment bytes and provenance are saved before staged data can be removed")
        try Disk.write("corrupt copy", library.sourceURL(attachment))
        var rejectedAttachment = false
        do { _ = try library.cleanupAttachment(attachment) } catch { rejectedAttachment = true }
        try check(rejectedAttachment && FileManager.default.fileExists(atPath: library.stageURL(attachment).path), "Invalid attachment copies leave staged evidence intact")
        try Disk.write("ZIP fixture", library.sourceURL(attachment))
        let finishedAttachment = try library.cleanupAttachment(attachment)
        try check(!finishedAttachment.cleanupPending && !FileManager.default.fileExists(atPath: library.stageURL(attachment).path) &&
                  FileManager.default.fileExists(atPath: archive.path), "Verified attachment cleanup preserves original file and removes only staged copy")
        try library.refreshContext(for: beta)
        let attachmentContext = try Disk.read(library.folder(beta).appendingPathComponent("current/CONTEXT.md"))
        try check(attachmentContext.contains("incoming/nested/data.zip") && !attachmentContext.contains("ZIP fixture"), "Reference attachments are listed in context without adding binary contents")
        let notebookText = try await Extraction.extract(notebook)
        try check(notebookText.text.contains("print(1)") && notebookText.text.contains("Text output") && !notebookText.text.contains("omit") && !notebookText.complete,
                  "Notebook extraction uses cells and text output and retains the original for embedded content")
        for option in CommandLine.arguments.dropFirst(2) where option.hasPrefix("--media-fixture=") {
            let media = URL(fileURLWithPath: String(option.dropFirst("--media-fixture=".count)))
            let transcript = try await Extraction.extract(media)
            try check(transcript.text.localizedCaseInsensitiveContains("project") && !transcript.complete,
                      "On-device transcription extracts the speech from the generated \(media.pathExtension.uppercased()) fixture")
        }
        try await testGit(root: root, library: library, project: beta, check: check)
        var interrupted = try library.addText(title: "Interrupted on another project", text: "Keep this evidence", in: beta)
        interrupted.state = .processing; try library.update(interrupted)
        let restart = try LibraryStore(appData: library.appData)
        restart.setProjects([alpha, beta], preferred: alpha.id)
        try restart.recoverInterruptedJobs(for: beta)
        try check(try restart.allJobs(for: beta).first(where: { $0.id == interrupted.id })?.state == .failed, "Startup recovery also handles an unselected project's interrupted job")
        try check(FileManager.default.fileExists(atPath: restart.stageURL(interrupted).path), "Cross-project recovery preserves the staged source")
        try await testCodex(root: root, project: alpha, document: document, check: check)
        try await ChatMemoryChecks.run(root: root.appendingPathComponent("chat-memory-fixtures"), check: check)
        try AIInsightChecks.run(root: root.appendingPathComponent("ai-insight-fixtures"), check: check)
        try ActivityChecks.run(root: root.appendingPathComponent("activity-fixtures"), check: check)
        try SetupAndActionChecks.run(root: root.appendingPathComponent("setup-action-fixtures"), check: check)
        try ProjectChecks.run(root: root.appendingPathComponent("project-fixtures"), check: check)
        try await RevisionChecks.run(library: library, project: alpha, job: job, other: transcriptDone, check: check)
        if CommandLine.arguments.contains("--audio") { try await CaptureRegression.engine(check: check) }
        if CommandLine.arguments.contains("--keychain") { try RevisionChecks.keychain(check: check) }
        print("\(count) checks passed")
    }
    @MainActor static func testGit(root: URL, library: LibraryStore, project: MemoryProject, check: (Bool, String) throws -> Void) async throws {
        var timedOut = false
        do { _ = try await Commands.run("/bin/sleep", ["2"], timeout: 0.1) }
        catch { timedOut = error.localizedDescription.contains("Command timed out") }
        try check(timedOut, "A subprocess still times out after its awake-time deadline")
        let source = root.appendingPathComponent("repo-source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        func git(_ args: [String], in location: URL? = nil) async throws -> String {
            let r = try await Commands.run("/usr/bin/git", ["-C", (location ?? source).path] + args)
            guard r.status == 0 else { throw MemoryError(r.text) }
            return r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try await git(["init", "-b", "dev"])
        try Disk.write("# Demo\nVersion one", source.appendingPathComponent("README.md"))
        _ = try await git(["add", "."]); _ = try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Initial"])
        var settings = try library.settings(for: project)
        let repo = RepositoryConfig(name: "Local fixture", location: source.path)
        settings.repositories = [repo]; try library.saveSettings(settings, for: project)
        let service = RepositoryService(library: library)
        try await service.sync(project, force: true)
        let checkout = library.folder(project).appendingPathComponent("repos/\(repo.id)")
        try check(service.checkout(repo, project: project) == checkout && FileManager.default.fileExists(atPath: checkout.appendingPathComponent("README.md").path), "A successful sync exposes the managed checkout to Finder")
        try check(RepositoryService.gitHubHTTPS(for: "git@github.com:example/fixture.git") == "https://github.com/example/fixture.git"
                  && RepositoryService.gitHubHTTPS(for: "git@example.invalid:example/fixture.git") == nil,
                  "The HTTPS shortcut preserves the GitHub repository and skips other SSH hosts")
        try check(try library.settings(for: project).repositories[0].commit != nil, "Default dev branch has a recorded commit and sync status")
        let index = library.folder(project).appendingPathComponent("current/repositories.md")
        let indexStamp = try index.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try await service.sync(project)
        let nextStamp = try URL(fileURLWithPath: index.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try check(indexStamp != nil && indexStamp == nextStamp, "A repository check skips rewriting the index when nothing is due")
        try Disk.write("# Demo\nVersion two", source.appendingPathComponent("README.md"))
        _ = try await git(["add", "."]); _ = try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Update"])
        try await service.sync(project, force: true)
        try check((try? Disk.read(checkout.appendingPathComponent("README.md")))?.contains("Version two") == true, "Clean managed checkout fast-forwards to new commits")
        try Disk.write("Local edit", checkout.appendingPathComponent("README.md"))
        try await service.sync(project, force: true)
        try check((try? Disk.read(checkout.appendingPathComponent("README.md"))) == "Local edit" && (try library.settings(for: project).repositories[0].message?.contains("local edits")) == true, "Sync preserves local edits and reports a paused repository")
        let branches = try await service.branches(repo, project: project)
        try check(branches.contains("dev"), "Branch discovery works against a local repository")
        try Disk.write("# Demo\nVersion two", checkout.appendingPathComponent("README.md"))
        try Disk.write("# Demo\nVersion three", source.appendingPathComponent("README.md"))
        _ = try await git(["add", "."]); _ = try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Third update"])
        var scheduled = try library.settings(for: project); scheduled.syncFrequency = nil; scheduled.repositories[0].lastSync = Date().addingTimeInterval(-7200)
        try library.saveSettings(scheduled, for: project)
        try await service.sync(project, defaultFrequency: .daily)
        try check((try? Disk.read(checkout.appendingPathComponent("README.md")))?.contains("Version two") == true, "Project with no schedule override respects the app default")
        scheduled = try library.settings(for: project); scheduled.syncFrequency = .hourly
        try library.saveSettings(scheduled, for: project)
        try await service.sync(project, defaultFrequency: .daily)
        try check((try? Disk.read(checkout.appendingPathComponent("README.md")))?.contains("Version three") == true, "Project schedule override takes precedence over the app default")

        var retrySettings = try library.settings(for: project)
        retrySettings.repositories[0].message = "Prior fetch timed out"
        let unrelated = RepositoryConfig(name: "Another enabled repository", location: source.path)
        retrySettings.repositories.append(unrelated)
        try library.saveSettings(retrySettings, for: project)
        try await service.sync(project, force: true, repositoryID: repo.id)
        let refreshed = try library.settings(for: project).repositories
        try check(refreshed[0].message?.hasPrefix("Up to date") == true && refreshed[1].lastSync == nil &&
                  service.checkout(unrelated, project: project) == nil,
                  "Retry updates only the repository selected by the alert")
        try check(library.activity.timeline.contains { $0.title.contains("Repository sync recovered") && $0.destination == .repository(repo.id) } &&
                  !library.activity.timeline.contains { $0.destination == .repository(repo.id) && $0.state == .failed },
                  "A successful retry at the same commit records recovery without leaving a failure alert")

        let previous = try await git(["rev-parse", "HEAD"], in: checkout)
        let rootCommit = try await git(["rev-list", "--max-parents=0", "HEAD"])
        _ = try await git(["reset", "--hard", rootCommit])
        try Disk.write("# Demo\nRewritten upstream", source.appendingPathComponent("README.md"))
        _ = try await git(["add", "."])
        _ = try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Replace old upstream updates"])
        let rewritten = try await git(["rev-parse", "HEAD"])
        // Model a checkout where an older YasinJr already fetched the force update.
        _ = try await git(["fetch", "--", source.path, "+refs/heads/dev:refs/remotes/origin/dev"], in: checkout)
        try await service.sync(project, force: true, repositoryID: repo.id)
        let backups = try await git(["for-each-ref", "--format=%(objectname)", "refs/heads/yasinjr-backup"], in: checkout)
        let repaired = try await git(["rev-parse", "HEAD"], in: checkout)
        try check(repaired == rewritten && backups == previous &&
                  (try library.settings(for: project).repositories[0].message?.contains("Previous tip saved") == true),
                  "A previously fetched force update recovers the managed branch and retains its old tip")
        try await service.sync(project, force: true, repositoryID: repo.id)
        let repeatedBackups = try await git(["for-each-ref", "--format=%(objectname)", "refs/heads/yasinjr-backup"], in: checkout)
        try check(repeatedBackups == backups, "Retrying a recovered branch does not create another backup")

        try Disk.write("Local-only commit", checkout.appendingPathComponent("local.txt"))
        _ = try await git(["add", "."], in: checkout)
        _ = try await git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Local-only work"], in: checkout)
        let localOnly = try await git(["rev-parse", "HEAD"], in: checkout)
        try await service.sync(project, force: true, repositoryID: repo.id)
        let paused = try library.settings(for: project).repositories[0]
        let preserved = try await git(["rev-parse", "HEAD"], in: checkout)
        try check(preserved == localOnly && paused.commit == rewritten && paused.message?.contains("Local history was kept") == true,
                  "A local-only commit is preserved and never recorded as a synced remote tip")

        _ = try await git(["reset", "--hard", rewritten], in: checkout)
        _ = try await git(["reset", "--hard", rootCommit])
        try await service.sync(project, force: true, repositoryID: repo.id)
        let rewind = try await git(["rev-parse", "HEAD"], in: checkout)
        let rewindBackups = try await git(["for-each-ref", "--format=%(objectname)", "refs/heads/yasinjr-backup"], in: checkout)
        try check(rewind == rootCommit && rewindBackups.split(separator: "\n").contains(Substring(rewritten)),
                  "A verified remote rewind also preserves the previous managed tip")
    }
    @MainActor static func testCodex(root: URL, project: MemoryProject, document: StructuredKnowledge, check: (Bool, String) throws -> Void) async throws {
        let mock = root.appendingPathComponent("mock-codex")
        try Disk.save(document, root.appendingPathComponent("result.json"))
        let script = #"""
        #!/usr/bin/python3
        import json,sys,pathlib,fcntl,os
        root=pathlib.Path(__file__).parent
        result=json.loads((root/'result.json').read_text())
        records=[{'id':'fixture','name':'Fixture project','roots':[{'path':str(root)}],'metadata':{'other':'keep'}},{'id':'fixture-alias','name':'Fixture alias','roots':[{'path':str(root)}],'metadata':{'other':'keep'}}]
        lock=None
        def send(d): print(json.dumps(d),flush=True)
        for line in sys.stdin:
          d=json.loads(line); m=d.get('method'); i=d.get('id'); p=d.get('params',{})
          if i is None: continue
          operations=json.loads((root/'operations.json').read_text()) if (root/'operations.json').exists() else []
          operations.append({'method':m,'params':p,'pid':os.getpid()});(root/'operations.json').write_text(json.dumps(operations))
          if m=='initialize': r={}
          elif m=='project/list':
            if (root/'disconnect-once').exists():
              (root/'disconnect-once').unlink();sys.exit(0)
            if (root/'desktop-registration-pending').exists():
              (root/'desktop-registration-pending').unlink()
              r={'data':[],'nextCursor':None}
            else:r={'data':records,'nextCursor':None}
          elif m=='project/update':
            record=next(x for x in records if x['id']==p['projectId'])
            if 'metadata' in p:record['metadata']=p['metadata']
            if 'name' in p:record['name']=p['name']
            r={'project':record}
          elif m=='project/delete':
            records[:]=[record for record in records if record['id']!=p['projectId']];r={}
          elif m=='thread/list':
            member={'id':'assigned-active','projectId':'fixture'}
            alias={'id':'assigned-archived','projectId':'fixture-alias'}
            other={'id':'unrelated','projectId':'other-project','cwd':str(root)}
            page=[member] if (p['projectId']=='fixture' and not p['archived']) else [alias] if (p['projectId']=='fixture-alias' and p['archived']) else []
            r={'data':page+[other],'nextCursor':None}
          elif m=='thread/delete':r={}
          elif m=='account/read': r={'account':{'type':'chatgpt','planType':'ent26','workspaceName':'Fixture enterprise','email':'fixture.user@example.test'}}
          elif m=='app/list': r={'data':[{'id':'outlook','name':'Outlook Email','isAccessible':True,'isEnabled':True},{'id':'teams','name':'Teams','isAccessible':False,'isEnabled':True}],'nextCursor':None}
          elif m in ('thread/start','thread/resume'):
            lock=open(root/'fixture-chat.lock','a+');fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            (root/'thread-params.json').write_text(json.dumps(p));r={'thread':{'id':'fixture-chat'},'model':'fixture-model','reasoningEffort':'high'}
          elif m=='thread/unsubscribe':r={'status':'unsubscribed'}
          elif m=='thread/read':
            prior={'id':'turn-1','status':'completed','items':[{'type':'agentMessage','text':json.dumps(result)}]}
            other={'id':'other-turn','status':'completed','items':[{'type':'agentMessage','text':'A later unrelated reply'}]}
            r={'thread':{'turns':[prior,other] if (root/'later-turn').exists() else [prior]}}
          elif m=='turn/start':
            (root/'turn-params.json').write_text(json.dumps(p))
            if (root/'hold-turn').exists():
              (root/'held-turn-started').write_text('ready')
            else:
              send({'method':'thread/tokenUsage/updated','params':{'threadId':'fixture-chat','turnId':'turn-1','tokenUsage':{'total':{'inputTokens':80,'cachedInputTokens':20,'outputTokens':20,'reasoningOutputTokens':5,'totalTokens':100}}}})
              send({'method':'thread/tokenUsage/updated','params':{'threadId':'unrelated-chat','tokenUsage':{'total':{'totalTokens':999}}}})
              answer=result
              if 'triggerQuote' in p['outputSchema']['properties']:
                answer={'kind':'ask','reason':'commitment','text':'Has the Friday deployment been approved?',
                        'triggerQuote':'Which deployment is approved?', 'citations':[{'id':'STATUS','quote':'The Friday deployment is proposed.'}]}
                if (root/'unsupported-call-suggestion').exists(): answer['citations'][0]['quote']='The Tuesday deployment is approved.'
              elif 'standing' in p['outputSchema']['properties']:
                local_turns=sum(item['method']=='turn/start' and item['pid']==os.getpid() for item in operations)
                if (root/'report-rpc-failure').exists():
                  send({'id':i,'error':{'code':-32000,'message':'Fixture report service unavailable'}});continue
                answer={'standing':[{'text':'The project is in progress.', 'sources':['Fixture source']}],'completed':[],'blocked':[],'next':[],
                        'documentation':[{'title':'Overview','markdown':'The initial workstream is under review.','sources':['Fixture source']}],
                        'quickSummary':{'description':[{'text':'validates an example workflow.', 'sources':['Fixture source']}],
                                         'phase':[{'text':'development','sources':['Fixture source']}],'scope':[],'dataSource':[],'solution':[],
                                        'output':[],'features':[],'status':[],'next':[],'decisionNeeded':[]}}
                if (root/'report-always-invalid').exists() or ((root/'report-invalid-once').exists() and local_turns==1):
                  answer['documentation'][0]['sources']=['unsupplied fixture reference']
              send({'method':'item/completed','params':{'threadId':'fixture-chat','turnId':'turn-1','item':{'type':'agentMessage','phase':'final_answer','text':json.dumps(answer)}}})
              send({'method':'turn/completed','params':{'threadId':'fixture-chat','turn':{'id':'turn-1','status':'completed','items':[]}}})
            r={'turn':{'id':'turn-1'}}
          else: r={}
          send({'id':i,'result':r})
        """#
        try Disk.write(script, mock); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)
        let client = CodexClient(host: .local, executableOverride: mock.path)
        defer { client.close() }
        async let projectList = client.listProjects()
        async let account = client.accountState()
        let (list, accountState) = try await (projectList, account)
        try check(accountState.signedIn && accountState.workspace == "Fixture enterprise" &&
                  accountState.email == "fixture.user@example.test", "Concurrent Codex requests share one authenticated connection")
        let connections = try await client.companyConnections()
        try check(connections.count == 2 && connections[0].accessible && !connections[1].accessible, "Company access reflects verified connector metadata, not account tier")
        try check(list.first?.name == "Fixture project", "Codex transport initializes and decodes real project protocol shape")
        let job = KnowledgeJob(title: "Fixture", kind: "Transcript", project: project, stagedName: "source.txt")
        func chatReleased() async throws -> Bool {
            let probe = try await Commands.run("/usr/bin/python3", ["-c", "import sys,fcntl; f=open(sys.argv[1],'a+'); fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)", root.appendingPathComponent("fixture-chat.lock").path])
            return probe.status == 0
        }
        var thread: String?, turn: String?; var execution = AIExecution()
        let output = try await client.processKnowledge(job: job, prompt: "Normalize", images: [], configuration: AIConfiguration(model: "fixture-model", effort: "high"), persistMetadata: { execution = $0 }, persistThread: { thread = $0 }, persistTurn: { turn = $0 })
        try check(output == document && thread == "fixture-chat" && turn == "turn-1", "Early completion notifications produce a validated saved result")
        try check(try await chatReleased(), "A finished processing chat releases its actual OS writer lock before returning")
        let params = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("thread-params.json"))) as! [String: Any]
        try check((params["config"] as? [String: Any])?["thread_unload_delay_secs"] as? Int == 0, "Processing uses zero idle retention without changing the user's Codex configuration")
        try check(params["projectId"] as? String == project.projectID && params["sandbox"] as? String == "read-only", "New processing chat is assigned to the exact project with read-only permissions")
        let turnParams = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("turn-params.json"))) as! [String: Any]
        try check(params["model"] as? String == "fixture-model" && (params["config"] as? [String: Any])?["model_reasoning_effort"] as? String == "high" && turnParams["model"] as? String == "fixture-model" && turnParams["effort"] as? String == "high", "Chosen model and effort reach both thread and turn without changing Codex defaults")
        try check(execution.model == "fixture-model" && execution.effort == "high" && execution.usage?.total == 100, "Actual model and per-chat token totals are recorded without accepting another thread's usage")
        try check(execution.chatName == job.chatName(title: document.title), "Completed Codex chats get their existing UUID reference and concise result title")
        let reportEvidence = ProjectStatusEvidence(revision: "fixture", sources: [.init(id: "Fixture source", link: "STATUS.md", text: "Ongoing work.")])
        let report = try await client.generateProjectStatus(for: project, evidence: reportEvidence, configuration: AIConfiguration())
        let reportThread = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("thread-params.json"))) as! [String: Any]
        let releasedReportSession = try await chatReleased()
        try check(report.standing.first?.sources == ["Fixture source"] && report.documentation?.first?.sources == ["Fixture source"] &&
                  report.quickSummary?.phase.first?.text == "development" && reportThread["ephemeral"] as? Bool == true
                  && reportThread["projectId"] == nil && releasedReportSession, "The rollup returns validated citations and releases its temporary Codex session")
        let operationsFile = root.appendingPathComponent("operations.json")
        func readOperations() throws -> [[String: Any]] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: operationsFile)) as! [[String: Any]]
        }
        let invalidOnce = root.appendingPathComponent("report-invalid-once")
        try Disk.write("retry once", invalidOnce)
        let beforeRepair = try readOperations().count
        let repairedReport = try await client.generateProjectStatus(for: project, evidence: reportEvidence, configuration: AIConfiguration())
        try FileManager.default.removeItem(at: invalidOnce)
        let repairCalls = try readOperations().dropFirst(beforeRepair)
        let repairTurns = repairCalls.filter { $0["method"] as? String == "turn/start" }
        let repairPrompt = ((repairTurns.last?["params"] as? [String: Any])?["input"] as? [[String: Any]])?.first?["text"] as? String
        try check(repairedReport.documentation?.first?.sources == ["Fixture source"] &&
                  repairCalls.filter { $0["method"] as? String == "thread/start" }.count == 1 &&
                  repairTurns.count == 2 && Set(repairTurns.compactMap { $0["pid"] as? Int }).count == 1 &&
                  repairPrompt?.contains("Overview") == true && repairPrompt?.contains("Fixture source") == true,
                  "An invalid source triggers one targeted repair in the same report session")

        let alwaysInvalid = root.appendingPathComponent("report-always-invalid")
        try Disk.write("reject both turns", alwaysInvalid)
        let beforeRejected = try readOperations().count
        var rejection: String?
        do { _ = try await client.generateProjectStatus(for: project, evidence: reportEvidence, configuration: AIConfiguration()) }
        catch { rejection = error.localizedDescription }
        try FileManager.default.removeItem(at: alwaysInvalid)
        let rejectedTurns = try readOperations().dropFirst(beforeRejected).filter { $0["method"] as? String == "turn/start" }
        try check(rejectedTurns.count == 2 && rejection?.contains("after one repair") == true &&
                  rejection?.contains("needs one to eight supplied source IDs") == true,
                  "Report repair is bounded and retains a specific failure after validation rejects both outputs")

        let unavailable = root.appendingPathComponent("report-rpc-failure")
        try Disk.write("service unavailable", unavailable)
        let beforeUnavailable = try readOperations().count
        var unavailableError: String?
        do { _ = try await client.generateProjectStatus(for: project, evidence: reportEvidence, configuration: AIConfiguration()) }
        catch { unavailableError = error.localizedDescription }
        try FileManager.default.removeItem(at: unavailable)
        let unavailableTurns = try readOperations().dropFirst(beforeUnavailable).filter { $0["method"] as? String == "turn/start" }
        try check(unavailableTurns.count == 1 && unavailableError == "Fixture report service unavailable",
                  "Report validation repair does not resend failed Codex service requests")

        var recovering = job; recovering.threadID = "fixture-chat"
        let recovered = try await client.processKnowledge(job: recovering, prompt: "Recover", images: [], persistThread: { _ in }, persistTurn: { _ in })
        try check(recovered == document, "Retry recovers a completed chat without creating another conversation")
        try Disk.write("later", root.appendingPathComponent("later-turn"))
        recovering.turnID = "turn-1"
        let ownTurn = try await client.processKnowledge(job: recovering, prompt: "Recover the saved turn", images: [], persistThread: { _ in }, persistTurn: { _ in })
        try check(ownTurn == document, "Restart recovery uses the job's own turn even when a later reply exists")
        try FileManager.default.removeItem(at: root.appendingPathComponent("later-turn"))
        try Disk.write("{}", root.appendingPathComponent("result.json"))
        var rejected = false
        do { _ = try await client.processKnowledge(job: job, prompt: "Invalid result", images: [], persistThread: { _ in }, persistTurn: { _ in }) }
        catch { rejected = true }
        let releasedAfterFailure = try await chatReleased()
        try check(rejected && releasedAfterFailure, "Invalid AI output also releases the writer without deleting the saved chat")
        try Disk.save(document, root.appendingPathComponent("result.json"))
        try Disk.write("hold", root.appendingPathComponent("hold-turn"))
        let processing = Task { try await client.processKnowledge(job: job, prompt: "Cancel fixture", images: [], persistThread: { _ in }, persistTurn: { _ in }) }
        let deadline = Date().addingTimeInterval(5)
        let marker = root.appendingPathComponent("held-turn-started")
        while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        processing.cancel()
        var cancelled = false
        do { _ = try await processing.value } catch is CancellationError { cancelled = true }
        let releasedAfterCancellation = try await chatReleased()
        try check(cancelled && releasedAfterCancellation, "Cancelling processing releases its writer lock while the metadata connection remains usable")
        try FileManager.default.removeItem(at: root.appendingPathComponent("hold-turn"))
        try Disk.write("wait once", root.appendingPathComponent("desktop-registration-pending"))
        let reused = try await client.createProject(name: "  Another name  ", roots: list[0].roots, waitForDesktop: true)
        let relisted = try await client.listProjectRecords()
        try check(reused.projectID == list[0].projectID && reused.recordIDs == list[0].recordIDs && reused.roots == list[0].roots,
                  "Project creation waits for desktop registration and reuses the existing folder record")
        try check(reused.name == "Another name" && relisted.allSatisfy { $0.name == reused.name && $0.metadata["other"] == "keep" },
                  "The entered name survives refresh and updates all aliases without replacing metadata")
        try await client.setArchived(true, project: list[0])
        let archived = try await client.listProjectRecords()
        try check(archived.count == 2 && archived.allSatisfy { $0.archived && $0.metadata["other"] == "keep" }, "Archive updates every duplicate record and preserves other metadata")
        try await client.setArchived(false, project: list[0])
        let restored = try await client.listProjectRecords()
        try check(restored.allSatisfy { !$0.archived }, "Unarchive restores every alias consistently")
        try await client.deleteProject(list[0])
        let remaining = try await client.listProjects()
        try check(remaining.isEmpty && FileManager.default.fileExists(atPath: root.appendingPathComponent("result.json").path), "Delete removes project records while keeping project files")
        let operations = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("operations.json"))) as! [[String: Any]]
        try check(!operations.contains { ($0["method"] as? String) == "thread/delete" || ($0["method"] as? String) == "project/create" }, "Project management never deletes chats or creates redundant folder records")
        try Disk.write("disconnect", root.appendingPathComponent("disconnect-once"))
        var disconnected = false
        do { _ = try await client.listProjects() } catch { disconnected = true }
        let reconnected = try await client.listProjects()
        try check(disconnected && !reconnected.isEmpty, "An unexpected helper exit rejects pending requests and reconnects cleanly")
        let confirmed = try await client.assignedChatIDs(for: list[0])
        try check(confirmed == ["assigned-active", "assigned-archived"], "Cleanup finds active and archived chats on project aliases and excludes other projects")
        var rejectedCleanup = false
        do { try await client.deleteProject(list[0], confirmedChatIDs: ["assigned-active"]) } catch { rejectedCleanup = true }
        let afterRejected = try await client.listProjects()
        try check(rejectedCleanup && !afterRejected.isEmpty, "Cleanup refuses to delete chats or the project when an assignment was not confirmed")
        try await client.deleteProject(list[0], confirmedChatIDs: confirmed)
        let cleanup = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("operations.json"))) as! [[String: Any]]
        let deleted = cleanup.filter { $0["method"] as? String == "thread/delete" }.compactMap { ($0["params"] as? [String: Any])?["threadId"] as? String }
        try check(deleted.count == 2 && Set(deleted) == confirmed, "Opt-in removal only deletes the confirmed Codex chats")
        let processorPID = operations.first(where: { $0["method"] as? String == "thread/start" })?["pid"] as? Int
        let metadataPID = operations.first(where: { $0["method"] as? String == "project/list" })?["pid"] as? Int
        try check(processorPID != nil && processorPID != metadataPID && operations.contains(where: { $0["method"] as? String == "thread/unsubscribe" }), "Chat sessions are isolated from the reusable project connection and unsubscribe before shutdown")
        let projectEvidence = [CallReference(id: "STATUS", scope: .current, project: "Fixture", date: nil,
                                             text: "The Friday deployment is proposed.")]
        let trigger = CallPassage(sequence: 1, line: .init(seconds: 5, channel: "Call", text: "Which deployment is approved?"))
        guard let context = CallContext(passages: [trigger], trigger: trigger) else { throw MemoryError("Missing live fixture context.") }
        let live = CodexClient(host: .local, executableOverride: mock.path)
        let suggestion = try await live.suggestDuringCall(context, project: "Fixture", user: "Yasin",
                                                          references: projectEvidence, configuration: AIConfiguration())
        let liveParams = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("thread-params.json"))) as? [String: Any]
        try check(suggestion?.sourceLabel == "Project · STATUS" && liveParams?["ephemeral"] as? Bool == true
                  && liveParams?["approvalPolicy"] as? String == "never", "Live suggestions run in a dedicated ephemeral session with a supporting reference")
        for _ in 0..<30 {
            if try await chatReleased() { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try Disk.write("", root.appendingPathComponent("unsupported-call-suggestion"))
        let unsupported = try await live.suggestDuringCall(context, project: "Fixture", user: "Yasin",
                                                           references: projectEvidence, configuration: AIConfiguration())
        try check(unsupported == nil, "Live suggestions reject quotes missing from their cited source")
    }
}
