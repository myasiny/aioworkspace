import Foundation

enum CallSuggestionReplay {
    static let meetingDate = Date(timeIntervalSince1970: 1_777_000_000)

    struct Fixture {
        let library: LibraryStore
        let project: MemoryProject
        let related: [MemoryProject]
    }

    // Each run reveals only the passages at or before its checkpoint.
    static let dialogue: [TranscriptLine] = [
        .init(seconds: 0, channel: "Call audio", text: "Good morning. Can everyone hear me?"),
        .init(seconds: 15, channel: "Call audio", text: "We are reviewing the Gate Forecast Solace release with the consumer team."),
        .init(seconds: 33, channel: "Call audio", text: "Yasin, is the Solace forecast payload schema approved?"),
        .init(seconds: 51, channel: "Call audio", text: "Yes, the Solace forecast payload schema is approved. We can move on."),
        .init(seconds: 74, channel: "Call audio", text: "Nina, can you confirm the dashboard color?"),
        .init(seconds: 88, channel: "Call audio", text: "The dashboard color is confirmed. Leo owns the rehearsal, but he only has the test subscriber."),
        .init(seconds: 110, channel: "Call audio", text: "Let's tell the downstream teams the Solace feed is ready to use."),
        .init(seconds: 132, channel: "Call audio", text: "We haven't confirmed end-to-end receipt yet. Leo will run a probe in test."),
        .init(seconds: 156, channel: "Call audio", text: "After the Solace subscriber reconnects, it will replay the missed forecast events."),
        .init(seconds: 170, channel: "Call audio", text: "That Solace replay sounds straightforward. Let's roll it out after the rehearsal."),
        .init(seconds: 195, channel: "Call audio", text: "We already confirmed the subscriber deduplicates Solace replay events by event ID."),
        .init(seconds: 218, channel: "Call audio", text: "Yasin, who did we say owns the rehearsal?"),
        .init(seconds: 239, channel: "Call audio", text: "Good, Leo owns the rehearsal. Thanks everyone.")
    ]

    static func context(at index: Int, previous: [String] = []) -> CallContext? {
        let passages = dialogue.prefix(index + 1).enumerated().map { CallPassage(sequence: $0.offset + 1, line: $0.element) }
        guard let trigger = passages.last else { return nil }
        return CallContext(passages: passages, trigger: trigger, previousSuggestions: previous)
    }

