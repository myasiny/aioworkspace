import Foundation
import UniformTypeIdentifiers

struct MemoryError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    static func message(_ text: String) -> MemoryError { MemoryError(text) }
    var errorDescription: String? { message }
}

enum Disk {
    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    static func save<T: Encodable>(_ value: T, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
    static func load<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T { try decoder.decode(type, from: Data(contentsOf: url)) }
    static func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    static func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
}

struct CodexHost: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var name: String
    var ssh: String = ""
    var executable: String = "codex"
    var isLocal: Bool { ssh.isEmpty }
    static let local = CodexHost(id: "local", name: "This Mac", executable: "")
}
struct MemoryProject: Identifiable, Codable, Hashable {
    var projectID: String
    var name: String
    var roots: [String]
    var host: CodexHost
    var metadata: [String: String] = [:]
    var aliasProjectIDs: [String]? = nil
    var updatedAt: Date?
    var recordIDs: [String] { Array(Set([projectID] + (aliasProjectIDs ?? []))).sorted() }
    func includesRecord(_ id: String?) -> Bool { recordIDs.contains { host.id + ":" + $0 == id } }
    var id: String { host.id + ":" + projectID }
    var archived: Bool { metadata["yasinjr.archived"] == "true" }
    var root: String? { roots.first }
}
struct RepositoryConfig: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var name: String
    var location: String
    // NSString path expansion also normalizes slashes, which would change remote URLs.
    var sourceLocation: String { location.hasPrefix("~") ? (location as NSString).expandingTildeInPath : location }
    var branch = "dev"
    var archived = false
    var enabled = true
    var credentialHost = "github.com"
    var lastSync: Date?
    var commit: String?
    var message: String?
}
enum SyncFrequency: String, Codable, CaseIterable, Identifiable {
    case hourly, daily, weekly, monthly
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    func next(after date: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .hourly: return date.addingTimeInterval(3600)
        case .daily: return calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86400)
        case .weekly: return calendar.date(byAdding: .day, value: 7, to: date) ?? date.addingTimeInterval(604800)
        case .monthly: return calendar.date(byAdding: .month, value: 1, to: date) ?? date.addingTimeInterval(2592000)
        }
    }
}
struct ProjectSettings: Codable, Equatable {
    var repositories: [RepositoryConfig] = []
    var autoSync = true
    var syncFrequency: SyncFrequency?
    var removeImportedOriginals = true
    var inheritedFrom: String?
    var inheritedAt: Date?
    var companySearch = ""
    var includeCodexChats: Bool?
    var aiModel: String?
    var aiEffort: String?
    init() {}
    enum CodingKeys: String, CodingKey { case repositories, autoSync, syncFrequency, syncMinutes, removeImportedOriginals, inheritedFrom, inheritedAt, companySearch, includeCodexChats, aiModel, aiEffort }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repositories = try c.decodeIfPresent([RepositoryConfig].self, forKey: .repositories) ?? []
        autoSync = try c.decodeIfPresent(Bool.self, forKey: .autoSync) ?? true
        syncFrequency = try c.decodeIfPresent(SyncFrequency.self, forKey: .syncFrequency)
        if syncFrequency == nil, let minutes = try c.decodeIfPresent(Int.self, forKey: .syncMinutes) {
            syncFrequency = minutes >= 43200 ? .monthly : minutes >= 10080 ? .weekly : minutes >= 1440 ? .daily : nil
        }
        removeImportedOriginals = try c.decodeIfPresent(Bool.self, forKey: .removeImportedOriginals) ?? true
        inheritedFrom = try c.decodeIfPresent(String.self, forKey: .inheritedFrom)
        inheritedAt = try c.decodeIfPresent(Date.self, forKey: .inheritedAt)
        companySearch = try c.decodeIfPresent(String.self, forKey: .companySearch) ?? ""
        includeCodexChats = try c.decodeIfPresent(Bool.self, forKey: .includeCodexChats)
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel)
        aiEffort = try c.decodeIfPresent(String.self, forKey: .aiEffort)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(repositories, forKey: .repositories); try c.encode(autoSync, forKey: .autoSync)
        try c.encodeIfPresent(syncFrequency, forKey: .syncFrequency)
        try c.encode(removeImportedOriginals, forKey: .removeImportedOriginals)
        try c.encodeIfPresent(inheritedFrom, forKey: .inheritedFrom); try c.encodeIfPresent(inheritedAt, forKey: .inheritedAt)
        try c.encode(companySearch, forKey: .companySearch)
        try c.encodeIfPresent(includeCodexChats, forKey: .includeCodexChats)
        try c.encodeIfPresent(aiModel, forKey: .aiModel); try c.encodeIfPresent(aiEffort, forKey: .aiEffort)
    }
}
struct AppSettings: Codable, Equatable {
    var hosts: [CodexHost] = [.local]
    var selectedProject: String?
    var localeID = "en-US"
    var includeCallAudio = true
    var autoProcess = true
    var liveCallSuggestions = false
    var relatedProjectCallSuggestions = false
    var codexExecutable = ""
    var syncFrequency: SyncFrequency = .hourly
    var useCompanyKnowledge = true
    var includeCodexChats = true
    var aiModel = ""
    var aiEffort = ""
    var deletedProjectKeys: [String] = []
    var actionOwner = ""
    init() {}
    enum CodingKeys: String, CodingKey { case hosts, selectedProject, localeID, includeCallAudio, autoProcess, liveCallSuggestions, relatedProjectCallSuggestions, codexExecutable, syncFrequency, useCompanyKnowledge, includeCodexChats, aiModel, aiEffort, deletedProjectKeys, actionOwner }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hosts = try c.decodeIfPresent([CodexHost].self, forKey: .hosts) ?? [.local]
        selectedProject = try c.decodeIfPresent(String.self, forKey: .selectedProject)
        localeID = try c.decodeIfPresent(String.self, forKey: .localeID) ?? "en-US"
        includeCallAudio = try c.decodeIfPresent(Bool.self, forKey: .includeCallAudio) ?? true
        autoProcess = try c.decodeIfPresent(Bool.self, forKey: .autoProcess) ?? true
        liveCallSuggestions = try c.decodeIfPresent(Bool.self, forKey: .liveCallSuggestions) ?? false
        relatedProjectCallSuggestions = try c.decodeIfPresent(Bool.self, forKey: .relatedProjectCallSuggestions) ?? false
        codexExecutable = try c.decodeIfPresent(String.self, forKey: .codexExecutable) ?? ""
        syncFrequency = try c.decodeIfPresent(SyncFrequency.self, forKey: .syncFrequency) ?? .hourly
        useCompanyKnowledge = try c.decodeIfPresent(Bool.self, forKey: .useCompanyKnowledge) ?? true
        includeCodexChats = try c.decodeIfPresent(Bool.self, forKey: .includeCodexChats) ?? true
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? ""
        aiEffort = try c.decodeIfPresent(String.self, forKey: .aiEffort) ?? ""
        deletedProjectKeys = try c.decodeIfPresent([String].self, forKey: .deletedProjectKeys) ?? []
        actionOwner = try c.decodeIfPresent(String.self, forKey: .actionOwner) ?? ""
    }
}
struct CompanyConnection: Identifiable, Equatable {
    var id: String
    var name: String
    var accessible: Bool
    var enabled: Bool
}
struct CodexAccountState: Equatable {
    var workspace: String
    var plan: String
    var signedIn: Bool
    var requiresSignIn = true
    var email: String? = nil
    var displayName: String? = nil
}

