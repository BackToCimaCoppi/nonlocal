import SwiftUI
import PhotosUI
import Photos
import ACPClient
import ACP

// MARK: - Pure Formatting & Style Helpers

enum ComposerModeTone: Equatable {
    case red
    case orange
    case purple
    case blue
    case green
}

struct ComposerModeStyle: Equatable {
    let iconName: String
    let tone: ComposerModeTone
}

enum ComposerFormatting {
    static let workingDirectoryIconName = "terminal"
    static let commandsIconName = "slash.circle"
    static let imageAttachmentIconName = "photo"

    static func modeStyle(for modeId: String?) -> ComposerModeStyle {
        switch modeId?.lowercased() {
        case "auto", "yolo":
            return ComposerModeStyle(iconName: "bolt.fill", tone: .red)
        case "accept-edits", "auto-edit", "code":
            return ComposerModeStyle(iconName: "chevron.left.forwardslash.chevron.right", tone: .orange)
        case "plan", "architect":
            return ComposerModeStyle(iconName: "list.bullet.clipboard", tone: .purple)
        case "default":
            return ComposerModeStyle(iconName: "shield.lefthalf.filled", tone: .blue)
        case "ask", "chat":
            return ComposerModeStyle(iconName: "bubble.left.and.bubble.right", tone: .blue)
        case "debug":
            return ComposerModeStyle(iconName: "ladybug", tone: .green)
        default:
            return ComposerModeStyle(iconName: "shield.lefthalf.filled", tone: .blue)
        }
    }

    static func iconForConfigOption(_ optionId: String) -> String {
        if optionId == ACPModelConfig.configId { return "cpu" }
        if optionId == "thought_level" { return "brain" }
        return "slider.horizontal.3"
    }

    static func foregroundColor(for tone: ComposerModeTone) -> Color {
        switch tone {
        case .red: return .red
        case .orange: return .orange
        case .purple: return .purple
        case .blue: return .blue
        case .green: return .green
        }
    }

    static func backgroundColor(for tone: ComposerModeTone, colorScheme: ColorScheme) -> Color {
        let isDark = (colorScheme == .dark)
        switch tone {
        case .red:
            return isDark
                ? Color(red: 1.0, green: 69.0 / 255.0, blue: 58.0 / 255.0).opacity(0.24)
                : Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0).opacity(0.16)
        case .orange:
            return isDark
                ? Color(red: 1.0, green: 159.0 / 255.0, blue: 10.0 / 255.0).opacity(0.24)
                : Color(red: 1.0, green: 149.0 / 255.0, blue: 0.0).opacity(0.16)
        case .purple:
            return isDark
                ? Color(red: 191.0 / 255.0, green: 90.0 / 255.0, blue: 242.0 / 255.0).opacity(0.24)
                : Color(red: 175.0 / 255.0, green: 82.0 / 255.0, blue: 222.0 / 255.0).opacity(0.16)
        case .blue:
            return isDark
                ? Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1.0).opacity(0.25)
                : Color(red: 0.0, green: 122.0 / 255.0, blue: 1.0).opacity(0.15)
        case .green:
            return isDark
                ? Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0).opacity(0.24)
                : Color(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0).opacity(0.16)
        }
    }

    static func modeAccessibilityLabel(modeName: String) -> String {
        AppLocalization.localized("Mode: \(modeName)")
    }

    static func modelAccessibilityLabel(modelName: String) -> String {
        AppLocalization.localized("Model: \(modelName)")
    }

    static func thinkingAccessibilityLabel(level: String) -> String {
        AppLocalization.localized("Thinking: \(level)")
    }

    static func configAccessibilityLabel(option: ACPSessionConfigOption) -> String {
        let valueText: String
        switch option.kind {
        case .select:
            valueText = option.selectedChoiceName ?? option.currentValue.stringValue ?? "—"
        case .boolean:
            let isOn = option.currentValue.boolValue ?? false
            valueText = isOn ? AppLocalization.localized("On") : AppLocalization.localized("Off")
        case .unknown:
            valueText = "—"
        }
        if option.id == ACPModelConfig.configId {
            return modelAccessibilityLabel(modelName: valueText)
        }
        if option.id == "thought_level" {
            return thinkingAccessibilityLabel(level: valueText)
        }
        return "\(option.name): \(valueText)"
    }

    /// Compact visible text for the fixed 64pt right footer cell (and `.accessibilityValue`).
    /// Never includes `$`, currency cost, or `"tok"`.
    static func compactUsageText(_ usage: ACPUsageInfo?) -> String {
        guard let usage else { return "—" }
        if let fraction = usage.fraction {
            return "\(Int((fraction * 100).rounded()))%"
        }
        if usage.used > 0 {
            if usage.used >= 1000 {
                if usage.used % 1000 == 0 {
                    return "\(usage.used / 1000)k"
                }
                let kValue = Double(usage.used) / 1000.0
                if kValue >= 10 {
                    return "\(Int(kValue.rounded()))k"
                }
                return String(format: "%.1fk", kValue)
            }
            return "\(usage.used)"
        }
        return "—"
    }

    /// Full VoiceOver accessibility label retaining percentage, token counts, and formatted cost.
    static func usageAccessibilityLabel(_ usage: ACPUsageInfo?) -> String {
        guard let usage else {
            return "Context usage: —"
        }
        var text = "Context \(usage.used) of \(usage.size) tokens"
        if let fraction = usage.fraction {
            text += " (\(Int((fraction * 100).rounded()))%)"
        }
        if let cost = usage.cost {
            text += ", cost \(formatUsageCost(cost))"
        }
        return text
    }

    static func formatUsageCost(_ cost: ACPUsageCost) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .currency
        formatter.currencyCode = cost.currency
        formatter.maximumFractionDigits = cost.amount < 1 ? 4 : 2
        if cost.currency.uppercased() == "USD" {
            formatter.currencySymbol = "$"
        }
        return formatter.string(from: NSNumber(value: cost.amount))
            ?? String(format: "%.2f %@", cost.amount, cost.currency)
    }
}

