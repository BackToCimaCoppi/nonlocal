#if canImport(UIKit)
import UIKit
import ListViewKit
import MarkdownView
import ACP
import ACPClient

enum RowType {
    case userText
    case userImages
    case assistantMarkdown
    case assistantThought
    case assistantPlan
    case assistantMermaid
    case toolCall
    case fileChanges
    case system
    case error
    case streaming
}

enum MarkdownStyle {
    case assistant
    case thought
    case plan

    var backgroundColor: UIColor {
        switch self {
        case .assistant:
            return UIColor.systemGray6
        case .thought:
            return UIColor.systemGray6
        case .plan:
            return UIColor.systemBlue.withAlphaComponent(0.08)
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .assistant, .thought, .plan:
            return 10
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .assistant:
            return 8
        case .thought, .plan:
            return 10
        }
    }
}

final class HighPerformanceChatListView: UIView {
    static let rowInsets = UIEdgeInsets(top: 0, left: 14, bottom: 12, right: 14)
    static let tailWindowSize: Int = 60
    static let prependBatchSize: Int = 60
    static let topExpansionThreshold: CGFloat = 200
    static let promptShortTopPadding: CGFloat = 8
    static let promptLongTailVisibleHeight: CGFloat = 52
    static let scrollToLastPromptScrollableThreshold: CGFloat = 8
    static let scrollToLastPromptDistanceTolerance: CGFloat = 24

    private static let thoughtExpandedHashSalt = 0x5F3759DF
    private let updateQueue = DispatchQueue(label: "agmente.chat.render.queue", qos: .userInteractive)

    private lazy var listView: ListViewKit.ListView = .init()
    private lazy var dataSource: ListViewDiffableDataSource<ChatEntry> = .init(listView: listView)

    private let mapper = ChatEntryMapper()
    private let markdownCache: ChatMarkdownPackageCache
    private let heightCache: ChatHeightCache
    private let renderGenerationLock = NSLock()
    private var _renderGeneration: UInt64 = 0
    private lazy var themeIdentity: Int = ChatMarkdownPackageCache.themeIdentity(for: theme)
    private lazy var thoughtTheme: MarkdownTheme = Self.makeThoughtMarkdownTheme(from: theme)
    private lazy var thoughtThemeIdentity: Int = ChatMarkdownPackageCache.themeIdentity(for: thoughtTheme)

    private lazy var sizingMarkdownView: MarkdownTextView = {
        let view = MarkdownTextView()
        view.throttleInterval = 1 / 60
        return view
    }()

    private var messagesById: [UUID: ChatMessage] = [:]
    private var rawEntries: [ChatEntry] = []
    private var entries: [ChatEntry] = []
    private var renderedEntries: [ChatEntry] = []
    private var windowStartIndex: Int = 0
    private var hasInitializedWindow: Bool = false
    private var currentSessionId: String?
    private var windowSessionToken: UInt64 = 0
    private var isExpandingWindow: Bool = false
    private var isApplyingSnapshot: Bool = false

    private var hasPendingWindowCommit: Bool = false
    private var pendingCommitAnimated: Bool = false
    private var pendingCommitScrollToBottomAnimated: Bool = false
    private var pendingCommitPreserveScrollAnchor: Bool = false

    private var expandedThoughtEntryIds: Set<String> = []
    private var mermaidRefreshSalt: Int = 0
    private var mermaidObserver: NSObjectProtocol?
    private var isAutoScrollingToBottom = true
    private var autoScrollTolerance: CGFloat = 4
    private var lastReportedAtBottom: Bool?
    private var lastReportedCanScrollToLastPrompt: Bool?

    // Testing hooks (internal visibility only)
    var simulateUserScrollingForTesting: Bool = false
    private(set) var lastPrewarmCountForTesting: Int = 0
    var currentWindowStartIndexForTesting: Int { windowStartIndex }
    var displayedEntriesForTesting: [ChatEntry] { renderedEntries }
    var rawEntriesForTesting: [ChatEntry] { rawEntries }
    var isAutoScrollingToBottomForTesting: Bool { isAutoScrollingToBottom }
    var isExpandingWindowForTesting: Bool { isExpandingWindow }
    var hasPendingWindowCommitForTesting: Bool { hasPendingWindowCommit }
    var scrollViewForTesting: ListViewKit.ListView { listView }

    var actionHandlers: ChatEntryActionHandlers = .none
    var config: ChatRendererConfig = .default {
        didSet {
            autoScrollTolerance = config.autoScrollTolerance
        }
    }

    var onAtBottomChanged: ((Bool) -> Void)?
    var onCanScrollToLastPromptChanged: ((Bool) -> Void)?

    private(set) var theme: MarkdownTheme = .default {
        didSet {
            themeIdentity = ChatMarkdownPackageCache.themeIdentity(for: theme)
            let updatedThoughtTheme = Self.makeThoughtMarkdownTheme(from: theme)
            thoughtTheme = updatedThoughtTheme
            thoughtThemeIdentity = ChatMarkdownPackageCache.themeIdentity(for: updatedThoughtTheme)
            listView.reloadData()
        }
    }

