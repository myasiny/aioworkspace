import SwiftUI
import AppKit

struct AISettingsEditor: View {
    @Binding var model: String
    @Binding var effort: String
    let catalog: [AIModelInfo]
    let defaults: AIConfiguration
    var inherited: AIConfiguration? = nil
    private var resolvedModel: String { let value = model == "@app" ? inherited?.model ?? "" : model; return value.isEmpty ? defaults.model : value }
    private var resolvedEffort: String { let value = effort == "@app" ? inherited?.effort ?? "" : effort; return value.isEmpty ? defaults.effort : value }
    private var info: AIModelInfo? { catalog.first { $0.id == resolvedModel } }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(inherited == nil ? "AI defaults" : "AI overrides").font(.headline).foregroundStyle(Color.jrHeading)
            HStack {
                Text("Model"); Spacer()
                Menu {
                    if inherited != nil { option("Use app setting", value: "@app", selection: $model) }
                    option("Use Codex setting", value: "", selection: $model)
                    ForEach(catalog) { option($0.name, value: $0.id, selection: $model) }
                } label: { Text(model == "@app" ? "Use app setting" : model.isEmpty ? "Use Codex setting" : catalog.first(where: { $0.id == model })?.name ?? model).foregroundStyle(Color.jrHeading).frame(maxWidth: .infinity, alignment: .leading) }
                .menuStyle(.borderlessButton).padding(8).frame(width: 330).background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Text("Reasoning effort"); Spacer()
                Menu {
                    if inherited != nil { option("Use app setting", value: "@app", selection: $effort) }
                    option("Use Codex setting", value: "", selection: $effort)
                    ForEach(info?.efforts ?? [], id: \.self) { option($0.capitalized, value: $0, selection: $effort) }
                } label: { Text(effort == "@app" ? "Use app setting" : effort.isEmpty ? "Use Codex setting" : effort.capitalized).foregroundStyle(Color.jrHeading).frame(maxWidth: .infinity, alignment: .leading) }
                .menuStyle(.borderlessButton).padding(8).frame(width: 330).background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 6))
            }
            Text("Effective: \(resolvedModel.isEmpty ? "Codex default" : resolvedModel) · \(resolvedEffort.isEmpty ? "Codex effort" : resolvedEffort)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let info, !resolvedEffort.isEmpty, !info.efforts.contains(resolvedEffort) { Text("This model does not support the inherited effort. Choose a supported effort before processing.").font(.caption).foregroundStyle(.orange) }
            Text("Applies to new processing turns and retries. Original project chats keep their own model settings.").font(.caption).foregroundStyle(.secondary)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 10))
    }
    private func option(_ label: String, value: String, selection: Binding<String>) -> some View {
        Button { selection.wrappedValue = value } label: { HStack { Text(label); if selection.wrappedValue == value { Image(systemName: "checkmark") } } }
    }
}

struct UsageSummaryView: View {
    @ObservedObject var model: AppModel
    let job: KnowledgeJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Codex usage").font(.headline).foregroundStyle(Color.jrHeading)
                Spacer()
                Link("Usage & billing", destination: URL(string: "codex://settings/usage")!).font(.caption)
            }
            if let job, let id = job.sourceChatID ?? job.threadID {
                ChatUsageView(model: model, threadID: id, job: job)
                    .id("\(job.project.host.id):\(id)")
                Divider()
            } else {
                Text("Select a note linked to a Codex chat to see its usage breakdown.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            accountUsage
        }
        .padding(20).frame(width: 420)
        .task { await model.refreshUsage() }
    }

    private var accountUsage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Codex account").font(.subheadline.bold())
                Spacer()
                Button(model.checkingUsage ? "Checking…" : "Refresh") { Task { await model.refreshUsage() } }
                    .font(.caption).disabled(model.checkingUsage)
            }
            ForEach(model.accountUsage.windows) { window in
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text(window.title); Spacer(); Text("\(window.remainingPercent)% remaining").monospacedDigit() }.font(.caption)
                    ProgressView(value: Double(window.remainingPercent), total: 100).tint(.jrBlue)
                    if let date = window.resets { Text("Resets \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            if let value = model.accountUsage.lifetimeTokens { LabeledContent("Lifetime tokens", value: value.formatted()).font(.caption) }
            if let value = model.accountUsage.peakDailyTokens { LabeledContent("Peak daily tokens", value: value.formatted()).font(.caption) }
            if model.accountUsage.limitsError != nil || model.accountUsage.tokensError != nil {
                Text("Some account metrics could not refresh. Available values are from the last successful read.")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if let restriction = model.accountUsage.restriction { Text(restriction).font(.caption).foregroundStyle(.orange) }
        }
    }
}

