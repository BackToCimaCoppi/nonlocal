# Nonlocal Unit Tests Guide

## Scope
Unit, Core Data migration, architecture audit, and multi-server state-machine tests for the Nonlocal iOS app layer (`ios/AgmenteTests/`).

## Test Layers
- **Architecture & localization static audits**: `StripCodexArchitectureAuditTests`, `LocalizationIntegrityTests`.
- **Single-bridge admission, lockout & modular components**: `BridgeAdmissionAndLockoutTests`, `QuotaUsageTests`, `ServerViewModelTests`, `ACPSessionViewModelTests`, `AgentViewModelTests`, `ViewModelSyncTests`.
- **Multi-server connection pool & cross-server isolation**: `MultiServerConnectionPoolTests`, `SessionIsolationTests`, `SessionPruneAndInfoTests`, `SessionDotsAndSortingTests`, `RemoteDirectoryPickerTests`, `RemoteFilePreviewTests`.
- **Core Data & persistence**: `CoreDataV3MigrationTests` (real on-disk `v1`/`v2` → `v3` SQLite migration + legacy defaults/artifact cleanup), `SessionStorageTests`, `ProjectStoreTests`.
- **Rendering & composer**: `ChatRenderingTests`, `ChatPathLinkTests`, `MermaidRenderingTests`, `MermaidRendererIntegrationTests`, `SlashCommandAutocompleteTests`, `ToolCallDiffLinesTests`, `DefaultModelPreferencesTests`, `MultiServerHomeProjectionTests`.
- **Voice input & ASR**: `VoiceSecurityAndKeychainTests`, `VoiceAudioLifecycleTests`, `VoiceASRProvidersTests`, `VoiceInputStateMachineTests`, `VoiceSessionLifecycleTests`, `VoiceDraftAndPermissionsTests`, `VoiceCoordinatorInjectionTests`, `VoiceComposerLayoutTests`.

## Test Design Rules
- Use single-track `AppViewModel` injection (`connectionManagerFactory:` or `defaultSlotServiceFactory:` + `validatorServiceFactory:`); prefer `defaultSlotServiceFactory:` with `shouldConnectOnStartup: true` and non-zero `selectedServerId` when testing real default connection-pool startup paths.
- Use isolated `UserDefaults(suiteName:)` and in-memory `SessionStorage.inMemory()` (or dedicated temp SQLite directories cleaned up in `tearDown` for Core Data disk migration tests).
- Avoid live network dependencies or touching active host ports (`127.0.0.1:8765`).
- Keep tests deterministic with virtual clocks (`QuotaUsageClock`), injectable delays (`PassiveStreamingSettleDelays`), and scripted `WebSocketConnection` doubles.

## Voice Input Unit & Security Audits
- **Keychain & storage security (`VoiceSecurityAndKeychainTests`)**:
  - Test both `InMemoryVoiceKeychainStore` and production `SystemVoiceKeychainStore` via low-level `SecItem*` interceptors (never writing to the host Simulator Keychain): verify distinct `kSecAttrAccount` per engine (`dashscope`/`doubao`/`openai`), `kSecAttrService == "com.nonlocal.voice.asr"`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, zero `kSecAttrSynchronizable`, zero eager `SecItem*` calls in `init`, whitespace-key deletion via `SecItemDelete` without disturbing sibling engines, and redacted numeric `OSStatus` error reporting (e.g., `-25308`) with zero plaintext key leakage.
  - Assert `UserDefaults(suiteName:).persistentDomain(forName:)` contains only `"nonlocal.voice."`-prefixed keys and scan the full `dictionaryRepresentation()` to prove zero test API keys are persisted in `UserDefaults`.
  - Verify `VoiceErrorRedactor` scrubs unsaved temporary keys, all stored Keychain keys, `Authorization: Bearer`, `X-Api-Key` (case-insensitive), and URL `userinfo`/query secrets (`key`/`api_key`/`token`) to `[REDACTED]` before `<= 160`-character truncation, while leaving short `< 4`-character literal inputs from corrupting ordinary English error words.
  - Verify `VoiceEndpointValidator` accepts all 9 strict local/loopback host classes (including RFC 4193 `fc00::/7`) for empty-key `openai` recording without an `Authorization` header, rejects lookalike public domains (`evil.local.example.com`, `127.0.0.1.nip.io`, `localhost.attacker.com`) into `missing-key`, and blocks public `http://` or malformed URLs into `invalid-config` ahead of key checks with zero recorder start, zero permission requests, and zero network requests.
- **Audio file & per-session lifecycle (`VoiceAudioLifecycleTests`)**:
  - Verify M4A recording configuration (`kAudioFormatMPEG4AAC`, `16000Hz`, mono, `32000bps`), private `<testTmpDir>/nonlocal-voice-recordings/<uuid>.m4a` path, `.completeUntilFirstUserAuthentication` creation attribute, and `AVAudioSession` activation on start + `.notifyOthersOnDeactivation` deactivation on every stop/cancel/interruption path.
  - Verify per-session `(serverId, effectiveSessionId)` failure retention across network timeout, Doubao non-`"20000000"` error, and Apple Speech error, proving `.onDisappear` and recording in sibling or cross-server same-ID sessions never disturb the retained file, and retrying re-uploads the original URL then deletes it on success.
  - Verify deterministic file deletion across all 5 deletion triggers—including non-active retained slots removed via `applyImmediateSessionDeletion`, `pruneUnkeptSessions`, and `deleteServer`, active recordings `>= 1.2s` discarded on `.onDisappear` or session switch (never entering `interrupted`), and production cold-launch orphan sweeps via `AppViewModel.init(..., shouldSweepVoiceOrphansOnInit: true)` preserving unrelated files outside `nonlocal-voice-recordings/`.
