import XCTest
import AVFoundation
import Foundation
@testable import Agmente

final class VoiceAudioLifecycleTests: XCTestCase {

    private var testTempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-voice-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testTempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = testTempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        testTempRoot = nil
        try super.tearDownWithError()
    }

    private final class MockAudioSessionController: VoiceAudioSessionControlling {
        enum Event: Equatable {
            case activate
            case deactivate
        }
        var events: [Event] = []

        func activateForRecording() throws {
            events.append(.activate)
        }

        func deactivateAfterRecording() {
            events.append(.deactivate)
        }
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

    // MARK: - M4A Parameters, Private Temp Directory, FileProtection & AVAudioSession Lifecycle

    func testAudioRecorderM4AConfigPrivatePathProtectionAndSessionLifecycle() throws {
        let session = MockAudioSessionController()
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

        // Session must remain inactive prior to recording start
        XCTAssertTrue(session.events.isEmpty)

        // 1. Normal stop path
        let url1 = try recorder.startRecording()
        XCTAssertEqual(session.events, [.activate])
        XCTAssertTrue(url1.path.hasPrefix(testTempRoot.appendingPathComponent("nonlocal-voice-recordings").path))
        XCTAssertEqual(url1.pathExtension, "m4a")
        XCTAssertFalse(url1.path.contains("/Documents/"))
        XCTAssertFalse(url1.path.contains("/Caches/"))

        let settings = try XCTUnwrap(capturedSettings)
        XCTAssertEqual(settings[AVFormatIDKey] as? Int, Int(kAudioFormatMPEG4AAC))
        XCTAssertEqual(settings[AVSampleRateKey] as? Double, 16_000.0)
        XCTAssertEqual(settings[AVNumberOfChannelsKey] as? Int, 1)
        XCTAssertEqual(settings[AVEncoderBitRateKey] as? Int, 32_000)

        // Assert .completeUntilFirstUserAuthentication passed at file-creation/attribute parameter layer
        XCTAssertFalse(capturedProtectionCalls.isEmpty)
        XCTAssertTrue(capturedProtectionCalls.allSatisfy { $0.1 == .completeUntilFirstUserAuthentication })

        let stoppedURL = recorder.stopRecordingSynchronously()
        XCTAssertEqual(stoppedURL, url1)
        XCTAssertEqual(createdRecorder?.stopCallCount, 1)
        XCTAssertEqual(session.events, [.activate, .deactivate])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url1.path))

        // 2. Normal cancel path deletes file and deactivates session
        let url2 = try recorder.startRecording()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url2.path))
        recorder.cancelRecording()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url2.path))
        XCTAssertEqual(session.events, [.activate, .deactivate, .activate, .deactivate])
    }

    // MARK: - Orphan Sweep Isolation

    func testOrphanSweepClearsVoiceDirectoryWithoutTouchingUnrelatedTempFiles() throws {
        let recordingsDir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)

        let orphan1 = recordingsDir.appendingPathComponent("orphan-1.m4a")
        let orphan2 = recordingsDir.appendingPathComponent("orphan-2.m4a")
        let unrelated = testTempRoot.appendingPathComponent("unrelated-other.tmp")

        try Data("a".utf8).write(to: orphan1)
        try Data("b".utf8).write(to: orphan2)
        try Data("keep".utf8).write(to: unrelated)

        VoiceTempFileCleaner.sweepOrphans(baseTempURL: testTempRoot)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }
}
