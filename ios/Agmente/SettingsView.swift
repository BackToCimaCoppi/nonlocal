import SwiftUI

struct SettingsView: View {
    @Binding var devModeEnabled: Bool
    @ObservedObject var voiceCoordinator: VoiceInputCoordinator

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Label {
                                Text("Language")
                            } icon: {
                                Image(systemName: "globe")
                            }
                            Spacer()
                            Text(AppLocalization.effectiveLanguageAutonym)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("settings-language-button")
                }

                Section {
                    Toggle(isOn: $voiceCoordinator.isVoiceBarVisible) {
                        Label {
                            Text(AppLocalization.localized("Show Voice Input Bar"))
                        } icon: {
                            Image(systemName: "mic.fill")
                        }
                    }
                    .accessibilityIdentifier("settings-voice-visible-toggle")

                    NavigationLink {
                        VoiceSettingsView(coordinator: voiceCoordinator)
                    } label: {
                        HStack {
                            Label {
                                Text(AppLocalization.localized("Voice Transcription"))
                            } icon: {
                                Image(systemName: "waveform")
                            }
                            Spacer()
                            Text(voiceCoordinator.currentEngineShortName)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .accessibilityIdentifier("settings-voice-config-link")
                } header: {
                    Text(AppLocalization.localized("Voice Input"))
                } footer: {
                    Text(AppLocalization.localized("Show a full-width voice bar above the message editor. Supports hold-to-talk and tap-to-record; transcripts fill the draft without auto-sending."))
                }

                Section("Developer") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Developer mode", isOn: $devModeEnabled)
                            .accessibilityIdentifier("settings-dev-mode-toggle")
                        Text("Shows extra diagnostics like connection status on server cards.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

#Preview {
    SettingsView(
        devModeEnabled: .constant(true),
        voiceCoordinator: VoiceInputCoordinator(
            keychainStore: InMemoryVoiceKeychainStore(),
            shouldObserveSystemNotifications: false
        )
    )
}
