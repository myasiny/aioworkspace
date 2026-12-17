import SwiftUI
import AppKit
import Combine

@MainActor final class CapturePanelController {
    private let recorder: RecordingController
    private var panel: NSPanel?
    private var subscription: AnyCancellable?
    init(recorder: RecordingController) {
        self.recorder = recorder
        subscription = recorder.$state.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] state in
            guard let self, self.recorder.state == state else { return }
            if state == .recording { self.show() }
            if state == .idle { self.panel?.orderOut(nil) }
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
            let controls = NSHostingView(rootView: CaptureControls(recorder: recorder).tint(.jrBlue))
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
    }
}

struct CaptureControls: View {
    @ObservedObject var recorder: RecordingController
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("YasinJr", systemImage: "bolt.fill")
                .font(.system(size: 14, weight: .bold)).foregroundStyle(Color.jrHeading)
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 7, height: 7)
                Text(recorder.projectName).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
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
