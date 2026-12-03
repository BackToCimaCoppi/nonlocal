import Foundation

public enum VoiceASREngine: String, CaseIterable, Identifiable, Codable, Sendable {
    case apple
    case dashscope
    case doubao
    case openai

    public var id: String { rawValue }

    public var isNetworkEngine: Bool {
        self != .apple
    }

    public var keychainAccount: String? {
        switch self {
        case .apple:
            return nil
        case .dashscope:
            return "dashscope"
        case .doubao:
            return "doubao"
        case .openai:
            return "openai"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .apple:
            return ""
        case .dashscope:
            return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .doubao:
            return "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"
        case .openai:
            return "https://api.openai.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .apple:
            return ""
        case .dashscope:
            return "qwen3-asr-flash"
        case .doubao:
            return ""
        case .openai:
            return "gpt-4o-transcribe"
        }
    }

    public var defaultResourceId: String {
        switch self {
        case .doubao:
            return "volc.bigasr.auc_turbo"
        case .apple, .dashscope, .openai:
            return ""
        }
    }

    public var accessibilityIdentifier: String {
        "voice-engine-\(rawValue)"
    }

    public var localizedShortName: String {
        switch self {
        case .apple:
            return AppLocalization.localized("Apple Speech")
        case .dashscope:
            return AppLocalization.localized("Alibaba DashScope")
        case .doubao:
            return AppLocalization.localized("Volcengine Doubao Flash")
        case .openai:
            return AppLocalization.localized("OpenAI-Compatible")
        }
    }

    public var localizedTitle: String {
        switch self {
        case .apple:
            return AppLocalization.localized("Apple Native Speech")
        case .dashscope:
            return AppLocalization.localized("Alibaba DashScope (Chat Audio)")
        case .doubao:
            return AppLocalization.localized("Volcengine Doubao Flash")
        case .openai:
            return AppLocalization.localized("OpenAI-Compatible")
        }
    }

    public var localizedSubtitle: String {
        switch self {
        case .apple:
            return AppLocalization.localized("Free, zero-config, on-device fallback")
        case .dashscope:
            return AppLocalization.localized("Default qwen3-asr-flash, direct low-cost API")
        case .doubao:
            return AppLocalization.localized("Default Seed-ASR 2.0, native filler cleanup")
        case .openai:
            return AppLocalization.localized("Compatible with GPT-4o, Groq, relays, and LAN MLX")
        }
    }
}

public struct VoiceSessionTarget: Hashable, Sendable {
    public let serverId: UUID
    public let sessionId: String

    public init(serverId: UUID, sessionId: String) {
        self.serverId = serverId
        self.sessionId = sessionId
    }
}

public enum VoiceBarState: Equatable, Sendable {
    case idle
    case arming
    case hold
    case holdCancel
    case locked
    case transcribing
    case error(message: String, durationSeconds: TimeInterval, audioURL: URL)
    case interrupted(durationSeconds: TimeInterval, audioURL: URL)
    case missingKey
    case invalidConfig(message: String)

    public var accessibilityValue: String {
        switch self {
        case .idle, .arming:
            return "idle"
        case .hold:
            return "hold"
        case .holdCancel:
            return "hold-cancel"
        case .locked:
            return "locked"
        case .transcribing:
            return "transcribing"
        case .error:
            return "error"
        case .interrupted:
            return "interrupted"
        case .missingKey:
            return "missing-key"
        case .invalidConfig:
            return "invalid-config"
        }
    }

    public var isActiveRecording: Bool {
        switch self {
        case .arming, .hold, .holdCancel, .locked:
            return true
        case .idle, .transcribing, .error, .interrupted, .missingKey, .invalidConfig:
            return false
        }
    }

    public var retainedAudioURL: URL? {
        switch self {
        case .error(_, _, let url), .interrupted(_, let url):
            return url
        default:
            return nil
        }
    }
}

public struct VoiceASRRequestConfig: Equatable, Sendable {
    public var engine: VoiceASREngine
    public var baseURL: String
    public var model: String
    public var resourceId: String
    public var apiKey: String?
    public var enableDDC: Bool
    public var vocabulary: [String]
    public var languageCode: String?
    public var timeoutSeconds: TimeInterval

    public init(
        engine: VoiceASREngine,
        baseURL: String? = nil,
        model: String? = nil,
        resourceId: String? = nil,
        apiKey: String? = nil,
        enableDDC: Bool = true,
        vocabulary: [String] = [],
        languageCode: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) {
        self.engine = engine
        self.baseURL = baseURL ?? engine.defaultBaseURL
        self.model = model ?? engine.defaultModel
        self.resourceId = resourceId ?? engine.defaultResourceId
        self.apiKey = apiKey
        self.enableDDC = enableDDC
        self.vocabulary = vocabulary
        self.languageCode = languageCode
        self.timeoutSeconds = timeoutSeconds
    }
}

public enum VoiceASRError: Error, Equatable, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case insecurePublicEndpoint
    case missingAPIKey
    case timeout
    case network(String)
    case httpStatus(Int, String)
    case providerStatus(String, String)
    case invalidResponse(String)
    case speechRecognitionFailed(String)
    case audioFileUnavailable
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let detail):
            return detail.isEmpty ? AppLocalization.localized("Invalid ASR endpoint URL.") : detail
        case .insecurePublicEndpoint:
            return AppLocalization.localized("Public ASR endpoints must use HTTPS.")
        case .missingAPIKey:
            return AppLocalization.localized("API key is required for the selected engine.")
        case .timeout:
            return AppLocalization.localized("Transcription timed out. Audio was preserved.")
        case .network(let detail):
            return detail
        case .httpStatus(let code, let detail):
            return detail.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(detail)"
        case .providerStatus(let code, let detail):
            return detail.isEmpty ? "ASR status \(code)" : "ASR status \(code): \(detail)"
        case .invalidResponse(let detail):
            return detail.isEmpty ? AppLocalization.localized("Invalid response from ASR service.") : detail
        case .speechRecognitionFailed(let detail):
            return detail.isEmpty ? AppLocalization.localized("Speech recognition failed.") : detail
        case .audioFileUnavailable:
            return AppLocalization.localized("Recorded audio file is unavailable.")
        case .cancelled:
            return AppLocalization.localized("Transcription cancelled.")
        }
    }
}

public struct VoiceConnectionTestResult: Equatable, Sendable {
    public let succeeded: Bool
    public let latencyMs: Int?
    public let message: String

    public init(succeeded: Bool, latencyMs: Int? = nil, message: String) {
        self.succeeded = succeeded
        self.latencyMs = latencyMs
        self.message = message
    }
}
