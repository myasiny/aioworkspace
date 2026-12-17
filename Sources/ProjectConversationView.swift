import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor enum ProjectExportPanel {
    static func destination(name: String, title: String, message: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        if let message { panel.message = message }
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.prompt = "Save"
        if name.hasSuffix(".md"), let markdown = UTType(filenameExtension: "md") { panel.allowedContentTypes = [markdown] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func checkDestination(_ url: URL, knowledgeFolder: URL? = nil) throws {
        let resolved = url.resolvingSymlinksInPath()
        if resolved.pathComponents.contains(".yasinjr") || knowledgeFolder.map({ resolved.path.hasPrefix($0.path + "/") }) == true {
            throw MemoryError("Choose a save location outside the YasinJr knowledge folder.")
        }
    }
}

struct ProjectConversationView: View {
    @ObservedObject var conversation: ProjectConversation
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var fileError: String?
    @FocusState private var composing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            composer
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 520, idealHeight: 610)
        .background(Color.jrSurface)
        .interactiveDismissDisabled()
        .task { await conversation.connect(); composing = conversation.canSend }
        .alert("Could not save file", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("OK") { fileError = nil }
        } message: { Text(fileError ?? "") }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Project Chat", systemImage: "bubble.left.and.text.bubble.right")
                    .font(.headline).foregroundStyle(Color.jrHeading)
                Text(conversation.project.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let link = conversation.link {
                Button("Open in Codex", systemImage: "arrow.up.right") {
                    Task {
                        let synced = await conversation.finish()
                        if NSWorkspace.shared.open(link), synced { dismiss() }
                    }
                }.disabled(!conversation.canFinish)
            }
            Button(conversation.saveFailed ? "Close" : "Done") {
                Task {
                    if conversation.saveFailed { dismiss() }
                    else if await conversation.finish() { dismiss() }
                }
            }.disabled(!conversation.canFinish)
        }
        .padding(16).background(Color.jrCanvas)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if conversation.messages.isEmpty {
                        if conversation.connecting {
                            ProgressView("Connecting to Codex…").controlSize(.small)
                        } else if conversation.link == nil {
                            Button("Retry Connection") { Task { await conversation.connect() } }
                        } else {
                            Text("Ask a question about \(conversation.project.name).").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(conversation.messages) { message in
                        if message.isUser {
                            Text(message.text)
                                .textSelection(.enabled)
                                .padding(12)
                                .background(Color.jrBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .accessibilityLabel("You: \(message.text)")
                        } else { answer(message.text) }
                    }
                    if conversation.responding {
                        VStack(alignment: .leading, spacing: 8) {
                            if conversation.streaming.isEmpty {
                                ProgressView("Codex is responding…").controlSize(.small)
                            } else { MarkdownNotes(text: conversation.streaming, scrollable: false, readingLayout: true) }
                        }
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
                .padding(20)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onChange(of: conversation.messages.count) { _, _ in proxy.scrollTo("latest", anchor: .bottom) }
        }
    }

    private func answer(_ markdown: String) -> some View {
        let rendered = ProjectChatArtifact.parse(markdown)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Codex").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Copy Response", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(markdown, forType: .string)
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy Response")
                Button("Save Response", systemImage: "arrow.down.document") {
                    save(markdown, as: "Codex response.md")
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Save response as Markdown")
            }
            if !rendered.body.isEmpty {
                MarkdownNotes(text: rendered.body, scrollable: false, baseURL: localRoot, readingLayout: true)
                    .environment(\.openURL, OpenURLAction(handler: openSource))
            }
            ForEach(rendered.files) { file in
                HStack {
                    Label(file.name, systemImage: "doc.text")
                        .lineLimit(1)
                    Spacer()
                    Button("Save", systemImage: "arrow.down.to.line") { save(file.text, as: file.name) }
                        .help("Save \(file.name)")
                }.padding(10).background(Color.jrCanvas, in: RoundedRectangle(cornerRadius: 8))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = conversation.error {
                Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            HStack(alignment: .bottom) {
                TextField("Message Codex", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...6)
                    .focused($composing)
                if conversation.responding {
                    Button("Stop", systemImage: "stop.fill") { Task { await conversation.stop() } }
                        .disabled(!conversation.canStop)
                } else {
                    Button("Send", systemImage: "arrow.up") { send() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!conversation.canSend || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Text(conversation.saving ? "Syncing completed turns…" : conversation.status)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if conversation.saveFailed {
                    Button("Retry Knowledge Sync") { Task { await conversation.finish() } }
                        .disabled(!conversation.canFinish)
                }
            }
        }.padding(16)
    }

    private var localRoot: URL? {
        guard conversation.project.host.isLocal, let path = conversation.project.root else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    }

    private func openSource(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == "https" || (url.scheme == "codex" && url.host == "threads") { return .systemAction }
        guard url.isFileURL, let localRoot else { return .discarded }
        let destination = url.resolvingSymlinksInPath().standardizedFileURL
        guard destination.path.hasPrefix(localRoot.path + "/"), FileManager.default.fileExists(atPath: destination.path) else {
            return .discarded
        }
        NSWorkspace.shared.activateFileViewerSelecting([destination])
        return .handled
    }

    private func send() {
        guard conversation.canSend, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = draft
        draft = ""
        Task {
            if !(await conversation.send(text)), draft.isEmpty { draft = text }
        }
    }

    private func save(_ text: String, as name: String) {
        guard let url = ProjectExportPanel.destination(name: name, title: "Save chat artifact") else { return }
        do {
            try ProjectExportPanel.checkDestination(url)
            try Disk.write(ChatMemory.redact(text), url)
        } catch { fileError = error.localizedDescription }
    }
}
