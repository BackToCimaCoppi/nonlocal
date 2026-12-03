import XCTest
import Security
import Foundation
@testable import Agmente

@MainActor
final class VoiceCoordinatorInjectionTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var testTempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        testSuiteName = "com.nonlocal.tests.voice.injection.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-inj-test-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - Isolated Default AppViewModel Init vs Production Cold-Launch Orphan Sweep

    func testIsolatedAppViewModelInitZeroSideEffectsAndProductionColdLaunchSweep() throws {
        // Place sentinel files in isolated voice recordings dir and sibling temp root
        let recordingsDir = VoiceTempFileCleaner.recordingsDirectoryURL(baseTempURL: testTempRoot)
        try FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        let orphanSentinel = recordingsDir.appendingPathComponent("orphan-sentinel.m4a")
        let unrelatedSentinel = testTempRoot.appendingPathComponent("keep-unrelated.tmp")
        try Data("orphan".utf8).write(to: orphanSentinel)
        try Data("unrelated".utf8).write(to: unrelatedSentinel)

        // Track SecItem* calls via production SystemVoiceKeychainStore
        var secItemCalls = 0
        let ops = VoiceSecItemOperations(
            copyMatching: { _, _ in secItemCalls += 1; return errSecItemNotFound },
            add: { _, _ in secItemCalls += 1; return errSecSuccess },
            update: { _, _ in secItemCalls += 1; return errSecSuccess },
            delete: { _ in secItemCalls += 1; return errSecSuccess }
        )
        let countingKeychain = SystemVoiceKeychainStore(operations: ops)

        // 1. Standard isolated test init (matches 70+ existing AppViewModel unit tests)
        let isolatedVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: countingKeychain,
            voiceTempDirectoryURL: testTempRoot
        )

        // Must reuse injected defaults, make ZERO SecItem calls, and NOT sweep voice orphans when defaults != .standard
        XCTAssertTrue(isolatedVM.voiceInputCoordinator.preferences.defaults === isolatedDefaults)
        XCTAssertEqual(secItemCalls, 0, "Isolated AppViewModel.init must perform zero SecItem* calls")
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanSentinel.path), "Isolated unit test init must not sweep voice recordings")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSentinel.path))

        // Verify cleanupLegacyArtifactsIfNeeded still protects unrelated sentinel
        AppViewModel.cleanupLegacyArtifactsIfNeeded(
            defaults: isolatedDefaults,
            applicationSupportURL: nil,
            temporaryDirectoryURL: testTempRoot
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSentinel.path))

        // 2. Production cold-launch sweep enabled -> clears orphan voice file while keeping unrelated file
        _ = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: countingKeychain,
            voiceTempDirectoryURL: testTempRoot,
            shouldSweepVoiceOrphansOnInit: true
        )

        XCTAssertEqual(secItemCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanSentinel.path), "Cold launch sweep must clear orphan .m4a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSentinel.path), "Cold launch sweep must preserve unrelated temp files")
    }
}
