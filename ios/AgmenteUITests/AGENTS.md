# Nonlocal UI Tests Guide

## Scope
iOS Simulator UI automation tests (`ios/AgmenteUITests/`) driven against isolated local Nonlocal Bridge processes (`packages/bridge` / `nonlocal-bridge`) and loopback non-bridge test stubs.

## Coverage Goals
- Single-bridge add-server form, required Bearer token, real-time `/` root directory warning, non-bridge rejection, direct save without summary modal, and 3-section Settings (Language, Voice Input, Developer—locating Developer Mode via explicit `"settings-dev-mode-toggle"`, never ambiguous `switches.firstMatch`) (`AgmenteUITests.testSingleBridgeFormAndRejectionFlow`).
- Non-scrolling 5-tier composer (top image attachment strip when present, equal-width 6-icon button row, toggleable full-width `38pt` voice input bar collapsing back to 3 tiers when disabled, input editor + send/stop button, fixed-width 3-cell read-only footer status bar with `acp-usage-badge` exposing compact `.accessibilityValue` and full `.accessibilityLabel`), inline slash-command autocomplete, dual floating scroll buttons, native long-press copy/selection sheet, horizontal failed-delivery delete/retry buttons, background disconnect/buffer recovery, clean transcript, and rename (`AgmenteUITests.testACPBridgeToolbarAndReconnectFlow`).
- 3-state activity dots and sorting (`AgmenteUITests.testSessionListDotsAndSortFlow`).
- Antigravity quota card, remote file browser/preview, session info sheet, and offline Mermaid rendering (`AgmenteUITests.testFiveFeaturesEndToEndFlow`).
- Wave 2 multi-server UI, Touch Bar, project aliases, native swipe/remote delete, failed-delivery retry restore, German localization & Japanese fallback, two-stage cold launch zero-`4001` preemption, and non-bridge top red banner + manual edit unlock (`Wave2UITests`, 7 tests).
- Voice input 5-tier composer layout, dual-trigger gesture flows, concurrent transcript scrolling during recording, failure/interruption recovery, inline config/key warnings, permission denied alert, and Home Settings voice configuration (`VoiceInputUITests`).

## UI Automation Rules
- Prefer stable `accessibilityIdentifier` lookups over coordinate taps.
- Critical accessibility ID contracts:
  - Server form & home: `"emptyStateAddServerButton"`, `"ServerNameField"`, `"ProtocolPicker"`, `"HostField"`, `"TokenField"`, `"WorkingDirectoryField"`, `"rootWorkingDirectoryWarning"`, `"saveToolbarButton"`, `"SaveServerButton"`, `"antigravityCardTitle"`, `"serverCardFilesButton"`, `"serverTouchBar"`, `"nonBridgeLockoutBanner"`, `"nonBridgeEditButton_<uuid>"`, `"preemptedReconnectBanner"`, `"moreMenuButton"`, `"addACPServerMenuAction"`, `"settingsMenuAction"`, `"settings-language-button"`, `"settings-voice-visible-toggle"`, `"settings-voice-config-link"`, `"settings-dev-mode-toggle"`.
  - Sessions & composer: `"newSessionButton"`, `"NewSessionCreateButton"`, `"newSessionServerPicker"`, `"newSessionProjectPicker"`, `"acp-image-preview-strip"`, `"acp-composer-toolbar"`, `"acp-mode-picker"`, `"acp-model-picker"`, `"acp-config-<id>"`, `"acp-cwd-button"`, `"acp-commands-button"`, `"acp-image-button"`, `"acp-voice-bar"`, `"acp-voice-cancel-button"`, `"acp-voice-finish-button"`, `"acp-voice-retry-button"`, `"acp-voice-discard-button"`, `"acp-voice-dismiss-button"`, `"acp-footer-thought"`, `"acp-usage-badge"`, `"acp-prompt-editor"`, `"acp-send-button"`, `"acp-slash-suggestions"`, `"acp-slash-suggestion-<name>"`, `"acp-slash-dismiss-button"`, `"acp-command-menu-<name>"`, `"acp-scroll-to-last-prompt-button"`, `"acp-scroll-to-bottom-button"`, `"acp-markdown-row"`, `"acp-copied-toast"`, `"acp-text-selection-sheet"`, `"acp-text-selection-copy-all"`, `"acp-text-selection-done"`, `"acp-text-selection-view"`, `"acp-session-more-button"`, `"acp-session-rename-button"`, `"acp-session-delete-button"`, `"acp-session-files-button"`, `"delete-failed-message-<uuid>"`, `"retry-failed-message-<uuid>"`, `"file-browser-chip-<kind>"`.
  - Voice settings subpage: `"voice-engine-apple"`, `"voice-engine-dashscope"`, `"voice-engine-doubao"`, `"voice-engine-openai"`, `"voice-base-url-field"`, `"voice-model-field"`, `"voice-resource-id-field"`, `"voice-api-key-field"`, `"voice-api-key-toggle"`, `"voice-doubao-ddc-toggle"`, `"voice-test-connection-button"`, `"voice-test-connection-result"`, `"voice-custom-vocab-editor"`.
