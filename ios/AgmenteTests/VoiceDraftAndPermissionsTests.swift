import XCTest
import SwiftUI
@testable import Agmente

@MainActor
final class VoiceDraftAndPermissionsTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var testTempRoot: URL!

    private final class StubRecorder: VoiceAudioRecording {
        let baseTempURL: URL
        var startCount = 0
        var isRecording = false
        var currentAudioURL: URL?
        var currentMeterLevel: Float = 0.3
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

    private final class FixedTextProvider: VoiceASRProviding, @unchecked Sendable {
        var text: String = "   \n "
        func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String { text }
        func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
            VoiceConnectionTestResult(succeeded: true, latencyMs: 1, message: "ok")
        }
    }

    private final class MockPermissionAuthorizer: VoicePermissionAuthorizing, @unchecked Sendable {
        var micStatus: VoicePermissionStatus = .undetermined
        var speechStatus: VoicePermissionStatus = .undetermined
        var micGrantOutcome: Bool = true
        var speechGrantOutcome: Bool = true
        var micRequestCount = 0
        var speechRequestCount = 0

        func microphoneStatus() -> VoicePermissionStatus { micStatus }
        func requestMicrophonePermission() async -> Bool {
            micRequestCount += 1
            micStatus = micGrantOutcome ? .granted : .denied
            return micGrantOutcome
        }
        func speechRecognitionStatus() -> VoicePermissionStatus { speechStatus }
        func requestSpeechRecognitionPermission() async -> Bool {
            speechRequestCount += 1
            speechStatus = speechGrantOutcome ? .granted : .denied
            return speechGrantOutcome
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        testSuiteName = "com.nonlocal.tests.voice.draft.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-draft-test-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - Unfocused Append Smart Spacing & Whitespace-Only Transcript

    func testUnfocusedDraftAppendSmartSpacingAndWhitespaceCleanup() async throws {
        // Use Unicode escapes so test file stays pure ASCII while covering CJK text
        let cnHello = "\u{4F60}\u{597D}" // "hello" in Simplified Chinese
        let cnPleaseCheck = "\u{8BF7}\u{770B}" // "please check" in Simplified Chinese
        let cnLog = "\u{65E5}\u{5FD7}" // "log" in Simplified Chinese
        let cnExisting = "\u{5DF2}\u{6709}" // "existing" in Simplified Chinese

        let cases: [(String, String, String, Bool)] = [
            ("", cnHello, cnHello, true),
            (cnPleaseCheck, cnLog, cnPleaseCheck + cnLog, true),
            (cnPleaseCheck, "SwiftUI", cnPleaseCheck + "SwiftUI", true),
            ("Check", "SwiftUI", "Check SwiftUI", true),
            ("HTTP", "200", "HTTP 200", true),
            ("Check ", "SwiftUI", "Check SwiftUI", true),
            ("Check,", "SwiftUI", "Check,SwiftUI", true),
            ("Check\n", "SwiftUI", "Check\nSwiftUI", true),
            (cnExisting, "   \n ", cnExisting, false),
        ]

        for (existing, transcript, expected, shouldChange) in cases {
            let result = VoiceDraftTextMerger.merge(
                existing: existing,
                transcript: transcript,
                isFocused: false,
                selectionUTF16Range: nil
            )
            XCTAssertEqual(result.text, expected, "Failed for (\(existing), \(transcript))")
            XCTAssertEqual(result.didChange, shouldChange)
            XCTAssertNil(result.newCursorUTF16Offset)
        }

        // Verify coordinator deletes audio and returns to idle on whitespace-only transcript without changing prompt
        let provider = FixedTextProvider()
        provider.text = "   \n "
        let perms = MockPermissionAuthorizer()
        perms.micStatus = .granted
        perms.speechStatus = .granted
        var now: TimeInterval = 0
        var prompt = cnExisting

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in StubRecorder(baseTempURL: testTempRoot!) },
            providerFactory: { provider },
            permissionAuthorizer: perms,
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-empty")
        coord.resolveLiveSession = { _ in
            VoiceLiveSessionHandle(
                effectiveSessionId: "s-empty",
                isAlive: true,
                readPrompt: { prompt },
                writePrompt: { prompt = $0 }
            )
        }
        coord.handlePressBegan(for: target)
        now += 0.2
        coord.handlePressEnded(for: target)
        now += 0.3
        coord.handleLockedFinish(for: target)
        for _ in 0..<40 where coord.state(for: target) != .idle {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(prompt, cnExisting)
        let dir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertTrue(files.isEmpty)
    }

    // MARK: - Focused Selection Replacement, Symmetric Spaces, Emoji UTF-16, Fallback & Background Write-Back

    func testFocusedSelectionReplacementSymmetricSpacesEmojiFallbackAndBackgroundWriteBack() async throws {
        // 1. Mid-string insertion: "CheckSwiftUI" range 5..<5 + "my" -> "Check my SwiftUI", cursor == 8
        let r1 = VoiceDraftTextMerger.merge(
            existing: "CheckSwiftUI",
            transcript: "my",
            isFocused: true,
            selectionUTF16Range: 5..<5
        )
        XCTAssertEqual(r1.text, "Check my SwiftUI")
        XCTAssertEqual(r1.newCursorUTF16Offset, 8)
        XCTAssertTrue(r1.didChange)

        // 2. Emoji UTF-16 range replacement: "🚀 fix bug" range 3..<6 + "patch" -> "🚀 patch bug", cursor == 8
        let rocketText = "\u{1F680} fix bug"
        let r2 = VoiceDraftTextMerger.merge(
            existing: rocketText,
            transcript: "patch",
            isFocused: true,
            selectionUTF16Range: 3..<6
        )
        XCTAssertEqual(r2.text, "\u{1F680} patch bug")
        XCTAssertEqual(r2.newCursorUTF16Offset, 8)

        // 3. Fallback when promptSelection == nil, lastValidCursorUTF16Offset == 5
        let fallbackRange = VoiceDraftTextMerger.extractUTF16Range(
            in: "CheckSwiftUI",
            from: nil,
            fallbackOffset: 5
        )
        XCTAssertEqual(fallbackRange, 5..<5)
        let r3 = VoiceDraftTextMerger.merge(
            existing: "CheckSwiftUI",
            transcript: "my",
            isFocused: true,
            selectionUTF16Range: fallbackRange
        )
        XCTAssertEqual(r3.text, "Check my SwiftUI")
        XCTAssertEqual(r3.newCursorUTF16Offset, 8)

        // 4. Background write-back ignores foreground focus and appends to end
        let provider = FixedTextProvider()
        provider.text = "SwiftUI"
        let perms = MockPermissionAuthorizer()
        perms.micStatus = .granted
        perms.speechStatus = .granted
        var now: TimeInterval = 0
        let fgTarget = VoiceSessionTarget(serverId: UUID(), sessionId: "fg")
        let bgTarget = VoiceSessionTarget(serverId: fgTarget.serverId, sessionId: "bg")
        var bgPrompt = "Keep"

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { [testTempRoot] in StubRecorder(baseTempURL: testTempRoot!) },
            providerFactory: { provider },
            permissionAuthorizer: perms,
            clock: { now },
            hapticFeedback: {},
            shouldObserveSystemNotifications: false
        )
        coord.resolveLiveSession = { target in
            VoiceLiveSessionHandle(
                effectiveSessionId: target.sessionId,
                isAlive: true,
                readPrompt: { bgPrompt },
                writePrompt: { bgPrompt = $0 }
            )
        }
        // Only foreground session reports focused context; background target gets nil
        coord.activeEditorFocusContextProvider = { target in
            guard target == fgTarget else { return nil }
            return VoiceEditorFocusContext(isFocused: true, selectionUTF16Range: 0..<0, onCursorUpdated: { _ in })
        }

        coord.handlePressBegan(for: bgTarget)
        now += 0.2
        coord.handlePressEnded(for: bgTarget)
        now += 0.3
        coord.handleLockedFinish(for: bgTarget)
        for _ in 0..<40 where coord.state(for: bgTarget) != .idle {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(bgPrompt, "Keep SwiftUI")
    }

    // MARK: - On-Demand Permission Gating, First-Denial Silent Return & Denied Alert

    func testOnDemandPermissionsZeroCloudSpeechRequestsSilentFirstDenyAndDeniedAlert() async throws {
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-perm")

        // 1. All 3 cloud engines with speech permission .undetermined -> ZERO speech permission requests
        for engine in [VoiceASREngine.dashscope, .doubao, .openai] {
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = MockPermissionAuthorizer()
            perms.micStatus = .granted
            perms.speechStatus = .undetermined
            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(initialKeys: [engine: "sk-key-1234"]),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.selectedEngine = engine
            coord.handlePressBegan(for: target)

            XCTAssertEqual(recorder.startCount, 1, "Cloud engine \(engine) must start recording without Speech permission")
            XCTAssertEqual(perms.speechRequestCount, 0, "Cloud engine \(engine) must NEVER request Speech permission")
            coord.handleViewDisappeared(for: target)
        }

        // 2a. Undetermined mic + apple engine + user grants mic -> returns idle immediately (0 recording start), chains speech once
        do {
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = MockPermissionAuthorizer()
            perms.micStatus = .undetermined
            perms.speechStatus = .undetermined
            perms.micGrantOutcome = true
            perms.speechGrantOutcome = true

            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.selectedEngine = .apple
            coord.handlePressBegan(for: target)

            XCTAssertEqual(coord.state(for: target), .idle)
            XCTAssertEqual(recorder.startCount, 0)
            for _ in 0..<40 where perms.speechRequestCount == 0 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(perms.micRequestCount, 1)
            XCTAssertEqual(perms.speechRequestCount, 1)
            XCTAssertNil(coord.permissionDeniedAlertMessage)
        }

        // 2b. First-prompt user taps "Don't Allow" -> silently returns to idle with NO custom alert
        do {
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = MockPermissionAuthorizer()
            perms.micStatus = .undetermined
            perms.micGrantOutcome = false

            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.selectedEngine = .apple
            coord.handlePressBegan(for: target)

            for _ in 0..<40 where perms.micRequestCount == 0 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try await Task.sleep(nanoseconds: 30_000_000)
            XCTAssertEqual(coord.state(for: target), .idle)
            XCTAssertEqual(recorder.startCount, 0)
            XCTAssertNil(coord.permissionDeniedAlertMessage, "First OS prompt denial must silently return to idle without stacking alert")
        }

        // 2c. Apple engine: mic already granted, speech undetermined -> user denies speech prompt -> silent idle, 0 alert
        do {
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = MockPermissionAuthorizer()
            perms.micStatus = .granted
            perms.speechStatus = .undetermined
            perms.speechGrantOutcome = false

            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.selectedEngine = .apple
            coord.handlePressBegan(for: target)

            for _ in 0..<40 where perms.speechRequestCount == 0 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try await Task.sleep(nanoseconds: 30_000_000)
            XCTAssertEqual(perms.speechRequestCount, 1)
            XCTAssertEqual(coord.state(for: target), .idle)
            XCTAssertEqual(recorder.startCount, 0)
            XCTAssertNil(coord.permissionDeniedAlertMessage, "First speech prompt denial must silently return to idle without alert")
        }

        // 3. Pre-existing .denied / .restricted (mic AND apple speech) -> 0 startRecording AND triggers Open Settings alert
        for deniedStatus in [VoicePermissionStatus.denied, .restricted] {
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = MockPermissionAuthorizer()
            perms.micStatus = deniedStatus
            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.handlePressBegan(for: target)
            XCTAssertEqual(recorder.startCount, 0)
            XCTAssertEqual(coord.state(for: target), .idle)
            XCTAssertNotNil(coord.permissionDeniedAlertMessage)

            let speechRecorder = StubRecorder(baseTempURL: testTempRoot)
            let speechPerms = MockPermissionAuthorizer()
            speechPerms.micStatus = .granted
            speechPerms.speechStatus = deniedStatus
            let speechCoord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { speechRecorder },
                permissionAuthorizer: speechPerms,
                shouldObserveSystemNotifications: false
            )
            speechCoord.selectedEngine = .apple
            speechCoord.handlePressBegan(for: target)
            XCTAssertEqual(speechRecorder.startCount, 0)
            XCTAssertEqual(speechCoord.state(for: target), .idle)
            XCTAssertNotNil(speechCoord.permissionDeniedAlertMessage)
        }
    }
}
