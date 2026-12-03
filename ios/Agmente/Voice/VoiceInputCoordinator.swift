import Foundation
import SwiftUI
import AVFoundation
import UIKit

public struct VoiceLiveSessionHandle {
    public let effectiveSessionId: String
    public let isAlive: Bool
    public let readPrompt: () -> String
    public let writePrompt: (String) -> Void

    public init(
        effectiveSessionId: String,
        isAlive: Bool,
        readPrompt: @escaping () -> String,
        writePrompt: @escaping (String) -> Void
    ) {
        self.effectiveSessionId = effectiveSessionId
        self.isAlive = isAlive
        self.readPrompt = readPrompt
        self.writePrompt = writePrompt
    }
}

public struct VoiceEditorFocusContext {
    public let isFocused: Bool
    public let selectionUTF16Range: Range<Int>?
    public let onCursorUpdated: (Int) -> Void

    public init(
        isFocused: Bool,
        selectionUTF16Range: Range<Int>?,
        onCursorUpdated: @escaping (Int) -> Void
    ) {
        self.isFocused = isFocused
        self.selectionUTF16Range = selectionUTF16Range
        self.onCursorUpdated = onCursorUpdated
    }
}

/// Self-contained client-side coordinator for voice recording, per-session recovery slots,
/// interruption handling, ASR transcription, and draft write-back.
@MainActor
public final class VoiceInputCoordinator: ObservableObject {
    public let preferences: VoiceInputPreferencesStore
    public private(set) var keychainStore: VoiceKeychainStoring
    public let tempDirectoryURL: URL

    private var recorderFactory: () -> VoiceAudioRecording
    private var providerFactory: () -> VoiceASRProviding
    private var permissionAuthorizer: VoicePermissionAuthorizing
    private let clock: () -> TimeInterval
    private let hapticFeedback: () -> Void
    private let fileManager: FileManager
    private let notificationCenter: NotificationCenter
    private let shouldObserveSystemNotifications: Bool
    private let asyncStartHook: ((UInt64, @escaping @MainActor () -> Void) -> Void)?

    @Published public var isVoiceBarVisible: Bool {
        didSet {
            preferences.isVoiceBarVisible = isVoiceBarVisible
        }
    }

    @Published public var selectedEngine: VoiceASREngine {
        didSet {
            preferences.selectedEngine = selectedEngine
        }
    }

    @Published public private(set) var activeRecordingTarget: VoiceSessionTarget?
    @Published public private(set) var activeRecordingState: VoiceBarState = .idle
    @Published public private(set) var elapsedRecordingSeconds: TimeInterval = 0
    @Published public private(set) var maxRecordingSeconds: TimeInterval = VoiceInputStateMachine.standardMaxDurationSeconds
    @Published public private(set) var isCountdownWarning: Bool = false
    @Published public private(set) var remainingCountdownSeconds: Int = 0
    @Published public private(set) var meterLevels: [CGFloat] = [0.25, 0.4, 0.55, 0.7, 0.55, 0.4, 0.25]
    @Published public private(set) var sessionSlots: [VoiceSessionTarget: VoiceBarState] = [:]
    @Published public var permissionDeniedAlertMessage: String?
    @Published public private(set) var recentStateTransitions: [String] = []

    /// Wired by AppViewModel without introducing any reverse dependency.
    public var resolveLiveSession: ((VoiceSessionTarget) -> VoiceLiveSessionHandle?)?
    public var activeEditorFocusContextProvider: ((VoiceSessionTarget) -> VoiceEditorFocusContext?)?

    private var stateMachine = VoiceInputStateMachine()
    private var activeRecorder: VoiceAudioRecording?
    private var activeRecordingURL: URL?
    private var tickTimer: Timer?
    private var inFlightTasks: [VoiceSessionTarget: Task<Void, Never>] = [:]
    private var inFlightAudioURLs: [VoiceSessionTarget: URL] = [:]
    private var inFlightDurations: [VoiceSessionTarget: TimeInterval] = [:]
    private var observerTokens: [NSObjectProtocol] = []

