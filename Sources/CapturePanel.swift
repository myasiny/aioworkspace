import SwiftUI
import AppKit
import Combine

@MainActor final class CapturePanelController {
    private let recorder: RecordingController
    private let suggestions: LiveCallSuggestions
    private var panel: NSPanel?
    private var suggestionPanel: NSPanel?
    private var subscription: AnyCancellable?
    private var suggestionSubscription: AnyCancellable?
    init(recorder: RecordingController, suggestions: LiveCallSuggestions) {
        self.recorder = recorder
        self.suggestions = suggestions
        subscription = recorder.$state.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] state in
            guard let self, self.recorder.state == state else { return }
            if state == .recording { self.show() }
            if state == .idle { self.panel?.orderOut(nil) }
            if state == .stopping || state == .idle { self.suggestions.end() }
        }
        suggestionSubscription = suggestions.$visible.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateSuggestionPanel()
        }
    }
    func show() {
        if panel == nil {
            let bounds = NSRect(x: 0, y: 0, width: 320, height: 120)
            let panel = NSPanel(contentRect: bounds,
                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "YasinJr capture controls"
            panel.appearance = NSAppearance(named: .aqua)
            panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
            panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true; panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let controls = NSHostingView(rootView: CaptureControls(recorder: recorder, suggestions: suggestions).tint(.jrBlue))
            // Keep the hosting view below the window content view so it cannot size the panel.
            controls.sizingOptions = []
            controls.safeAreaRegions = []
            controls.frame = bounds
            controls.autoresizingMask = [.width, .height]
            let content = NSView(frame: bounds)
            content.addSubview(controls)
            panel.contentView = content
            if let screen = NSScreen.main {
                let frame = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 22, y: frame.minY + 30))
            }
            self.panel = panel
        }
        panel?.orderFrontRegardless()
        updateSuggestionPanel()
    }

    private func updateSuggestionPanel() {
        guard let panel else { return }
        guard recorder.state == .recording, suggestions.visible else {
            if let suggestionPanel {
                if suggestionPanel.parent != nil { panel.removeChildWindow(suggestionPanel) }
                suggestionPanel.orderOut(nil)
            }
            return
        }
        let bounds = NSRect(x: 0, y: 0, width: 320, height: 128)
        if suggestionPanel == nil {
            let toast = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            toast.title = "Call Suggestion"
            toast.appearance = NSAppearance(named: .aqua)
            toast.backgroundColor = .clear
            toast.isOpaque = false
            toast.hasShadow = true
            toast.isFloatingPanel = true
            toast.hidesOnDeactivate = false
            toast.isReleasedWhenClosed = false
            toast.collectionBehavior = panel.collectionBehavior
            let view = NSHostingView(rootView: CallSuggestionCard(recorder: recorder, suggestions: suggestions).tint(.jrBlue))
            view.sizingOptions = []
            view.safeAreaRegions = []
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            let content = NSView(frame: bounds)
            content.addSubview(view)
            toast.contentView = content
            suggestionPanel = toast
        }
        guard let toast = suggestionPanel, toast.parent == nil else { return }
        let above = panel.frame.maxY + 6
        let y = panel.screen.map { above + bounds.height <= $0.visibleFrame.maxY } == false
            ? panel.frame.minY - bounds.height - 6 : above
        toast.setFrameOrigin(NSPoint(x: panel.frame.minX, y: y))
        panel.addChildWindow(toast, ordered: .above)
        toast.orderFrontRegardless()
    }
}

struct CaptureControls: View {
    @ObservedObject var recorder: RecordingController
    @ObservedObject var suggestions: LiveCallSuggestions
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("YasinJr", systemImage: "bolt.fill")
                .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.jrHeading)
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text(recorder.projectName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if !suggestions.history.isEmpty {
                    Button { suggestions.show() } label: { Image(systemName: "bubble.left") }
                        .buttonStyle(.plain).font(.system(size: 11))
                        .accessibilityLabel("Show Call Suggestions").help("Show Call Suggestions")
                }
                if let start = recorder.started { Text(start, style: .timer).font(.system(size: 12, design: .monospaced)) }
            }.foregroundStyle(Color.jrHeading)
            HStack(spacing: 8) {
                Button {
                    Task { await recorder.toggleMicrophone() }
                } label: {
                    Label(recorder.micChanging ? "Changing Mic…" : recorder.micEnabled ? "Mute My Mic" : "Include My Voice", systemImage: recorder.micEnabled ? "mic.fill" : "mic.slash.fill")
                        .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(recorder.micEnabled ? Color.white : Color.jrHeading)
                        .background(recorder.micEnabled ? Color.jrActionBlue : Color.jrCanvas, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(recorder.state != .recording || recorder.micChanging)
                Button { Task { await recorder.stop() } } label: {
                    Label(recorder.state == .stopping ? "Finishing…" : "Stop", systemImage: "stop.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 7).background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(recorder.state != .recording)
            }
            Text(recorder.error ?? (recorder.micEnabled ? "Your mic is included · call app mute is separate" : recorder.callAudioEnabled ? "Mac audio only · your mic is OFF" : "Your mic is OFF · enable it to include your voice"))
                .font(.system(size: 10)).foregroundStyle(recorder.error == nil ? Color.secondary : Color.orange)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.jrSurface)
    }
}

private struct CallSuggestionCard: View {
    @ObservedObject var recorder: RecordingController
    @ObservedObject var suggestions: LiveCallSuggestions

    var body: some View {
        if let item = suggestions.current {
            let kept = recorder.keptSuggestions.contains(item)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(item.title, systemImage: "bubble.left").font(.caption.bold()).foregroundStyle(Color.jrBlue)
                    Spacer()
                    Button { suggestions.dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Hide Suggestion")
                }
                Text(verbatim: item.text).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.jrHeading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text(item.sourceLabel ?? item.source).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(item.source)
                        .accessibilityLabel("Suggestion evidence \(item.source)")
                    Spacer()
                    Button { suggestions.page(-1) } label: { Image(systemName: "chevron.left") }
                        .disabled(suggestions.selected == 0).accessibilityLabel("Previous Suggestion")
                    if suggestions.history.count > 1 { Text("\(suggestions.selected + 1)/\(suggestions.history.count)").monospacedDigit() }
                    Button { suggestions.page(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(suggestions.selected + 1 >= suggestions.history.count).accessibilityLabel("Next Suggestion")
                    Button {
                        recorder.setKept(item, keep: !kept)
                        suggestions.keepCurrent(recorder.keptSuggestions.contains(item))
                    } label: {
                        Label(kept ? "Kept" : "Keep", systemImage: kept ? "checkmark" : "pin")
                    }.help(kept ? "Remove this suggestion from the transcript" : "Keep this suggestion in the transcript")
                }.font(.caption)
            }
            .buttonStyle(.borderless)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.jrSurface, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.jrBlue.opacity(0.2)).allowsHitTesting(false) }
        }
    }
}