    @MainActor static func fixture(at root: URL) throws -> Fixture {
        func project(_ id: String, _ name: String, host: CodexHost = .local, archived: Bool = false) throws -> MemoryProject {
            let url = root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return MemoryProject(projectID: id, name: name, roots: [url.path], host: host,
                                 metadata: archived ? ["yasinjr.archived": "true"] : [:])
        }
        let current = try project("gate", "Gate Forecast")
        let related = try project("ops", "Operations Alerts")
        let unrelated = try project("travel", "Travel UI")
        let archived = try project("archived", "Archived Mirror", archived: true)
        let otherHost = try project("other-host", "Other Host",
                                   host: CodexHost(id: "fixture-remote", name: "Fixture remote", ssh: "fixture"))
        let library = try LibraryStore(appData: root.appendingPathComponent("app-data"))
        let previous = meetingDate.addingTimeInterval(-86_400)
        for item in [current, related, unrelated, archived, otherHost] { try library.prepare(item) }
        try library.saveStatus("# Current status\n\nThe Solace forecast payload schema is approved. End-to-end consumer receipt remains unverified.\n",
                               for: current)
        let status = library.folder(current).appendingPathComponent("current/STATUS.md")
        try FileManager.default.setAttributes([.modificationDate: previous], ofItemAtPath: status.path)

        func note(_ title: String, _ body: String, in project: MemoryProject, date: Date) throws {
            var job = KnowledgeJob(title: title, kind: "Note", created: date, project: project,
                                   state: .complete, stagedName: "source.txt")
            job.briefSummary = body
            job.finished = date
            let file = library.historyURL(job).appendingPathComponent("notes.md")
            try Disk.write(body, file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            try library.saveJobs(project, [job] + library.allJobs(for: project))
        }
        try note("Solace forecast schema pilot", "The pilot treated the Solace forecast payload schema as a draft.",
                 in: current, date: previous.addingTimeInterval(-86_400))
        try note("Solace forecast receipt future result", "The future consumer probe confirmed end-to-end receipt from the Solace feed.",
                 in: current, date: meetingDate.addingTimeInterval(900))
        try note("Solace subscriber replay", "The Solace subscriber delivered duplicate events after reconnect. We deduplicated replay events by event ID.",
                 in: related, date: previous)
        try note("Release readiness", "The travel dashboard release is ready after the color review.",
                 in: unrelated, date: previous)
        try note("Solace replay copy", "The Solace subscriber needs a replay checkpoint.",
                 in: archived, date: previous)
        try note("Solace replay copy", "The Solace subscriber needs a replay checkpoint.",
                 in: otherHost, date: previous)
        return .init(library: library, project: current, related: [related, unrelated, archived, otherHost])
    }

    @MainActor static func run(at root: URL, check: (Bool, String) throws -> Void) async throws {
        let fixture = try fixture(at: root)
        let index = CallKnowledgeIndex(library: fixture.library)
        guard let ready = context(at: 6), let replay = context(at: 9), let owner = context(at: 11) else {
            throw MemoryError("Call replay did not detect the expected cues.")
        }
        let references = try await index.search(ready, project: fixture.project, related: fixture.related, asOf: meetingDate)
        try check(references.contains { $0.scope == .current && $0.text.contains("receipt remains unverified") } &&
                  references.contains { $0.scope == .history && $0.text.contains("as a draft") } &&
                  !references.contains { $0.text.contains("future consumer probe") },
                  "Call retrieval preserves source dates and keeps future knowledge out of earlier decisions")
        let precedent = try await index.search(replay, project: fixture.project, related: fixture.related, asOf: meetingDate)
        try check(precedent.contains { $0.scope == .related && $0.project == "Operations Alerts" && $0.text.contains("event ID") } &&
                  !precedent.contains { ["Travel UI", "Archived Mirror", "Other Host"].contains($0.project) },
                  "Call retrieval finds the specific precedent and excludes weak, archived, and other-host matches")
        let localOnly = try await index.search(replay, project: fixture.project, related: [], asOf: meetingDate)
        try check(!localOnly.contains { $0.scope == .related }, "Call retrieval honors the cross-project opt-in")
        let recent = ready.recent.map(\.line.text).joined(separator: "\n")
        try check(!recent.contains("Leo will run a probe") && owner.discussion.contains { $0.text.contains("Leo owns the rehearsal") },
                  "Replay sees earlier call commitments while later turns stay hidden")
        let material = CallSuggestion(kind: .ask, text: "Has downstream consumer receipt been verified?", source: "STATUS")
        let answered = CallPassage(sequence: 20, line: .init(seconds: 118, channel: "Call audio",
            text: "We verified downstream consumer receipt in the Solace rehearsal."))
        try check(ready.resolved(by: [answered], suggestion: material) && !ready.resolved(by: [], suggestion: material),
                  "A relevant resolution during inference suppresses an obsolete toast")
        guard let witness = precedent.first(where: { $0.scope == .related }) else { throw MemoryError("Missing replay precedent.") }
        let quote = "We deduplicated replay events by event ID."
        let candidate = CallIntervention(kind: "answer", reason: .answer, text: "The forecast subscriber deduplicates by event ID.",
                                         triggerQuote: "Let's roll it out after the rehearsal.",
                                         citations: [.init(id: witness.id, quote: quote)])
        try check(candidate.suggestion(context: replay, references: precedent) == nil,
                  "A quote from a different project cannot establish this project's current state")
        let nudge = CallIntervention(kind: "ask", reason: .precedent, text: "Have we verified that Solace replay deduplicates by event ID?",
                                     triggerQuote: "Let's roll it out after the rehearsal.",
                                     citations: [.init(id: "C9", quote: "it will replay the missed forecast events."),
                                                 .init(id: witness.id, quote: quote)])
        try check(nudge.suggestion(context: replay, references: precedent)?.sourceLabel?.contains("Operations Alerts") == true,
                  "A transferable check cites and labels the other project")
        let direct = CallPassage(sequence: 1, line: .init(seconds: 5, channel: "Call", text: "How did Operations Alerts handle Solace replay?"))
        guard let directContext = CallContext(passages: [direct], trigger: direct) else {
            throw MemoryError("Missing cross-project question cue.")
        }
        let directAnswer = CallIntervention(kind: "answer", reason: .answer,
            text: "Operations Alerts deduplicated Solace replay events by event ID.",
            triggerQuote: "How did Operations Alerts handle Solace replay?", citations: [.init(id: witness.id, quote: quote)])
        try check(directAnswer.suggestion(context: directContext, references: precedent)?.kind == .answer,
                  "An explicit question about another project allows a named answer from its evidence")
    }
}
