import Foundation
import Speech

public protocol VoiceASRProviding: Sendable {
    func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String
    func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult
    func supportsOnDeviceRecognition(for languageCode: String?) -> Bool
}

public extension VoiceASRProviding {
    func supportsOnDeviceRecognition(for languageCode: String?) -> Bool {
        false
    }
}

public enum VoiceASRURLBuilder {
    public static func openAITranscriptionsURL(from rawBaseURL: String) throws -> (url: URL, isLocalOrLoopback: Bool) {
        let validated = try validateEndpoint(rawBaseURL)
        let cleaned = stripTrailingSlashes(validated.url.absoluteString)
        let targetString = cleaned.hasSuffix("/audio/transcriptions")
            ? cleaned
            : "\(cleaned)/audio/transcriptions"
        guard let targetURL = URL(string: targetString) else {
            throw VoiceASRError.invalidEndpoint("")
        }
        return (targetURL, validated.isLocalOrLoopback)
    }

    public static func dashScopeChatCompletionsURL(from rawBaseURL: String) throws -> (url: URL, isLocalOrLoopback: Bool) {
        let validated = try validateEndpoint(rawBaseURL)
        let cleaned = stripTrailingSlashes(validated.url.absoluteString)
        let targetString = cleaned.hasSuffix("/chat/completions")
            ? cleaned
            : "\(cleaned)/chat/completions"
        guard let targetURL = URL(string: targetString) else {
            throw VoiceASRError.invalidEndpoint("")
        }
        return (targetURL, validated.isLocalOrLoopback)
    }

    public static func doubaoRecognizeURL(from rawBaseURL: String) throws -> (url: URL, isLocalOrLoopback: Bool) {
        let validated = try validateEndpoint(rawBaseURL)
        return (validated.url, validated.isLocalOrLoopback)
    }

    private static func validateEndpoint(_ rawBaseURL: String) throws -> (url: URL, isLocalOrLoopback: Bool) {
        switch VoiceEndpointValidator.validate(rawBaseURL) {
        case .valid(let url, let isLocal):
            return (url, isLocal)
        case .insecurePublicHTTP:
            throw VoiceASRError.insecurePublicEndpoint
        case .invalidFormat:
            throw VoiceASRError.invalidEndpoint("")
        }
    }

    private static func stripTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

// MARK: - OpenAI-Compatible Provider

public final class OpenAICompatibleASRProvider: VoiceASRProviding, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        let effectiveBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.openai.defaultBaseURL
            : config.baseURL
        let (targetURL, isLocal) = try VoiceASRURLBuilder.openAITranscriptionsURL(from: effectiveBase)
        let trimmedKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !isLocal && trimmedKey.isEmpty {
            throw VoiceASRError.missingAPIKey
        }
        guard let audioData = try? Data(contentsOf: audioURL), !audioData.isEmpty else {
            throw VoiceASRError.audioFileUnavailable
        }

        let effectiveModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.openai.defaultModel
            : config.model.trimmingCharacters(in: .whitespacesAndNewlines)

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        func appendFormField(name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendFormField(name: "model", value: effectiveModel)
        appendFormField(name: "response_format", value: "json")
        if !config.vocabulary.isEmpty {
            appendFormField(name: "prompt", value: config.vocabulary.joined(separator: ", "))
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"recording.m4a\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let (data, httpResponse) = try await performRequest(request, session: session)
        guard httpResponse.statusCode == 200 else {
            let bodySnippet = String(data: data, encoding: .utf8) ?? ""
            throw VoiceASRError.httpStatus(httpResponse.statusCode, bodySnippet)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw VoiceASRError.invalidResponse("Expected JSON object containing 'text'")
        }
        return text
    }

    public func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        await VoiceConnectionTestHelper.run(
            provider: self,
            config: config,
            storedKeys: storedKeys
        )
    }
}

// MARK: - Alibaba DashScope Provider

