import Foundation
import SwiftUI
import Observation
import ACP
import ACPClient

@MainActor
@Observable
final class ChatTranscriptState {
    var isAtBottom: Bool = true
    var canScrollToLastPrompt: Bool = false

    @ObservationIgnored
    weak var listView: HighPerformanceChatListView?

    @ObservationIgnored
    var scrollToBottomHandler: ((Bool) -> Void)?

    @ObservationIgnored
    var scrollToLastPromptHandler: ((Bool) -> Void)?

    func scrollToBottom(animated: Bool = true) {
        if let listView {
            listView.scrollToBottom(animated: animated)
            return
        }
        scrollToBottomHandler?(animated)
    }

    func scrollToLastUserPrompt(animated: Bool = true) {
        if let listView {
            listView.scrollToLastUserPrompt(animated: animated)
            return
        }
        scrollToLastPromptHandler?(animated)
    }
}

struct ChatEntryActionHandlers {
    var onACPPermissionResponse: ((ACP.ID, String) -> Void)?
    var onUndoFileChanges: (() -> Void)?
    var onReviewFileChanges: (([FileChangeSummaryItem]) -> Void)?
    var onOpenLink: ((String) -> Void)?
    var onOpenMermaidFullscreen: ((String) -> Void)?
    var onRetryFailedMessage: ((UUID) -> Void)?
    var onDeleteFailedMessage: ((UUID) -> Void)?
    var onCopyFullText: ((String) -> Void)?
    var onSelectText: ((String) -> Void)?

    static let none = ChatEntryActionHandlers()
}

struct ChatRendererConfig {
    var autoScrollTolerance: CGFloat = 4
    var maxMarkdownCharacters: Int = 20000
    var enablePerformanceLogging: Bool = false

    static let `default` = ChatRendererConfig()
}
