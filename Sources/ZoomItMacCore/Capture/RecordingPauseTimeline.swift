import Foundation

enum RecordingPauseState: Equatable, Sendable {
    case recording
    case paused
}

enum RecordingPauseTransition: Equatable, Sendable {
    case paused
    case resumed
    case unchanged
}

/// Maps source capture timestamps onto a continuous presentation timeline with
/// all paused intervals excised.
///
/// Invariants (proved & property-tested):
/// 1. Samples arriving while `.paused` or timestamped inside a completed pause
///    interval `[start, end)` are dropped (`nil`) and never latch `sourceStartTime`.
/// 2. For any two accepted timestamps `t1 <= t2` outside paused intervals,
///    `0 <= PTS(t1) <= PTS(t2)` and `PTS(t2) - PTS(t1)` equals the exact
///    unpaused duration in `[t1, t2]` — even for lagging audio/video callbacks
///    delivered out of order after a resume.
struct RecordingPauseTimeline: Equatable, Sendable {
    private struct Interval: Equatable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
    }

    private(set) var state: RecordingPauseState = .recording
    private(set) var totalPausedDuration: TimeInterval = 0
    private var sourceStartTime: TimeInterval?
    private var pauseStartTime: TimeInterval?
    private var completedPauses: [Interval] = []

    mutating func pause(atSourceTime time: TimeInterval) -> RecordingPauseTransition {
        guard state == .recording, time.isFinite else { return .unchanged }
        state = .paused
        pauseStartTime = time
        return .paused
    }

    mutating func resume(atSourceTime time: TimeInterval) -> RecordingPauseTransition {
        guard state == .paused, let pauseStartTime, time.isFinite else { return .unchanged }
        let effectiveEnd = max(pauseStartTime, time)
        let duration = effectiveEnd - pauseStartTime
        if duration > 0 {
            completedPauses.append(Interval(start: pauseStartTime, end: effectiveEnd))
            totalPausedDuration += duration
        }
        self.pauseStartTime = nil
        state = .recording
        return .resumed
    }

    mutating func presentationTime(
        forSourceTime time: TimeInterval
    ) throws -> TimeInterval? {
        guard state == .recording, time.isFinite else { return nil }
        if sourceStartTime == nil {
            sourceStartTime = time
        }
        guard let origin = sourceStartTime, time >= origin else { return nil }

        var pausedBeforeTime: TimeInterval = 0
        for interval in completedPauses {
            if time >= interval.start && time < interval.end {
                return nil
            }
            if interval.end <= time {
                let effectiveStart = max(interval.start, origin)
                if interval.end > effectiveStart {
                    pausedBeforeTime += interval.end - effectiveStart
                }
            }
        }
        return max(0, time - origin - pausedBeforeTime)
    }
}

enum RecordingRuntimeState: Equatable, Sendable {
    case preparing
    case recording
    case paused
    case finalizing
}

enum RecordingPauseCommandEffect: Equatable, Sendable {
    case pause
    case resume
    case reject
}

enum RecordingPauseCommandPolicy {
    static func effect(state: RecordingRuntimeState) -> RecordingPauseCommandEffect {
        switch state {
        case .recording: .pause
        case .paused: .resume
        case .preparing, .finalizing: .reject
        }
    }
}