public final class DashScopeASRProvider: VoiceASRProviding, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        let effectiveBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.dashscope.defaultBaseURL
            : config.baseURL
        let (targetURL, _) = try VoiceASRURLBuilder.dashScopeChatCompletionsURL(from: effectiveBase)
        let trimmedKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedKey.isEmpty else {
            throw VoiceASRError.missingAPIKey
        }
        guard let audioData = try? Data(contentsOf: audioURL), !audioData.isEmpty else {
            throw VoiceASRError.audioFileUnavailable
        }

        let effectiveModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.dashscope.defaultModel
            : config.model.trimmingCharacters(in: .whitespacesAndNewlines)

        let audioDataURI = "data:audio/mp4;base64,\(audioData.base64EncodedString())"
        var messages: [[String: Any]] = []
        if !config.vocabulary.isEmpty {
            let vocabList = config.vocabulary.joined(separator: ", ")
            messages.append([
                "role": "system",
                "content": [
                    [
                        "type": "text",
                        "text": "Domain vocabulary terms for accurate transcription: \(vocabList)",
                    ],
                ],
            ])
        }
        messages.append([
            "role": "user",
            "content": [
                [
                    "type": "input_audio",
                    "input_audio": [
                        "data": audioDataURI,
                    ],
                ],
            ],
        ])

        let payload: [String: Any] = [
            "model": effectiveModel,
            "messages": messages,
            "asr_options": [
                "enable_itn": true,
            ],
        ]

        let bodyData = try JSONSerialization.data(withJSONObject: payload, options: [])

        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = bodyData

        let (data, httpResponse) = try await performRequest(request, session: session)
        guard httpResponse.statusCode == 200 else {
            let bodySnippet = String(data: data, encoding: .utf8) ?? ""
            throw VoiceASRError.httpStatus(httpResponse.statusCode, bodySnippet)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] else {
            throw VoiceASRError.invalidResponse("Expected DashScope choices[0].message.content")
        }

        if let text = content as? String {
            return text
        }
        if let contentArray = content as? [[String: Any]] {
            let texts = contentArray.compactMap { part -> String? in
                if let text = part["text"] as? String {
                    return text
                }
                return nil
            }
            if contentArray.isEmpty || !texts.isEmpty {
                return texts.joined()
            }
        }
        throw VoiceASRError.invalidResponse("Unsupported DashScope content structure")
    }

    public func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        await VoiceConnectionTestHelper.run(
            provider: self,
            config: config,
            storedKeys: storedKeys
        )
    }
}

// MARK: - Volcengine Doubao Flash Provider