    public init(
        defaults: UserDefaults = .standard,
        keychainStore: VoiceKeychainStoring = SystemVoiceKeychainStore(),
        tempDirectoryURL: URL = FileManager.default.temporaryDirectory,
        shouldSweepOrphansOnInit: Bool = false,
        recorderFactory: (() -> VoiceAudioRecording)? = nil,
        providerFactory: (() -> VoiceASRProviding)? = nil,
        permissionAuthorizer: VoicePermissionAuthorizing = SystemVoicePermissionAuthorizer(),
        clock: @escaping () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
        hapticFeedback: @escaping () -> Void = {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.prepare()
            generator.impactOccurred()
        },
        fileManager: FileManager = .default,
        notificationCenter: NotificationCenter = .default,
        shouldObserveSystemNotifications: Bool = true,
        asyncStartHook: ((UInt64, @escaping @MainActor () -> Void) -> Void)? = nil
    ) {
        let prefs = VoiceInputPreferencesStore(defaults: defaults)
        self.preferences = prefs
        self.keychainStore = keychainStore
        self.tempDirectoryURL = tempDirectoryURL
        self.recorderFactory = recorderFactory ?? {
            VoiceAudioRecorder(baseTempURL: tempDirectoryURL, fileManager: fileManager)
        }
        self.providerFactory = providerFactory ?? {
            VoiceASRProviderRouter()
        }
        self.permissionAuthorizer = permissionAuthorizer
        self.clock = clock
        self.hapticFeedback = hapticFeedback
        self.fileManager = fileManager
        self.notificationCenter = notificationCenter
        self.shouldObserveSystemNotifications = shouldObserveSystemNotifications
        self.asyncStartHook = asyncStartHook

        self.isVoiceBarVisible = prefs.isVoiceBarVisible
        self.selectedEngine = prefs.selectedEngine

        if shouldSweepOrphansOnInit {
            VoiceTempFileCleaner.sweepOrphans(baseTempURL: tempDirectoryURL, fileManager: fileManager)
        }

        if shouldObserveSystemNotifications {
            registerSystemNotificationObservers()
        }
    }

    deinit {
        tickTimer?.invalidate()
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        for (_, task) in inFlightTasks {
            task.cancel()
        }
    }

    // MARK: - State Query

    public func state(for target: VoiceSessionTarget) -> VoiceBarState {
        if activeRecordingTarget == target && activeRecordingState.isActiveRecording {
            return activeRecordingState
        }
        return sessionSlots[target] ?? .idle
    }

    public func isHoldCancelActive(for target: VoiceSessionTarget) -> Bool {
        activeRecordingTarget == target && activeRecordingState == .holdCancel
    }

    public func activeRecordingTargetMatches(_ target: VoiceSessionTarget) -> Bool {
        activeRecordingTarget == target && activeRecordingState.isActiveRecording
    }

    public var currentEngineShortName: String {
        selectedEngine.localizedShortName
    }

    // MARK: - Debug / Test Seed Helpers

    public func seedSessionState(_ state: VoiceBarState, for target: VoiceSessionTarget) {
        if state.isActiveRecording {
            activeRecordingTarget = target
            activeRecordingState = state
            stateMachine.setExternalState(state)
        } else {
            sessionSlots[target] = (state == .idle) ? nil : state
        }
        recordTransition(state.accessibilityValue)
    }

    #if DEBUG
    public func installDebugHarness(
        keychainStore: VoiceKeychainStoring,
        recorderFactory: @escaping () -> VoiceAudioRecording,
        providerFactory: @escaping () -> VoiceASRProviding,
        permissionAuthorizer: VoicePermissionAuthorizing
    ) {
        self.keychainStore = keychainStore
        self.recorderFactory = recorderFactory
        self.providerFactory = providerFactory
        self.permissionAuthorizer = permissionAuthorizer
        self.recentStateTransitions = []
        self.permissionDeniedAlertMessage = nil
    }
    #endif