enum JobState: String, Codable { case recording, pending, paused, processing, failed, complete, attached }

struct NoteMove: Codable, Hashable {
    let id: UUID
    let destination: MemoryProject
}

enum ImportedFileKind: String {
    case image = "Image", pdf = "PDF", word = "Word document", slides = "Presentation"
    case spreadsheet = "Spreadsheet", notebook = "Notebook", code = "Code", markdown = "Markdown", text = "Text"
    case audio = "Audio", video = "Video", archive = "Archive", file = "File"

    init(path: String) {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "heic", "tif", "tiff", "webp", "svg": self = .image
        case "pdf": self = .pdf
        case "doc", "docx", "rtf", "odt": self = .word
        case "ppt", "pptx", "key": self = .slides
        case "xls", "xlsx", "csv", "tsv", "numbers": self = .spreadsheet
        case "ipynb": self = .notebook
        case "md", "markdown": self = .markdown
        case "mp3", "m4a", "wav", "aiff": self = .audio
        case "mp4", "mov", "m4v": self = .video
        case "zip": self = .archive
        default:
            let type = UTType(filenameExtension: ext)
            if type?.conforms(to: .image) == true { self = .image }
            else if type?.conforms(to: .audio) == true { self = .audio }
            else if type?.conforms(to: .movie) == true { self = .video }
            else if type?.conforms(to: .archive) == true { self = .archive }
            else if type?.conforms(to: .sourceCode) == true { self = .code }
            else if type?.conforms(to: .text) == true { self = .text }
            else { self = .file }
        }
    }

    var icon: String {
        switch self {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .word: "doc.text"
        case .slides: "play.rectangle"
        case .spreadsheet: "tablecells"
        case .notebook: "book.closed"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .markdown: "text.alignleft"
        case .text: "text.page"
        case .audio: "music.note"
        case .video: "film"
        case .archive: "doc.zipper"
        case .file: "paperclip"
        }
    }
}
struct KnowledgeJob: Identifiable, Codable, Hashable {
    func isQueued(autoProcess: Bool, manualIDs: Set<String>) -> Bool {
        moveInProgress == nil && ((state == .pending && (autoProcess || manualIDs.contains(id))) ||
            (autoProcess && state == .complete && cleanupPending))
    }

