import Foundation
import Combine

enum ActivityState: String, Codable {
    case queued, processing, completed, failed

    var title: String { rawValue.capitalized }
    var isOutcome: Bool { self == .completed || self == .failed }

    init(_ state: JobState) {
        switch state {
        case .pending, .paused: self = .queued
        case .processing, .recording: self = .processing
        case .complete, .attached: self = .completed
        case .failed: self = .failed
        }
    }
}

enum ActivityDestination: Equatable {
    case note(String)
    case report
    case repository(String)
}

struct ActivityEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    let key: String
    let projectID: String
    let projectName: String
    let state: ActivityState
    let title: String
    let date: Date
    var detail: String? = nil

    var destination: ActivityDestination? {
        if key.hasPrefix("note:"), key.count > "note:".count {
            return .note(String(key.dropFirst("note:".count)))
        }
        if key == "report:\(projectID)" { return .report }
        let prefix = "repo:\(projectID):"
        if key.hasPrefix(prefix), key.count > prefix.count {
            return .repository(String(key.dropFirst(prefix.count)))
        }
        return nil
    }

    static let pageSize = 10
    static let limit = 100

    static func recent(_ entries: [Self], now: Date = Date()) -> [Self] {
        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        return Array(entries.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(limit))
    }
}

struct ActivityCounts: Equatable {
    var failed = 0
    var queued = 0
    var processing = 0

    var badge: ActivityState {
        if failed > 0 { return .failed }
        if queued > 0 { return .queued }
        if processing > 0 { return .processing }
        return .completed
    }
}

@MainActor final class ActivityStore: ObservableObject {
    @Published private(set) var entries: [ActivityEntry]
    @Published private(set) var counts = ActivityCounts()
    @Published private(set) var live: [ActivityEntry] = []
    private let file: URL
    private var activeProjects = Set<String>()
    private var notes: [String: [String: ActivityEntry]] = [:]
    private var reportStates: [String: ActivityEntry] = [:]
    private var queuedReports: [String: ActivityEntry] = [:]
    private var repositoryStates: [String: [String: ActivityEntry]] = [:]
    private var checkingRepositories: [String: ActivityEntry] = [:]

    init(file: URL) {
        self.file = file
        let saved = (try? Disk.load([ActivityEntry].self, file)) ?? []
        entries = ActivityEntry.recent(saved.filter { $0.state.isOutcome })
        for item in entries where item.key.hasPrefix("report:") && reportStates[item.projectID] == nil {
            reportStates[item.projectID] = item
        }
    }

    func setProjects(_ projects: [MemoryProject]) {
        activeProjects = Set(projects.filter { !$0.archived }.map(\.id))
        updateCounts()
    }

    func observeNotes(_ jobs: [KnowledgeJob], in project: MemoryProject) {
        let previous = notes[project.id] ?? [:]
        var next: [String: ActivityEntry] = [:]
        var events: [ActivityEntry] = []
        for job in jobs where job.state != .paused {
            let key = "note:\(job.id)"
            let state = ActivityState(job.state)
            if let old = previous[key], old.state == state {
                next[key] = old
                continue
            }
            let existing = entries.first { $0.key == key }
            if previous[key] == nil, let existing, existing.state == state {
                next[key] = existing
                continue
            }
            let date = previous[key] == nil ? (job.finished ?? job.created) : Date()
            let label = job.state == .attached ? "Attachment saved · \(job.title)" : job.title
            let item = entry(key, project, state, label, date: date, detail: state == .failed ? job.error : nil)
            next[key] = item
            events.append(item)
        }
        guard previous != next else { return }
        notes[project.id] = next
        append(events)
        updateCounts()
    }

    func removeNote(_ id: String, in project: MemoryProject) {
        let next = entries.filter { $0.projectID != project.id || $0.key != "note:\(id)" }
        if next != entries {
            entries = next
            try? Disk.save(entries, file)
        }
    }

    func report(_ state: ActivityState, in project: MemoryProject, detail: String? = nil) {
        let title: String
        switch state {
        case .queued: title = "Project report queued"
        case .processing: title = "Updating project report"
        case .completed: title = "Project report regenerated"
        case .failed: title = "Project report failed"
        }
        let item = entry("report:\(project.id)", project, state, title, detail: detail)
        if state == .queued {
            queuedReports[project.id] = item
        } else {
            if state == .processing { queuedReports[project.id] = nil }
            reportStates[project.id] = item
        }
        append([item])
        updateCounts()
    }

    func clearReportWork(in project: MemoryProject) {
        queuedReports[project.id] = nil
        if reportStates[project.id]?.state == .processing { reportStates[project.id] = nil }
        updateCounts()
    }

