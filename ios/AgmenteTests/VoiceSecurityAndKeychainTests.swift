import XCTest
import Security
import Foundation
@testable import Agmente

@MainActor
final class VoiceSecurityAndKeychainTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var testTempRoot: URL!
    private var mockSession: URLSession!

    private final class MockCoordURLProtocol: URLProtocol {
        static let lock = NSLock()
        static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
        static var capturedRequests: [URLRequest] = []

        static func reset() {
            lock.lock()
            handler = nil
            capturedRequests = []
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.lock()
            Self.capturedRequests.append(request)
            let current = Self.handler
            Self.lock.unlock()

            guard let current else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (resp, data) = try current(request)
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private final class StubRecorder: VoiceAudioRecording {
        let baseTempURL: URL
        var startCount = 0
        var stopCount = 0
        var cancelCount = 0
        var isRecording = false
        var currentAudioURL: URL?
        var currentMeterLevel: Float = 0.5
        var onUnexpectedStop: (() -> Void)?

        init(baseTempURL: URL) {
            self.baseTempURL = baseTempURL
        }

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

    private final class CountingPermissionAuthorizer: VoicePermissionAuthorizing, @unchecked Sendable {
        var micStatus: VoicePermissionStatus = .granted
        var speechStatus: VoicePermissionStatus = .granted
        var micRequestCount = 0
        var speechRequestCount = 0

        func microphoneStatus() -> VoicePermissionStatus { micStatus }
        func requestMicrophonePermission() async -> Bool {
            micRequestCount += 1
            return true
        }
        func speechRecognitionStatus() -> VoicePermissionStatus { speechStatus }
        func requestSpeechRecognitionPermission() async -> Bool {
            speechRequestCount += 1
            return true
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        MockCoordURLProtocol.reset()
        testSuiteName = "com.nonlocal.tests.voice.security.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        testTempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonlocal-sec-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: testTempRoot, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockCoordURLProtocol.self]
        mockSession = URLSession(configuration: cfg)
    }

    override func tearDownWithError() throws {
        MockCoordURLProtocol.reset()
        if let suite = testSuiteName {
            isolatedDefaults?.removePersistentDomain(forName: suite)
        }
        if let root = testTempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        mockSession = nil
        isolatedDefaults = nil
        testSuiteName = nil
        testTempRoot = nil
        try super.tearDownWithError()
    }

    // MARK: - SecItem Interceptor Double

    private final class SecItemInterceptor {
        var copyCount = 0
        var addCount = 0
        var updateCount = 0
        var deleteCount = 0
        var totalCalls: Int { copyCount + addCount + updateCount + deleteCount }

        var lastAddQuery: [CFString: Any]?
        var lastDeleteQuery: [CFString: Any]?
        var recordedAccounts: [String] = []
        var forcedWriteError: OSStatus?

        private var items: [String: Data] = [:]

        func makeOperations() -> VoiceSecItemOperations {
            VoiceSecItemOperations(
                copyMatching: { [weak self] cfQuery, resultPtr in
                    guard let self else { return errSecInternalError }
                    self.copyCount += 1
                    let dict = cfQuery as NSDictionary
                    let account = dict[kSecAttrAccount] as? String ?? ""
                    guard let data = self.items[account] else {
                        return errSecItemNotFound
                    }
                    resultPtr?.pointee = data as CFData
                    return errSecSuccess
                },
                add: { [weak self] cfAttrs, _ in
                    guard let self else { return errSecInternalError }
                    self.addCount += 1
                    let dict = cfAttrs as NSDictionary
                    var typed: [CFString: Any] = [:]
                    for (k, v) in dict {
                        if let cfKey = k as? String {
                            typed[cfKey as CFString] = v
                        }
                    }
                    self.lastAddQuery = typed
                    if let err = self.forcedWriteError {
                        return err
                    }
                    let account = dict[kSecAttrAccount] as? String ?? ""
                    self.recordedAccounts.append(account)
                    if self.items[account] != nil {
                        return errSecDuplicateItem
                    }
                    if let data = dict[kSecValueData] as? Data {
                        self.items[account] = data
                    }
                    return errSecSuccess
                },
                update: { [weak self] cfQuery, cfAttrs in
                    guard let self else { return errSecInternalError }
                    self.updateCount += 1
                    if let err = self.forcedWriteError {
                        return err
                    }
                    let qDict = cfQuery as NSDictionary
                    let aDict = cfAttrs as NSDictionary
                    let account = qDict[kSecAttrAccount] as? String ?? ""
                    guard self.items[account] != nil else { return errSecItemNotFound }
                    if let data = aDict[kSecValueData] as? Data {
                        self.items[account] = data
                    }
                    return errSecSuccess
                },
                delete: { [weak self] cfQuery in
                    guard let self else { return errSecInternalError }
                    self.deleteCount += 1
                    let dict = cfQuery as NSDictionary
                    var typed: [CFString: Any] = [:]
                    for (k, v) in dict {
                        if let cfKey = k as? String {
                            typed[cfKey as CFString] = v
                        }
                    }
                    self.lastDeleteQuery = typed
                    let account = dict[kSecAttrAccount] as? String ?? ""
                    if self.items.removeValue(forKey: account) == nil {
                        return errSecItemNotFound
                    }
                    return errSecSuccess
                }
            )
        }
    }

    // MARK: - Keychain Per-Engine Isolation, Whitespace Deletion & Redacted OSStatus Error

    func testKeychainPerEngineIsolationWhitespaceDeleteAndOSStatusError() throws {
        let memStore = InMemoryVoiceKeychainStore()
        try memStore.saveKey("sk-dash-1111", for: .dashscope)
        try memStore.saveKey("db-key-2222", for: .doubao)
        try memStore.saveKey("sk-oai-3333", for: .openai)

        XCTAssertEqual(try memStore.readKey(for: .dashscope), "sk-dash-1111")
        XCTAssertEqual(try memStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try memStore.readKey(for: .openai), "sk-oai-3333")

        try memStore.saveKey("   \n\t ", for: .dashscope)
        XCTAssertNil(try memStore.readKey(for: .dashscope))
        XCTAssertEqual(try memStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try memStore.readKey(for: .openai), "sk-oai-3333")

        let interceptor = SecItemInterceptor()
        let prodStore = SystemVoiceKeychainStore(operations: interceptor.makeOperations())
        XCTAssertEqual(interceptor.totalCalls, 0)

        try prodStore.saveKey("sk-dash-1111", for: .dashscope)
        try prodStore.saveKey("db-key-2222", for: .doubao)
        try prodStore.saveKey("sk-oai-3333", for: .openai)

        XCTAssertEqual(interceptor.recordedAccounts, ["dashscope", "doubao", "openai"])
        XCTAssertEqual(try prodStore.readKey(for: .dashscope), "sk-dash-1111")
        XCTAssertEqual(try prodStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try prodStore.readKey(for: .openai), "sk-oai-3333")

        try prodStore.saveKey("   \n\t ", for: .dashscope)
        XCTAssertEqual(interceptor.deleteCount, 1)
        XCTAssertEqual(interceptor.lastDeleteQuery?[kSecAttrAccount] as? String, "dashscope")
        XCTAssertNil(try prodStore.readKey(for: .dashscope))
        XCTAssertEqual(try prodStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try prodStore.readKey(for: .openai), "sk-oai-3333")

        interceptor.forcedWriteError = -25308
        do {
            try prodStore.saveKey("sk-secret-never-leak", for: .dashscope)
            XCTFail("Expected VoiceKeychainError.osStatus(-25308)")
        } catch let error as VoiceKeychainError {
            XCTAssertEqual(error, .osStatus(-25308))
            let desc = error.localizedDescription
            XCTAssertTrue(desc.contains("-25308"))
            XCTAssertFalse(desc.contains("sk-secret-never-leak"))
        }
    }

    // MARK: - UserDefaults Key Prefix Isolation & Keychain Security Attributes

    func testPreferencesDomainPrefixZeroKeysAndKeychainAttributes() throws {
        let interceptor = SecItemInterceptor()
        let prodStore = SystemVoiceKeychainStore(operations: interceptor.makeOperations())
        XCTAssertEqual(interceptor.totalCalls, 0)

        let prefs = VoiceInputPreferencesStore(defaults: isolatedDefaults)
        prefs.isVoiceBarVisible = true
        prefs.selectedEngine = .dashscope
        prefs.dashscopeBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
        prefs.dashscopeModel = "qwen3-asr-flash"
        prefs.doubaoBaseURL = "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"
        prefs.doubaoResourceId = "volc.bigasr.auc_turbo"
        prefs.doubaoEnableDDC = false
        prefs.openaiBaseURL = "https://api.openai.com/v1"
        prefs.openaiModel = "gpt-4o-transcribe"
        prefs.customVocabulary = "Nonlocal, SwiftUI"

        let testSecrets = ["sk-dash-1111", "db-key-2222", "sk-oai-3333"]
        try prodStore.saveKey(testSecrets[0], for: .dashscope)
        try prodStore.saveKey(testSecrets[1], for: .doubao)
        try prodStore.saveKey(testSecrets[2], for: .openai)

        let domain = try XCTUnwrap(isolatedDefaults.persistentDomain(forName: testSuiteName))
        XCTAssertFalse(domain.isEmpty)
        for key in domain.keys {
            XCTAssertTrue(key.hasPrefix("nonlocal.voice."), "Unexpected UserDefaults key outside prefix: \(key)")
        }

        let fullDump = isolatedDefaults.dictionaryRepresentation()
        for (k, v) in fullDump {
            let vStr = "\(v)"
            for secret in testSecrets {
                XCTAssertFalse(k.contains(secret))
                XCTAssertFalse(vStr.contains(secret))
            }
        }

        let addQuery = try XCTUnwrap(interceptor.lastAddQuery)
        XCTAssertEqual(addQuery[kSecAttrService] as? String, "com.nonlocal.voice.asr")
        XCTAssertEqual(
            addQuery[kSecAttrAccessible] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertNil(addQuery[kSecAttrSynchronizable])
    }

    // MARK: - Error Redactor Full Scrubbing & Redact-Before-Truncate

    func testErrorRedactorScrubsAllSecretTypesAndRedactsBeforeTruncation() {
        let savedKey = "sk-saved-8888"
        let tempKey = "sk-temp-9999"

        let rawLong = "Request failed with key \(tempKey) and stored \(savedKey); "
            + "Authorization: Bearer tok-abc123; X-Api-Key: db-secret-777; "
            + "endpoint https://u:p@api.example.com/v1?api_key=q123&token=t456 "
            + String(repeating: "x", count: 80)
        XCTAssertGreaterThan(rawLong.count, 200)

        let redacted1 = VoiceErrorRedactor.redact(rawLong, activeKey: tempKey, storedKeys: [savedKey])
        XCTAssertLessThanOrEqual(redacted1.count, 160)
        XCTAssertTrue(redacted1.contains("[REDACTED]"))
        for forbidden in ["sk-temp-9999", "sk-saved-8888", "tok-abc123", "db-secret-777", "u:p", "q123", "t456"] {
            XCTAssertFalse(redacted1.contains(forbidden))
        }

        let tailSecretInput = String(repeating: "a", count: 180) + " " + tempKey
        let redacted2 = VoiceErrorRedactor.redact(tailSecretInput, activeKey: tempKey, storedKeys: [savedKey])
        XCTAssertLessThanOrEqual(redacted2.count, 160)
        XCTAssertTrue(redacted2.contains("[REDACTED]"))
        XCTAssertFalse(redacted2.contains("sk-temp"))
        XCTAssertFalse(redacted2.contains("9999"))
    }

    // MARK: - Error Redactor Short Key Protection & Case-Insensitive Header Regex

    func testErrorRedactorShortKeyProtectionAndCaseInsensitiveRegex() {
        let input = "invalid key header; authorization: bearer t99; x-api-key=abc"
        let output = VoiceErrorRedactor.redact(input, activeKey: "key", storedKeys: [])
        XCTAssertTrue(output.contains("invalid key header"))
        XCTAssertFalse(output.contains("t99"))
        XCTAssertFalse(output.contains("=abc"))
        XCTAssertTrue(output.contains("[REDACTED]"))
    }

    // MARK: - Strict 9 Local/Loopback Classes Record With Empty Key & Zero Auth Header

    func testStrictLocalEndpointsRecordAndOmitAuthorizationHeaderWithEmptyKey() async throws {
        let localEndpoints = [
            "http://localhost:8000/v1",
            "http://mac-mini.local:8000/v1",
            "http://127.0.0.1:8000/v1",
            "http://10.0.0.5:8000/v1",
            "http://172.16.1.2:8000/v1",
            "http://192.168.1.9:8000/v1",
            "http://169.254.1.2:8000/v1",
            "http://[::1]:8000/v1",
            "http://[fd00::1]:8000/v1",
        ]

        MockCoordURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"text\":\"ok\"}".utf8))
        }

        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-local")
        for endpoint in localEndpoints {
            MockCoordURLProtocol.capturedRequests = []
            var now: TimeInterval = 100
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = CountingPermissionAuthorizer()
            let keychain = InMemoryVoiceKeychainStore()
            let session = mockSession!

            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: keychain,
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                providerFactory: { VoiceASRProviderRouter(session: session) },
                permissionAuthorizer: perms,
                clock: { now },
                hapticFeedback: {},
                shouldObserveSystemNotifications: false
            )
            var draft = ""
            coord.resolveLiveSession = { _ in
                VoiceLiveSessionHandle(
                    effectiveSessionId: "s-local",
                    isAlive: true,
                    readPrompt: { draft },
                    writePrompt: { draft = $0 }
                )
            }
            coord.selectedEngine = .openai
            coord.preferences.openaiBaseURL = endpoint

            // Press -> arming -> hold -> release -> transcribe
            coord.handlePressBegan(for: target)
            XCTAssertEqual(recorder.startCount, 1, "Local endpoint must start recording: \(endpoint)")
            XCTAssertEqual(coord.state(for: target), .arming)

            now += 0.7
            coord.processTimerTick()
            coord.handlePressEnded(for: target)

            for _ in 0..<40 {
                if coord.state(for: target) == .idle { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(draft, "ok", "Expected transcription completion for \(endpoint)")
            let req = try XCTUnwrap(MockCoordURLProtocol.capturedRequests.last, "Expected captured request for \(endpoint)")
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"), "Empty local key must omit Authorization header for \(endpoint)")
        }
    }

    // MARK: - Lookalike Public Domains & Public HTTP / Malformed URL Priority Ordering

    func testLookalikeDomainsAndPublicHTTPMalformedURLPrecedenceWithZeroSideEffects() async throws {
        MockCoordURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"text\":\"should-never-run\"}".utf8))
        }

        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-guard")
        let session = mockSession!

        // 1. Lookalike public domains over HTTPS with empty Keychain -> missing-key, 0 start/perm/net
        for lookalike in [
            "https://evil.local.example.com/v1",
            "https://127.0.0.1.nip.io/v1",
            "https://localhost.attacker.com/v1",
        ] {
            MockCoordURLProtocol.capturedRequests = []
            let recorder = StubRecorder(baseTempURL: testTempRoot)
            let perms = CountingPermissionAuthorizer()
            perms.micStatus = .undetermined
            let coord = VoiceInputCoordinator(
                defaults: isolatedDefaults,
                keychainStore: InMemoryVoiceKeychainStore(),
                tempDirectoryURL: testTempRoot,
                shouldSweepOrphansOnInit: false,
                recorderFactory: { recorder },
                providerFactory: { VoiceASRProviderRouter(session: session) },
                permissionAuthorizer: perms,
                shouldObserveSystemNotifications: false
            )
            coord.selectedEngine = .openai
            coord.preferences.openaiBaseURL = lookalike
            coord.handlePressBegan(for: target)

            XCTAssertEqual(coord.state(for: target), .missingKey, "Lookalike must enter missing-key: \(lookalike)")
            XCTAssertEqual(recorder.startCount, 0)
            XCTAssertEqual(perms.micRequestCount, 0)
            XCTAssertEqual(perms.speechRequestCount, 0)
            XCTAssertTrue(MockCoordURLProtocol.capturedRequests.isEmpty)
        }

        // 2. Public http:// and malformed URLs -> invalid-config BEFORE key check (both with key and empty key)
        let badEndpoints: [(VoiceASREngine, String)] = [
            (.openai, "http://api.openai.com/v1"),
            (.dashscope, "http://dashscope.aliyuncs.com/compatible-mode/v1"),
            (.doubao, "http://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"),
            (.openai, "not a url"),
        ]

        for hasKey in [false, true] {
            for (engine, endpoint) in badEndpoints {
                MockCoordURLProtocol.capturedRequests = []
                let recorder = StubRecorder(baseTempURL: testTempRoot)
                let perms = CountingPermissionAuthorizer()
                perms.micStatus = .undetermined
                let keychain = InMemoryVoiceKeychainStore(initialKeys: hasKey ? [engine: "sk-valid-1234"] : [:])
                let coord = VoiceInputCoordinator(
                    defaults: isolatedDefaults,
                    keychainStore: keychain,
                    tempDirectoryURL: testTempRoot,
                    shouldSweepOrphansOnInit: false,
                    recorderFactory: { recorder },
                    providerFactory: { VoiceASRProviderRouter(session: session) },
                    permissionAuthorizer: perms,
                    shouldObserveSystemNotifications: false
                )
                coord.selectedEngine = engine
                coord.preferences.setBaseURL(endpoint, for: engine)
                coord.handlePressBegan(for: target)

                XCTAssertEqual(
                    coord.state(for: target).accessibilityValue,
                    "invalid-config",
                    "Invalid/public-HTTP endpoint must prioritize invalid-config (hasKey=\(hasKey)): \(endpoint)"
                )
                XCTAssertEqual(recorder.startCount, 0)
                XCTAssertEqual(perms.micRequestCount, 0)
                XCTAssertEqual(perms.speechRequestCount, 0)
                XCTAssertTrue(MockCoordURLProtocol.capturedRequests.isEmpty)

                // Connection test must also block locally with zero network requests
                let testResult = await coord.testConnection(
                    engine: engine,
                    baseURL: endpoint,
                    model: engine.defaultModel,
                    resourceId: engine.defaultResourceId,
                    apiKey: hasKey ? "sk-valid-1234" : nil,
                    enableDDC: true
                )
                XCTAssertFalse(testResult.succeeded)
                XCTAssertTrue(MockCoordURLProtocol.capturedRequests.isEmpty)
            }
        }
    }

    // MARK: - Default Engine Apple & Missing Required Key Pre-Check Before Permissions

    func testDefaultEngineAppleAndMissingRequiredKeyBlocksBeforePermissions() {
        let target = VoiceSessionTarget(serverId: UUID(), sessionId: "s-default")
        let recorder = StubRecorder(baseTempURL: testTempRoot)
        let perms = CountingPermissionAuthorizer()
        perms.micStatus = .undetermined
        perms.speechStatus = .undetermined

        let coord = VoiceInputCoordinator(
            defaults: isolatedDefaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: testTempRoot,
            shouldSweepOrphansOnInit: false,
            recorderFactory: { recorder },
            permissionAuthorizer: perms,
            shouldObserveSystemNotifications: false
        )

        // Fresh default engine must strictly be .apple
        XCTAssertEqual(coord.selectedEngine, .apple)

        // 3 network engines with official HTTPS URLs & empty Keychain -> missing-key, 0 start/perm, dismiss -> idle
        for engine in [VoiceASREngine.dashscope, .doubao, .openai] {
            coord.selectedEngine = engine
            coord.preferences.setBaseURL(engine.defaultBaseURL, for: engine)
            coord.handlePressBegan(for: target)

            XCTAssertEqual(coord.state(for: target), .missingKey, "Expected missing-key for \(engine)")
            XCTAssertEqual(recorder.startCount, 0)
            XCTAssertEqual(perms.micRequestCount, 0)
            XCTAssertEqual(perms.speechRequestCount, 0)

            coord.handleDismissBanner(for: target)
            XCTAssertEqual(coord.state(for: target), .idle)
        }
    }
}