    init(
        frame: CGRect = .zero,
        markdownCache: ChatMarkdownPackageCache = .shared,
        heightCache: ChatHeightCache = .shared
    ) {
        self.markdownCache = markdownCache
        self.heightCache = heightCache
        super.init(frame: frame)
        backgroundColor = .clear

        autoScrollTolerance = config.autoScrollTolerance

        listView.delegate = self
        listView.adapter = self
        listView.backgroundColor = .clear
        listView.alwaysBounceVertical = true
        listView.alwaysBounceHorizontal = false
        listView.showsVerticalScrollIndicator = true
        listView.showsHorizontalScrollIndicator = false
        listView.contentInsetAdjustmentBehavior = .never

        addSubview(listView)
        listView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            listView.leadingAnchor.constraint(equalTo: leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: trailingAnchor),
            listView.topAnchor.constraint(equalTo: topAnchor),
            listView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        mermaidObserver = NotificationCenter.default.addObserver(
            forName: MermaidRenderer.didFinishRenderingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleMermaidRenderDidFinish()
        }

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: HighPerformanceChatListView, _) in
            self.handleMermaidRenderDidFinish()
        }
    }

    deinit {
        if let mermaidObserver {
            NotificationCenter.default.removeObserver(mermaidObserver)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        listView.layoutIfNeeded()
        reportScrollStates()
    }

    private func handleMermaidRenderDidFinish() {
        guard rawEntries.contains(where: { $0.kind == .assistantMermaid }) else { return }
        mermaidRefreshSalt &+= 1
        commitCurrentWindow(animated: false, scrollToBottomAnimated: false, preserveScrollAnchor: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Pure Window & Scroll Helpers (TD-1 / UX-1 / UX-3)

    static func initialWindowStartIndex(
        for entries: [ChatEntry],
        tailWindowSize: Int = tailWindowSize
    ) -> Int {
        guard entries.count > tailWindowSize else { return 0 }
        let defaultStart = entries.count - tailWindowSize
        guard let lastUserEntry = entries.last(where: { $0.kind == .userText || $0.kind == .userImages }) else {
            return defaultStart
        }
        let lastPromptMessageId = lastUserEntry.messageId
        if let lastPromptStartIndex = entries.firstIndex(where: {
            $0.messageId == lastPromptMessageId && ($0.kind == .userText || $0.kind == .userImages)
        }), lastPromptStartIndex < defaultStart {
            return lastPromptStartIndex
        }
        return defaultStart
    }

    static func shouldResetWindow(
        previousEntries: [ChatEntry],
        newEntries: [ChatEntry],
        previousSessionId: String?,
        newSessionId: String?
    ) -> Bool {
        if let newSessionId, let previousSessionId, newSessionId != previousSessionId {
            return true
        }
        if previousEntries.isEmpty || newEntries.isEmpty {
            return true
        }
        if previousEntries.first?.messageId != newEntries.first?.messageId {
            return true
        }
        return false
    }

    static func lastUserPromptTargetIndex(in entries: [ChatEntry]) -> Int? {
        entries.lastIndex(where: { $0.kind == .userText || $0.kind == .userImages })
    }

    static func targetOffsetY(
        for kind: ChatEntry.Kind,
        rowRect: CGRect,
        minimumOffsetY: CGFloat,
        maximumOffsetY: CGFloat
    ) -> CGFloat {
        let rawTargetY: CGFloat
        switch kind {
        case .userImages:
            rawTargetY = rowRect.minY - promptShortTopPadding
        case .userText:
            if rowRect.height <= promptLongTailVisibleHeight {
                rawTargetY = rowRect.minY - promptShortTopPadding
            } else {
                rawTargetY = rowRect.maxY - promptLongTailVisibleHeight
            }
        default:
            rawTargetY = rowRect.minY - promptShortTopPadding
        }
        return min(max(rawTargetY, minimumOffsetY), maximumOffsetY)
    }

    static func shouldShowScrollToLastPromptButton(
        hasUserPrompt: Bool,
        contentOffsetY: CGFloat,
        clampedTargetY: CGFloat?,
        minimumOffsetY: CGFloat,
        maximumOffsetY: CGFloat,
        isSlashOverlayEmpty: Bool = true
    ) -> Bool {
        guard hasUserPrompt, let clampedTargetY else { return false }
        guard maximumOffsetY > minimumOffsetY + scrollToLastPromptScrollableThreshold else { return false }
        guard abs(contentOffsetY - clampedTargetY) > scrollToLastPromptDistanceTolerance else { return false }
        guard isSlashOverlayEmpty else { return false }
        return true
    }

    /// Resolves the complete raw Markdown text for an AI `ChatMessage` across all `.message` segments,
    /// preserving original ```mermaid fences while excluding hidden thoughts and tool calls (AC-15).
    static func fullAssistantMarkdown(for message: ChatMessage) -> String {
        if !message.segments.isEmpty {
            let parts = message.segments.compactMap { segment -> String? in
                guard segment.kind == .message else { return nil }
                let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if !parts.isEmpty {
                return parts.joined(separator: "\n\n")
            }
        }
        let lines = message.content.components(separatedBy: "\n")
        let kept = lines.filter { !$0.hasPrefix("Tool call:") }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Public Configuration & Rendering

    func setTheme(_ theme: MarkdownTheme) {
        self.theme = theme
    }

    func updateContentInsets(_ insets: UIEdgeInsets) {
        listView.contentInset = insets
        listView.scrollIndicatorInsets = insets
        reportScrollStates()
    }

    private func nextRenderGeneration() -> UInt64 {
        renderGenerationLock.lock()
        _renderGeneration &+= 1
        let value = _renderGeneration
        renderGenerationLock.unlock()
        return value
    }

    private func isCurrentRenderGeneration(_ generation: UInt64) -> Bool {
        renderGenerationLock.lock()
        let current = _renderGeneration
        renderGenerationLock.unlock()
        return current == generation
    }

    func render(
        messages: [ChatMessage],
        sessionId: String? = nil,
        liveStatusText: String? = nil,
        failedDeliveryMessageIds: Set<UUID> = [],
        animated: Bool = true,
        scrollToBottomAnimated: Bool? = nil
    ) {
        let scrollToBottomAnimated = scrollToBottomAnimated ?? animated
        let generation = nextRenderGeneration()
        let theme = self.theme
        let themeIdentity = self.themeIdentity
        let thoughtTheme = self.thoughtTheme
        let thoughtThemeIdentity = self.thoughtThemeIdentity
        let expandedThoughtIdsSnapshot = self.expandedThoughtEntryIds
        let preprocessLinks = self.actionHandlers.onOpenLink != nil
        let previousEntriesSnapshot = self.rawEntries
        let previousSessionIdSnapshot = self.currentSessionId
        let previousWindowStartSnapshot = self.windowStartIndex
        let hadInitializedWindow = self.hasInitializedWindow

        updateQueue.async { [weak self] in
            guard let self, self.isCurrentRenderGeneration(generation) else { return }
            let newEntries = mapper.entries(
                from: messages,
                liveStatusText: liveStatusText,
                failedDeliveryMessageIds: failedDeliveryMessageIds
            )
            guard self.isCurrentRenderGeneration(generation) else { return }

            let isReset = !hadInitializedWindow || Self.shouldResetWindow(
                previousEntries: previousEntriesSnapshot,
                newEntries: newEntries,
                previousSessionId: previousSessionIdSnapshot,
                newSessionId: sessionId
            )
            let initialStart = Self.initialWindowStartIndex(for: newEntries)
            let prewarmStart: Int
            if isReset {
                prewarmStart = initialStart
            } else {
                prewarmStart = min(previousWindowStartSnapshot, initialStart)
            }
            let clampedPrewarmStart = min(max(0, prewarmStart), newEntries.count)
            let windowSlice = newEntries[clampedPrewarmStart..<newEntries.count]
            let prewarmedCount = self.prewarmMarkdownEntries(
                windowSlice,
                generation: generation,
                theme: theme,
                themeIdentity: themeIdentity,
                thoughtTheme: thoughtTheme,
                thoughtThemeIdentity: thoughtThemeIdentity,
                expandedThoughtIds: expandedThoughtIdsSnapshot,
                preprocessLinks: preprocessLinks
            )
            guard let prewarmedCount, self.isCurrentRenderGeneration(generation) else { return }

            let messageLookup = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })

            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCurrentRenderGeneration(generation) else { return }
                let mainReset = !self.hasInitializedWindow || Self.shouldResetWindow(
                    previousEntries: self.rawEntries,
                    newEntries: newEntries,
                    previousSessionId: self.currentSessionId,
                    newSessionId: sessionId
                )
                self.rawEntries = newEntries
                self.messagesById = messageLookup
                self.currentSessionId = sessionId
                self.lastPrewarmCountForTesting = prewarmedCount
                self.pruneExpandedThoughtState(using: newEntries)

                let mainInitialStart = Self.initialWindowStartIndex(for: newEntries)
                if mainReset {
                    self.windowSessionToken &+= 1
                    self.windowStartIndex = mainInitialStart
                    self.hasInitializedWindow = true
                    self.isExpandingWindow = false
                    self.hasPendingWindowCommit = false
                    self.pendingCommitAnimated = false
                    self.pendingCommitScrollToBottomAnimated = false
                    self.pendingCommitPreserveScrollAnchor = false
                    self.isAutoScrollingToBottom = true
                } else {
                    self.windowStartIndex = min(self.windowStartIndex, mainInitialStart)
                }

                self.commitCurrentWindow(
                    animated: animated,
                    scrollToBottomAnimated: scrollToBottomAnimated,
                    preserveScrollAnchor: false
                )
            }
        }
    }

    /// Prewarms only the provided entry slice. Returns `nil` if cancelled by a newer render generation.
    private func prewarmMarkdownEntries<S: Collection>(
        _ slice: S,
        generation: UInt64?,
        theme: MarkdownTheme,
        themeIdentity: Int,
        thoughtTheme: MarkdownTheme,
        thoughtThemeIdentity: Int,
        expandedThoughtIds: Set<String>,
        preprocessLinks: Bool
    ) -> Int? where S.Element == ChatEntry {
        var prewarmedCount = 0
        for (idx, entry) in slice.enumerated() {
            if let generation, idx & 15 == 15, !isCurrentRenderGeneration(generation) {
                return nil
            }
            guard !entry.text.isEmpty else { continue }
            let shouldPrewarm: Bool
            let entryTheme: MarkdownTheme
            let entryThemeId: Int
            switch entry.kind {
            case .assistantMarkdown, .assistantPlan:
                shouldPrewarm = true
                entryTheme = theme
                entryThemeId = themeIdentity
            case .assistantThought:
                shouldPrewarm = entry.isStreaming || expandedThoughtIds.contains(entry.id)
                entryTheme = thoughtTheme
                entryThemeId = thoughtThemeIdentity
            default:
                shouldPrewarm = false
                entryTheme = theme
                entryThemeId = themeIdentity
            }
            if shouldPrewarm {
                _ = markdownCache.package(
                    for: entry.id,
                    content: entry.text,
                    theme: entryTheme,
                    themeIdentity: entryThemeId,
                    preprocessPathLinks: preprocessLinks
                )
                prewarmedCount += 1
            }
        }
        return prewarmedCount
    }

    // MARK: - Top Window Progressive Expansion (TD-1)

    private func maybeTriggerTopWindowExpansionIfNeeded() {
        guard !isAutoScrollingToBottom,
              !isApplyingSnapshot,
              !isExpandingWindow,
              windowStartIndex > 0,
              listView.contentSize.height > listView.bounds.height else {
            return
        }
        let distanceFromTop = listView.contentOffset.y - listView.minimumContentOffset.y
        guard distanceFromTop <= Self.topExpansionThreshold else { return }

        let oldStart = windowStartIndex
        let newStart = max(0, oldStart - Self.prependBatchSize)
        guard newStart < oldStart, oldStart <= rawEntries.count else { return }

        let prefixSlice = Array(rawEntries[newStart..<oldStart])
        let expectedSessionToken = windowSessionToken
        let theme = self.theme
        let themeIdentity = self.themeIdentity
        let thoughtTheme = self.thoughtTheme
        let thoughtThemeIdentity = self.thoughtThemeIdentity
        let expandedThoughtIdsSnapshot = self.expandedThoughtEntryIds
        let preprocessLinks = self.actionHandlers.onOpenLink != nil

        isExpandingWindow = true

        updateQueue.async { [weak self] in
            guard let self else { return }
            let prewarmedCount = self.prewarmMarkdownEntries(
                prefixSlice,
                generation: nil,
                theme: theme,
                themeIdentity: themeIdentity,
                thoughtTheme: thoughtTheme,
                thoughtThemeIdentity: thoughtThemeIdentity,
                expandedThoughtIds: expandedThoughtIdsSnapshot,
                preprocessLinks: preprocessLinks
            ) ?? 0

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.windowSessionToken == expectedSessionToken else { return }
                self.isExpandingWindow = false
                self.lastPrewarmCountForTesting = prewarmedCount
                self.windowStartIndex = min(self.windowStartIndex, newStart)
                self.commitCurrentWindow(
                    animated: false,
                    scrollToBottomAnimated: false,
                    preserveScrollAnchor: true
                )
            }
        }
    }

    // MARK: - Scrolling & UX-1 Last Prompt Jump

    func scrollToBottom(animated: Bool = true) {
        let target = listView.maximumContentOffset
        if abs(listView.contentOffset.y - target.y) <= 0.5 {
            isAutoScrollingToBottom = true
            reportScrollStates(forceAtBottom: true)
            return
        }
        if animated {
            listView.scroll(to: target)
        } else {
            listView.cancelCurrentScrolling()
            listView.setContentOffset(target, animated: false)
        }
        isAutoScrollingToBottom = true
        reportScrollStates(forceAtBottom: true)
    }

    func scrollToLastUserPrompt(animated: Bool = true) {
        isAutoScrollingToBottom = false
        guard let targetY = clampedLastUserPromptTargetY() else {
            reportScrollStates()
            return
        }
        let targetPoint = CGPoint(x: listView.contentOffset.x, y: targetY)
        if animated {
            listView.scroll(to: targetPoint)
        } else {
            listView.cancelCurrentScrolling()
            listView.setContentOffset(targetPoint, animated: false)
            listView.layoutIfNeeded()
        }
        reportScrollStates()
    }

    func clampedLastUserPromptTargetY() -> CGFloat? {
        guard let targetIndex = Self.lastUserPromptTargetIndex(in: renderedEntries) else {
            return nil
        }
        let entry = renderedEntries[targetIndex]
        let rowRect = rectForEntry(at: targetIndex, in: renderedEntries)
        return Self.targetOffsetY(
            for: entry.kind,
            rowRect: rowRect,
            minimumOffsetY: listView.minimumContentOffset.y,
            maximumOffsetY: listView.maximumContentOffset.y
        )
    }

    func rectForEntry(at index: Int, in currentEntries: [ChatEntry]) -> CGRect {
        guard currentEntries.indices.contains(index) else { return .zero }
        let liveRect = listView.rectForRow(at: index)
        if liveRect != .zero {
            return liveRect
        }
        var y: CGFloat = listView.topInset
        for i in 0..<index {
            y += listView(listView, heightFor: currentEntries[i], at: i)
        }
        let height = listView(listView, heightFor: currentEntries[index], at: index)
        return CGRect(x: 0, y: y, width: listView.bounds.width, height: height)
    }

    private func computeCanScrollToLastPrompt() -> Bool {
        let targetIndex = Self.lastUserPromptTargetIndex(in: renderedEntries)
        let clampedTarget = clampedLastUserPromptTargetY()
        return Self.shouldShowScrollToLastPromptButton(
            hasUserPrompt: targetIndex != nil,
            contentOffsetY: listView.contentOffset.y,
            clampedTargetY: clampedTarget,
            minimumOffsetY: listView.minimumContentOffset.y,
            maximumOffsetY: listView.maximumContentOffset.y,
            isSlashOverlayEmpty: true
        )
    }

    private func reportScrollStates(forceAtBottom: Bool? = nil) {
        let atBottom = forceAtBottom ?? isContentOffsetNearBottom()
        reportAtBottomIfChanged(atBottom)
        reportCanScrollToLastPromptIfChanged(computeCanScrollToLastPrompt())
    }

    private func updateAutoScrollingFromCurrentOffset() {
        let isNearBottom = isContentOffsetNearBottom()
        if isNearBottom {
            isAutoScrollingToBottom = true
        }
        reportScrollStates(forceAtBottom: isNearBottom)
        flushPendingEntriesIfPossible()
    }

    private func isContentOffsetNearBottom() -> Bool {
        abs(listView.contentOffset.y - listView.maximumContentOffset.y) <= autoScrollTolerance
    }

    private func reportAtBottomIfChanged(_ isAtBottom: Bool) {
        guard lastReportedAtBottom != isAtBottom else { return }
        lastReportedAtBottom = isAtBottom
        onAtBottomChanged?(isAtBottom)
    }

    private func reportCanScrollToLastPromptIfChanged(_ canScroll: Bool) {
        guard lastReportedCanScrollToLastPrompt != canScroll else { return }
        lastReportedCanScrollToLastPrompt = canScroll
        onCanScrollToLastPromptChanged?(canScroll)
    }

    // MARK: - Window Slicing & Atomic Safe-Point Commit

    private func isThoughtExpanded(for entry: ChatEntry) -> Bool {
        entry.isStreaming || expandedThoughtEntryIds.contains(entry.id)
    }

    private func pruneExpandedThoughtState(using entries: [ChatEntry]) {
        let validIds = Set(entries.lazy.filter { $0.kind == .assistantThought }.map(\.id))
        expandedThoughtEntryIds.formIntersection(validIds)
    }

    private func currentWindowVisibleEntries() -> [ChatEntry] {
        let start = min(max(0, windowStartIndex), rawEntries.count)
        let sliced = rawEntries[start..<rawEntries.count]
        return visibleEntries(from: sliced)
    }

    private func visibleEntries<S: Collection>(from entries: S) -> [ChatEntry] where S.Element == ChatEntry {
        entries.map { entry in
            switch entry.kind {
            case .assistantThought:
                let expanded = isThoughtExpanded(for: entry)
                if expanded {
                    return entry.withContentHashSalt(Self.thoughtExpandedHashSalt)
                }
                return entry
            case .assistantMermaid:
                if mermaidRefreshSalt != 0 {
                    return entry.withContentHashSalt(mermaidRefreshSalt)
                }
                return entry
            default:
                return entry
            }
        }
    }

    private func toggleThoughtExpansion(entryId: String) {
        guard let entry = rawEntries.first(where: { $0.id == entryId && $0.kind == .assistantThought }) else {
            return
        }
        guard !entry.isStreaming else { return }

        if expandedThoughtEntryIds.contains(entryId) {
            expandedThoughtEntryIds.remove(entryId)
        } else {
            expandedThoughtEntryIds.insert(entryId)
        }

        commitCurrentWindow(animated: true, scrollToBottomAnimated: true, preserveScrollAnchor: false)
    }

    private func commitCurrentWindow(
        animated: Bool,
        scrollToBottomAnimated: Bool,
        preserveScrollAnchor: Bool
    ) {
        if shouldDeferEntriesApplication() {
            hasPendingWindowCommit = true
            pendingCommitAnimated = pendingCommitAnimated || animated
            pendingCommitScrollToBottomAnimated = pendingCommitScrollToBottomAnimated || scrollToBottomAnimated
            pendingCommitPreserveScrollAnchor = pendingCommitPreserveScrollAnchor || preserveScrollAnchor
            return
        }

        hasPendingWindowCommit = false
        pendingCommitAnimated = false
        pendingCommitScrollToBottomAnimated = false
        pendingCommitPreserveScrollAnchor = false

        let newVisible = currentWindowVisibleEntries()
        let diff = ChatRenderDiff.make(old: renderedEntries, new: newVisible)
        if diff.isEmpty {
            reportScrollStates()
            return
        }

        let detectedPrepend: Bool = {
            guard !isAutoScrollingToBottom,
                  let oldFirstId = renderedEntries.first?.id,
                  let newIndexOfOldFirst = newVisible.firstIndex(where: { $0.id == oldFirstId }) else {
                return false
            }
            return newIndexOfOldFirst > 0
        }()
        let shouldPreserveAnchor = preserveScrollAnchor || detectedPrepend

        if shouldPreserveAnchor && !renderedEntries.isEmpty {
            let anchorIndex = firstVisibleAnchorIndex(in: renderedEntries)
            let anchorEntryId = renderedEntries[anchorIndex].id
            let oldAnchorRect = rectForEntry(at: anchorIndex, in: renderedEntries)
            let oldOffsetY = listView.contentOffset.y
            let oldRelativeY = oldAnchorRect.minY - oldOffsetY

            isApplyingSnapshot = true
            renderedEntries = newVisible
            entries = newVisible
            dataSource.applySnapshot(using: newVisible, animatingDifferences: false)
            listView.layoutIfNeeded()

            if let newAnchorIndex = newVisible.firstIndex(where: { $0.id == anchorEntryId }) {
                let newAnchorRect = rectForEntry(at: newAnchorIndex, in: newVisible)
                let rawTargetY = newAnchorRect.minY - oldRelativeY
                let clampedTargetY = min(
                    max(rawTargetY, listView.minimumContentOffset.y),
                    listView.maximumContentOffset.y
                )
                listView.cancelCurrentScrolling()
                listView.setContentOffset(CGPoint(x: listView.contentOffset.x, y: clampedTargetY), animated: false)
                listView.layoutIfNeeded()
            }
            isApplyingSnapshot = false
            reportScrollStates()
            return
        }

        isApplyingSnapshot = true
        renderedEntries = newVisible
        entries = newVisible
        dataSource.applySnapshot(using: newVisible, animatingDifferences: animated)
        listView.layoutIfNeeded()
        isApplyingSnapshot = false

        if isAutoScrollingToBottom {
            scrollToBottom(animated: scrollToBottomAnimated)
        } else {
            reportScrollStates()
        }
    }

    private func firstVisibleAnchorIndex(in currentEntries: [ChatEntry]) -> Int {
        if let firstVisible = listView.indicesForVisibleRows.first,
           currentEntries.indices.contains(firstVisible) {
            return firstVisible
        }
        let visibleTop = listView.contentOffset.y
        for idx in currentEntries.indices {
            let rect = rectForEntry(at: idx, in: currentEntries)
            if rect.maxY > visibleTop {
                return idx
            }
        }
        return 0
    }

    func shouldDeferEntriesApplication() -> Bool {
        if isAutoScrollingToBottom {
            return false
        }
        return simulateUserScrollingForTesting
            || listView.isTracking
            || listView.isDragging
            || listView.isDecelerating
    }

    private func flushPendingEntriesIfPossible() {
        guard !shouldDeferEntriesApplication() else { return }
        guard hasPendingWindowCommit else { return }
        let animated = pendingCommitAnimated
        let scrollToBottomAnimated = pendingCommitScrollToBottomAnimated
        let preserveScrollAnchor = pendingCommitPreserveScrollAnchor
        hasPendingWindowCommit = false
        pendingCommitAnimated = false
        pendingCommitScrollToBottomAnimated = false
        pendingCommitPreserveScrollAnchor = false

        commitCurrentWindow(
            animated: animated,
            scrollToBottomAnimated: scrollToBottomAnimated,
            preserveScrollAnchor: preserveScrollAnchor
        )
    }

    private func boundingHeight(for text: String, font: UIFont, width: CGFloat, lineLimit: Int = 0) -> CGFloat {
        ChatTextMetrics.measureSize(for: text, font: font, maxWidth: width, lineLimit: lineLimit).height
    }

    private static func makeThoughtMarkdownTheme(from baseTheme: MarkdownTheme) -> MarkdownTheme {
        var thoughtTheme = baseTheme
        let thoughtBodyFont = baseTheme.fonts.footnote.withWeight(.medium)
        thoughtTheme.align(to: thoughtBodyFont.pointSize)
        thoughtTheme.fonts.body = thoughtBodyFont
        thoughtTheme.fonts.bold = thoughtBodyFont
        thoughtTheme.fonts.italic = thoughtBodyFont
        thoughtTheme.fonts.footnote = thoughtBodyFont
        thoughtTheme.fonts.codeInline = UIFont.monospacedSystemFont(ofSize: thoughtBodyFont.pointSize, weight: .medium)
        thoughtTheme.fonts.code = UIFont.monospacedSystemFont(
            ofSize: ceil(thoughtBodyFont.pointSize * MarkdownTheme.codeScale),
            weight: .medium
        )
        return thoughtTheme
    }
}