extension SessionDetailView {
    var textEditorHeight: CGFloat {
        let uiFont = UIFont.preferredFont(forTextStyle: .body)
        let sizingTextView = makeSizingTextView(font: uiFont)
        let baseHeight = uiFont.lineHeight + sizingTextView.textContainerInset.top + sizingTextView.textContainerInset.bottom

        guard textEditorWidth > 0 else {
            return min(110, ceil(baseHeight))
        }

        sizingTextView.text = sessionViewModel.promptText.isEmpty ? " " : sessionViewModel.promptText
        let size = sizingTextView.sizeThatFits(CGSize(width: textEditorWidth, height: .greatestFiniteMagnitude))
        return min(110, ceil(max(baseHeight, size.height)))
    }

    private var promptPlaceholderText: String {
        String(localized: "Message the agent…")
    }

    private var orderedVisibleConfigOptions: [ACPSessionConfigOption] {
        let options = sessionViewModel.visibleConfigOptions()
        let modelOptions = options.filter { $0.id == ACPModelConfig.configId }
        let thoughtOptions = options.filter { $0.id == "thought_level" }
        let otherOptions = options.filter { $0.id != ACPModelConfig.configId && $0.id != "thought_level" }
        return modelOptions + thoughtOptions + otherOptions
    }

    private var footerModelName: String {
        if let modelOption = sessionViewModel.visibleConfigOptions().first(where: { $0.id == ACPModelConfig.configId }) {
            let candidate = (modelOption.selectedChoiceName ?? modelOption.currentValue.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                return candidate
            }
        }
        if let id = sessionViewModel.currentModelId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        return "—"
    }

