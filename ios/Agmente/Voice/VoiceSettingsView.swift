import SwiftUI
import UIKit

private struct VoiceVocabularyTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let accessibilityIdentifier: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.backgroundColor = .clear
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.accessibilityIdentifier = accessibilityIdentifier
        textView.isEditable = true
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.text = text

        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = UIFont.preferredFont(forTextStyle: .body)
        placeholderLabel.textColor = .tertiaryLabel
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isHidden = !text.isEmpty
        textView.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 6),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
        ])
        context.coordinator.placeholderLabel = placeholderLabel
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        context.coordinator.placeholderLabel?.isHidden = !text.isEmpty
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var text: String
        weak var placeholderLabel: UILabel?

        init(text: Binding<String>) {
            _text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text = textView.text ?? ""
            placeholderLabel?.isHidden = !text.isEmpty
        }
    }
}

struct VoiceSettingsView: View {
    @ObservedObject var coordinator: VoiceInputCoordinator

    @State private var baseURLDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var resourceIdDraft: String = ""
    @State private var apiKeyDraft: String = ""
    @State private var isAPIKeyVisible: Bool = false
    @State private var enableDDCDraft: Bool = true
    @State private var customVocabularyDraft: String = ""
    @State private var keychainErrorMessage: String?
    @State private var isTestingConnection: Bool = false
    @State private var connectionTestResult: VoiceConnectionTestResult?
    @State private var connectionTestTask: Task<Void, Never>?

    private var selectedEngine: VoiceASREngine {
        coordinator.selectedEngine
    }

