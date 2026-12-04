import Foundation

struct AIConfiguration: Codable, Hashable {
    var model = ""
    var effort = ""
    static func effective(app: AppSettings, project: ProjectSettings) -> Self {
        Self(model: project.aiModel ?? app.aiModel, effort: project.aiEffort ?? app.aiEffort)
    }
    var configOverrides: [String: Any] {
        var values: [String: Any] = ["thread_unload_delay_secs": 0]
        if !effort.isEmpty { values["model_reasoning_effort"] = effort }
        return values
    }
    func validate(models: [AIModelInfo], defaultModel: String) throws {
        let slug = model.isEmpty ? defaultModel : model
        if !effort.isEmpty, let info = models.first(where: { $0.id == slug }), !info.efforts.contains(effort) {
            throw MemoryError("\(info.name) does not support \(effort) effort. Choose a supported effort in Settings.")
        }
    }
}
struct AIModelInfo: Identifiable, Equatable {
    var id: String
    var name: String
    var efforts: [String]
    var defaultEffort: String
    init?(_ value: [String: Any]) {
        guard let model = value["model"] as? String else { return nil }
        id = model; name = value["displayName"] as? String ?? model
        efforts = (value["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
        defaultEffort = value["defaultReasoningEffort"] as? String ?? ""
    }
}
struct AITokenUsage: Codable, Hashable {
    var input: Int64
    var cached: Int64
    var output: Int64
    var reasoning: Int64
    var total: Int64
    init?(_ value: [String: Any]) {
        guard let total = value["totalTokens"] as? NSNumber else { return nil }
        self.total = max(0, total.int64Value)
        input = max(0, (value["inputTokens"] as? NSNumber)?.int64Value ?? 0)
        cached = max(0, (value["cachedInputTokens"] as? NSNumber)?.int64Value ?? 0)
        output = max(0, (value["outputTokens"] as? NSNumber)?.int64Value ?? 0)
        reasoning = max(0, (value["reasoningOutputTokens"] as? NSNumber)?.int64Value ?? 0)
    }
}
struct AIExecution: Codable, Hashable {
    var model: String?
    var effort: String?
    var usage: AITokenUsage?
    var chatName: String?
}
struct UsageWindow: Identifiable, Equatable {
    var id: String
    var title: String
    var usedPercent: Double
    var resets: Date?
    var remainingPercent: Int { Int((100 - usedPercent).rounded()) }
}
struct AccountUsageSnapshot: Equatable {
    var windows: [UsageWindow] = []
    var lifetimeTokens: Int64?
    var peakDailyTokens: Int64?
    var checked: Date?
    var limitsError: String?
    var tokensError: String?
    var restriction: String?
    mutating func applyLimits(_ response: [String: Any]) {
        let buckets = response["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        let snapshots = buckets.isEmpty ? [response["rateLimits"] as? [String: Any] ?? [:]] : buckets.keys.sorted().compactMap { buckets[$0] }
        var result: [UsageWindow] = []
        for (index, snapshot) in snapshots.enumerated() {
            let name = snapshot["limitName"] as? String ?? snapshot["limitId"] as? String ?? "Codex"
            for key in ["primary", "secondary"] {
                guard let window = snapshot[key] as? [String: Any], let used = window["usedPercent"] as? NSNumber else { continue }
                let minutes = (window["windowDurationMins"] as? NSNumber)?.intValue
                let duration = minutes.map { $0 % 1440 == 0 ? "\($0 / 1440)-day" : $0 % 60 == 0 ? "\($0 / 60)-hour" : "\($0)-minute" } ?? key
                result.append(UsageWindow(id: "\(index)-\(key)", title: "\(name) · \(duration)", usedPercent: min(100, max(0, used.doubleValue)), resets: (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }))
            }
            if let allocation = snapshot["individualLimit"] as? [String: Any], let remaining = allocation["remainingPercent"] as? NSNumber {
                result.append(UsageWindow(id: "\(index)-allocation", title: "\(name) · workspace allocation", usedPercent: min(100, max(0, 100 - remaining.doubleValue)), resets: (allocation["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }))
            }
        }
        windows = result; limitsError = nil
        restriction = response["ordinaryUsageAllowed"] as? Bool == false || snapshots.contains(where: { $0["spendControlReached"] as? Bool == true || $0["rateLimitReachedType"] as? String != nil }) ? "Codex reports a usage restriction. Quota percentages do not confirm availability." : nil
    }
    mutating func applyTokens(_ response: [String: Any]) {
        let summary = response["summary"] as? [String: Any] ?? [:]
        lifetimeTokens = (summary["lifetimeTokens"] as? NSNumber)?.int64Value
        peakDailyTokens = (summary["peakDailyTokens"] as? NSNumber)?.int64Value
        tokensError = nil
    }
}

struct CodexChatUsage: Decodable {
    enum Dimension: String, CaseIterable, Identifiable {
        case model = "Model", effort = "Effort", speed = "Speed"
        var id: Self { self }
    }

    struct Group: Decodable {
        let model: String?
        let reasoningEffort: String?
        let speed: String?
        let estimatedUsageCreditsMicros: Int64
        let totalTokens: Int64?

        func value(_ dimension: Dimension) -> String {
            switch dimension {
            case .model: model ?? "Unknown"
            case .effort: reasoningEffort ?? "Unknown"
            case .speed: speed ?? "Unknown"
            }
        }
    }

    struct Share: Identifiable {
        let name: String
        let fraction: Double
        var id: String { name }
    }

    let threadId: String
    let nativeUsageUsdMicros: Int64?
    let estimatedUsageUsdMicros: Int64?
    let estimatedUsageCreditsMicros: Int64
    let groups: [Group]

    var usesCreditShares: Bool { groups.contains { $0.estimatedUsageCreditsMicros > 0 } }

    func shares(for dimension: Dimension, label: (String) -> String = { $0 }) -> [Share] {
        var amounts: [String: Double] = [:]
        let credits = usesCreditShares
        for group in groups {
            let amount = credits ? group.estimatedUsageCreditsMicros : group.totalTokens ?? 0
            if amount > 0 { amounts[label(group.value(dimension)), default: 0] += Double(amount) }
        }
        let total = amounts.values.reduce(0, +)
        return amounts.map { Share(name: $0.key, fraction: $0.value / total) }
            .sorted { $0.fraction == $1.fraction ? $0.name < $1.name : $0.fraction > $1.fraction }
    }
}

extension CodexClient {
    func aiCatalog(cwd: String? = nil) async throws -> (models: [AIModelInfo], defaults: AIConfiguration) {
        try await connect()
        var models: [AIModelInfo] = []; var cursor: String?; var seen = Set<String>()
        repeat {
            var params: [String: Any] = ["limit": 100, "includeHidden": false]
            if let cursor { params["cursor"] = cursor }
            let response = try await request("model/list", params)
            models += (response["data"] as? [[String: Any]] ?? []).compactMap(AIModelInfo.init)
            cursor = response["nextCursor"] as? String
            if let cursor, !seen.insert(cursor).inserted { throw MemoryError("Codex repeated a model-list cursor.") }
        } while cursor != nil
        var params: [String: Any] = ["includeLayers": false]
        if let cwd { params["cwd"] = cwd }
        let config = try await request("config/read", params)["config"] as? [String: Any] ?? [:]
        return (models, AIConfiguration(model: config["model"] as? String ?? "", effort: config["model_reasoning_effort"] as? String ?? ""))
    }
    func accountLimits() async throws -> [String: Any] { try await connect(); return try await request("account/rateLimits/read") }
    func accountTokenActivity() async throws -> [String: Any] { try await connect(); return try await request("account/usage/read") }
    func chatUsage(_ threadID: String) async throws -> CodexChatUsage? {
        try await connect()
        let result = try await request("account/usage/read", ["threadId": threadID])
        guard let payload = result["threadUsage"] as? [String: Any] else { return nil }
        let usage = try Disk.decoder.decode(CodexChatUsage.self, from: JSONSerialization.data(withJSONObject: payload))
        guard usage.threadId == threadID else { throw MemoryError("Codex returned usage for a different chat.") }
        return usage
    }
    func setChatName(_ id: String, name: String) async throws {
        try await connect(); _ = try await request("thread/name/set", ["threadId": id, "name": name])
    }
}

extension KnowledgeJob {
    var reference: String { "YJ-" + id.replacingOccurrences(of: "-", with: "").prefix(12).uppercased() }
    var conciseName: String { displayName ?? title }
    func managedChatName(existing: String) -> String? {
        existing.isEmpty || existing.hasPrefix(kind + ":") || existing.hasPrefix(reference + " · ") ? chatName() : nil
    }
    func chatName(title: String? = nil) -> String {
        let name = (title ?? conciseName).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return reference + " · " + String(name.prefix(75))
    }
}

extension LibraryStore {
    func briefing(_ project: MemoryProject) -> String {
        (try? Disk.read(folder(project).appendingPathComponent("current/BRIEFING.md"))) ?? "No saved knowledge yet. Import a source or sync completed Codex chats."
    }
    func refreshBriefing(for project: MemoryProject) throws {
        let jobs = try allJobs(for: project).filter { $0.state == .complete }.sorted { $0.created > $1.created }
        let recent = jobs.prefix(5).map { job in
            let file = historyURL(job).appendingPathComponent("knowledge.json")
            let knowledge = job.notesEdited == true ? nil : try? Disk.load(StructuredKnowledge.self, file)
            return (job: job, knowledge: knowledge)
        }
        var text = "Updated: \(Date().ISO8601Format()) · \(jobs.count) saved source\(jobs.count == 1 ? "" : "s")\n\n"
        if jobs.isEmpty { text += "No saved knowledge yet. Import a source or sync completed Codex chats.\n" }
        else { text += "Latest saved findings, with source dates. Chat-reported work remains a report until verified. Confirmed status is kept separately below.\n" }
        for (job, knowledge) in recent {
            let notes = historyURL(job).appendingPathComponent("notes.md")
            text += "\n## \(job.conciseName)\n\n\(job.reference) · \(job.created.ISO8601Format())\n\n"
            if job.notesEdited == true { text += String((try Disk.read(notes)).prefix(900)) + "\n" }
            else if let doc = knowledge {
                let bullets = doc.tldr?.isEmpty == false ? doc.tldr! : [doc.summary]
                text += bullets.prefix(3).map { "- " + String($0.prefix(450)) }.joined(separator: "\n") + "\n"
                if let caveat = doc.warnings.first { text += "\nCaveat: " + String(caveat.prefix(300)) + "\n" }
            }
            if let id = job.threadID { text += "\n[Open notes chat](codex://threads/\(id))\n" }
            if let id = job.sourceChatID { text += "\n[Open source chat](codex://threads/\(id))\n" }
        }
        try Disk.write(text, folder(project).appendingPathComponent("current/BRIEFING.md"))
    }
    func enrichJobLabels(for project: MemoryProject) throws {
        var jobs = try allJobs(for: project); var changed = false
        for i in jobs.indices where jobs[i].state == .complete && (jobs[i].displayName == nil || jobs[i].briefSummary == nil) {
            guard let document = try? Disk.load(StructuredKnowledge.self, historyURL(jobs[i]).appendingPathComponent("knowledge.json")) else { continue }
            jobs[i].displayName = String(document.title.prefix(120)); jobs[i].briefSummary = String(document.summary.prefix(400)); changed = true
            try Disk.save(jobs[i], historyURL(jobs[i]).appendingPathComponent("provenance.json"))
        }
        if changed { try saveJobs(project, jobs) }
    }
    func recordedUsage(for project: MemoryProject?) -> (tokens: Int64, recorded: Int, unknown: Int) {
        let projects = project.map { [$0] } ?? self.projects
        var usage: [String: AITokenUsage] = [:]; var unknown = Set<String>()
        for project in projects {
            for job in (try? allJobs(for: project)) ?? [] {
                guard let id = job.threadID else { continue }
                if let value = job.aiExecution?.usage { if value.total > (usage[id]?.total ?? -1) { usage[id] = value } } else { unknown.insert(id) }
            }
        }
        unknown.subtract(usage.keys)
        return (usage.values.reduce(0) { $0 + $1.total }, usage.count, unknown.count)
    }
}
