import SwiftUI

public struct VoiceCancelFloatingCapsuleView: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "xmark.circle.fill")
                .font(.footnote.weight(.semibold))
            Text(AppLocalization.localized("Release finger to cancel recording"))
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red, in: Capsule())
        .shadow(color: Color.black.opacity(0.18), radius: 8, y: 2)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("acp-voice-cancel-capsule")
    }
}

/// Full-width voice input bar rendered at Tier 1.8 of SessionComposerView.
/// Keeps `VoicePressTrackView` mounted with identical UIKit view identity across
/// `idle`/`arming`/`hold`/`hold-cancel` so state transitions never trigger `touchesCancelled`.
public struct VoiceInputBarView: View {
    @ObservedObject var coordinator: VoiceInputCoordinator
    let target: VoiceSessionTarget
    var onPressTrackViewCreated: ((VoicePressTrackUIView) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    public init(
        coordinator: VoiceInputCoordinator,
        target: VoiceSessionTarget,
        onPressTrackViewCreated: ((VoicePressTrackUIView) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.target = target
        self.onPressTrackViewCreated = onPressTrackViewCreated
    }

    private var currentState: VoiceBarState {
        coordinator.state(for: target)
    }

    private var isPressTrackEnabled: Bool {
        switch currentState {
        case .idle, .arming, .hold, .holdCancel:
            return true
        case .locked, .transcribing, .error, .interrupted, .missingKey, .invalidConfig:
            return false
        }
    }

    private var isPressActiveHere: Bool {
        coordinator.activeRecordingTargetMatches(target)
    }

    public var body: some View {
        ZStack {
            // Persistent UIKit touch tracker mounted unconditionally across all press states
            VoicePressTrackView(
                isInteractionEnabled: isPressTrackEnabled,
                onPressBegan: {
                    coordinator.handlePressBegan(for: target)
                },
                onDragUpwardChanged: { distance in
                    coordinator.handleDragUpward(distance, for: target)
                },
                onPressEnded: {
                    coordinator.handlePressEnded(for: target)
                },
                onPressCancelled: {
                    coordinator.handlePressCancelled(for: target)
                },
                onViewCreated: onPressTrackViewCreated
            )
            .frame(maxWidth: .infinity, minHeight: minimumBarHeight)

            // State-driven visual and interactive content
            stateContent
                .frame(maxWidth: .infinity, minHeight: minimumBarHeight)

            #if DEBUG
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("acp-voice-debug-trace")
                .accessibilityValue(Text(verbatim: coordinator.recentStateTransitions.joined(separator: " -> ")))
            #endif
        }
        .frame(maxWidth: .infinity, minHeight: minimumBarHeight)
        .background(backgroundView)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(borderOverlay)
        .scaleEffect(currentState == .arming ? 0.985 : 1.0)
        .animation(.easeOut(duration: 0.12), value: currentState.accessibilityValue)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("acp-voice-bar")
        .accessibilityLabel(AppLocalization.localized("Voice Input"))
        .accessibilityValue(Text(verbatim: currentState.accessibilityValue))
    }

    private var minimumBarHeight: CGFloat {
        switch currentState {
        case .error, .interrupted, .missingKey, .invalidConfig:
            return 42
        default:
            return 38
        }
    }

    @ViewBuilder
    private var backgroundView: some View {
        let isDark = colorScheme == .dark
        let warning = isPressActiveHere && coordinator.isCountdownWarning
        switch currentState {
        case .idle, .arming, .transcribing:
            Color(.systemGray5)
        case .hold:
            if warning {
                Color.red.opacity(isDark ? 0.22 : 0.13)
            } else {
                Color.accentColor.opacity(isDark ? 0.22 : 0.13)
            }
        case .holdCancel, .error:
            Color.red.opacity(isDark ? 0.22 : 0.13)
        case .locked:
            if warning {
                Color.red.opacity(isDark ? 0.22 : 0.13)
            } else {
                Color(.systemBackground)
            }
        case .interrupted, .missingKey, .invalidConfig:
            Color.orange.opacity(isDark ? 0.20 : 0.14)
        }
    }

    @ViewBuilder
    private var borderOverlay: some View {
        let isDark = colorScheme == .dark
        let warning = isPressActiveHere && coordinator.isCountdownWarning
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        switch currentState {
        case .idle, .arming, .transcribing:
            EmptyView()
        case .hold:
            shape.stroke(
                warning
                    ? Color.red.opacity(isDark ? 0.44 : 0.30)
                    : Color.accentColor.opacity(isDark ? 0.42 : 0.28),
                lineWidth: 1
            )
        case .holdCancel, .error:
            shape.stroke(Color.red.opacity(isDark ? 0.44 : 0.30), lineWidth: 1)
        case .locked:
            shape.stroke(
                warning
                    ? Color.red.opacity(isDark ? 0.44 : 0.30)
                    : Color.accentColor.opacity(isDark ? 0.42 : 0.28),
                lineWidth: 1
            )
        case .interrupted, .missingKey, .invalidConfig:
            shape.stroke(Color.orange.opacity(isDark ? 0.42 : 0.30), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch currentState {
        case .idle, .arming:
            idleContent
                .allowsHitTesting(false)
        case .hold:
            holdContent
                .allowsHitTesting(false)
        case .holdCancel:
            holdCancelContent
                .allowsHitTesting(false)
        case .locked:
            lockedContent
        case .transcribing:
            transcribingContent
        case .error(let message, let duration, _):
            errorContent(message: message, duration: duration)
        case .interrupted(let duration, _):
            interruptedContent(duration: duration)
        case .missingKey:
            missingKeyContent
        case .invalidConfig(let message):
            invalidConfigContent(message: message)
        }
    }

    private var idleContent: some View {
        Image(systemName: "mic.fill")
            .font(.system(size: 18.5, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
    }

    private var holdContent: some View {
        let warning = isPressActiveHere && coordinator.isCountdownWarning
        return HStack(spacing: 8) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
            Text(Self.formatDuration(coordinator.elapsedRecordingSeconds))
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(warning ? Color.red : Color.accentColor)
            waveformBars(color: warning ? .red : .accentColor)
            Spacer(minLength: 4)
            if warning {
                Text(countdownRemainingText(coordinator.remainingCountdownSeconds))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            } else {
                Text(AppLocalization.localized("Release to transcribe · Slide up to cancel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
    }

    private var holdCancelContent: some View {
        HStack(spacing: 6) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
            Text(AppLocalization.localized("Release to cancel"))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.red)
        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
    }

    private var lockedContent: some View {
        let warning = isPressActiveHere && coordinator.isCountdownWarning
        return HStack(spacing: 8) {
            Button {
                coordinator.handleLockedCancel(for: target)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                    Text(AppLocalization.localized("Cancel"))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 30)
                .background(Color(.systemGray5), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-cancel-button")

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(Self.formatDuration(coordinator.elapsedRecordingSeconds))
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(warning ? Color.red : Color.primary)
                if warning {
                    Text(countdownRemainingText(coordinator.remainingCountdownSeconds))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else {
                    waveformBars(color: .accentColor)
                }
            }

            Spacer(minLength: 4)

            Button {
                coordinator.handleLockedFinish(for: target)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                    Text(AppLocalization.localized("Finish"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minWidth: 56, minHeight: 30)
                .background(warning ? Color.red : Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-finish-button")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    private var transcribingContent: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(String(format: AppLocalization.localized("Transcribing (%@)..."), coordinator.currentEngineShortName))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button {
                coordinator.handleTranscribingCancel(for: target)
            } label: {
                Text(AppLocalization.localized("Cancel"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(Color(.systemBackground).opacity(0.75), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-cancel-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }

    private func errorContent(message: String, duration: TimeInterval) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text(message)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(String(format: AppLocalization.localized("%@ · Audio preserved, tap Retry"), Self.formatDuration(duration)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button {
                coordinator.handleDiscard(for: target)
            } label: {
                Text(AppLocalization.localized("Discard"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 28)
                    .background(Color(.systemGray5), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-discard-button")

            Button {
                coordinator.handleRetry(for: target)
            } label: {
                Text(AppLocalization.localized("Retry"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-retry-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func interruptedContent(duration: TimeInterval) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(String(format: AppLocalization.localized("Recording interrupted (%@)"), Self.formatDuration(duration)))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(AppLocalization.localized("Audio preserved and ready to transcribe"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button {
                coordinator.handleDiscard(for: target)
            } label: {
                Text(AppLocalization.localized("Discard"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .frame(minHeight: 28)
                    .background(Color(.systemGray5), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-discard-button")

            Button {
                coordinator.handleRetry(for: target)
            } label: {
                Text(AppLocalization.localized("Transcribe"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-retry-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var missingKeyContent: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppLocalization.localized("Cloud API key not configured"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(AppLocalization.localized("Configure it in Home Settings -> Voice Transcription"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button {
                coordinator.handleDismissBanner(for: target)
            } label: {
                Text(AppLocalization.localized("Got It"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color(.systemGray5), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-dismiss-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func invalidConfigContent(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppLocalization.localized("Invalid voice configuration"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button {
                coordinator.handleDismissBanner(for: target)
            } label: {
                Text(AppLocalization.localized("Got It"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color(.systemGray5), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("acp-voice-dismiss-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func waveformBars(color: Color) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<coordinator.meterLevels.count, id: \.self) { index in
                let level = coordinator.meterLevels[index]
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color)
                    .frame(width: 2.5, height: max(4, 16 * level))
            }
        }
        .frame(height: 16)
    }

    private func countdownRemainingText(_ seconds: Int) -> String {
        AppLocalization.localized("\(Int64(max(0, seconds))) seconds remaining")
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
