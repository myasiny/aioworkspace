import Foundation
import CoreMedia

// Each recognizer gets a clock in its converted sample rate, anchored to the
// common capture start. Device PTS values may use a different clock domain.
struct AudioInputTimeline {
    private(set) var end = CMTime.zero
    private var sourceAnchor: CMTime?
    private var captureAnchor: CMTime?

    mutating func discontinuity() { sourceAnchor = nil; captureAnchor = nil }

    mutating func start(sourceTime: CMTime, capturedAt: CMTime, origin: CMTime,
                        frames: UInt32, sampleRate: Double) throws -> CMTime {
        guard frames > 0, sampleRate.isFinite, sampleRate > 0, sampleRate <= Double(Int32.max), sampleRate.rounded() == sampleRate else {
            throw MemoryError("Invalid converted audio timing.")
        }
        let scale = CMTimeScale(sampleRate)
        let elapsed = CMTimeSubtract(capturedAt, origin)
        let wallTime = elapsed.isNumeric && elapsed >= .zero ? elapsed : end
        let validSource = sourceTime.isNumeric
        if captureAnchor == nil || (validSource && (sourceAnchor == nil || sourceAnchor?.epoch != sourceTime.epoch)) {
            captureAnchor = CMTimeMaximum(end, wallTime)
            sourceAnchor = validSource ? sourceTime : nil
        }
        var candidate = wallTime
        if validSource, let anchor = sourceAnchor, let captureAnchor, sourceTime.epoch == anchor.epoch {
            let delta = CMTimeSubtract(sourceTime, anchor)
            if delta >= .zero { candidate = CMTimeAdd(captureAnchor, delta) }
            else {
                // A device clock reset must not rewind the recognizer.
                self.sourceAnchor = sourceTime; self.captureAnchor = CMTimeMaximum(end, wallTime)
                candidate = self.captureAnchor!
            }
        }
        // Round UP to the output sample grid, and always advance by the exact
        // converted frame count. Repeated/backward PTS and resampler rounding
        // can never overlap previously submitted audio; real gaps remain gaps.
        let start = CMTimeConvertScale(CMTimeMaximum(end, candidate), timescale: scale, method: .roundTowardPositiveInfinity)
        end = CMTimeAdd(start, CMTime(value: Int64(frames), timescale: scale))
        return start
    }
}
