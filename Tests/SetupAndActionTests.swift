import Foundation

@MainActor enum SetupAndActionChecks {
    static func run(root: URL, check: (Bool, String) throws -> Void) throws {
        let ready = SetupChecks.local(storageReady: true, screenAllowed: true, microphone: .notDetermined,
                                      speechAvailable: true, languageAvailable: true)
        try check(ready.isEmpty, "First-launch checks leave an unused optional microphone permission alone")
        let missing = SetupChecks.local(storageReady: false, screenAllowed: false, microphone: .denied,
                                        speechAvailable: true, languageAvailable: false)
        try check(missing == [.storage, .screenAudio, .microphone, .speechLanguage],
                  "Setup reports missing storage, denied permissions, and an unsupported language independently")
        let unavailable = SetupChecks.local(storageReady: true, screenAllowed: true, microphone: .authorized,
                                            speechAvailable: false, languageAvailable: false)
        try check(unavailable == [.speech], "Unavailable speech has one diagnostic")
        var account = CodexAccountState(workspace: "", plan: "", signedIn: false)
        try check(SetupChecks.codex(executableAvailable: false, account: nil) == .codexExecutable &&
                  SetupChecks.codex(executableAvailable: true, account: nil) == .codexConnection &&
                  SetupChecks.codex(executableAvailable: true, account: account) == .codexAccount,
                  "Setup distinguishes a missing executable, failed connection, and required sign-in")
        account.requiresSignIn = false
        try check(SetupChecks.codex(executableAvailable: true, account: account) == nil,
                  "Codex providers without an OpenAI sign-in requirement remain usable")

        let identity = ActionAssignee(accountEmail: "rene.nunez@example.test", macName: "Local Fixture")
        let fallback = ActionAssignee(accountEmail: "account42@example.test", macName: "Local Fixture")
        let override = ActionAssignee(override: " Explicit Owner ", accountEmail: "rene.nunez@example.test")
        let profile = ActionAssignee(displayName: "Renée Núñez", accountEmail: "account42@example.test", macName: "Local Fixture")
        try check(identity.name == "Rene Nunez" && identity.matches("René Núñez") &&
                  identity.matches("RENE.NUNEZ@example.test") && !identity.matches("Local Fixture") &&
                  !identity.matches("rene.nunez@other.test") &&
                  fallback.matches("Local Fixture") && fallback.matches("account42@example.test") &&
                  override.matches("Explicit Owner") && !override.matches("rene.nunez@example.test"),
                  "Action assignments use the Codex account dynamically with a Mac fallback and a settings override")
        try check(profile.name == "Renée Núñez" && profile.accountName == profile.name && profile.matches("account42@example.test") &&
                  identity.accountName == "Rene Nunez" && fallback.accountName == nil && override.accountName == "Rene Nunez",
                  "The suggested name identifies the connected profile or email separately from the Mac fallback and an override")

        let library = try LibraryStore(appData: root.appendingPathComponent("app"))
        let a = MemoryProject(projectID: "alpha", name: "Alpha", roots: [root.appendingPathComponent("Alpha").path], host: .local)
        let b = MemoryProject(projectID: "beta", name: "Beta", roots: [root.appendingPathComponent("Beta").path], host: .local)
        library.setProjects([a, b], preferred: a.id)
        let task = "Review the launch checklist"
        let ignored = "Ask for optional feedback"
        func saveNote(in project: MemoryProject, assignedTask: String? = nil, due: String = "Friday") throws -> KnowledgeJob {
            let job = try library.addText(title: "Meeting", text: assignedTask ?? task, in: project)
            let knowledge = StructuredKnowledge(title: "Meeting", summary: "Open tasks", highlights: [], attendees: [],
                                                decisions: [], actions: [
                ActionItem(task: assignedTask ?? task, owner: "René Núñez", due: due, evidence: "Meeting"),
                ActionItem(task: "Update the diagrams", owner: "Alex", due: "Friday", evidence: "Meeting")
            ], topics: [], openQuestions: [], currentState: "In progress", warnings: [])
            return try library.commit(knowledge, job: job, extracted: ExtractedSource(text: "", complete: true, notice: nil))
        }

        let note = try saveNote(in: a)
        _ = try saveNote(in: b)
        let suggested = "Suggestion to review the launch checklist."
        let report = ProjectStatusReport(standing: [], completed: [], blocked: [], next: [
            .init(text: suggested, sources: [note.reference]),
            .init(text: ignored, sources: [note.reference])
        ])
        let evidence = try library.projectStatusEvidence(for: a)
        try library.saveProjectStatus(report, evidence: evidence, for: a)
        let assignee = ActionAssignee(override: "René Núñez")
        let open = try library.projectActions(in: a, assignee: assignee).open
        try check(open.map(\.text) == [task, ignored] && open.first?.noteID == note.id && open.first?.due == "Friday",
                  "Project priorities and personal assignments combine without duplicating the same action")
        try check(try library.projectActions(in: b, assignee: assignee).open.map(\.text) == [task],
                  "Identical actions in separate projects stay independent")
        let legacy = ProjectAction.legacyPriorities(report.markdown(links: evidence.links))
        try check(legacy.map(\.text) == [suggested, ignored] && legacy[0].sources == [note.reference],
                  "Older reports supply their existing cited priorities without regeneration")

        let original = library.read(note)
        try library.resolveAction(open[0], as: .done)
        try library.resolveAction(open[1], as: .ignored)
        try library.resolveAction(open[0], as: .ignored)
        try library.refreshContext(for: a)
        let context = try Disk.read(library.folder(a).appendingPathComponent("current/CONTEXT.md"))
        try check(context.contains("## Recent action updates") && context.contains("- Done ·") &&
                  context.contains("- Ignored ·") && library.read(note) == original,
                  "Done and Ignore update current knowledge while keeping the original note intact")
        let reopened = try LibraryStore(appData: library.appData)
        reopened.setProjects([a, b], preferred: b.id)
        let resolved = try reopened.actionResolutions(for: a)
        let reopenedA = try reopened.projectActions(in: a, assignee: assignee).open
        let reopenedB = try reopened.projectActions(in: b, assignee: assignee).open
        try check(reopenedA.isEmpty && reopenedB.count == 1 && resolved.map(\.outcome) == [.ignored, .done],
                  "Action updates persist across restart, stay in their own project, and are idempotent")
        let updatedEvidence = try library.projectStatusEvidence(for: a)
        try check(updatedEvidence.revision != evidence.revision &&
                  updatedEvidence.sources.contains { $0.id == "Action updates" && $0.text.contains("- Done ·") },
                  "A saved action invalidates the report and supplies project evidence for the next generation")
        try library.saveProjectStatus(report, evidence: updatedEvidence, for: a)
        try check(library.savedProjectStatus(for: a)?.actionItems?.isEmpty == true,
                  "Matching resolved tasks cannot reappear as report priorities after regeneration")

        guard let ignoredRecord = resolved.first(where: { $0.outcome == .ignored }) else {
            throw MemoryError("Missing ignored fixture")
        }
        try library.reopenAction(ignoredRecord, in: a)
        let restored = try reopened.projectActions(in: a, assignee: assignee)
        try check(restored.open.map(\.text) == [ignored] && restored.closed.map(\.resolution.outcome) == [.done],
                  "Reopen restores a dismissed report-only task even after a newer report omits it")
        let reopenedEvidence = try library.projectStatusEvidence(for: a)
        try check(reopenedEvidence.sources.contains { $0.id == "Action updates" && $0.text.contains("- Reopened ·") },
                  "A reopened action updates report evidence")
        try library.resolveAction(restored.open[0], as: .done)
        let reclosed = try reopened.projectActions(in: a, assignee: assignee)
        try check(reclosed.open.isEmpty && reclosed.closed.map(\.resolution.outcome) == [.done, .done],
                  "A reopened task can be closed again and no longer appears in the previous state")

        let ssh = MemoryProject(projectID: "remote", name: "Remote", roots: ["/fixture/remote"],
                                host: CodexHost(name: "Fixture host", ssh: "fixture.invalid"))
        library.setProjects([a, b, ssh], preferred: a.id)
        _ = try saveNote(in: ssh)
        let remoteActions = try library.projectActions(in: ssh, assignee: assignee).open
        try library.resolveAction(remoteActions[0], as: .done)
        try library.refreshContext(for: ssh)
        let remoteStatus = try library.projectStatusEvidence(for: ssh)
        let remoteContext = try Disk.read(library.folder(ssh).appendingPathComponent("current/CONTEXT.md"))
        let remoteResolutions = try library.actionResolutions(for: ssh)
        try check(remoteResolutions.count == 1 && !remoteContext.contains("## Recent action updates") &&
                  !remoteStatus.sources.contains { $0.id == "Action updates" },
                  "SSH action resolutions stay in the local mirror and out of remote knowledge uploads and prompts")

        let move = "Move the example service in DEV to the identity gateway endpoint before legacy proxy retirement."
        let migrate = "Complete the DEV identity gateway migration for the example service before the legacy proxy retires."
        try check(ActionMatch(move).matches(ActionMatch(migrate)),
                  "Reworded migrations from separate notes collapse into one checklist action")
        try check(ActionMatch("Check the available intent catalogs").matches(ActionMatch("Confirm the available intent catalog")),
                  "Light verb and plural differences do not create duplicate actions")
        let noteSource = ["YJ-EXAMPLE"]
        let broad = "Check the current approval status for the nightly deployment"
        let detailed = "Check the current approval status for the nightly deployment gate"
        try check(ActionMatch(broad, sources: noteSource).matches(ActionMatch(detailed, sources: noteSource)) &&
                  !ActionMatch(broad).matches(ActionMatch(detailed)),
                  "Small text differences require shared evidence unless the wording matches closely")
        try check(!ActionMatch(move).matches(ActionMatch(migrate.replacingOccurrences(of: "DEV", with: "PROD"))) &&
                  !ActionMatch(move, sources: noteSource).matches(ActionMatch(move.replacingOccurrences(of: "DEV", with: "non-DEV"), sources: noteSource)) &&
                  !ActionMatch(move, due: "Friday").matches(ActionMatch(migrate, due: "Monday")) &&
                  !ActionMatch("Migrate the gateway from DEV to QA").matches(ActionMatch("Migrate the gateway from QA to DEV")) &&
                  !ActionMatch("Send the release checklist to Security").matches(ActionMatch("Send the Security checklist to Release")) &&
                  !ActionMatch("Check operational ticket 123 for approval").matches(ActionMatch("Check operational ticket 124 for approval")) &&
                  !ActionMatch("Test the production gateway release").matches(ActionMatch("Deploy the production gateway release")),
                  "Different deadlines, environments, directions, issue IDs, and operations stay separate")

        let review = "Review cases where the airport forecast falls below terminal or lane forecasts and report back to Pat."
        let reworded = "Investigate where airport forecasts fall below terminal or lane forecasts, then report the findings to Pat."
        try check(ActionMatch(review).matches(ActionMatch(reworded)) &&
                  !ActionMatch(review).matches(ActionMatch(reworded.replacingOccurrences(of: "below", with: "above"))) &&
                  !ActionMatch(review).matches(ActionMatch(reworded.replacingOccurrences(of: "Pat", with: "Alex"))),
                  "Reworded reviews group across notes while retaining the comparison and recipient")
        let followUp = "I plan to follow up on December 7 about the replacement Global Test client secret for the DEV proxy."
        let assignedFollowUp = "Follow up on the replacement client secret. Consider escalating to Identity if the follow-up stalls."
        let followUpNote = try saveNote(in: b, assignedTask: assignedFollowUp, due: "2026-12-07 for the follow-up")
        let followUpSources = [followUpNote.reference]
        let assignedMatch = ActionMatch(assignedFollowUp, due: "2026-12-07", sources: followUpSources)
        try check(ActionMatch(followUp, sources: followUpSources).matches(assignedMatch) &&
                  !ActionMatch(followUp).matches(assignedMatch) &&
                  !ActionMatch(followUp.replacingOccurrences(of: "December 7", with: "December 8"),
                               sources: followUpSources).matches(assignedMatch),
                  "A shared source links alternate follow-up wording and preserves distinct dates")
        let followUpReport = ProjectStatusReport(
            standing: [.init(text: "The DEV migration is in progress.", sources: followUpSources)], completed: [],
            blocked: [.init(text: "Waiting for the replacement secret.", sources: followUpSources)],
            next: [.init(text: followUp, sources: followUpSources)]
        )
        try library.saveProjectStatus(followUpReport, evidence: library.projectStatusEvidence(for: b), for: b)
        let followUpList = try library.projectActions(in: b, assignee: assignee)
        guard let combined = followUpList.open.first(where: { $0.text == assignedFollowUp }) else {
            throw MemoryError("Missing follow-up fixture")
        }
        try check(followUpList.open.count == 2 && combined.aliases.map(\.text) == [followUp] &&
                  followUpList.current == "The DEV migration is in progress." &&
                  followUpList.blocked == "Waiting for the replacement secret.",
                  "Project Actions exposes current status, blockers and one assigned action for a reworded priority")
        try library.resolveAction(combined, as: .ignored)
        try library.saveProjectStatus(followUpReport, evidence: library.projectStatusEvidence(for: b), for: b)
        let closedFollowUp = try reopened.projectActions(in: b, assignee: assignee)
        try check(closedFollowUp.open.map(\.text) == [task] &&
                  closedFollowUp.closed.first?.action.aliases.map(\.text) == [followUp],
                  "Ignoring a merged action keeps its original and report wording closed after processing")

        let ticket = "File a new work ticket and link OPS-123. The submitted source shows this step completed as OPS-234."
        let detailedTicket = "Open a fresh work support ticket, link OPS-123, and request Platform L3 review of the tenant switch."
        try check(ActionMatch(ticket).matches(ActionMatch(detailedTicket)) &&
                  !ActionMatch(ticket).matches(ActionMatch(detailedTicket.replacingOccurrences(of: "OPS-123", with: "OPS-555"))) &&
                  !ActionMatch(ticket).matches(ActionMatch(detailedTicket.replacingOccurrences(of: "work support", with: "security support"))) &&
                  !ActionMatch(detailedTicket).matches(ActionMatch(detailedTicket.replacingOccurrences(of: "tenant switch", with: "access levels"))),
                  "Matching a linked ticket ignores trailing evidence and preserves different ticket scopes and follow-ups")

        let first = try saveNote(in: b, assignedTask: move)
        _ = try saveNote(in: b, assignedTask: migrate)
        _ = try saveNote(in: b, assignedTask: move, due: "Monday")
        let migrationReport = ProjectStatusReport(standing: [], completed: [], blocked: [],
                                                  next: [.init(text: migrate, sources: [first.reference])])
        try library.saveProjectStatus(migrationReport, evidence: library.projectStatusEvidence(for: b), for: b)
        let migrations = try library.projectActions(in: b, assignee: assignee).open.filter { $0.text != task }
        try check(migrations.count == 2 && Set(migrations.map(\.due)) == ["Friday", "Monday"] &&
                  Set(migrations.map(\.id)).count == 2,
                  "A report and two reworded notes appear once for each distinct deadline")
        guard let friday = migrations.first(where: { $0.due == "Friday" }) else { throw MemoryError("Missing Friday fixture") }
        try library.resolveAction(friday, as: .done)
        let migrationReopened = try LibraryStore(appData: library.appData)
        migrationReopened.setProjects([a, b, ssh], preferred: b.id)
        let remaining = try migrationReopened.projectActions(in: b, assignee: assignee).open.filter { $0.text != task }
        try check(remaining.count == 1 && remaining[0].due == "Monday",
                  "Resolving one action keeps its paraphrases closed after restart and leaves the other deadline open")
        let detailedNote = try saveNote(in: b, assignedTask: detailedTicket)
        _ = try saveNote(in: b, assignedTask: ticket)
        let tickets = try library.projectActions(in: b, assignee: assignee).open.filter { $0.text.contains("OPS-123") }
        try check(tickets.count == 1 && tickets[0].noteID == detailedNote.id && tickets[0].text == detailedTicket,
                  "The grouped ticket keeps the note that includes its review instructions")

        try stableActions(in: root, check: check)
    }

