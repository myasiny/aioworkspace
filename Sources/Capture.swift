import Foundation
import AVFoundation
import ScreenCaptureKit
import Speech
import Combine

struct TranscriptLine {
    let seconds: Double
    let channel: String
    let text: String
}

// Only the serial capture queue touches converter state. Audio exists in memory only.
final class SpeechChannel: @unchecked Sendable {
    let analyzer: SpeechAnalyzer
    let transcriber: SpeechTranscriber
    let format: AVAudioFormat
    let input: AsyncStream<AnalyzerInput>.Continuation
    var resultTask: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var timeline = AudioInputTimeline()
    private var hasInput = false

    init(locale: Locale, format: AVAudioFormat, label: String,
         onText: @escaping @Sendable (String, Double, Bool) async -> Void,
         onError: @escaping @Sendable (String) -> Void) async throws {
        transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        self.format = format
        analyzer = SpeechAnalyzer(modules: [transcriber])
        let (sequence, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
        input = continuation
        let transcriber = self.transcriber
        resultTask = Task {
            do {
                for try await result in transcriber.results {
                    await onText(String(result.text.characters), max(0, result.range.start.seconds), result.isFinal)
                }
            } catch { if !Task.isCancelled { onError("\(label) transcription: \(error.localizedDescription)") } }
        }
        do {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: sequence)
        } catch { resultTask?.cancel(); await analyzer.cancelAndFinishNow(); throw error }
    }

    func append(_ sample: CMSampleBuffer, origin: CMTime) throws {
        guard let desc = sample.formatDescription else { return }
        let sourceFormat = AVAudioFormat(cmAudioFormatDescription: desc)
        let frames = AVAudioFrameCount(sample.numSamples)
        guard frames > 0 else { return }
        let size = AudioBufferList.sizeInBytes(maximumBuffers: Int(sourceFormat.channelCount))
        let list = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: size)
        defer { list.deallocate() }
        var retained: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil,
            bufferListOut: list, bufferListSize: size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment), blockBufferOut: &retained)
        guard status == noErr, let source = AVAudioPCMBuffer(pcmFormat: sourceFormat, bufferListNoCopy: list, deallocator: nil) else {
            throw MemoryError.message("Could not read captured audio (\(status)).")
        }
        source.frameLength = frames
        if inputFormat != sourceFormat {
            converter = AVAudioConverter(from: sourceFormat, to: format)
            converter?.primeMethod = .none
            inputFormat = sourceFormat
        }
        guard let converter else { throw MemoryError.message("Unsupported audio format.") }
        let capacity = AVAudioFrameCount(ceil(Double(frames) * format.sampleRate / sourceFormat.sampleRate)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var conversionError: NSError?
        let conversionStatus = converter.convert(to: output, error: &conversionError) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return source
        }
        if let conversionError { throw conversionError }
        guard conversionStatus != .error else { throw MemoryError.message("Audio conversion failed.") }
        guard output.frameLength > 0 else { return }
        let start = try timeline.start(sourceTime: sample.presentationTimeStamp,
            capturedAt: CMClockGetTime(CMClockGetHostTimeClock()), origin: origin,
            frames: output.frameLength, sampleRate: format.sampleRate)
        hasInput = true
        let result = input.yield(AnalyzerInput(buffer: output, bufferStartTime: start))
        if case .dropped = result { throw MemoryError.message("Transcription could not keep up. Capture stopped to avoid silently losing speech.") }
    }
    func resumeAfterMute() { timeline.discontinuity(); converter?.reset() }
    func closeInput() { input.finish() }
    func finish() async throws {
        if !hasInput { await cancel(); return }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultTask?.value
    }
    func cancel() async {
        resultTask?.cancel()
        input.finish()
        await analyzer.cancelAndFinishNow()
        await resultTask?.value
    }
}

enum CapturePermission {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    static func isDenied(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue
    }
    static let deniedMessage = "macOS rejected YasinJr’s screen & system audio permission. If it already looks enabled, remove YasinJr with the − button, add this app again, and enable it. Then quit and reopen YasinJr."
}