extension HighPerformanceChatListView: UIScrollViewDelegate {
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isAutoScrollingToBottom = false
        reportScrollStates(forceAtBottom: false)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateAutoScrollingFromCurrentOffset()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            updateAutoScrollingFromCurrentOffset()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isApplyingSnapshot else { return }
        reportScrollStates()
        maybeTriggerTopWindowExpansionIfNeeded()
    }
}

extension HighPerformanceChatListView: ListViewAdapter {
    func listView(_ listView: ListViewKit.ListView, rowKindFor item: ItemType, at index: Int) -> RowKind {
        guard let entry = item as? ChatEntry else {
            assertionFailure("Unexpected item type")
            return RowType.system
        }

        switch entry.kind {
        case .userText:
            return RowType.userText
        case .userImages:
            return RowType.userImages
        case .assistantMarkdown:
            return RowType.assistantMarkdown
        case .assistantThought:
            return RowType.assistantThought
        case .assistantPlan:
            return RowType.assistantPlan
        case .assistantMermaid:
            return RowType.assistantMermaid
        case .toolCall:
            return RowType.toolCall
        case .fileChanges:
            return RowType.fileChanges
        case .system:
            return RowType.system
        case .error:
            return RowType.error
        case .streamingIndicator:
            return RowType.streaming
        }
    }

