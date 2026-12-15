import Foundation

struct ActionAssignee: Equatable {
    let name: String
    let accountName: String?
    private let email: String?

    init(override: String = "", displayName: String? = nil, accountEmail: String? = nil, macName: String = "") {
        let custom = override.trimmingCharacters(in: .whitespacesAndNewlines)
        email = custom.isEmpty ? accountEmail : nil
        let display = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = accountEmail?.split(separator: "@", maxSplits: 1) ?? []
        let parts = address.count == 2 ? address[0].split(whereSeparator: { "._-".contains($0) }) : []
        let nameFromEmail = parts.count >= 2 && parts.allSatisfy { $0.count >= 2 && $0.allSatisfy(\.isLetter) }
        accountName = !display.isEmpty && !display.contains("@") ? display
            : nameFromEmail ? parts.map { $0.capitalized }.joined(separator: " ") : nil
        name = !custom.isEmpty ? custom : accountName ?? macName
    }

    func matches(_ owner: String) -> Bool {
        let value = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains("@") {
            return [email, name].compactMap { $0 }.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
        return ProjectAction.isAssigned(value, to: name)
    }
}

struct ProjectAction: Identifiable {
    let project: MemoryProject
    let text: String
    var owner = ""
    var due = ""
    var sources: [String] = []
    var noteID: String?
    var aliases: [ActionWording] = []
    var taskID: UUID?
    var kept = false
    var proofSource: String?

    var wording: ActionWording { ActionWording(text: text, due: due, sources: sources) }
    var title: String { ActionMatch.instruction(text) }

    var match: ActionMatch { ActionMatch(text, due: due, sources: sources) }
    var id: String { taskID?.uuidString ?? "\(project.id):\(Self.matchKey(text)):\(Self.matchKey(due))" }

    static func matchKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ı", with: "i")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    static func isAssigned(_ owner: String, to name: String) -> Bool {
        let parts = matchKey(name).split(separator: " ")
        guard let first = parts.first else { return false }
        let assigned = matchKey(owner)
        if assigned == parts.joined(separator: " ") || assigned == first { return true }
        guard let family = parts.last, parts.count > 1 else { return false }
        let ownerParts = assigned.split(separator: " ")
        return parts.dropLast().contains { given in assigned == given || assigned == "\(given) \(family)" } ||
            (ownerParts.last == family && (ownerParts.first == first || ownerParts.dropLast().last == first))
    }

    static func reportItems(_ markdown: String, section: String) -> [ProjectStatusReport.Item] {
        guard let start = markdown.range(of: "\n## \(section)\n") else { return [] }
        return markdown[start.upperBound...].split(separator: "\n").prefix(while: { !$0.hasPrefix("## ") }).compactMap { line in
            guard line.hasPrefix("- "), let citation = line.range(of: " · [") else { return nil }
            let sources = line[citation.upperBound...].components(separatedBy: ", [").compactMap { link in
                link.firstIndex(of: "]").map { String(link[..<$0]).replacingOccurrences(of: "\\", with: "") }
            }
            guard !sources.isEmpty else { return nil }
            let text = String(line[line.index(line.startIndex, offsetBy: 2)..<citation.lowerBound])
                .replacingOccurrences(of: #"\\([\\\[\]<>\*_\~!#])"#, with: "$1", options: .regularExpression)
            return .init(text: text, sources: sources)
        }
    }

    static func legacyPriorities(_ markdown: String) -> [ProjectStatusReport.Item] {
        reportItems(markdown, section: "What to do next")
    }
}

struct ActionMatch {
    let text: String
    let due: String
    private let sources: Set<String>
    private let verb: String
    private let words: [String]
    private let terms: Set<String>
    private let qualifiers: [String]
    private let directional: Bool
    private let topicTerms: Set<String>
    private let followThrough: String
    private let followUpDay: String?
    private let hasSourceDirection: Bool