final class AudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.yasinjr.audio", qos: .userInitiated)
    private var stream: SCStream?
    private var mic: SpeechChannel?
    private var system: SpeechChannel?
    private var origin = CMTime.zero
    private var configuration: SCStreamConfiguration?
    private var microphoneAllowed = false
    private var reportedError = false
    private var lastMicSignal = Date.distantPast
    private var lastCallSignal = Date.distantPast
    var onError: (@Sendable (String) -> Void)?
    var onLevel: (@Sendable (String) -> Void)?

    static func contentFilter() async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw MemoryError.message("No display available for system audio capture.") }
        return SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
    }
    func start(mic: SpeechChannel, system: SpeechChannel?, filter: SCContentFilter, onError: @escaping @Sendable (String) -> Void) async throws {
        self.onError = onError
        let config = Self.makeConfiguration(callAudio: system != nil)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        if system != nil { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        queue.sync {
            self.mic = mic; self.system = system; self.microphoneAllowed = false
            self.origin = CMClockGetTime(CMClockGetHostTimeClock()); self.reportedError = false
        }
        self.stream = stream; self.configuration = config
        do { try await stream.startCapture() }
        catch { self.stream = nil; self.configuration = nil; queue.sync { self.mic = nil; self.system = nil }; throw error }
    }
    static func makeConfiguration(callAudio: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = 2; config.height = 2
        config.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
        config.showsCursor = false
        config.capturesAudio = callAudio
        config.captureMicrophone = false
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000; config.channelCount = 1
        return config
    }
    func setMicrophoneEnabled(_ enabled: Bool) async throws {
        guard let stream, let configuration else { throw MemoryError("Capture is not running.") }
        // Close the gate before asking macOS to stop the hardware stream.
        if !enabled { queue.sync { microphoneAllowed = false } }
        configuration.captureMicrophone = enabled
        try await stream.updateConfiguration(configuration)
        queue.sync {
            if enabled { mic?.resumeAfterMute() }
            microphoneAllowed = enabled
        }
    }
    func stop() async throws {
        queue.sync { microphoneAllowed = false }
        var stopError: Error?
        if let stream { do { try await stream.stopCapture() } catch { stopError = error } }
        stream = nil; configuration = nil
        queue.sync { mic?.closeInput(); system?.closeInput(); mic = nil; system = nil }
        if let stopError { throw stopError }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { onError?("Audio capture stopped: \(error.localizedDescription)") }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Screen frames are discarded immediately and are never rendered or written.
        guard type == .audio || type == .microphone, sampleBuffer.isValid else { return }
        guard type != .microphone || microphoneAllowed else { return }
        do {
            try (type == .microphone ? mic : system)?.append(sampleBuffer, origin: origin)
            let now = Date()
            if type == .microphone, now.timeIntervalSince(lastMicSignal) > 1 { lastMicSignal = now; onLevel?("Microphone") }
            if type == .audio, now.timeIntervalSince(lastCallSignal) > 1 { lastCallSignal = now; onLevel?("Call audio") }
        } catch {
            if !reportedError { reportedError = true; onError?(error.localizedDescription) }
        }
    }
}

@MainActor final class RecordingController: ObservableObject {
    enum State { case idle, preparing, recording, stopping }
    @Published var state: State = .idle
    @Published var message = "Ready when you are"
    @Published var partialMic = ""
    @Published var partialCall = ""
    @Published var started: Date?
    @Published var lineCount = 0
    @Published private(set) var micEnabled = false
    @Published private(set) var micChanging = false
    @Published private(set) var callAudioEnabled = true
    @Published var micSeen = false
    @Published var callSeen = false
    @Published var error: String?
    @Published private(set) var needsCapturePermission = false
    @Published private(set) var keptSuggestions: [CallSuggestion] = []
    var onFinalSpeech: ((TranscriptLine) -> Void)?
    private var capture: AudioCapture?
    private var channels: [SpeechChannel] = []
    private var lines: [TranscriptLine] = []
    private var item: KnowledgeJob?
    private var project: MemoryProject?
    private var library: LibraryStore?
    var active: Bool { state != .idle }
    var projectName: String { project?.name ?? "Call" }

