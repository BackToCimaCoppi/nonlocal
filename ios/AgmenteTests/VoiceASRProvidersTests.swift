import XCTest
import Foundation
@testable import Agmente

final class VoiceASRProvidersTests: XCTestCase {

    private var tempAudioURL: URL!
    private var mockSession: URLSession!

    private final class MockVoiceURLProtocol: URLProtocol {
        static let lock = NSLock()
        static var handler: ((URLRequest, Data?) throws -> (HTTPURLResponse, Data))?
        static var capturedRequests: [(URLRequest, Data?)] = []

        static func reset() {
            lock.lock()
            handler = nil
            capturedRequests = []
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let bodyData = Self.readBody(from: request)
            Self.lock.lock()
            Self.capturedRequests.append((request, bodyData))
            let currentHandler = Self.handler
            Self.lock.unlock()

            guard let currentHandler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (response, data) = try currentHandler(request, bodyData)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}

        private static func readBody(from request: URLRequest) -> Data? {
            if let body = request.httpBody {
                return body
            }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 {
                    data.append(buffer, count: read)
                } else {
                    break
                }
            }
            return data
        }
    }

    private final class MockSpeechTaskHandle: VoiceSpeechRecognitionTaskHandle, @unchecked Sendable {
        let lock = NSLock()
        var cancelled = false
        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private final class MockSpeechRecognizerInstance: VoiceSpeechRecognizerInstance, @unchecked Sendable {
        let locale: Locale
        let isAvailable: Bool
        let supportsOnDeviceRecognition: Bool
        var lastRequiresOnDevice: Bool?
        var lastContextualStrings: [String]?
        var lastTaskHandle: MockSpeechTaskHandle?
        var behavior: (@Sendable (URL, Bool, [String], @escaping @Sendable (Result<String, Error>) -> Void) -> Void)?

        init(locale: Locale, isAvailable: Bool = true, supportsOnDevice: Bool = true) {
            self.locale = locale
            self.isAvailable = isAvailable
            self.supportsOnDeviceRecognition = supportsOnDevice
        }

        func recognize(
            audioURL: URL,
            requiresOnDevice: Bool,
            contextualStrings: [String],
            completion: @escaping @Sendable (Result<String, Error>) -> Void
        ) -> VoiceSpeechRecognitionTaskHandle {
            self.lastRequiresOnDevice = requiresOnDevice
            self.lastContextualStrings = contextualStrings
            let handle = MockSpeechTaskHandle()
            self.lastTaskHandle = handle
            behavior?(audioURL, requiresOnDevice, contextualStrings, completion)
            return handle
        }
    }

    private final class MockSpeechClient: VoiceSpeechRecognizerClient, @unchecked Sendable {
        var fallbackLocale: Locale = Locale(identifier: "en-US")
        var requestedLocales: [Locale] = []
        var factory: (Locale) -> MockSpeechRecognizerInstance?

        init(factory: @escaping (Locale) -> MockSpeechRecognizerInstance?) {
            self.factory = factory
        }

        func makeRecognizer(for locale: Locale) -> VoiceSpeechRecognizerInstance? {
            requestedLocales.append(locale)
            return factory(locale)
        }
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        MockVoiceURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockVoiceURLProtocol.self]
        mockSession = URLSession(configuration: config)

        tempAudioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-provider-test-\(UUID().uuidString).m4a")
        try VoiceSilentAudioFixture.m4aData.write(to: tempAudioURL)
    }

    override func tearDownWithError() throws {
        MockVoiceURLProtocol.reset()
        if let url = tempAudioURL {
            try? FileManager.default.removeItem(at: url)
        }
        mockSession = nil
        try super.tearDownWithError()
    }

    // MARK: - OpenAI-Compatible Provider Contract

    func testOpenAICompatibleProviderContractAndPathDeduplication() async throws {
        let provider = OpenAICompatibleASRProvider(session: mockSession)
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"text\":\"hello\"}".utf8))
        }

        // 1. Default URL, key, default model, with vocabulary
        let defaultConfig = VoiceASRRequestConfig(
            engine: .openai,
            apiKey: "sk-oai-3333",
            vocabulary: ["Nonlocal", "SwiftUI"]
        )
        let text1 = try await provider.transcribe(audioURL: tempAudioURL, config: defaultConfig)
        XCTAssertEqual(text1, "hello")

        let (req1, body1) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        XCTAssertEqual(req1.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
        XCTAssertEqual(req1.httpMethod, "POST")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Authorization"), "Bearer sk-oai-3333")
        XCTAssertTrue(req1.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
        let bodyStr1 = String(data: try XCTUnwrap(body1), encoding: .isoLatin1) ?? ""
        XCTAssertTrue(bodyStr1.contains("name=\"file\""))
        XCTAssertTrue(bodyStr1.contains("name=\"model\"\r\n\r\ngpt-4o-transcribe"))
        XCTAssertTrue(bodyStr1.contains("name=\"response_format\"\r\n\r\njson"))
        XCTAssertTrue(bodyStr1.contains("name=\"prompt\"\r\n\r\nNonlocal, SwiftUI"))

        // 2. Trailing slashes & already-suffixed path deduplication, empty vocabulary omits prompt
        let customUrls = [
            "https://proxy.example.com/v1///",
            "https://proxy.example.com/v1/audio/transcriptions/",
        ]
        for rawBase in customUrls {
            let cfg = VoiceASRRequestConfig(
                engine: .openai,
                baseURL: rawBase,
                apiKey: "sk-oai-3333",
                vocabulary: []
            )
            _ = try await provider.transcribe(audioURL: tempAudioURL, config: cfg)
            let (req, body) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
            XCTAssertEqual(req.url?.absoluteString, "https://proxy.example.com/v1/audio/transcriptions")
            let bodyStr = String(data: try XCTUnwrap(body), encoding: .isoLatin1) ?? ""
            XCTAssertFalse(bodyStr.contains("name=\"prompt\""), "Empty vocabulary must omit prompt field")
        }

        // 3. Local loopback with empty key omits Authorization header
        let localCfg = VoiceASRRequestConfig(
            engine: .openai,
            baseURL: "http://127.0.0.1:8000/v1",
            apiKey: nil
        )
        _ = try await provider.transcribe(audioURL: tempAudioURL, config: localCfg)
        let (localReq, _) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        XCTAssertNil(localReq.value(forHTTPHeaderField: "Authorization"))
    }

    // MARK: - Alibaba DashScope Provider Contract

    func testDashScopeProviderContractDualContentAndEnglishSystemPrompt() async throws {
        let provider = DashScopeASRProvider(session: mockSession)

        // 1. Default URL, string content, with vocabulary
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = "{\"choices\":[{\"message\":{\"content\":\"dashscope string\"}}]}"
            return (resp, Data(json.utf8))
        }

        let cfg1 = VoiceASRRequestConfig(
            engine: .dashscope,
            apiKey: "sk-dash-1111",
            vocabulary: ["Nonlocal", "Keychain"]
        )
        let out1 = try await provider.transcribe(audioURL: tempAudioURL, config: cfg1)
        XCTAssertEqual(out1, "dashscope string")

        let (req1, body1) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        XCTAssertEqual(req1.url?.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")
        XCTAssertEqual(req1.httpMethod, "POST")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Authorization"), "Bearer sk-dash-1111")
        XCTAssertTrue(req1.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true)

        let payload1 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body1)) as? [String: Any])
        XCTAssertEqual(payload1["model"] as? String, "qwen3-asr-flash")
        let asrOptions = try XCTUnwrap(payload1["asr_options"] as? [String: Any])
        XCTAssertEqual(asrOptions["enable_itn"] as? Bool, true)

        let messages1 = try XCTUnwrap(payload1["messages"] as? [[String: Any]])
        XCTAssertEqual(messages1.count, 2)
        XCTAssertEqual(messages1[0]["role"] as? String, "system")
        let sysParts = try XCTUnwrap(messages1[0]["content"] as? [[String: Any]])
        XCTAssertEqual(sysParts.count, 1)
        XCTAssertEqual(sysParts[0]["type"] as? String, "text")
        let sysContent = try XCTUnwrap(sysParts[0]["text"] as? String)
        let cjkRegex = try NSRegularExpression(pattern: #"[\u4e00-\u9fff]"#)
        XCTAssertNil(cjkRegex.firstMatch(in: sysContent, range: NSRange(location: 0, length: (sysContent as NSString).length)))
        XCTAssertTrue(sysContent.contains("Nonlocal"))

        let userParts = try XCTUnwrap(messages1[1]["content"] as? [[String: Any]])
        let inputAudio = try XCTUnwrap(userParts.first?["input_audio"] as? [String: Any])
        let dataURI = try XCTUnwrap(inputAudio["data"] as? String)
        XCTAssertTrue(dataURI.hasPrefix("data:audio/mp4;base64,"))

        // 2. Suffixed custom URL deduplication, empty vocabulary omits system message, array content extraction
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = "{\"choices\":[{\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"part1 \"},{\"type\":\"text\",\"text\":\"part2\"}]}}]}"
            return (resp, Data(json.utf8))
        }
        let cfg2 = VoiceASRRequestConfig(
            engine: .dashscope,
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions/",
            apiKey: "sk-dash-1111",
            vocabulary: []
        )
        let out2 = try await provider.transcribe(audioURL: tempAudioURL, config: cfg2)
        XCTAssertEqual(out2, "part1 part2")

        let (req2, body2) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        XCTAssertEqual(req2.url?.absoluteString, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")
        let payload2 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body2)) as? [String: Any])
        let messages2 = try XCTUnwrap(payload2["messages"] as? [[String: Any]])
        XCTAssertEqual(messages2.count, 1)
        XCTAssertEqual(messages2[0]["role"] as? String, "user")
    }

    // MARK: - Volcengine Doubao Flash Provider Contract

    func testDoubaoFlashProviderContractAndStrictSuccessCode() async throws {
        let provider = DoubaoFlashASRProvider(session: mockSession)

        // 1. Success with 20000000, enable_ddc = true, vocabulary present
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["X-Api-Status-Code": "20000000"]
            )!
            return (resp, Data("{\"result\":{\"text\":\"doubao text\"}}".utf8))
        }
        let cfg1 = VoiceASRRequestConfig(
            engine: .doubao,
            apiKey: "db-key-2222",
            enableDDC: true,
            vocabulary: ["Nonlocal", "SwiftUI"]
        )
        let out1 = try await provider.transcribe(audioURL: tempAudioURL, config: cfg1)
        XCTAssertEqual(out1, "doubao text")

        let (req1, body1) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        XCTAssertEqual(req1.url?.absoluteString, "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")
        XCTAssertEqual(req1.httpMethod, "POST")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "X-Api-Key"), "db-key-2222")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "X-Api-Resource-Id"), "volc.bigasr.auc_turbo")
        XCTAssertNotNil(UUID(uuidString: req1.value(forHTTPHeaderField: "X-Api-Request-Id") ?? ""))
        XCTAssertEqual(req1.value(forHTTPHeaderField: "X-Api-Sequence"), "-1")

        let payload1 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body1)) as? [String: Any])
        let audioObj = try XCTUnwrap(payload1["audio"] as? [String: Any])
        let rawB64 = try XCTUnwrap(audioObj["data"] as? String)
        XCTAssertFalse(rawB64.hasPrefix("data:"), "Doubao audio.data must be raw Base64 without data: prefix")
        XCTAssertEqual(audioObj["format"] as? String, "m4a")

        let reqObj1 = try XCTUnwrap(payload1["request"] as? [String: Any])
        XCTAssertEqual(reqObj1["enable_itn"] as? Bool, true)
        XCTAssertEqual(reqObj1["enable_ddc"] as? Bool, true)
        let corpus1 = try XCTUnwrap(reqObj1["corpus"] as? [String: Any])
        let contextStr = try XCTUnwrap(corpus1["context"] as? String)
        XCTAssertTrue(contextStr.contains("Nonlocal"))

        // 2. enable_ddc = false and empty vocabulary omits corpus
        let cfg2 = VoiceASRRequestConfig(
            engine: .doubao,
            apiKey: "db-key-2222",
            enableDDC: false,
            vocabulary: []
        )
        _ = try await provider.transcribe(audioURL: tempAudioURL, config: cfg2)
        let (_, body2) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
        let payload2 = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body2)) as? [String: Any])
        let reqObj2 = try XCTUnwrap(payload2["request"] as? [String: Any])
        XCTAssertEqual(reqObj2["enable_ddc"] as? Bool, false)
        XCTAssertNil(reqObj2["corpus"])

        // 3. Non-20000000 status codes MUST throw error (never return empty success)
        for badCode in ["20000003", "45000001"] {
            MockVoiceURLProtocol.handler = { req, _ in
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["X-Api-Status-Code": badCode]
                )!
                return (resp, Data("{\"result\":{\"text\":\"\"}}".utf8))
            }
            do {
                _ = try await provider.transcribe(audioURL: tempAudioURL, config: cfg1)
                XCTFail("Expected Doubao status \(badCode) to fail")
            } catch let error as VoiceASRError {
                if case .providerStatus(let code, _) = error {
                    XCTAssertEqual(code, badCode)
                } else {
                    XCTFail("Unexpected error type for \(badCode): \(error)")
                }
            }
        }
    }

    // MARK: - Apple Native Speech Provider Locale Mapping, Fallback & On-Device Branching

    func testAppleSpeechProvider8LanguageMappingFallbackAndOnDeviceBranch() async throws {
        let expectedMappings: [(String, String)] = [
            ("zh-Hans", "zh-CN"),
            ("zh-Hant", "zh-TW"),
            ("en", "en-US"),
            ("ko", "ko-KR"),
            ("ru", "ru-RU"),
            ("es", "es-ES"),
            ("fr", "fr-FR"),
            ("de", "de-DE"),
        ]

        // ja normalizes to en via AppLocalization
        XCTAssertEqual(AppLocalization.resolveLanguageCode(preferredLocalizations: ["ja-JP"]), "en")
        XCTAssertEqual(AppleSpeechASRProvider.mapLocaleIdentifier(for: "en"), "en-US")

        for (appCode, expectedLocaleId) in expectedMappings {
            var createdRecognizer: MockSpeechRecognizerInstance?
            let client = MockSpeechClient { locale in
                let instance = MockSpeechRecognizerInstance(locale: locale, isAvailable: true, supportsOnDevice: true)
                instance.behavior = { _, _, _, completion in
                    completion(.success("ok-\(locale.identifier)"))
                }
                createdRecognizer = instance
                return instance
            }
            let provider = AppleSpeechASRProvider(client: client)
            let cfg = VoiceASRRequestConfig(
                engine: .apple,
                vocabulary: ["Nonlocal"],
                languageCode: appCode
            )
            let result = try await provider.transcribe(audioURL: tempAudioURL, config: cfg)
            XCTAssertEqual(client.requestedLocales.first?.identifier, expectedLocaleId)
            XCTAssertEqual(result, "ok-\(expectedLocaleId)")
            XCTAssertEqual(createdRecognizer?.lastRequiresOnDevice, true)
            XCTAssertEqual(createdRecognizer?.lastContextualStrings, ["Nonlocal"])
        }

        // Unknown language code, nil recognizer, OR unavailable recognizer (isAvailable == false) falls back to fallbackLocale (Locale.current)
        let fallbackLocale = Locale(identifier: "fr-CA")
        var lastFallbackRecognizer: MockSpeechRecognizerInstance?
        let fallbackClient = MockSpeechClient { locale in
            if locale.identifier == "zh-CN" {
                return nil
            }
            if locale.identifier == "ko-KR" {
                return MockSpeechRecognizerInstance(locale: locale, isAvailable: false, supportsOnDevice: true)
            }
            let instance = MockSpeechRecognizerInstance(locale: locale, isAvailable: true, supportsOnDevice: false)
            instance.behavior = { _, _, _, completion in
                completion(.success("fallback-ok"))
            }
            lastFallbackRecognizer = instance
            return instance
        }
        fallbackClient.fallbackLocale = fallbackLocale
        let fallbackProvider = AppleSpeechASRProvider(client: fallbackClient)

        let resUnknown = try await fallbackProvider.transcribe(
            audioURL: tempAudioURL,
            config: VoiceASRRequestConfig(engine: .apple, vocabulary: [], languageCode: "xx-UNKNOWN")
        )
        XCTAssertEqual(resUnknown, "fallback-ok")
        XCTAssertEqual(fallbackClient.requestedLocales.last, fallbackLocale)
        XCTAssertEqual(lastFallbackRecognizer?.lastRequiresOnDevice, false, "supportsOnDeviceRecognition == false must pass requiresOnDeviceRecognition == false")
        XCTAssertEqual(lastFallbackRecognizer?.lastContextualStrings, [], "Empty vocabulary must not inject contextualStrings")

        let resNilMapped = try await fallbackProvider.transcribe(
            audioURL: tempAudioURL,
            config: VoiceASRRequestConfig(engine: .apple, vocabulary: [], languageCode: "zh-Hans")
        )
        XCTAssertEqual(resNilMapped, "fallback-ok")
        XCTAssertEqual(fallbackClient.requestedLocales.suffix(2), [Locale(identifier: "zh-CN"), fallbackLocale])
        XCTAssertEqual(lastFallbackRecognizer?.lastRequiresOnDevice, false)
        XCTAssertEqual(lastFallbackRecognizer?.lastContextualStrings, [])
        XCTAssertFalse(fallbackProvider.supportsOnDeviceRecognition(for: "zh-Hans"))

        // Non-nil recognizer with isAvailable == false must ALSO fall back to fallbackLocale
        lastFallbackRecognizer = nil
        let resUnavailable = try await fallbackProvider.transcribe(
            audioURL: tempAudioURL,
            config: VoiceASRRequestConfig(engine: .apple, vocabulary: [], languageCode: "ko")
        )
        XCTAssertEqual(resUnavailable, "fallback-ok")
        XCTAssertEqual(fallbackClient.requestedLocales.suffix(2), [Locale(identifier: "ko-KR"), fallbackLocale])
        XCTAssertEqual(lastFallbackRecognizer?.lastRequiresOnDevice, false)
        XCTAssertEqual(lastFallbackRecognizer?.lastContextualStrings, [])
        XCTAssertFalse(fallbackProvider.supportsOnDeviceRecognition(for: "ko"))

        // Recognition error propagates without swallowing
        let errorClient = MockSpeechClient { locale in
            let instance = MockSpeechRecognizerInstance(locale: locale, isAvailable: true, supportsOnDevice: false)
            instance.behavior = { _, _, _, completion in
                completion(.failure(NSError(domain: "SpeechTest", code: 203, userInfo: [NSLocalizedDescriptionKey: "No speech detected"])))
            }
            return instance
        }
        let errorProvider = AppleSpeechASRProvider(client: errorClient)
        do {
            _ = try await errorProvider.transcribe(
                audioURL: tempAudioURL,
                config: VoiceASRRequestConfig(engine: .apple, languageCode: "en")
            )
            XCTFail("Expected Apple Speech recognition error to propagate")
        } catch let error as VoiceASRError {
            if case .speechRecognitionFailed(let msg) = error {
                XCTAssertTrue(msg.contains("No speech detected"))
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    // MARK: - Uniform 30s Timeout Across All 4 Providers

    func testUniform30SecondTimeoutAcrossAllFourProviders() async throws {
        // 3 Network providers: timeoutInterval == 30.0 and URLError.timedOut maps to .timeout
        MockVoiceURLProtocol.handler = { _, _ in
            throw URLError(.timedOut)
        }
        let networkCases: [(VoiceASRProviding, VoiceASRRequestConfig)] = [
            (OpenAICompatibleASRProvider(session: mockSession), VoiceASRRequestConfig(engine: .openai, apiKey: "sk-1111")),
            (DashScopeASRProvider(session: mockSession), VoiceASRRequestConfig(engine: .dashscope, apiKey: "sk-2222")),
            (DoubaoFlashASRProvider(session: mockSession), VoiceASRRequestConfig(engine: .doubao, apiKey: "sk-3333")),
        ]
        for (provider, cfg) in networkCases {
            do {
                _ = try await provider.transcribe(audioURL: tempAudioURL, config: cfg)
                XCTFail("Expected timeout error for \(cfg.engine)")
            } catch let error as VoiceASRError {
                XCTAssertEqual(error, .timeout)
            }
            let (req, _) = try XCTUnwrap(MockVoiceURLProtocol.capturedRequests.last)
            XCTAssertEqual(req.timeoutInterval, 30.0, accuracy: 0.001)
        }

        // Apple Speech provider: 30s timeout triggers task cancellation and throws .timeout
        var scheduledTimeoutSeconds: TimeInterval?
        var recognizerRef: MockSpeechRecognizerInstance?
        let hangingClient = MockSpeechClient { locale in
            let inst = MockSpeechRecognizerInstance(locale: locale, isAvailable: true, supportsOnDevice: true)
            inst.behavior = { _, _, _, _ in
                // Never completes -> forces timeout
            }
            recognizerRef = inst
            return inst
        }
        let appleProvider = AppleSpeechASRProvider(client: hangingClient) { seconds, onTimeout in
            scheduledTimeoutSeconds = seconds
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
                onTimeout()
            }
            return {}
        }
        do {
            _ = try await appleProvider.transcribe(
                audioURL: tempAudioURL,
                config: VoiceASRRequestConfig(engine: .apple, languageCode: "en")
            )
            XCTFail("Expected Apple Speech timeout")
        } catch let error as VoiceASRError {
            XCTAssertEqual(error, .timeout)
        }
        XCTAssertEqual(scheduledTimeoutSeconds ?? 0, 30.0, accuracy: 0.001)
        XCTAssertEqual(recognizerRef?.lastTaskHandle?.cancelled, true)
    }

    // MARK: - Custom Vocabulary Parser & Empty Default

    func testCustomVocabularyParserFourDelimitersAndEmptyDefault() {
        let parsed = VoiceVocabularyParser.parse(" SwiftUI, Nonlocal\u{FF0C}Keychain\u{3001}SwiftUI\n\nWebSocket , ")
        XCTAssertEqual(parsed, ["SwiftUI", "Nonlocal", "Keychain", "WebSocket"])

        let suite = "com.nonlocal.tests.vocab.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = VoiceInputPreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.customVocabulary, "")
    }

    // MARK: - Connection Test Silent M4A Fixture, Positive/Negative Predicates & Redaction

    @MainActor
    func testConnectionTestSilentFixtureValidationAndRedaction() async throws {
        final class CountingPermissionAuthorizer: VoicePermissionAuthorizing {
            var micRequestCount = 0
            var speechRequestCount = 0
            func microphoneStatus() -> VoicePermissionStatus { .undetermined }
            func speechRecognitionStatus() -> VoicePermissionStatus { .undetermined }
            func requestMicrophonePermission() async -> Bool {
                micRequestCount += 1
                return false
            }
            func requestSpeechRecognitionPermission() async -> Bool {
                speechRequestCount += 1
                return false
            }
        }

        // Verify embedded fixture contains valid ISO BMFF ftyp header
        let ftypBytes = Data("ftyp".utf8)
        XCTAssertFalse(VoiceSilentAudioFixture.m4aData.isEmpty)
        XCTAssertNotNil(VoiceSilentAudioFixture.m4aData.range(of: ftypBytes))

        let suite = "com.nonlocal.tests.conntest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let countingPerms = CountingPermissionAuthorizer()
        let router = VoiceASRProviderRouter(session: mockSession)
        let coord = VoiceInputCoordinator(
            defaults: defaults,
            keychainStore: InMemoryVoiceKeychainStore(),
            tempDirectoryURL: tempAudioURL.deletingLastPathComponent(),
            shouldSweepOrphansOnInit: false,
            providerFactory: { router },
            permissionAuthorizer: countingPerms,
            shouldObserveSystemNotifications: false
        )
        let tempKey = "sk-probe-7777"

        // 1. Positive valid 200 responses across 3 network engines (routed via VoiceInputCoordinator.testConnection)
        // OpenAI
        MockVoiceURLProtocol.handler = { req, body in
            let bodyData = try XCTUnwrap(body)
            XCTAssertNotNil(bodyData.range(of: ftypBytes), "OpenAI probe must upload valid ftyp M4A fixture")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"text\":\"\"}".utf8))
        }
        let openAIOk = await coord.testConnection(
            engine: .openai,
            baseURL: VoiceASREngine.openai.defaultBaseURL,
            model: VoiceASREngine.openai.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertTrue(openAIOk.succeeded)
        XCTAssertGreaterThanOrEqual(openAIOk.latencyMs ?? -1, 0)

        // DashScope
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{\"choices\":[{\"message\":{\"content\":\"\"}}]}".utf8))
        }
        let dashOk = await coord.testConnection(
            engine: .dashscope,
            baseURL: VoiceASREngine.dashscope.defaultBaseURL,
            model: VoiceASREngine.dashscope.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertTrue(dashOk.succeeded)
        XCTAssertGreaterThanOrEqual(dashOk.latencyMs ?? -1, 0)

        // Doubao
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["X-Api-Status-Code": "20000000"]
            )!
            return (resp, Data("{\"result\":{\"text\":\"\"}}".utf8))
        }
        let doubaoOk = await coord.testConnection(
            engine: .doubao,
            baseURL: VoiceASREngine.doubao.defaultBaseURL,
            model: "",
            resourceId: VoiceASREngine.doubao.defaultResourceId,
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertTrue(doubaoOk.succeeded)
        XCTAssertGreaterThanOrEqual(doubaoOk.latencyMs ?? -1, 0)

        // 2. Negative: HTTP 200 with HTML / malformed JSON on OpenAI & DashScope
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data("<html><body>Bad Gateway</body></html>".utf8))
        }
        let openAIBad200 = await coord.testConnection(
            engine: .openai,
            baseURL: VoiceASREngine.openai.defaultBaseURL,
            model: VoiceASREngine.openai.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertFalse(openAIBad200.succeeded)

        let dashBad200 = await coord.testConnection(
            engine: .dashscope,
            baseURL: VoiceASREngine.dashscope.defaultBaseURL,
            model: VoiceASREngine.dashscope.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertFalse(dashBad200.succeeded)

        // Doubao live-verified silence probe status code 20000003 on HTTP 200 succeeds in connection test
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["X-Api-Status-Code": "20000003", "X-Api-Message": "[Normal silence audio] no valid speech in audio"]
            )!
            return (resp, Data("{\"result\":{\"text\":\"\"}}".utf8))
        }
        let doubaoSilenceOk = await coord.testConnection(
            engine: .doubao,
            baseURL: VoiceASREngine.doubao.defaultBaseURL,
            model: "",
            resourceId: VoiceASREngine.doubao.defaultResourceId,
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertTrue(doubaoSilenceOk.succeeded)
        XCTAssertGreaterThanOrEqual(doubaoSilenceOk.latencyMs ?? -1, 0)

        // Negative: Doubao HTTP 200 with 45000001 / 45000030 / missing status header
        for header: [String: String]? in [
            ["X-Api-Status-Code": "45000001"],
            ["X-Api-Status-Code": "45000030"],
            nil,
        ] {
            MockVoiceURLProtocol.handler = { req, _ in
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: header)!
                return (resp, Data("{\"result\":{\"text\":\"\"}}".utf8))
            }
            let badDoubao = await coord.testConnection(
                engine: .doubao,
                baseURL: VoiceASREngine.doubao.defaultBaseURL,
                model: "",
                resourceId: VoiceASREngine.doubao.defaultResourceId,
                apiKey: tempKey,
                enableDDC: true
            )
            XCTAssertFalse(badDoubao.succeeded)
        }

        // 3. Local blocking for missing key & public http:// (zero network requests)
        MockVoiceURLProtocol.reset()
        let missingKeyRes = await coord.testConnection(
            engine: .dashscope,
            baseURL: VoiceASREngine.dashscope.defaultBaseURL,
            model: VoiceASREngine.dashscope.defaultModel,
            resourceId: "",
            apiKey: "",
            enableDDC: true
        )
        XCTAssertFalse(missingKeyRes.succeeded)
        XCTAssertTrue(MockVoiceURLProtocol.capturedRequests.isEmpty)

        let insecureHTTPRes = await coord.testConnection(
            engine: .openai,
            baseURL: "http://api.openai.com/v1",
            model: VoiceASREngine.openai.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertFalse(insecureHTTPRes.succeeded)
        XCTAssertTrue(MockVoiceURLProtocol.capturedRequests.isEmpty)

        // 4. 401 echoing unsaved temporary key must redact key in message
        MockVoiceURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data("Unauthorized: invalid key \(tempKey)".utf8))
        }
        let authFail = await coord.testConnection(
            engine: .dashscope,
            baseURL: VoiceASREngine.dashscope.defaultBaseURL,
            model: VoiceASREngine.dashscope.defaultModel,
            resourceId: "",
            apiKey: tempKey,
            enableDDC: true
        )
        XCTAssertFalse(authFail.succeeded)
        XCTAssertTrue(authFail.message.contains("[REDACTED]"))
        XCTAssertFalse(authFail.message.contains(tempKey))

        // 5. Connection testing MUST make zero microphone and zero speech recognition permission requests
        XCTAssertEqual(countingPerms.micRequestCount, 0, "Connection test must never request microphone permission")
        XCTAssertEqual(countingPerms.speechRequestCount, 0, "Connection test must never request speech permission")
    }
}
