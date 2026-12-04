import Foundation

struct ProjectAction: Identifiable {
    let project: MemoryProject
    let text: String
    var owner = ""
    var due = ""
    var sources: [String] = []
    var noteID: String?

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
        return parts.dropLast().contains { given in assigned == given || assigned == "\(given) \(family)" }
    }

    // Older reports saved generated Markdown only. Take just the cited next-step bullets.
    static func legacyPriorities(_ markdown: String) -> [ProjectStatusReport.Item] {
        guard let start = markdown.range(of: "\n## What to do next\n") else { return [] }
        return markdown[start.upperBound...].split(separator: "\n").prefix(while: { !$0.hasPrefix("## ") }).compactMap { line in
            guard line.hasPrefix("- "), let citation = line.range(of: " · [", options: .backwards),
                  let end = line[citation.upperBound...].firstIndex(of: "]") else { return nil }
            let label = String(line[citation.upperBound..<end]).replacingOccurrences(of: "\\", with: "")
            let task = String(line[line.index(line.startIndex, offsetBy: 2)..<citation.lowerBound])
                .replacingOccurrences(of: #"\\([\\\[\]<>\*_\~!#])"#, with: "$1", options: .regularExpression)
            return .init(text: task, sources: [label])
        }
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

    private static let filler: Set<String> = ["a", "an", "and", "for", "in", "of", "on", "please", "the", "to", "with"]
    private static let protected: Set<String> = [
        "before", "after", "until", "from", "not", "no", "non", "never", "without", "except", "only", "or",
        "all", "both", "each", "every", "skip", "exclude", "include", "enable", "disable",
        "dev", "stage", "prod", "qa", "test", "uat", "preprod", "nonprod",
        "today", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"
    ]
    private static let wordsByAlias: [String: String] = [
        "checking": "check", "confirming": "check", "confirm": "check", "verify": "check", "verifying": "check",
        "ask": "request", "asking": "request", "requesting": "request",
        "reviewing": "review", "retires": "retire", "retirement": "retire",
        "development": "dev", "staging": "stage", "stg": "stage", "production": "prod"
    ]

    init(_ task: String, due: String = "", sources: [String] = []) {
        text = ProjectAction.matchKey(task)
        let deadline = ProjectAction.matchKey(due)
        self.due = ["unknown", "not specified", "not set", "to confirm", "n a", "none"].contains(deadline) ? "" : deadline
        self.sources = Set(sources.filter { $0.hasPrefix("YJ-") })
        let instruction = task.replacingOccurrences(of: #"(?i)[.!?]\s+The (?:submitted )?source shows\b.*$"#,
                                                   with: "", options: .regularExpression)
        let phrase = ProjectAction.matchKey(instruction).replacingOccurrences(
            of: #"^(suggested next step is to|next step is to|suggestion to|suggestion|suggest) "#,
            with: "", options: .regularExpression
        )
        let tokens = phrase.split(separator: " ").map(String.init)
        let leading = tokens.first ?? ""
        let migration = ["migrate", "move"].contains(leading) ||
            (["complete", "finish"].contains(leading) && tokens.contains("migration"))
        let newTicket = ["open", "file", "raise", "submit", "create"].contains(leading) &&
            tokens.contains("ticket") && !tokens.contains("existing")
        directional = tokens.contains("from") || (!migration && tokens.contains("to"))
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
        guard verb == other.verb, qualifiers == other.qualifiers else { return false }
        // Keep source/target order for directional actions.
        if directional || other.directional { return words == other.words }
        if terms == other.terms { return terms.count >= 3 || (terms.count >= 2 && words == other.words) }

        let difference = terms.symmetricDifference(other.terms)
        let commonCount = terms.intersection(other.terms).count
        // A cited note permits a small wording difference. Otherwise only fold the common migration wording.
        if commonCount >= 5 && difference.count == 1 && !sources.isDisjoint(with: other.sources) { return true }
        return verb == "migrate" && commonCount >= 5 && difference == ["endpoint"]
    }
}

enum ActionDisposition: String, Codable {
    case done, ignored
    var label: String { self == .done ? "Done" : "Ignored" }
}

struct ActionResolution: Codable {
    let text: String
    let outcome: ActionDisposition
    let at: Date
    let source: String?
    var due: String? = nil
    var sources: [String]? = nil

    var match: ActionMatch { ActionMatch(text, due: due ?? "", sources: sources ?? source.map { [$0] } ?? []) }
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

    func openActions(in project: MemoryProject, owner: String) throws -> [ProjectAction] {
        guard !project.archived else { return [] }
        let closed = try actionResolutions(for: project).map(\.match)
        var candidates: [ProjectAction] = []
        if let report = savedProjectStatus(for: project) {
            let priorities = report.actionItems ?? ProjectAction.legacyPriorities(report.markdown)
            candidates = priorities.map { ProjectAction(project: project, text: $0.text, sources: $0.sources) }
        }
        let notes = try allJobs(for: project).filter { $0.state == .complete }.sorted { $0.created > $1.created }
        for note in notes {
            let file = historyURL(note).appendingPathComponent("knowledge.json")
            guard let knowledge = try? Disk.load(StructuredKnowledge.self, file) else { continue }
            for item in knowledge.actions where ProjectAction.isAssigned(item.owner, to: owner) {
                candidates.append(ProjectAction(project: project, text: item.task, owner: item.owner, due: item.due,
                                                sources: [note.reference], noteID: note.id))
            }
        }
        var groups: [[(action: ProjectAction, match: ActionMatch)]] = []
        for candidate in candidates {
            let match = candidate.match
            guard !match.text.isEmpty, !closed.contains(where: { $0.matches(match) }) else { continue }
            // Each pair must match so an undated or broadly worded action cannot bridge distinct tasks.
            if let index = groups.firstIndex(where: { $0.allSatisfy { $0.match.matches(match) } }) {
                groups[index].append((candidate, match))
            } else {
                groups.append([(candidate, match)])
            }
        }
        return groups.compactMap { group in
            let notes = group.filter { $0.action.noteID != nil }
            let dated = notes.filter { !$0.match.due.isEmpty }
            let preferred = dated.isEmpty ? (notes.isEmpty ? group : notes) : dated
            return (preferred.first { $0.match.hasTicketDetails } ?? preferred.first)?.action
        }
    }

    func resolveAction(_ action: ProjectAction, as outcome: ActionDisposition) throws {
        let match = action.match
        guard let project = projects.first(where: { $0.id == action.project.id && !$0.archived }), !match.text.isEmpty else {
            throw MemoryError("This project action is no longer available.")
        }
        try prepare(project)
        var resolutions = try actionResolutions(for: project)
        guard !resolutions.contains(where: { $0.match.matches(match) }) else { return }
        resolutions.insert(ActionResolution(text: action.text, outcome: outcome, at: Date(), source: action.sources.first,
                                            due: match.due.isEmpty ? nil : action.due, sources: action.sources), at: 0)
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
        return try actionResolutions(for: project).prefix(limit).map { item in
            let source = item.source.map { " · Source \(plain($0))" } ?? ""
            return "- \(item.outcome.label) · \(item.at.ISO8601Format()) · \(plain(item.text))\(source)"
        }.joined(separator: "\n")
    }
}