    private static let filler: Set<String> = ["a", "an", "and", "for", "in", "of", "on", "please", "the", "to", "with"]
    private static let reviewVerbs: Set<String> = ["review", "research", "inspect", "investigate", "examine", "check"]
    private static let topicFiller: Set<String> = ["about", "back", "case", "its", "it", "that", "then", "whether", "where", "finding", "result"]
    private static let environments: Set<String> = ["dev", "stage", "prod", "qa", "test", "uat", "preprod", "nonprod"]
    private static let months: [String: Int] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar.monthSymbols.enumerated().reduce(into: [:]) { months, month in
            let name = month.element.lowercased()
            months[name] = month.offset + 1
            months[String(name.prefix(3))] = month.offset + 1
        }
    }()
    private static let protected = environments.union([
        "before", "after", "until", "from", "not", "no", "non", "never", "without", "except", "only", "or",
        "all", "both", "each", "every", "skip", "exclude", "include", "enable", "disable",
        "today", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"
    ])
    private static let wordsByAlias: [String: String] = [
        "checking": "check", "confirming": "check", "confirm": "check", "verify": "check", "verifying": "check",
        "ask": "request", "asking": "request", "requesting": "request",
        "recheck": "check", "validate": "test", "testing": "test", "reviewing": "review", "investigating": "investigate",
        "researching": "research", "inspecting": "inspect", "mismatch": "discrepancy",
        "falls": "fall", "advise": "report", "reporting": "report", "retires": "retire", "retirement": "retire",
        "development": "dev", "staging": "stage", "stg": "stage", "production": "prod"
    ]

    static func stripLeadIn(_ task: String) -> String {
        let prefix = #"(?i)^\s*(?:(?:i\s+)?suggest(?:ion|ed next step)?(?:\s+is)?|next step is|i plan)(?=\s|[:—–-])(?:\s+to\b)?[\s:—–-]+"#
        let trimmed = task.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? task : trimmed
    }

    static func instruction(_ task: String) -> String {
        stripLeadIn(task).replacingOccurrences(
            of: #"(?i)[.!?]\s+(?:The (?:submitted )?source shows|Acceptance is unknown|Outreach is verified|The review remains open)\b.*$"#,
            with: "", options: .regularExpression
        )
    }