- **ASR protocol contracts & vocabulary (`VoiceASRProvidersTests`)**:
  - Use deterministic `URLProtocol` doubles and mock `SpeechRecognizerClient` with zero live network calls to assert exact official default URLs, trailing-path deduplication, `POST` + auth headers, `multipart/form-data` / JSON payloads (`enable_itn = true`, `enable_ddc` toggle, English-only DashScope vocabulary template), dual DashScope content parsing, strict Doubao `"20000000"` success vs error retention, Apple 8-language `AppLocalization` mapping + fallback to `Locale.current` when unsupported/`nil`/unavailable + `supportsOnDeviceRecognition` offline branching, `30s` timeout across all 4 providers, 4-delimiter `VoiceVocabularyParser` deduplication (default empty), and connection-test silent `ftyp` M4A probe with zero microphone prompts, valid/malformed-200 discrimination, and redacted failures.
- **State machine, touch isolation & session lifecycle (`VoiceInputStateMachineTests`, `VoiceSessionLifecycleTests`, `VoiceDraftAndPermissionsTests`)**:
  - Drive virtual clocks and controlled async start hooks to assert `arming` (`< 0.6s` release always enters `locked` even with `>= 80pt` upward drag), `0.60s` `.light` haptic transition to `hold`, `60pt` slide-up cancel hysteresis, `recordingAttemptId` stale-start rejection, non-`idle` re-entry guards, and ACP `.disconnected` / `isStreaming` independence.
  - Host `VoiceInputBarView` and the floating cancel capsule in a `UIHostingController` inside a test `UIWindow` to verify `VoicePressTrackView` `isExclusiveTouch == false`, `isMultipleTouchEnabled == false`, second-finger ignore, persistent `ObjectIdentifier` across `idle -> arming -> hold -> hold-cancel -> hold`, `"hold"`/`"hold-cancel"` `.accessibilityValue` exposure, and real `hitTest(_:with:)` pass-through on the cancel capsule.
  - Verify `180s`/`170s` vs Apple-cloud `60s`/`50s` countdown/auto-stop caps, idempotent interruption handling across all 4 active states (`arming`/`hold`/`hold-cancel`/`locked`), synchronous `stop()` before backgrounding, zero interruption on `willResignActive`, placeholder-to-real session promotion preserving active recordings and migrating retained slots, empty `sessionId` termination, and cross-server/cross-session in-flight transcription write-back to live `ACPSessionViewModel` instances.
  - Verify `VoiceDraftTextMerger` unfocused append, focused UTF-16 selection replacement and mid-string insertion with symmetric ASCII `[A-Za-z0-9]` single-space rules, Emoji UTF-16 alignment, `lastValidCursorUTF16Offset` fallback, background write-back ignoring foreground focus, and on-demand permission gating (zero Speech requests for cloud engines, silent return to `idle` on first OS denial, custom Settings alert only when already `.denied`/`.restricted`).
- **Injection, layout & static audits (`VoiceCoordinatorInjectionTests`, `VoiceComposerLayoutTests`, `StripCodexArchitectureAuditTests`, `LocalizationIntegrityTests`)**:
  - Verify isolated `AppViewModel(storage:defaults:)` construction reuses injected `defaults` with zero host Keychain or global `tmp/` side effects while production cold-launch defaults enable orphan sweeping.
  - Verify strict `375×812` `UIHostingController` narrow-screen composer 5-tier coordinate ordering when no 375pt Simulator runtime is installed.
  - Extend `StripCodexArchitectureAuditTests` to verify `ios/Agmente/Voice/**/*.swift` and updated views (`SessionDetailView`, `SessionComposerView`, `SettingsView`) contain zero `model.selectedServerId`, zero `activeViewingSessionId`, zero calls to `BridgeServerValidator.isLocalNetworkHost`, zero `AppKit`/macOS macros, and attach `.onChange(of: serverViewModel.sessionId)` to the rendered `SessionDetailView.body`.
  - Extend `LocalizationIntegrityTests` to validate `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`, and all new voice keys across the exact 8 languages (including CLDR plural forms if added) with zero CJK literals or legacy brand strings in Swift source.
  - Keep bridge/package zero-change scope verification as a host Git CLI gate (`git diff --name-only <base> -- packages/bridge/ ios/ACPClient/`), never invoking unavailable `Foundation.Process` inside iOS Simulator unit tests.

## Running
```bash
xcodebuild test \
  -project ios/Agmente.xcodeproj \
  -scheme Agmente \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' \
  -onlyUsePackageVersionsFromResolvedFile \
  -skipPackageUpdates \
  -only-testing:AgmenteTests
```
