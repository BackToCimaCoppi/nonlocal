import XCTest

final class VoiceInputUITests: XCTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    // MARK: - Helpers

    private func makeMultiScreenMessages(count: Int = 24) -> [[String: Any]] {
        var msgs: [[String: Any]] = []
        for i in 1...count {
            if i % 2 == 1 {
                msgs.append([
                    "role": "user",
                    "content": "User prompt #\(i): inspect module layout and verify scrolling behavior.",
                ])
            } else {
                let extra = (i == count)
                    ? "\n\n" + (1...18).map { "Detail line \($0) of the final assistant response for viewport clearance verification." }.joined(separator: "\n")
                    : "\nSummary paragraph for message #\(i) with code context."
                msgs.append([
                    "role": "assistant",
                    "content": "Assistant response #\(i): verified step \(i).\(extra)",
                ])
            }
        }
        return msgs
    }

    private func launchSeededApp(
        sessionTitle: String = "Voice Session",
        messages: [[String: Any]]? = nil,
        initialPromptText: String? = nil,
        initialAttachedImageCount: Int? = nil,
        seededVoiceState: String? = nil,
        voiceFixture: [String: Any]
    ) throws -> XCUIApplication {
        var sessionDict: [String: Any] = [
            "sessionId": "voice-session-1",
            "title": sessionTitle,
            "cwd": "/tmp",
            "messages": messages ?? [
                ["role": "user", "content": "Initial message"],
                ["role": "assistant", "content": "Ready for voice input."],
            ],
        ]
        if let initialPromptText {
            sessionDict["initialPromptText"] = initialPromptText
        }
        if let initialAttachedImageCount {
            sessionDict["initialAttachedImageCount"] = initialAttachedImageCount
        }
        if let seededVoiceState {
            sessionDict["seededVoiceState"] = seededVoiceState
        }

        let payload: [String: Any] = [
            "homeDisplayMode": "single",
            "selectedServerIndex": 0,
            "devModeEnabled": false,
            "servers": [
                [
                    "name": "Voice Test Server",
                    "scheme": "ws",
                    "host": "127.0.0.1:19876",
                    "token": "mock-token",
                    "workingDirectory": "/tmp",
                    "sessions": [sessionDict],
                ],
            ],
            "voiceFixture": voiceFixture,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [])
        let b64 = data.base64EncodedString()

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launchEnvironment["W2_SEED_B64"] = b64
        app.launch()
        return app
    }

    private func openSeededSession(in app: XCUIApplication, title: String = "Voice Session") {
        let row = app.staticTexts[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), "Expected seeded session row '\(title)' on Home")
        row.tap()
        let toolbar = app.descendants(matching: .any)["acp-composer-toolbar"].firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 10), "Expected acp-composer-toolbar in SessionDetailView")
    }

    private func openHomeSettings(in app: XCUIApplication) {
        let moreBtn = app.buttons["moreMenuButton"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 10), "Expected Home moreMenuButton")
        moreBtn.tap()
        let settingsAction = app.buttons["settingsMenuAction"].firstMatch
        XCTAssertTrue(settingsAction.waitForExistence(timeout: 6), "Expected settingsMenuAction")
        settingsAction.tap()
        XCTAssertTrue(app.buttons["settings-language-button"].waitForExistence(timeout: 8), "Expected SettingsView")
    }

    private func voiceBar(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["acp-voice-bar"].firstMatch
    }

    private func waitForVoiceBarValue(_ expected: String, in app: XCUIApplication, timeout: TimeInterval = 6) -> Bool {
        let bar = voiceBar(in: app)
        let pred = NSPredicate(format: "value == %@", expected)
        let exp = XCTNSPredicateExpectation(predicate: pred, object: bar)
        return XCTWaiter().wait(for: [exp], timeout: timeout) == .completed
    }

    // MARK: - 5-Tier Composer Geometry, Session Menu Zero Voice Items, Settings Order & Visibility Toggle

    func testComposerFiveTierLayoutSessionMenuAndSettingsToggle() throws {
        let app = try launchSeededApp(
            messages: makeMultiScreenMessages(count: 24),
            initialAttachedImageCount: 1,
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
            ]
        )

        openSeededSession(in: app)

        // Wait for image attachment strip and voice bar
        let imageStrip = app.descendants(matching: .any)["acp-image-preview-strip"].firstMatch
        let toolbar = app.descendants(matching: .any)["acp-composer-toolbar"].firstMatch
        let bar = voiceBar(in: app)
        let editor = app.textViews["acp-prompt-editor"].firstMatch
        let sendBtn = app.buttons["acp-send-button"].firstMatch
        let usageBadge = app.descendants(matching: .any)["acp-usage-badge"].firstMatch

        XCTAssertTrue(imageStrip.waitForExistence(timeout: 8), "Expected acp-image-preview-strip")
        XCTAssertTrue(toolbar.waitForExistence(timeout: 5), "Expected acp-composer-toolbar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "Expected acp-voice-bar")
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "Expected acp-prompt-editor")
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 5), "Expected acp-send-button")
        XCTAssertTrue(usageBadge.waitForExistence(timeout: 5), "Expected acp-usage-badge")

        // Verify all 6 anchors within visible viewport
        let screenFrame = app.windows.firstMatch.frame
        for (name, el) in [
            ("acp-image-preview-strip", imageStrip),
            ("acp-composer-toolbar", toolbar),
            ("acp-voice-bar", bar),
            ("acp-prompt-editor", editor),
            ("acp-send-button", sendBtn),
            ("acp-usage-badge", usageBadge),
        ] {
            XCTAssertTrue(screenFrame.contains(el.frame) || (el.frame.minY >= 0 && el.frame.maxY <= screenFrame.maxY + 1),
                          "\(name) frame \(el.frame) outside viewport \(screenFrame)")
        }

        // Strict 5-tier vertical coordinate order
        XCTAssertLessThan(imageStrip.frame.maxY, toolbar.frame.minY, "Tier 0 image strip must be above Tier 1 toolbar")
        XCTAssertLessThan(toolbar.frame.minY, bar.frame.minY, "Tier 1 toolbar must be above Tier 1.8 voice bar")
        XCTAssertLessThan(toolbar.frame.maxY, bar.frame.minY, "Tier 1 toolbar maxY must be above Tier 1.8 voice bar minY")
        XCTAssertLessThan(bar.frame.minY, editor.frame.minY, "Tier 1.8 voice bar must be above Tier 2 editor")
        XCTAssertLessThan(editor.frame.maxY, usageBadge.frame.minY, "Tier 2 editor must be above Tier 3 footer")

        let scrollToLastPrompt = app.buttons["acp-scroll-to-last-prompt-button"].firstMatch
        if scrollToLastPrompt.waitForExistence(timeout: 2) {
            XCTAssertLessThan(scrollToLastPrompt.frame.maxY, imageStrip.frame.minY,
                              "Floating scroll button must clear Tier 0 image strip")
        }

        // Idle voice bar height 36...42pt and accessibilityValue == "idle"
        XCTAssertGreaterThanOrEqual(bar.frame.height, 36.0)
        XCTAssertLessThanOrEqual(bar.frame.height, 42.0)
        XCTAssertEqual(bar.value as? String, "idle")

        // SessionDetailView ... menu must open cleanly and contain ZERO voice/settings items
        let sessionMore = app.buttons["acp-session-more-button"].firstMatch
        XCTAssertTrue(sessionMore.waitForExistence(timeout: 6), "Expected acp-session-more-button")
        sessionMore.tap()
        let renameItem = app.buttons["acp-session-rename-button"].firstMatch
        XCTAssertTrue(renameItem.waitForExistence(timeout: 5), "Expected acp-session-rename-button after expanding ... menu")
        XCTAssertFalse(app.switches["settings-voice-visible-toggle"].exists)
        XCTAssertFalse(app.buttons["settings-voice-config-link"].exists)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'Voice' OR label CONTAINS[c] 'Settings'")).firstMatch.exists)

        // Dismiss menu by tapping safe area
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()

        // Navigate back to Home -> Settings -> verify 4-control order -> turn off voice toggle -> verify voice bar unmounted
        let backBtn = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backBtn.waitForExistence(timeout: 5))
        backBtn.tap()

        openHomeSettings(in: app)
        let langBtn = app.buttons["settings-language-button"].firstMatch
        let voiceToggle = app.switches["settings-voice-visible-toggle"].firstMatch
        let voiceConfigLink = app.buttons["settings-voice-config-link"].firstMatch
        let devToggle = app.switches["settings-dev-mode-toggle"].firstMatch

        XCTAssertTrue(langBtn.waitForExistence(timeout: 5))
        XCTAssertTrue(voiceToggle.waitForExistence(timeout: 5))
        XCTAssertTrue(voiceConfigLink.waitForExistence(timeout: 5))
        XCTAssertTrue(devToggle.waitForExistence(timeout: 5))

        XCTAssertEqual(voiceToggle.value as? String, "1", "Voice bar toggle must default to ON")
        XCTAssertLessThan(langBtn.frame.maxY, voiceToggle.frame.minY)
        XCTAssertLessThan(voiceToggle.frame.minY, voiceConfigLink.frame.minY)
        XCTAssertLessThan(voiceConfigLink.frame.minY, devToggle.frame.minY)

        // Toggle OFF voice input bar
        voiceToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        if (voiceToggle.value as? String) == "1" {
            voiceToggle.tap()
        }
        XCTAssertEqual(voiceToggle.value as? String, "0")

        // Dismiss Settings sheet via controlled top-to-bottom drag and wait for dismissal to finish
        let sheetTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let sheetBottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        sheetTop.press(forDuration: 0.05, thenDragTo: sheetBottom)
        let settingsDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.buttons["settings-language-button"].firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [settingsDismissed], timeout: 8), .completed, "Settings sheet must dismiss cleanly")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        XCTAssertTrue(app.buttons["moreMenuButton"].waitForExistence(timeout: 8), "Expected Home screen after dismissing Settings")
        openSeededSession(in: app)
        XCTAssertFalse(voiceBar(in: app).exists, "Voice bar must be completely unmounted when toggle is OFF")
    }

    // MARK: - Short-Tap Locked Scrolling, Cancel Discard, Finish Smart-Space Fill & No Keyboard/Auto-Send

    func testShortTapLockedScrollingCancelAndNoKeyboardNoAutoSend() throws {
        let app = try launchSeededApp(
            messages: makeMultiScreenMessages(count: 26),
            initialPromptText: "Check",
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedTranscribeOutcomes": [
                    ["text": "SwiftUI", "delayMs": 120],
                ],
            ]
        )

        openSeededSession(in: app)

        let bar = voiceBar(in: app)
        let editor = app.textViews["acp-prompt-editor"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 6))
        XCTAssertEqual(bar.value as? String, "idle")
        XCTAssertEqual(app.keyboards.count, 0)

        // 1. Short tap -> locked -> tap Cancel -> returns idle, draft stays "Check"
        bar.tap()
        XCTAssertTrue(waitForVoiceBarValue("locked", in: app), "Short tap must enter locked state")
        let cancelBtn = app.buttons["acp-voice-cancel-button"].firstMatch
        let finishBtn = app.buttons["acp-voice-finish-button"].firstMatch
        XCTAssertTrue(cancelBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(finishBtn.waitForExistence(timeout: 4))

        cancelBtn.tap()
        XCTAssertTrue(waitForVoiceBarValue("idle", in: app), "Cancel in locked state must return to idle")
        XCTAssertEqual(editor.value as? String, "Check")

        // 2. Short tap -> locked -> scroll transcript upward (drag down) -> acp-scroll-to-bottom-button appears while staying locked
        bar.tap()
        XCTAssertTrue(waitForVoiceBarValue("locked", in: app))

        let topCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let bottomCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        topCoord.press(forDuration: 0.05, thenDragTo: bottomCoord)
        topCoord.press(forDuration: 0.05, thenDragTo: bottomCoord)

        let scrollBottomBtn = app.buttons["acp-scroll-to-bottom-button"].firstMatch
        XCTAssertTrue(scrollBottomBtn.waitForExistence(timeout: 6), "Transcript must scroll freely during locked recording")
        XCTAssertEqual(bar.value as? String, "locked", "Scrolling transcript must not interrupt locked recording")

        // 3. Tap Finish -> transcribes "SwiftUI" -> smart-space merges to "Check SwiftUI", 0 keyboards, no auto-send
        XCTAssertTrue(finishBtn.waitForExistence(timeout: 4))
        finishBtn.tap()
        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 8))

        XCTAssertEqual(editor.value as? String, "Check SwiftUI")
        XCTAssertEqual(app.keyboards.count, 0, "Transcript fill must never pop up keyboard")
        let sendBtn = app.buttons["acp-send-button"].firstMatch
        XCTAssertEqual(sendBtn.value as? String, "send", "Must not enter streaming stop state")
        XCTAssertFalse(app.staticTexts["Check SwiftUI"].exists, "Transcript must never auto-send as a chat message")
    }

    // MARK: - Transcribing Cancel Aborts Request

    func testTranscribingCancelAbortsRequestWithoutModifyingDraft() throws {
        let app = try launchSeededApp(
            initialPromptText: "Original",
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedTranscribeOutcomes": [
                    ["text": "LateResult", "delayMs": 8000],
                ],
            ]
        )

        openSeededSession(in: app)
        let bar = voiceBar(in: app)
        bar.tap()
        XCTAssertTrue(waitForVoiceBarValue("locked", in: app))
        app.buttons["acp-voice-finish-button"].firstMatch.tap()
        XCTAssertTrue(waitForVoiceBarValue("transcribing", in: app))

        let cancelBtn = app.buttons["acp-voice-cancel-button"].firstMatch
        XCTAssertTrue(cancelBtn.waitForExistence(timeout: 4))
        cancelBtn.tap()

        XCTAssertTrue(waitForVoiceBarValue("idle", in: app))
        XCTAssertEqual(app.textViews["acp-prompt-editor"].firstMatch.value as? String, "Original")
    }

    // MARK: - Paired Differential Hold-Transcribe vs Slide-Up-Cancel

    func testHoldTranscribeVsSlideUpCancelPairedDifferential() throws {
        let app = try launchSeededApp(
            initialPromptText: "",
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedTranscribeOutcomes": [
                    ["text": "SwiftUI", "delayMs": 100],
                ],
            ]
        )

        openSeededSession(in: app)
        let bar = voiceBar(in: app)
        let editor = app.textViews["acp-prompt-editor"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 6))

        // 1. Hold 0.8s in place and release -> transcribes "SwiftUI"
        bar.press(forDuration: 0.85)
        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 8))
        let waitPrompt = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "SwiftUI"),
            object: editor
        )
        XCTAssertEqual(XCTWaiter().wait(for: [waitPrompt], timeout: 6), .completed,
                       "In-place 0.85s hold must transcribe and fill 'SwiftUI', got: \(String(describing: editor.value))")

        // 2. Hold 0.85s and drag >= 80pt upward -> cancels -> draft stays "SwiftUI" AND trace includes hold -> hold-cancel -> idle
        let startCoord = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let cancelTargetCoord = startCoord.withOffset(CGVector(dx: 0, dy: -120))
        startCoord.press(forDuration: 0.85, thenDragTo: cancelTargetCoord)

        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 6))
        XCTAssertEqual(editor.value as? String, "SwiftUI", "Slide-up cancel must NOT append a second transcript")

        let debugTrace = app.descendants(matching: .any)["acp-voice-debug-trace"].firstMatch
        XCTAssertTrue(debugTrace.waitForExistence(timeout: 4))
        let traceValue = debugTrace.value as? String ?? ""
        XCTAssertTrue(
            traceValue.contains("hold -> hold-cancel -> idle"),
            "Expected debug transition trace to contain 'hold -> hold-cancel -> idle', got: '\(traceValue)'"
        )
    }

    // MARK: - Failure Retry & Discard Dual Paths

    func testFailureRetryAndDiscardDualPaths() throws {
        let app = try launchSeededApp(
            initialPromptText: "",
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedTranscribeOutcomes": [
                    ["error": "Network timeout"],
                    ["text": "Recovered"],
                    ["error": "Network timeout again"],
                ],
            ]
        )

        openSeededSession(in: app)
        let bar = voiceBar(in: app)
        let editor = app.textViews["acp-prompt-editor"].firstMatch

        // 1st attempt -> error -> Retry -> succeeds with "Recovered"
        bar.tap()
        XCTAssertTrue(waitForVoiceBarValue("locked", in: app))
        app.buttons["acp-voice-finish-button"].firstMatch.tap()

        XCTAssertTrue(waitForVoiceBarValue("error", in: app, timeout: 6))
        let retryBtn = app.buttons["acp-voice-retry-button"].firstMatch
        let discardBtn = app.buttons["acp-voice-discard-button"].firstMatch
        XCTAssertTrue(retryBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(discardBtn.waitForExistence(timeout: 4))

        retryBtn.tap()
        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 6))
        XCTAssertEqual(editor.value as? String, "Recovered")

        // 2nd attempt -> error -> Discard -> returns idle with draft unchanged
        bar.tap()
        XCTAssertTrue(waitForVoiceBarValue("locked", in: app))
        app.buttons["acp-voice-finish-button"].firstMatch.tap()

        XCTAssertTrue(waitForVoiceBarValue("error", in: app, timeout: 6))
        XCTAssertTrue(discardBtn.waitForExistence(timeout: 4))
        discardBtn.tap()

        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 6))
        XCTAssertEqual(editor.value as? String, "Recovered")
    }

    // MARK: - Missing Key & Public HTTP Invalid Config Inline Banners

    func testMissingKeyAndPublicHTTPInvalidConfigInlineBanners() throws {
        // 1. DashScope default HTTPS + empty Keychain -> missing-key -> dismiss -> idle
        do {
            let app = try launchSeededApp(
                voiceFixture: [
                    "engine": "dashscope",
                    "isVoiceBarVisible": true,
                ]
            )
            openSeededSession(in: app)
            let bar = voiceBar(in: app)
            bar.tap()
            XCTAssertTrue(waitForVoiceBarValue("missing-key", in: app))
            XCTAssertEqual(app.alerts.count, 0)
            let dismissBtn = app.buttons["acp-voice-dismiss-button"].firstMatch
            XCTAssertTrue(dismissBtn.waitForExistence(timeout: 4))
            dismissBtn.tap()
            XCTAssertTrue(waitForVoiceBarValue("idle", in: app))
            app.terminate()
        }

        // 2. OpenAI public http:// -> invalid-config -> dismiss -> idle
        do {
            let app = try launchSeededApp(
                voiceFixture: [
                    "engine": "openai",
                    "baseURL": "http://api.openai.com/v1",
                    "apiKey": "sk-test-1234",
                    "isVoiceBarVisible": true,
                ]
            )
            openSeededSession(in: app)
            let bar = voiceBar(in: app)
            bar.tap()
            XCTAssertTrue(waitForVoiceBarValue("invalid-config", in: app))
            XCTAssertEqual(app.alerts.count, 0)
            let dismissBtn = app.buttons["acp-voice-dismiss-button"].firstMatch
            XCTAssertTrue(dismissBtn.waitForExistence(timeout: 4))
            dismissBtn.tap()
            XCTAssertTrue(waitForVoiceBarValue("idle", in: app))
            app.terminate()
        }
    }

    // MARK: - Seeded Interrupted Recovery Transcribe

    func testSeededInterruptedRecoveryTranscribe() throws {
        let app = try launchSeededApp(
            initialPromptText: "",
            seededVoiceState: "interrupted",
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedTranscribeOutcomes": [
                    ["text": "Resumed"],
                ],
            ]
        )

        openSeededSession(in: app)
        XCTAssertTrue(waitForVoiceBarValue("interrupted", in: app))
        let retryBtn = app.buttons["acp-voice-retry-button"].firstMatch
        let discardBtn = app.buttons["acp-voice-discard-button"].firstMatch
        XCTAssertTrue(retryBtn.waitForExistence(timeout: 4))
        XCTAssertTrue(discardBtn.waitForExistence(timeout: 4))

        retryBtn.tap()
        XCTAssertTrue(waitForVoiceBarValue("idle", in: app, timeout: 6))
        XCTAssertEqual(app.textViews["acp-prompt-editor"].firstMatch.value as? String, "Resumed")
    }

    // MARK: - Pre-Existing Denied Microphone Permission Presents Open Settings Alert

    func testPermissionDeniedPresentsOpenSettingsAlert() throws {
        let app = try launchSeededApp(
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "microphonePermission": "denied",
            ]
        )

        openSeededSession(in: app)
        let bar = voiceBar(in: app)
        bar.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6), "Expected permission denied alert in SessionDetailView")
        XCTAssertTrue(alert.buttons["Open Settings"].exists)
        let cancelBtn = alert.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelBtn.exists)
        cancelBtn.tap()

        XCTAssertFalse(alert.waitForExistence(timeout: 2))
        XCTAssertEqual(bar.value as? String, "idle")
    }

    // MARK: - Voice Settings 4-Engine Mutual Exclusion, Key Toggle & Connection Test

    func testVoiceSettingsFourEnginesMutualExclusionKeyToggleAndConnectionTest() throws {
        let app = try launchSeededApp(
            voiceFixture: [
                "engine": "apple",
                "isVoiceBarVisible": true,
                "scriptedConnectionOutcomes": [
                    ["succeeded": true, "latencyMs": 18],
                    ["succeeded": false, "errorBody": "HTTP 401: Unauthorized key sk-ui-probe-8888"],
                ],
            ]
        )

        openHomeSettings(in: app)
        let configLink = app.buttons["settings-voice-config-link"].firstMatch
        XCTAssertTrue(configLink.waitForExistence(timeout: 6))
        configLink.tap()

        let appleBtn = app.buttons["voice-engine-apple"].firstMatch
        let dashBtn = app.buttons["voice-engine-dashscope"].firstMatch
        let doubaoBtn = app.buttons["voice-engine-doubao"].firstMatch
        let openaiBtn = app.buttons["voice-engine-openai"].firstMatch

        XCTAssertTrue(appleBtn.waitForExistence(timeout: 6))

        // 1. Apple engine: shows vocab editor; hides all 6 network controls
        appleBtn.tap()
        XCTAssertTrue(app.textViews["voice-custom-vocab-editor"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["voice-base-url-field"].exists)
        XCTAssertFalse(app.textFields["voice-model-field"].exists)
        XCTAssertFalse(app.textFields["voice-resource-id-field"].exists)
        XCTAssertFalse(app.secureTextFields["voice-api-key-field"].exists)
        XCTAssertFalse(app.textFields["voice-api-key-field"].exists)
        XCTAssertFalse(app.switches["voice-doubao-ddc-toggle"].exists)
        XCTAssertFalse(app.buttons["voice-test-connection-button"].exists)

        // 2. DashScope: shows base-url, model, api-key, test-connection, vocab; hides resource-id & ddc-toggle
        dashBtn.tap()
        XCTAssertTrue(app.textFields["voice-base-url-field"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["voice-model-field"].exists)
        XCTAssertTrue(app.secureTextFields["voice-api-key-field"].exists)
        XCTAssertFalse(app.textFields["voice-resource-id-field"].exists)
        XCTAssertFalse(app.switches["voice-doubao-ddc-toggle"].exists)
        app.swipeUp()
        XCTAssertTrue(app.buttons["voice-test-connection-button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews["voice-custom-vocab-editor"].waitForExistence(timeout: 4))

        // 3. OpenAI: same presence/absence contract as DashScope
        app.swipeDown()
        XCTAssertTrue(openaiBtn.waitForExistence(timeout: 4))
        openaiBtn.tap()
        XCTAssertTrue(app.textFields["voice-base-url-field"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["voice-model-field"].exists)
        XCTAssertTrue(app.secureTextFields["voice-api-key-field"].exists)
        XCTAssertFalse(app.textFields["voice-resource-id-field"].exists)
        XCTAssertFalse(app.switches["voice-doubao-ddc-toggle"].exists)
        app.swipeUp()
        XCTAssertTrue(app.buttons["voice-test-connection-button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews["voice-custom-vocab-editor"].waitForExistence(timeout: 4))

        // 4. Doubao: shows base-url, resource-id, api-key, ddc-toggle ("1"), test-connection, vocab; hides model
        app.swipeDown()
        XCTAssertTrue(doubaoBtn.waitForExistence(timeout: 4))
        doubaoBtn.tap()
        XCTAssertTrue(app.textFields["voice-base-url-field"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["voice-resource-id-field"].exists)
        XCTAssertTrue(app.secureTextFields["voice-api-key-field"].exists)
        XCTAssertFalse(app.textFields["voice-model-field"].exists)
        app.swipeUp()
        let ddcToggle = app.switches["voice-doubao-ddc-toggle"].firstMatch
        XCTAssertTrue(ddcToggle.waitForExistence(timeout: 4))
        XCTAssertEqual(ddcToggle.value as? String, "1", "Doubao enable_ddc toggle must default ON")
        XCTAssertTrue(app.buttons["voice-test-connection-button"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textViews["voice-custom-vocab-editor"].waitForExistence(timeout: 4))

        // 5. Switch back to DashScope -> type key in SecureField -> toggle eye -> verify plain TextField keeps exact value
        app.swipeDown()
        XCTAssertTrue(dashBtn.waitForExistence(timeout: 4))
        dashBtn.tap()
        let secureKeyField = app.secureTextFields["voice-api-key-field"].firstMatch
        XCTAssertTrue(secureKeyField.waitForExistence(timeout: 5))
        secureKeyField.tap()
        secureKeyField.typeText("sk-ui-probe-8888")

        let keyToggle = app.buttons["voice-api-key-toggle"].firstMatch
        XCTAssertTrue(keyToggle.waitForExistence(timeout: 4))
        keyToggle.tap()

        let plainKeyField = app.textFields["voice-api-key-field"].firstMatch
        XCTAssertTrue(plainKeyField.waitForExistence(timeout: 5), "Expected plain TextField after toggling key visibility")
        XCTAssertEqual(plainKeyField.value as? String, "sk-ui-probe-8888", "Key visibility toggle must preserve entered text")

        // Dismiss keyboard from API key field cleanly via Return key if shown, then scroll from upper half of Form
        if app.keyboards.count > 0 {
            let returnKey = app.keyboards.buttons["return"].exists
                ? app.keyboards.buttons["return"]
                : (app.keyboards.buttons["Return"].exists ? app.keyboards.buttons["Return"] : app.keyboards.buttons["Done"])
            if returnKey.exists {
                returnKey.tap()
            } else {
                plainKeyField.typeText("\n")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }

        let settingsForm = app.collectionViews.allElementsBoundByIndex.last ?? app
        settingsForm.swipeUp()
        let vocabEditor = app.textViews["voice-custom-vocab-editor"].firstMatch
        if !vocabEditor.waitForExistence(timeout: 4) {
            settingsForm.swipeUp()
        }
        XCTAssertTrue(vocabEditor.waitForExistence(timeout: 6))
        vocabEditor.tap()
        vocabEditor.typeText("Nonlocal, SwiftUI")
        XCTAssertEqual(vocabEditor.value as? String, "Nonlocal, SwiftUI")

        let testBtn = app.buttons["voice-test-connection-button"].firstMatch
        XCTAssertTrue(testBtn.waitForExistence(timeout: 6))

        // 1st connection test: succeeds showing latency in ms
        testBtn.tap()
        let resultBanner = app.descendants(matching: .any)["voice-test-connection-result"].firstMatch
        XCTAssertTrue(resultBanner.waitForExistence(timeout: 6))
        let okLabel = resultBanner.label
        XCTAssertTrue(okLabel.contains("ms"), "Expected latency in ms on connection success, got: '\(okLabel)'")

        // 2nd connection test: 401 echoing sk-ui-probe-8888 -> redacted with [REDACTED] and ZERO plaintext key
        testBtn.tap()
        let redactedPred = NSPredicate(format: "label CONTAINS '[REDACTED]'")
        let exp = XCTNSPredicateExpectation(predicate: redactedPred, object: resultBanner)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 6), .completed,
                       "Expected redacted failure message, got: '\(resultBanner.label)'")
        XCTAssertFalse(resultBanner.label.contains("sk-ui-probe-8888"),
                       "Connection test failure must NEVER leak plaintext API key: '\(resultBanner.label)'")
    }
}