    init(_ task: String, due: String = "", sources: [String] = []) {
        text = ProjectAction.matchKey(task)
        let date = due.range(of: #"^\d{4}-\d{2}-\d{2}\b"#, options: .regularExpression)
        let deadline = ProjectAction.matchKey(date.map { String(due[$0]) } ?? due)
        self.due = ["unknown", "not specified", "not set", "to confirm", "n a", "none", "tbd", "unspecified"].contains(deadline) ? "" : deadline
        self.sources = Set(sources.filter { $0.hasPrefix("YJ-") })
        let phrase = ProjectAction.matchKey(Self.instruction(task)).replacingOccurrences(
            of: #"^(follow(?:ing)? up|check in)\b"#, with: "followup", options: .regularExpression
        ).replacingOccurrences(of: #"\bvalidation (results?|reports?)\b"#, with: "validation", options: .regularExpression)
            .replacingOccurrences(of: #"\bwhether (?:to proceed with|the results support) (stage planning)\b"#,
                                  with: "whether to proceed with $1", options: .regularExpression)
        var tokens = phrase.split(separator: " ").map(String.init)
        let leading = tokens.first ?? ""
        var day: String?
        if leading == "followup" {
            // The contingency is retained in the displayed task and source variants.
            if let escalation = tokens.firstIndex(of: "consider"), tokens.dropFirst(escalation).starts(with: ["consider", "escalating"]),
               tokens.dropFirst(escalation).contains("if") {
                tokens.removeSubrange(escalation...)
            }
            let iso = ProjectAction.matchKey(date.map { String(due[$0]) } ?? "").split(separator: " ")
            if iso.count == 3, let month = Int(iso[1]), let number = Int(iso[2]) { day = "\(month)-\(number)" }
            if let monthIndex = tokens.indices.dropLast().first(where: {
                Self.months[tokens[$0]] != nil && (1...31).contains(Int(tokens[$0 + 1]) ?? 0)
            }), let month = Self.months[tokens[monthIndex]] {
                let inlineDay = "\(month)-\(tokens[monthIndex + 1])"
                if day == nil || day == inlineDay {
                    day = inlineDay
                    tokens.removeSubrange(monthIndex...(monthIndex + 1))
                }
            }
        }
        followUpDay = day
        let migration = ["migrate", "move"].contains(leading) ||
            (["complete", "finish"].contains(leading) && tokens.contains("migration"))
        let newTicket = ["open", "file", "raise", "submit", "create"].contains(leading) &&
            tokens.contains("ticket") && !tokens.contains("existing")
        hasSourceDirection = tokens.contains("from")
        directional = hasSourceDirection || (!migration && tokens.contains("to"))
        verb = migration ? "migrate" : newTicket ? "file" : Self.wordsByAlias[leading] ?? leading
        let words = tokens.dropFirst().filter { token in
            !Self.filler.contains(token) && !(migration && token == "migration") &&
                !(newTicket && (token == "new" || token == "fresh"))
        }.map { word in
            if let alias = Self.wordsByAlias[word] { return alias }
            if word.count > 4 && word.hasSuffix("s") && !["ss", "us", "is", "ics"].contains(where: word.hasSuffix) {
                return String(word.dropLast())
            }
            return word
        }
        self.words = words
        terms = Set(words)
        qualifiers = words.filter { Self.protected.contains($0) || $0.contains(where: \.isNumber) }
        // Keep any notified party or extra operation when comparing alternate review wording.
        let report = words.firstIndex(of: "report")
        let followWords = report.map { words.dropFirst($0 + 1) } ?? []
        followThrough = followWords.filter { !Self.topicFiller.contains($0) && $0 != "calculation" }.joined(separator: " ")
        let subject = report.map { Array(words.prefix($0)) } ?? words
        topicTerms = Set(subject.filter { !Self.topicFiller.contains($0) && $0 != "fall" })
    }

    var hasTicketDetails: Bool { linkedTicket?.details.isEmpty == false }

    func hasSubject(in quote: String) -> Bool {
        let other = ActionMatch("mentions " + quote)
        let scoped = qualifiers.filter { Self.environments.contains($0) }
        let quotedScope = other.qualifiers.filter { Self.environments.contains($0) }
        if !quotedScope.isEmpty && !scoped.isEmpty && Set(scoped).isDisjoint(with: quotedScope) { return false }
        let specific = topicTerms.subtracting(["team", "planning", "status", "work", "review", "update"])
        let common = specific.intersection(other.terms)
        return specific.count >= 2 ? common.count >= 2 : !common.isEmpty
    }

    func documentsCompletion(in quote: String) -> Bool {
        guard hasSubject(in: quote) else { return false }
        let quoted = Set(ProjectAction.matchKey(quote).split(separator: " ").map(String.init))
        let operation: Set<String>
        switch verb {
        case "review", "research", "inspect", "investigate", "examine", "check":
            operation = Set(["review", "reviewed", "validated", "verified", "checked"]).union([verb, verb + "ed", verb + "d"])
        case "send", "share", "report", "tell", "deliver":
            operation = ["sent", "shared", "reported", "told", "delivered", verb]
        case "file":
            operation = ["filed", "opened", "submitted", "created", "raised"]
        case "followup":
            operation = ["followed", "contacted", "asked", "replied"]
        case "migrate":
            operation = ["migration", "migrated", "moved"]
        default:
            operation = [verb, verb + "ed", verb + "d"]
        }
        guard !quoted.isDisjoint(with: operation) else { return false }
        let communication: Set<String> = ["report", "tell", "send", "share", "deliver"]
        guard words.contains(where: communication.contains) else { return true }
        return !quoted.isDisjoint(with: ["reported", "told", "sent", "shared", "delivered", "notified", "replied"])
    }

    private var linkedTicket: (scope: [String], details: [String])? {
        // Match the same ticket request when one version also describes the review to request in it.
        guard verb == "file", let link = words.firstIndex(of: "link"), words.indices.contains(link + 2),
              words[link + 1].allSatisfy(\.isLetter), words[link + 2].allSatisfy(\.isNumber) else { return nil }
        let details = Array(words.dropFirst(link + 3))
        guard details.isEmpty || (details.first == "request" && details.allSatisfy({ !Self.protected.contains($0) })) else {
            return nil
        }
        let scope = words.prefix(link + 3).filter { $0 != "support" }
        return (scope, details)
    }

    func matches(_ other: Self) -> Bool {
        guard due.isEmpty || other.due.isEmpty || due == other.due else { return false }
        if text == other.text { return !text.isEmpty }
        if let ticket = linkedTicket, let otherTicket = other.linkedTicket, ticket.scope == otherTicket.scope,
           (ticket.details.isEmpty || otherTicket.details.isEmpty) { return true }
        let sharedEvidence = !sources.isDisjoint(with: other.sources)
        let common = topicTerms.intersection(other.topicTerms)
        let sameTopicWithDetail = common == topicTerms || common == other.topicTerms
        let extraTerms = topicTerms.symmetricDifference(other.topicTerms).count
        if verb == "followup" && other.verb == "followup" {
            guard followUpDay == nil || other.followUpDay == nil || followUpDay == other.followUpDay else { return false }
            let scope = qualifiers.filter { Self.environments.contains($0) }
            let otherScope = other.qualifiers.filter { Self.environments.contains($0) }
            let compatibleScope = scope == otherScope || scope.isEmpty || otherScope.isEmpty
            if !directional && !other.directional && sharedEvidence && compatibleScope &&
                qualifiers.filter({ !Self.environments.contains($0) }) == other.qualifiers.filter({ !Self.environments.contains($0) }) &&
                common.count >= 3 && sameTopicWithDetail && extraTerms <= 4 { return true }
        }
        guard qualifiers == other.qualifiers else { return false }
        if verb == other.verb {
            if words == other.words { return words.count >= 2 }
            // Keep source/target order for directional actions.
            if !directional && !other.directional {
                if terms == other.terms && terms.count >= 3 { return true }
                let difference = terms.symmetricDifference(other.terms)
                let commonCount = terms.intersection(other.terms).count
                if commonCount >= 5 && difference.count == 1 && sharedEvidence { return true }
                if verb == "migrate" && commonCount >= 5 && difference == ["endpoint"] { return true }
            }
        }

        let comparableReview = Self.reviewVerbs.contains(verb) && Self.reviewVerbs.contains(other.verb) &&
            followThrough == other.followThrough && !hasSourceDirection && !other.hasSourceDirection &&
            (!directional && !other.directional || !followThrough.isEmpty)
        guard comparableReview || (verb == "followup" && other.verb == "followup" && !directional && !other.directional) else {
            return false
        }
        if common.count >= 3 && topicTerms == other.topicTerms { return true }
        // Shared evidence supports a short version and a more specific version of the same task.
        return common.count >= 3 && sharedEvidence && sameTopicWithDetail && extraTerms <= 3
    }
}

struct ActionWording: Codable, Hashable {
    let text: String
    let due: String
    let sources: [String]

    var match: ActionMatch { ActionMatch(text, due: due, sources: sources) }
}

enum ActionDisposition: String, Codable {
    case done, ignored, cancelled
    var label: String {
        switch self {
        case .done: "Done"
        case .ignored: "Ignored"
        case .cancelled: "Cancelled"
        }
    }
}

struct ActionResolution: Codable, Equatable, Identifiable {
    let text: String
    let outcome: ActionDisposition
    let at: Date
    let source: String?
    var due: String? = nil
    var sources: [String]? = nil
    var key: UUID? = nil
    var owner: String? = nil
    var noteID: String? = nil
    var aliases: [ActionWording]? = nil
    var reopenedAt: Date? = nil
    var reason: String? = nil
    var trackedID: UUID? = nil

    var id: String { key?.uuidString ?? "\(at.timeIntervalSinceReferenceDate):\(text):\(due ?? "")" }
    var references: [String] { sources ?? source.map { [$0] } ?? [] }
    var match: ActionMatch { ActionMatch(text, due: due ?? "", sources: references) }

    var matcher: (ActionMatch) -> Bool {
        let primary = match
        let alternates = (aliases ?? []).map(\.match)
        return { action in
            guard primary.due.isEmpty || action.due.isEmpty || primary.due == action.due else { return false }
            return primary.matches(action) || alternates.contains { $0.matches(action) }
        }
    }

    func applies(to action: ProjectAction) -> Bool {
        if let trackedID, let taskID = action.taskID { return trackedID == taskID }
        if let owner, !owner.isEmpty, !action.owner.isEmpty,
           !ProjectAction.isAssigned(action.owner, to: owner), !ProjectAction.isAssigned(owner, to: action.owner) {
            return false
        }
        return matcher(action.match)
    }

    func action(in project: MemoryProject, noteByReference: [String: String]) -> ProjectAction {
        let sourceNote = reason == nil ? noteID ?? references.lazy.compactMap { noteByReference[$0] }.first
            : source.flatMap { noteByReference[$0] }
        return ProjectAction(project: project, text: text, owner: owner ?? "", due: due ?? "",
                             sources: references, noteID: sourceNote, aliases: aliases ?? [],
                             taskID: trackedID, proofSource: reason == nil ? nil : source)
    }
}

struct ProjectActionEvent: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case newAsk, changed, completed, cancelled }
    let kind: Kind
    let taskID: String
    let task: String
    let owner: String
    let due: String
    let source: String
    let quote: String