    var id = UUID().uuidString
    var title: String
    var kind: String
    var created = Date()
    var project: MemoryProject
    var state: JobState = .pending
    var stagedName: String
    var originalPath: String?
    var keepOriginal: Bool?
    var originalHash: String?
    var sourceHash: String?
    var threadID: String?
    var turnID: String?
    var sourceChatID: String?
    var sourceChatTurns: [ChatTurnReference]?
    var error: String?
    var cleanupPending = false
    var finished: Date?
    var extractionComplete = true
    var extractionNotice: String?
    var notesHash: String?
    var structuredHash: String?
    var notesEdited: Bool?
    var displayName: String?
    var briefSummary: String?
    var aiExecution: AIExecution?
    var deletedAt: Date?
    var moveInProgress: NoteMove?
    var receivedMoveID: UUID?

    var importedFileKind: ImportedFileKind? { originalPath.map(ImportedFileKind.init(path:)) }

    func includingOriginalFile(in markdown: String) -> String {
        guard var path = originalPath else { return markdown }
        for character in ["\\", "[", "]", "<", ">", "*", "_", "~", "!", "\u{60}"] {
            path = path.replacingOccurrences(of: character, with: "\\" + character)
        }
        path = path.replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
        let bullet = "- Original file · \(path)"
        guard !markdown.components(separatedBy: "\n").contains(bullet) else { return markdown }
        let heading = "\n## Company context\n"
        if let context = markdown.range(of: heading) {
            var text = markdown
            text.insert(contentsOf: "\n\(bullet)\n", at: context.upperBound)
            return text
        }
        return markdown + "\n" + heading + "\n\(bullet)\n"
    }
}
struct Attendee: Codable, Hashable { var name: String; var role: String; var evidence: String }
struct Decision: Codable, Hashable { var text: String; var evidence: String }
struct ActionItem: Codable, Hashable { var task: String; var owner: String; var due: String; var evidence: String }
struct KnowledgeTopic: Codable, Hashable { var heading: String; var body: String; var evidence: String }
struct CompanyFinding: Codable, Hashable {
    var source: String
    var explanation: String
    var reasoning: String
    var incorporation: String
}
struct StructuredKnowledge: Codable, Hashable {
    var title: String
    var summary: String
    var highlights: [String]
    var attendees: [Attendee]
    var decisions: [Decision]
    var actions: [ActionItem]
    var topics: [KnowledgeTopic]
    var openQuestions: [String]
    var currentState: String
    var warnings: [String]
    var tldr: [String]? = nil
    var suggestions: [String]? = nil
    var companySources: [String]? = nil
    var companyStatus: String? = nil
    var projectContext: String? = nil
    var companyFindings: [CompanyFinding]? = nil
    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !currentState.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MemoryError("Codex returned an incomplete knowledge document. The source has been kept.")
        }
    }
    static var schema: [String: Any] {
        func object(_ properties: [String: Any]) -> [String: Any] { ["type": "object", "properties": properties, "required": Array(properties.keys).sorted(), "additionalProperties": false] }
        let str: [String: Any] = ["type": "string"]
        func array(_ element: [String: Any]) -> [String: Any] { ["type": "array", "items": element] }
        return object([
            "title": str, "summary": str, "highlights": array(str),
            "attendees": array(object(["name": str, "role": str, "evidence": str])),
            "decisions": array(object(["text": str, "evidence": str])),
            "actions": array(object(["task": str, "owner": str, "due": str, "evidence": str])),
            "topics": array(object(["heading": str, "body": str, "evidence": str])),
            "openQuestions": array(str), "currentState": str, "warnings": array(str),
            "tldr": ["type": "array", "items": str, "maxItems": 3], "suggestions": ["type": "array", "items": str, "maxItems": 3], "companyStatus": str, "projectContext": str,
            "companyFindings": array(object(["source": str, "explanation": str, "reasoning": str, "incorporation": str]))
        ])
    }
    func markdown(job: KnowledgeJob) -> String {
        func bullets(_ values: [String]) -> String { values.isEmpty ? "None established.\n" : values.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        func cell(_ value: String) -> String { value.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        let sourceChat = job.sourceChatID.map { "Source chat: codex://threads/" + $0 + "\n" } ?? ""
        var text = "# \(title)\n\nDate: \(job.created.ISO8601Format())\nSource ID: \(job.id)\nReference: \(job.reference)\nType: \(job.kind)\nCodex chat: \(job.threadID ?? "unavailable")\n\(sourceChat)\n## Summary\n\n\(summary)\n\n## Highlights\n\n\(bullets(highlights))\n## Attendees\n\n"
        if attendees.isEmpty { text += "No named attendees established by the source.\n" }
        else {
            text += "| Name | Role | Evidence |\n| --- | --- | --- |\n"
            for a in attendees { text += "| \(cell(a.name)) | \(cell(a.role)) | \(cell(a.evidence)) |\n" }
        }
        if let tldr { text += "\n## TL;DR\n\n" + bullets(tldr) }
        if let projectContext, !projectContext.isEmpty { text += "\n## Project Context\n\n\(projectContext)\n" }
        if let suggestions { text += "\n## Suggested next steps\n\n" + bullets(suggestions) }
        text += "\n## Decisions\n\n" + bullets(decisions.map { "\($0.text) — Evidence: \($0.evidence)" })
        text += "\n## Action items\n\n| Task | Owner | Due | Evidence |\n| --- | --- | --- | --- |\n"
        for a in actions { text += "| \(cell(a.task)) | \(cell(a.owner)) | \(cell(a.due)) | \(cell(a.evidence)) |\n" }
        for topic in topics { text += "\n## \(topic.heading)\n\n\(topic.body)\n\nEvidence: \(topic.evidence)\n" }
        text += "\n## Open questions\n\n\(bullets(openQuestions))\n## State supported by this source\n\n\(currentState)\n\n## Caveats\n\n\(bullets(warnings))"
        if let companyStatus {
            text += "\n## Company context\n\n\(companyStatus)\n"
            if let companyFindings, !companyFindings.isEmpty {
                for (index, finding) in companyFindings.enumerated() {
                    text += "\n### Finding \(index + 1)\n\n\(finding.explanation)\n\n**Reasoning** — \(finding.reasoning)\n\n**Incorporation** — \(finding.incorporation)\n"
                }
                text += "\n## References\n\n" + companyFindings.map(\.source).joined(separator: "\n") + "\n"
            } else if let companySources, !companySources.isEmpty {
                text += "\n" + bullets(companySources)
            }
        }
        return job.includingOriginalFile(in: text)
    }
}

struct NoteReadingContent {
    let title: String
    let keyPoints: String
    let projectContext: String
    let sourceSummary: String
    let companyContext: String
    let references: String

    init(markdown: String, fallbackTitle: String) {
        let lines = markdown.components(separatedBy: .newlines)
        var heading: String?
        var body: [String] = []
        var summary: [String] = []
        var context: [String] = []
        var company: [String] = []
        var refs: [String] = []
        var points = ""
        var highlights: [String] = []
        var overview = ""
        var noteTitle = fallbackTitle
        var fence: Character?

        func finishSection() {
            let content = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            switch heading?.lowercased() {
            case "tl;dr", "key points":
                points = content
            case "project context":
                context.append(content)
            case "company context":
                company.append(content)
            case "references":
                refs += content.split(separator: "\n").map { line in
                    line.hasPrefix("- ") ? String(line.dropFirst(2)) : String(line)
                }
            case nil:
                if !content.isEmpty { summary.append(content) }
            default:
                if heading?.lowercased() == "highlights" { highlights = body.filter { $0.hasPrefix("- ") } }
                if heading?.lowercased() == "summary" || heading?.lowercased() == "source summary" {
                    overview = content
                    if !content.isEmpty { summary.append(content) }
                } else if !content.isEmpty, let heading {
                    summary.append("### \(heading)\n\n" + content)
                }
            }
            body.removeAll(keepingCapacity: true)
        }

        let metadata = ["Date: ", "Source ID: ", "Reference: ", "Type: ", "Codex chat: ", "Source chat: "]
        var readingPreamble = true
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = trimmed.first, ["`", "~"].contains(marker),
               trimmed.prefix(while: { $0 == marker }).count >= 3 {
                if fence == nil { fence = marker }
                else if fence == marker, trimmed.allSatisfy({ $0 == marker }) { fence = nil }
                body.append(line)
            } else if fence == nil, line.hasPrefix("## ") {
                finishSection()
                heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                readingPreamble = false
            } else if readingPreamble, body.allSatisfy({ $0.isEmpty }), line.hasPrefix("# ") {
                noteTitle = String(line.dropFirst(2))
            } else if !readingPreamble || !body.allSatisfy({ $0.isEmpty }) || !metadata.contains(where: line.hasPrefix) {
                body.append(line)
            }
        }
        finishSection()
        if points.isEmpty { points = highlights.prefix(3).joined(separator: "\n") }
        if points.isEmpty, !overview.isEmpty { points = "- " + overview.components(separatedBy: "\n\n")[0] }

        title = noteTitle
        keyPoints = points
        projectContext = context.joined(separator: "\n\n")
        sourceSummary = summary.joined(separator: "\n\n")
        companyContext = company.joined(separator: "\n\n")
        var seen: Set<String> = []
        references = refs.filter { seen.insert($0).inserted }.joined(separator: "\n")
    }
}
