import Foundation

@MainActor enum AIInsightChecks {
    static func run(root: URL, check: (Bool, String) throws -> Void) throws {
        var app = AppSettings(); app.aiModel = "test-model"; app.aiEffort = "high"
        var settings = ProjectSettings()
        try check(AIConfiguration.effective(app: app, project: settings) == AIConfiguration(model: "test-model", effort: "high"), "Project AI settings inherit app model and effort by default")
        settings.aiModel = "other-model"
        try check(AIConfiguration.effective(app: app, project: settings) == AIConfiguration(model: "other-model", effort: "high"), "A project can override its model while inheriting app effort")
        settings.aiEffort = ""
        try check(AIConfiguration.effective(app: app, project: settings).effort.isEmpty, "An explicit Codex-setting choice is distinct from app inheritance")
        let saved = try Disk.decoder.decode(ProjectSettings.self, from: Disk.encoder.encode(settings))
        try check(saved.aiModel == settings.aiModel && saved.aiEffort == "", "Project model overrides and explicit default effort survive settings reload")
        let older = try Disk.decoder.decode(AppSettings.self, from: Data("{}".utf8))
        try check(older.aiModel.isEmpty && older.aiEffort.isEmpty, "Older app settings retain their existing Codex model defaults")
        let model = AIModelInfo(["model": "test-model", "displayName": "Test model", "defaultReasoningEffort": "low", "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]])!
        var invalid = false
        do { try AIConfiguration(model: "test-model", effort: "ultra").validate(models: [model], defaultModel: "test-model") } catch { invalid = true }
        try check(invalid && model.efforts == ["low", "high"], "The live model catalog constrains supported efforts and rejects invalid inherited combinations")
        var usage = AccountUsageSnapshot()
        usage.applyLimits(["rateLimitsByLimitId": ["codex": ["limitId": "codex", "primary": ["usedPercent": 25, "windowDurationMins": 300, "resetsAt": 1_800_000_000]]]])
        try check(usage.windows.first?.remainingPercent == 75 && usage.windows.first?.title.contains("5-hour") == true && usage.windows.first?.resets != nil, "Quota windows show remaining usage and server reset dates")
        usage.applyLimits(["rateLimits": ["individualLimit": ["remainingPercent": 92, "resetsAt": 1_800_000_000]]])
        try check(usage.windows.count == 1 && usage.windows[0].remainingPercent == 92 && usage.windows[0].title.contains("allocation"), "Enterprise workspace allocations display even without hourly quota windows")
        usage.applyTokens(["summary": ["lifetimeTokens": NSNull(), "peakDailyTokens": 4321]])
        try check(usage.lifetimeTokens == nil && usage.peakDailyTokens == 4321 && AITokenUsage([:]) == nil, "Unavailable usage remains unknown rather than being invented as zero")
        usage.applyLimits(["ordinaryUsageAllowed": false, "rateLimits": ["individualLimit": ["remainingPercent": 100]]])
        try check(usage.restriction != nil, "Backend usage restrictions are not inferred away from a remaining percentage")
        let usageFixture = #"""
        {"threadId":"fixture","nativeUsageUsdMicros":24980000,"estimatedUsageUsdMicros":25000000,"estimatedUsageCreditsMicros":0,"groups":[
          {"model":"model-a","reasoningEffort":"high","speed":"standard","estimatedUsageCreditsMicros":0,"totalTokens":100},
          {"model":"model-a","reasoningEffort":"high","speed":"other","estimatedUsageCreditsMicros":0,"totalTokens":25},
          {"model":"model-b","reasoningEffort":"low","speed":"other","estimatedUsageCreditsMicros":0,"totalTokens":75}
        ]}
        """#
        let chatUsage = try Disk.decoder.decode(CodexChatUsage.self, from: Data(usageFixture.utf8))
        try check(chatUsage.nativeUsageUsdMicros == 24980000 && !chatUsage.usesCreditShares &&
                  chatUsage.shares(for: .model).first?.fraction == 0.625 &&
                  chatUsage.shares(for: .speed).allSatisfy { $0.fraction == 0.5 },
                  "Live Codex chat usage preserves reported spend and groups token shares by model, effort, and speed")
        let creditFixture = usageFixture.replacingOccurrences(of: "\"estimatedUsageCreditsMicros\":0,\"totalTokens\":100",
                                                              with: "\"estimatedUsageCreditsMicros\":100000,\"totalTokens\":100")
        let creditUsage = try Disk.decoder.decode(CodexChatUsage.self, from: Data(creditFixture.utf8))
        try check(creditUsage.usesCreditShares && creditUsage.shares(for: .model).count == 1 &&
                  creditUsage.shares(for: .model).first?.fraction == 1,
                  "Codex credit shares use reported credit amounts when available")
        let project = MemoryProject(projectID: "insights", name: "Insights", roots: [root.appendingPathComponent("Project").path], host: .local)
        let library = try LibraryStore(appData: root.appendingPathComponent("app")); library.setProjects([project], preferred: project.id)
        let before = library.status(project)
        var job = try library.addText(title: "A long input title", text: "Evidence")
        let id = job.id
        let doc = StructuredKnowledge(title: "Concise finding", summary: "The research established a dated finding.", highlights: [], attendees: [], decisions: [], actions: [], topics: [], openQuestions: [], currentState: "Finding at source date.", warnings: [], tldr: ["A useful dated finding."], suggestions: ["Check the research finding."])
        job = try library.commit(doc, job: job, extracted: ExtractedSource(text: "Evidence", complete: true, notice: nil))
        try check(library.briefing(project).contains("A useful dated finding") && library.status(project) == before, "Saved knowledge automatically fills the project briefing while confirmed status stays separate")
        try library.saveStatus("# Current status\n\nThe team confirmed the launch date.\n\nPlease approve the pilot budget by Friday. Travel approval is not required. Is travel approval required? We might need budget approval.\n", for: project)
        for index in 1...3 {
            var later = try library.addText(title: "Later source \(index)", text: "Later evidence")
            later.created = job.created.addingTimeInterval(Double(index)); try library.update(later)
            _ = try library.commit(doc, job: later, extracted: ExtractedSource(text: "Later evidence", complete: true, notice: nil))
        }
        let evidence = try library.projectStatusEvidence(for: project)
        try check(evidence.sources.count == 5 && evidence.links[job.reference] == "../history/\(job.id)/notes.md",
                  "The status report receives confirmed status and every saved source, including older notes")
        let report = ProjectStatusReport(standing: [.init(text: "The launch date is confirmed.", sources: ["Confirmed status"])],
                                         completed: [.init(text: "The team recorded its initial research.", sources: [job.reference])],
                                         blocked: [], next: [],
                                         handoff: .init(progress: [.init(text: "The research workstream has a dated finding with a linked source.", sources: [job.reference])],
                                                        decisions: [], risks: [], actions: []))
        try library.saveProjectStatus(report, evidence: evidence, for: project)
        let legacyJobs = try library.allJobs(for: project)
        try check(library.projectStatusNeedsUpdate(for: project, jobs: legacyJobs) &&
                  !library.projectStatusNeedsUpdate(for: project, jobs: legacyJobs, includeMissingSections: false),
                  "An existing briefing loads and gains its Quick summary when the project is viewed")

        func quickSummary(askQuote: String? = nil) -> ProjectStatusReport.QuickSummary {
            let local = [job.reference]
            let confirmed = ["Confirmed status"]
            return .init(description: [.init(text: "validates the launch workflow with a pilot.", sources: local)],
                         phase: [.init(text: "test and demo", sources: confirmed)],
                         scope: [],
                         dataSource: [.init(text: "The team uses dated pilot records.", sources: local)],
                         solution: [.init(text: "The pilot compares each step with the launch plan.", sources: local)],
                         output: [.init(text: "The pilot will produce a list of gaps.", sources: local)],
                         features: [],
                         status: [.init(text: "The launch date is confirmed. The budget needs approval.", sources: confirmed)],
                         next: [.init(text: "Review the pilot plan.", sources: local)],
                         decisionNeeded: askQuote.map {
                            [.init(source: "Confirmed status", quote: $0)]
                         } ?? [])
        }
        let noAsk = quickSummary().markdown(projectName: project.name, evidence: evidence)
        let fabricatedAsk = quickSummary(askQuote: "Please approve immediately.").markdown(projectName: project.name, evidence: evidence)
        let negativeAsk = quickSummary(askQuote: "Travel approval is not required.").markdown(projectName: project.name, evidence: evidence)
        let question = quickSummary(askQuote: "The team confirmed the launch date.").markdown(projectName: project.name, evidence: evidence)
        let openQuestion = quickSummary(askQuote: "Is travel approval required?").markdown(projectName: project.name, evidence: evidence)
        let tentativeAsk = quickSummary(askQuote: "We might need budget approval.").markdown(projectName: project.name, evidence: evidence)
        try check([noAsk, fabricatedAsk, negativeAsk, question, openQuestion, tentativeAsk]
                  .allSatisfy { !$0.contains("Decision Needed") },
                  "Quick summary hides absent, invented, negated, and non-request decision text")
        var withQuickSummary = report
        withQuickSummary.quickSummary = quickSummary(askQuote: "Please approve the pilot budget by Friday.")
        try library.saveProjectStatus(withQuickSummary, evidence: evidence, for: project)
        let savedReport = library.savedProjectStatus(for: project)!
        let compact = savedReport.quickSummaryMarkdown ?? ""
        let summary = QuickSummaryContent(markdown: compact)
        try check(summary.bodyMarkdown.hasPrefix("**Insights** validates the launch workflow with a pilot.\n\nCurrent phase is test and demo.") &&
                  summary.bodyMarkdown.contains("**Data Source:** The team uses dated pilot records.") &&
                  summary.bodyMarkdown.contains("**Solution:** The pilot compares each step with the launch plan.") &&
                  summary.bodyMarkdown.contains("**Output:** The pilot will produce a list of gaps.") &&
                  summary.bodyMarkdown.contains("**Status:** The launch date is confirmed.") &&
                  summary.bodyMarkdown.contains("**Next:** Review the pilot plan.") &&
                  summary.bodyMarkdown.contains("**Decision Needed:** Please approve the pilot budget by Friday.") &&
                  !summary.bodyMarkdown.contains("**Scope:**") && !summary.bodyMarkdown.contains("**Features:**") &&
                  !summary.bodyMarkdown.contains("]("),
                  "Quick Summary leads with project purpose and phase, then shows supported details and a documented decision")
        try check(summary.references == ["[\(job.reference)](../history/\(job.id)/notes.md)", "[Confirmed status](STATUS.md)"],
                  "Quick Summary puts each distinct, valid source link in the footer in first-use order")
        try check(summary.clipboardText.hasPrefix("Quick Summary\n\nInsights validates the launch workflow with a pilot.\n\nCurrent phase is test and demo.") &&
                  summary.clipboardText.contains("Output: The pilot will produce a list of gaps.") &&
                  summary.clipboardText.hasSuffix("References · \(job.reference), Confirmed status") &&
                  !summary.clipboardText.contains("**") && !summary.clipboardText.contains("../history"),
                  "Copy includes the project overview and source IDs in readable plain text")
        let legacySummary = QuickSummaryContent(markdown: """
            **Say this**

            Pilot notes include a literal \\[tag\\] and a bullet · value. · [Confirmed status](STATUS.md)
            - **My next move** — Review the plan. · [Confirmed status](STATUS.md)
            - **I’m waiting on** — Send the test run. · [Action updates](ACTIONS.json)
            """)
        try check(legacySummary.bodyMarkdown.contains("**Currently**") &&
                  legacySummary.bodyMarkdown.contains("**Next action**") && legacySummary.bodyMarkdown.contains("**Waiting on**") &&
                  legacySummary.clipboardText.contains("a literal [tag] and a bullet · value.") &&
                  legacySummary.references == ["[Confirmed status](STATUS.md)", "[Action updates](ACTIONS.json)"],
                  "Existing summaries adopt the new labels and footer without regenerating the report")
        try check(savedReport.markdown.contains("[Confirmed status](STATUS.md)") && savedReport.markdown.contains("../history/\(job.id)/notes.md") && savedReport.markdown.contains("No active blocker is documented."),
                  "The rollup links to canonical sources and labels an empty blocker section")
        let handoffFile = library.folder(project).appendingPathComponent("current/HANDOFF.md")
        try check(savedReport.handoffMarkdown == (try Disk.read(handoffFile)) && savedReport.handoffMarkdown?.contains("../history/\(job.id)/notes.md") == true,
                  "The detailed handoff publishes the same verified links as the compact report")
        withQuickSummary.documentation = [
            .init(title: "Artifact Locations", markdown: "| Artifact | Location |\n| --- | --- |\n| Findings | `history/` |",
                  sources: [job.reference]),
            .init(title: "Processing Steps", markdown: "1. Read the research note.\n2. Check the confirmed launch date.",
                  sources: [job.reference, "Confirmed status"])
        ]
        try library.saveProjectStatus(withQuickSummary, evidence: evidence, for: project)
        let documentedReport = library.savedProjectStatus(for: project)!
        let documentation = QuickSummaryContent(markdown: documentedReport.handoffMarkdown ?? "")
        try check(documentedReport.usesProjectDocumentation == true &&
                  documentation.bodyMarkdown.contains("## Artifact Locations") &&
                  documentation.bodyMarkdown.contains("1. Read the research note.") &&
                  !documentation.bodyMarkdown.contains("## References") &&
                  documentation.references == summary.references &&
                  documentedReport.handoffMarkdown == (try Disk.read(handoffFile)),
                  "Project Documentation preserves technical Markdown and collects validated, distinct references")
        var invalidDocumentation = withQuickSummary
        invalidDocumentation.documentation = [.init(title: "Example", markdown: "Unverified detail", sources: ["unknown"])]
        var rejectedDocumentation = false
        do { try library.saveProjectStatus(invalidDocumentation, evidence: evidence, for: project) }
        catch { rejectedDocumentation = true }
        try check(rejectedDocumentation && library.savedProjectStatus(for: project)?.handoffMarkdown == documentedReport.handoffMarkdown,
                  "Unsupported documentation citations preserve the last good documentation")
        let legacyNote = NoteReadingContent(markdown: library.read(job), fallbackTitle: job.title)
        try check(legacyNote.title == doc.title && legacyNote.keyPoints.contains("A useful dated finding.") &&
                  legacyNote.projectContext.isEmpty && legacyNote.sourceSummary.contains(doc.summary) &&
                  legacyNote.sourceSummary.contains("Check the research finding."),
                  "Legacy notes keep their key points, source history and suggested steps in the two-tab layout")
        var contextualNote = doc
        contextualNote.projectContext = "This result supports the pilot in \(job.reference)."
        contextualNote.companyStatus = "Searched for the pilot in company mail."
        contextualNote.companyFindings = [.init(source: "[Pilot update](https://example.com/pilot)",
                                              explanation: "The pilot will check the workflow.",
                                              reasoning: "It shows what the test covers.",
                                              incorporation: "The project context records the scope.")]
        let view = NoteReadingContent(markdown: contextualNote.markdown(job: job), fallbackTitle: job.title)
        try check(view.projectContext == contextualNote.projectContext &&
                  !view.sourceSummary.contains("Searched for the pilot") &&
                  view.companyContext.contains("Searched for the pilot") &&
                  view.companyContext.contains("**Reasoning** — It shows what the test covers.") &&
                  view.companyContext.contains("**Incorporation** — The project context records the scope.") &&
                  view.references == "[Pilot update](https://example.com/pilot)",
                  "The note layout preserves contextual interpretation, company search details and source links")
        var previousFormat = documentedReport
        previousFormat.usesProjectOverviewSummary = nil
        let savedReportFile = library.folder(project).appendingPathComponent("current/PSR.json")
        try Disk.save(previousFormat, savedReportFile)
        try check(library.savedProjectStatus(for: project)?.quickSummaryMarkdown == previousFormat.quickSummaryMarkdown &&
                  library.projectStatusNeedsUpdate(for: project, jobs: legacyJobs) &&
                  !library.projectStatusNeedsUpdate(for: project, jobs: legacyJobs, includeMissingSections: false),
                  "Opening an existing project can refresh the Quick Summary format while keeping the cached report readable")
        try Disk.save(documentedReport, savedReportFile)
        let pending = try library.addText(title: "Follow-up evidence", text: "A new project update")
        let beforeCommit = try library.allJobs(for: project)
        try check(!library.projectStatusNeedsUpdate(for: project, jobs: beforeCommit), "Pending sources do not trigger a report refresh")
        _ = try library.commit(doc, job: pending, extracted: ExtractedSource(text: "A new project update", complete: true, notice: nil))
        let afterCommit = try library.allJobs(for: project)
        try check(library.projectStatusNeedsUpdate(for: project, jobs: afterCommit), "A completed source invalidates the cached report")
        let invalidReport = ProjectStatusReport(standing: [], completed: [], blocked: [], next: [],
            handoff: .init(progress: [.init(text: "Unverified detail", sources: ["unknown"])], decisions: [], risks: [], actions: []))
        var rejectedReport = false
        do { try library.saveProjectStatus(invalidReport, evidence: evidence, for: project) }
        catch { rejectedReport = true }
        try check(rejectedReport && library.savedProjectStatus(for: project)?.markdown == savedReport.markdown,
                  "An invalid citation does not overwrite the last good report")
        try library.saveStatus("# Current status\n\nThe launch date changed.\n", for: project)
        try check(try library.projectStatusEvidence(for: project).revision != savedReport.revision,
                  "Confirmed status changes mark the cached rollup as stale")
        try check(job.id == id && job.conciseName == doc.title && job.briefSummary == doc.summary && job.chatName().contains(job.reference), "Existing UUIDs become concise searchable references without duplicating identities")
        try check(job.managedChatName(existing: job.kind + ": Old title") == job.chatName() && job.managedChatName(existing: "My custom Codex title") == nil, "Legacy generated chat labels are upgraded while user-written Codex names stay intact")
        try check((try Disk.read(library.folder(project).appendingPathComponent("current/CONTEXT.md"))).contains(job.reference), "Codex's shared context supports lookup by exact note reference")
        var old = job; old.displayName = nil; old.briefSummary = nil; try library.update(old)
        let notes = try Disk.read(library.historyURL(job).appendingPathComponent("notes.md"))
        try library.enrichJobLabels(for: project)
        let enriched = try library.allJobs(for: project).first { $0.id == job.id }!
        try check(enriched.id == id && enriched.displayName == doc.title && (try Disk.read(library.historyURL(job).appendingPathComponent("notes.md"))) == notes, "Legacy jobs gain labels and summaries without rewriting their canonical notes")
        var first = enriched; first.threadID = "shared"; first.aiExecution = AIExecution(usage: AITokenUsage(["totalTokens": 100])); try library.update(first)
        var second = try library.addText(title: "Retry fixture", text: "Evidence")
        second.threadID = "shared"; second.aiExecution = AIExecution(usage: AITokenUsage(["totalTokens": 150])); try library.update(second)
        let recorded = library.recordedUsage(for: project)
        try check(recorded.tokens == 150 && recorded.recorded == 1, "Project token totals count a shared processing chat once, preserving its newest cumulative usage")
    }
}
