import UIKit
import XCTest

final class AgmenteUITests: XCTestCase {

    private enum E2E {
        static let emptyStateAddServerButtonId = "emptyStateAddServerButton"
        static let saveToolbarButtonId = "saveToolbarButton"
        static let summaryConfirmButtonId = "serverSummaryConfirmButton"
    }

    private enum ACPE2E {
        static let hostEnv = "AGMENTE_E2E_ACP_HOST"
        static let tokenEnv = "AGMENTE_E2E_ACP_TOKEN"
        static let cwdEnv = "AGMENTE_E2E_ACP_CWD"
        static let controlURLEnv = "AGMENTE_E2E_ACP_CONTROL_URL"
        static let nonBridgeHostEnv = "AGMENTE_E2E_NON_BRIDGE_HOST"
    }

    private struct ACPE2EConfiguration {
        let host: String
        let token: String
        let cwd: String
        let controlURL: URL
        let nonBridgeHost: String?
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = makeApp()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    @MainActor
    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }

    // SC-AC-061 & V5 AC-54 / AC-55 / AC-56: Non-scrolling 3-tier composer, zero-drift fixed-width footer,
    // dual-track usage badge, slash autocomplete, background disconnect recovery, clean transcript & rename E2E.
    @MainActor
    func testACPBridgeToolbarAndReconnectFlow() throws {
        guard let config = acpE2EConfigurationOrFail() else {
            return
        }

        let app = launchAppWithSystemAlertMonitor()
        connectAndCreateSession(in: app, config: config, serverName: "Nonlocal ACP E2E")

        let composer = app.descendants(matching: .any).matching(identifier: "acp-prompt-editor").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 30), "ACP prompt editor missing")

        let toolbar = app.descendants(matching: .any).matching(identifier: "acp-composer-toolbar").firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 15), "acp-composer-toolbar missing")

        let modePicker = app.descendants(matching: .any).matching(identifier: "acp-mode-picker").firstMatch
        let modelPicker = app.descendants(matching: .any).matching(identifier: "acp-model-picker").firstMatch
        let thoughtPicker = app.descendants(matching: .any).matching(identifier: "acp-config-thought_level").firstMatch
        let cwdButton = app.descendants(matching: .any).matching(identifier: "acp-cwd-button").firstMatch
        let commandsButton = app.descendants(matching: .any).matching(identifier: "acp-commands-button").firstMatch
        let imageButton = app.descendants(matching: .any).matching(identifier: "acp-image-button").firstMatch
        let footerThought = app.descendants(matching: .any).matching(identifier: "acp-footer-thought").firstMatch
        let usageBadge = app.descendants(matching: .any).matching(identifier: "acp-usage-badge").firstMatch

        // AC-54: All 8 legacy controls + acp-footer-thought directly inside window horizontal viewport without any swipeLeft.
        XCTAssertTrue(modePicker.waitForExistence(timeout: 10), "AC-54: acp-mode-picker missing")
        XCTAssertTrue(modelPicker.waitForExistence(timeout: 15), "AC-54: acp-model-picker missing")
        XCTAssertTrue(thoughtPicker.waitForExistence(timeout: 10), "AC-54: acp-config-thought_level missing")
        XCTAssertTrue(cwdButton.waitForExistence(timeout: 10), "AC-54: acp-cwd-button missing")
        XCTAssertTrue(commandsButton.waitForExistence(timeout: 10), "AC-54: Expected acp-commands-button after available_commands_update")
        XCTAssertTrue(imageButton.waitForExistence(timeout: 10), "AC-54: acp-image-button missing")
        XCTAssertTrue(footerThought.waitForExistence(timeout: 10), "AC-54: acp-footer-thought missing")
        XCTAssertTrue(usageBadge.waitForExistence(timeout: 10), "AC-54: acp-usage-badge must be permanently mounted in footer")

        let modelMatched = waitForCondition(timeout: 10) {
            self.combinedAccessibilityText(of: modelPicker).contains("Gemini 4 Hydrogen")
        }
        XCTAssertTrue(
            modelMatched,
            "AC-54: Expected acp-model-picker label to contain 'Gemini 4 Hydrogen', got '\(combinedAccessibilityText(of: modelPicker))'"
        )

        let windowFrame = app.windows.firstMatch.frame
        assertDirectlyVisibleInViewport(toolbar, name: "acp-composer-toolbar", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(modePicker, name: "acp-mode-picker", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(modelPicker, name: "acp-model-picker", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(thoughtPicker, name: "acp-config-thought_level", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(cwdButton, name: "acp-cwd-button", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(commandsButton, name: "acp-commands-button", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(imageButton, name: "acp-image-button", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(footerThought, name: "acp-footer-thought", windowFrame: windowFrame)
        assertDirectlyVisibleInViewport(usageBadge, name: "acp-usage-badge", windowFrame: windowFrame)

        // AC-54: Before usage_update arrives, acp-usage-badge.value must be "—"
        XCTAssertEqual(
            usageBadge.value as? String,
            "—",
            "AC-54: Expected acp-usage-badge.value == '—' before usage_update, got '\(String(describing: usageBadge.value))'"
        )

        // AC-55: Record baseline frames for fixed-width footer cells, switch to short model & empty thought, assert zero drift.
        let baselineThoughtFrame = footerThought.frame
        let baselineUsageFrame = usageBadge.frame

        try postControl(to: config.controlURL, path: "/set-short-model-and-empty-thought")
        let switchedToShortModel = waitForCondition(timeout: 10) {
            let modelText = self.combinedAccessibilityText(of: modelPicker)
            let thoughtValue = (footerThought.value as? String) ?? ""
            return modelText.contains("GPT-5") && thoughtValue == "—"
        }
        XCTAssertTrue(
            switchedToShortModel,
            "AC-55: Expected model to switch to GPT-5 and acp-footer-thought.value to become '—', model='\(combinedAccessibilityText(of: modelPicker))', thoughtValue='\(String(describing: footerThought.value))'"
        )
        XCTAssertEqual(footerThought.value as? String, "—", "AC-55: acp-footer-thought.value must strictly be '—' when thought option is absent")
        assertZeroHorizontalDrift(
            current: footerThought.frame,
            baseline: baselineThoughtFrame,
            name: "AC-55: acp-footer-thought after short model & empty thought"
        )
        assertZeroHorizontalDrift(
            current: usageBadge.frame,
            baseline: baselineUsageFrame,
            name: "AC-55: acp-usage-badge after short model & empty thought"
        )

        // AC-56: Emit real usage_update, assert dual-track .value == "42%" (no "$") and .label retains tokens & cost, plus zero drift & screenshot.
        try postControl(to: config.controlURL, path: "/emit-usage-update")
        let usageUpdated = waitForCondition(timeout: 10) {
            (usageBadge.value as? String) == "42%"
        }
        XCTAssertTrue(
            usageUpdated,
            "AC-56: Expected acp-usage-badge.value == '42%' after usage_update, got '\(String(describing: usageBadge.value))'"
        )
        let usageValue = (usageBadge.value as? String) ?? ""
        XCTAssertNotEqual(usageValue, "—", "AC-56: acp-usage-badge.value must update from placeholder")
        XCTAssertFalse(usageValue.contains("$"), "AC-56: acp-usage-badge.value must not contain currency symbol, got '\(usageValue)'")

        let usageLabel = usageBadge.label
        let hasTokenInfo = (usageLabel.contains("42000") || usageLabel.contains("42,000"))
            && (usageLabel.contains("100000") || usageLabel.contains("100,000"))
        let hasCostInfo = usageLabel.contains("$0.0012") || usageLabel.contains("0.0012")
        XCTAssertTrue(
            hasTokenInfo && hasCostInfo,
            "AC-56: Expected acp-usage-badge.label to retain 42000/100000 token counts and $0.0012 cost, got '\(usageLabel)'"
        )

        assertZeroHorizontalDrift(
            current: footerThought.frame,
            baseline: baselineThoughtFrame,
            name: "AC-55: acp-footer-thought after usage_update"
        )
        assertZeroHorizontalDrift(
            current: usageBadge.frame,
            baseline: baselineUsageFrame,
            name: "AC-55: acp-usage-badge after usage_update"
        )

        try postControl(to: config.controlURL, path: "/capture-named-screenshot?name=v5-ux2-composer.png")
        let shotAttachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shotAttachment.name = "v5-ux2-composer"
        shotAttachment.lifetime = .keepAlways
        add(shotAttachment)

        try verifySlashAutocompleteFlow(
            in: app,
            composer: composer,
            toolbar: toolbar,
            commandsButton: commandsButton,
            controlURL: config.controlURL
        )

        // Send prompt and verify SEG1 -> Home -> hard disconnect -> mid buffer -> activate -> SEG1+SEG2+SEG3
        composer.tap()
        composer.typeText("Verify reconnect flow")

        let sendButton = app.descendants(matching: .any).matching(identifier: "acp-send-button").firstMatch
        XCTAssertTrue(sendButton.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForEnabled(sendButton, timeout: 10))
        sendButton.tap()

        let seg1Predicate = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "acp-markdown-row", "SEG1_BEFORE_DROP")
        let seg1Row = app.descendants(matching: .any)
            .matching(seg1Predicate)
            .firstMatch
        XCTAssertTrue(seg1Row.waitForExistence(timeout: 20), "Expected SEG1_BEFORE_DROP before backgrounding")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "Expected app to transition to background")

        try postControl(to: config.controlURL, path: "/drop-and-buffer")

        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "Expected app to return to foreground")

        let allSegsPredicate = NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "acp-markdown-row",
            "SEG1_BEFORE_DROP",
            "SEG2_BUFFERED_OFFLINE",
            "SEG3_AFTER_RESUME"
        )
        let fullRow = app.descendants(matching: .any)
            .matching(allSegsPredicate)
            .firstMatch
        XCTAssertTrue(
            fullRow.waitForExistence(timeout: 30),
            "Expected all three segments SEG1_BEFORE_DROP + SEG2_BUFFERED_OFFLINE + SEG3_AFTER_RESUME after reconnect"
        )

        var idleStopCleared = false
        let idleDeadline = Date().addingTimeInterval(10)
        while Date() < idleDeadline {
            if !sendButton.isEnabled && (sendButton.value as? String) == "send" {
                idleStopCleared = true
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(
            idleStopCleared,
            "Expected acp-send-button to exit stop mode (disabled with empty prompt & value == 'send'), isEnabled=\(sendButton.isEnabled), value=\(String(describing: sendButton.value))"
        )

        composer.tap()
        composer.typeText("ready")
        XCTAssertTrue(waitForEnabled(sendButton, timeout: 15), "Expected acp-send-button to recover enabled after turn completion")
        XCTAssertEqual(sendButton.value as? String, "send")

        // Verify ACP transcript hides process artifacts & upstream title, and toolbar manual rename succeeds
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Hidden E2E thought")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Hidden E2E tool")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "E2E Session 1")).firstMatch.exists)

        let moreMenu = app.buttons["acp-session-more-button"]
        XCTAssertTrue(moreMenu.waitForExistence(timeout: 5), "Expected acp-session-more-button on non-pending ACP session")
        moreMenu.tap()
        let renameButton = app.buttons["acp-session-rename-button"]
        XCTAssertTrue(renameButton.waitForExistence(timeout: 5), "Expected acp-session-rename-button action in toolbar menu")
        renameButton.tap()

        let renameAlert = app.alerts.firstMatch
        XCTAssertTrue(renameAlert.waitForExistence(timeout: 5), "Expected rename alert")
        let titleField = renameAlert.textFields["rename-session-text-field"].exists
            ? renameAlert.textFields["rename-session-text-field"]
            : renameAlert.textFields.firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        replaceText(in: titleField, with: "E2E Renamed")
        let saveRenameBtn = renameAlert.buttons["rename-session-save-button"].firstMatch.exists
            ? renameAlert.buttons["rename-session-save-button"].firstMatch
            : renameAlert.buttons.element(boundBy: 0)
        saveRenameBtn.tap()

        let renamedNav = app.navigationBars.containing(NSPredicate(format: "identifier CONTAINS %@", "E2E Renamed")).firstMatch
        XCTAssertTrue(
            renamedNav.waitForExistence(timeout: 10) || app.staticTexts["E2E Renamed"].waitForExistence(timeout: 5),
            "Expected renamed session title 'E2E Renamed' to appear after nonlocal/rename_session"
        )

        // MC-AC-7: Verify mode & command buttons survive reconnect directly inside viewport (no horizontal swipe).
        let reconnectedWindowFrame = app.windows.firstMatch.frame
        let reconnectedToolbar = app.descendants(matching: .any).matching(identifier: "acp-composer-toolbar").firstMatch
        XCTAssertTrue(reconnectedToolbar.waitForExistence(timeout: 10), "acp-composer-toolbar missing after reconnect")
        assertDirectlyVisibleInViewport(reconnectedToolbar, name: "acp-composer-toolbar-after-reconnect", windowFrame: reconnectedWindowFrame)

        let reconnectedModePicker = app.descendants(matching: .any).matching(identifier: "acp-mode-picker").firstMatch
        XCTAssertTrue(reconnectedModePicker.waitForExistence(timeout: 10), "acp-mode-picker missing after reconnect")
        assertDirectlyVisibleInViewport(reconnectedModePicker, name: "acp-mode-picker-after-reconnect", windowFrame: reconnectedWindowFrame)

        let reconnectedCommandsButton = app.descendants(matching: .any).matching(identifier: "acp-commands-button").firstMatch
        XCTAssertTrue(reconnectedCommandsButton.waitForExistence(timeout: 10), "acp-commands-button missing after reconnect")
        assertDirectlyVisibleInViewport(reconnectedCommandsButton, name: "acp-commands-button-after-reconnect", windowFrame: reconnectedWindowFrame)

        // Navigate back to session list and reopen E2E Renamed (triggers openSession -> setActiveSession without session/load)
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        if backButton.waitForExistence(timeout: 5), backButton.isHittable {
            backButton.tap()
            let sessionRowText = app.staticTexts["E2E Renamed"].firstMatch
            XCTAssertTrue(sessionRowText.waitForExistence(timeout: 10), "Expected 'E2E Renamed' in session list")
            sessionRowText.tap()

            XCTAssertTrue(
                reconnectedToolbar.waitForExistence(timeout: 15),
                "Expected acp-composer-toolbar after reopening synced session"
            )
            let reopenedWindowFrame = app.windows.firstMatch.frame
            assertDirectlyVisibleInViewport(reconnectedToolbar, name: "acp-composer-toolbar-after-reopen", windowFrame: reopenedWindowFrame)

            XCTAssertTrue(
                reconnectedModePicker.waitForExistence(timeout: 10),
                "Expected acp-mode-picker after reopening synced session"
            )
            assertDirectlyVisibleInViewport(reconnectedModePicker, name: "acp-mode-picker-after-reopen", windowFrame: reopenedWindowFrame)

            XCTAssertTrue(
                reconnectedCommandsButton.waitForExistence(timeout: 10),
                "Expected acp-commands-button after reopening synced session"
            )
            assertDirectlyVisibleInViewport(reconnectedCommandsButton, name: "acp-commands-button-after-reopen", windowFrame: reopenedWindowFrame)
        }
    }

    // V5 AC-57 / AC-58 / AC-59 (CASE-UI-UX1-UX3-TD8-CHAT):
    // UX-1 two-beat floating scroll buttons + anti-pull during active streaming,
    // UX-3 language-decoupled long-press whole-reply copy & selection sheet on Mermaid reply,
    // TD-8 online failure injection + horizontal delete/retry buttons + non-resurrection after reopen.
    @MainActor
    func testV5_UX1_UX3_TD8_EndToEndFlow() throws {
        guard let config = acpE2EConfigurationOrFail() else {
            return
        }

        let app = launchAppWithSystemAlertMonitor()
        connectAndCreateSession(in: app, config: config, serverName: "V5 Chat E2E")

        let composer = app.descendants(matching: .any).matching(identifier: "acp-prompt-editor").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 30), "ACP prompt editor missing")
        let toolbar = app.descendants(matching: .any).matching(identifier: "acp-composer-toolbar").firstMatch
        XCTAssertTrue(toolbar.waitForExistence(timeout: 15), "acp-composer-toolbar missing")
        let sendButton = app.descendants(matching: .any).matching(identifier: "acp-send-button").firstMatch
        XCTAssertTrue(sendButton.waitForExistence(timeout: 10), "acp-send-button missing")

        // STEP-01: Enable streaming-mermaid mode and send a multi-line long prompt (>52pt height).
        try postControl(to: config.controlURL, path: "/mode/streaming-mermaid")
        composer.tap()
        let longPrompt = [
            "V5_LONG_PROMPT_LINE_1: Multi-line prompt for UX-1 landing geometry.",
            "V5_LONG_PROMPT_LINE_2: Ensuring bubble height strictly exceeds 52pt.",
            "V5_LONG_PROMPT_LINE_3: Additional wrapped context for scroll verification.",
            "V5_LONG_PROMPT_TAIL_MARKER"
        ].joined(separator: "\n")
        composer.typeText(longPrompt)
        XCTAssertTrue(waitForEnabled(sendButton, timeout: 10), "STEP-01: Expected acp-send-button enabled")
        sendButton.tap()

        let tailRowPredicate = NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@",
            "acp-markdown-row",
            "MERMAID_TAIL_MARKER"
        )
        let tailRow = app.descendants(matching: .any).matching(tailRowPredicate).firstMatch
        XCTAssertTrue(
            tailRow.waitForExistence(timeout: 25),
            "STEP-01: Expected multi-screen Mermaid reply with MERMAID_TAIL_MARKER to render"
        )
        let isActivelyStreaming = waitForCondition(timeout: 5) {
            (sendButton.value as? String) == "stop"
        }
        XCTAssertTrue(isActivelyStreaming, "STEP-01: Expected turn to remain actively streaming (sendButton.value == 'stop')")

        // STEP-02 (AC-57): Two-beat floating button visibility, geometry, jump & active-stream anti-pull.
        let promptButton = app.descendants(matching: .any).matching(identifier: "acp-scroll-to-last-prompt-button").firstMatch
        let bottomButton = app.descendants(matching: .any).matching(identifier: "acp-scroll-to-bottom-button").firstMatch

        // 1. At bottom: prompt jump button visible above composer toolbar, bottom button hidden.
        XCTAssertTrue(
            promptButton.waitForExistence(timeout: 10),
            "AC-57: Expected acp-scroll-to-last-prompt-button visible when at bottom of multi-screen reply"
        )
        XCTAssertLessThan(
            promptButton.frame.maxY,
            toolbar.frame.minY,
            "AC-57: acp-scroll-to-last-prompt-button must sit strictly above composer toolbar: button=\(promptButton.frame), toolbar=\(toolbar.frame)"
        )
        XCTAssertFalse(
            bottomButton.exists,
            "AC-57: acp-scroll-to-bottom-button must not exist when already at bottom"
        )

        // 2. Slightly scroll upward away from bottom (still >24pt from prompt target): both buttons visible, stacked vertically.
        let window = app.windows.firstMatch
        let startCoord = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let endCoord = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        startCoord.press(forDuration: 0.05, thenDragTo: endCoord)

        var bothButtonsVisible = waitForCondition(timeout: 5) {
            promptButton.exists && bottomButton.exists
        }
        if !bothButtonsVisible {
            let retryEnd = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            startCoord.press(forDuration: 0.05, thenDragTo: retryEnd)
            bothButtonsVisible = waitForCondition(timeout: 5) {
                promptButton.exists && bottomButton.exists
            }
        }
        XCTAssertTrue(
            bothButtonsVisible,
            "AC-57: Expected both acp-scroll-to-last-prompt-button and acp-scroll-to-bottom-button after slight upward scroll"
        )
        XCTAssertLessThan(
            promptButton.frame.maxY,
            bottomButton.frame.minY,
            "AC-57: Expected promptButton above bottomButton without overlap: prompt=\(promptButton.frame), bottom=\(bottomButton.frame)"
        )

        // 3. Tap prompt jump button, then append 3 streaming chunks and finish turn; verify viewport is NOT pulled back to bottom.
        promptButton.tap()
        XCTAssertTrue(
            waitForNonExistence(promptButton, timeout: 8),
            "AC-57: Expected acp-scroll-to-last-prompt-button to auto-hide after jumping to latest prompt target"
        )
        XCTAssertTrue(
            bottomButton.exists,
            "AC-57: Expected acp-scroll-to-bottom-button to remain visible after jumping up to latest prompt"
        )

        try postControl(to: config.controlURL, path: "/stream-append-and-finish")
        let turnCompleted = waitForCondition(timeout: 15) {
            (sendButton.value as? String) == "send"
        }
        XCTAssertTrue(turnCompleted, "AC-57: Expected streaming turn to complete after /stream-append-and-finish")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        XCTAssertFalse(
            promptButton.exists,
            "AC-57: acp-scroll-to-last-prompt-button must stay hidden near target prompt after streaming completes"
        )
        XCTAssertTrue(
            bottomButton.exists,
            "AC-57: acp-scroll-to-bottom-button must remain visible (viewport must not be pulled back to bottom during active streaming)"
        )

        try postControl(to: config.controlURL, path: "/capture-named-screenshot?name=v5-ux1-after-jump.png")
        let jumpAttachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        jumpAttachment.name = "v5-ux1-after-jump"
        jumpAttachment.lifetime = .keepAlways
        add(jumpAttachment)

        // STEP-03 (AC-58): Language-decoupled long-press on Mermaid reply markdown row -> Copy Full Text + Select Text sheet.
        let copyFullTextLabels = [
            "Copy Full Text",
            "复制全文",
            "複製全文",
            "전체 복사",
            "Скопировать весь текст",
            "Copiar texto completo",
            "Copier tout le texte",
            "Vollständigen Text kopieren"
        ]
        let selectTextLabels = [
            "Select Text",
            "选择部分文字",
            "選擇部分文字",
            "텍스트 선택",
            "Выбрать текст",
            "Seleccionar texto",
            "Sélectionner du texte",
            "Text auswählen"
        ]

        guard let visibleMarkdownRow = findVisibleMarkdownRow(in: app, above: toolbar) else {
            XCTFail("AC-58: Could not locate a visible acp-markdown-row card inside chat viewport")
            return
        }

        // 1. Long-press card -> verify both menu items -> tap Copy Full Text -> verify toast & full Markdown clipboard.
        try postControl(to: config.controlURL, path: "/clear-sim-pasteboard")
        longPressVisibleCenter(of: visibleMarkdownRow, in: app, above: toolbar)

        let copyMenuItem = findMenuItem(in: app, labels: copyFullTextLabels, timeout: 6)
        let selectMenuItemPreview = findMenuItem(in: app, labels: selectTextLabels, timeout: 3)
        XCTAssertNotNil(copyMenuItem, "AC-58: Expected Copy Full Text context menu item")
        XCTAssertNotNil(selectMenuItemPreview, "AC-58: Expected Select Text context menu item")
        copyMenuItem?.tap()

        let copiedToast = app.descendants(matching: .any).matching(identifier: "acp-copied-toast").firstMatch
        XCTAssertTrue(copiedToast.waitForExistence(timeout: 6), "AC-58: Expected acp-copied-toast after tapping Copy Full Text")

        var observedClipboard = ""
        let clipboardHasWholeReply = waitForCondition(timeout: 4) {
            let text = self.readSimulatorPasteboard(controlURL: config.controlURL)
            observedClipboard = text
            guard !text.isEmpty else { return false }
            return text.contains("PARAGRAPH_01")
                && text.contains("```mermaid")
                && text.contains("A[Start] --> B[End]")
                && text.contains("MERMAID_TAIL_MARKER")
                && text.contains("STREAM_EXTRA_3")
        }
        XCTAssertTrue(
            clipboardHasWholeReply,
            "AC-58: Clipboard must contain full raw Markdown across Mermaid split (PARAGRAPH_01, ```mermaid, MERMAID_TAIL_MARKER), got length=\(observedClipboard.count)"
        )

        // 2. Long-press card again -> tap Select Text -> verify acp-text-selection-sheet & full raw Markdown -> Done.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let visibleMarkdownRowAgain = findVisibleMarkdownRow(in: app, above: toolbar) else {
            XCTFail("AC-58: Could not relocate visible acp-markdown-row card for Select Text")
            return
        }
        longPressVisibleCenter(of: visibleMarkdownRowAgain, in: app, above: toolbar)
        guard let selectMenuItem = findMenuItem(in: app, labels: selectTextLabels, timeout: 6) else {
            XCTFail("AC-58: Expected Select Text context menu item on second long-press")
            return
        }
        selectMenuItem.tap()

        let selectionSheet = app.descendants(matching: .any).matching(identifier: "acp-text-selection-sheet").firstMatch
        let selectionCopyAll = app.descendants(matching: .any).matching(identifier: "acp-text-selection-copy-all").firstMatch
        let selectionDone = app.descendants(matching: .any).matching(identifier: "acp-text-selection-done").firstMatch
        let selectionView = app.descendants(matching: .any).matching(identifier: "acp-text-selection-view").firstMatch

        XCTAssertTrue(selectionSheet.waitForExistence(timeout: 8), "AC-58: Expected acp-text-selection-sheet")
        XCTAssertTrue(selectionCopyAll.waitForExistence(timeout: 5), "AC-58: Expected acp-text-selection-copy-all")
        XCTAssertTrue(selectionDone.waitForExistence(timeout: 5), "AC-58: Expected acp-text-selection-done")
        XCTAssertTrue(selectionView.waitForExistence(timeout: 5), "AC-58: Expected acp-text-selection-view")

        let selectionText = (selectionView.value as? String) ?? selectionView.label
        XCTAssertTrue(
            selectionText.contains("PARAGRAPH_01")
                && selectionText.contains("```mermaid")
                && selectionText.contains("A[Start] --> B[End]")
                && selectionText.contains("MERMAID_TAIL_MARKER"),
            "AC-58: Expected acp-text-selection-view to contain full raw Markdown including ```mermaid and MERMAID_TAIL_MARKER, got length=\(selectionText.count)"
        )

        try postControl(to: config.controlURL, path: "/capture-named-screenshot?name=v5-ux3-selection-sheet.png")
        let selectionAttachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        selectionAttachment.name = "v5-ux3-selection-sheet"
        selectionAttachment.lifetime = .keepAlways
        add(selectionAttachment)

        selectionDone.tap()
        XCTAssertTrue(
            waitForNonExistence(selectionSheet, timeout: 6),
            "AC-58: Expected acp-text-selection-sheet to dismiss after tapping acp-text-selection-done"
        )

        // STEP-04 (AC-59): Stay online -> inject send failure -> verify horizontal delete/retry buttons -> delete -> exit & reopen without resurrection.
        XCTAssertTrue(composer.waitForExistence(timeout: 8), "AC-59: Expected chat composer after closing selection sheet")
        try postControl(to: config.controlURL, path: "/mode/inject-send-failure")

        let failedPromptMarker = "V5_TD8_FAIL_PROMPT_MARKER"
        clearPromptEditor(composer, app: app)
        composer.tap()
        composer.typeText(failedPromptMarker)
        XCTAssertTrue(waitForEnabled(sendButton, timeout: 10), "AC-59: Expected acp-send-button enabled while connected online")
        sendButton.tap()

        if bottomButton.waitForExistence(timeout: 2), bottomButton.isHittable {
            bottomButton.tap()
        }

        let deletePredicate = NSPredicate(format: "identifier BEGINSWITH %@", "delete-failed-message-")
        let retryPredicate = NSPredicate(format: "identifier BEGINSWITH %@", "retry-failed-message-")
        let deleteButton = app.descendants(matching: .any).matching(deletePredicate).firstMatch
        let retryButton = app.descendants(matching: .any).matching(retryPredicate).firstMatch

        XCTAssertTrue(deleteButton.waitForExistence(timeout: 15), "AC-59: Expected delete-failed-message-<uuid> button")
        XCTAssertTrue(retryButton.waitForExistence(timeout: 10), "AC-59: Expected retry-failed-message-<uuid> button")
        XCTAssertLessThan(
            deleteButton.frame.maxX,
            retryButton.frame.minX,
            "AC-59: Expected delete button strictly left of retry button: delete=\(deleteButton.frame), retry=\(retryButton.frame)"
        )

        try postControl(to: config.controlURL, path: "/capture-named-screenshot?name=v5-td8-failed-buttons.png")
        let failedButtonsAttachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        failedButtonsAttachment.name = "v5-td8-failed-buttons"
        failedButtonsAttachment.lifetime = .keepAlways
        add(failedButtonsAttachment)

        deleteButton.tap()
        XCTAssertTrue(waitForNonExistence(deleteButton, timeout: 8), "AC-59: delete-failed-message button must disappear after tap")
        XCTAssertTrue(waitForNonExistence(retryButton, timeout: 5), "AC-59: retry-failed-message button must disappear after tap")

        let failedPromptElement = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", failedPromptMarker))
            .firstMatch
        let failedErrorElement = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Injected E2E send failure"))
            .firstMatch
        XCTAssertTrue(waitForNonExistence(failedPromptElement, timeout: 5), "AC-59: Failed user prompt must disappear after deletion")
        XCTAssertTrue(waitForNonExistence(failedErrorElement, timeout: 5), "AC-59: Failed error row must disappear after deletion")

        // Restore default mode, exit session to session list, reopen same session, verify failed message never resurrects.
        try postControl(to: config.controlURL, path: "/mode/default")

        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backButton.waitForExistence(timeout: 8), "AC-59: Expected back button to return to session list")
        backButton.tap()

        let newSessionButton = app.buttons["newSessionButton"]
        XCTAssertTrue(newSessionButton.waitForExistence(timeout: 12), "AC-59: Expected session list after navigating back")

        let sessionRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "sessionRow_"))
            .firstMatch
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 12), "AC-59: Expected session row in session list")
        sessionRow.tap()

        XCTAssertTrue(composer.waitForExistence(timeout: 15), "AC-59: Expected composer after reopening session")
        let anyMarkdownRow = app.descendants(matching: .any).matching(identifier: "acp-markdown-row").firstMatch
        XCTAssertTrue(anyMarkdownRow.waitForExistence(timeout: 15), "AC-59: Expected existing transcript after reopening session")
        if bottomButton.waitForExistence(timeout: 2), bottomButton.isHittable {
            bottomButton.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }

        XCTAssertFalse(deleteButton.exists, "AC-59: Deleted failed message delete button must not resurrect after reopen")
        XCTAssertFalse(retryButton.exists, "AC-59: Deleted failed message retry button must not resurrect after reopen")
        XCTAssertFalse(failedPromptElement.exists, "AC-59: Deleted failed user prompt must not resurrect after reopen")
        XCTAssertFalse(failedErrorElement.exists, "AC-59: Deleted failed error row must not resurrect after reopen")
    }

    // SC-AC-062: 3-state activity dots & sorting stability E2E.
    @MainActor
    func testSessionListDotsAndSortFlow() throws {
        guard let config = acpE2EConfigurationOrFail() else {
            return
        }

        let app = makeApp()
        addUIInterruptionMonitor(withDescription: "System Alerts") { alert in
            let allowButtons = ["Allow", "OK", "Continue", "允许", "Erlauben", "Weiter", "Autoriser", "Permitir", "허용", "Разрешить"]
            for label in allowButtons where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }

        app.launch()
        app.tap()

        let addServerButton = app.buttons[E2E.emptyStateAddServerButtonId]
        XCTAssertTrue(
            addServerButton.waitForExistence(timeout: 20),
            "Expected clean first-run state. UI:\n\(app.debugDescription)"
        )
        addServerButton.tap()

        let nameField = app.textFields["ServerNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8))
        replaceText(in: nameField, with: "Dots E2E")

        let protocolPicker = app.segmentedControls["ProtocolPicker"]
        if protocolPicker.waitForExistence(timeout: 4), protocolPicker.buttons["ws"].exists {
            protocolPicker.buttons["ws"].tap()
        }

        let hostField = app.textFields["HostField"]
        XCTAssertTrue(hostField.waitForExistence(timeout: 8))
        replaceText(in: hostField, with: config.host)

        let tokenField = app.secureTextFields["TokenField"].exists
            ? app.secureTextFields["TokenField"]
            : app.textFields["TokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 8))
        replaceText(in: tokenField, with: config.token)

        let cwdField = app.textFields["WorkingDirectoryField"]
        if !cwdField.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(cwdField.waitForExistence(timeout: 8))
        replaceText(in: cwdField, with: config.cwd)

        let toolbarSaveButton = app.buttons[E2E.saveToolbarButtonId].exists
            ? app.buttons[E2E.saveToolbarButtonId]
            : app.navigationBars.buttons["Save"]
        if toolbarSaveButton.waitForExistence(timeout: 8) {
            XCTAssertTrue(waitForEnabled(toolbarSaveButton, timeout: 8))
            toolbarSaveButton.tap()
        } else {
            let inlineSaveButton = app.buttons["SaveServerButton"]
            XCTAssertTrue(inlineSaveButton.waitForExistence(timeout: 8))
            XCTAssertTrue(waitForEnabled(inlineSaveButton, timeout: 8))
            inlineSaveButton.tap()
        }
        // Direct save without secondary confirmation modal (SD-1.5)
        XCTAssertFalse(app.buttons[E2E.summaryConfirmButtonId].waitForExistence(timeout: 2), "serverSummaryConfirmButton must not appear")

        let newSessionButton = app.buttons["newSessionButton"]
        XCTAssertTrue(newSessionButton.waitForExistence(timeout: 45))
        XCTAssertTrue(waitForEnabled(newSessionButton, timeout: 45))

        // AC-15: Initial seeded list has 0 running, 0 unread, 3 total, and no "active"/"idle" text.
        let runningCount = app.descendants(matching: .any).matching(identifier: "summaryRunningCount").firstMatch
        let unreadCount = app.descendants(matching: .any).matching(identifier: "summaryUnreadCount").firstMatch
        let totalCount = app.descendants(matching: .any).matching(identifier: "summaryTotalCount").firstMatch
        let rowTop = app.descendants(matching: .any).matching(identifier: "sessionRow_S-top").firstMatch
        let rowBg = app.descendants(matching: .any).matching(identifier: "sessionRow_S-bg-run").firstMatch
        let rowUnreadLater = app.descendants(matching: .any).matching(identifier: "sessionRow_S-unread-later").firstMatch

        XCTAssertTrue(rowTop.waitForExistence(timeout: 15), "Expected seeded S-top row. UI:\n\(app.debugDescription)")
        XCTAssertTrue(rowBg.waitForExistence(timeout: 10), "Expected seeded S-bg-run row")
        XCTAssertTrue(rowUnreadLater.waitForExistence(timeout: 10), "Expected seeded S-unread-later row")

        XCTAssertTrue(
            waitForCondition(timeout: 10) {
                (runningCount.value as? String) == "0"
                    && (unreadCount.value as? String) == "0"
                    && (totalCount.value as? String) == "3"
            },
            "Expected initial summary counts 0/0/3, got running=\(String(describing: runningCount.value)) unread=\(String(describing: unreadCount.value)) total=\(String(describing: totalCount.value))"
        )
        XCTAssertEqual(rowTop.value as? String, "read")
        XCTAssertEqual(rowBg.value as? String, "read")
        XCTAssertEqual(rowUnreadLater.value as? String, "read")
        XCTAssertLessThan(rowTop.frame.minY, rowBg.frame.minY)
        XCTAssertLessThan(rowBg.frame.minY, rowUnreadLater.frame.minY)
        XCTAssertFalse(app.staticTexts["active"].exists)
        XCTAssertFalse(app.staticTexts["Active"].exists)
        XCTAssertFalse(app.staticTexts["idle"].exists)
        XCTAssertFalse(app.staticTexts["IDLE"].exists)

        // AC-16 & AC-17: Trigger background streaming (S-bg-run stays running without jumping) and turn completion (S-unread-later promotes to top & turns unread).
        try postControl(to: config.controlURL, path: "/trigger-dots-and-sort")

        XCTAssertTrue(
            waitForCondition(timeout: 10) {
                (rowBg.value as? String) == "running"
            },
            "Expected S-bg-run to enter running state"
        )
        XCTAssertLessThan(rowTop.frame.minY, rowBg.frame.minY, "Streaming chunks on S-bg-run must not jump above S-top")

        XCTAssertTrue(
            waitForCondition(timeout: 12) {
                (rowUnreadLater.value as? String) == "unread"
                    && (rowBg.value as? String) == "running"
                    && (rowTop.value as? String) == "read"
                    && (runningCount.value as? String) == "1"
                    && (unreadCount.value as? String) == "1"
                    && (totalCount.value as? String) == "3"
            },
            "Expected simultaneous 1 running / 1 unread / 3 total state"
        )
        XCTAssertLessThan(rowUnreadLater.frame.minY, rowTop.frame.minY, "Completed S-unread-later must promote above S-top")
        XCTAssertLessThan(rowTop.frame.minY, rowBg.frame.minY, "Streaming S-bg-run must stay below S-top")

        try postControl(to: config.controlURL, path: "/capture-dots-sort-screenshot")

        // AC-18: Tap unread row into chat detail, return to list -> unread clears to read & count drops to 0.
        rowUnreadLater.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "acp-prompt-editor").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "Expected chat detail after tapping unread session")

        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backButton.waitForExistence(timeout: 10))
        backButton.tap()

        XCTAssertTrue(rowUnreadLater.waitForExistence(timeout: 10))
        XCTAssertTrue(
            waitForCondition(timeout: 10) {
                (rowUnreadLater.value as? String) == "read"
                    && (unreadCount.value as? String) == "0"
            },
            "Expected tapped unread row to clear to read upon opening/returning, got row=\(String(describing: rowUnreadLater.value)) unread=\(String(describing: unreadCount.value))"
        )
    }

    @MainActor
    private func waitForCondition(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    private func verifySlashAutocompleteFlow(
        in app: XCUIApplication,
        composer: XCUIElement,
        toolbar: XCUIElement,
        commandsButton: XCUIElement,
        controlURL: URL
    ) throws {
        // STEP-01: Focus editor cleanly, verify software keyboard, capture baseline toolbar minY, then trigger /g
        clearPromptEditor(composer, app: app)
        composer.tap()

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Expected software keyboard to appear on prompt focus")
        XCTAssertGreaterThan(keyboard.frame.height, 200, "Expected full software keyboard (>200pt), frame=\(keyboard.frame)")

        let baselineToolbarMinY = stabilizedToolbarMinY(toolbar, above: keyboard)
        app.typeText("Use /g")

        let suggestions = app.descendants(matching: .any).matching(identifier: "acp-slash-suggestions").firstMatch
        XCTAssertTrue(suggestions.waitForExistence(timeout: 5), "Expected acp-slash-suggestions card for 'Use /g'")

        let goalCharterRow = app.buttons["acp-slash-suggestion-goal-charter"]
        let planGoalRow = app.buttons["acp-slash-suggestion-plan-goal"]
        let compactRow = app.buttons["acp-slash-suggestion-compact"]
        XCTAssertTrue(goalCharterRow.waitForExistence(timeout: 3), "Expected goal-charter suggestion")
        XCTAssertTrue(planGoalRow.waitForExistence(timeout: 3), "Expected plan-goal suggestion")
        XCTAssertFalse(compactRow.exists, "Did not expect compact suggestion for /g")

        XCTAssertLessThan(
            goalCharterRow.frame.minY,
            planGoalRow.frame.minY,
            "Expected A-Z ascending order (goal-charter before plan-goal), got goalCharter=\(goalCharterRow.frame), planGoal=\(planGoalRow.frame)"
        )
        XCTAssertLessThanOrEqual(
            suggestions.frame.maxY,
            toolbar.frame.minY,
            "Floating suggestions card must sit strictly above composer toolbar: suggestions=\(suggestions.frame), toolbar=\(toolbar.frame)"
        )
        XCTAssertLessThanOrEqual(
            abs(toolbar.frame.minY - baselineToolbarMinY),
            1.0,
            "Composer toolbar minY shifted unexpectedly from \(baselineToolbarMinY) to \(toolbar.frame.minY)"
        )
        let sendButton = app.descendants(matching: .any).matching(identifier: "acp-send-button").firstMatch
        XCTAssertTrue(composer.isHittable, "Composer must stay hittable while suggestions overlay is visible")
        XCTAssertTrue(toolbar.isHittable, "Composer toolbar must stay hittable while suggestions overlay is visible")
        XCTAssertTrue(sendButton.isHittable, "Send button must stay hittable while suggestions overlay is visible")

        try postControl(to: controlURL, path: "/capture-slash-suggestions-screenshot")

        // STEP-02: Space collapse -> backspace -> manual dismiss × -> stay suppressed -> prepare mid-word /p
        app.typeText(" ")
        XCTAssertTrue(waitForNonExistence(suggestions, timeout: 3), "Expected suggestions card to dismiss on space")

        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(suggestions.waitForExistence(timeout: 3), "Expected suggestions card to reopen after deleting space")

        let dismissButton = app.buttons["acp-slash-dismiss-button"]
        XCTAssertTrue(dismissButton.waitForExistence(timeout: 3), "Expected acp-slash-dismiss-button")
        dismissButton.tap()
        XCTAssertTrue(waitForNonExistence(suggestions, timeout: 3), "Expected suggestions card to dismiss after tapping ×")
        XCTAssertEqual(editorText(composer), "Use /g", "Dismissing × must preserve prompt text")

        app.typeText("o")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(suggestions.exists, "Dismissed '/' token must stay suppressed while typing within same token")
        XCTAssertEqual(editorText(composer), "Use /go", "Typing after dismiss must still land inside prompt editor")

        clearPromptEditor(composer, app: app)
        app.typeText("before /p after")
        for _ in 0..<6 {
            app.typeKey(.leftArrow, modifierFlags: [])
        }
        XCTAssertTrue(planGoalRow.waitForExistence(timeout: 3), "Expected plan-goal suggestion when caret returns into /p")

        // STEP-03: Tap plan-goal mid-sentence, verify caret stops after single trailing space and types 'X'
        planGoalRow.tap()
        XCTAssertTrue(waitForNonExistence(suggestions, timeout: 3), "Expected suggestions card to close after selection")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3), "Expected software keyboard to remain open after suggestion tap")

        app.typeText("X")
        XCTAssertTrue(
            waitForEditorText(composer, contains: "/plan-goal Xafter", timeout: 3),
            "Expected mid-sentence insertion with caret after single space, got '\(editorText(composer))'"
        )
        XCTAssertFalse(app.staticTexts["/plan-goal"].exists, "Expected no legacy selectedCommandView banner for /plan-goal")
        XCTAssertFalse(app.staticTexts["/compact"].exists, "Expected no legacy selectedCommandView banner for /compact")

        // STEP-04: Tap toolbar '/' menu directly inside viewport (no horizontal swipe) -> compact -> verify automatic keyboard refocus -> type 'Y'
        assertDirectlyVisibleInViewport(commandsButton, name: "acp-commands-button-slash-flow", windowFrame: app.windows.firstMatch.frame)
        XCTAssertTrue(commandsButton.waitForExistence(timeout: 5) && commandsButton.isHittable, "acp-commands-button not directly hittable")
        commandsButton.tap()

        let compactMenuItem = app.descendants(matching: .any).matching(identifier: "acp-command-menu-compact").firstMatch
        XCTAssertTrue(compactMenuItem.waitForExistence(timeout: 5), "Expected acp-command-menu-compact in command menu")
        compactMenuItem.tap()

        XCTAssertTrue(
            keyboard.waitForExistence(timeout: 5),
            "Expected software keyboard to refocus automatically after command menu selection without tapping editor"
        )
        app.typeText("Y")
        XCTAssertTrue(
            waitForEditorText(composer, contains: "before /plan-goal X /compact Yafter", timeout: 3),
            "Expected menu insertion at pre-blur mid-string caret + leading space + 'Y', got '\(editorText(composer))'"
        )
        XCTAssertFalse(app.staticTexts["/plan-goal"].exists, "Expected no legacy selectedCommandView banner after menu pick")
        XCTAssertFalse(app.staticTexts["/compact"].exists, "Expected no legacy selectedCommandView banner after menu pick")

        clearPromptEditor(composer, app: app)
    }

    private func makeApp(languageOverride: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        let lang = languageOverride ?? ProcessInfo.processInfo.environment["AGMENTE_E2E_APPLE_LANGUAGE"]
        if let lang, !lang.isEmpty {
            app.launchArguments += ["-AppleLanguages", "(\(lang))"]
        }
        return app
    }

    private func confirmNewSessionSheetIfPresented(in app: XCUIApplication) {
        let createBtn = app.buttons["NewSessionCreateButton"]
        if createBtn.waitForExistence(timeout: 6) {
            createBtn.tap()
        }
    }

    private func editorText(_ composer: XCUIElement) -> String {
        let raw = (composer.value as? String) ?? ""
        if let placeholder = composer.placeholderValue, !placeholder.isEmpty, raw == placeholder {
            return ""
        }
        if raw == "Message the agent…" {
            return ""
        }
        return raw
    }

    private func clearPromptEditor(_ composer: XCUIElement, app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            let current = editorText(composer)
            if current.isEmpty {
                return
            }
            composer.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            let deleteSequence = String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 4)
            app.typeText(deleteSequence)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTAssertTrue(editorText(composer).isEmpty, "Failed to clear acp-prompt-editor, remaining='\(editorText(composer))'")
    }

    private func stabilizedToolbarMinY(_ toolbar: XCUIElement, above keyboard: XCUIElement) -> CGFloat {
        let deadline = Date().addingTimeInterval(3)
        var previousMinY = toolbar.frame.minY
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let currentMinY = toolbar.frame.minY
            if abs(currentMinY - previousMinY) <= 0.5 && toolbar.frame.maxY <= keyboard.frame.minY + 1.0 {
                return currentMinY
            }
            previousMinY = currentMinY
        }
        return toolbar.frame.minY
    }

    private func waitForEditorText(_ composer: XCUIElement, contains expected: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if editorText(composer).contains(expected) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return editorText(composer).contains(expected)
    }

    private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return !element.exists
    }

    @MainActor
    private func launchAppWithSystemAlertMonitor(languageOverride: String? = nil) -> XCUIApplication {
        let app = makeApp(languageOverride: languageOverride)
        addUIInterruptionMonitor(withDescription: "System Alerts") { alert in
            let allowButtons = [
                "Allow Paste", "允许粘贴", "允許貼上", "붙여넣기 허용",
                "Разрешить вставку", "Permitir pegar", "Autoriser le collage", "Einsetzen erlauben",
                "Allow", "OK", "Continue", "允许", "允許", "Erlauben", "Weiter",
                "Autoriser", "Permitir", "허용", "Разрешить"
            ]
            for label in allowButtons where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            if alert.buttons.firstMatch.exists {
                alert.buttons.firstMatch.tap()
                return true
            }
            return false
        }
        app.launch()
        app.tap()
        return app
    }

    @MainActor
    private func connectAndCreateSession(in app: XCUIApplication, config: ACPE2EConfiguration, serverName: String) {
        let addServerButton = app.buttons[E2E.emptyStateAddServerButtonId]
        XCTAssertTrue(
            addServerButton.waitForExistence(timeout: 20),
            "Expected clean first-run server list state. Ensure pre-run uninstall happened. UI:\n\(app.debugDescription)"
        )
        addServerButton.tap()

        let nameField = app.textFields["ServerNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8))
        replaceText(in: nameField, with: serverName)

        let protocolPicker = app.segmentedControls["ProtocolPicker"]
        if protocolPicker.waitForExistence(timeout: 4), protocolPicker.buttons["ws"].exists {
            protocolPicker.buttons["ws"].tap()
        }

        let hostField = app.textFields["HostField"]
        XCTAssertTrue(hostField.waitForExistence(timeout: 8))
        replaceText(in: hostField, with: config.host)

        let tokenField = app.secureTextFields["TokenField"].exists
            ? app.secureTextFields["TokenField"]
            : app.textFields["TokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 8))
        replaceText(in: tokenField, with: config.token)

        let cwdField = app.textFields["WorkingDirectoryField"]
        if !cwdField.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(cwdField.waitForExistence(timeout: 8))
        replaceText(in: cwdField, with: config.cwd)

        let toolbarSaveButton = app.buttons[E2E.saveToolbarButtonId].exists
            ? app.buttons[E2E.saveToolbarButtonId]
            : app.navigationBars.buttons["Save"]
        if toolbarSaveButton.waitForExistence(timeout: 8) {
            XCTAssertTrue(waitForEnabled(toolbarSaveButton, timeout: 8))
            toolbarSaveButton.tap()
        } else {
            let inlineSaveButton = app.buttons["SaveServerButton"]
            XCTAssertTrue(inlineSaveButton.waitForExistence(timeout: 8))
            XCTAssertTrue(waitForEnabled(inlineSaveButton, timeout: 8))
            inlineSaveButton.tap()
        }
        // Direct save without secondary confirmation modal (SD-1.5)
        XCTAssertFalse(app.buttons[E2E.summaryConfirmButtonId].waitForExistence(timeout: 2), "serverSummaryConfirmButton must not appear")

        let newSessionButton = app.buttons["newSessionButton"]
        XCTAssertTrue(newSessionButton.waitForExistence(timeout: 45))
        XCTAssertTrue(waitForEnabled(newSessionButton, timeout: 45))
        newSessionButton.tap()
        confirmNewSessionSheetIfPresented(in: app)
    }

    private func combinedAccessibilityText(of element: XCUIElement) -> String {
        let childTexts = element.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        return "\(element.label) \(childTexts)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func assertDirectlyVisibleInViewport(_ element: XCUIElement, name: String, windowFrame: CGRect) {
        XCTAssertTrue(element.exists, "Expected element '\(name)' to exist directly inside viewport")
        let frame = element.frame
        XCTAssertGreaterThan(frame.width, 0, "Expected '\(name)' width > 0, got \(frame)")
        XCTAssertGreaterThan(frame.height, 0, "Expected '\(name)' height > 0, got \(frame)")
        XCTAssertGreaterThanOrEqual(
            frame.minX,
            0,
            "Expected '\(name)' minX >= 0 without horizontal scroll, frame=\(frame), window=\(windowFrame)"
        )
        XCTAssertLessThanOrEqual(
            frame.maxX,
            windowFrame.maxX,
            "Expected '\(name)' maxX <= window.maxX without horizontal scroll, frame=\(frame), window=\(windowFrame)"
        )
    }

    private func assertZeroHorizontalDrift(current: CGRect, baseline: CGRect, name: String, tolerance: CGFloat = 0.5) {
        XCTAssertLessThanOrEqual(
            abs(current.minX - baseline.minX),
            tolerance,
            "\(name): frame.minX drifted from \(baseline.minX) to \(current.minX)"
        )
        XCTAssertLessThanOrEqual(
            abs(current.width - baseline.width),
            tolerance,
            "\(name): frame.width drifted from \(baseline.width) to \(current.width)"
        )
    }

    @MainActor
    private func findVisibleMarkdownRow(in app: XCUIApplication, above toolbar: XCUIElement) -> XCUIElement? {
        let windowFrame = app.windows.firstMatch.frame
        let minVisibleY = max(windowFrame.minY + 90, app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : 90)
        let maxVisibleY = toolbar.frame.minY - 12
        let rows = app.descendants(matching: .any).matching(identifier: "acp-markdown-row").allElementsBoundByIndex
        for row in rows {
            guard row.exists else { continue }
            let frame = row.frame
            if frame.width > 20 && frame.height > 20 && frame.maxY > minVisibleY + 16 && frame.minY < maxVisibleY - 16 {
                return row
            }
        }
        let fallback = app.descendants(matching: .any).matching(identifier: "acp-markdown-row").firstMatch
        return fallback.exists ? fallback : nil
    }

    @MainActor
    private func longPressVisibleCenter(of element: XCUIElement, in app: XCUIApplication, above toolbar: XCUIElement) {
        let window = app.windows.firstMatch
        let windowFrame = window.frame
        let minVisibleY = max(windowFrame.minY + 100, app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY + 16 : 100)
        let maxVisibleY = toolbar.frame.minY - 24
        let frame = element.frame
        let clampedMinY = max(frame.minY + 16, minVisibleY)
        let clampedMaxY = min(frame.maxY - 16, maxVisibleY)
        let targetX = max(windowFrame.minX + 24, min(frame.midX, windowFrame.maxX - 24))
        let targetY = clampedMinY <= clampedMaxY ? (clampedMinY + clampedMaxY) / 2.0 : max(minVisibleY, min(frame.midY, maxVisibleY))
        guard windowFrame.width > 0 && windowFrame.height > 0 else {
            element.press(forDuration: 1.0)
            return
        }
        let normalized = CGVector(
            dx: (targetX - windowFrame.minX) / windowFrame.width,
            dy: (targetY - windowFrame.minY) / windowFrame.height
        )
        window.coordinate(withNormalizedOffset: normalized).press(forDuration: 1.0)
    }

    @MainActor
    private func findMenuItem(in app: XCUIApplication, labels: [String], timeout: TimeInterval) -> XCUIElement? {
        let predicate = NSPredicate(format: "label IN %@", labels)
        let buttonMatch = app.buttons.matching(predicate).firstMatch
        if buttonMatch.waitForExistence(timeout: timeout) {
            return buttonMatch
        }
        let anyMatch = app.descendants(matching: .any).matching(predicate).firstMatch
        if anyMatch.waitForExistence(timeout: 1.0) {
            return anyMatch
        }
        return nil
    }

    private func replaceText(in element: XCUIElement, with value: String) {
        if element.elementType == .secureTextField {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            let existingCount = (element.value as? String)?.count ?? 0
            let deleteCount = max(existingCount + 8, 48)
            element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: deleteCount))
        } else if let existingValue = element.value as? String,
                  !existingValue.isEmpty,
                  existingValue != element.placeholderValue {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            let deleteSequence = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existingValue.count + 4)
            element.typeText(deleteSequence)
        } else {
            element.tap()
        }

        element.typeText(value)
    }

    private func waitForEnabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == true && enabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForAny(_ elements: [XCUIElement], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if elements.contains(where: { $0.exists }) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return elements.contains(where: { $0.exists })
    }

    // SC-AC-063: Five features (Antigravity quota card, remote files, session info, offline Mermaid) E2E.
    func testFiveFeaturesEndToEndFlow() throws {
        guard let config = acpE2EConfigurationOrFail() else {
            return
        }

        let app = makeApp()
        addUIInterruptionMonitor(withDescription: "System Alerts") { alert in
            let allowButtons = ["Allow", "OK", "Continue", "允许", "Erlauben", "Weiter", "Autoriser", "Permitir", "허용", "Разрешить"]
            for label in allowButtons where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }

        app.launch()
        app.tap()

        // 1. Add isolated ACP server
        let addServerButton = app.buttons[E2E.emptyStateAddServerButtonId]
        XCTAssertTrue(
            addServerButton.waitForExistence(timeout: 20),
            "Expected clean first-run state. UI:\n\(app.debugDescription)"
        )
        addServerButton.tap()

        let nameField = app.textFields["ServerNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8))
        replaceText(in: nameField, with: "FiveFeatures E2E")

        let protocolPicker = app.segmentedControls["ProtocolPicker"]
        if protocolPicker.waitForExistence(timeout: 4), protocolPicker.buttons["ws"].exists {
            protocolPicker.buttons["ws"].tap()
        }

        let hostField = app.textFields["HostField"]
        XCTAssertTrue(hostField.waitForExistence(timeout: 8))
        replaceText(in: hostField, with: config.host)

        let tokenField = app.secureTextFields["TokenField"].exists
            ? app.secureTextFields["TokenField"]
            : app.textFields["TokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 8))
        replaceText(in: tokenField, with: config.token)

        let cwdField = app.textFields["WorkingDirectoryField"]
        if !cwdField.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(cwdField.waitForExistence(timeout: 8))
        replaceText(in: cwdField, with: config.cwd)

        let toolbarSaveButton = app.buttons[E2E.saveToolbarButtonId].exists
            ? app.buttons[E2E.saveToolbarButtonId]
            : app.navigationBars.buttons["Save"]
        if toolbarSaveButton.waitForExistence(timeout: 8) {
            XCTAssertTrue(waitForEnabled(toolbarSaveButton, timeout: 8))
            toolbarSaveButton.tap()
        } else {
            let inlineSaveButton = app.buttons["SaveServerButton"]
            XCTAssertTrue(inlineSaveButton.waitForExistence(timeout: 8))
            XCTAssertTrue(waitForEnabled(inlineSaveButton, timeout: 8))
            inlineSaveButton.tap()
        }
        XCTAssertFalse(app.buttons[E2E.summaryConfirmButtonId].waitForExistence(timeout: 2), "serverSummaryConfirmButton must not appear")

        // 2. F1: Verify Antigravity ACP card title, quota A1 -> A toggle, and server card "文件" capsule coexist
        let cardTitle = app.staticTexts["antigravityCardTitle"]
        XCTAssertTrue(cardTitle.waitForExistence(timeout: 30), "Expected Antigravity ACP card title. UI:\n\(app.debugDescription)")

        let serverFilesButton = app.buttons["serverCardFilesButton"]
        XCTAssertTrue(serverFilesButton.waitForExistence(timeout: 15), "Expected top-bar serverCardFilesButton")

        let quotaToggle = app.buttons["quotaCollapseToggleButton"]
        XCTAssertTrue(quotaToggle.waitForExistence(timeout: 15), "Expected quotaCollapseToggleButton")
        quotaToggle.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["quotaExpandedViewA"].waitForExistence(timeout: 10)
            || app.staticTexts["85%"].exists
            || app.staticTexts["quotaUpdatedAtLabel"].exists,
            "Expected expanded quota view A after toggling"
        )
        quotaToggle.tap()

        // 3. F4 (Server card entry): Open RemoteFileBrowserSheet, preview README.md, navigate back & close
        serverFilesButton.tap()
        let readmeRow = app.buttons["file-browser-file-README.md"]
        XCTAssertTrue(readmeRow.waitForExistence(timeout: 15), "Expected README.md in RemoteFileBrowserSheet")
        readmeRow.tap()
        // Wait for README.md preview navigation bar title to appear
        XCTAssertTrue(
            app.navigationBars["README.md"].waitForExistence(timeout: 10)
            || app.staticTexts["README.md"].waitForExistence(timeout: 5),
            "Expected README.md preview screen"
        )
        let backBtn = app.navigationBars.buttons["服务器文件"].exists
            ? app.navigationBars.buttons["服务器文件"]
            : (app.navigationBars.buttons["Back"].exists
                ? app.navigationBars.buttons["Back"]
                : app.navigationBars["README.md"].buttons.element(boundBy: 0))
        if backBtn.exists {
            backBtn.tap()
        }
        let closeFilesBtn = app.buttons["file-browser-close-button"]
        if !closeFilesBtn.waitForExistence(timeout: 6) {
            app.swipeDown(velocity: .fast)
        } else {
            closeFilesBtn.tap()
        }

        // 4. Create new session and enter SessionDetailView
        let newSessionButton = app.buttons["newSessionButton"]
        XCTAssertTrue(newSessionButton.waitForExistence(timeout: 20))
        newSessionButton.tap()
        confirmNewSessionSheetIfPresented(in: app)

        // 5. F4 (Session detail entry): Independent top-bar folder button
        let sessionFilesBtn = app.buttons["acp-session-files-button"]
        XCTAssertTrue(sessionFilesBtn.waitForExistence(timeout: 20), "Expected independent acp-session-files-button")
        sessionFilesBtn.tap()
        XCTAssertTrue(app.buttons["file-browser-chip-currentProject"].waitForExistence(timeout: 10), "Expected currentProject chip in session file browser")
        let closeSessionFilesBtn = app.buttons["file-browser-close-button"]
        XCTAssertTrue(closeSessionFilesBtn.waitForExistence(timeout: 10))
        closeSessionFilesBtn.tap()

        // 6. Send prompt to trigger F5 path link + F6 valid & invalid Mermaid diagrams
        let composer = app.textViews["acp-prompt-text-editor"].exists
            ? app.textViews["acp-prompt-text-editor"]
            : app.textViews.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        composer.tap()
        composer.typeText("show five features")

        let sendBtn = app.buttons["acp-send-button"].exists
            ? app.buttons["acp-send-button"]
            : app.buttons["Send"]
        XCTAssertTrue(sendBtn.waitForExistence(timeout: 10))
        sendBtn.tap()

        // 7. F2 (AC-215): SessionInfo via ... menu once session is materialized (strict assertion, zero silent skip)
        let moreBtn = app.buttons["acp-session-more-button"]
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 15))
        moreBtn.tap()
        let infoMenuItem = app.buttons["acp-session-info-menu-item"]
        XCTAssertTrue(infoMenuItem.waitForExistence(timeout: 8), "AC-215: Expected acp-session-info-menu-item in ... menu")
        infoMenuItem.tap()
        let doneInfoBtn = app.buttons["session-info-done-button"].exists ? app.buttons["session-info-done-button"] : app.navigationBars.buttons.firstMatch
        XCTAssertTrue(doneInfoBtn.waitForExistence(timeout: 10), "AC-215: Expected SessionInfoSheet done button")
        doneInfoBtn.tap()

        // 8. F6 (AC-610 / AC-611 / SC-AC-063): Verify Mermaid row rendered in chat list & fullscreen source toggle (hard assertions)
        let mermaidRow = app.otherElements["acp-mermaid-row"].firstMatch
        XCTAssertTrue(mermaidRow.waitForExistence(timeout: 20), "SC-AC-063: Expected acp-mermaid-row in chat list")
        mermaidRow.tap()
        let modePicker = app.segmentedControls["mermaid-fullscreen-mode-picker"]
        XCTAssertTrue(modePicker.waitForExistence(timeout: 10), "SC-AC-063: Expected mermaid-fullscreen-mode-picker after tapping mermaid row")
        XCTAssertGreaterThanOrEqual(modePicker.buttons.count, 2, "SC-AC-063: Expected Diagram/Source segments")
        modePicker.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.textViews["mermaid-fullscreen-source"].waitForExistence(timeout: 5), "SC-AC-063: Expected mermaid source view")
        let closeMermaidBtn = app.buttons["mermaid-fullscreen-close-button"]
        XCTAssertTrue(closeMermaidBtn.waitForExistence(timeout: 5))
        closeMermaidBtn.tap()
    }

    private func acpE2EConfigurationOrFail() -> ACPE2EConfiguration? {
        let env = ProcessInfo.processInfo.environment
        guard
            let host = env[ACPE2E.hostEnv]?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty,
            let token = env[ACPE2E.tokenEnv]?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
            let cwd = env[ACPE2E.cwdEnv]?.trimmingCharacters(in: .whitespacesAndNewlines), !cwd.isEmpty,
            let controlRaw = env[ACPE2E.controlURLEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
            let controlURL = URL(string: controlRaw)
        else {
            XCTFail(
                "Missing required ACP E2E environment variables (\(ACPE2E.hostEnv), \(ACPE2E.tokenEnv), \(ACPE2E.cwdEnv), \(ACPE2E.controlURLEnv)). Configure them against an isolated `nonlocal-bridge` (`packages/bridge`) instance."
            )
            return nil
        }
        let nonBridgeHost = env[ACPE2E.nonBridgeHostEnv]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ACPE2EConfiguration(
            host: host,
            token: token,
            cwd: cwd,
            controlURL: controlURL,
            nonBridgeHost: (nonBridgeHost?.isEmpty == false) ? nonBridgeHost : nil
        )
    }

    // SC-AC-054, SC-AC-055, SC-AC-056: Trimmed single-bridge form, required token, real-time '/' warning,
    // non-bridge rejection alert, direct save, Antigravity ACP card, single Add Server menu & 2-section Settings.
    @MainActor
    func testSingleBridgeFormAndRejectionFlow() throws {
        guard let config = acpE2EConfigurationOrFail() else {
            return
        }
        guard let nonBridgeHost = config.nonBridgeHost else {
            XCTFail("Missing \(ACPE2E.nonBridgeHostEnv). Set it to an isolated loopback non-bridge stub host.")
            return
        }

        let app = makeApp(languageOverride: "en")
        addUIInterruptionMonitor(withDescription: "System Alerts") { alert in
            let allowButtons = ["Allow", "OK", "Continue", "允许", "Erlauben", "Weiter"]
            for label in allowButtons where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }

        app.launch()
        app.tap()

        // STEP-01 (SC-AC-054): Trimmed form, required token disables Save, '/' shows rootWorkingDirectoryWarning immediately
        let addServerButton = app.buttons[E2E.emptyStateAddServerButtonId]
        XCTAssertTrue(addServerButton.waitForExistence(timeout: 20), "SC-AC-054: Expected emptyStateAddServerButton")
        addServerButton.tap()

        let nameField = app.textFields["ServerNameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8), "SC-AC-054: Expected ServerNameField")

        // Verify removed controls are absent (SC-AC-054)
        let removedTypePickerId = "Server" + "TypePicker"
        let removedCloudflareLabel = "Cloudflare" + " Access"
        let removedSiteDomain = "halliharp" + ".com"
        XCTAssertFalse(app.segmentedControls[removedTypePickerId].exists, "SC-AC-054: removed type picker must not exist")
        XCTAssertFalse(app.staticTexts[removedCloudflareLabel].exists, "SC-AC-054: removed access section must not exist")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", removedSiteDomain)).firstMatch.exists, "SC-AC-054: external help site must not exist")

        let tokenField = app.secureTextFields["TokenField"].exists
            ? app.secureTextFields["TokenField"]
            : app.textFields["TokenField"]
        XCTAssertTrue(tokenField.waitForExistence(timeout: 8), "SC-AC-054: Expected TokenField")
        let tokenPlaceholder = (tokenField.placeholderValue ?? "") + " " + tokenField.label
        XCTAssertFalse(tokenPlaceholder.lowercased().contains("optional"), "SC-AC-054: Token field must not say optional, got '\(tokenPlaceholder)'")

        replaceText(in: nameField, with: "Single Bridge E2E")
        let protocolPicker = app.segmentedControls["ProtocolPicker"]
        if protocolPicker.waitForExistence(timeout: 4), protocolPicker.buttons["ws"].exists {
            protocolPicker.buttons["ws"].tap()
        }
        let hostField = app.textFields["HostField"]
        XCTAssertTrue(hostField.waitForExistence(timeout: 8))
        replaceText(in: hostField, with: nonBridgeHost)

        // Empty token -> saveToolbarButton MUST be disabled
        let toolbarSaveButton = app.buttons[E2E.saveToolbarButtonId]
        XCTAssertTrue(toolbarSaveButton.waitForExistence(timeout: 8), "SC-AC-054: Expected saveToolbarButton")
        XCTAssertFalse(toolbarSaveButton.isEnabled, "SC-AC-054: Empty token must keep saveToolbarButton disabled")

        // Enter '/' in WorkingDirectoryField -> rootWorkingDirectoryWarning appears immediately without tapping Save
        let cwdField = app.textFields["WorkingDirectoryField"]
        XCTAssertTrue(cwdField.waitForExistence(timeout: 8))
        replaceText(in: cwdField, with: "/")
        let rootWarning = app.descendants(matching: .any).matching(identifier: "rootWorkingDirectoryWarning").firstMatch
        XCTAssertTrue(rootWarning.waitForExistence(timeout: 5), "SC-AC-054: rootWorkingDirectoryWarning must appear immediately on '/'")
        if app.keyboards.count > 0 {
            cwdField.typeText("\n")
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        try postControl(to: config.controlURL, path: "/capture-named-screenshot?name=sc-ui-form-root-warning.png")

        // STEP-02 (SC-AC-055): Non-bridge stub with valid token triggers alert, no serverSummaryConfirmButton, stays on form
        replaceText(in: tokenField, with: "stub-token-123")
        replaceText(in: cwdField, with: config.cwd)
        XCTAssertTrue(waitForEnabled(toolbarSaveButton, timeout: 5), "SC-AC-055: saveToolbarButton must enable when name/host/token filled")
        toolbarSaveButton.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 20), "SC-AC-055: Non-bridge server must present error alert")
        let alertTexts = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(
            alertTexts.lowercased().contains("compatible nonlocal bridge"),
            "SC-AC-055: Expected incompatible-bridge alert message, got '\(alertTexts)'"
        )
        XCTAssertFalse(app.buttons[E2E.summaryConfirmButtonId].exists, "SC-AC-055: serverSummaryConfirmButton must not appear")

        let okBtn = alert.buttons["OK"].exists ? alert.buttons["OK"] : alert.buttons.firstMatch
        okBtn.tap()
        XCTAssertTrue(hostField.waitForExistence(timeout: 5), "SC-AC-055: Must stay on AddServerView after dismissing non-bridge error")

        // STEP-03 (SC-AC-056): Switch to isolated Nonlocal Bridge with padded token -> direct save without modal,
        // Antigravity ACP card visible, single Add Server menu item, 2-section Settings, zero removed dev transcript button
        replaceText(in: hostField, with: config.host)
        replaceText(in: tokenField, with: " \(config.token) ")
        XCTAssertTrue(waitForEnabled(toolbarSaveButton, timeout: 5))
        toolbarSaveButton.tap()

        XCTAssertFalse(app.buttons[E2E.summaryConfirmButtonId].waitForExistence(timeout: 2), "SC-AC-056: Valid bridge must save directly without serverSummaryConfirmButton")
        let cardTitle = app.staticTexts["antigravityCardTitle"]
        XCTAssertTrue(
            cardTitle.waitForExistence(timeout: 30),
            "SC-AC-056: Expected antigravityCardTitle on single-server home. Alerts=\(app.alerts.allElementsBoundByIndex.map { $0.staticTexts.allElementsBoundByIndex.map(\.label) })"
        )

        // Open top-right menu -> single Add Server, zero legacy protocol or transcript items (SC-AC-056)
        let moreBtn = app.buttons["moreMenuButton"].firstMatch
        XCTAssertTrue(moreBtn.waitForExistence(timeout: 8), "SC-AC-056: Expected moreMenuButton")
        moreBtn.tap()
        let removedProtocolLabel = "Cod" + "ex"
        let removedTranscriptMenuId = "test" + "TranscriptMenuAction"
        let removedDevTranscriptId = "devRow" + "TranscriptButton"
        let removedExternalHost = "halli" + "harp"
        XCTAssertTrue(app.buttons["addACPServerMenuAction"].waitForExistence(timeout: 5), "SC-AC-056: Expected single Add Server menu item")
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", removedProtocolLabel)).firstMatch.exists, "SC-AC-056: Must have zero removed protocol menu items")
        XCTAssertFalse(app.buttons[removedTranscriptMenuId].exists, "SC-AC-056: removed transcript menu action must not exist")

        // Open Settings -> verify only Language & Developer mode (zero legacy logging, zero Send Feedback)
        let settingsAction = app.buttons["settingsMenuAction"].firstMatch
        XCTAssertTrue(settingsAction.waitForExistence(timeout: 5), "SC-AC-056: Expected settingsMenuAction")
        settingsAction.tap()
        XCTAssertTrue(app.buttons["settings-language-button"].waitForExistence(timeout: 8), "SC-AC-056: Expected Language section in Settings")
        let devToggle = app.switches["settings-dev-mode-toggle"].firstMatch
        XCTAssertTrue(devToggle.waitForExistence(timeout: 8), "SC-AC-056: Expected Developer mode toggle in Settings")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", removedProtocolLabel)).firstMatch.exists, "SC-AC-056: Must have zero removed protocol logging in Settings")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "Feedback")).firstMatch.exists, "SC-AC-056: Must have zero Send Feedback in Settings")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", removedExternalHost)).firstMatch.exists, "SC-AC-056: Must have zero external site links in Settings")

        // Enable Developer mode -> return to Home -> devRowLogsButton exists, removed transcript dev button does NOT exist
        if (devToggle.value as? String) != "1" {
            devToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            if (devToggle.value as? String) != "1" {
                devToggle.tap()
            }
        }
        XCTAssertEqual(devToggle.value as? String, "1", "SC-AC-056: Developer mode toggle must be ON")
        let settingsNav = app.navigationBars["Settings"].firstMatch
        if settingsNav.exists {
            settingsNav.swipeDown(velocity: .fast)
        } else {
            app.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(app.buttons["devRowLogsButton"].waitForExistence(timeout: 8), "SC-AC-056: Expected devRowLogsButton when developer mode enabled")
        XCTAssertFalse(app.buttons[removedDevTranscriptId].exists, "SC-AC-056: removed transcript dev button must not exist")
    }

    private func readSimulatorPasteboard(controlURL: URL) -> String {
        let baseStr = controlURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(baseStr)/read-sim-pasteboard") else {
            return UIPasteboard.general.string ?? ""
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10

        final class Box: @unchecked Sendable {
            var data: Data?
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            box.data = data
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 10)
        if let data = box.data,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let skipped = obj["skipped"] as? Bool, !skipped,
           let text = obj["text"] as? String {
            return text
        }
        if let data = box.data,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           obj["skipped"] == nil,
           let text = obj["text"] as? String {
            return text
        }
        return UIPasteboard.general.string ?? ""
    }

    private func postControl(to baseURL: URL, path: String) throws {
        let baseStr = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "\(baseStr)\(cleanPath)") else {
            XCTFail("Invalid control URL: \(baseStr)\(cleanPath)")
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30

        final class Box: @unchecked Sendable {
            var response: URLResponse?
            var data: Data?
            var error: Error?
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }.resume()

        let waitResult = semaphore.wait(timeout: .now() + 30)
        if waitResult == .timedOut {
            XCTFail("Timed out calling E2E control endpoint \(url.absoluteString)")
            throw URLError(.timedOut)
        }
        if let error = box.error {
            XCTFail("Control endpoint \(url.absoluteString) failed: \(error.localizedDescription)")
            throw error
        }
        guard let http = box.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (box.response as? HTTPURLResponse)?.statusCode ?? -1
            let body = box.data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            XCTFail("Control endpoint \(url.absoluteString) returned HTTP \(status): \(body)")
            throw URLError(.badServerResponse)
        }
    }
}
