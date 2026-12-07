import Foundation

struct ActionAssignee: Equatable {
    let name: String
    private let email: String?

    init(override: String = "", accountEmail: String? = nil, macName: String = "") {
        let custom = override.trimmingCharacters(in: .whitespacesAndNewlines)
        email = custom.isEmpty ? accountEmail : nil
        let address = email?.split(separator: "@", maxSplits: 1) ?? []
        let parts = address.count == 2 ? address[0].split(whereSeparator: { "._-".contains($0) }) : []
        let accountName = parts.count >= 2 && parts.allSatisfy { $0.count >= 2 && $0.allSatisfy(\.isLetter) }
        name = !custom.isEmpty ? custom : accountName ? parts.map { $0.capitalized }.joined(separator: " ") : macName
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

    var wording: ActionWording { ActionWording(text: text, due: due, sources: sources) }
    var evidenceCount: Int { Set(sources + aliases.flatMap(\.sources)).count }
    var title: String { ActionMatch.stripLeadIn(text) }

    var match: ActionMatch { ActionMatch(text, due: due, sources: sources) }
    var id: String { "\(project.id):\(Self.matchKey(text)):\(Self.matchKey(due))" }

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

    init(_ task: String, due: String = "", sources: [String] = []) {
        text = ProjectAction.matchKey(task)
        let date = due.range(of: #"^\d{4}-\d{2}-\d{2}\b"#, options: .regularExpression)
        let deadline = ProjectAction.matchKey(date.map { String(due[$0]) } ?? due)
        self.due = ["unknown", "not specified", "not set", "to confirm", "n a", "none", "tbd", "unspecified"].contains(deadline) ? "" : deadline
        self.sources = Set(sources.filter { $0.hasPrefix("YJ-") })
        let instruction = Self.stripLeadIn(task).replacingOccurrences(
            of: #"(?i)[.!?]\s+(?:The (?:submitted )?source shows|Acceptance is unknown|Outreach is verified|The review remains open)\b.*$"#,
            with: "", options: .regularExpression
        )
        let phrase = ProjectAction.matchKey(instruction).replacingOccurrences(
            of: #"^(follow(?:ing)? up|check in)\b"#, with: "followup", options: .regularExpression
        )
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
    case done, ignored
    var label: String { self == .done ? "Done" : "Ignored" }
}

struct ActionResolution: Codable, Identifiable {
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

    func action(in project: MemoryProject, noteByReference: [String: String]) -> ProjectAction {
        let sourceNote = noteID ?? references.lazy.compactMap { noteByReference[$0] }.first
        return ProjectAction(project: project, text: text, owner: owner ?? "", due: due ?? "",
                             sources: references, noteID: sourceNote, aliases: aliases ?? [])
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
    func actionFile(for project: MemoryProject) -> URL {
        folder(project).appendingPathComponent("current/ACTIONS.json")
    }

    func actionResolutions(for project: MemoryProject) throws -> [ActionResolution] {
        let file = actionFile(for: project)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Disk.load([ActionResolution].self, file)
    }

    func projectActions(in project: MemoryProject, assignee: ActionAssignee) throws -> ProjectActionList {
        var list = ProjectActionList(project: project)
        guard !project.archived else { return list }
        let resolutions = try actionResolutions(for: project)
        let closed = resolutions.filter { $0.reopenedAt == nil }
        let closedMatchers = closed.map(\.matcher)
        let notes = try allJobs(for: project).filter { $0.state == .complete }.sorted { $0.created > $1.created }
        let noteByReference = Dictionary(notes.map { ($0.reference, $0.id) }, uniquingKeysWith: { first, _ in first })
        list.closed = closed.map { ($0, $0.action(in: project, noteByReference: noteByReference)) }
        var candidates: [ProjectAction] = []
        if let report = savedProjectStatus(for: project) {
            list.current = ProjectAction.reportItems(report.markdown, section: "Where things stand").first?.text
            list.blocked = ProjectAction.reportItems(report.markdown, section: "What’s blocked").first?.text
            list.reportDate = report.generatedAt
            let priorities = report.actionItems ?? ProjectAction.legacyPriorities(report.markdown)
            candidates = priorities.map { ProjectAction(project: project, text: $0.text, sources: $0.sources) }
        } else {
            list.current = confirmedStatus(for: project)
        }
        for note in notes {
            let file = historyURL(note).appendingPathComponent("knowledge.json")
            guard let knowledge = try? Disk.load(StructuredKnowledge.self, file) else { continue }
            for item in knowledge.actions where assignee.matches(item.owner) {
                candidates.append(ProjectAction(project: project, text: item.task, owner: item.owner, due: item.due,
                                                sources: [note.reference], noteID: note.id))
            }
        }
        candidates += resolutions.filter { $0.reopenedAt != nil }.map { $0.action(in: project, noteByReference: noteByReference) }

        var groups: [[(action: ProjectAction, match: ActionMatch)]] = []
        for candidate in candidates {
            let match = candidate.match
            guard !match.text.isEmpty, !closedMatchers.contains(where: { $0(match) }) else { continue }
            // Each pair must match so an undated or broadly worded action cannot bridge distinct tasks.
            if let index = groups.firstIndex(where: { $0.allSatisfy { $0.match.matches(match) } }) {
                groups[index].append((candidate, match))
            } else {
                groups.append([(candidate, match)])
            }
        }
        list.open = groups.compactMap { group in
            let assigned = group.filter { !$0.action.owner.isEmpty }
            let dated = group.filter { !$0.match.due.isEmpty }
            let datedAssigned = dated.filter { !$0.action.owner.isEmpty }
            let preferred = [datedAssigned, assigned, dated, group].first { !$0.isEmpty } ?? []
            guard var action = (preferred.first { $0.match.hasTicketDetails } ?? preferred.first)?.action else { return nil }
            if action.match.due.isEmpty, let due = dated.first?.action.due { action.due = due }
            var seen: Set = [action.wording]
            action.aliases = group.flatMap { [$0.action.wording] + $0.action.aliases }.filter { seen.insert($0).inserted }
            return action
        }
        return list
    }

    func resolveAction(_ action: ProjectAction, as outcome: ActionDisposition) throws {
        let match = action.match
        guard let project = projects.first(where: { $0.id == action.project.id && !$0.archived }), !match.text.isEmpty else {
            throw MemoryError("This project action is no longer available.")
        }
        try prepare(project)
        var resolutions = try actionResolutions(for: project)
        guard !resolutions.contains(where: { $0.reopenedAt == nil && $0.matcher(match) }) else { return }
        resolutions.removeAll { $0.reopenedAt != nil && $0.matcher(match) }
        resolutions.insert(ActionResolution(text: action.text, outcome: outcome, at: Date(), source: action.sources.first,
                                            due: match.due.isEmpty ? nil : action.due, sources: action.sources, key: UUID(),
                                            owner: action.owner, noteID: action.noteID, aliases: action.aliases), at: 0)
        try Disk.save(resolutions, actionFile(for: project))
        actionRevision += 1
    }

    func reopenAction(_ resolution: ActionResolution, in project: MemoryProject) throws {
        guard let project = projects.first(where: { $0.id == project.id && !$0.archived }) else {
            throw MemoryError("This project action is no longer available.")
        }
        try prepare(project)
        var resolutions = try actionResolutions(for: project)
        guard let index = resolutions.firstIndex(where: { $0.id == resolution.id && $0.reopenedAt == nil }) else { return }
        resolutions[index].reopenedAt = Date()
        try Disk.save(resolutions, actionFile(for: project))
        actionRevision += 1
    }

    func resolvedActionsMarkdown(for project: MemoryProject, limit: Int) throws -> String {
        func plain(_ value: String) -> String {
            var text = value.split(whereSeparator: \.isNewline).joined(separator: " ")
            for char in ["\\", "[", "]", "<", ">", "*", "_", "~", "!", "\u{60}"] {
                text = text.replacingOccurrences(of: char, with: "\\" + char)
            }
            return text
        }
        return try actionResolutions(for: project).sorted { ($0.reopenedAt ?? $0.at) > ($1.reopenedAt ?? $1.at) }
            .prefix(limit).map { item in
            let source = item.source.map { " · Source \(plain($0))" } ?? ""
            let label = item.reopenedAt == nil ? item.outcome.label : "Reopened"
            return "- \(label) · \((item.reopenedAt ?? item.at).ISO8601Format()) · \(plain(item.text))\(source)"
        }.joined(separator: "\n")
    }
}