public final class DoubaoFlashASRProvider: VoiceASRProviding, @unchecked Sendable {
    public static let successStatusCode = "20000000"
    public static let silenceProbeStatusCode = "20000003"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        try await sendRequest(audioURL: audioURL, config: config, allowSilenceProbeStatus: false)
    }

    private func sendRequest(
        audioURL: URL,
        config: VoiceASRRequestConfig,
        allowSilenceProbeStatus: Bool
    ) async throws -> String {
        let effectiveBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.doubao.defaultBaseURL
            : config.baseURL
        let (targetURL, _) = try VoiceASRURLBuilder.doubaoRecognizeURL(from: effectiveBase)
        let trimmedKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedKey.isEmpty else {
            throw VoiceASRError.missingAPIKey
        }
        guard let audioData = try? Data(contentsOf: audioURL), !audioData.isEmpty else {
            throw VoiceASRError.audioFileUnavailable
        }

        let effectiveResourceId = config.resourceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceASREngine.doubao.defaultResourceId
            : config.resourceId.trimmingCharacters(in: .whitespacesAndNewlines)

        var requestObject: [String: Any] = [
            "model_name": "bigmodel",
            "enable_itn": true,
            "enable_punc": true,
            "enable_ddc": config.enableDDC,
        ]
        if !config.vocabulary.isEmpty {
            let hotwordsPayload: [String: Any] = [
                "hotwords": config.vocabulary.map { ["word": $0] },
            ]
            if let contextData = try? JSONSerialization.data(withJSONObject: hotwordsPayload, options: []),
               let contextString = String(data: contextData, encoding: .utf8) {
                requestObject["corpus"] = ["context": contextString]
            }
        }

        let payload: [String: Any] = [
            "user": ["uid": "nonlocal-ios"],
            "audio": [
                "data": audioData.base64EncodedString(),
                "format": "m4a",
            ],
            "request": requestObject,
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload, options: [])

        var request = URLRequest(url: targetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(trimmedKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(effectiveResourceId, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        request.httpBody = bodyData

        let (data, httpResponse) = try await performRequest(request, session: session)
        guard httpResponse.statusCode == 200 else {
            let bodySnippet = String(data: data, encoding: .utf8) ?? ""
            throw VoiceASRError.httpStatus(httpResponse.statusCode, bodySnippet)
        }

        let statusCode = httpResponse.value(forHTTPHeaderField: "X-Api-Status-Code")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let statusMessage = httpResponse.value(forHTTPHeaderField: "X-Api-Message")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let acceptedStatus = statusCode == Self.successStatusCode
            || (allowSilenceProbeStatus && statusCode == Self.silenceProbeStatusCode)
        guard acceptedStatus else {
            let codeLabel = statusCode.isEmpty ? "MISSING" : statusCode
            let detail = statusMessage.isEmpty ? (String(data: data, encoding: .utf8) ?? "") : statusMessage
            throw VoiceASRError.providerStatus(codeLabel, detail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resultObj = json["result"] as? [String: Any],
              let text = resultObj["text"] as? String else {
            throw VoiceASRError.invalidResponse("Expected Doubao result.text")
        }
        return text
    }

    public func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        await VoiceConnectionTestHelper.run(
            provider: self,
            config: config,
            storedKeys: storedKeys,
            probe: { url, cfg in
                try await self.sendRequest(audioURL: url, config: cfg, allowSilenceProbeStatus: true)
            }
        )
    }
}

// MARK: - Apple Native Speech Provider

public protocol VoiceSpeechRecognitionTaskHandle: AnyObject, Sendable {
    func cancel()
}

public protocol VoiceSpeechRecognizerInstance: AnyObject, Sendable {
    var locale: Locale { get }
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    func recognize(
        audioURL: URL,
        requiresOnDevice: Bool,
        contextualStrings: [String],
        completion: @escaping @Sendable (Result<String, Error>) -> Void
    ) -> VoiceSpeechRecognitionTaskHandle
}

public protocol VoiceSpeechRecognizerClient: Sendable {
    func makeRecognizer(for locale: Locale) -> VoiceSpeechRecognizerInstance?
    var fallbackLocale: Locale { get }
}

private final class SystemSpeechTaskHandle: VoiceSpeechRecognitionTaskHandle, @unchecked Sendable {
    private let task: SFSpeechRecognitionTask
    init(task: SFSpeechRecognitionTask) { self.task = task }
    func cancel() { task.cancel() }
}

private final class SystemSpeechRecognizerInstance: VoiceSpeechRecognizerInstance, @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
    }

    var locale: Locale { recognizer.locale }
    var isAvailable: Bool { recognizer.isAvailable }
    var supportsOnDeviceRecognition: Bool { recognizer.supportsOnDeviceRecognition }

    func recognize(
        audioURL: URL,
        requiresOnDevice: Bool,
        contextualStrings: [String],
        completion: @escaping @Sendable (Result<String, Error>) -> Void
    ) -> VoiceSpeechRecognitionTaskHandle {
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = requiresOnDevice
        if !contextualStrings.isEmpty {
            request.contextualStrings = contextualStrings
        }
        let lock = NSLock()
        var finished = false
        let task = recognizer.recognitionTask(with: request) { result, error in
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            if let error {
                finished = true
                completion(.failure(error))
                return
            }
            if let result, result.isFinal {
                finished = true
                completion(.success(result.bestTranscription.formattedString))
            }
        }
        return SystemSpeechTaskHandle(task: task)
    }
}

public final class SystemSpeechRecognizerClient: VoiceSpeechRecognizerClient, @unchecked Sendable {
    public init() {}

    public var fallbackLocale: Locale { Locale.current }

    public func makeRecognizer(for locale: Locale) -> VoiceSpeechRecognizerInstance? {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { return nil }
        return SystemSpeechRecognizerInstance(recognizer: recognizer)
    }
}

public final class AppleSpeechASRProvider: VoiceASRProviding, @unchecked Sendable {
    public typealias TimeoutScheduler = @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> @Sendable () -> Void

    private static let languageToLocaleMap: [String: String] = [
        "zh-Hans": "zh-CN",
        "zh-Hant": "zh-TW",
        "en": "en-US",
        "ko": "ko-KR",
        "ru": "ru-RU",
        "es": "es-ES",
        "fr": "fr-FR",
        "de": "de-DE",
    ]

    private let client: VoiceSpeechRecognizerClient
    private let timeoutScheduler: TimeoutScheduler

    public init(
        client: VoiceSpeechRecognizerClient = SystemSpeechRecognizerClient(),
        timeoutScheduler: @escaping TimeoutScheduler = AppleSpeechASRProvider.defaultTimeoutScheduler
    ) {
        self.client = client
        self.timeoutScheduler = timeoutScheduler
    }

    public static func defaultTimeoutScheduler(
        seconds: TimeInterval,
        onTimeout: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let task = Task {
            let nanos = UInt64(max(0, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            onTimeout()
        }
        return { task.cancel() }
    }

    public static func mapLocaleIdentifier(for appLanguageCode: String) -> String? {
        languageToLocaleMap[appLanguageCode]
    }

    public func resolveRecognizer(for languageCode: String?) -> VoiceSpeechRecognizerInstance? {
        let code = languageCode ?? AppLocalization.effectiveLanguageCode
        if let mappedId = Self.mapLocaleIdentifier(for: code) {
            let mappedLocale = Locale(identifier: mappedId)
            if let recognizer = client.makeRecognizer(for: mappedLocale), recognizer.isAvailable {
                return recognizer
            }
        }
        if let fallback = client.makeRecognizer(for: client.fallbackLocale), fallback.isAvailable {
            return fallback
        }
        return nil
    }

    public func supportsOnDeviceRecognition(for languageCode: String?) -> Bool {
        resolveRecognizer(for: languageCode)?.supportsOnDeviceRecognition ?? false
    }

    public func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        guard let recognizer = resolveRecognizer(for: config.languageCode) else {
            throw VoiceASRError.speechRecognitionFailed("Speech recognizer unavailable")
        }
        let requiresOnDevice = recognizer.supportsOnDeviceRecognition
        let contextualStrings = config.vocabulary

        final class RecognitionState: @unchecked Sendable {
            let lock = NSLock()
            var isCompleted = false
            var taskHandle: VoiceSpeechRecognitionTaskHandle?
            var cancelTimeout: (@Sendable () -> Void)?
        }

        let state = RecognitionState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finish: @Sendable (Result<String, Error>) -> Void = { result in
                    state.lock.lock()
                    guard !state.isCompleted else {
                        state.lock.unlock()
                        return
                    }
                    state.isCompleted = true
                    let cancelTimer = state.cancelTimeout
                    state.cancelTimeout = nil
                    state.lock.unlock()

                    cancelTimer?()
                    switch result {
                    case .success(let text):
                        continuation.resume(returning: text)
                    case .failure(let error):
                        if let asrError = error as? VoiceASRError {
                            continuation.resume(throwing: asrError)
                        } else {
                            continuation.resume(throwing: VoiceASRError.speechRecognitionFailed(error.localizedDescription))
                        }
                    }
                }

                let handle = recognizer.recognize(
                    audioURL: audioURL,
                    requiresOnDevice: requiresOnDevice,
                    contextualStrings: contextualStrings,
                    completion: finish
                )

                state.lock.lock()
                if state.isCompleted {
                    state.lock.unlock()
                    handle.cancel()
                    return
                }
                state.taskHandle = handle
                state.cancelTimeout = timeoutScheduler(config.timeoutSeconds) {
                    state.lock.lock()
                    let alreadyDone = state.isCompleted
                    let activeHandle = state.taskHandle
                    state.lock.unlock()
                    guard !alreadyDone else { return }
                    activeHandle?.cancel()
                    finish(.failure(VoiceASRError.timeout))
                }
                state.lock.unlock()
            }
        } onCancel: {
            state.lock.lock()
            let handle = state.taskHandle
            let cancelTimer = state.cancelTimeout
            state.cancelTimeout = nil
            state.lock.unlock()
            cancelTimer?()
            handle?.cancel()
        }
    }

    public func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        VoiceConnectionTestResult(succeeded: true, latencyMs: 0, message: AppLocalization.localized("Apple Speech Ready"))
    }
}

