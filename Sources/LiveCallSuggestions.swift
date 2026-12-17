import Foundation
import Combine

struct CallSuggestion: Identifiable, Equatable {
    enum Kind: String, Decodable { case say, answer, ask }

    let id = UUID()
    let kind: Kind
    let text: String
    let source: String

    var title: String {
        switch kind {
        case .say: "Say"
        case .answer: "Answer"
        case .ask: "Ask"
        }
    }
}

struct CallReference {
    let id: String
    let text: String
}

@MainActor final class LiveCallSuggestions: ObservableObject {
    @Published private(set) var history: [CallSuggestion] = []
    @Published private(set) var selected = 0
    @Published private(set) var visible = false

    private let clock = ContinuousClock()
    private var nextRequest: ContinuousClock.Instant?
    private var heard: [String] = []
    private var latestCue: ContinuousClock.Instant?
    private var session = UUID()
    private var generate: ((String) async throws -> CallSuggestion?)?
    private var work: Task<Void, Never>?
    private var hide: Task<Void, Never>?
    private var pinnedID: UUID?
    private var seen = Set<String>()

    var current: CallSuggestion? { history.indices.contains(selected) ? history[selected] : nil }

    func begin(generate: @escaping (String) async throws -> CallSuggestion?) {
        end()
        self.generate = generate
    }

    func end() {
        session = UUID()
        work?.cancel(); work = nil
        hide?.cancel(); hide = nil
        generate = nil
        heard.removeAll()
        latestCue = nil; nextRequest = nil; pinnedID = nil
        seen.removeAll()
        visible = false; history = []; selected = 0
    }

    func receive(_ speech: String) {
        guard generate != nil else { return }
        let text = String(speech.prefix(600))
        heard.append(text)
        if heard.count > 8 { heard.removeFirst() }
        guard Self.hasCue(text) else { return }
        latestCue = clock.now
        schedule()
    }

    nonisolated static func hasCue(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("?") || lower.range(
            of: #"\b(who|what|when|where|why|how|can we|do we|should we|could you|can you|need to confirm|unclear|blocked|decide|trade.off)\b"#,
            options: .regularExpression
        ) != nil
    }

    private func schedule() {
        guard work == nil, let generate, latestCue != nil else { return }
        let session = self.session
        let start = max(nextRequest ?? clock.now, clock.now.advanced(by: .seconds(1)))
        work = Task {
            defer {
                if self.session == session { work = nil; schedule() }
            }
            do {
                try await clock.sleep(until: start)
                guard let cue = latestCue else { return }
                latestCue = nil
                guard cue.duration(to: clock.now) < .seconds(18) else { return }
                nextRequest = clock.now.advanced(by: .seconds(15))
                let transcript = heard.joined(separator: "\n")
                guard let suggestion = try await generate(transcript), self.session == session,
                      !Task.isCancelled, cue.duration(to: clock.now) < .seconds(24) else { return }
                let key = Self.terms(suggestion.text).sorted().joined(separator: " ")
                guard !key.isEmpty, seen.insert(key).inserted else { return }
                if history.count == 8 {
                    if let pinnedID, let index = history.firstIndex(where: { $0.id != pinnedID }) {
                        history.remove(at: index)
                        if selected >= index { selected = max(0, selected - 1) }
                    } else { history.removeFirst() }
                }
                history.append(suggestion)
                if pinnedID == nil {
                    selected = history.count - 1
                    show()
                }
            } catch { /* Suggestions are best effort; capture is independent. */ }
        }
    }

    func show() {
        guard current != nil else { return }
        visible = true
        hide?.cancel()
        guard pinnedID != current?.id else { return }
        hide = Task {
            do { try await clock.sleep(for: .seconds(14)) } catch { return }
            visible = false
        }
    }

    func dismiss() {
        hide?.cancel()
        pinnedID = nil
        visible = false
    }

    func page(_ step: Int) {
        let index = selected + step
        guard history.indices.contains(index) else { return }
        selected = index
        pinnedID = nil
        show()
    }

    func keepCurrent(_ keep: Bool) {
        pinnedID = keep ? current?.id : nil
        show()
    }

    nonisolated static func terms(_ text: String) -> Set<String> {
        let filler: Set<String> = ["about", "actually", "after", "before", "because", "could", "does", "from", "have", "just", "like",
                                   "need", "okay", "project", "really", "should", "that", "their", "there", "these", "they",
                                   "thing", "this", "think", "want", "what", "when", "where", "which", "will", "with", "would", "your"]
        return Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { $0.count >= 4 }.map(String.init)).subtracting(filler)
    }
}

extension LibraryStore {
    nonisolated func liveCallReferences(for project: MemoryProject, transcript: String) throws -> [CallReference] {
        let latest = transcript.split(separator: "\n").suffix(3).joined(separator: " ")
        let terms = LiveCallSuggestions.terms(latest)
        guard !terms.isEmpty else { return [] }
        let status = confirmedStatus(for: project).map { _ in self.status(project) }
        let candidates = try allJobs(for: project).filter { $0.state == .complete && $0.moveInProgress == nil }
            .compactMap { job -> (job: KnowledgeJob, score: Int)? in
                let matches = LiveCallSuggestions.terms(job.conciseName + " " + (job.briefSummary ?? "")).intersection(terms)
                return matches.isEmpty ? nil : (job, matches.count)
            }.sorted { lhs, rhs in lhs.score == rhs.score ? lhs.job.created > rhs.job.created : lhs.score > rhs.score }
        var result = candidates.prefix(3).map { match in
            let note = read(match.job)
            let lines = note.split(whereSeparator: \.isNewline).map {
                (line: $0, score: LiveCallSuggestions.terms(String($0)).intersection(terms).count)
            }.filter { $0.score > 0 }.sorted { $0.score > $1.score }.prefix(4)
            let excerpt = lines.map { String($0.line.prefix(350)) }.joined(separator: "\n")
            let text = [match.job.conciseName, match.job.created.ISO8601Format(),
                        String((match.job.briefSummary ?? "").prefix(450)), excerpt].joined(separator: "\n")
            return CallReference(id: match.job.reference, text: ChatMemory.redact(text))
        }
        if let status, !LiveCallSuggestions.terms(status).isDisjoint(with: terms) {
            result.insert(CallReference(id: "STATUS", text: ChatMemory.redact(String(status.prefix(1_000)))), at: 0)
        }
        return result
    }
}