    static var schema: [String: Any] {
        var fields: [String: Any] = Dictionary(uniqueKeysWithValues:
            ["taskID", "task", "owner", "due", "source", "quote"].map { ($0, ["type": "string"]) })
        fields["kind"] = ["type": "string", "enum": Kind.allCases.map(\.rawValue)]
        return ["type": "array", "items": ["type": "object", "properties": fields,
                "required": fields.keys.sorted(), "additionalProperties": false]]
    }

    func isDocumented(in sourceText: String) -> Bool {
        let quote = quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard (12...400).contains(quote.count), !quote.hasSuffix("?") || kind == .newAsk else { return false }
        let sections = sourceText.components(separatedBy: "\n## ")
        let evidence = sections.filter { section in
            let heading = section.split(separator: "\n").first?.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "# ")) ?? ""
            return !["suggested next steps", "open questions", "caveats"].contains(heading)
        }
        guard evidence.contains(where: { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(quote) }) else { return false }
        let proposed = #"(?i)\b(if|maybe|might|could be|should be|will be|will (?:send|complete|review|deliver|share|implement)|plan(?:s|ned)? to|not|never|hasn.t|haven.t|wasn.t|isn.t|remains open|unconfirmed)\b"#
        if kind != .newAsk, quote.range(of: proposed, options: .regularExpression) != nil { return false }
        let cue: String
        switch kind {
        case .newAsk: cue = #"(?i)\b(please|asked|requests?|agreed|committed|will|must|needs? to|required|(?:can|could|would) you)\b"#
        case .completed: cue = #"(?i)\b(completed|finished|done|sent|reviewed|shared|delivered|approved|published|merged|deployed|verified|resolved|submitted|implemented|closed)\b"#
        case .cancelled: cue = #"(?i)\b(cancelled|canceled|withdrawn|no longer (?:needed|required)|dropped|called off)\b"#
        case .changed: cue = #"(?i)\b(rescheduled|reassigned|now|moved|changed|instead|new deadline|new owner|taking over|took over)\b"#
        }
        return quote.range(of: cue, options: .regularExpression) != nil
    }
}

