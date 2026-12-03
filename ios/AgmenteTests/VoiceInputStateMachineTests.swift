import XCTest
import SwiftUI
import UIKit
import ACPClient
@testable import Agmente

@MainActor
final class VoiceInputStateMachineTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var testTempRoot: URL!

    private final class StubRecorder: VoiceAudioRecording {
        let baseTempURL: URL
        var startCount = 0
        var stopCount = 0
        var cancelCount = 0
        var isRecording = false
        var currentAudioURL: URL?
        var currentMeterLevel: Float = 0.5
        var onUnexpectedStop: (() -> Void)?

        init(baseTempURL: URL) { self.baseTempURL = baseTempURL }

        func startRecording() throws -> URL {
            startCount += 1
            let url = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: baseTempURL)
            try VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
            isRecording = true
            currentAudioURL = url
            return url
        }

        func stopRecordingSynchronously() -> URL? {
            stopCount += 1
            isRecording = false
            let url = currentAudioURL
            currentAudioURL = nil
            return url
        }

        func cancelRecording() {
            cancelCount += 1
            isRecording = false
            if let url = currentAudioURL {
                VoiceTempFileCleaner.deleteFileIfExists(url)
            }
            currentAudioURL = nil
        }
    }

    private final class GrantedPermissions: VoicePermissionAuthorizing, @unchecked Sendable {
        func microphoneStatus() -> VoicePermissionStatus { .granted }
        func requestMicrophonePermission() async -> Bool { true }
        func speechRecognitionStatus() -> VoicePermissionStatus { .granted }
        func requestSpeechRecognitionPermission() async -> Bool { true }
    }

    private final class ControllableASRProvider: VoiceASRProviding, @unchecked Sendable {
        var resultText: String = "continue"
        var delayNanoseconds: UInt64 = 0

        func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
            if delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            }
            try Task.checkCancellation()
            return resultText
        }

        func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
            VoiceConnectionTestResult(succeeded: true, latencyMs: 1, message: "ok")
        }
    }

    private final class SyntheticTouch: UITouch {
        var syntheticPoint: CGPoint
        init(point: CGPoint) {
            self.syntheticPoint = point
            super.init()
        }
        override func location(in view: UIView?) -> CGPoint {
            syntheticPoint
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        testSuiteName = "com.nonlocal.tests.voice.sm.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-sm-test-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 0.6s Dual-Trigger Boundary & Arming Drag Shield

    func testDualTrigger060sBoundaryAndArmingIgnoresUpwardDrag() {
        var sm = VoiceInputStateMachine()
        XCTAssertEqual(sm.state, .idle)

        // 1. Press at t=0.00 -> arming (external accessibilityValue == "idle")
        let startEffects = sm.pressBegan(now: 0.0)
        XCTAssertEqual(sm.state, .arming)
        XCTAssertEqual(sm.state.accessibilityValue, "idle")
        XCTAssertEqual(startEffects, [.startRecording(attemptId: 1)])

        // Drag >= 80pt upward during arming (< 0.6s) MUST NOT cancel
        let dragEffects = sm.dragChanged(upwardDistance: 95)
        XCTAssertTrue(dragEffects.isEmpty)
        XCTAssertEqual(sm.state, .arming)

        // Release at t=0.59s even after >=80pt upward drag -> MUST enter locked
        let endEffects = sm.pressEnded(now: 0.59)
        XCTAssertTrue(endEffects.isEmpty)
        XCTAssertEqual(sm.state, .locked)
        XCTAssertEqual(sm.state.accessibilityValue, "locked")

        // 2. Reset -> press at t=10.00 -> tick at t=10.60 -> fires light haptic ONCE and enters hold
        sm.resetToIdle()
        _ = sm.pressBegan(now: 10.0)
        XCTAssertEqual(sm.tick(now: 10.59), [])
        XCTAssertEqual(sm.state, .arming)

        let holdEffects = sm.tick(now: 10.60)
        XCTAssertEqual(holdEffects, [.triggerLightHaptic])
        XCTAssertEqual(sm.state, .hold)
        XCTAssertEqual(sm.state.accessibilityValue, "hold")

        // Subsequent tick does not fire haptic a second time
        XCTAssertEqual(sm.tick(now: 10.70), [])
    }

    // MARK: - 60pt Slide-Up Cancel Hysteresis & Locked Cancel/Finish Transitions

    func testSlideUp60ptHysteresisAndLockedButtons() {
        var sm = VoiceInputStateMachine()
        _ = sm.pressBegan(now: 0.0)
        _ = sm.tick(now: 0.60)
        XCTAssertEqual(sm.state, .hold)

        // 59pt stays hold
        _ = sm.dragChanged(upwardDistance: 59.0)
        XCTAssertEqual(sm.state, .hold)

        // 60pt switches to hold-cancel
        _ = sm.dragChanged(upwardDistance: 60.0)
        XCTAssertEqual(sm.state, .holdCancel)
        XCTAssertEqual(sm.state.accessibilityValue, "hold-cancel")

        // Slide back to 59pt restores hold
        _ = sm.dragChanged(upwardDistance: 59.0)
        XCTAssertEqual(sm.state, .hold)

        // Slide up to 65pt and release -> cancel & delete back to idle
        _ = sm.dragChanged(upwardDistance: 65.0)
        XCTAssertEqual(sm.state, .holdCancel)
        XCTAssertEqual(sm.pressEnded(now: 1.5), [.cancelAndDeleteAudio])
        XCTAssertEqual(sm.state, .idle)

        // In-place release in hold -> stop & transcribe
        _ = sm.pressBegan(now: 2.0)
        _ = sm.tick(now: 2.7)
        let holdRelease = sm.pressEnded(now: 3.2)
        XCTAssertEqual(holdRelease.count, 1)
        if case .stopAndTranscribe(let dur) = holdRelease.first {
            XCTAssertEqual(dur, 1.2, accuracy: 0.001)
        } else {
            XCTFail("Expected .stopAndTranscribe, got \(holdRelease)")
        }
        XCTAssertEqual(sm.state, .transcribing)

        // Locked: cancel deletes audio -> idle
        sm.resetToIdle()
        _ = sm.pressBegan(now: 5.0)
        _ = sm.pressEnded(now: 5.2)
        XCTAssertEqual(sm.state, .locked)
        XCTAssertEqual(sm.lockedCancelTapped(), [.cancelAndDeleteAudio])
        XCTAssertEqual(sm.state, .idle)

        // Locked: finish stops -> transcribing
        _ = sm.pressBegan(now: 6.0)
        _ = sm.pressEnded(now: 6.2)
        XCTAssertEqual(sm.state, .locked)
        let finishEffects = sm.lockedFinishTapped(now: 8.5)
        XCTAssertEqual(finishEffects, [.stopAndTranscribe(durationSeconds: 2.5)])
        XCTAssertEqual(sm.state, .transcribing)
    }

    // MARK: - Async Start AttemptId Race Guard & Non-Idle Re-Entry Guards

    func testAsyncStartAttemptIdRaceAndNonIdleReentryGuards() async throws {
        var now: TimeInterval = 0
        var capturedRecorder: StubRecorder?
        var pendingAsyncStart: (() -> Void)?
        var capturedAttemptId: UInt64?

        let slowProvider = ControllableASRProvider()
        slowProvider.delayNanoseconds = 5_000_000_000 // 5s hang for transcribing cancel test

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in
                let r = StubRecorder(baseTempURL: testTempRoot!)
                capturedRecorder = r
                return r
            },
            providerFactory: { slowProvider },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false,
            asyncStartHook: { attemptId, startClosure in
                capturedAttemptId = attemptId
                pendingAsyncStart = startClosure
            }
        )

        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-race")

        // 1. Press -> arming -> user leaves BEFORE async start finishes -> release stale start callback
        coord.handlePressBegan(for: target)
        XCTAssertEqual(coord.state(for: target), .arming)
        XCTAssertNotNil(capturedAttemptId)
        coord.handleViewDisappeared(for: target)
        XCTAssertEqual(coord.state(for: target), .idle)

        // Now fire the stale async start completion -> must immediately stop/delete & remain idle
        pendingAsyncStart?()
        XCTAssertEqual(coord.state(for: target), .idle)
        XCTAssertEqual(capturedRecorder?.cancelCount, 1)
        let dir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(files.isEmpty, "Stale recording attempt must delete its file immediately")

        // 2. Transcribing blocks re-entry; cancel aborts task & deletes file back to idle
        let syncCoord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in
                let r = StubRecorder(baseTempURL: testTempRoot!)
                capturedRecorder = r
                return r
            },
            providerFactory: { slowProvider },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )

        syncCoord.handlePressBegan(for: target)
        now += 0.2
        syncCoord.handlePressEnded(for: target) // locked
        now += 0.3
        syncCoord.handleLockedFinish(for: target) // transcribing
        XCTAssertEqual(syncCoord.state(for: target), .transcribing)

        let startCountBeforeReentry = capturedRecorder?.startCount ?? 0
        syncCoord.handlePressBegan(for: target)
        XCTAssertEqual(capturedRecorder?.startCount ?? 0, startCountBeforeReentry, "Transcribing must reject re-entry")

        syncCoord.handleTranscribingCancel(for: target)
        XCTAssertEqual(syncCoord.state(for: target), .idle)
        let filesAfterCancel = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(filesAfterCancel.isEmpty)

        // 3. Error & interrupted states ignore pressBegan (only respond to action buttons)
        let dummyURL = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: testTempRoot)
        try VoiceSilentAudioFixture.m4aData.write(to: dummyURL)

        syncCoord.seedSessionState(.error(message: "err", durationSeconds: 2.0, audioURL: dummyURL), for: target)
        let startsBeforeErrorPress = capturedRecorder?.startCount ?? 0
        syncCoord.handlePressBegan(for: target)
        XCTAssertEqual(capturedRecorder?.startCount ?? 0, startsBeforeErrorPress)
        XCTAssertEqual(syncCoord.state(for: target).accessibilityValue, "error")

        syncCoord.seedSessionState(.interrupted(durationSeconds: 2.0, audioURL: dummyURL), for: target)
        let startsBeforeIntPress = capturedRecorder?.startCount ?? 0
        syncCoord.handlePressBegan(for: target)
        XCTAssertEqual(capturedRecorder?.startCount ?? 0, startsBeforeIntPress)
        XCTAssertEqual(syncCoord.state(for: target).accessibilityValue, "interrupted")
    }

    // MARK: - UIKit Multi-Touch Isolation, Persistent View Identity & Cancel Capsule HitTest Pass-Through

    func testPressTrackTouchIsolationPersistentIdentityAndCancelCapsuleHitTest() throws {
        var now: TimeInterval = 0
        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in StubRecorder(baseTempURL: testTempRoot!) },
            providerFactory: { ControllableASRProvider() },
            permissionAuthorizer: GrantedPermissions(),
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-host")

        var createdTrackViews: [VoicePressTrackUIView] = []
        let barHost = UIHostingController(
            rootView: VoiceInputBarView(
                coordinator: coord,
                target: target,
                onPressTrackViewCreated: { view in
                    createdTrackViews.append(view)
                }
            )
            .frame(width: 351)
        )

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        let rootContainer = UIViewController()
        let underlyingHittableView = UIView(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        underlyingHittableView.backgroundColor = .clear
        underlyingHittableView.isUserInteractionEnabled = true
        rootContainer.view.addSubview(underlyingHittableView)

        rootContainer.addChild(barHost)
        barHost.view.frame = CGRect(x: 12, y: 650, width: 351, height: 44)
        rootContainer.view.addSubview(barHost.view)
        barHost.didMove(toParent: rootContainer)

        struct HittableBackdropRepresentable: UIViewRepresentable {
            let onCreate: (UIView) -> Void
            func makeUIView(context: Context) -> UIView {
                let view = UIView()
                view.backgroundColor = .clear
                view.isUserInteractionEnabled = true
                onCreate(view)
                return view
            }
            func updateUIView(_ uiView: UIView, context: Context) {}
        }

        struct BlockingOverlayRepresentable: UIViewRepresentable {
            let onCreate: (UIView) -> Void
            func makeUIView(context: Context) -> UIView {
                let view = UIView()
                view.backgroundColor = .red
                view.isUserInteractionEnabled = true
                onCreate(view)
                return view
            }
            func updateUIView(_ uiView: UIView, context: Context) {}
        }

        var capturedBackdrop: UIView?
        let passThroughHost = UIHostingController(
            rootView: ZStack {
                HittableBackdropRepresentable { capturedBackdrop = $0 }
            }
            .frame(width: 375, height: 160)
            .overlay(alignment: .center) {
                VoiceCancelFloatingCapsuleView()
            }
        )
        // Intentionally keep passThroughHost.view.isUserInteractionEnabled == true so pass-through
        // is proved solely by VoiceCancelFloatingCapsuleView's own .allowsHitTesting(false).
        XCTAssertTrue(passThroughHost.view.isUserInteractionEnabled)
        rootContainer.addChild(passThroughHost)
        passThroughHost.view.frame = CGRect(x: 0, y: 460, width: 375, height: 160)
        rootContainer.view.addSubview(passThroughHost.view)
        passThroughHost.didMove(toParent: rootContainer)

        var controlBackdrop: UIView?
        var blockingOverlayView: UIView?
        let blockingControlHost = UIHostingController(
            rootView: ZStack {
                HittableBackdropRepresentable { controlBackdrop = $0 }
            }
            .frame(width: 375, height: 160)
            .overlay(alignment: .center) {
                BlockingOverlayRepresentable { blockingOverlayView = $0 }
                    .frame(width: 215, height: 40)
            }
        )
        rootContainer.addChild(blockingControlHost)
        blockingControlHost.view.frame = CGRect(x: 0, y: 260, width: 375, height: 160)
        rootContainer.view.addSubview(blockingControlHost.view)
        blockingControlHost.didMove(toParent: rootContainer)

        window.rootViewController = rootContainer
        window.makeKeyAndVisible()
        rootContainer.view.layoutIfNeeded()
        barHost.view.layoutIfNeeded()
        passThroughHost.view.layoutIfNeeded()
        blockingControlHost.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        XCTAssertEqual(createdTrackViews.count, 1)
        let trackView = try XCTUnwrap(createdTrackViews.first)
        let initialIdentity = ObjectIdentifier(trackView)

        XCTAssertFalse(trackView.isExclusiveTouch, "VoicePressTrackUIView must have isExclusiveTouch == false")
        XCTAssertFalse(trackView.isMultipleTouchEnabled, "VoicePressTrackUIView must have isMultipleTouchEnabled == false")

        // Bind touchA and dispatch touchB moved/ended/cancelled -> touchB must be completely ignored
        let touchA = SyntheticTouch(point: CGPoint(x: 180, y: 670))
        let touchB = SyntheticTouch(point: CGPoint(x: 200, y: 300))

        trackView.touchesBegan([touchA], with: nil)
        XCTAssertEqual(coord.state(for: target), .arming)

        now += 0.65
        coord.processTimerTick()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(coord.state(for: target), .hold)
        XCTAssertEqual(coord.state(for: target).accessibilityValue, "hold")

        // Secondary touch moves 200pt upward, ends, and cancels -> MUST NOT affect hold state
        touchB.syntheticPoint = CGPoint(x: 200, y: 100)
        trackView.touchesMoved([touchB], with: nil)
        trackView.touchesEnded([touchB], with: nil)
        trackView.touchesCancelled([touchB], with: nil)
        XCTAssertEqual(coord.state(for: target), .hold, "Second finger events must never disturb active hold")

        // Primary touch drags upward >= 60pt -> hold-cancel -> drag back -> hold
        touchA.syntheticPoint = CGPoint(x: 180, y: 600) // upward = 70pt
        trackView.touchesMoved([touchA], with: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(coord.state(for: target), .holdCancel)
        XCTAssertEqual(coord.state(for: target).accessibilityValue, "hold-cancel")

        touchA.syntheticPoint = CGPoint(x: 180, y: 640) // upward = 30pt
        trackView.touchesMoved([touchA], with: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(coord.state(for: target), .hold)

        // Verify zero rebuilds: identical VoicePressTrackUIView instance across entire transition sequence
        XCTAssertEqual(createdTrackViews.count, 1)
        XCTAssertEqual(ObjectIdentifier(trackView), initialIdentity)

        // Verify real hitTest(_:with:) at cancel capsule center passes through to underlying hittable view
        // without disabling isUserInteractionEnabled on the hosting container, paired with a blocking overlay control.
        let backdropView = try XCTUnwrap(capturedBackdrop)
        let capsuleCenter = CGPoint(x: passThroughHost.view.bounds.midX, y: passThroughHost.view.bounds.midY)
        let hitView = passThroughHost.view.hitTest(capsuleCenter, with: nil)
        XCTAssertTrue(
            hitView === backdropView,
            "Cancel capsule must pass through hitTest to underlying hittable view (got: \(String(describing: hitView)))"
        )

        let controlCenter = CGPoint(x: blockingControlHost.view.bounds.midX, y: blockingControlHost.view.bounds.midY)
        let controlHit = blockingControlHost.view.hitTest(controlCenter, with: nil)
        XCTAssertTrue(
            controlHit === blockingOverlayView && controlHit !== controlBackdrop,
            "Paired negative control: an overlay without allowsHitTesting(false) must intercept hitTest"
        )

        // Clean up active press
        trackView.touchesEnded([touchA], with: nil)
    }

    // MARK: - ACP Disconnected & Streaming Independence

    func testVoiceRecordingAndDraftFillWorkWhenACPDisconnectedAndStreaming() async throws {
        var now: TimeInterval = 0
        let provider = ControllableASRProvider()
        provider.resultText = "continue"

        let appVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore(),
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: false,
            voiceRecorderFactory: { [testTempRoot] in StubRecorder(baseTempURL: testTempRoot!) },
            voiceProviderFactory: { provider },
            voicePermissionAuthorizer: GrantedPermissions(),
            voiceClock: { now }
        )

        let serverId = appVM.addServer(name: "OfflineSrv", scheme: "ws", host: "127.0.0.1:19999", token: "tok", workingDirectory: "/tmp")
        let svm = try XCTUnwrap(appVM.serverViewModels[serverId])
        svm.setSessionSummaries([SessionSummary(id: "s-1", title: "S1", cwd: "/tmp", updatedAt: Date())])
        svm.selectedSessionId = "s-1"
        svm.sessionId = "s-1"
        let sessionVM = svm.sessionViewModel(for: "s-1")

        // 1. Disconnected state
        XCTAssertEqual(svm.connectionState, .disconnected)
        let target = VoiceSessionTarget(serverId: serverId, sessionId: "s-1")
        appVM.voiceInputCoordinator.handlePressBegan(for: target)
        now += 0.2
        appVM.voiceInputCoordinator.handlePressEnded(for: target)
        now += 0.3
        appVM.voiceInputCoordinator.handleLockedFinish(for: target)

        for _ in 0..<40 {
            if appVM.voiceInputCoordinator.state(for: target) == .idle { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(sessionVM.promptText, "continue")

        // 2. Streaming state (isStreaming == true)
        sessionVM.promptText = ""
        sessionVM.setChatMessages([ChatMessage(role: .assistant, content: "thinking...", isStreaming: true)])
        XCTAssertTrue(svm.isStreaming)

        appVM.voiceInputCoordinator.handlePressBegan(for: target)
        now += 0.7
        appVM.voiceInputCoordinator.processTimerTick()
        appVM.voiceInputCoordinator.handlePressEnded(for: target)

        for _ in 0..<40 {
            if appVM.voiceInputCoordinator.state(for: target) == .idle { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(sessionVM.promptText, "continue")
    }
}