// MARK: - Provider Router & Connection Test Helper

public final class VoiceASRProviderRouter: VoiceASRProviding, @unchecked Sendable {
    private let openAI: VoiceASRProviding
    private let dashScope: VoiceASRProviding
    private let doubao: VoiceASRProviding
    private let apple: VoiceASRProviding

    public init(
        session: URLSession = .shared,
        speechClient: VoiceSpeechRecognizerClient = SystemSpeechRecognizerClient()
    ) {
        self.openAI = OpenAICompatibleASRProvider(session: session)
        self.dashScope = DashScopeASRProvider(session: session)
        self.doubao = DoubaoFlashASRProvider(session: session)
        self.apple = AppleSpeechASRProvider(client: speechClient)
    }

    public init(
        openAI: VoiceASRProviding,
        dashScope: VoiceASRProviding,
        doubao: VoiceASRProviding,
        apple: VoiceASRProviding
    ) {
        self.openAI = openAI
        self.dashScope = dashScope
        self.doubao = doubao
        self.apple = apple
    }

    private func provider(for engine: VoiceASREngine) -> VoiceASRProviding {
        switch engine {
        case .openai: return openAI
        case .dashscope: return dashScope
        case .doubao: return doubao
        case .apple: return apple
        }
    }

    public func supportsOnDeviceRecognition(for languageCode: String?) -> Bool {
        apple.supportsOnDeviceRecognition(for: languageCode)
    }

