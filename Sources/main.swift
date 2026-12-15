import SwiftUI
import Foundation
import CoreGraphics

let arguments = ProcessInfo.processInfo.arguments
// Read-only integration diagnosis: enumerate matching chats, never stage or run AI.
if let index = arguments.firstIndex(of: "--scan-codex-chats"), arguments.count > index + 1 {
    Task { @MainActor in
        let client = CodexClient(host: .local)
        defer { client.close() }
        do {
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("YasinJr")
            let settings = (try? Disk.load(AppSettings.self, root.appendingPathComponent("settings.json"))) ?? AppSettings()
            let projects = ProjectCatalog.visible(try await client.listProjects(), deletedKeys: settings.deletedProjectKeys)
            let desktop = try DesktopChatMembership(projects: projects).snapshot()
            var records: [[String: Any]] = []
            for chat in try await client.listKnowledgeChats() where !chat.generated {
                guard let project = ChatMemory.project(for: chat, host: .local, projects: projects, desktop: desktop), !project.archived else { continue }
                let turns = try await client.chatHistory(chat).turns
                records.append(["project": project.name, "chatID": chat.id, "completedTurns": turns.count, "textCharacters": turns.reduce(0) { $0 + $1.text.count }])
            }
            try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
            client.close(); exit(0)
        } catch { client.close(); fputs(error.localizedDescription + "\n", stderr); exit(1) }
    }
    dispatchMain()
}
// Read-only permission diagnosis. Never starts an audio or screen stream.
if let index = arguments.firstIndex(of: "--check-capture-access"), arguments.count > index + 1 {
    Task { @MainActor in
        let allowed = CGPreflightScreenCaptureAccess()
        var report: [String: Any] = ["screenCaptureAllowed": allowed, "bundlePath": Bundle.main.bundlePath]
        if allowed {
            do { _ = try await AudioCapture.contentFilter(); report["shareableContentAccessible"] = true }
            catch { report["shareableContentAccessible"] = false; report["errorDomain"] = (error as NSError).domain; report["errorCode"] = (error as NSError).code }
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
            exit(0)
        } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
    }
    dispatchMain()
}
if let index = arguments.firstIndex(of: "--git-credential"), arguments.count > index + 2 {
    let aliases: [String] = arguments.count > index + 4 ? ((try? JSONDecoder().decode([String].self, from: Data(arguments[index + 3].utf8))) ?? []) : []
    if arguments.last == "get" { Keychain.credentialHelper(account: arguments[index + 1], allowedHost: arguments[index + 2], aliases: aliases) }
    exit(0)
}
if arguments.contains("--list-codex-projects") {
    Task { @MainActor in
        do {
            let client = CodexClient(host: .local)
            let projects = try await client.listProjects()
            let data = try Disk.encoder.encode(projects)
            print(String(decoding: data, as: UTF8.self)); client.close(); exit(0)
        } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
    }
    dispatchMain()
}
YasinJrApp.main()
