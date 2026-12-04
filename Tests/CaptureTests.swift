import Foundation
import AVFoundation
import CoreMedia
import Speech
import ScreenCaptureKit

private final class CaptureErrors: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [String] = []
    func add(_ error: String) { lock.lock(); defer { lock.unlock() }; errors.append(error) }
    func read() -> [String] { lock.lock(); defer { lock.unlock() }; return errors }
}
@MainActor enum CaptureRegression {
    static func timing(check: (Bool, String) throws -> Void) throws {
        var clock = AudioInputTimeline()
        let origin = CMTime(seconds: 1000, preferredTimescale: 48_000)
        let captured = CMTime(seconds: 1000.25, preferredTimescale: 48_000)
        let first = try clock.start(sourceTime: .zero, capturedAt: captured, origin: origin, frames: 170, sampleRate: 16_000)
        let previousEnd = clock.end
        let second = try clock.start(sourceTime: .zero, capturedAt: captured, origin: origin, frames: 171, sampleRate: 16_000)
        try check(abs(first.seconds - 0.25) < 0.0001 && second >= previousEnd, "Different device and host clocks cannot collapse repeated buffers to zero")
        var ordered = true
        for i in 0..<10000 {
            let end = clock.end
            let source = CMTime(value: Int64((i % 43) * 512), timescale: 48_000)
            let start = try clock.start(sourceTime: source, capturedAt: captured, origin: origin, frames: i % 3 == 0 ? 170 : 171, sampleRate: 16_000)
            ordered = ordered && start >= end && CMTimeSubtract(clock.end, start) == CMTime(value: i % 3 == 0 ? 170 : 171, timescale: 16_000)
        }
        try check(ordered, "Resampled frame rounding and repeated/backward timestamps never overlap across 10,000 buffers")
        var gaps = AudioInputTimeline()
        _ = try gaps.start(sourceTime: .zero, capturedAt: origin, origin: origin, frames: 160, sampleRate: 16_000)
        let afterGap = try gaps.start(sourceTime: CMTime(seconds: 5, preferredTimescale: 48_000), capturedAt: origin, origin: origin, frames: 160, sampleRate: 16_000)
        try check(afterGap.seconds >= 5, "Real gaps in system audio remain gaps in transcript time")
        gaps.discontinuity()
        let resumed = try gaps.start(sourceTime: .zero, capturedAt: CMTime(seconds: 1010, preferredTimescale: 48_000), origin: origin, frames: 160, sampleRate: 16_000)
        try check(resumed.seconds >= 10, "Microphone resume reanchors after a muted interval")
        let end = gaps.end
        let invalid = try gaps.start(sourceTime: .invalid, capturedAt: .invalid, origin: origin, frames: 160, sampleRate: 16_000)
        try check(invalid >= end, "Invalid input timestamps cannot rewind audio")
        try check(!AudioCapture.makeConfiguration(callAudio: true).captureMicrophone && AudioCapture.makeConfiguration(callAudio: true).capturesAudio, "Every capture starts with microphone hardware disabled and Mac audio available")
        try check(!AudioCapture.makeConfiguration(callAudio: false).captureMicrophone && !RecordingController().micEnabled, "Mic stays off by default even in microphone-only sessions")
        try check(CapturePermission.isDenied(NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)), "ScreenCaptureKit consent denial gets actionable permission recovery")
        try check(!CapturePermission.isDenied(NSError(domain: "Unrelated", code: SCStreamError.Code.userDeclined.rawValue)), "Other capture failures are not misreported as a permission denial")
    }
    static func sample(frames: AVAudioFrameCount, at time: CMTime) throws -> CMSampleBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        pcm.frameLength = frames
        memset(pcm.floatChannelData![0], 0, Int(frames) * MemoryLayout<Float>.size)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: Int(frames), sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw MemoryError("Could not create synthetic audio fixture.") }
        let dataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: pcm.audioBufferList)
        guard dataStatus == noErr else { throw MemoryError("Could not fill synthetic audio fixture.") }
        CMSampleBufferSetDataReady(sample)
        return sample
    }
    static func engine(check: (Bool, String) throws -> Void) async throws {
        let locales = await SpeechTranscriber.installedLocales
        guard let locale = locales.first(where: { $0.identifier.hasPrefix("en") }) ?? locales.first else {
            print("SKIP: Synthetic speech-engine check requires an already installed language model."); return
        }
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw MemoryError("No installed speech format.") }
        let errors = CaptureErrors()
        let channel = try await SpeechChannel(locale: locale, format: format, label: "Synthetic microphone", onText: { _, _, _ in }, onError: { errors.add($0) })
        let origin = CMClockGetTime(CMClockGetHostTimeClock())
        do {
            // Device timestamps deliberately use a different clock domain from the host.
            for index in 0..<96 {
                let pts = CMTime(value: Int64(index * 512), timescale: 48_000)
                try channel.append(sample(frames: 512, at: pts), origin: origin)
                if index % 8 == 0 { try await Task.sleep(for: .milliseconds(5)) }
            }
            channel.resumeAfterMute()
            for index in 0..<24 {
                try channel.append(sample(frames: 512, at: CMTime(value: Int64(index * 512), timescale: 48_000)), origin: origin)
            }
            channel.closeInput()
            let timer = Task { try await Task.sleep(for: .seconds(25)); await channel.cancel() }
            do { try await channel.finish() } catch { timer.cancel(); throw error }
            timer.cancel()
            let messages = errors.read()
            try check(messages.isEmpty, "On-device speech engine accepts converted and resumed microphone buffers without timestamp errors: \(messages.joined(separator: "; "))")
            let idle = try await SpeechChannel(locale: locale, format: format, label: "Disabled microphone", onText: { _, _, _ in }, onError: { errors.add($0) })
            idle.closeInput(); try await idle.finish()
            try check(errors.read().isEmpty, "Stopping a session whose mic was never enabled finishes without a transcription error")
        } catch { await channel.cancel(); throw error }
    }
}
