import Foundation
import CoreGraphics

public enum VoiceStateMachineEffect: Equatable, Sendable {
    case startRecording(attemptId: UInt64)
    case triggerLightHaptic
    case stopAndTranscribe(durationSeconds: TimeInterval)
    case cancelAndDeleteAudio
    case interruptAndKeepAudio(durationSeconds: TimeInterval)
    case interruptAndDiscardAudio
}

/// Deterministic voice gesture & duration state machine.
public struct VoiceInputStateMachine: Sendable {
    public static let holdThresholdSeconds: TimeInterval = 0.6
    public static let cancelDragThresholdPoints: CGFloat = 60.0
    public static let interruptionKeepThresholdSeconds: TimeInterval = 0.5
    public static let standardMaxDurationSeconds: TimeInterval = 180.0
    public static let appleCloudMaxDurationSeconds: TimeInterval = 60.0
    public static let countdownWarningWindowSeconds: TimeInterval = 10.0

    public private(set) var state: VoiceBarState = .idle
    public private(set) var currentAttemptId: UInt64 = 0
    public private(set) var recordingStartedAt: TimeInterval?
    public private(set) var maxDurationSeconds: TimeInterval = VoiceInputStateMachine.standardMaxDurationSeconds
    public private(set) var elapsedSeconds: TimeInterval = 0

    public init() {}

    public var warningThresholdSeconds: TimeInterval {
        max(0, maxDurationSeconds - Self.countdownWarningWindowSeconds)
    }

    private static let clockEpsilon: TimeInterval = 1e-9

    public var isInCountdownWarning: Bool {
        state.isActiveRecording
            && (elapsedSeconds + Self.clockEpsilon) >= warningThresholdSeconds
            && (elapsedSeconds + Self.clockEpsilon) < maxDurationSeconds
    }

    public var remainingCountdownSeconds: Int {
        guard state.isActiveRecording else { return 0 }
        return max(0, Int(ceil(maxDurationSeconds - elapsedSeconds)))
    }

    public func isCurrentAttempt(_ attemptId: UInt64) -> Bool {
        attemptId == currentAttemptId && state.isActiveRecording
    }

    public mutating func resetToIdle() {
        state = .idle
        recordingStartedAt = nil
        elapsedSeconds = 0
    }

    public mutating func setExternalState(_ newState: VoiceBarState) {
        state = newState
        if !newState.isActiveRecording {
            recordingStartedAt = nil
            elapsedSeconds = 0
        }
    }

    public mutating func pressBegan(
        now: TimeInterval,
        maxDuration: TimeInterval = VoiceInputStateMachine.standardMaxDurationSeconds
    ) -> [VoiceStateMachineEffect] {
        guard state == .idle else {
            return []
        }
        currentAttemptId &+= 1
        recordingStartedAt = now
        maxDurationSeconds = maxDuration
        elapsedSeconds = 0
        state = .arming
        return [.startRecording(attemptId: currentAttemptId)]
    }

    public mutating func tick(now: TimeInterval) -> [VoiceStateMachineEffect] {
        guard state.isActiveRecording, let startedAt = recordingStartedAt else {
            return []
        }
        let elapsed = max(0, now - startedAt)
        elapsedSeconds = elapsed
        var effects: [VoiceStateMachineEffect] = []

        if state == .arming && (elapsed + Self.clockEpsilon) >= Self.holdThresholdSeconds {
            state = .hold
            effects.append(.triggerLightHaptic)
        }

        if (elapsed + Self.clockEpsilon) >= maxDurationSeconds {
            let finalDuration = min(elapsed, maxDurationSeconds)
            state = .transcribing
            recordingStartedAt = nil
            elapsedSeconds = finalDuration
            effects.append(.stopAndTranscribe(durationSeconds: finalDuration))
        }

        return effects
    }

    public mutating func dragChanged(upwardDistance: CGFloat) -> [VoiceStateMachineEffect] {
        // Strictly ignore drag during arming (< 0.6s) so quick-tap hand jitter never cancels.
        switch state {
        case .hold:
            if upwardDistance >= Self.cancelDragThresholdPoints {
                state = .holdCancel
            }
        case .holdCancel:
            if upwardDistance < Self.cancelDragThresholdPoints {
                state = .hold
            }
        default:
            break
        }
        return []
    }

    public mutating func pressEnded(now: TimeInterval) -> [VoiceStateMachineEffect] {
        guard state.isActiveRecording, let startedAt = recordingStartedAt else {
            return []
        }
        let elapsed = max(0, now - startedAt)
        elapsedSeconds = elapsed

        switch state {
        case .arming:
            if (elapsed + Self.clockEpsilon) < Self.holdThresholdSeconds {
                state = .locked
                return []
            } else {
                state = .transcribing
                recordingStartedAt = nil
                return [.stopAndTranscribe(durationSeconds: elapsed)]
            }
        case .hold:
            state = .transcribing
            recordingStartedAt = nil
            return [.stopAndTranscribe(durationSeconds: elapsed)]
        case .holdCancel:
            resetToIdle()
            return [.cancelAndDeleteAudio]
        case .locked:
            return []
        default:
            return []
        }
    }

    public mutating func lockedCancelTapped() -> [VoiceStateMachineEffect] {
        guard state == .locked else { return [] }
        resetToIdle()
        return [.cancelAndDeleteAudio]
    }

    public mutating func lockedFinishTapped(now: TimeInterval) -> [VoiceStateMachineEffect] {
        guard state == .locked else { return [] }
        let elapsed = recordingStartedAt.map { max(0, now - $0) } ?? elapsedSeconds
        elapsedSeconds = elapsed
        recordingStartedAt = nil
        state = .transcribing
        return [.stopAndTranscribe(durationSeconds: elapsed)]
    }

    public mutating func handleInterruption(now: TimeInterval) -> [VoiceStateMachineEffect] {
        // Strict idempotency guard: only active recording states respond once.
        guard state.isActiveRecording else {
            return []
        }
        let elapsed = recordingStartedAt.map { max(0, now - $0) } ?? elapsedSeconds
        recordingStartedAt = nil
        elapsedSeconds = elapsed
        if (elapsed + Self.clockEpsilon) < Self.interruptionKeepThresholdSeconds {
            state = .idle
            elapsedSeconds = 0
            return [.interruptAndDiscardAudio]
        } else {
            // Caller attaches retained audio URL to transition into .interrupted(durationSeconds:audioURL:)
            return [.interruptAndKeepAudio(durationSeconds: elapsed)]
        }
    }

    public mutating func abortActiveRecordingForNavigation() -> [VoiceStateMachineEffect] {
        guard state.isActiveRecording else {
            return []
        }
        resetToIdle()
        return [.cancelAndDeleteAudio]
    }
}