struct TrackedProjectAction: Codable, Equatable {
    let id: UUID
    var wording: ActionWording
    var owner: String
    var aliases: [ActionWording]
    var lastChange: Date
    var keptAt: Date?
    var resolution: ActionResolution?

    func action(in project: MemoryProject, noteByReference: [String: String]) -> ProjectAction {
        ProjectAction(project: project, text: wording.text, owner: owner, due: wording.due, sources: wording.sources,
                      noteID: (wording.sources + aliases.flatMap(\.sources)).lazy.compactMap { noteByReference[$0] }.first,
                      aliases: aliases, taskID: id, kept: keptAt != nil)
    }

    func matches(_ action: ProjectAction) -> Bool {
        guard owner.isEmpty || action.owner.isEmpty || ProjectAction.isAssigned(action.owner, to: owner) ||
                ProjectAction.isAssigned(owner, to: action.owner) else { return false }
        let match = action.match
        let primary = wording.match
        guard primary.due.isEmpty || match.due.isEmpty || primary.due == match.due else { return false }
        return primary.matches(match) || aliases.contains { $0.match.matches(match) }
    }
}

private struct ProjectActionLedger: Codable, Equatable {
    var tasks: [TrackedProjectAction] = []
    var noteVersions: [String: String] = [:]
    var importedReport: Date?

    mutating func merge(_ candidate: ProjectAction, at date: Date) {
        guard !candidate.match.text.isEmpty else { return }
        let matching = tasks.indices.filter { tasks[$0].matches(candidate) }
        let shared = matching.filter { index in
            !Set(tasks[index].wording.sources + tasks[index].aliases.flatMap(\.sources)).isDisjoint(with: candidate.sources)
        }
        // An undated or broad description can match multiple distinct asks.
        guard matching.count <= 1 || shared.count == 1 else { return }
        guard let index = shared.first ?? matching.first else {
            tasks.append(TrackedProjectAction(id: UUID(), wording: candidate.wording, owner: candidate.owner,
                                              aliases: [], lastChange: date))
            return
        }
        var task = tasks[index]
        let old = task.wording
        let new = candidate.wording
        if task.resolution == nil && (task.owner.isEmpty && !candidate.owner.isEmpty ||
                                      candidate.match.hasTicketDetails && !old.match.hasTicketDetails) {
            task.wording = ActionWording(text: new.text, due: new.match.due.isEmpty ? old.due : new.due, sources: new.sources)
            if !candidate.owner.isEmpty { task.owner = candidate.owner }
        } else if task.resolution == nil && old.match.due.isEmpty && !new.match.due.isEmpty {
            task.wording = ActionWording(text: old.text, due: new.due, sources: old.sources)
        }
        for wording in [old, new] {
            if task.wording.text == wording.text && task.wording.due == wording.due {
                task.wording = Self.combiningSources(task.wording, wording)
            } else if let alias = task.aliases.firstIndex(where: { $0.text == wording.text && $0.due == wording.due }) {
                task.aliases[alias] = Self.combiningSources(task.aliases[alias], wording)
            } else {
                task.aliases.append(wording)
            }
        }
        task.aliases.removeAll { $0.text == task.wording.text && $0.due == task.wording.due }
        tasks[index] = task
    }