    var body: some View {
        Form {
            engineSection

            if selectedEngine.isNetworkEngine {
                credentialsSection
                testConnectionSection
            }

            vocabularySection
        }
        .navigationTitle(AppLocalization.localized("Voice Transcription"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            loadDraftsForEngine(selectedEngine)
            customVocabularyDraft = coordinator.preferences.customVocabulary
        }
        .onChange(of: coordinator.selectedEngine) { _, newEngine in
            connectionTestTask?.cancel()
            connectionTestTask = nil
            isTestingConnection = false
            connectionTestResult = nil
            isAPIKeyVisible = false
            keychainErrorMessage = nil
            loadDraftsForEngine(newEngine)
        }
        .onDisappear {
            connectionTestTask?.cancel()
            connectionTestTask = nil
        }
    }

    // MARK: - Section 1: Engine Selection

    private var engineSection: some View {
        Section {
            ForEach(VoiceASREngine.allCases) { engine in
                Button {
                    coordinator.selectedEngine = engine
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(engine.localizedTitle)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(engine.localizedSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selectedEngine == engine {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(engine.accessibilityIdentifier)
            }
        } header: {
            Text(AppLocalization.localized("Transcription Engine"))
        } footer: {
            Text(engineFooterText)
        }
    }

    private var engineFooterText: String {
        switch selectedEngine {
        case .apple:
            return AppLocalization.localized(
                "Uses Apple Speech with on-demand permissions. On-device recognition supports up to 3 minutes; cloud fallback is capped at 1 minute."
            )
        case .dashscope:
            return AppLocalization.localized(
                "Connects directly from iOS to Alibaba DashScope Chat Audio with automatic text normalization."
            )
        case .doubao:
            return AppLocalization.localized(
                "Connects directly from iOS to Volcengine Doubao Flash ASR with optional disfluency cleanup."
            )
        case .openai:
            return AppLocalization.localized(
                "Connects directly from iOS to any OpenAI-compatible audio transcription endpoint. API key may be left blank for local LAN endpoints."
            )
        }
    }

    // MARK: - Section 2: Endpoint & Credentials

    private var credentialsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(AppLocalization.localized("Endpoint URL"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(selectedEngine.defaultBaseURL, text: $baseURLDraft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .accessibilityIdentifier("voice-base-url-field")
                    .onChange(of: baseURLDraft) { _, newValue in
                        coordinator.preferences.setBaseURL(newValue, for: selectedEngine)
                    }
            }

            if selectedEngine == .dashscope || selectedEngine == .openai {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLocalization.localized("Model Name"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(selectedEngine.defaultModel, text: $modelDraft)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .accessibilityIdentifier("voice-model-field")
                        .onChange(of: modelDraft) { _, newValue in
                            coordinator.preferences.setModel(newValue, for: selectedEngine)
                        }
                }
            }

            if selectedEngine == .doubao {
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppLocalization.localized("Resource ID"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(selectedEngine.defaultResourceId, text: $resourceIdDraft)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .accessibilityIdentifier("voice-resource-id-field")
                        .onChange(of: resourceIdDraft) { _, newValue in
                            coordinator.preferences.doubaoResourceId = newValue
                        }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(selectedEngine == .openai
                         ? AppLocalization.localized("API Key (Optional on LAN)")
                         : AppLocalization.localized("API Key"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Keychain")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }
                HStack(spacing: 8) {
                    if isAPIKeyVisible {
                        TextField(AppLocalization.localized("Enter API key"), text: $apiKeyDraft)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("voice-api-key-field")
                    } else {
                        SecureField(AppLocalization.localized("Enter API key"), text: $apiKeyDraft)
                            .textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("voice-api-key-field")
                    }

                    Button {
                        isAPIKeyVisible.toggle()
                    } label: {
                        Image(systemName: isAPIKeyVisible ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("voice-api-key-toggle")
                    .accessibilityLabel(
                        isAPIKeyVisible
                            ? AppLocalization.localized("Hide API key")
                            : AppLocalization.localized("Show API key")
                    )
                }
                .onChange(of: apiKeyDraft) { _, newValue in
                    saveAPIKeyDraft(newValue, for: selectedEngine)
                }

                if let keychainErrorMessage {
                    Text(keychainErrorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if selectedEngine == .doubao {
                Toggle(
                    AppLocalization.localized("Remove spoken fillers (enable_ddc)"),
                    isOn: $enableDDCDraft
                )
                .accessibilityIdentifier("voice-doubao-ddc-toggle")
                .onChange(of: enableDDCDraft) { _, newValue in
                    coordinator.preferences.doubaoEnableDDC = newValue
                }
            }
        } header: {
            Text(AppLocalization.localized("Endpoint & Credentials"))
        } footer: {
            Text(AppLocalization.localized("API keys are stored only in device-local iOS Keychain and are never logged or synced to iCloud."))
        }
    }

    // MARK: - Section 2.5: Connection Test

    private var testConnectionSection: some View {
        Section {
            Button {
                runConnectionTest()
            } label: {
                HStack {
                    Spacer()
                    if isTestingConnection {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.trailing, 6)
                    }
                    Text(AppLocalization.localized("Test Connection"))
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(isTestingConnection)
            .accessibilityIdentifier("voice-test-connection-button")

            if let result = connectionTestResult {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result.succeeded ? .green : .red)
                    Text(result.message)
                        .font(.footnote)
                        .foregroundStyle(result.succeeded ? .green : .red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("voice-test-connection-result")
            }
        }
    }

    // MARK: - Section 3: Custom Vocabulary

    private var vocabularySection: some View {
        Section {
            VoiceVocabularyTextView(
                text: $customVocabularyDraft,
                placeholder: "Nonlocal, SwiftUI, Keychain, WebSocket",
                accessibilityIdentifier: "voice-custom-vocab-editor"
            )
            .frame(minHeight: 88)
            .onChange(of: customVocabularyDraft) { _, newValue in
                coordinator.preferences.customVocabulary = newValue
            }
        } header: {
            Text(AppLocalization.localized("Custom Vocabulary (Optional)"))
        } footer: {
            Text(AppLocalization.localized("Shared across all sessions and empty by default. Separate terms with commas or newlines to improve technical word recognition."))
        }
    }

    // MARK: - Helpers

    private func loadDraftsForEngine(_ engine: VoiceASREngine) {
        baseURLDraft = coordinator.preferences.baseURL(for: engine)
        modelDraft = coordinator.preferences.model(for: engine)
        resourceIdDraft = coordinator.preferences.doubaoResourceId
        enableDDCDraft = coordinator.preferences.doubaoEnableDDC
        if engine.isNetworkEngine {
            do {
                apiKeyDraft = try coordinator.keychainStore.readKey(for: engine) ?? ""
            } catch {
                apiKeyDraft = ""
                keychainErrorMessage = error.localizedDescription
            }
        } else {
            apiKeyDraft = ""
        }
    }

    private func saveAPIKeyDraft(_ value: String, for engine: VoiceASREngine) {
        guard engine.isNetworkEngine else { return }
        do {
            try coordinator.keychainStore.saveKey(value, for: engine)
            keychainErrorMessage = nil
        } catch {
            keychainErrorMessage = error.localizedDescription
        }
    }

    private func runConnectionTest() {
        connectionTestTask?.cancel()
        isTestingConnection = true
        let engine = selectedEngine
        let base = baseURLDraft
        let model = modelDraft
        let resourceId = resourceIdDraft
        let key = apiKeyDraft
        let ddc = enableDDCDraft

        connectionTestTask = Task { @MainActor in
            let result = await coordinator.testConnection(
                engine: engine,
                baseURL: base,
                model: model,
                resourceId: resourceId,
                apiKey: key,
                enableDDC: ddc
            )
            guard !Task.isCancelled else { return }
            connectionTestResult = result
            isTestingConnection = false
        }
    }
}
