import AVFoundation
import Foundation

enum SetupIssue: String, Identifiable {
    case storage, codexExecutable, codexConnection, codexAccount, screenAudio, microphone, speech, speechLanguage

    var id: Self { self }

    var title: String {
        switch self {
        case .storage: "Local storage"
        case .codexExecutable: "Codex executable"
        case .codexConnection: "Codex connection"
        case .codexAccount: "Codex sign-in"
        case .screenAudio: "Screen & system audio"
        case .microphone: "Microphone"
        case .speech: "On-device speech"
        case .speechLanguage: "Transcription language"
        }
    }

    var instructions: String {
        switch self {
        case .storage: "Check that YasinJr can read its settings and write to its folder in Application Support. Reopen the app after restoring access."
        case .codexExecutable: "Install Codex or set the path to an installed Codex executable in App Settings."
        case .codexConnection: "Open Codex to check that it works on this Mac, then check again."
        case .codexAccount: "Sign in to your Codex account to organize notes, sync chats, and generate project reports."
        case .screenAudio: "Enable YasinJr in Screen & System Audio Recording, then quit and reopen YasinJr."
        case .microphone: "Enable YasinJr in Microphone settings if you want to include your own voice. Mac audio can still be transcribed."
        case .speech: "This Mac must support Apple’s on-device speech transcription to capture calls."
        case .speechLanguage: "Choose a supported speech language in App Settings."
        }
    }
}

enum SetupChecks {
    static func local(storageReady: Bool, screenAllowed: Bool, microphone: AVAuthorizationStatus,
                      speechAvailable: Bool, languageAvailable: Bool) -> [SetupIssue] {
        var issues: [SetupIssue] = []
        if !storageReady { issues.append(.storage) }
        if !screenAllowed { issues.append(.screenAudio) }
        if microphone == .denied || microphone == .restricted { issues.append(.microphone) }
        if !speechAvailable { issues.append(.speech) }
        else if !languageAvailable { issues.append(.speechLanguage) }
        return issues
    }

    static func codex(executableAvailable: Bool, account: CodexAccountState?) -> SetupIssue? {
        guard executableAvailable else { return .codexExecutable }
        guard let account else { return .codexConnection }
        return !account.signedIn && account.requiresSignIn ? .codexAccount : nil
    }
}