    private static func combiningSources(_ old: ActionWording, _ new: ActionWording) -> ActionWording {
        var seen = Set<String>()
        return ActionWording(text: old.text, due: old.due, sources: (old.sources + new.sources).filter { seen.insert($0).inserted })
    }
}

struct ProjectActionList: Identifiable {
    let project: MemoryProject
    var open: [ProjectAction] = []
    var closed: [(resolution: ActionResolution, action: ProjectAction)] = []
    var current: String?
    var blocked: String?
    var reportDate: Date?

    var id: String { project.id }
}

extension LibraryStore {
    nonisolated func actionFile(for project: MemoryProject) -> URL {
        folder(project).appendingPathComponent("current/ACTIONS.json")
    }

    nonisolated func actionResolutions(for project: MemoryProject) throws -> [ActionResolution] {
        let file = actionFile(for: project)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Disk.load([ActionResolution].self, file)
    }

    nonisolated func actionLedgerFile(for project: MemoryProject) -> URL {
        folder(project).appendingPathComponent("current/TASKS.json")
    }

    private func actionLedger(for project: MemoryProject, notes: [KnowledgeJob], report: SavedProjectStatus?) throws -> ProjectActionLedger {
        let file = actionLedgerFile(for: project)
        let original = FileManager.default.fileExists(atPath: file.path) ? try Disk.load(ProjectActionLedger.self, file) : ProjectActionLedger()
        var ledger = original
        let noteDates = Dictionary(notes.map { ($0.reference, $0.created) }, uniquingKeysWith: { first, _ in first })
        if let report, report.usesActionEvents != true, ledger.importedReport != report.generatedAt {
            for item in report.actionItems ?? ProjectAction.legacyPriorities(report.markdown) {
                let date = item.sources.compactMap { noteDates[$0] }.max() ?? report.generatedAt
                ledger.merge(ProjectAction(project: project, text: item.text, sources: item.sources), at: date)
            }
            ledger.importedReport = report.generatedAt
        }
        for note in notes.sorted(by: { $0.created < $1.created }) {
            let version = note.structuredHash ?? "legacy"
            guard ledger.noteVersions[note.id] != version,
                  let knowledge = try? Disk.load(StructuredKnowledge.self, historyURL(note).appendingPathComponent("knowledge.json")) else { continue }
            for item in knowledge.actions {
                let owner = item.owner.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !["", "unknown", "unassigned", "tbd"].contains(ProjectAction.matchKey(owner)) else { continue }
                ledger.merge(ProjectAction(project: project, text: item.task, owner: owner, due: item.due,
                                           sources: [note.reference]), at: note.created)
            }
            ledger.noteVersions[note.id] = version
        }
        if ledger != original { try Disk.save(ledger, file) }
        return ledger
    }

    private func currentActionLedger(for project: MemoryProject) throws -> ProjectActionLedger {
        try actionLedger(for: project, notes: allJobs(for: project).filter { $0.state == .complete },
                         report: savedProjectStatus(for: project))
    }

    func actionSnapshot(for project: MemoryProject) throws -> [TrackedProjectAction] {
        let ledger = try currentActionLedger(for: project)
        let resolutions = try actionResolutions(for: project).filter { $0.reopenedAt == nil }
        return ledger.tasks.filter { task in
            task.resolution == nil && !resolutions.contains { $0.applies(to: task.action(in: project, noteByReference: [:])) }
        }
    }

    func projectActions(in project: MemoryProject, assignee: ActionAssignee) throws -> ProjectActionList {
        var list = ProjectActionList(project: project)
        guard !project.archived else { return list }
        let resolutions = try actionResolutions(for: project)
        let notes = try allJobs(for: project).filter { $0.state == .complete }
        let noteByReference = Dictionary(notes.map { ($0.reference, $0.id) }, uniquingKeysWith: { first, _ in first })
        let report = savedProjectStatus(for: project)
        let ledger = try actionLedger(for: project, notes: notes, report: report)
        let closed = resolutions.filter { $0.reopenedAt == nil } + ledger.tasks.compactMap(\.resolution)
        for resolution in closed.sorted(by: { $0.at > $1.at }) {
            let action = resolution.action(in: project, noteByReference: noteByReference)
            if list.closed.contains(where: { $0.resolution.id == resolution.id || $0.resolution.applies(to: action) }) { continue }
            list.closed.append((resolution, action))
        }
        list.open = ledger.tasks.compactMap { task in
            let action = task.action(in: project, noteByReference: noteByReference)
            guard task.resolution == nil, action.owner.isEmpty || assignee.matches(action.owner),
                  !closed.contains(where: { $0.applies(to: action) }) else { return nil }
            return action
        }
        for resolution in resolutions where resolution.reopenedAt != nil {
            let action = resolution.action(in: project, noteByReference: noteByReference)
            if !ledger.tasks.contains(where: { $0.matches(action) }),
               !closed.contains(where: { $0.applies(to: action) }) { list.open.append(action) }
        }
        if let report {
            list.current = ProjectAction.reportItems(report.markdown, section: "Where things stand").first?.text
            list.blocked = ProjectAction.reportItems(report.markdown, section: "What’s blocked").first?.text
            list.reportDate = report.generatedAt
        } else {
            list.current = confirmedStatus(for: project)
        }
        return list
    }

