import Foundation

/// Stores non-secret voice input preferences in the injected UserDefaults under the `nonlocal.voice.` prefix.
/// Never stores ASR API keys.
public final class VoiceInputPreferencesStore {
    public enum Keys {
        public static let prefix = "nonlocal.voice."
        public static let isVoiceBarVisible = "nonlocal.voice.visible"
        public static let selectedEngine = "nonlocal.voice.engine"
        public static let dashscopeBaseURL = "nonlocal.voice.dashscope.baseURL"
        public static let dashscopeModel = "nonlocal.voice.dashscope.model"
        public static let doubaoBaseURL = "nonlocal.voice.doubao.baseURL"
        public static let doubaoResourceId = "nonlocal.voice.doubao.resourceId"
        public static let doubaoEnableDDC = "nonlocal.voice.doubao.enableDDC"
        public static let openaiBaseURL = "nonlocal.voice.openai.baseURL"
        public static let openaiModel = "nonlocal.voice.openai.model"
        public static let customVocabulary = "nonlocal.voice.customVocabulary"
    }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isVoiceBarVisible: Bool {
        get {
            if defaults.object(forKey: Keys.isVoiceBarVisible) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.isVoiceBarVisible)
        }
        set {
            defaults.set(newValue, forKey: Keys.isVoiceBarVisible)
        }
    }

    public var selectedEngine: VoiceASREngine {
        get {
            guard let raw = defaults.string(forKey: Keys.selectedEngine),
                  let engine = VoiceASREngine(rawValue: raw) else {
                return .apple
            }
            return engine
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.selectedEngine)
        }
    }

    public var dashscopeBaseURL: String {
        get {
            let stored = defaults.string(forKey: Keys.dashscopeBaseURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.dashscope.defaultBaseURL
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.dashscopeBaseURL)
        }
    }

    public var dashscopeModel: String {
        get {
            let stored = defaults.string(forKey: Keys.dashscopeModel)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.dashscope.defaultModel
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.dashscopeModel)
        }
    }

    public var doubaoBaseURL: String {
        get {
            let stored = defaults.string(forKey: Keys.doubaoBaseURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.doubao.defaultBaseURL
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.doubaoBaseURL)
        }
    }

    public var doubaoResourceId: String {
        get {
            let stored = defaults.string(forKey: Keys.doubaoResourceId)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.doubao.defaultResourceId
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.doubaoResourceId)
        }
    }

    public var doubaoEnableDDC: Bool {
        get {
            if defaults.object(forKey: Keys.doubaoEnableDDC) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.doubaoEnableDDC)
        }
        set {
            defaults.set(newValue, forKey: Keys.doubaoEnableDDC)
        }
    }

    public var openaiBaseURL: String {
        get {
            let stored = defaults.string(forKey: Keys.openaiBaseURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.openai.defaultBaseURL
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.openaiBaseURL)
        }
    }

    public var openaiModel: String {
        get {
            let stored = defaults.string(forKey: Keys.openaiModel)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (stored?.isEmpty == false) ? stored! : VoiceASREngine.openai.defaultModel
        }
        set {
            defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.openaiModel)
        }
    }

    public var customVocabulary: String {
        get {
            defaults.string(forKey: Keys.customVocabulary) ?? ""
        }
        set {
            defaults.set(newValue, forKey: Keys.customVocabulary)
        }
    }

    public func baseURL(for engine: VoiceASREngine) -> String {
        switch engine {
        case .apple:
            return ""
        case .dashscope:
            return dashscopeBaseURL
        case .doubao:
            return doubaoBaseURL
        case .openai:
            return openaiBaseURL
        }
    }

    public func setBaseURL(_ value: String, for engine: VoiceASREngine) {
        switch engine {
        case .apple:
            break
        case .dashscope:
            dashscopeBaseURL = value
        case .doubao:
            doubaoBaseURL = value
        case .openai:
            openaiBaseURL = value
        }
    }

    public func model(for engine: VoiceASREngine) -> String {
        switch engine {
        case .apple, .doubao:
            return ""
        case .dashscope:
            return dashscopeModel
        case .openai:
            return openaiModel
        }
    }

    public func setModel(_ value: String, for engine: VoiceASREngine) {
        switch engine {
        case .apple, .doubao:
            break
        case .dashscope:
            dashscopeModel = value
        case .openai:
            openaiModel = value
        }
    }

    public func requestConfig(
        for engine: VoiceASREngine,
        apiKey: String?,
        languageCode: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) -> VoiceASRRequestConfig {
        VoiceASRRequestConfig(
            engine: engine,
            baseURL: baseURL(for: engine),
            model: model(for: engine),
            resourceId: engine == .doubao ? doubaoResourceId : "",
            apiKey: apiKey,
            enableDDC: doubaoEnableDDC,
            vocabulary: VoiceVocabularyParser.parse(customVocabulary),
            languageCode: languageCode,
            timeoutSeconds: timeoutSeconds
        )
    }
}