    private static func stableActions(in root: URL, check: (Bool, String) throws -> Void) throws {
        let project = MemoryProject(projectID: "stable", name: "Stable", roots: [root.appendingPathComponent("Stable").path], host: .local)
        let library = try LibraryStore(appData: root.appendingPathComponent("stable-app"))
        library.setProjects([project], preferred: project.id)
        let assignee = ActionAssignee(override: "Yasin Yildirim")
        let task = "Review Ganesh’s validation report and tell the team whether the results support STAGE planning."
        let alternate = "Review Ganesh’s validation results and tell the team whether to proceed with STAGE planning."
        try check(ActionMatch(task).matches(ActionMatch(alternate)), "The two recorded STAGE review wordings share one task identity")

        let earlier = Date().addingTimeInterval(-3600)
        let request = ProjectStatusEvidence.Source(id: "YJ-ASK", link: "", text: "Please review Ganesh’s validation report for STAGE planning.", date: earlier)
        let first = ProjectStatusReport(standing: [], completed: [], blocked: [], next: [.init(text: task, sources: [request.id])])
        func save(_ report: ProjectStatusReport, sources: [ProjectStatusEvidence.Source]) throws {
            try library.saveProjectStatus(report, evidence: ProjectStatusEvidence(revision: UUID().uuidString, sources: sources), for: project)
        }
        try save(first, sources: [request])
        // Overwrite the report before anyone opens the checklist.
        let empty = ProjectStatusReport(standing: [], completed: [], blocked: [], next: [], actionEvents: [])
        try save(empty, sources: [request])
        guard let original = try library.projectActions(in: project, assignee: assignee).open.first else {
            throw MemoryError("The task disappeared when the new report omitted it.")
        }
        try library.keepAction(original)
        let restarted = try LibraryStore(appData: library.appData)
        restarted.setProjects([project], preferred: project.id)
        let kept = try restarted.projectActions(in: project, assignee: assignee).open
        try check(kept.count == 1 && kept[0].id == original.id && kept[0].title == original.title && kept[0].kept,
                  "An omitted report task retains its wording, identity, and Keep selection after restart")

        func event(_ kind: ProjectActionEvent.Kind, source: ProjectStatusEvidence.Source, taskID: String = "",
                   task: String = "", due: String = "", quote: String? = nil) -> ProjectActionEvent {
            ProjectActionEvent(kind: kind, taskID: taskID, task: task, owner: "", due: due, source: source.id, quote: quote ?? source.text)
        }
        let due = ProjectStatusEvidence.Source(id: "YJ-DUE", link: "",
                                               text: "Ganesh’s STAGE validation review is now due Friday.", date: Date().addingTimeInterval(2))
        let unrelated = ProjectStatusEvidence.Source(id: "YJ-OTHER", link: "",
                                                     text: "The Radar workbook import completed.", date: Date().addingTimeInterval(3))
        let proposed = ProjectStatusEvidence.Source(id: "YJ-PLAN", link: "",
                                                    text: "Ganesh’s STAGE validation review will be completed on Friday.", date: Date().addingTimeInterval(4))
        let partial = ProjectStatusEvidence.Source(id: "YJ-PARTIAL", link: "",
                                                   text: "Yasin completed Ganesh’s STAGE validation review.", date: Date().addingTimeInterval(4))
        let suggestion = ProjectStatusEvidence.Source(id: "YJ-SUGGEST", link: "",
                                                      text: "## Suggested next steps\n\nPlease review the gateway rollback plan.", date: Date().addingTimeInterval(4))
        let actual = ProjectStatusEvidence.Source(id: "YJ-NEW", link: "",
                                                  text: "Please review the airport load-test results.", date: Date().addingTimeInterval(4))
        var update = empty
        update.actionEvents = [
            event(.changed, source: due, taskID: original.id, due: "Friday"),
            event(.completed, source: unrelated, taskID: original.id),
            event(.completed, source: proposed, taskID: original.id),
            event(.completed, source: partial, taskID: original.id),
            event(.newAsk, source: suggestion, task: "Review the gateway rollback plan", quote: "Please review the gateway rollback plan."),
            event(.newAsk, source: actual, task: "Review the airport load-test results")
        ]
        try save(update, sources: [due, unrelated, proposed, partial, suggestion, actual])
        let revised = try library.projectActions(in: project, assignee: assignee).open
        try check(revised.count == 2 && revised.contains { $0.id == original.id && $0.kept && $0.due == "Friday" },
                  "A documented reschedule updates the same kept task, unrelated progress and suggestions leave it open, and a distinct ask arrives")
        let completion = ProjectStatusEvidence.Source(id: "YJ-COMPLETE", link: "",
                                                       text: "Yasin completed Ganesh’s STAGE validation review and shared his recommendation with the team.",
                                                       date: Date().addingTimeInterval(5))
        update.actionEvents = [event(.completed, source: completion, taskID: original.id, quote: "Yasin completed the review."),
                               event(.completed, source: completion, taskID: original.id)]
        try save(update, sources: [completion])
        try save(empty, sources: [completion])
        let completed = try restarted.projectActions(in: project, assignee: assignee)
        try check(completed.open.count == 1 && completed.closed.first?.resolution.reason == completion.text &&
                  completed.closed.first?.resolution.source == completion.id && completed.closed.first?.resolution.outcome == .done,
                  "Explicit completion closes the existing task and keeps its quoted source across later reports")
        guard let airport = completed.open.first else { throw MemoryError("Missing new airport task") }
        try library.resolveAction(airport, as: .ignored)
        let airportAgain = ProjectStatusEvidence.Source(id: "YJ-REWORD", link: "",
                                                         text: "Please check the airport load-test results.", date: Date().addingTimeInterval(6))
        update.actionEvents = [event(.newAsk, source: airportAgain, task: "Check the airport load-test results")]
        try save(update, sources: [airportAgain])
        let final = try restarted.projectActions(in: project, assignee: assignee)
        try check(final.open.isEmpty && final.closed.count == 2 &&
                  final.closed.contains { $0.resolution.outcome == .ignored },
                  "A reworded version of an ignored ask remains one closed task")
    }
}