    func keepAction(_ action: ProjectAction) throws {
        guard let project = projects.first(where: { $0.id == action.project.id && !$0.archived }) else { return }
        var ledger = try currentActionLedger(for: project)
        guard let index = ledger.tasks.firstIndex(where: { $0.id == action.taskID || $0.matches(action) }),
              ledger.tasks[index].resolution == nil, ledger.tasks[index].keptAt == nil else { return }
        ledger.tasks[index].keptAt = Date()
        try Disk.save(ledger, actionLedgerFile(for: project))
        actionRevision += 1
    }

    func registerReportActions(_ events: [ProjectActionEvent], evidence: ProjectStatusEvidence, for project: MemoryProject) throws -> [ActionResolution] {
        var ledger = try currentActionLedger(for: project)
        let original = ledger
        let manual = try actionResolutions(for: project)
        let sources = Dictionary(uniqueKeysWithValues: evidence.sources.map { ($0.id, $0) })
        let documented = events.compactMap { event -> (ProjectActionEvent, Date)? in
            guard let source = sources[event.source], let date = source.date, event.isDocumented(in: source.text) else { return nil }
            return (event, date)
        }
        for (event, date) in documented.sorted(by: { $0.1 < $1.1 }) where event.kind != .newAsk {
            guard let id = UUID(uuidString: event.taskID), let index = ledger.tasks.firstIndex(where: { $0.id == id }) else { continue }
            var task = ledger.tasks[index]
            let primary = task.wording.match
            let action = task.action(in: project, noteByReference: [:])
            guard task.resolution == nil, date > max(task.lastChange, task.keptAt ?? .distantPast),
                  primary.hasSubject(in: event.quote) || task.aliases.contains(where: { $0.match.hasSubject(in: event.quote) }),
                  !manual.contains(where: { $0.applies(to: action) && ($0.reopenedAt.map { $0 >= date } ?? true) })
                  else { continue }
            if event.kind == .completed, !primary.documentsCompletion(in: event.quote),
               !task.aliases.contains(where: { $0.match.documentsCompletion(in: event.quote) }) { continue }
            if event.kind == .changed {
                let quote = ProjectAction.matchKey(event.quote)
                let owner = ProjectAction.matchKey(event.owner)
                let due = ProjectAction.matchKey(event.due)
                let text = ProjectAction.matchKey(event.task)
                let newOwner = !owner.isEmpty && quote.contains(owner) ? event.owner : task.owner
                let newDue = !due.isEmpty && quote.contains(due) ? event.due : task.wording.due
                let newText = !text.isEmpty && quote.contains(text) ? event.task : task.wording.text
                guard newOwner != task.owner || newDue != task.wording.due || newText != task.wording.text else { continue }
                task.aliases.append(task.wording)
                task.wording = ActionWording(text: newText, due: newDue, sources: [event.source] + task.wording.sources.filter { $0 != event.source })
                task.owner = newOwner
            } else {
                task.resolution = ActionResolution(text: task.wording.text, outcome: event.kind == .completed ? .done : .cancelled,
                                                   at: date, source: event.source, due: task.wording.due,
                                                   sources: [event.source] + task.wording.sources, key: task.id,
                                                   owner: task.owner, aliases: task.aliases, reason: event.quote, trackedID: task.id)
            }
            task.lastChange = date
            ledger.tasks[index] = task
            if event.kind == .changed {
                // A note can list the rescheduled ask before the report recognizes the change.
                // Coalesce that fresh entry into the existing task and retain its identity.
                let updated = task.action(in: project, noteByReference: [:])
                ledger.tasks.removeAll { other in
                    other.id != task.id && other.keptAt == nil && other.resolution == nil &&
                        other.wording.sources == [event.source] && other.wording.match.due == updated.match.due &&
                        other.matches(updated) && !manual.contains { $0.applies(to: other.action(in: project, noteByReference: [:])) }
                }
            }
        }
        for (event, date) in documented where event.kind == .newAsk && event.taskID.isEmpty {
            let quote = ProjectAction.matchKey(event.quote)
            let owner = quote.contains(ProjectAction.matchKey(event.owner)) ? event.owner : ""
            let due = quote.contains(ProjectAction.matchKey(event.due)) ? event.due : ""
            let action = ProjectAction(project: project, text: event.task, owner: owner, due: due, sources: [event.source])
            if action.match.hasSubject(in: event.quote) { ledger.merge(action, at: date) }
        }
        if ledger != original { try Disk.save(ledger, actionLedgerFile(for: project)) }
        return manual.filter { $0.reopenedAt == nil } + ledger.tasks.compactMap(\.resolution)
    }

