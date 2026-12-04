import SwiftUI
import AppKit

struct SetupView: View {
    let issues: [SetupIssue]
    let checking: Bool
    let settings: (() -> Void)?
    let recheck: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("YasinJr setup", systemImage: "bolt.fill")
                .font(.title2.bold()).foregroundStyle(Color.jrHeading)
            if issues.isEmpty { Text("Setup checks passed.").foregroundStyle(.secondary) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        ForEach(issues) { issue in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(issue.title).font(.callout.bold())
                                Text(issue.instructions).font(.callout).foregroundStyle(.secondary)
                                if issue == .screenAudio { CapturePermissionButton() }
                                if issue == .microphone {
                                    Button("Open Microphone settings…") {
                                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                                    }.font(.caption)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(maxHeight: 260)
            }
            HStack {
                if let settings { Button("App Settings…", action: settings) }
                Spacer()
                Button(checking ? "Checking…" : "Check again", action: recheck).disabled(checking)
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 490)
    }
}
