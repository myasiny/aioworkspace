import Foundation

@MainActor enum ActivityChecks {
    static func run(root: URL, check: (Bool, String) throws -> Void) throws {
        let project = MemoryProject(projectID: "activity-project", name: "Activity fixture", roots: [root.appendingPathComponent("Project").path], host: .local)
        let library = try LibraryStore(appData: root.appendingPathComponent("app"))
        library.setProjects([project], preferred: project.id)
        let activity = library.activity
        var job = try library.addText(title: "Draft note", text: "Fixture source")
        try check(activity.counts.queued == 1 && activity.counts.badge == .queued && activity.timeline.first?.state == .queued,
                  "Submitting a note publishes a queued notification and amber badge state")
        job.state = .processing
        try library.update(job)
        try check(activity.counts == ActivityCounts(failed: 0, queued: 0, processing: 1) && activity.counts.badge == .processing,
                  "The live badge moves from queued to processing")
        let before = activity.entries.count
        try library.update(job)
        try check(activity.entries.count == before, "Repeated metadata writes leave the notification history unchanged")
        job.state = .failed
        job.error = "Unable to read source"
        try library.update(job)
        try check(activity.counts.badge == .failed && activity.timeline.first?.detail == job.error, "A failed note adds a notification with its reason")
        var first = try library.addText(title: "First current note", text: "Fixture")
        var second = try library.addText(title: "Second current note", text: "Fixture")
        first.state = .processing; second.state = .processing
        try library.update(first); try library.update(second)
        let processing = activity.entries(for: .processing)
        let failed = activity.entries(for: .failed)
        try check(activity.counts.processing == 2 && activity.counts.failed == 1 &&
                  Set(processing.map { $0.title }) == Set([first.title, second.title]) &&
                  failed.count == 1 && failed.first?.destination == .note(job.id),
                  "Status filters show the exact current items and a failure links to its note ID")
        first.state = .complete; second.state = .complete
        try library.update(first); try library.update(second)
        job.state = .complete
        job.error = nil
        try library.update(job)
        try check(activity.counts.badge == .completed && activity.entries(for: .failed).isEmpty &&
                  activity.entries(for: nil).contains { $0.state == .failed },
                  "A successful retry clears the current failure filter and keeps the failure in All history")

        var repo = RepositoryConfig(name: "Fixture repo", location: "/fixture/git")
        let previous = repo
        activity.checking(repo, in: project)
        try check(activity.counts.processing == 1 && activity.timeline.contains { $0.title.hasPrefix("Checking repository") },
                  "Repository checks show current work without generating history on each poll")
        repo.message = "Could not read https://u:password123@example.invalid/repo"
        repo.lastSync = Date()
        activity.observeRepositories([repo], in: project)
        activity.repositoryFinished(repo, previous: previous, in: project)
        let repoFailure = activity.timeline.first { $0.title.contains("Repository update failed") }
        try check(activity.counts.failed == 1 && repoFailure?.detail?.contains("password123") == false &&
                  repoFailure?.destination == .repository(repo.id),
                  "Repository failures set the badge, link to the exact repo, and redact credentials")
        repo.lastSync = repo.lastSync?.addingTimeInterval(15)
        activity.observeRepositories([repo], in: project)
        try check(activity.entries(for: .failed).first?.date == repo.lastSync,
                  "A repeated repository failure shows the latest attempt time")
        let failing = repo
        repo.commit = "abcd123456"
        repo.message = "Up to date · abcd1234"
        activity.observeRepositories([repo], in: project)
        activity.repositoryFinished(repo, previous: failing, in: project)
        try check(activity.counts.failed == 0 && activity.timeline.contains { $0.title.contains("Repository updated") } &&
                  !activity.timeline.contains { $0.destination == .repository(repo.id) && $0.state == .failed },
                  "Successful repository updates remove the old failure from All and Failed")

        var queued = try library.addText(title: "Queued note", text: "Fixture")
        activity.report(.queued, in: project)
        activity.report(.processing, in: project)
        let all = activity.entries(for: nil)
        let allQueued = all.filter { $0.state == .queued }
        let allProcessing = all.filter { $0.state == .processing }
        try check(activity.counts.queued == 1 && activity.counts.processing == 1 &&
                  allQueued == activity.entries(for: .queued) && allQueued.first?.destination == .note(queued.id) &&
                  allProcessing == activity.entries(for: .processing) && allProcessing.first?.destination == .report,
                  "All and the status filters show the same current work without old queue transitions")

        activity.report(.queued, in: project)
        try check(activity.counts.queued == 2 && activity.counts.processing == 1 &&
                  activity.entries(for: .queued).contains { $0.destination == .report },
                  "A follow-up report is queued while the current report is still processing")
        activity.report(.completed, in: project)
        try check(activity.counts.queued == 2 && activity.entries(for: .processing).isEmpty,
                  "Completing one report leaves its follow-up queued")
        activity.report(.processing, in: project)
        activity.report(.completed, in: project)
        queued.state = .complete
        try library.update(queued)
        try check(activity.counts == ActivityCounts() &&
                  activity.entries(for: nil).allSatisfy { $0.state.isOutcome },
                  "With an empty queue, All shows only completed and failed history")
        let reopened = ActivityStore(file: library.appData.appendingPathComponent("activity.json"))
        try check(reopened.timeline.contains { $0.title == "Project report regenerated" && $0.destination == .report } &&
                  reopened.timeline.contains { $0.title == job.title && $0.state == .completed },
                  "Report and note completion notifications survive reopening")

        let date = Date()
        let fixture = (0..<125).map { i in
            ActivityEntry(key: "\(i)", projectID: "p", projectName: "Fixture", state: .completed,
                          title: "Update \(i)", date: date.addingTimeInterval(-Double(i) * 60))
        }
        let old = ActivityEntry(key: "old", projectID: "p", projectName: "Fixture", state: .completed,
                                title: "Expired", date: date.addingTimeInterval(-8 * 86400))
        let legacyFile = root.appendingPathComponent("legacy-activity.json")
        let legacyQueued = ActivityEntry(key: "legacy-queued", projectID: project.id, projectName: project.name,
                                         state: .queued, title: "Old queued row", date: date)
        let legacyProcessing = ActivityEntry(key: "legacy-processing", projectID: project.id, projectName: project.name,
                                             state: .processing, title: "Old processing row", date: date)
        try Disk.save([legacyQueued, legacyProcessing, fixture[0]], legacyFile)
        let migrated = ActivityStore(file: legacyFile)
        try check(migrated.timeline.map(\.key) == [fixture[0].key] && migrated.counts == ActivityCounts(),
                  "Saved queues and processing transitions from older versions do not reappear")
        migrated.setProjects([project])
        let manyQueued = (0...ActivityEntry.limit).map { _ in
            var note = queued
            note.id = UUID().uuidString
            note.state = .pending
            note.created = old.date
            return note
        }
        migrated.observeNotes(manyQueued, in: project)
        try check(migrated.entries(for: nil).count == ActivityEntry.limit &&
                  migrated.counts.queued == manyQueued.count &&
                  migrated.entries(for: .queued).count == manyQueued.count,
                  "The queued filter includes all current jobs even when the All feed is capped or jobs are old")

        let capped = ActivityEntry.recent([old] + fixture.reversed(), now: date)
        try check(capped.count == 100 && capped.first?.key == "0" && capped.last?.key == "99" &&
                  ActivityEntry.recent([old] + Array(fixture.prefix(10)), now: date).count == ActivityEntry.pageSize,
                  "The activity feed orders newest first and enforces the seven-day and 100-entry limits")
    }
}