    func resolveAction(_ action: ProjectAction, as outcome: ActionDisposition) throws {
        let match = action.match
        guard let project = projects.first(where: { $0.id == action.project.id && !$0.archived }), !match.text.isEmpty else {
            throw MemoryError("This project action is no longer available.")
        }
        try prepare(project)
        var resolutions = try actionResolutions(for: project)
        let sameAction: (ActionResolution) -> Bool = { $0.applies(to: action) }
        guard !resolutions.contains(where: { $0.reopenedAt == nil && sameAction($0) }) else { return }
        resolutions.removeAll { $0.reopenedAt != nil && sameAction($0) }
        resolutions.insert(ActionResolution(text: action.text, outcome: outcome, at: Date(), source: action.sources.first,
                                            due: match.due.isEmpty ? nil : action.due, sources: action.sources, key: action.taskID ?? UUID(),
                                            owner: action.owner, noteID: action.noteID,
                                            aliases: action.aliases, trackedID: action.taskID), at: 0)
        try Disk.save(resolutions, actionFile(for: project))
        actionRevision += 1
    }

    func reopenAction(_ resolution: ActionResolution, in project: MemoryProject) throws {
        guard let project = projects.first(where: { $0.id == project.id && !$0.archived }) else {
            throw MemoryError("This project action is no longer available.")
        }
        try prepare(project)
        var resolutions = try actionResolutions(for: project)
        var ledger = try currentActionLedger(for: project)
        let now = Date()
        if let index = ledger.tasks.firstIndex(where: { $0.resolution?.id == resolution.id }) {
            ledger.tasks[index].resolution = nil
            ledger.tasks[index].lastChange = now
            try Disk.save(ledger, actionLedgerFile(for: project))
        } else {
            let matches = resolutions.indices.filter {
                resolutions[$0].reopenedAt == nil &&
                    (resolutions[$0].id == resolution.id ||
                        resolution.applies(to: resolutions[$0].action(in: project, noteByReference: [:])))
            }
            guard !matches.isEmpty else { return }
            for index in matches { resolutions[index].reopenedAt = now }
            try Disk.save(resolutions, actionFile(for: project))
            let action = resolution.action(in: project, noteByReference: [:])
            if !ledger.tasks.contains(where: { $0.matches(action) }) {
                ledger.merge(action, at: now)
                try Disk.save(ledger, actionLedgerFile(for: project))
            }
        }
        actionRevision += 1
    }

    nonisolated func resolvedActionsMarkdown(for project: MemoryProject, limit: Int) throws -> String {
        func plain(_ value: String) -> String {
            var text = value.split(whereSeparator: \.isNewline).joined(separator: " ")
            for char in ["\\", "[", "]", "<", ">", "*", "_", "~", "!", "\u{60}"] {
                text = text.replacingOccurrences(of: char, with: "\\" + char)
            }
            return text
        }
        let file = actionLedgerFile(for: project)
        let automatic = FileManager.default.fileExists(atPath: file.path)
            ? try Disk.load(ProjectActionLedger.self, file).tasks.compactMap(\.resolution) : []
        return try (actionResolutions(for: project) + automatic).sorted { ($0.reopenedAt ?? $0.at) > ($1.reopenedAt ?? $1.at) }
            .prefix(limit).map { item in
            let source = item.source.map { " · Source \(plain($0))" } ?? ""
            let label = item.reopenedAt == nil ? item.outcome.label : "Reopened"
            return "- \(label) · \((item.reopenedAt ?? item.at).ISO8601Format()) · \(plain(item.text))\(source)"
        }.joined(separator: "\n")
    }
}