    public func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        try await provider(for: config.engine).transcribe(audioURL: audioURL, config: config)
    }

    public func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        await provider(for: config.engine).testConnection(config: config, storedKeys: storedKeys)
    }
}

public enum VoiceConnectionTestHelper {
    public static func run(
        provider: VoiceASRProviding,
        config: VoiceASRRequestConfig,
        storedKeys: [String],
        fileManager: FileManager = .default,
        probe: ((URL, VoiceASRRequestConfig) async throws -> String)? = nil
    ) async -> VoiceConnectionTestResult {
        let effectiveBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? config.engine.defaultBaseURL
            : config.baseURL

        // Local validation BEFORE creating fixture or touching network
        switch VoiceEndpointValidator.validate(effectiveBase) {
        case .invalidFormat:
            return VoiceConnectionTestResult(
                succeeded: false,
                latencyMs: nil,
                message: VoiceErrorRedactor.redact(
                    VoiceASRError.invalidEndpoint("").localizedDescription,
                    activeKey: config.apiKey,
                    storedKeys: storedKeys
                )
            )
        case .insecurePublicHTTP:
            return VoiceConnectionTestResult(
                succeeded: false,
                latencyMs: nil,
                message: VoiceErrorRedactor.redact(
                    VoiceASRError.insecurePublicEndpoint.localizedDescription,
                    activeKey: config.apiKey,
                    storedKeys: storedKeys
                )
            )
        case .valid(_, let isLocal):
            let trimmedKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let requiresKey = (config.engine == .dashscope || config.engine == .doubao) || !isLocal
            if requiresKey && trimmedKey.isEmpty {
                return VoiceConnectionTestResult(
                    succeeded: false,
                    latencyMs: nil,
                    message: VoiceASRError.missingAPIKey.localizedDescription
                )
            }
        }

        let probeURL = fileManager.temporaryDirectory
            .appendingPathComponent("nonlocal-voice-probe-\(UUID().uuidString).m4a")
        do {
            try VoiceSilentAudioFixture.m4aData.write(to: probeURL, options: .atomic)
        } catch {
            return VoiceConnectionTestResult(
                succeeded: false,
                latencyMs: nil,
                message: VoiceErrorRedactor.redact(
                    error.localizedDescription,
                    activeKey: config.apiKey,
                    storedKeys: storedKeys
                )
            )
        }
        defer {
            try? fileManager.removeItem(at: probeURL)
        }

        let start = Date()
        do {
            if let probe {
                _ = try await probe(probeURL, config)
            } else {
                _ = try await provider.transcribe(audioURL: probeURL, config: config)
            }
            let elapsedMs = max(0, Int(Date().timeIntervalSince(start) * 1000.0))
            return VoiceConnectionTestResult(
                succeeded: true,
                latencyMs: elapsedMs,
                message: String(format: AppLocalization.localized("Connected (%lld ms)"), elapsedMs)
            )
        } catch {
            let redacted = VoiceErrorRedactor.redact(
                error.localizedDescription,
                activeKey: config.apiKey,
                storedKeys: storedKeys
            )
            return VoiceConnectionTestResult(
                succeeded: false,
                latencyMs: nil,
                message: redacted
            )
        }
    }
}

private func performRequest(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
    do {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw VoiceASRError.invalidResponse("Non-HTTP response")
        }
        return (data, httpResponse)
    } catch let error as VoiceASRError {
        throw error
    } catch is CancellationError {
        throw VoiceASRError.cancelled
    } catch let urlError as URLError {
        if urlError.code == .timedOut {
            throw VoiceASRError.timeout
        }
        if urlError.code == .cancelled {
            throw VoiceASRError.cancelled
        }
        throw VoiceASRError.network(urlError.localizedDescription)
    } catch {
        throw VoiceASRError.network(error.localizedDescription)
    }
}
