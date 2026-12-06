import Foundation

/// Matches finished live clips (`CallClipRecorder.FinishedClip`) to the hits (transmissions)
/// they recorded.
public enum ClipHitMatcher {
    /// Slack for the recorder's clamping of event times to the audio it had received.
    public static let defaultTolerance: TimeInterval = 0.25

    /// Whether a hit on `system`/`tgid` from `start` to `end` was recorded in `clip`: same
    /// system, same (normalised) talkgroup, and the hit overlaps the clip's call time (from
    /// `callStart` to the clip's end, so a previous call on the same talkgroup that merely
    /// falls inside the pre-roll doesn't match). Continuation clips (`isContinuation`) match
    /// the same long hit as the clip before them.
    public static func matches(_ clip: CallClipRecorder.FinishedClip, system: String, tgid: String,
                               start: Date, end: Date, tolerance: TimeInterval = defaultTolerance) -> Bool {
        guard system == clip.info.system, CallRecord.isTalkgroupID(tgid),
              CallRecord.normalize(tgid: tgid) == clip.info.tgid else { return false }
        let clipEnd = clip.start.addingTimeInterval(clip.duration)
        return start <= clipEnd.addingTimeInterval(tolerance)
            && max(start, end) >= clip.callStart.addingTimeInterval(-tolerance)
    }

    /// Indices in `hits` that `clip` recorded and that don't have a clip yet (`hasClip`
    /// false). A hit keeps the first clip assigned to it, so continuation files of a long call
    /// don't replace the clip that has its start.
    public static func indices<H>(for clip: CallClipRecorder.FinishedClip, in hits: [H],
                                  system: (H) -> String, tgid: (H) -> String,
                                  start: (H) -> Date, end: (H) -> Date, hasClip: (H) -> Bool,
                                  tolerance: TimeInterval = defaultTolerance) -> [Int] {
        hits.indices.filter { i in
            let h = hits[i]
            return !hasClip(h) && matches(clip, system: system(h), tgid: tgid(h), start: start(h), end: end(h),
                                          tolerance: tolerance)
        }
    }
}