- Keep UI tests language-decoupled (never rely on hardcoded localized strings when stable accessibility IDs exist; handle multilingual system alert buttons).
- When a test opens `com.apple.Preferences` (e.g. via `settings-language-button`), immediately call `app.activate()` to return the tested app to foreground.
- Run all `xcodebuild` invocations serially against the same Simulator with `-onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates`.

## Voice Input UI & Accessibility Contracts
- **5-tier composer geometry & zero occlusion**:
  - When attachments exist and voice input is enabled, all 6 anchors (`acp-image-preview-strip`, `acp-composer-toolbar`, `acp-voice-bar`, `acp-prompt-editor`, `acp-send-button`, `acp-usage-badge`) must exist within the visible viewport and satisfy `acp-image-preview-strip.frame.maxY < acp-composer-toolbar.frame.minY < acp-voice-bar.frame.minY < acp-prompt-editor.frame.minY` and `acp-prompt-editor.frame.maxY < acp-usage-badge.frame.minY`; when `acp-scroll-to-last-prompt-button` is visible, `acp-scroll-to-last-prompt-button.frame.maxY < acp-image-preview-strip.frame.minY`.
  - Idle `acp-voice-bar` renders a minimal `38pt`-tall (`36...42pt` layout tolerance) full-width pure-microphone button with `.accessibilityValue == "idle"`. Turning off `settings-voice-visible-toggle` unmounts `acp-voice-bar` completely (`exists == false`).
- **Single Settings entry & session menu contract**:
  - Home `SettingsView` must render controls in strict vertical order: `settings-language-button` → `settings-voice-visible-toggle` (default `"1"`) → `settings-voice-config-link` → `settings-dev-mode-toggle`.
  - Expanding `acp-session-more-button` (verified via `acp-session-rename-button.waitForExistence`) must contain zero voice or settings actions (`settings-voice-visible-toggle` and `settings-voice-config-link` absent; only existing session actions present).
- **Voice bar state exposure & button reuse**:
  - `acp-voice-bar` exposes its state machine value via `.accessibilityValue`: `"idle"`, `"hold"`, `"hold-cancel"`, `"locked"`, `"transcribing"`, `"error"`, `"interrupted"`, `"missing-key"`, `"invalid-config"`. Exposing `.accessibilityValue` on the container must never swallow child button identifiers or hittability.
  - `acp-voice-cancel-button` is mutually exclusively reused in `locked` (discard recording) and `transcribing` (abort in-flight request).
  - `acp-voice-finish-button` completes `locked` recording into `transcribing`.
  - `acp-voice-retry-button` and `acp-voice-discard-button` appear together in both `error` and `interrupted` states.
  - `acp-voice-dismiss-button` is shared by `missing-key` and `invalid-config` inline orange banners to return to `idle`.
- **Voice settings subpage (`VoiceSettingsView`) mutual exclusion & key visibility**:
  - `voice-engine-apple`: shows `voice-custom-vocab-editor`; hides `voice-base-url-field`, `voice-model-field`, `voice-resource-id-field`, `voice-api-key-field`, `voice-doubao-ddc-toggle`, and `voice-test-connection-button`.
  - `voice-engine-dashscope` and `voice-engine-openai`: show `voice-base-url-field`, `voice-model-field`, `voice-api-key-field`, `voice-test-connection-button`, and `voice-custom-vocab-editor`; hide `voice-resource-id-field` and `voice-doubao-ddc-toggle`.
  - `voice-engine-doubao`: shows `voice-base-url-field`, `voice-resource-id-field`, `voice-api-key-field`, `voice-doubao-ddc-toggle` (default `"1"`), `voice-test-connection-button`, and `voice-custom-vocab-editor`; hides `voice-model-field`.
  - Toggling `voice-api-key-toggle` switches `"voice-api-key-field"` cleanly between `secureTextFields["voice-api-key-field"]` and `textFields["voice-api-key-field"]` without losing the entered text. `voice-test-connection-result` displays latency in `ms` on success and `[REDACTED]` without plaintext key leakage on error.
- **Deterministic `#if DEBUG` UI test harness**:
  - Simulator UI tests run against extended `#if DEBUG` `AppViewModel+DebugSeed` launch fixtures injecting in-memory Keychain, mock recorder, scripted sequential ASR responses, mock permission states (including `.denied` to verify the "Open Settings" alert in `SessionDetailView`), pre-seeded image attachments/drafts/recoverable states (`interrupted`), and recent state-transition trace exposure—producing zero OS permission popups and zero live network calls.
  - Because XCUITest `press(forDuration:thenDragTo:)` blocks synchronously until gesture end, validate hold-to-transcribe vs slide-up-cancel via a paired differential test on the same success fixture (in-place `0.8s` press fills draft; `0.8s` press + `>= 80pt` upward drag leaves draft unchanged and records `hold -> hold-cancel -> idle` in the debug trace), while verifying live `"hold"`/`"hold-cancel"` `.accessibilityValue` and cancel-capsule `hitTest` pass-through in hosted unit tests.
  - Verify transcript scrolling during `locked` recording via `acp-scroll-to-bottom-button` appearance while `acp-voice-bar` remains `"locked"`, and verify draft fill preserves `app.keyboards.count == 0` with zero auto-send.

## Cleanup Expectations
Stop any isolated `nonlocal-bridge` / stub processes started for UI test runs and remove temporary `/tmp/nonlocal-*` artifacts after test execution.