    func start(library: LibraryStore, localeID: String, callAudio: Bool, title: String) async {
        guard state == .idle, let project = library.project else { return }
        state = .preparing; message = "Checking macOS audio capture access…"; error = nil; needsCapturePermission = false
        micEnabled = false; micChanging = false; callAudioEnabled = callAudio
        keptSuggestions = []
        item = nil; self.project = nil; self.library = nil; started = nil
        do {
            // Check consent before downloads, speech channels, or a transcript job.
            let filter = try await AudioCapture.contentFilter()
            message = "Preparing local speech model…"
            guard SpeechTranscriber.isAvailable else { throw MemoryError.message("On-device transcription is unavailable on this Mac.") }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else { throw MemoryError.message("This language is not supported by Apple’s local transcription model.") }
            let module = SpeechTranscriber(locale: locale, preset: .transcription)
            if let install = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                message = "Downloading Apple’s speech model once. Audio capture has not started."
                try await install.downloadAndInstall()
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw MemoryError.message("No local speech audio format is available.") }
            self.library = library; self.project = project
            lines = []; lineCount = 0; partialMic = ""; partialCall = ""; micSeen = false; callSeen = false
            started = Date()
            let actualTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            item = try library.addText(title: actualTitle.isEmpty ? "Call · \(Date().formatted(date: .abbreviated, time: .shortened))" : actualTitle,
                text: "# Call transcript\n\nPreparing capture. Audio is not saved.\n", kind: "Transcript")
            let onError: @Sendable (String) -> Void = { [weak self] text in Task { @MainActor in await self?.fail(text) } }
            let mic = try await SpeechChannel(locale: locale, format: format, label: "Microphone", onText: { [weak self] text, seconds, final in
                await self?.receive(text, seconds: seconds, final: final, channel: "You / microphone")
            }, onError: onError)
            channels.append(mic)
            var call: SpeechChannel?
            if callAudio {
                call = try await SpeechChannel(locale: locale, format: format, label: "Call audio", onText: { [weak self] text, seconds, final in
                    await self?.receive(text, seconds: seconds, final: final, channel: "Call / system audio")
                }, onError: onError)
                channels.append(call!)
            }
            let capture = AudioCapture(); self.capture = capture
            capture.onLevel = { [weak self] label in Task { @MainActor in
                if label == "Microphone" { self?.micSeen = true } else { self?.callSeen = true }
            } }
            message = "Waiting for macOS audio capture permission…"
            try await capture.start(mic: mic, system: call, filter: filter, onError: onError)
            if let error { throw MemoryError.message(error) }
            state = .recording; message = callAudio ? "Capturing Mac audio · your mic is off" : "Ready · your mic is off"
            try persist(ended: false)
        } catch {
            _ = try? await capture?.stop(); capture = nil
            for channel in channels { await channel.cancel() }; channels = []
            needsCapturePermission = CapturePermission.isDenied(error)
            self.error = needsCapturePermission ? CapturePermission.deniedMessage : error.localizedDescription
            message = needsCapturePermission ? "Screen & system audio permission needs attention" : "Could not start capture"
            try? persist(ended: true, interruption: error.localizedDescription)
            if let item, let project = self.project { try? library.finishRecording(item.id, in: project, error: error.localizedDescription) }
            state = .idle
        }
    }
    func toggleMicrophone() async {
        guard state == .recording, !micChanging, let capture else { return }
        micChanging = true; defer { if self.capture === capture { micChanging = false } }
        let enable = !micEnabled
        var changingHardware = false
        do {
            if enable {
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                guard allowed else { throw MemoryError("Allow Microphone access for YasinJr in System Settings → Privacy & Security.") }
                guard state == .recording, self.capture === capture else { return }
            }
            changingHardware = true
            try await capture.setMicrophoneEnabled(enable)
            guard state == .recording, self.capture === capture else { try? await capture.setMicrophoneEnabled(false); return }
            micEnabled = enable; micSeen = false; error = nil
            message = enable ? "Capturing your mic\(callAudioEnabled ? " + Mac audio" : "")" : callAudioEnabled ? "Capturing Mac audio · your mic is off" : "Ready · your mic is off"
        } catch {
            guard state == .recording, self.capture === capture else { return }
            self.error = error.localizedDescription
            if changingHardware { await fail("Could not change the mic; capture stopped: \(error.localizedDescription)") }
        }
    }
    private func receive(_ text: String, seconds: Double, final: Bool, channel: String) {
        guard state != .idle else { return }
        if channel.hasPrefix("You") { partialMic = final || !micEnabled ? "" : text } else { partialCall = final ? "" : text }
        if final && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = TranscriptLine(seconds: seconds, channel: channel, text: text)
            lines.append(line); lineCount = lines.count
            do { try persist(ended: false) } catch { Task { await fail("Could not save transcript: \(error.localizedDescription)") } }
            if state == .recording { onFinalSpeech?(line) }
        }
    }
    func setKept(_ suggestion: CallSuggestion, keep: Bool) {
        guard state == .recording else { return }
        let previous = keptSuggestions
        if keep, !previous.contains(suggestion) { keptSuggestions.append(suggestion) }
        if !keep { keptSuggestions.removeAll { $0.id == suggestion.id } }
        do { try persist(ended: false) }
        catch {
            keptSuggestions = previous
            self.error = "Could not update kept suggestions: \(error.localizedDescription)"
        }
    }
    private func persist(ended: Bool, interruption: String? = nil) throws {
        guard let library, let item, let project, let started else { return }
        var text = "# \(item.title)\n\nProject: \(project.name)\nStarted: \(started.ISO8601Format())\n"
        text += ended ? "Ended: \(Date().ISO8601Format())\n" : "Status: Capture in progress. If the app was interrupted, this contains only saved final speech results.\n"
        text += "\nYour microphone starts off and is included only while explicitly enabled in YasinJr. This control is independent of your call app’s mute control.\n"
        text += "\nOn-device transcript. No audio file is created. Channel labels identify audio sources, not individual people. Verify names and decisions.\n"
        if let interruption { text += "\nCapture interrupted: \(interruption)\n" }
        if lines.isEmpty { text += "\nNo finalized speech recognized yet.\n" }
        for line in lines.sorted(by: { $0.seconds < $1.seconds }) {
            let seconds = Int(line.seconds)
            text += "\n[\(String(format: "%02d:%02d", seconds / 60, seconds % 60))] **\(line.channel)**\n\n\(line.text)\n"
        }
        if !keptSuggestions.isEmpty {
            text += "\n## Suggestions kept during the call\n\nAI suggestions saved by the user. Keep these separate from words spoken, decisions, and commitments.\n"
            for suggestion in keptSuggestions {
                text += "\n- \(suggestion.title) · \(suggestion.text) [Project reference: \(suggestion.source)]"
            }
            text += "\n"
        }
        try library.replaceText(item, text: text, in: project)
    }
    func stop(interruption: String? = nil) async {
        guard state == .recording else { return }
        state = .stopping; micEnabled = false; micChanging = false; message = "Finishing transcript…"
        do { try await capture?.stop() } catch { self.error = error.localizedDescription }
        capture = nil
        for channel in channels {
            do { try await channel.finish() } catch { self.error = error.localizedDescription; await channel.cancel() }
        }
        channels = []
        do { try persist(ended: true, interruption: interruption ?? error) } catch { self.error = "Could not save final transcript: \(error.localizedDescription)" }
        if let item, let project, let library {
            do { try library.finishRecording(item.id, in: project, error: interruption ?? error) } catch { self.error = error.localizedDescription }
        }
        state = .idle; message = "Transcript queued · \(lineCount) passages"; partialMic = ""; partialCall = ""
    }
    private func fail(_ text: String) async {
        error = text
        if state == .recording { await stop(interruption: text) }
    }
}