private struct ChatUsageView: View {
    @ObservedObject var model: AppModel
    let threadID: String
    let job: KnowledgeJob
    @State private var usage: CodexChatUsage?
    @State private var loading = false
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(job.sourceChatID == nil ? "Linked processing chat" : "Source Codex chat").font(.subheadline.bold())
                Spacer()
                if job.project.host.isLocal, let url = URL(string: "codex://threads/\(threadID)") {
                    Link("Open chat", destination: url).font(.caption)
                }
                Button { Task { await refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                }.disabled(loading).accessibilityLabel("Refresh chat usage")
            }
            Text(job.conciseName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let usage {
                if let native = usage.nativeUsageUsdMicros {
                    LabeledContent("Reported spend", value: (Double(native) / 1_000_000).formatted(.currency(code: "USD")))
                        .font(.callout.weight(.semibold))
                } else if let estimate = usage.estimatedUsageUsdMicros {
                    LabeledContent("Estimated cost", value: (Double(estimate) / 1_000_000).formatted(.currency(code: "USD")))
                        .font(.callout.weight(.semibold))
                } else if usage.estimatedUsageCreditsMicros > 0 {
                    LabeledContent("Estimated credits", value: (Double(usage.estimatedUsageCreditsMicros) / 1_000_000).formatted())
                        .font(.callout.weight(.semibold))
                }
                if !usage.shares(for: .model).isEmpty {
                    Text(usage.usesCreditShares ? "Share of estimated credits" : "Share of tokens")
                        .font(.caption2).foregroundStyle(.secondary)
                    ForEach(CodexChatUsage.Dimension.allCases) { dimension in
                        HStack(alignment: .top, spacing: 12) {
                            Text(dimension.rawValue).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                            VStack(spacing: 4) {
                                ForEach(usage.shares(for: dimension, label: { display($0, for: dimension) })) { share in
                                    LabeledContent(share.name, value: share.fraction.formatted(.percent.precision(.fractionLength(0...3))))
                                        .monospacedDigit()
                                }
                            }
                        }.font(.caption)
                    }
                }
            } else {
                Text(loading ? "Checking Codex…" : unavailable ? "Codex chat usage is unavailable right now." : "Codex has no usage data for this chat yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.task { await refresh() }
    }

    private func display(_ raw: String, for dimension: CodexChatUsage.Dimension) -> String {
        switch dimension {
        case .model:
            let catalog = model.modelCatalogs[job.project.host.id] ?? []
            return catalog.first(where: { $0.id == raw })?.name ?? raw
        case .effort: return raw == "low" ? "Light" : raw.capitalized
        case .speed: return raw == "default" ? "Standard" : raw.capitalized
        }
    }

    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await model.chatUsage(threadID, host: job.project.host)
            guard !Task.isCancelled else { return }
            usage = result
            unavailable = false
        } catch {
            if !Task.isCancelled { unavailable = true }
        }
    }
}

struct JobReferenceView: View {
    let job: KnowledgeJob

    private var runSummary: String {
        guard let execution = job.aiExecution else { return "Model and token usage were not recorded" }
        let model = execution.model ?? "Model not recorded"
        let effort = execution.effort ?? "Effort not reported"
        return "\(model) · \(effort)\(execution.usage.map { " · \($0.total.formatted()) tokens" } ?? "")"
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(job.reference).font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color.jrBlue).fixedSize().textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(job.reference) · \(job.id)", forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).accessibilityLabel("Copy note reference").help("Copy reference and full UUID")
            Text(runSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .help([runSummary, job.aiExecution?.chatName].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}
