import XCTest
import AVFoundation
import Foundation
import ACPClient
@testable import Agmente

@MainActor
final class VoiceAudioLifecycleTests: XCTestCase {

    private var testTempRoot: URL!
    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-voice-life-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testTempRoot, withIntermediateDirectories: true)
        testSuiteName = "com.nonlocal.tests.voice.life.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
    }

    override func tearDownWithError() throws {
        if let root = testTempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        if let suite = testSuiteName {
            isolatedDefaults?.removePersistentDomain(forName: suite)
        }
        testTempRoot = nil
        isolatedDefaults = nil
        testSuiteName = nil
        try super.tearDownWithError()
    }

    private final class MockAudioSessionController: VoiceAudioSessionControlling {
        enum Event: Equatable {
            case activate
            case deactivate
        }
        var events: [Event] = []
        func activateForRecording() throws { events.append(.activate) }
        func deactivateAfterRecording() { events.append(.deactivate) }
    }

    private final class MockLowLevelRecorder: VoiceLowLevelAudioRecorder {
        let url: URL
        let settings: [String: Any]
        var isRecording = false
        var isMeteringEnabled = false
        var stopCallCount = 0

        init(url: URL, settings: [String: Any]) {
            self.url = url
            self.settings = settings
        }

        func prepareToRecord() -> Bool { true }
        func record() -> Bool {
            isRecording = true
            try? VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
            return true
        }
        func stop() {
            stopCallCount += 1
            isRecording = false
        }
        func updateMeters() {}
        func averagePower(forChannel channelNumber: Int) -> Float { -12.0 }
    }

    private final class DiskWritingStubRecorder: VoiceAudioRecording {
        let baseTempURL: URL
        var isRecording = false
        var currentAudioURL: URL?
        var currentMeterLevel: Float = 0.4
        var onUnexpectedStop: (() -> Void)?

        init(baseTempURL: URL) { self.baseTempURL = baseTempURL }

        func startRecording() throws -> URL {
            let url = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: baseTempURL)
            try VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
            isRecording = true
            currentAudioURL = url
            return url
        }

        func stopRecordingSynchronously() -> URL? {
            isRecording = false
            let url = currentAudioURL
            currentAudioURL = nil
            return url
        }

        func cancelRecording() {
            isRecording = false
            if let url = currentAudioURL {
                VoiceTempFileCleaner.deleteFileIfExists(url)
            }
            currentAudioURL = nil
        }
    }

    private final class ScriptedASRProvider: VoiceASRProviding, @unchecked Sendable {
        let lock = NSLock()
        var outcomes: [Result<String, Error>] = []
        var receivedURLs: [URL] = []

        func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
            lock.lock()
            receivedURLs.append(audioURL)
            let next = outcomes.isEmpty ? .success("ok") : outcomes.removeFirst()
            lock.unlock()
            return try next.get()
        }

        func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
            VoiceConnectionTestResult(succeeded: true, latencyMs: 1, message: "ok")
        }
    }

    private final class GrantedPermissions: VoicePermissionAuthorizing, @unchecked Sendable {
        func microphoneStatus() -> VoicePermissionStatus { .granted }
        func requestMicrophonePermission() async -> Bool { true }
        func speechRecognitionStatus() -> VoicePermissionStatus { .granted }
        func requestSpeechRecognitionPermission() async -> Bool { true }
    }

    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - M4A Config, Private Path, FileProtection & AVAudioSession Lifecycle

    func testAudioRecorderM4AConfigPrivatePathProtectionAndSessionLifecycle() throws {
        final class CapturedSessionCalls: @unchecked Sendable {
            var categoryCalls: [(AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)] = []
            var activeCalls: [(Bool, AVAudioSession.SetActiveOptions)] = []
        }

        let captured = CapturedSessionCalls()
        let sessionOps = VoiceAVAudioSessionOperations(
            setCategory: { category, mode, options in
                captured.categoryCalls.append((category, mode, options))
            },
            setActive: { active, options in
                captured.activeCalls.append((active, options))
            }
        )
        let session = SystemVoiceAudioSessionController(operations: sessionOps)
        var capturedSettings: [String: Any]?
        var capturedProtectionCalls: [(URL, FileProtectionType)] = []
        var createdRecorder: MockLowLevelRecorder?

        let recorder = VoiceAudioRecorder(
            baseTempURL: testTempRoot,
            audioSession: session,
            lowLevelFactory: { url, settings in
                capturedSettings = settings
                let mock = MockLowLevelRecorder(url: url, settings: settings)
                createdRecorder = mock
                return mock
            },
            fileProtectionWriter: { url, protection in
                capturedProtectionCalls.append((url, protection))
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(
                        atPath: url.path,
                        contents: nil,
                        attributes: [.protectionKey: protection]
                    )
                }
            }
        )

        XCTAssertTrue(captured.categoryCalls.isEmpty)
        XCTAssertTrue(captured.activeCalls.isEmpty)

        let url1 = try recorder.startRecording()
        XCTAssertEqual(captured.categoryCalls.count, 1)
        XCTAssertEqual(captured.categoryCalls[0].0, .playAndRecord)
        XCTAssertEqual(captured.categoryCalls[0].1, .default)
        XCTAssertEqual(captured.categoryCalls[0].2, [.defaultToSpeaker, .allowBluetooth])
        XCTAssertEqual(captured.activeCalls.count, 1)
        XCTAssertEqual(captured.activeCalls[0].0, true)
        XCTAssertEqual(captured.activeCalls[0].1, [])

        XCTAssertTrue(url1.path.hasPrefix(testTempRoot.appendingPathComponent("nonlocal-voice-recordings").path))
        XCTAssertEqual(url1.pathExtension, "m4a")
        XCTAssertFalse(url1.path.contains("/Documents/"))
        XCTAssertFalse(url1.path.contains("/Caches/"))

        let settings = try XCTUnwrap(capturedSettings)
        XCTAssertEqual(settings[AVFormatIDKey] as? Int, Int(kAudioFormatMPEG4AAC))
        XCTAssertEqual(settings[AVSampleRateKey] as? Double, 16_000.0)
        XCTAssertEqual(settings[AVNumberOfChannelsKey] as? Int, 1)
        XCTAssertEqual(settings[AVEncoderBitRateKey] as? Int, 32_000)

        XCTAssertFalse(capturedProtectionCalls.isEmpty)
        XCTAssertTrue(capturedProtectionCalls.allSatisfy { $0.1 == .completeUntilFirstUserAuthentication })

        let stoppedURL = recorder.stopRecordingSynchronously()
        XCTAssertEqual(stoppedURL, url1)
        XCTAssertEqual(createdRecorder?.stopCallCount, 1)
        XCTAssertEqual(captured.activeCalls.count, 2)
        XCTAssertEqual(captured.activeCalls[1].0, false)
        XCTAssertEqual(captured.activeCalls[1].1, .notifyOthersOnDeactivation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url1.path))
        VoiceTempFileCleaner.deleteFileIfExists(url1)

        // Verify all 4 normal coordinator stop/cancel paths release AVAudioSession with .notifyOthersOnDeactivation
        var now: TimeInterval = 10
        let coordCaptured = CapturedSessionCalls()
        let coordSessionOps = VoiceAVAudioSessionOperations(
            setCategory: { category, mode, options in
                coordCaptured.categoryCalls.append((category, mode, options))
            },
            setActive: { active, options in
                coordCaptured.activeCalls.append((active, options))
            }
        )
        let coordSession = SystemVoiceAudioSessionController(operations: coordSessionOps)
        let provider = ScriptedASRProvider()
        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in
                VoiceAudioRecorder(
                    baseTempURL: testTempRoot!,
                    audioSession: coordSession,
                    lowLevelFactory: { url, settings in
                        MockLowLevelRecorder(url: url, settings: settings)
                    }
                )
            },
            providerFactory: { provider },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-4paths")

        // Path 1: hold release
        provider.outcomes = [.success("hold")]
        coord.handlePressBegan(for: target)
        now += 0.7
        coord.processTimerTick()
        XCTAssertEqual(coord.state(for: target), .hold)
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coordCaptured.activeCalls.last?.0, false)
        XCTAssertEqual(coordCaptured.activeCalls.last?.1, .notifyOthersOnDeactivation)
        coord.handleTranscribingCancel(for: target)

        // Path 2: locked finish
        provider.outcomes = [.success("locked")]
        coord.handlePressBegan(for: target)
        now += 0.2
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coord.state(for: target), .locked)
        coord.handleLockedFinish(for: target)
        XCTAssertEqual(coordCaptured.activeCalls.last?.0, false)
        XCTAssertEqual(coordCaptured.activeCalls.last?.1, .notifyOthersOnDeactivation)
        coord.handleTranscribingCancel(for: target)

        // Path 3: hold-cancel release
        coord.handlePressBegan(for: target)
        now += 0.7
        coord.processTimerTick()
        coord.handleDragUpward(70, for: target)
        XCTAssertEqual(coord.state(for: target), .holdCancel)
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coordCaptured.activeCalls.last?.0, false)
        XCTAssertEqual(coordCaptured.activeCalls.last?.1, .notifyOthersOnDeactivation)

        // Path 4: locked cancel
        coord.handlePressBegan(for: target)
        now += 0.2
        coord.handlePressEnded(for: target)
        XCTAssertEqual(coord.state(for: target), .locked)
        coord.handleLockedCancel(for: target)
        XCTAssertEqual(coordCaptured.activeCalls.last?.0, false)
        XCTAssertEqual(coordCaptured.activeCalls.last?.1, .notifyOthersOnDeactivation)

        // Exact 4 activations + 4 deactivations with .notifyOthersOnDeactivation across the 4 paths
        XCTAssertEqual(coordCaptured.categoryCalls.count, 4)
        XCTAssertTrue(coordCaptured.categoryCalls.allSatisfy { $0.0 == .playAndRecord && $0.2 == [.defaultToSpeaker, .allowBluetooth] })
        XCTAssertEqual(coordCaptured.activeCalls.filter { $0.0 }.count, 4)
        XCTAssertEqual(coordCaptured.activeCalls.filter { !$0.0 && $0.1 == .notifyOthersOnDeactivation }.count, 4)
    }

    // MARK: - Per-Session Failure Retention, Navigation Survival & Cross-Server Isolation

    func testPerSessionFailureRetentionAcrossThreeErrorsNavigationAndCrossServerSameId() async throws {
        let serverA = UUID()
        let serverB = UUID()
        let targetAS1 = VoiceSessionTarget(serverId: serverA, sessionId: "s1")
        let targetAS2 = VoiceSessionTarget(serverId: serverA, sessionId: "s2")
        let targetBS1 = VoiceSessionTarget(serverId: serverB, sessionId: "s1")

        let provider = ScriptedASRProvider()
        var now: TimeInterval = 100
        var prompts: [VoiceSessionTarget: String] = [:]

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(initialKeys: [.doubao: "db-key-2222"]),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in DiskWritingStubRecorder(baseTempURL: testTempRoot!) },
            providerFactory: { provider },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        coord.resolveLiveSession = { target in
            VoiceLiveSessionHandle(
                effectiveSessionId: target.sessionId,
                isAlive: true,
                readPrompt: { prompts[target] ?? "" },
                writePrompt: { prompts[target] = $0 }
            )
        }

        // Verify all 3 error classes preserve audio in (serverA, "s1")
        let errorScenarios: [(VoiceASREngine, Error)] = [
            (.doubao, VoiceASRError.timeout),
            (.doubao, VoiceASRError.providerStatus("20000003", "audio error")),
            (.apple, VoiceASRError.speechRecognitionFailed("recognizer failure")),
        ]

        for (idx, (engine, err)) in errorScenarios.enumerated() {
            coord.selectedEngine = engine
            provider.outcomes = [.failure(err)]

            coord.handlePressBegan(for: targetAS1)
            now += 0.2
            coord.handlePressEnded(for: targetAS1) // locked
            now += 0.5
            coord.handleLockedFinish(for: targetAS1)

            await waitUntil { coord.state(for: targetAS1).accessibilityValue == "error" }
            let retainedURL = try XCTUnwrap(coord.state(for: targetAS1).retainedAudioURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: retainedURL.path))

            if idx < errorScenarios.count - 1 {
                // Clean up before next error-class check
                coord.handleDiscard(for: targetAS1)
                XCTAssertFalse(FileManager.default.fileExists(atPath: retainedURL.path))
            }
        }

        // Now (serverA, "s1") is in .error with retained file -> simulate .onDisappear (return Home to edit key)
        let retainedAS1URL = try XCTUnwrap(coord.state(for: targetAS1).retainedAudioURL)
        coord.handleViewDisappeared(for: targetAS1)
        XCTAssertEqual(coord.state(for: targetAS1).accessibilityValue, "error")
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedAS1URL.path))

        // Sibling session (serverA, "s2") and cross-server same-ID (serverB, "s1") must be .idle
        XCTAssertEqual(coord.state(for: targetAS2), .idle)
        XCTAssertEqual(coord.state(for: targetBS1), .idle)

        // Record and succeed in (serverA, "s2") and (serverB, "s1")
        provider.outcomes = [.success("from A-s2"), .success("from B-s1")]
        for sibling in [targetAS2, targetBS1] {
            coord.handlePressBegan(for: sibling)
            now += 0.2
            coord.handlePressEnded(for: sibling)
            now += 0.4
            coord.handleLockedFinish(for: sibling)
            await waitUntil { coord.state(for: sibling) == .idle }
        }
        XCTAssertEqual(prompts[targetAS2], "from A-s2")
        XCTAssertEqual(prompts[targetBS1], "from B-s1")

        // (serverA, "s1") error slot and original .m4a file must remain 100% untouched, while sibling files were deleted on success
        XCTAssertEqual(coord.state(for: targetAS1).accessibilityValue, "error")
        XCTAssertEqual(coord.state(for: targetAS1).retainedAudioURL, retainedAS1URL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedAS1URL.path))
        let recordingsDir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let dirFiles = (try? FileManager.default.contentsOfDirectory(atPath: recordingsDir.path)) ?? []
        XCTAssertEqual(dirFiles, [retainedAS1URL.lastPathComponent], "Sibling session files must be deleted on success while (serverA, s1) retained file remains")

        // Return to (serverA, "s1") and retry -> re-uploads exact same URL, deletes file on success, returns to .idle
        provider.outcomes = [.success("recovered A-s1")]
        coord.handleRetry(for: targetAS1)
        await waitUntil { coord.state(for: targetAS1) == .idle }

        XCTAssertEqual(provider.receivedURLs.last, retainedAS1URL)
        XCTAssertEqual(prompts[targetAS1], "recovered A-s1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: retainedAS1URL.path))
    }

    // MARK: - All Five Deterministic Deletion Triggers, 1.2s Leave Counterexample & Cold Launch Sweep

    func testAllFiveDeletionTriggersLeaveCounterexampleAndColdLaunchSweep() async throws {
        var now: TimeInterval = 500
        let provider = ScriptedASRProvider()
        let appVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore(),
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: false,
            voiceRecorderFactory: { [testTempRoot] in DiskWritingStubRecorder(baseTempURL: testTempRoot!) },
            voiceProviderFactory: { provider },
            voicePermissionAuthorizer: GrantedPermissions(),
            voiceClock: { now }
        )

        let server1Id = appVM.addServer(name: "S1", scheme: "ws", host: "127.0.0.1:19901", token: "t1", workingDirectory: "/tmp")
        let server2Id = appVM.addServer(name: "S2", scheme: "ws", host: "127.0.0.1:19902", token: "t2", workingDirectory: "/tmp")
        let svm1 = try XCTUnwrap(appVM.serverViewModels[server1Id])
        let svm2 = try XCTUnwrap(appVM.serverViewModels[server2Id])
        let coord = appVM.voiceInputCoordinator

        svm1.setSessionSummaries([
            SessionSummary(id: "s-del", title: "Del", cwd: "/tmp", updatedAt: Date()),
            SessionSummary(id: "s-prune", title: "Prune", cwd: "/tmp", updatedAt: Date()),
            SessionSummary(id: "s-main", title: "Main", cwd: "/tmp", updatedAt: Date()),
        ])
        svm2.setSessionSummaries([
            SessionSummary(id: "s-srvdel", title: "SrvDel", cwd: "/tmp", updatedAt: Date()),
        ])

        func seedRetainedFile(for target: VoiceSessionTarget, interrupted: Bool = false) throws -> URL {
            let url = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: testTempRoot)
            try VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
            if interrupted {
                coord.seedSessionState(.interrupted(durationSeconds: 3.0, audioURL: url), for: target)
            } else {
                coord.seedSessionState(.error(message: "net", durationSeconds: 3.0, audioURL: url), for: target)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            return url
        }

        // Trigger 1a: applyImmediateSessionDeletion removes non-active retained slot & file
        let urlImm = try seedRetainedFile(for: VoiceSessionTarget(serverId: server1Id, sessionId: "s-del"))
        appVM.applyImmediateSessionDeletion(sessionId: "s-del", serverId: server1Id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlImm.path))
        XCTAssertEqual(coord.state(for: VoiceSessionTarget(serverId: server1Id, sessionId: "s-del")), .idle)

        // Trigger 1b: pruneUnkeptSessions removes non-active retained slot & file
        let urlPrune = try seedRetainedFile(for: VoiceSessionTarget(serverId: server1Id, sessionId: "s-prune"), interrupted: true)
        svm1.pruneUnkeptSessions(keeping: ["s-main"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlPrune.path))
        XCTAssertEqual(coord.state(for: VoiceSessionTarget(serverId: server1Id, sessionId: "s-prune")), .idle)

        // Trigger 1c: deleteServer removes retained slot & file on deleted server
        let urlSrvDel = try seedRetainedFile(for: VoiceSessionTarget(serverId: server2Id, sessionId: "s-srvdel"))
        appVM.deleteServer(server2Id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlSrvDel.path))
        XCTAssertEqual(coord.state(for: VoiceSessionTarget(serverId: server2Id, sessionId: "s-srvdel")), .idle)

        // Trigger 2: cancel / slide-up cancel / discard
        let mainTarget = VoiceSessionTarget(serverId: server1Id, sessionId: "s-main")
        coord.handlePressBegan(for: mainTarget)
        now += 0.7
        coord.processTimerTick()
        coord.handleDragUpward(70, for: mainTarget)
        XCTAssertEqual(coord.state(for: mainTarget), .holdCancel)
        coord.handlePressEnded(for: mainTarget)
        XCTAssertEqual(coord.state(for: mainTarget), .idle)

        // Trigger 3: defensive overwrite before new recording in the SAME session deletes stale retained file from disk
        let staleURL = try seedRetainedFile(for: mainTarget, interrupted: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleURL.path))
        XCTAssertEqual(coord.state(for: mainTarget).retainedAudioURL, staleURL)
        coord.startNewRecordingDefensivelyOverwritingRetained(for: mainTarget)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path), "Defensive overwrite must delete stale retained audio from disk")
        XCTAssertEqual(coord.state(for: mainTarget), .arming)
        now += 1.2
        coord.processTimerTick()
        // Trigger 4 counterexample: active recording at 1.2s (>= 0.5s) + .onDisappear -> MUST discard & return .idle, NEVER .interrupted!
        coord.handleViewDisappeared(for: mainTarget)
        XCTAssertEqual(coord.state(for: mainTarget), .idle, "Active navigation at 1.2s must NEVER enter interrupted")

        // Also test 1.2s session switch to different resolved session -> MUST discard & return .idle, NEVER .interrupted!
        coord.handlePressBegan(for: mainTarget)
        now += 1.2
        coord.processTimerTick()
        coord.handleSessionChanged(serverId: server1Id, oldSessionId: "s-main", newSessionId: "s-other", effectiveOldSessionId: "s-main")
        XCTAssertEqual(coord.state(for: mainTarget), .idle, "Switching session at 1.2s must NEVER enter interrupted")

        // Verify directory has zero leftover recordings (without any manual test-side deletion of staleURL)
        let dir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let remainingAfterActive = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(remainingAfterActive.isEmpty, "Expected zero leftover recording files, found: \(remainingAfterActive)")

        // Trigger 5: AppViewModel.init cold launch sweep clears 2 orphan .m4a files while keeping unrelated-other.tmp
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let orphan1 = dir.appendingPathComponent("orphan-cold-1.m4a")
        let orphan2 = dir.appendingPathComponent("orphan-cold-2.m4a")
        let unrelated = testTempRoot.appendingPathComponent("unrelated-other.tmp")
        try Data("1".utf8).write(to: orphan1)
        try Data("2".utf8).write(to: orphan2)
        try Data("keep".utf8).write(to: unrelated)

        _ = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore(),
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: true
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }
}