    // MARK: - Press & Gesture Entry Points

    public func handlePressBegan(for target: VoiceSessionTarget) {
        startRecordingInternal(for: target, allowOverwritingRetained: false)
    }

    /// Defensively starts a fresh recording in the same session, immediately deleting any
    /// retained failed/interrupted audio file and clearing the old slot before starting capture.
    public func startNewRecordingDefensivelyOverwritingRetained(for target: VoiceSessionTarget) {
        startRecordingInternal(for: target, allowOverwritingRetained: true)
    }

    private func startRecordingInternal(for target: VoiceSessionTarget, allowOverwritingRetained: Bool) {
        guard !target.sessionId.isEmpty else { return }
        if !allowOverwritingRetained {
            guard state(for: target) == .idle else { return }
        } else {
            switch state(for: target) {
            case .idle, .error, .interrupted:
                break
            case .arming, .hold, .holdCancel, .locked, .transcribing, .missingKey, .invalidConfig:
                return
            }
        }
        guard activeRecordingTarget == nil else { return }

        // 1. Validate endpoint syntax & public-HTTPS rule BEFORE key or permissions
        if selectedEngine.isNetworkEngine {
            let baseURL = preferences.baseURL(for: selectedEngine)
            switch VoiceEndpointValidator.validate(baseURL) {
            case .invalidFormat:
                setSlot(.invalidConfig(message: AppLocalization.localized("Invalid ASR endpoint URL.")), for: target)
                return
            case .insecurePublicHTTP:
                setSlot(.invalidConfig(message: AppLocalization.localized("Public ASR endpoints must use HTTPS.")), for: target)
                return
            case .valid(_, let isLocal):
                // 2. Validate required API key BEFORE permissions or recording
                let requiresKey = (selectedEngine == .dashscope || selectedEngine == .doubao) || !isLocal
                if requiresKey {
                    let storedKey = (try? keychainStore.readKey(for: selectedEngine)) ?? ""
                    if storedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        setSlot(.missingKey, for: target)
                        return
                    }
                }
            }
        }

