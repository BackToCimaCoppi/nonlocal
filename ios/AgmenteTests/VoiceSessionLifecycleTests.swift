import XCTest
import SwiftUI
import AVFoundation
import ACPClient
import ACP
@testable import Agmente

@MainActor
final class VoiceSessionLifecycleTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var testTempRoot: URL!

    private final class MockSessionController: VoiceAudioSessionControlling {
        var activateCount = 0
        var deactivateCount = 0
        func activateForRecording() throws { activateCount += 1 }
        func deactivateAfterRecording() { deactivateCount += 1 }
    }

    private final class TrackingRecorder: VoiceAudioRecording {
        let baseTempURL: URL
        let audioSession: MockSessionController
        var isRecording = false
        var currentAudioURL: URL?
        var currentMeterLevel: Float = 0.4
        var onUnexpectedStop: (() -> Void)?
        var syncStopCount = 0
        var cancelCount = 0

        init(baseTempURL: URL, audioSession: MockSessionController) {
            self.baseTempURL = baseTempURL
            self.audioSession = audioSession
        }

        func startRecording() throws -> URL {
            try audioSession.activateForRecording()
            let url = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: baseTempURL)
            try VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
            isRecording = true
            currentAudioURL = url
            return url
        }

        func stopRecordingSynchronously() -> URL? {
            syncStopCount += 1
            isRecording = false
            audioSession.deactivateAfterRecording()
            let url = currentAudioURL
            currentAudioURL = nil
            return url
        }

        func cancelRecording() {
            cancelCount += 1
            let url = stopRecordingSynchronously()
            if let url {
                VoiceTempFileCleaner.deleteFileIfExists(url)
            }
        }
    }

    private final class GrantedPermissions: VoicePermissionAuthorizing, @unchecked Sendable {
        func microphoneStatus() -> VoicePermissionStatus { .granted }
        func requestMicrophonePermission() async -> Bool { true }
        func speechRecognitionStatus() -> VoicePermissionStatus { .granted }
        func requestSpeechRecognitionPermission() async -> Bool { true }
    }

    private final class ControllableProvider: VoiceASRProviding, @unchecked Sendable {
        var onDeviceSupported: Bool = true
        var pendingContinuation: CheckedContinuation<String, Error>?
        var immediateOutcome: Result<String, Error>?

        func supportsOnDeviceRecognition(for languageCode: String?) -> Bool {
            onDeviceSupported
        }

        func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
            if let immediateOutcome {
                return try immediateOutcome.get()
            }
            return try await withCheckedThrowingContinuation { continuation in
                pendingContinuation = continuation
            }
        }

        func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
            VoiceConnectionTestResult(succeeded: true, latencyMs: 1, message: "ok")
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        testSuiteName = "com.nonlocal.tests.voice.lifecycle.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-life-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testTempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let suite = testSuiteName {
            isolatedDefaults?.removePersistentDomain(forName: suite)
        }
        if let root = testTempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        isolatedDefaults = nil
        testSuiteName = nil
        testTempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - Dynamic Duration Caps (180s/170s vs Apple Cloud 60s/50s)

    func testDynamicDurationCaps180sAndAppleCloud60s() {
        var now: TimeInterval = 0
        let audioSession = MockSessionController()
        let provider = ControllableProvider()
        provider.onDeviceSupported = true

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(initialKeys: [.openai: "sk-oai-1111"]),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in TrackingRecorder(baseTempURL: testTempRoot!, audioSession: audioSession) },
            providerFactory: { provider },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-cap")

        // 1. Apple on-device (supportsOnDeviceRecognition == true) -> 180s cap, 170s warning
        coord.selectedEngine = .apple
        coord.handlePressBegan(for: target)
        now = 0.2
        coord.handlePressEnded(for: target) // locked
        XCTAssertEqual(coord.maxRecordingSeconds, 180.0)

        now = 169.0
        coord.processTimerTick()
        XCTAssertFalse(coord.isCountdownWarning)

        now = 170.0
        coord.processTimerTick()
        XCTAssertTrue(coord.isCountdownWarning)
        XCTAssertEqual(coord.remainingCountdownSeconds, 10)

        now = 180.0
        coord.processTimerTick()
        XCTAssertEqual(coord.state(for: target), .transcribing)
        coord.handleTranscribingCancel(for: target)

        // 2. Network engine (openai) -> 180s cap, 170s warning
        coord.selectedEngine = .openai
        now = 1000.0
        coord.handlePressBegan(for: target)
        now = 1000.2
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coord.maxRecordingSeconds, 180.0)
        now = 1170.0
        coord.processTimerTick()
        XCTAssertTrue(coord.isCountdownWarning)
        XCTAssertEqual(coord.remainingCountdownSeconds, 10)
        now = 1180.0
        coord.processTimerTick()
        XCTAssertEqual(coord.state(for: target), .transcribing)
        coord.handleTranscribingCancel(for: target)

        // 3. Apple cloud (supportsOnDeviceRecognition == false) -> 60s cap, 50s warning
        provider.onDeviceSupported = false
        coord.selectedEngine = .apple
        now = 2000.0
        coord.handlePressBegan(for: target)
        now = 2000.2
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coord.maxRecordingSeconds, 60.0)

        now = 2049.0
        coord.processTimerTick()
        XCTAssertFalse(coord.isCountdownWarning)

        now = 2050.0
        coord.processTimerTick()
        XCTAssertTrue(coord.isCountdownWarning)
        XCTAssertEqual(coord.remainingCountdownSeconds, 10)

        now = 2060.0
        coord.processTimerTick()
        XCTAssertEqual(coord.state(for: target), .transcribing)
        coord.handleTranscribingCancel(for: target)
    }

    // MARK: - Idempotent Interruptions Across All 4 Active States & Zero willResignActive Interruption

    func testIdempotentInterruptionsAcrossAllFourActiveStatesAndNoWillResignActiveKill() throws {
        enum ActiveMode: CaseIterable { case arming, hold, holdCancel, locked }

        for mode in ActiveMode.allCases {
            var now: TimeInterval = 0
            let audioSession = MockSessionController()
            var latestRecorder: TrackingRecorder?
            let nc = NotificationCenter()

            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { [testTempRoot] in
                    let r = TrackingRecorder(baseTempURL: testTempRoot!, audioSession: audioSession)
                    latestRecorder = r
                    return r
                },
                providerFactory: { ControllableProvider() },
                permissionAuthorizer: GrantedPermissions(),
                clock: { now },
                hapticFeedback: {},
                notificationCenter: nc,
                shouldObserveSystemNotifications: true
            )
            let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-\(mode)")

            func enterMode(at start: TimeInterval) {
                now = start
                coord.handlePressBegan(for: target)
                switch mode {
                case .arming:
                    break
                case .hold:
                    now = start + 0.65
                    coord.processTimerTick()
                case .holdCancel:
                    now = start + 0.65
                    coord.processTimerTick()
                    coord.handleDragUpward(75, for: target)
                case .locked:
                    now = start + 0.2
                    coord.handlePressEnded(for: target)
                }
            }

            // 1. willResignActive / .inactive MUST NOT interrupt any of the 4 active states
            enterMode(at: 0.0)
            let stateBeforeResign = coord.state(for: target)
            XCTAssertTrue(stateBeforeResign.isActiveRecording)
            coord.handleScenePhaseChanged(.inactive)
            nc.post(name: UIApplication.willResignActiveNotification, object: nil)
            XCTAssertEqual(coord.state(for: target), stateBeforeResign, "willResignActive must never interrupt \(mode)")

            // Clean up
            coord.handleViewDisappeared(for: target)

            // 2. Short interruption < 0.5s (for arming/locked where elapsed < 0.5s) -> sync stop, release session, discard file -> idle
            if mode == .arming || mode == .locked {
                let deactivatesBefore = audioSession.deactivateCount
                enterMode(at: 10.0)
                let recordedURL = try XCTUnwrap(latestRecorder?.currentAudioURL)
                now = 10.3
                nc.post(
                    name: AVAudioSession.interruptionNotification,
                    object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
                )
                XCTAssertEqual(coord.state(for: target), .idle)
                XCTAssertEqual(latestRecorder?.syncStopCount, 1)
                XCTAssertEqual(audioSession.deactivateCount, deactivatesBefore + 1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: recordedURL.path))
            }

            // 3. Long interruption >= 0.5s via .background + duplicate protectedDataWillBecomeUnavailable -> strictly idempotent
            let deactivatesBeforeBg = audioSession.deactivateCount
            enterMode(at: 20.0)
            let bgURL = try XCTUnwrap(latestRecorder?.currentAudioURL)
            now = 21.2
            coord.handleScenePhaseChanged(.background)

            XCTAssertEqual(coord.state(for: target).accessibilityValue, "interrupted")
            XCTAssertEqual(coord.state(for: target).retainedAudioURL, bgURL)
            XCTAssertEqual(latestRecorder?.syncStopCount, 1)
            XCTAssertEqual(audioSession.deactivateCount, deactivatesBeforeBg + 1)
            XCTAssertTrue(FileManager.default.fileExists(atPath: bgURL.path))

            // Second lock notification right after .background -> strict idempotent no-op!
            nc.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
            XCTAssertEqual(coord.state(for: target).accessibilityValue, "interrupted")
            XCTAssertEqual(coord.state(for: target).retainedAudioURL, bgURL)
            XCTAssertEqual(audioSession.deactivateCount, deactivatesBeforeBg + 1)
            XCTAssertTrue(FileManager.default.fileExists(atPath: bgURL.path))
            coord.handleDiscard(for: target)

            // 4. Route change (.oldDeviceUnavailable unexpected stop) & touchesCancelled safely deactivate session
            let deactivatesBeforeRoute = audioSession.deactivateCount
            enterMode(at: 40.0)
            latestRecorder?.isRecording = false
            now = 41.0
            nc.post(
                name: AVAudioSession.routeChangeNotification,
                object: nil,
                userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
            )
            XCTAssertEqual(coord.state(for: target).accessibilityValue, "interrupted")
            XCTAssertEqual(audioSession.deactivateCount, deactivatesBeforeRoute + 1)
            coord.handleDiscard(for: target)

            let deactivatesBeforeTouchCancel = audioSession.deactivateCount
            enterMode(at: 60.0)
            now = 61.0
            coord.handlePressCancelled(for: target)
            XCTAssertEqual(coord.state(for: target).accessibilityValue, "interrupted")
            XCTAssertEqual(audioSession.deactivateCount, deactivatesBeforeTouchCancel + 1)
            coord.handleDiscard(for: target)
        }
    }

    private func makePendingSession(on svm: ServerViewModel, id: String, cwd: String = "/tmp") -> String {
        svm.pendingLocalSessions.insert(id)
        var summaries = svm.sessionSummaries
        summaries.append(SessionSummary(id: id, title: id, cwd: cwd, updatedAt: Date()))
        svm.setSessionSummaries(summaries)
        svm.sessionId = id
        svm.selectedSessionId = id
        _ = svm.sessionViewModel(for: id)
        return id
    }

    // MARK: - Placeholder Promotion Preserves Recording & Migrates Retained Slots; Empty sessionId Terminates

    func testPlaceholderPromotionPreservesRecordingAndMigratesSlotsWhileEmptyIdTerminates() throws {
        var now: TimeInterval = 0
        let audioSession = MockSessionController()
        let appVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore(),
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: false,
            voiceRecorderFactory: { [testTempRoot] in TrackingRecorder(baseTempURL: testTempRoot!, audioSession: audioSession) },
            voiceProviderFactory: { ControllableProvider() },
            voicePermissionAuthorizer: GrantedPermissions(),
            voiceClock: { now }
        )
        let serverId = appVM.addServer(name: "S1", scheme: "ws", host: "127.0.0.1:19901", token: "tok", workingDirectory: "/tmp")
        let svm = try XCTUnwrap(appVM.serverViewModels[serverId])
        let coord = appVM.voiceInputCoordinator

        // 1. pending-1 active recording -> promoted to real-99 -> preserves active recording & migrates target
        let placeholder1 = makePendingSession(on: svm, id: "pending-1")
        let target1 = VoiceSessionTarget(serverId: serverId, sessionId: placeholder1)
        coord.handlePressBegan(for: target1)
        now += 0.2
        coord.handlePressEnded(for: target1) // locked
        XCTAssertEqual(coord.state(for: target1), .locked)

        let resp1 = ACP.AnyResponse(id: .int(1), result: .object(["sessionId": .string("real-99")]))
        svm.finalizePendingSessionCreation(response: resp1, placeholderId: placeholder1, fallbackCwd: "/tmp")
        XCTAssertEqual(svm.effectiveSessionId(for: placeholder1), "real-99")

        // Also simulate SessionDetailView.body onChange firing after finalization
        coord.handleSessionChanged(
            serverId: serverId,
            oldSessionId: placeholder1,
            newSessionId: "real-99",
            effectiveOldSessionId: svm.effectiveSessionId(for: placeholder1)
        )
        let migratedTarget1 = VoiceSessionTarget(serverId: serverId, sessionId: "real-99")
        XCTAssertEqual(coord.state(for: migratedTarget1), .locked)
        XCTAssertEqual(coord.activeRecordingTarget, migratedTarget1)
        coord.handleLockedCancel(for: migratedTarget1)

        // 2. pending-2 in error/interrupted retained slot -> promoted to real-100 -> migrates slot key & preserves file
        let placeholder2 = makePendingSession(on: svm, id: "pending-2")
        let retainedURL = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: testTempRoot)
        try VoiceSilentAudioFixture.m4aData.write(to: retainedURL)
        coord.seedSessionState(
            .interrupted(durationSeconds: 4.0, audioURL: retainedURL),
            for: VoiceSessionTarget(serverId: serverId, sessionId: placeholder2)
        )
        let resp2 = ACP.AnyResponse(id: .int(2), result: .object(["sessionId": .string("real-100")]))
        svm.finalizePendingSessionCreation(response: resp2, placeholderId: placeholder2, fallbackCwd: "/tmp")
        XCTAssertEqual(svm.effectiveSessionId(for: placeholder2), "real-100")

        let migratedTarget2 = VoiceSessionTarget(serverId: serverId, sessionId: "real-100")
        XCTAssertEqual(coord.state(for: VoiceSessionTarget(serverId: serverId, sessionId: placeholder2)), .idle)
        XCTAssertEqual(coord.state(for: migratedTarget2).accessibilityValue, "interrupted")
        XCTAssertEqual(coord.state(for: migratedTarget2).retainedAudioURL, retainedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedURL.path))
        coord.handleDiscard(for: migratedTarget2)

        // 3. pending-3 active recording -> session creation fails (sessionId becomes "") -> immediately stops, deletes, clears
        let placeholder3 = makePendingSession(on: svm, id: "pending-3")
        let target3 = VoiceSessionTarget(serverId: serverId, sessionId: placeholder3)
        coord.handlePressBegan(for: target3)
        now += 0.2
        coord.handlePressEnded(for: target3)
        XCTAssertEqual(coord.state(for: target3), .locked)

        coord.handleSessionChanged(
            serverId: serverId,
            oldSessionId: placeholder3,
            newSessionId: "",
            effectiveOldSessionId: placeholder3
        )
        XCTAssertEqual(coord.state(for: target3), .idle)
        XCTAssertNil(coord.activeRecordingTarget)
        let dir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(leftover.isEmpty)
    }

    // MARK: - Cross-Server & Cross-Session In-Flight Write-Back to Live VM

    func testInFlightWriteBackAcrossPlaceholderPromotionSessionSwitchAndTwoServers() async throws {
        var now: TimeInterval = 0
        let audioSession = MockSessionController()
        let provider = ControllableProvider()

        let appVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore(),
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: false,
            voiceRecorderFactory: { [testTempRoot] in TrackingRecorder(baseTempURL: testTempRoot!, audioSession: audioSession) },
            voiceProviderFactory: { provider },
            voicePermissionAuthorizer: GrantedPermissions(),
            voiceClock: { now }
        )

        let serverA = appVM.addServer(name: "ServerA", scheme: "ws", host: "127.0.0.1:19911", token: "ta", workingDirectory: "/tmp")
        let serverB = appVM.addServer(name: "ServerB", scheme: "ws", host: "127.0.0.1:19912", token: "tb", workingDirectory: "/tmp")
        let svmA = try XCTUnwrap(appVM.serverViewModels[serverA])
        let svmB = try XCTUnwrap(appVM.serverViewModels[serverB])
        let coord = appVM.voiceInputCoordinator

        // ServerB has same session ID "real-99" with existing draft "ServerB"
        svmB.setSessionSummaries([SessionSummary(id: "real-99", title: "B99", cwd: "/tmp", updatedAt: Date())])
        svmB.sessionViewModel(for: "real-99").promptText = "ServerB"

        // ServerA has other-2 plus placeholder pending-1
        svmA.setSessionSummaries([SessionSummary(id: "other-2", title: "Other2", cwd: "/tmp", updatedAt: Date())])
        let pending1 = makePendingSession(on: svmA, id: "pending-1")

        // Scenario 1a: empty draft on (serverA, real-99)
        let targetPending1 = VoiceSessionTarget(serverId: serverA, sessionId: pending1)
        coord.handlePressBegan(for: targetPending1)
        now += 0.2
        coord.handlePressEnded(for: targetPending1)
        now += 0.3
        coord.handleLockedFinish(for: targetPending1) // starts in-flight transcription
        XCTAssertEqual(coord.state(for: targetPending1), .transcribing)

        // Promote pending-1 -> real-99 and switch user to other-2
        let promoteResp = ACP.AnyResponse(id: .int(1), result: .object(["sessionId": .string("real-99")]))
        svmA.finalizePendingSessionCreation(response: promoteResp, placeholderId: pending1, fallbackCwd: "/tmp")
        svmA.sessionId = "other-2"
        svmA.selectedSessionId = "other-2"

        // Wait until provider continuation is captured
        for _ in 0..<40 where provider.pendingContinuation == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        provider.pendingContinuation?.resume(returning: "migrated text")
        provider.pendingContinuation = nil

        let targetAReal99 = VoiceSessionTarget(serverId: serverA, sessionId: "real-99")
        let targetAOther2 = VoiceSessionTarget(serverId: serverA, sessionId: "other-2")
        let targetBReal99 = VoiceSessionTarget(serverId: serverB, sessionId: "real-99")

        for _ in 0..<40 where coord.state(for: targetAReal99) != .idle {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(svmA.sessionViewModel(for: "real-99").promptText, "migrated text")
        XCTAssertEqual(svmA.sessionViewModel(for: "other-2").promptText, "")
        XCTAssertEqual(svmB.sessionViewModel(for: "real-99").promptText, "ServerB")
        XCTAssertEqual(coord.state(for: targetAOther2), .idle)
        XCTAssertEqual(coord.state(for: targetBReal99), .idle)

        // Scenario 1b: existing draft "Keep" -> appends "Keep migrated text"
        svmA.sessionViewModel(for: "real-99").promptText = "Keep"
        coord.handlePressBegan(for: targetAReal99)
        now += 0.2
        coord.handlePressEnded(for: targetAReal99)
        now += 0.3
        coord.handleLockedFinish(for: targetAReal99)
        for _ in 0..<40 where provider.pendingContinuation == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        provider.pendingContinuation?.resume(returning: "migrated text")
        provider.pendingContinuation = nil
        for _ in 0..<40 where coord.state(for: targetAReal99) != .idle {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(svmA.sessionViewModel(for: "real-99").promptText, "Keep migrated text")
        XCTAssertEqual(svmB.sessionViewModel(for: "real-99").promptText, "ServerB")

        // Scenario 2: In-flight failure lands in (serverA, real-99) error slot preserving M4A; other-2 & serverB untouched
        coord.handlePressBegan(for: targetAReal99)
        now += 0.2
        coord.handlePressEnded(for: targetAReal99)
        now += 0.3
        coord.handleLockedFinish(for: targetAReal99)
        for _ in 0..<40 where provider.pendingContinuation == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        provider.pendingContinuation?.resume(throwing: VoiceASRError.timeout)
        provider.pendingContinuation = nil
        for _ in 0..<40 where coord.state(for: targetAReal99).accessibilityValue != "error" {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let errFile = try XCTUnwrap(coord.state(for: targetAReal99).retainedAudioURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: errFile.path))
        XCTAssertEqual(coord.state(for: targetAOther2), .idle)
        XCTAssertEqual(coord.state(for: targetBReal99), .idle)
        coord.handleDiscard(for: targetAReal99)

        // Scenario 3: Originating session deleted before in-flight returns -> discard text & delete file
        coord.handlePressBegan(for: targetAReal99)
        now += 0.2
        coord.handlePressEnded(for: targetAReal99)
        now += 0.3
        coord.handleLockedFinish(for: targetAReal99)
        for _ in 0..<40 where provider.pendingContinuation == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // Remove real-99 from serverA summaries (without going through immediate deletion so task completes naturally)
        svmA.setSessionSummaries([SessionSummary(id: "other-2", title: "Other2", cwd: "/tmp", updatedAt: Date())])
        provider.pendingContinuation?.resume(returning: "should be discarded")
        provider.pendingContinuation = nil

        for _ in 0..<40 where coord.state(for: targetAReal99) != .idle {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(svmA.sessionViewModel(for: "real-99").promptText, "Keep migrated text")
        XCTAssertEqual(svmB.sessionViewModel(for: "real-99").promptText, "ServerB")
        let dir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(files.isEmpty)
    }
}