    var timeline: [ActivityEntry] {
        let currentFailures = Set(live.lazy.filter { $0.state == .failed }.map(\.key))
        let history = ActivityEntry.recent(entries.filter { item in
            guard item.state == .failed else { return true }
            if case .repository = item.destination { return false }
            return !currentFailures.contains(item.key)
        })
        return Array((live + history).prefix(ActivityEntry.limit))
    }

    func entries(for state: ActivityState?) -> [ActivityEntry] {
        guard let state else { return timeline }
        return live.filter { $0.state == state }
    }

    func isCurrent(_ entry: ActivityEntry) -> Bool { live.contains { $0.id == entry.id } }

    func observeRepositories(_ repositories: [RepositoryConfig], in project: MemoryProject) {
        var failures: [String: ActivityEntry] = [:]
        for repo in repositories where repo.enabled && !repo.archived {
            guard let message = repo.message, !message.hasPrefix("Up to date"), let date = repo.lastSync else { continue }
            let key = repoKey(repo, project)
            if let existing = repositoryStates[project.id]?[key], existing.detail == safeDetail(message), existing.date == date {
                failures[key] = existing
            } else {
                failures[key] = entry(key, project, .failed, "Repository update failed · \(repo.name)", date: date, detail: message)
            }
        }
        if repositoryStates[project.id] != failures {
            repositoryStates[project.id] = failures
            updateCounts()
        }
    }

    func checking(_ repo: RepositoryConfig, in project: MemoryProject) {
        let key = repoKey(repo, project)
        checkingRepositories[key] = entry(key, project, .processing, "Checking repository · \(repo.name)")
        updateCounts()
    }

    func repositoryFinished(_ repo: RepositoryConfig, previous: RepositoryConfig, in project: MemoryProject) {
        let key = repoKey(repo, project)
        checkingRepositories[key] = nil
        if let message = repo.message, !message.hasPrefix("Up to date") {
            if previous.message != message {
                append([entry(key, project, .failed, "Repository update failed · \(repo.name)", detail: message)])
            }
        } else if let commit = repo.commit, previous.commit != commit || previous.message?.hasPrefix("Up to date") == false {
            let title = previous.commit == commit ? "Repository sync recovered" : "Repository updated"
            append([entry(key, project, .completed, "\(title) · \(repo.name)", detail: "\(repo.branch) · \(commit.prefix(8))")])
        }
        updateCounts()
    }

    private func repoKey(_ repo: RepositoryConfig, _ project: MemoryProject) -> String {
        "repo:\(project.id):\(repo.id)"
    }

    private func entry(_ key: String, _ project: MemoryProject, _ state: ActivityState, _ title: String,
                       date: Date = Date(), detail: String? = nil) -> ActivityEntry {
        ActivityEntry(key: key, projectID: project.id,
                      projectName: String(ChatMemory.redact(project.name).prefix(160)), state: state,
                      title: String(ChatMemory.redact(title).prefix(200)), date: date, detail: detail.flatMap(safeDetail))
    }

    private func safeDetail(_ detail: String) -> String? {
        let text = ChatMemory.redact(detail)
            .replacingOccurrences(of: #"(?i)(https?://)[^/\s@]+@"#, with: "$1[credential redacted]@", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
        return text.isEmpty ? nil : String(text.prefix(380))
    }

    private func append(_ additions: [ActivityEntry]) {
        let outcomes = additions.filter { $0.state.isOutcome }
        guard !outcomes.isEmpty else { return }
        let next = ActivityEntry.recent(outcomes + entries)
        guard next != entries else { return }
        entries = next
        try? Disk.save(entries, file)
    }

    private func updateCounts() {
        var work = checkingRepositories.values.filter { activeProjects.contains($0.projectID) }
        for projectID in activeProjects {
            if let jobs = notes[projectID] { work.append(contentsOf: jobs.values.filter { $0.state != .completed }) }
            if let repositories = repositoryStates[projectID] {
                work.append(contentsOf: repositories.values.filter { checkingRepositories[$0.key] == nil })
            }
            if let report = reportStates[projectID], report.state != .completed { work.append(report) }
            if let queued = queuedReports[projectID] { work.append(queued) }
        }
        let ordered = work.sorted { $0.date > $1.date }
        if live != ordered { live = ordered }
        var current = ActivityCounts()
        for item in work {
            switch item.state {
            case .failed: current.failed += 1
            case .queued: current.queued += 1
            case .processing: current.processing += 1
            case .completed: break
            }
        }
        if counts != current { counts = current }
    }
}