    private var footerThoughtName: String? {
        guard let thoughtOption = sessionViewModel.visibleConfigOptions().first(where: { $0.id == "thought_level" }) else {
            return nil
        }
        let candidate = (thoughtOption.selectedChoiceName ?? thoughtOption.currentValue.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? nil : candidate
    }

    private var footerDividerColor: Color {
        colorScheme == .dark
            ? Color(red: 235.0 / 255.0, green: 235.0 / 255.0, blue: 245.0 / 255.0).opacity(0.18)
            : Color(red: 60.0 / 255.0, green: 60.0 / 255.0, blue: 67.0 / 255.0).opacity(0.16)
    }

    private var footerVerticalDivider: some View {
        Rectangle()
            .fill(footerDividerColor)
            .frame(width: 1, height: 13)
    }

    var activeSlashToken: SlashCommandToken? {
        guard isTextEditorFocused, !sessionViewModel.availableCommands.isEmpty else {
            return nil
        }
        let cursorOffset: Int?
        if let promptSelection {
            cursorOffset = SlashCommandAutocomplete.insertionUTF16Offset(
                in: sessionViewModel.promptText,
                from: promptSelection
            )
        } else {
            cursorOffset = lastValidCursorUTF16Offset ?? sessionViewModel.promptText.utf16.count
        }
        return SlashCommandAutocomplete.activeToken(
            in: sessionViewModel.promptText,
            utf16CursorOffset: cursorOffset
        )
    }

    var visibleSlashCommands: [SessionCommand] {
        guard let token = activeSlashToken,
              token.slashUTF16Offset != dismissedSlashOffset else {
            return []
        }
        return SlashCommandAutocomplete.filter(
            sessionViewModel.availableCommands,
            query: token.query
        )
    }

    func resetSlashAutocompleteState() {
        promptSelection = nil
        lastValidCursorUTF16Offset = nil
        dismissedSlashOffset = nil
    }

    func insertSlashCommand(_ name: String, restoreFocusAfterMenu: Bool = false) {
        let wasFocused = isTextEditorFocused
        let targetSessionId = serverViewModel.sessionId
        let text = sessionViewModel.promptText
        let cursorOffset = SlashCommandAutocomplete.selectionEndUTF16Offset(
            in: text,
            from: promptSelection
        ) ?? lastValidCursorUTF16Offset ?? text.utf16.count
        let token = SlashCommandAutocomplete.activeToken(
            in: text,
            utf16CursorOffset: cursorOffset
        )
        let result = SlashCommandAutocomplete.insertCommand(
            name,
            into: text,
            utf16CursorOffset: cursorOffset,
            replacing: token
        )
        let targetSelection = SlashCommandAutocomplete.selection(
            atUTF16Offset: result.cursorUTF16Offset,
            in: result.text
        )

        sessionViewModel.promptText = result.text
        promptSelection = targetSelection
        lastValidCursorUTF16Offset = result.cursorUTF16Offset
        dismissedSlashOffset = nil
        isTextEditorFocused = true

        let needsDelayedMenuRefocus = restoreFocusAfterMenu || !wasFocused
        Task { @MainActor in
            await Task.yield()
            guard serverViewModel.sessionId == targetSessionId,
                  sessionViewModel.promptText == result.text else {
                return
            }
            promptSelection = targetSelection
            isTextEditorFocused = true

            if needsDelayedMenuRefocus {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled,
                      serverViewModel.sessionId == targetSessionId,
                      sessionViewModel.promptText == result.text else {
                    return
                }
                if !isTextEditorFocused {
                    promptSelection = targetSelection
                    isTextEditorFocused = true
                }
            }
        }
    }

    private func makeSizingTextView(font: UIFont) -> UITextView {
        let textView = UITextView()
        textView.font = font
        textView.isScrollEnabled = false
        return textView
    }

    var composer: some View {
        let hasPrompt = !sessionViewModel.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImages = !sessionViewModel.attachedImages.isEmpty
        let canSendPrompt = serverViewModel.connectionState == .connected
            && !serverViewModel.sessionId.isEmpty
            && !serverViewModel.isStreaming
            && (hasPrompt || hasImages)
        let canCancelPrompt = serverViewModel.isStreaming && !serverViewModel.sessionId.isEmpty

        let performSend = {
            guard canSendPrompt else { return }
            isTextEditorFocused = false

            let promptText = sessionViewModel.promptText
            let images = sessionViewModel.attachedImages

            // Only clear composer when submitPrompt accepts the message (preserve draft on validation failure)
            let accepted = serverViewModel.submitPrompt(
                promptText: promptText,
                images: images,
                commandName: nil
            )
            if accepted {
                sessionViewModel.promptText = ""
                sessionViewModel.clearImageAttachments()
                resetSlashAutocompleteState()
            }
        }
        let performCancel = {
            guard canCancelPrompt else { return }
            model.sendCancel(serverId: serverViewModel.id, sessionId: serverViewModel.sessionId)
        }

        return VStack(alignment: .leading, spacing: 0) {
            // Optional Tier 0: Image attachment preview strip positioned above all action buttons
            if !sessionViewModel.attachedImages.isEmpty {
                imageAttachmentPreview
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("acp-image-preview-strip")
                    .reportComposerLayoutAnchor("acp-image-preview-strip")
                    .padding(.bottom, 8)
            }

            // Tier 1: Non-scrolling equal-width pure-icon action button row
            HStack(spacing: 8) {
                if !sessionViewModel.availableModes.isEmpty {
                    modePicker
                }

                ForEach(orderedVisibleConfigOptions, id: \.id) { option in
                    configOptionControl(for: option)
                }

                // Working directory button (terminal icon to avoid colliding with top-bar folder browser)
                Button {
                    showingWorkingDirectoryPicker = true
                } label: {
                    Image(systemName: ComposerFormatting.workingDirectoryIconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                        .background(Color(.systemGray5))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("acp-cwd-button")
                .accessibilityLabel(AppLocalization.localized("Working Directory"))

                if !sessionViewModel.availableCommands.isEmpty {
                    commandPicker
                }

                imageAttachmentButton
            }
            .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("acp-composer-toolbar")
            .reportComposerLayoutAnchor("acp-composer-toolbar")

            // Optional Tier 1.8: Toggleable full-width voice input bar
            if model.voiceInputCoordinator.isVoiceBarVisible {
                VoiceInputBarView(
                    coordinator: model.voiceInputCoordinator,
                    target: VoiceSessionTarget(
                        serverId: serverViewModel.id,
                        sessionId: serverViewModel.sessionId
                    )
                )
                .reportComposerLayoutAnchor("acp-voice-bar")
                .padding(.top, 8)
            }

            // Tier 2: Input editor + Send/Stop button
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $sessionViewModel.promptText, selection: $promptSelection)
                        .focused($isTextEditorFocused)
                        .accessibilityIdentifier("acp-prompt-editor")
                        .onChange(of: promptSelection) { _, newSelection in
                            if let offset = SlashCommandAutocomplete.selectionEndUTF16Offset(
                                in: sessionViewModel.promptText,
                                from: newSelection
                            ) {
                                lastValidCursorUTF16Offset = offset
                            }
                        }
                        .onChange(of: sessionViewModel.promptText) { _, newText in
                            if newText.isEmpty {
                                resetSlashAutocompleteState()
                            }
                        }
                        .onChange(of: activeSlashToken) { _, newToken in
                            if newToken == nil || newToken?.slashUTF16Offset != dismissedSlashOffset {
                                dismissedSlashOffset = nil
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .frame(minHeight: 36, maxHeight: textEditorHeight)
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { textEditorWidth = geo.size.width }
                                    .onChange(of: geo.size.width) { _, newWidth in
                                        textEditorWidth = newWidth
                                    }
                            }
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .font(.system(size: 16))
                        .scrollContentBackground(.hidden)

                    if sessionViewModel.promptText.isEmpty && sessionViewModel.attachedImages.isEmpty {
                        Text(promptPlaceholderText)
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color(.systemGray4))
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportComposerLayoutAnchor("acp-prompt-editor")

                Button {
                    if serverViewModel.isStreaming {
                        performCancel()
                    } else {
                        performSend()
                    }
                } label: {
                    let isStreaming = serverViewModel.isStreaming
                    let isConnected = serverViewModel.connectionState == .connected
                    Image(systemName: isStreaming ? "stop.fill" : "paperplane.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(isStreaming ? Color.primary : Color.white)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle()
                                .fill(isStreaming ? Color(.systemGray5) : (isConnected ? Color.black : Color.gray))
                        )
                        .overlay(
                            Circle()
                                .stroke(Color(.systemGray3), lineWidth: isStreaming ? 1 : 0)
                        )
                }
                .disabled(!(canSendPrompt || canCancelPrompt))
                .buttonStyle(.plain)
                .accessibilityIdentifier("acp-send-button")
                .accessibilityValue(Text(verbatim: serverViewModel.isStreaming ? "stop" : "send"))
                .reportComposerLayoutAnchor("acp-send-button")
            }
            .padding(.top, 8)

            // Tier 3: Borderless, zero-card-background, read-only fixed-width 3-cell footer status bar
            composerFooterStatusBar
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task {
                await loadSelectedPhotos(newItems)
                selectedPhotoItems = []
            }
        }
    }

    // MARK: - Read-Only Fixed-Width 3-Cell Footer Status Bar

    private var composerFooterStatusBar: some View {
        let modelText = footerModelName
        let thoughtText = footerThoughtName
        let compactUsage = ComposerFormatting.compactUsageText(sessionViewModel.usage)
        let hasUsage = compactUsage != "—"

        return HStack(spacing: 0) {
            // Left cell: Model name (1fr, leading, tail-truncated)
            Text(modelText)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(modelText == "—" ? Color.secondary.opacity(0.6) : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                .padding(.leading, 4)
                .padding(.trailing, 8)

            // Middle cell: Thought level (strictly fixed 78pt, centered)
            ZStack {
                Color.primary.opacity(0.001)
                HStack(spacing: 4) {
                    if let thoughtText {
                        Image(systemName: "brain")
                            .font(.system(size: 11, weight: .medium))
                        Text(thoughtText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("—")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(thoughtText == nil ? Color.secondary.opacity(0.6) : Color.secondary)
                .padding(.horizontal, 6)
            }
            .frame(width: 78, height: 24, alignment: .center)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                footerVerticalDivider
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("acp-footer-thought")
            .accessibilityLabel(ComposerFormatting.thinkingAccessibilityLabel(level: thoughtText ?? "—"))
            .accessibilityValue(thoughtText ?? "—")

            // Right cell: Context usage (strictly fixed 64pt, centered, permanently mounted)
            ZStack {
                Color.primary.opacity(0.001)
                HStack(spacing: 4) {
                    if hasUsage {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text(compactUsage)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hasUsage ? Color.secondary : Color.secondary.opacity(0.6))
                .padding(.horizontal, 6)
            }
            .frame(width: 64, height: 24, alignment: .center)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                footerVerticalDivider
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("acp-usage-badge")
            .accessibilityLabel(ComposerFormatting.usageAccessibilityLabel(sessionViewModel.usage))
            .accessibilityValue(compactUsage)
            .reportComposerLayoutAnchor("acp-usage-badge")
        }
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        .allowsHitTesting(false)
    }

    // MARK: - Slash Commands

    var commandPicker: some View {
        Menu {
            ForEach(sessionViewModel.availableCommands, id: \SessionCommand.id) { (command: SessionCommand) in
                Button {
                    insertSlashCommand(command.name, restoreFocusAfterMenu: true)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("/\(command.name)")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(command.description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let hint = command.inputHint {
                                Text(hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 6)
                }
                .accessibilityIdentifier("acp-command-menu-\(command.name)")
            }
        } label: {
            Image(systemName: ComposerFormatting.commandsIconName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color(.label))
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                .background(Color(.systemGray5))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("acp-commands-button")
        .accessibilityLabel(AppLocalization.localized("Slash Commands"))
    }

    // MARK: - Image Attachment Button

    @ViewBuilder
    var imageAttachmentButton: some View {
        let supportsImages = sessionViewModel.supportsImageAttachment
        let canAttach = sessionViewModel.canAttachMoreImages
        let maxSelection = ImageProcessor.maxAttachments - sessionViewModel.attachedImages.count

        Button {
            Task {
                let granted = await requestPhotoLibraryAccess()
                await MainActor.run {
                    if granted {
                        showingImagePicker = true
                    } else {
                        showPhotoPermissionAlert = true
                    }
                }
            }
        } label: {
            Image(systemName: ComposerFormatting.imageAttachmentIconName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(supportsImages ? Color.primary : Color.secondary.opacity(0.4))
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                .background(supportsImages ? Color(.systemGray5) : Color(.systemGray5).opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .disabled(!canAttach)
        .accessibilityIdentifier("acp-image-button")
        .accessibilityLabel(AppLocalization.localized("Attach Image"))
        .photosPicker(
            isPresented: $showingImagePicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: maxSelection,
            matching: .images,
            photoLibrary: .shared()
        )
        .alert("Allow Nonlocal to access your photos?", isPresented: $showPhotoPermissionAlert) {
            Button("OK", role: .cancel) { }
        }
    }

    // MARK: - Image Attachment Preview

    var imageAttachmentPreview: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sessionViewModel.attachedImages) { attachment in
                    ZStack(alignment: .topTrailing) {
                        Image(platformImage: attachment.thumbnail())
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color(.systemGray4), lineWidth: 1)
                            )

                        // Remove button
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                sessionViewModel.removeImageAttachment(attachment.id)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white, Color(.systemGray))
                                .background(Circle().fill(Color(.systemBackground)).padding(2))
                        }
                        .offset(x: 6, y: -6)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Photo Loading (Background ImageIO Downscale)

    private func loadSelectedPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            let canAttach = await MainActor.run { sessionViewModel.canAttachMoreImages }
            guard canAttach else { break }

            do {
                if let data = try await item.loadTransferable(type: Data.self) {
                    _ = await sessionViewModel.addImageAttachment(from: data)
                }
            } catch {
            }
        }
    }

    private func requestPhotoLibraryAccess() async -> Bool {
        let currentStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        switch currentStatus {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return status == .authorized || status == .limited
        case .restricted, .denied:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Mode Picker

    var modePicker: some View {
        let currentStyle = ComposerFormatting.modeStyle(for: sessionViewModel.currentModeId)
        return Menu {
            let modes: [AgentModeOption] = sessionViewModel.availableModes
            ForEach(modes, id: \AgentModeOption.id) { (mode: AgentModeOption) in
                let itemStyle = ComposerFormatting.modeStyle(for: mode.id)
                let isSelected = sessionViewModel.currentModeId == mode.id
                Button {
                    model.sendSetMode(mode.id, serverId: serverViewModel.id, sessionId: serverViewModel.sessionId)
                } label: {
                    if isSelected {
                        Label {
                            Text(mode.name)
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Label {
                            Text(mode.name)
                        } icon: {
                            Image(systemName: itemStyle.iconName)
                                .foregroundStyle(ComposerFormatting.foregroundColor(for: itemStyle.tone))
                        }
                    }
                }
            }
        } label: {
            Image(systemName: currentStyle.iconName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ComposerFormatting.foregroundColor(for: currentStyle.tone))
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                .background(ComposerFormatting.backgroundColor(for: currentStyle.tone, colorScheme: colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("acp-mode-picker")
        .accessibilityLabel(ComposerFormatting.modeAccessibilityLabel(modeName: currentModeName))
    }

    var currentModeName: String {
        if let modeId = sessionViewModel.currentModeId,
           let mode = sessionViewModel.availableModes.first(where: { $0.id == modeId }) {
            return mode.name
        }
        return sessionViewModel.availableModes.first?.name ?? AppLocalization.localized("Mode")
    }

    // MARK: - Config Option Controls (Model / Thought Level / Other)

    @ViewBuilder
    func configOptionControl(for option: ACPSessionConfigOption) -> some View {
        let isModelOption = option.id == ACPModelConfig.configId
        let iconName = ComposerFormatting.iconForConfigOption(option.id)
        let identifier = isModelOption ? "acp-model-picker" : "acp-config-\(option.id)"
        let accessibilityLabelText = ComposerFormatting.configAccessibilityLabel(option: option)

        switch option.kind {
        case .select(let choices):
            Menu {
                ForEach(choices) { choice in
                    Button {
                        sessionViewModel.sendSetConfigOption(
                            configId: option.id,
                            value: .string(choice.id),
                            sessionId: serverViewModel.sessionId,
                            serverId: serverViewModel.id
                        )
                    } label: {
                        HStack {
                            Text(choice.name)
                            if option.currentValue.stringValue == choice.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: iconName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                    .background(Color(.systemGray5))
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .tint(.primary)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(accessibilityLabelText)
        case .boolean:
            let isOn = option.currentValue.boolValue ?? false
            Button {
                sessionViewModel.sendSetConfigOption(
                    configId: option.id,
                    value: .bool(!isOn),
                    sessionId: serverViewModel.sessionId,
                    serverId: serverViewModel.id
                )
            } label: {
                Image(systemName: iconName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isOn ? Color.green : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                    .background(
                        isOn
                            ? ComposerFormatting.backgroundColor(for: .green, colorScheme: colorScheme)
                            : Color(.systemGray5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(accessibilityLabelText)
        case .unknown:
            EmptyView()
        }
    }

    func iconForMode(_ modeId: String?) -> String {
        ComposerFormatting.modeStyle(for: modeId).iconName
    }

    func colorForMode(_ modeId: String?) -> Color {
        ComposerFormatting.foregroundColor(for: ComposerFormatting.modeStyle(for: modeId).tone)
    }
}

#if DEBUG
struct ComposerLayoutAnchorFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
#endif

extension View {
    @ViewBuilder
    func reportComposerLayoutAnchor(_ identifier: String) -> some View {
        #if DEBUG
        self.background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ComposerLayoutAnchorFramesKey.self,
                    value: [identifier: proxy.frame(in: .global)]
                )
            }
        )
        #else
        self
        #endif
    }
}