    func listViewMakeRow(for kind: RowKind) -> ListViewKit.ListRowView {
        guard let kind = kind as? RowType else {
            return ListRowView()
        }

        switch kind {
        case .userText:
            return UserTextRowView()
        case .userImages:
            return UserImagesRowView()
        case .assistantMarkdown:
            return MarkdownRowView(style: .assistant)
        case .assistantThought:
            return ThoughtRowView()
        case .assistantPlan:
            return MarkdownRowView(style: .plan)
        case .assistantMermaid:
            return MermaidRowView()
        case .toolCall:
            return ToolCallRowView()
        case .fileChanges:
            return FileChangesRowView()
        case .system:
            return SystemRowView(isError: false)
        case .error:
            return SystemRowView(isError: true)
        case .streaming:
            return StreamingIndicatorRowView()
        }
    }

    func listView(_ listView: ListViewKit.ListView, heightFor item: ItemType, at index: Int) -> CGFloat {
        guard let entry = item as? ChatEntry else {
            return 44
        }

        let width = max(0, listView.bounds.width - Self.rowInsets.left - Self.rowInsets.right)
        if width <= 0 {
            return 0
        }

        if entry.kind == .assistantMermaid {
            // Never store placeholder 160pt in ChatHeightCache.shared (AC-603);
            // dynamically measure from MermaidRenderer.shared cached outcome & appearance.
            let isDark = (traitCollection.userInterfaceStyle == .dark)
            let outcome = MermaidRenderer.shared.cachedOutcome(source: entry.text, isDark: isDark)
            let rowHeight = MermaidRowView.measureHeight(
                source: entry.text,
                outcome: outcome,
                contentWidth: width
            )
            return rowHeight + Self.rowInsets.bottom
        }

        if let cached = heightCache.height(for: entry, width: width) {
            return cached
        }

        let preprocessLinks = actionHandlers.onOpenLink != nil
        let height: CGFloat
        switch entry.kind {
        case .userText:
            height = UserTextRowView.measuredRowHeight(
                for: entry.text,
                rowWidth: width,
                showsRetryButton: entry.showsRetryButton,
                isImagePlaceholder: entry.isImagePlaceholder
            )

        case .userImages:
            height = 80

        case .assistantMarkdown:
            if sizingMarkdownView.theme != theme {
                sizingMarkdownView.theme = theme
            }
            let package = markdownCache.package(
                for: entry.id,
                content: entry.text,
                theme: theme,
                themeIdentity: themeIdentity,
                preprocessPathLinks: preprocessLinks
            )
            sizingMarkdownView.setMarkdownManually(package)
            let markdownWidth = max(0, width - (MarkdownStyle.assistant.horizontalPadding * 2))
            let size = sizingMarkdownView.boundingSize(for: markdownWidth)
            height = ceil(size.height) + (MarkdownStyle.assistant.verticalPadding * 2)

        case .assistantPlan:
            if sizingMarkdownView.theme != theme {
                sizingMarkdownView.theme = theme
            }
            let package = markdownCache.package(
                for: entry.id,
                content: entry.text,
                theme: theme,
                themeIdentity: themeIdentity,
                preprocessPathLinks: preprocessLinks
            )
            sizingMarkdownView.setMarkdownManually(package)
            let markdownWidth = max(0, width - (MarkdownStyle.plan.horizontalPadding * 2))
            let size = sizingMarkdownView.boundingSize(for: markdownWidth)
            height = ceil(size.height) + (MarkdownStyle.plan.verticalPadding * 2)

        case .assistantThought:
            let isExpanded = isThoughtExpanded(for: entry)
            if isExpanded {
                if sizingMarkdownView.theme != thoughtTheme {
                    sizingMarkdownView.theme = thoughtTheme
                }
                let package = markdownCache.package(
                    for: entry.id,
                    content: entry.text,
                    theme: thoughtTheme,
                    themeIdentity: thoughtThemeIdentity,
                    preprocessPathLinks: preprocessLinks
                )
                sizingMarkdownView.setMarkdownManually(package)
                let markdownWidth = max(0, width - (ThoughtRowView.horizontalPadding * 2))
                let markdownSize = sizingMarkdownView.boundingSize(for: markdownWidth)
                height = ThoughtRowView.collapsedHeight + ThoughtRowView.contentSpacing + ceil(markdownSize.height) + ThoughtRowView.bottomPadding
            } else {
                height = ThoughtRowView.collapsedHeight
            }

        case .assistantMermaid:
            height = MermaidRowView.placeholderHeight

        case .toolCall:
            let payload = ToolCallRowView.Payload(entry: entry)
            height = ToolCallRowView.estimatedHeight(for: payload, width: width)

        case .fileChanges:
            height = FileChangesRowView.estimatedHeight(for: entry.fileChanges, width: width)

        case .system, .error:
            height = SystemRowView.estimatedHeight(for: entry.text, width: width)

        case .streamingIndicator:
            height = 34
        }

        let finalHeight = height + Self.rowInsets.bottom
        heightCache.store(height: finalHeight, for: entry, width: width)
        return finalHeight
    }

