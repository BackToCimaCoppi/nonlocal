import XCTest
import Security
import Foundation
@testable import Agmente

final class VoiceSecurityAndKeychainTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testSuiteName = "com.nonlocal.tests.voice.security.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
    }

    override func tearDown() {
        if let suite = testSuiteName {
            isolatedDefaults?.removePersistentDomain(forName: suite)
        }
        isolatedDefaults = nil
        testSuiteName = nil
        super.tearDown()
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
        // 1. InMemoryVoiceKeychainStore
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

        // 2. Production SystemVoiceKeychainStore via SecItem* interceptor
        let interceptor = SecItemInterceptor()
        let prodStore = SystemVoiceKeychainStore(operations: interceptor.makeOperations())
        XCTAssertEqual(interceptor.totalCalls, 0, "SystemVoiceKeychainStore.init must perform zero SecItem calls")

        try prodStore.saveKey("sk-dash-1111", for: .dashscope)
        try prodStore.saveKey("db-key-2222", for: .doubao)
        try prodStore.saveKey("sk-oai-3333", for: .openai)

        XCTAssertEqual(interceptor.recordedAccounts, ["dashscope", "doubao", "openai"])
        XCTAssertEqual(try prodStore.readKey(for: .dashscope), "sk-dash-1111")
        XCTAssertEqual(try prodStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try prodStore.readKey(for: .openai), "sk-oai-3333")

        // Whitespace-only write triggers SecItemDelete without affecting sibling engines
        try prodStore.saveKey("   \n\t ", for: .dashscope)
        XCTAssertEqual(interceptor.deleteCount, 1)
        XCTAssertEqual(interceptor.lastDeleteQuery?[kSecAttrAccount] as? String, "dashscope")
        XCTAssertNil(try prodStore.readKey(for: .dashscope))
        XCTAssertEqual(try prodStore.readKey(for: .doubao), "db-key-2222")
        XCTAssertEqual(try prodStore.readKey(for: .openai), "sk-oai-3333")

        // OSStatus error reporting contains numeric status and zero plaintext key
        interceptor.forcedWriteError = -25308
        do {
            try prodStore.saveKey("sk-secret-never-leak", for: .dashscope)
            XCTFail("Expected VoiceKeychainError.osStatus(-25308)")
        } catch let error as VoiceKeychainError {
            XCTAssertEqual(error, .osStatus(-25308))
            let desc = error.localizedDescription
            XCTAssertTrue(desc.contains("-25308"), "Error must surface numeric OSStatus")
            XCTAssertFalse(desc.contains("sk-secret-never-leak"), "Error must never leak plaintext key")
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

        // Full dictionaryRepresentation scan for zero leaked API keys
        let fullDump = isolatedDefaults.dictionaryRepresentation()
        for (k, v) in fullDump {
            let vStr = "\(v)"
            for secret in testSecrets {
                XCTAssertFalse(k.contains(secret), "Keychain secret leaked into UserDefaults key: \(k)")
                XCTAssertFalse(vStr.contains(secret), "Keychain secret leaked into UserDefaults value for \(k)")
            }
        }

        // Verify Keychain attribute dictionary
        let addQuery = try XCTUnwrap(interceptor.lastAddQuery)
        XCTAssertEqual(addQuery[kSecAttrService] as? String, "com.nonlocal.voice.asr")
        XCTAssertEqual(
            addQuery[kSecAttrAccessible] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertNil(addQuery[kSecAttrSynchronizable], "Keychain item must never enable iCloud synchronization")
    }

    // MARK: - Error Redactor Full Scrubbing & Redact-Before-Truncate

    func testErrorRedactorScrubsAllSecretTypesAndRedactsBeforeTruncation() {
        let savedKey = "sk-saved-8888"
        let tempKey = "sk-temp-9999"

        // Case 1: Long error body (>200 chars) containing all 7 secret patterns
        let rawLong = "Request failed with key \(tempKey) and stored \(savedKey); "
            + "Authorization: Bearer tok-abc123; X-Api-Key: db-secret-777; "
            + "endpoint https://u:p@api.example.com/v1?api_key=q123&token=t456 "
            + String(repeating: "x", count: 80)
        XCTAssertGreaterThan(rawLong.count, 200)

        let redacted1 = VoiceErrorRedactor.redact(rawLong, activeKey: tempKey, storedKeys: [savedKey])
        XCTAssertLessThanOrEqual(redacted1.count, 160)
        XCTAssertTrue(redacted1.contains("[REDACTED]"))
        for forbidden in ["sk-temp-9999", "sk-saved-8888", "tok-abc123", "db-secret-777", "u:p", "q123", "t456"] {
            XCTAssertFalse(redacted1.contains(forbidden), "Redacted output leaked '\(forbidden)': \(redacted1)")
        }

        // Case 2: 180-char normal prefix + trailing secret -> redact BEFORE truncate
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
        XCTAssertTrue(output.contains("invalid key header"), "Short <4 char literal must not corrupt normal words: \(output)")
        XCTAssertFalse(output.contains("t99"), "Case-insensitive Bearer token must be redacted: \(output)")
        XCTAssertFalse(output.contains("=abc"), "Case-insensitive x-api-key token must be redacted: \(output)")
        XCTAssertTrue(output.contains("[REDACTED]"))
    }

    // MARK: - Endpoint Validator Strict Local/Loopback & Public Lookalike Rejection

    func testEndpointValidatorStrictLocalAndPublicLookalikeRules() {
        let validLocalEndpoints = [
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
        for endpoint in validLocalEndpoints {
            let res = VoiceEndpointValidator.validate(endpoint)
            if case .valid(_, let isLocal) = res {
                XCTAssertTrue(isLocal, "Expected strict local/loopback for \(endpoint)")
            } else {
                XCTFail("Expected .valid(local) for \(endpoint), got \(res)")
            }
        }

        // Lookalike public domains over HTTPS must classify as public (isLocal == false)
        let lookalikePublicHTTPS = [
            "https://evil.local.example.com/v1",
            "https://127.0.0.1.nip.io/v1",
            "https://localhost.attacker.com/v1",
        ]
        for endpoint in lookalikePublicHTTPS {
            let res = VoiceEndpointValidator.validate(endpoint)
            if case .valid(_, let isLocal) = res {
                XCTAssertFalse(isLocal, "Lookalike public domain must NOT be classified as local: \(endpoint)")
            } else {
                XCTFail("Expected .valid(public) for \(endpoint), got \(res)")
            }
        }

        // Public http:// must be blocked as insecurePublicHTTP
        for publicHTTP in [
            "http://api.openai.com/v1",
            "http://dashscope.aliyuncs.com/compatible-mode/v1",
            "http://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash",
            "http://evil.local.example.com/v1",
        ] {
            XCTAssertEqual(VoiceEndpointValidator.validate(publicHTTP), .insecurePublicHTTP, "Must block \(publicHTTP)")
        }

        // Malformed URL
        XCTAssertEqual(VoiceEndpointValidator.validate("not a url"), .invalidFormat)
        XCTAssertEqual(VoiceEndpointValidator.validate("ftp://localhost/v1"), .invalidFormat)
    }
}