        // 3. On-demand permissions check (Speech permission ONLY for .apple)
        let micStatus = permissionAuthorizer.microphoneStatus()
        switch micStatus {
        case .denied, .restricted:
            permissionDeniedAlertMessage = AppLocalization.localized(
                "Microphone access is disabled. Open Settings to allow Nonlocal to record voice input."
            )
            return
        case .undetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.permissionAuthorizer.requestMicrophonePermission()
                // If user taps Don't Allow on first prompt, silently stay idle without stacking a custom alert
                guard granted else { return }
                if self.selectedEngine == .apple && self.permissionAuthorizer.speechRecognitionStatus() == .undetermined {
                    _ = await self.permissionAuthorizer.requestSpeechRecognitionPermission()
                }
            }
            return
        case .granted:
            break
        }

        if selectedEngine == .apple {
            let speechStatus = permissionAuthorizer.speechRecognitionStatus()
            switch speechStatus {
            case .denied, .restricted:
                permissionDeniedAlertMessage = AppLocalization.localized(
                    "Speech recognition access is disabled. Open Settings to allow Nonlocal to transcribe on-device."
                )
                return
            case .undetermined:
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.permissionAuthorizer.requestSpeechRecognitionPermission()
                }
                return
            case .granted:
                break
            }
        }

        // Defensive overwrite invariant: delete any stale retained audio in THIS same session only
        if let existingRetained = sessionSlots[target]?.retainedAudioURL {
            VoiceTempFileCleaner.deleteFileIfExists(existingRetained, fileManager: fileManager)
            sessionSlots.removeValue(forKey: target)
        }

        // Determine dynamic duration cap
        let maxDuration: TimeInterval
        if selectedEngine == .apple {
            let onDevice = providerFactory().supportsOnDeviceRecognition(for: AppLocalization.effectiveLanguageCode)
            maxDuration = onDevice
                ? VoiceInputStateMachine.standardMaxDurationSeconds
                : VoiceInputStateMachine.appleCloudMaxDurationSeconds
        } else {
            maxDuration = VoiceInputStateMachine.standardMaxDurationSeconds
        }

        stateMachine.resetToIdle()
        let effects = stateMachine.pressBegan(now: clock(), maxDuration: maxDuration)
        activeRecordingTarget = target
        activeRecordingState = stateMachine.state
        maxRecordingSeconds = maxDuration
        elapsedRecordingSeconds = 0
        isCountdownWarning = false
        remainingCountdownSeconds = Int(VoiceInputStateMachine.countdownWarningWindowSeconds)
        recordTransition("arming")

        startTickTimer()
        processEffects(effects, for: target)
    }

    public func handleDragUpward(_ upwardDistance: CGFloat, for target: VoiceSessionTarget) {
        guard activeRecordingTarget == target else { return }
        let prev = stateMachine.state
        let effects = stateMachine.dragChanged(upwardDistance: upwardDistance)
        activeRecordingState = stateMachine.state
        if stateMachine.state != prev {
            recordTransition(stateMachine.state.accessibilityValue)
        }
        processEffects(effects, for: target)
    }

    public func handlePressEnded(for target: VoiceSessionTarget) {
        guard activeRecordingTarget == target else { return }
        let prev = stateMachine.state
        let effects = stateMachine.pressEnded(now: clock())
        syncStateMachineMetrics()
        if stateMachine.state != prev {
            recordTransition(stateMachine.state.accessibilityValue)
        }
        processEffects(effects, for: target)
    }

    public func handlePressCancelled(for target: VoiceSessionTarget) {
        guard activeRecordingTarget == target else { return }
        handleSystemInterruption()
    }

    public func handleLockedCancel(for target: VoiceSessionTarget) {
        guard activeRecordingTarget == target else { return }
        let effects = stateMachine.lockedCancelTapped()
        processEffects(effects, for: target)
    }

    public func handleLockedFinish(for target: VoiceSessionTarget) {
        guard activeRecordingTarget == target else { return }
        let effects = stateMachine.lockedFinishTapped(now: clock())
        processEffects(effects, for: target)
    }

    public func handleTranscribingCancel(for target: VoiceSessionTarget) {
        guard sessionSlots[target] == .transcribing else { return }
        inFlightTasks[target]?.cancel()
        inFlightTasks.removeValue(forKey: target)
        if let url = inFlightAudioURLs.removeValue(forKey: target) {
            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
        }
        inFlightDurations.removeValue(forKey: target)
        sessionSlots.removeValue(forKey: target)
        recordTransition("idle")
    }

    public func handleRetry(for target: VoiceSessionTarget) {
        guard let slot = sessionSlots[target] else { return }
        switch slot {
        case .error(_, let duration, let url), .interrupted(let duration, let url):
            beginTranscription(for: target, audioURL: url, durationSeconds: duration)
        default:
            break
        }
    }

    public func handleDiscard(for target: VoiceSessionTarget) {
        guard let slot = sessionSlots[target] else { return }
        if let url = slot.retainedAudioURL {
            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
        }
        sessionSlots.removeValue(forKey: target)
        recordTransition("idle")
    }

    public func handleDismissBanner(for target: VoiceSessionTarget) {
        guard let slot = sessionSlots[target] else { return }
        switch slot {
        case .missingKey, .invalidConfig:
            sessionSlots.removeValue(forKey: target)
            recordTransition("idle")
        default:
            break
        }
    }

    /// Manually advance timer tick (used by both live Timer and deterministic virtual-clock unit tests).
    public func processTimerTick() {
        guard let target = activeRecordingTarget, activeRecordingState.isActiveRecording else { return }
        let prev = stateMachine.state
        let effects = stateMachine.tick(now: clock())
        syncStateMachineMetrics()
        if let recorder = activeRecorder, recorder.isRecording {
            let level = CGFloat(max(0.15, min(1.0, recorder.currentMeterLevel)))
            var next = meterLevels
            if !next.isEmpty {
                next.removeFirst()
                next.append(level)
                meterLevels = next
            }
        }
        if stateMachine.state != prev {
            recordTransition(stateMachine.state.accessibilityValue)
        }
        processEffects(effects, for: target)
    }

    // MARK: - Scene Phase & System Interruptions (Idempotent)

    public func handleScenePhaseChanged(_ phase: ScenePhase) {
        // Strictly ignore .inactive (willResignActive) so pulling down Notification Center never interrupts.
        if phase == .background {
            handleSystemInterruption()
        }
    }

    public func handleSystemInterruption() {
        guard let target = activeRecordingTarget, activeRecordingState.isActiveRecording else {
            return
        }
        let effects = stateMachine.handleInterruption(now: clock())
        processEffects(effects, for: target)
    }

    // MARK: - Session Navigation, Placeholder Migration & Deletion Isolation

    public func handleViewDisappeared(for target: VoiceSessionTarget) {
        if activeRecordingTarget == target && activeRecordingState.isActiveRecording {
            let effects = stateMachine.abortActiveRecordingForNavigation()
            processEffects(effects, for: target)
        }
        // Non-recording slots (.transcribing / .error / .interrupted) remain preserved for this target.
    }

    public func handleSessionChanged(
        serverId: UUID,
        oldSessionId: String,
        newSessionId: String,
        effectiveOldSessionId: String
    ) {
        guard oldSessionId != newSessionId else { return }
        let oldTarget = VoiceSessionTarget(serverId: serverId, sessionId: oldSessionId)

        if newSessionId.isEmpty {
            // Session creation failed or active session cleared -> terminate active recording and clear slot
            terminateAndDeleteTarget(oldTarget)
            return
        }

        if effectiveOldSessionId == newSessionId {
            // Placeholder promoted to real session -> preserve active recording and migrate slot key
            handleSessionMigrated(serverId: serverId, from: oldSessionId, to: newSessionId)
            return
        }

        // Switched to a different resolved session -> discard active recording only, preserve non-recording slots
        if activeRecordingTarget == oldTarget && activeRecordingState.isActiveRecording {
            let effects = stateMachine.abortActiveRecordingForNavigation()
            processEffects(effects, for: oldTarget)
        }
    }

    public func handleSessionMigrated(serverId: UUID, from oldSessionId: String, to newSessionId: String) {
        guard oldSessionId != newSessionId, !oldSessionId.isEmpty, !newSessionId.isEmpty else { return }
        let oldTarget = VoiceSessionTarget(serverId: serverId, sessionId: oldSessionId)
        let newTarget = VoiceSessionTarget(serverId: serverId, sessionId: newSessionId)

        if activeRecordingTarget == oldTarget {
            activeRecordingTarget = newTarget
        }
        if let slot = sessionSlots.removeValue(forKey: oldTarget) {
            sessionSlots[newTarget] = slot
        }
        if let task = inFlightTasks.removeValue(forKey: oldTarget) {
            inFlightTasks[newTarget] = task
        }
        if let url = inFlightAudioURLs.removeValue(forKey: oldTarget) {
            inFlightAudioURLs[newTarget] = url
        }
        if let dur = inFlightDurations.removeValue(forKey: oldTarget) {
            inFlightDurations[newTarget] = dur
        }
    }

    public func handleSessionsDeleted(serverId: UUID, sessionIds: Set<String>) {
        for sid in sessionIds where !sid.isEmpty {
            let target = VoiceSessionTarget(serverId: serverId, sessionId: sid)
            terminateAndDeleteTarget(target)
        }
    }

    public func handleServerDeleted(serverId: UUID) {
        if let active = activeRecordingTarget, active.serverId == serverId {
            let effects = stateMachine.abortActiveRecordingForNavigation()
            processEffects(effects, for: active)
        }
        let matchingSlotTargets = sessionSlots.keys.filter { $0.serverId == serverId }
        for target in matchingSlotTargets {
            terminateAndDeleteTarget(target)
        }
        let matchingTaskTargets = inFlightTasks.keys.filter { $0.serverId == serverId }
        for target in matchingTaskTargets {
            terminateAndDeleteTarget(target)
        }
    }

    // MARK: - Connection Test (Independent of Recording State)

    public func testConnection(
        engine: VoiceASREngine,
        baseURL: String,
        model: String,
        resourceId: String,
        apiKey: String?,
        enableDDC: Bool
    ) async -> VoiceConnectionTestResult {
        let config = VoiceASRRequestConfig(
            engine: engine,
            baseURL: baseURL,
            model: model,
            resourceId: resourceId,
            apiKey: apiKey,
            enableDDC: enableDDC,
            vocabulary: VoiceVocabularyParser.parse(preferences.customVocabulary),
            languageCode: AppLocalization.effectiveLanguageCode,
            timeoutSeconds: 30.0
        )
        let storedKeys = keychainStore.allStoredKeys()
        return await providerFactory().testConnection(config: config, storedKeys: storedKeys)
    }

    // MARK: - Private Effect Execution & Transcription

    private func terminateAndDeleteTarget(_ target: VoiceSessionTarget) {
        if activeRecordingTarget == target && activeRecordingState.isActiveRecording {
            let effects = stateMachine.abortActiveRecordingForNavigation()
            processEffects(effects, for: target)
        }
        inFlightTasks.removeValue(forKey: target)?.cancel()
        if let url = inFlightAudioURLs.removeValue(forKey: target) {
            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
        }
        inFlightDurations.removeValue(forKey: target)
        if let removedSlot = sessionSlots.removeValue(forKey: target),
           let retainedURL = removedSlot.retainedAudioURL {
            VoiceTempFileCleaner.deleteFileIfExists(retainedURL, fileManager: fileManager)
        }
    }

    private func processEffects(_ effects: [VoiceStateMachineEffect], for target: VoiceSessionTarget) {
        for effect in effects {
            switch effect {
            case .startRecording(let attemptId):
                let performStart: @MainActor () -> Void = { [weak self] in
                    guard let self else { return }
                    let recorder = self.recorderFactory()
                    recorder.onUnexpectedStop = { [weak self] in
                        Task { @MainActor in
                            self?.handleSystemInterruption()
                        }
                    }
                    do {
                        let url = try recorder.startRecording()
                        // Verify recordingAttemptId is still current (defends against async start races)
                        guard self.stateMachine.isCurrentAttempt(attemptId),
                              self.activeRecordingTarget == target else {
                            recorder.cancelRecording()
                            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: self.fileManager)
                            return
                        }
                        self.activeRecorder = recorder
                        self.activeRecordingURL = url
                    } catch {
                        guard self.stateMachine.isCurrentAttempt(attemptId) else { return }
                        self.stopTickTimer()
                        self.stateMachine.resetToIdle()
                        self.activeRecordingTarget = nil
                        self.activeRecordingState = .idle
                        self.activeRecorder = nil
                        self.activeRecordingURL = nil
                        let redacted = VoiceErrorRedactor.redact(
                            error.localizedDescription,
                            storedKeys: self.keychainStore.allStoredKeys()
                        )
                        self.setSlot(.invalidConfig(message: redacted), for: target)
                    }
                }

                if let asyncStartHook {
                    asyncStartHook(attemptId, performStart)
                } else {
                    performStart()
                }

            case .triggerLightHaptic:
                hapticFeedback()

            case .stopAndTranscribe(let durationSeconds):
                stopTickTimer()
                let stoppedURL = activeRecorder?.stopRecordingSynchronously() ?? activeRecordingURL
                activeRecorder = nil
                activeRecordingURL = nil
                activeRecordingTarget = nil
                activeRecordingState = .idle
                elapsedRecordingSeconds = 0
                isCountdownWarning = false
                if let url = stoppedURL {
                    beginTranscription(for: target, audioURL: url, durationSeconds: durationSeconds)
                }

            case .cancelAndDeleteAudio, .interruptAndDiscardAudio:
                stopTickTimer()
                if let recorder = activeRecorder {
                    recorder.cancelRecording()
                } else if let url = activeRecordingURL {
                    VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
                }
                activeRecorder = nil
                activeRecordingURL = nil
                activeRecordingTarget = nil
                activeRecordingState = .idle
                elapsedRecordingSeconds = 0
                isCountdownWarning = false
                recordTransition("idle")

            case .interruptAndKeepAudio(let durationSeconds):
                stopTickTimer()
                // Synchronously stop recorder so M4A moov atom flushes cleanly before background suspension
                let stoppedURL = activeRecorder?.stopRecordingSynchronously() ?? activeRecordingURL
                activeRecorder = nil
                activeRecordingURL = nil
                activeRecordingTarget = nil
                activeRecordingState = .idle
                elapsedRecordingSeconds = 0
                isCountdownWarning = false
                if let url = stoppedURL {
                    stateMachine.resetToIdle()
                    setSlot(.interrupted(durationSeconds: durationSeconds, audioURL: url), for: target)
                } else {
                    stateMachine.resetToIdle()
                    recordTransition("idle")
                }
            }
        }
    }

    private func beginTranscription(for target: VoiceSessionTarget, audioURL: URL, durationSeconds: TimeInterval) {
        let engine = selectedEngine
        let apiKey = try? keychainStore.readKey(for: engine)
        let config = preferences.requestConfig(
            for: engine,
            apiKey: apiKey,
            languageCode: AppLocalization.effectiveLanguageCode,
            timeoutSeconds: 30.0
        )

        inFlightTasks[target]?.cancel()
        inFlightAudioURLs[target] = audioURL
        inFlightDurations[target] = durationSeconds
        setSlot(.transcribing, for: target)

        let provider = providerFactory()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let transcript = try await provider.transcribe(audioURL: audioURL, config: config)
                guard !Task.isCancelled else { return }
                self.completeTranscriptionSuccess(
                    originalTarget: target,
                    audioURL: audioURL,
                    transcript: transcript
                )
            } catch {
                guard !Task.isCancelled else { return }
                if let asrError = error as? VoiceASRError, asrError == .cancelled {
                    return
                }
                let redacted = VoiceErrorRedactor.redact(
                    error.localizedDescription,
                    activeKey: apiKey,
                    storedKeys: self.keychainStore.allStoredKeys()
                )
                self.completeTranscriptionFailure(
                    originalTarget: target,
                    audioURL: audioURL,
                    durationSeconds: durationSeconds,
                    errorMessage: redacted
                )
            }
        }
        inFlightTasks[target] = task
    }

    private func resolveCurrentSlotKey(for originalTarget: VoiceSessionTarget) -> VoiceSessionTarget {
        if let handle = resolveLiveSession?(originalTarget),
           !handle.effectiveSessionId.isEmpty {
            return VoiceSessionTarget(serverId: originalTarget.serverId, sessionId: handle.effectiveSessionId)
        }
        return originalTarget
    }

    private func completeTranscriptionSuccess(
        originalTarget: VoiceSessionTarget,
        audioURL: URL,
        transcript: String
    ) {
        let liveHandle = resolveLiveSession?(originalTarget)
        let resolvedTarget = resolveCurrentSlotKey(for: originalTarget)

        inFlightTasks.removeValue(forKey: originalTarget)
        inFlightTasks.removeValue(forKey: resolvedTarget)
        inFlightAudioURLs.removeValue(forKey: originalTarget)
        inFlightAudioURLs.removeValue(forKey: resolvedTarget)
        inFlightDurations.removeValue(forKey: originalTarget)
        inFlightDurations.removeValue(forKey: resolvedTarget)

        sessionSlots.removeValue(forKey: originalTarget)
        sessionSlots.removeValue(forKey: resolvedTarget)

        // Always delete audio file on completion (whether applied or discarded due to deleted session)
        defer {
            VoiceTempFileCleaner.deleteFileIfExists(audioURL, fileManager: fileManager)
            recordTransition("idle")
        }

        guard let liveHandle, liveHandle.isAlive else {
            return
        }

        let focusContext = activeEditorFocusContextProvider?(resolvedTarget)
        let isFocused = focusContext?.isFocused ?? false
        let selectionRange = isFocused ? focusContext?.selectionUTF16Range : nil

        let mergeResult = VoiceDraftTextMerger.merge(
            existing: liveHandle.readPrompt(),
            transcript: transcript,
            isFocused: isFocused,
            selectionUTF16Range: selectionRange
        )
        if mergeResult.didChange {
            liveHandle.writePrompt(mergeResult.text)
            if let newOffset = mergeResult.newCursorUTF16Offset {
                focusContext?.onCursorUpdated(newOffset)
            }
        }
    }

    private func completeTranscriptionFailure(
        originalTarget: VoiceSessionTarget,
        audioURL: URL,
        durationSeconds: TimeInterval,
        errorMessage: String
    ) {
        let liveHandle = resolveLiveSession?(originalTarget)
        let resolvedTarget = resolveCurrentSlotKey(for: originalTarget)

        inFlightTasks.removeValue(forKey: originalTarget)
        inFlightTasks.removeValue(forKey: resolvedTarget)
        inFlightAudioURLs.removeValue(forKey: originalTarget)
        inFlightAudioURLs.removeValue(forKey: resolvedTarget)
        inFlightDurations.removeValue(forKey: originalTarget)
        inFlightDurations.removeValue(forKey: resolvedTarget)
        sessionSlots.removeValue(forKey: originalTarget)

        if let liveHandle, !liveHandle.isAlive {
            // Originating session was deleted while in-flight -> discard and clean up
            VoiceTempFileCleaner.deleteFileIfExists(audioURL, fileManager: fileManager)
            sessionSlots.removeValue(forKey: resolvedTarget)
            recordTransition("idle")
            return
        }

        setSlot(.error(message: errorMessage, durationSeconds: durationSeconds, audioURL: audioURL), for: resolvedTarget)
    }

    private func setSlot(_ state: VoiceBarState, for target: VoiceSessionTarget) {
        sessionSlots[target] = (state == .idle) ? nil : state
        recordTransition(state.accessibilityValue)
    }

    private func syncStateMachineMetrics() {
        activeRecordingState = stateMachine.state
        elapsedRecordingSeconds = stateMachine.elapsedSeconds
        isCountdownWarning = stateMachine.isInCountdownWarning
        remainingCountdownSeconds = stateMachine.remainingCountdownSeconds
    }

    private func recordTransition(_ label: String) {
        if recentStateTransitions.last == label { return }
        recentStateTransitions.append(label)
        if recentStateTransitions.count > 24 {
            recentStateTransitions.removeFirst(recentStateTransitions.count - 24)
        }
    }

    private func startTickTimer() {
        stopTickTimer()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.processTimerTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func registerSystemNotificationObservers() {
        // 1. AVAudioSession interruption (.began)
        let audioIntToken = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType),
                  type == .began else {
                return
            }
            MainActor.assumeIsolated {
                self?.handleSystemInterruption()
            }
        }

        // 2. Device lock (protectedDataWillBecomeUnavailableNotification)
        let lockToken = notificationCenter.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemInterruption()
            }
        }

        // 3. Audio route change (.oldDeviceUnavailable when recorder stops unexpectedly)
        let routeToken = notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                  reason == .oldDeviceUnavailable else {
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.activeRecordingState.isActiveRecording else { return }
                if self.activeRecorder?.isRecording == false {
                    self.handleSystemInterruption()
                }
            }
        }

        observerTokens = [audioIntToken, lockToken, routeToken]
    }
}