    func listView(_ listView: ListViewKit.ListView, configureRowView rowView: ListViewKit.ListRowView, for item: ItemType, at index: Int) {
        guard let entry = item as? ChatEntry else {
            return
        }

        switch rowView {
        case let row as UserTextRowView:
            row.configure(
                text: entry.text,
                messageId: entry.messageId,
                showsRetryButton: entry.showsRetryButton,
                isImagePlaceholder: entry.isImagePlaceholder,
                onRetry: actionHandlers.onRetryFailedMessage,
                onDeleteFailedMessage: actionHandlers.onDeleteFailedMessage,
                onCopyFullText: actionHandlers.onCopyFullText,
                onSelectText: actionHandlers.onSelectText
            )

        case let row as UserImagesRowView:
            row.configure(
                images: entry.images,
                messageId: entry.messageId,
                showsRetryButton: entry.showsRetryButton,
                onRetry: actionHandlers.onRetryFailedMessage,
                onDeleteFailedMessage: actionHandlers.onDeleteFailedMessage
            )

        case let row as MarkdownRowView:
            let preprocessLinks = actionHandlers.onOpenLink != nil
            let package = markdownCache.package(
                for: entry.id,
                content: entry.text,
                theme: theme,
                themeIdentity: themeIdentity,
                preprocessPathLinks: preprocessLinks
            )
            let resolvedCopyText: String
            if entry.kind == .assistantMarkdown, let fullMessage = messagesById[entry.messageId] {
                let merged = Self.fullAssistantMarkdown(for: fullMessage)
                resolvedCopyText = merged.isEmpty ? entry.text : merged
            } else {
                resolvedCopyText = entry.text
            }
            let messageId = entry.messageId
            let entryKind = entry.kind
            let fallbackText = entry.text
            row.setMarkdown(
                package,
                renderToken: "\(entry.id)#\(entry.contentHash)",
                accessibleText: entry.text,
                copyableText: resolvedCopyText,
                copyTextProvider: { [weak self] in
                    guard entryKind == .assistantMarkdown,
                          let fullMessage = self?.messagesById[messageId] else {
                        return fallbackText
                    }
                    let merged = Self.fullAssistantMarkdown(for: fullMessage)
                    return merged.isEmpty ? fallbackText : merged
                },
                onOpenLink: actionHandlers.onOpenLink,
                onCopyFullText: actionHandlers.onCopyFullText,
                onSelectText: actionHandlers.onSelectText
            )

        case let row as ThoughtRowView:
            let preprocessLinks = actionHandlers.onOpenLink != nil
            let isExpanded = isThoughtExpanded(for: entry)
            let package = isExpanded
                ? markdownCache.package(
                    for: entry.id,
                    content: entry.text,
                    theme: thoughtTheme,
                    themeIdentity: thoughtThemeIdentity,
                    preprocessPathLinks: preprocessLinks
                )
                : nil
            row.configure(
                markdown: package,
                theme: thoughtTheme,
                renderToken: "\(entry.id)#\(entry.contentHash)",
                isExpanded: isExpanded,
                isStreaming: entry.isStreaming,
                onToggle: { [weak self] in
                    self?.toggleThoughtExpansion(entryId: entry.id)
                },
                onOpenLink: actionHandlers.onOpenLink
            )

        case let row as MermaidRowView:
            row.configure(
                source: entry.text,
                renderToken: "\(entry.id)#\(entry.contentHash)",
                onOpenFullscreen: actionHandlers.onOpenMermaidFullscreen
            )

        case let row as ToolCallRowView:
            let payload = ToolCallRowView.Payload(entry: entry)
            row.configure(
                payload: payload,
                onACPPermission: { [weak self] requestId, optionId in
                    self?.actionHandlers.onACPPermissionResponse?(requestId, optionId)
                }
            )

        case let row as FileChangesRowView:
            row.configure(
                items: entry.fileChanges,
                onUndo: { [weak self] in
                    self?.actionHandlers.onUndoFileChanges?()
                },
                onReview: { [weak self] items in
                    self?.actionHandlers.onReviewFileChanges?(items)
                }
            )

        case let row as SystemRowView:
            row.configure(
                text: entry.text,
                onCopyFullText: actionHandlers.onCopyFullText,
                onSelectText: actionHandlers.onSelectText
            )

        case let row as StreamingIndicatorRowView:
            row.text = entry.text

        default:
            break
        }
    }
}
#endif
