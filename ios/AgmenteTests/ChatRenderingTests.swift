import Foundation
import SwiftUI
import MarkdownView
import Testing
import ACP
import ACPClient
#if canImport(UIKit)
import UIKit
#endif
@testable import Agmente

// SC-AC-052: ChatRendering SystemRowView multiline & ACP permissionOptions regression.
struct ChatRenderingTests {

    @Test func entryMapperGeneratesExpectedKinds() {
        let user = ChatMessage(role: .user, content: "hello", isStreaming: false)

        let assistant = ChatMessage(
            role: .assistant,
            content: "",
            isStreaming: true,
            segments: [
                AssistantSegment(kind: .message, text: "answer"),
                AssistantSegment(kind: .thought, text: "thinking"),
            ]
        )

        let mapper = ChatEntryMapper()
        let entries = mapper.entries(from: [user, assistant])

        #expect(entries.contains(where: { $0.kind == .userText }))
        #expect(entries.contains(where: { $0.kind == .assistantMarkdown }))
        #expect(entries.contains(where: { $0.kind == .assistantThought }))
        #expect(entries.contains(where: { $0.kind == .streamingIndicator }))
    }

    @Test func entryMapperExtractsFileChangeSummary() {
        let toolCall = ToolCallDisplay(
            toolCallId: "tc1",
            title: "Edit: Sources/File.swift",
            kind: "edit",
            status: "completed",
            output: "@@ -1 +1 @@\n-old\n+new"
        )
        let assistant = ChatMessage(
            role: .assistant,
            content: "",
            isStreaming: false,
            segments: [AssistantSegment(kind: .toolCall, text: toolCall.title, toolCall: toolCall)]
        )

        let mapper = ChatEntryMapper()
        let entries = mapper.entries(from: [assistant])

        #expect(entries.contains(where: { $0.kind == .fileChanges }))
    }

    @Test func renderDiffDetectsInsertUpdateRemove() {
        let oldEntries: [ChatEntry] = [
            .userText(messageId: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!, text: "a"),
            .system(messageId: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!, text: "b", isError: false),
        ]
        let newEntries: [ChatEntry] = [
            .userText(messageId: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!, text: "a updated"),
            .assistantMarkdown(
                messageId: UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!,
                segmentId: UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!,
                text: "new"
            ),
        ]

        let diff = ChatRenderDiff.make(old: oldEntries, new: newEntries)

        #expect(diff.updated.count == 1)
        #expect(diff.inserted.count == 1)
        #expect(diff.removed.count == 1)
    }

    @Test func scrollAnimationPolicy_NoAnimationBeforeFirstRender() {
        let oldMessages: [ChatMessage] = []
        let newMessages = [makeMessage(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", content: "hello")]

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: oldMessages,
            to: newMessages,
            hasRendered: false
        )

        #expect(result == false)
    }

    @Test func scrollAnimationPolicy_NoAnimationForHistoryHydration() {
        let oldMessages: [ChatMessage] = []
        let newMessages = [
            makeMessage(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", content: "1"),
            makeMessage(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", content: "2"),
            makeMessage(id: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC", content: "3"),
        ]

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: oldMessages,
            to: newMessages,
            hasRendered: true
        )

        #expect(result == false)
    }

    @Test func scrollAnimationPolicy_AnimatesForTailAppend() {
        let oldMessages = [
            makeMessage(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", content: "1"),
            makeMessage(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", content: "2"),
        ]
        let newMessages = oldMessages + [
            makeMessage(id: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC", content: "3"),
        ]

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: oldMessages,
            to: newMessages,
            hasRendered: true
        )

        #expect(result == true)
    }

    @Test func scrollAnimationPolicy_NoAnimationWhenInsertedBeyondThreshold() {
        let oldMessages = [
            makeMessage(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", content: "1"),
        ]
        let newMessages = oldMessages + [
            makeMessage(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", content: "2"),
            makeMessage(id: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC", content: "3"),
            makeMessage(id: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD", content: "4"),
            makeMessage(id: "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE", content: "5"),
        ]

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: oldMessages,
            to: newMessages,
            hasRendered: true
        )

        #expect(result == false)
    }

    @Test func scrollAnimationPolicy_AnimatesForStreamingUpdate() {
        let oldLast = makeMessage(
            id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            content: "partial",
            isStreaming: true
        )
        var newLast = oldLast
        newLast.content = "partial plus more"

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: [oldLast],
            to: [newLast],
            hasRendered: true
        )

        #expect(result == true)
    }

    @Test func scrollAnimationPolicy_NoAnimationForSessionSwitchWithReorder() {
        let oldMessages = [
            makeMessage(id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA", content: "1"),
            makeMessage(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", content: "2"),
            makeMessage(id: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC", content: "3"),
        ]
        let newMessages = [
            makeMessage(id: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF", content: "new session"),
            makeMessage(id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB", content: "2"),
            makeMessage(id: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC", content: "3"),
        ]

        let result = ChatScrollAnimationPolicy.shouldAnimateScrollToBottom(
            from: oldMessages,
            to: newMessages,
            hasRendered: true
        )

        #expect(result == false)
    }

    private func makeMessage(
        id: String,
        content: String,
        isStreaming: Bool = false
    ) -> ChatMessage {
        let stored = StoredMessageInfo(
            messageId: UUID(uuidString: id)!,
            role: ChatMessage.Role.assistant.rawValue,
            content: content,
            createdAt: Date(timeIntervalSince1970: 0),
            segmentsData: nil
        )
        var message = ChatMessage(from: stored)
        message.isStreaming = isStreaming
        return message
    }

#if canImport(UIKit)
    @MainActor
    @Test func highPerformanceChatListView_Renders700ToolCallsWithoutHanging() async throws {
        var messages: [ChatMessage] = []
        for turn in 0..<20 {
            messages.append(ChatMessage(role: .user, content: "User prompt \(turn)", isStreaming: false))
            var segments: [AssistantSegment] = [
                AssistantSegment(kind: .thought, text: "Internal reasoning paragraph **\(turn)** with markdown\n- step 1\n- step 2")
            ]
            for t in 0..<35 {
                let id = "tc-\(turn)-\(t)"
                segments.append(AssistantSegment(
                    kind: .toolCall,
                    text: "[read] File\(t).swift",
                    toolCall: ToolCallDisplay(
                        toolCallId: id,
                        title: "Read Sources/Module/File\(t).swift",
                        kind: "read",
                        status: "completed"
                    )
                ))
            }
            segments.append(AssistantSegment(
                kind: .message,
                text: "Summary for turn **\(turn)** with `code` and clean output."
            ))
            messages.append(ChatMessage(role: .assistant, content: "Summary \(turn)", isStreaming: false, segments: segments))
        }

        let start = CFAbsoluteTimeGetCurrent()
        let view = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        view.render(messages: messages, animated: false, scrollToBottomAnimated: false)

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            view.layoutIfNeeded()
            if view.subviews.compactMap({ $0 as? UIScrollView }).first?.contentSize.height ?? 0 > 1000 {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let scrollView = view.subviews.compactMap { $0 as? UIScrollView }.first
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect((scrollView?.contentSize.height ?? 0) > 1000)
        #expect(elapsed < 5.0)
    }

    @MainActor
    @Test func chatTextMetrics_ShrinkWrapsShortTextAndMeasuresLargePromptQuickly() {
        let font = UIFont.preferredFont(forTextStyle: .callout)
        let shortSize = ChatTextMetrics.measureSize(for: "Hi", font: font, maxWidth: 300)
        #expect(shortSize.width > 0 && shortSize.width < 60)
        #expect(shortSize.height > 0 && shortSize.height < 40)

        let hugeText = String(repeating: "## 证据包审查段落\n检查 `SessionDetailView.swift:424-448` 与并发状态流。\n", count: 900)
        let start = CFAbsoluteTimeGetCurrent()
        let hugeSize = ChatTextMetrics.measureSize(for: hugeText, font: font, maxWidth: 295)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        #expect(hugeSize.height > 10_000)
        #expect(elapsedMs < 1_000, "CoreText measurement took \(elapsedMs)ms")
    }

    @MainActor
    @Test func highPerformanceChatListView_RendersHugeUserPromptAndReentryQuickly() async throws {
        let userBlock = String(repeating: "## 证据包审查段落\n检查 `SessionDetailView.swift:424-448` 与 `ACPSessionViewModel.swift:212-220` 的并发状态流与缓存边界。\n| 项 | 状态 | 说明 |\n|---|---|---|\n| AC-1 | OK | 正常 |\n", count: 380)
        let mdPara = "- 核验 `HighPerformanceChatListView`、`ChatMarkdownPackageCache`、`ListViewKit`、`MarkdownTextView` 在 `session/load` 回放与切入切出时的布局与重绘路径。\n"
        let hugeMarkdown = (0..<10).map { i in
            "## 第 \(i) 部分：总评与整改前置判断\n\n" + String(repeating: mdPara, count: 16) + "\n---\n\n### 评审条目明细\n\n"
        }.joined()

        var segments: [AssistantSegment] = []
        for i in 0..<24 {
            segments.append(AssistantSegment(kind: .thought, text: String(repeating: "思考片段 \(i) 验证状态机与主线程渲染耗时。\n", count: 25)))
            for j in 0..<9 {
                segments.append(AssistantSegment(
                    kind: .toolCall,
                    text: "Read File\(i)_\(j).swift",
                    toolCall: ToolCallDisplay(toolCallId: "tc-\(i)-\(j)", title: "Read ios/Agmente/File\(i)_\(j).swift", kind: "read", status: "completed", output: "1: import Foundation\n2: // ok\n")
                ))
            }
        }
        segments.append(AssistantSegment(kind: .message, text: hugeMarkdown))

        let messages = [
            ChatMessage(role: .user, content: userBlock, isStreaming: false),
            ChatMessage(role: .assistant, content: hugeMarkdown, isStreaming: false, segments: segments)
        ]

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()

        func measureRender() async throws -> (Double, CGFloat) {
            let view = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.addSubview(view)
            view.layoutIfNeeded()
            let t0 = CFAbsoluteTimeGetCurrent()
            view.render(messages: messages, animated: false, scrollToBottomAnimated: false)
            let deadline = Date().addingTimeInterval(5.0)
            var contentHeight: CGFloat = 0
            while Date() < deadline {
                view.layoutIfNeeded()
                contentHeight = view.subviews.compactMap({ $0 as? UIScrollView }).first?.contentSize.height ?? 0
                if contentHeight > 1000 {
                    break
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            view.removeFromSuperview()
            return (elapsedMs, contentHeight)
        }

        let (firstMs, firstHeight) = try await measureRender()
        let (reenterMs, reenterHeight) = try await measureRender()

        // Also verify scrolling directly to y = 0 renders the 56K UserTextRowView cleanly without TextKit hang
        let scrollCheckView = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.addSubview(scrollCheckView)
        scrollCheckView.layoutIfNeeded()
        scrollCheckView.render(messages: messages, animated: false, scrollToBottomAnimated: false)
        let waitDeadline = Date().addingTimeInterval(5.0)
        while Date() < waitDeadline {
            scrollCheckView.layoutIfNeeded()
            if (scrollCheckView.subviews.compactMap({ $0 as? UIScrollView }).first?.contentSize.height ?? 0) > 1000 {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let scrollT0 = CFAbsoluteTimeGetCurrent()
        if let sv = scrollCheckView.subviews.compactMap({ $0 as? UIScrollView }).first {
            sv.setContentOffset(.zero, animated: false)
            scrollCheckView.layoutIfNeeded()
        }
        let scrollTopMs = (CFAbsoluteTimeGetCurrent() - scrollT0) * 1000
        scrollCheckView.removeFromSuperview()

        #expect(firstHeight > 50_000)
        #expect(reenterHeight == firstHeight)
        #expect(firstMs < 3_000, "First render took \(firstMs)ms")
        #expect(reenterMs < 2_000, "Re-entry render took \(reenterMs)ms")
        #expect(scrollTopMs < 1_000, "Scrolling to top UserTextRowView took \(scrollTopMs)ms")
    }

    @Test func caches_RespectMaxEntriesBound() {
        let pkgCache = ChatMarkdownPackageCache(maxEntries: 2)
        _ = pkgCache.package(for: "a", content: "one", theme: .default)
        _ = pkgCache.package(for: "b", content: "two", theme: .default)
        _ = pkgCache.package(for: "c", content: "three", theme: .default)
        // Re-fetching "c" works cleanly after eviction of "a"
        let pkgC = pkgCache.package(for: "c", content: "three", theme: .default)
        #expect(!pkgC.blocks.isEmpty)

        let heightCache = ChatHeightCache(maxEntries: 2)
        let msgId = UUID()
        let e1 = ChatEntry.userText(messageId: msgId, text: "1")
        let e2 = ChatEntry.system(messageId: msgId, text: "2", isError: false)
        let e3 = ChatEntry.system(messageId: msgId, text: "3", isError: true)
        heightCache.store(height: 10, for: e1, width: 300)
        heightCache.store(height: 20, for: e2, width: 300)
        heightCache.store(height: 30, for: e3, width: 300)
        #expect(heightCache.height(for: e1, width: 300) == nil)
        #expect(heightCache.height(for: e2, width: 300) == 20)
        #expect(heightCache.height(for: e3, width: 300) == 30)
    }
#endif

    @Test func ccAc7_FileEditPermissionIsNotSwallowedByFileChangesSummary() throws {
        let diff = ACPToolCallDiff(path: "Sources/App.swift", oldText: "old", newText: "new")
        let parsedPermission = try #require(
            ACPPermissionRequestParser.parse(params: .object([
                "sessionId": .string("s-edit"),
                "toolCall": .object([
                    "toolCallId": .string("edit-perm-1"),
                    "title": .string("Edit: Sources/App.swift"),
                    "kind": .string("edit"),
                    "status": .string("pending"),
                ]),
                "options": .array([
                    .object(["optionId": .string("allow_once"), "name": .string("Allow"), "kind": .string("allow_once")]),
                    .object(["optionId": .string("reject_once"), "name": .string("Reject"), "kind": .string("reject_once")]),
                ]),
            ]))
        )
        let pendingEdit = ToolCallDisplay(
            toolCallId: "edit-perm-1",
            title: "Edit: Sources/App.swift",
            kind: "edit",
            status: "awaiting_permission",
            diffs: [diff],
            permissionOptions: parsedPermission.options,
            acpPermissionRequestId: .string("req-edit-1")
        )
        let completedEdit = ToolCallDisplay(
            toolCallId: "edit-done-1",
            title: "Edit: Sources/Other.swift",
            kind: "edit",
            status: "completed",
            diffs: [diff]
        )

        let pendingSegment = AssistantSegment(kind: .toolCall, text: pendingEdit.title, toolCall: pendingEdit)
        let completedSegment = AssistantSegment(kind: .toolCall, text: completedEdit.title, toolCall: completedEdit)

        #expect(FileChangeSummary.isFileChangeSegment(pendingSegment) == false)
        #expect(FileChangeSummary.isFileChangeSegment(completedSegment) == true)

        let msg = ChatMessage(role: .assistant, content: "", isStreaming: true, segments: [pendingSegment])
        let entries = ChatEntryMapper().entries(from: [msg], liveStatusText: "等待确认：Edit: Sources/App.swift")
        #expect(!entries.contains(where: { $0.kind == .fileChanges }))
        let toolEntry = try #require(entries.first { $0.kind == .toolCall })
        #expect(toolEntry.segment?.toolCall?.permissionOptions?.map(\.optionId) == ["allow_once", "reject_once"])
    }

    @Test func ccAc7_StreamingIndicatorContentHashTracksLiveStatusAndMapsSoloRow() throws {
        let msgId = UUID()
        let first = ChatEntry.streamingIndicator(messageId: msgId, text: "正在思考…", suffix: "live")
        let second = ChatEntry.streamingIndicator(messageId: msgId, text: "正在执行：ls", suffix: "live")
        #expect(first.id == second.id)
        #expect(first.contentHash != second.contentHash)

        let soloEntries = ChatEntryMapper().entries(from: [], liveStatusText: "正在思考…")
        #expect(soloEntries.count == 1)
        let solo = try #require(soloEntries.first)
        #expect(solo.kind == .streamingIndicator)
        #expect(solo.text == "正在思考…")
    }

#if canImport(UIKit)
    @MainActor
    @Test func ccAc7_UIKitStreamingIndicatorRowViewAndContainerTriggerUpdateLiveStatus() async throws {
        func findLabels(in root: UIView) -> [UILabel] {
            var result: [UILabel] = []
            if let label = root as? UILabel {
                result.append(label)
            }
            for sub in root.subviews {
                result.append(contentsOf: findLabels(in: sub))
            }
            return result
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()

        let transcriptState = ChatTranscriptState()
        let initialContainer = ChatTranscriptContainerView(
            state: transcriptState,
            messages: [],
            liveStatusText: "正在思考…",
            contentInsets: .zero,
            actionHandlers: .none
        )
        let coordinator = initialContainer.makeCoordinator()
        let listView = HighPerformanceChatListView(frame: window.bounds)
        window.addSubview(listView)
        listView.layoutIfNeeded()

        #expect(initialContainer.applyRenderIfNeeded(to: listView, coordinator: coordinator) == true)
        #expect(initialContainer.applyRenderIfNeeded(to: listView, coordinator: coordinator) == false)

        let deadline1 = Date().addingTimeInterval(2.0)
        while Date() < deadline1 {
            listView.layoutIfNeeded()
            if findLabels(in: listView).contains(where: { $0.text == "正在思考…" }) {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let firstLabel = try #require(findLabels(in: listView).first { $0.text == "正在思考…" })
        #expect(firstLabel.numberOfLines == 1)
        #expect(firstLabel.lineBreakMode == .byTruncatingTail)

        // Updating only liveStatusText (with unchanged empty messages) must re-render StreamingIndicatorRowView
        let updatedStatus = "正在执行：git status --very-long-command-to-confirm-tail-truncation"
        let updatedContainer = ChatTranscriptContainerView(
            state: transcriptState,
            messages: [],
            liveStatusText: updatedStatus,
            contentInsets: .zero,
            actionHandlers: .none
        )
        #expect(updatedContainer.applyRenderIfNeeded(to: listView, coordinator: coordinator) == true)
        #expect(coordinator.lastLiveStatusText == updatedStatus)

        let deadline2 = Date().addingTimeInterval(2.0)
        var updatedLabel: UILabel?
        while Date() < deadline2 {
            listView.layoutIfNeeded()
            if let match = findLabels(in: listView).first(where: { $0.text == updatedStatus }) {
                updatedLabel = match
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let resolvedUpdatedLabel = try #require(updatedLabel)
        #expect(resolvedUpdatedLabel.numberOfLines == 1)
        #expect(resolvedUpdatedLabel.lineBreakMode == .byTruncatingTail)
        #expect(resolvedUpdatedLabel.superview?.bounds.height ?? 99 <= 40)
        listView.removeFromSuperview()
    }

    // MARK: - W2-AC-406: #4b UIKit failedDeliveryMessageIds single retry button placement & dirty check

    @MainActor
    @Test func testW2AC406_FailedDeliveryRetryButtonPlacementAndDirtyCheck() {
        UIGraphicsBeginImageContextWithOptions(CGSize(width: 4, height: 4), true, 1.0)
        UIColor.blue.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let solidImg = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        let attachment = ImageAttachment(id: UUID(), image: solidImg, mimeType: "image/png", base64Data: "AAAA", originalSize: 16)
        let img = ChatImageData(from: attachment)

        let textOnlyMsg = ChatMessage(role: .user, content: "Text only", isStreaming: false)
        let imageOnlyMsg = ChatMessage(role: .user, content: "", isStreaming: false, images: [img])
        let mixedMsg = ChatMessage(role: .user, content: "With image", isStreaming: false, images: [img])
        let messages = [textOnlyMsg, imageOnlyMsg, mixedMsg]

        let failedSet: Set<UUID> = [textOnlyMsg.id, imageOnlyMsg.id, mixedMsg.id]
        let mapper = ChatEntryMapper()
        let entriesWithFailed = mapper.entries(from: messages, failedDeliveryMessageIds: failedSet)
        let entriesWithoutFailed = mapper.entries(from: messages, failedDeliveryMessageIds: [])

        // Mixed message: ONLY .userText has showsRetryButton == true; .userImages has showsRetryButton == false
        var mixedTextRetry = false
        var mixedImagesRetry = true
        var imageOnlyRetry = false
        var textOnlyRetry = false

        for entry in entriesWithFailed {
            switch entry.kind {
            case .userText:
                if entry.messageId == textOnlyMsg.id { textOnlyRetry = entry.showsRetryButton }
                if entry.messageId == mixedMsg.id { mixedTextRetry = entry.showsRetryButton }
            case .userImages:
                if entry.messageId == imageOnlyMsg.id { imageOnlyRetry = entry.showsRetryButton }
                if entry.messageId == mixedMsg.id { mixedImagesRetry = entry.showsRetryButton }
            default:
                break
            }
        }

        #expect(textOnlyRetry == true)
        #expect(imageOnlyRetry == true)
        #expect(mixedTextRetry == true)
        #expect(mixedImagesRetry == false)

        // contentHash changes when showsRetryButton toggles
        #expect(entriesWithFailed.map(\.contentHash) != entriesWithoutFailed.map(\.contentHash))

        // ChatTranscriptContainerView dirty check detects failedDeliveryMessageIds changes alone
        let state = ChatTranscriptState()
        let listView = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 360, height: 600))
        let coordinator = ChatTranscriptContainerView.Coordinator()

        let c1 = ChatTranscriptContainerView(
            state: state, messages: messages, failedDeliveryMessageIds: [], contentInsets: .zero, actionHandlers: .none
        )
        #expect(c1.applyRenderIfNeeded(to: listView, coordinator: coordinator) == true)
        #expect(c1.applyRenderIfNeeded(to: listView, coordinator: coordinator) == false)

        let c2 = ChatTranscriptContainerView(
            state: state, messages: messages, failedDeliveryMessageIds: failedSet, contentInsets: .zero, actionHandlers: .none
        )
        #expect(c2.applyRenderIfNeeded(to: listView, coordinator: coordinator) == true)
    }

    // MARK: - W2-AC-505: UIKit ToolCallRowView ACP permission button height & SystemRowView numberOfLines == 0

    @MainActor
    @Test func testW2AC505_UIKitToolCallButtonHeightAndSystemRowMultiline() {
        let parsedRequest = ACPPermissionRequestParser.parse(params: .object([
            "sessionId": .string("s-1"),
            "toolCall": .object([
                "toolCallId": .string("tc-1"),
                "title": .string("Run build"),
                "kind": .string("execute")
            ]),
            "options": .array([
                .object(["optionId": .string("allow_once"), "name": .string("Allow once"), "kind": .string("allow_once")]),
                .object(["optionId": .string("reject_once"), "name": .string("Reject once"), "kind": .string("reject_once")])
            ])
        ]))
        let options = parsedRequest?.options ?? []
        #expect(options.count == 2)

        let baseTool = ToolCallDisplay(toolCallId: "tc-1", title: "Run build", kind: "execute", status: "in_progress")
        let permTool = ToolCallDisplay(
            toolCallId: "tc-1",
            title: "Run build",
            kind: "execute",
            status: "awaiting_permission",
            permissionOptions: options,
            acpPermissionRequestId: .int(1)
        )
        let baseEntry = ChatEntry.toolCall(messageId: UUID(), segment: AssistantSegment(kind: .toolCall, text: "Run build", toolCall: baseTool), isStreaming: false)
        let permEntry = ChatEntry.toolCall(messageId: UUID(), segment: AssistantSegment(kind: .toolCall, text: "Run build", toolCall: permTool), isStreaming: false)
        let baseHeight = ToolCallRowView.estimatedHeight(for: ToolCallRowView.Payload(entry: baseEntry), width: 320)
        let permHeight = ToolCallRowView.estimatedHeight(for: ToolCallRowView.Payload(entry: permEntry), width: 320)
        #expect(permHeight > baseHeight)

        // SystemRowView wraps multiline error messages cleanly (numberOfLines == 0)
        func collectLabels(in view: UIView) -> [UILabel] {
            var res: [UILabel] = []
            if let lbl = view as? UILabel { res.append(lbl) }
            for sub in view.subviews { res.append(contentsOf: collectLabels(in: sub)) }
            return res
        }
        let sysRow = SystemRowView(isError: true)
        let labels = collectLabels(in: sysRow)
        #expect(!labels.isEmpty)
        #expect(labels.allSatisfy { $0.numberOfLines == 0 })
    }

    // MARK: - W2-AC-503: CLDR plural variations (including Russian one/few/many/other)

    @Test func testW2AC503_PluralVariationsAcrossLocalesIncludingRussian() {
        func localizedFiles(_ count: Int, localeId: String) -> String {
            AppLocalization.localized("\(count) files changed", locale: Locale(identifier: localeId))
        }

        // Russian: 1 (one), 2 (few), 5 (many) must produce 3 distinct plural forms
        let ru1 = localizedFiles(1, localeId: "ru")
        let ru2 = localizedFiles(2, localeId: "ru")
        let ru5 = localizedFiles(5, localeId: "ru")
        #expect(Set([ru1, ru2, ru5]).count == 3)

        // English: 1 vs 2 distinct
        let en1 = localizedFiles(1, localeId: "en")
        let en2 = localizedFiles(2, localeId: "en")
        #expect(en1 != en2)

        // German: 1 vs 2 distinct
        let de1 = localizedFiles(1, localeId: "de")
        let de2 = localizedFiles(2, localeId: "de")
        #expect(de1 != de2)

        // Chinese: non-empty and localized
        let zh2 = localizedFiles(2, localeId: "zh-Hans")
        #expect(zh2.contains("2"))
        #expect(zh2 != en2)
    }

    // MARK: - V5 TD-1: Tail-60 Progressive Windowing & Windowed Prewarm (AC-01 ~ AC-05)

    private func makeLargeEntrySession(
        totalEntries: Int,
        lastUserPromptIndex: Int,
        seedPrefix: String = "s1"
    ) -> [ChatMessage] {
        // Produces exactly `totalEntries` ChatEntries:
        // - 1 user message at `lastUserPromptIndex`
        // - 1 user message at index 0 (unless lastUserPromptIndex == 0)
        // - All remaining indices are 1-to-1 assistantMarkdown entries (so 0...239 has >= 220 prewarmable Markdowns).
        var messages: [ChatMessage] = []
        messages.reserveCapacity(totalEntries)
        for i in 0..<totalEntries {
            if i == lastUserPromptIndex || (i == 0 && lastUserPromptIndex > 0) {
                messages.append(ChatMessage(
                    role: .user,
                    content: "\(seedPrefix) User prompt at index \(i)",
                    isStreaming: false
                ))
            } else {
                // Heterogeneous multi-line lengths so rows have non-uniform heights for AC-03.
                let extraLines = String(repeating: "\nDetail line for item \(i) verifying heterogeneous height.", count: (i % 4))
                let md = "### \(seedPrefix) Block \(i)\nBody paragraph **\(i)** with `code`.\(extraLines)"
                messages.append(ChatMessage(
                    role: .assistant,
                    content: md,
                    isStreaming: false,
                    segments: [AssistantSegment(kind: .message, text: md)]
                ))
            }
        }
        return messages
    }

    @MainActor
    private func waitForListRender(
        _ view: HighPerformanceChatListView,
        timeout: TimeInterval = 5.0,
        condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            view.layoutIfNeeded()
            if condition() {
                return
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    @MainActor
    @Test func testV5_TD1_AC01_TailWindow60AndWindowedPrewarmZeroEviction() async throws {
        // AC-01: 300 entries, indices 0...239 have >= 220 prewarmable Markdowns (> legacy 192 LRU cap),
        // last user prompt at index 280. Cold open & re-entry render exactly 60 tail entries (240...299),
        // prewarm <= 60 entries, and zero tail Markdown entries are evicted after tail height measurement.
        #expect(ChatMarkdownPackageCache.shared.maxEntries > HighPerformanceChatListView.tailWindowSize)

        let messages = makeLargeEntrySession(totalEntries: 300, lastUserPromptIndex: 280, seedPrefix: "ac01")
        let allEntries = ChatEntryMapper().entries(from: messages)
        #expect(allEntries.count == 300)
        let prefixMarkdownCount = allEntries[0..<240].filter { $0.kind == .assistantMarkdown }.count
        #expect(prefixMarkdownCount >= 220)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()

        for pass in 0..<2 {
            // Fresh isolated cache capped at legacy 192 to strictly prove windowed prewarm never evicts tail.
            let isolatedCache = ChatMarkdownPackageCache(maxEntries: 192)
            let isolatedHeightCache = ChatHeightCache(maxEntries: 1024)
            let view = HighPerformanceChatListView(
                frame: window.bounds,
                markdownCache: isolatedCache,
                heightCache: isolatedHeightCache
            )
            window.addSubview(view)
            view.layoutIfNeeded()

            view.render(messages: messages, sessionId: "ac01-session-\(pass)", animated: false, scrollToBottomAnimated: false)
            try await waitForListRender(view) {
                view.displayedEntriesForTesting.count == 60
            }

            let displayed = view.displayedEntriesForTesting
            #expect(displayed.count == 60)
            #expect(view.currentWindowStartIndexForTesting == 240)
            #expect(displayed.first?.id == allEntries[240].id)
            #expect(displayed.last?.id == allEntries[299].id)
            #expect(view.lastPrewarmCountForTesting <= 60)
            #expect(view.lastPrewarmCountForTesting <= isolatedCache.maxEntries)

            // Measure heightFor across all 60 tail entries and confirm every tail Markdown remains cached (zero eviction).
            let listView = view.scrollViewForTesting
            for (idx, entry) in displayed.enumerated() {
                let h = view.listView(listView, heightFor: entry, at: idx)
                #expect(h > 0)
            }
            let tailMarkdownEntries = displayed.filter { $0.kind == .assistantMarkdown }
            #expect(!tailMarkdownEntries.isEmpty)
            for mdEntry in tailMarkdownEntries {
                #expect(
                    isolatedCache.contains(
                        entryID: mdEntry.id,
                        content: mdEntry.text,
                        theme: view.theme,
                        preprocessPathLinks: false
                    ),
                    "AC-01: Tail Markdown \(mdEntry.id) must remain in cache after tail height measurement"
                )
            }
            view.removeFromSuperview()
        }
    }

    @MainActor
    @Test func testV5_TD1_AC02_LatestPromptFallbackMovesWindowStartTo215() async throws {
        // AC-02: 300 entries, last user prompt at index 215 -> window start moves to 215, 85 entries (215...299).
        let messages = makeLargeEntrySession(totalEntries: 300, lastUserPromptIndex: 215, seedPrefix: "ac02")
        let allEntries = ChatEntryMapper().entries(from: messages)
        #expect(allEntries.count == 300)
        #expect(HighPerformanceChatListView.initialWindowStartIndex(for: allEntries) == 215)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()
        let view = HighPerformanceChatListView(
            frame: window.bounds,
            markdownCache: ChatMarkdownPackageCache(maxEntries: 256),
            heightCache: ChatHeightCache(maxEntries: 1024)
        )
        window.addSubview(view)
        view.layoutIfNeeded()

        view.render(messages: messages, sessionId: "ac02-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count == 85
        }

        let displayed = view.displayedEntriesForTesting
        #expect(view.currentWindowStartIndexForTesting == 215)
        #expect(displayed.count == 85)
        #expect(displayed.first?.id == allEntries[215].id)
        #expect(displayed.first?.kind == .userText)
        #expect(displayed.last?.id == allEntries[299].id)
        view.removeFromSuperview()
    }

    @MainActor
    @Test func testV5_TD1_AC03_DeferredTopExpansionAtomicMergeAndAnchorCompensation() async throws {
        // AC-03: Dragging near top (<= 200pt) with shouldDeferEntriesApplication() == true while 2 streaming entries
        // arrive concurrently -> atomic merge produces 122 entries (60 prepended + 60 existing + 2 streaming),
        // anchor row relative Y error <= 2pt, and never triggers scrollToBottom.
        var messages = makeLargeEntrySession(totalEntries: 300, lastUserPromptIndex: 280, seedPrefix: "ac03")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()
        let view = HighPerformanceChatListView(
            frame: window.bounds,
            markdownCache: ChatMarkdownPackageCache(maxEntries: 256),
            heightCache: ChatHeightCache(maxEntries: 1024)
        )
        window.addSubview(view)
        view.layoutIfNeeded()

        view.render(messages: messages, sessionId: "ac03-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count == 60 && view.scrollViewForTesting.contentSize.height > 1000
        }

        let scrollView = view.scrollViewForTesting
        // Enter active drag near top (<= 200pt)
        view.scrollViewWillBeginDragging(scrollView)
        view.simulateUserScrollingForTesting = true
        #expect(view.shouldDeferEntriesApplication() == true)
        #expect(view.isAutoScrollingToBottomForTesting == false)

        scrollView.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        view.layoutIfNeeded()

        // Record the anchor row currently visible at top before expansion triggers
        let beforeEntries = view.displayedEntriesForTesting
        let anchorOldIndex = scrollView.indicesForVisibleRows.first ?? 0
        let anchorEntryId = beforeEntries[anchorOldIndex].id
        let oldAnchorRect = view.rectForEntry(at: anchorOldIndex, in: beforeEntries)
        let oldRelativeY = oldAnchorRect.minY - scrollView.contentOffset.y

        // Trigger top window expansion (distanceFromTop == 120 <= 200)
        view.scrollViewDidScroll(scrollView)

        // Concurrently append 2 streaming entries while user is still dragging
        messages.append(ChatMessage(
            role: .assistant,
            content: "Stream chunk A",
            isStreaming: false,
            segments: [AssistantSegment(kind: .message, text: "Stream chunk A")]
        ))
        messages.append(ChatMessage(
            role: .assistant,
            content: "Stream chunk B",
            isStreaming: false,
            segments: [AssistantSegment(kind: .message, text: "Stream chunk B")]
        ))
        view.render(messages: messages, sessionId: "ac03-session", animated: false, scrollToBottomAnimated: false)

        // Wait for background prewarm and render to land in deferred state
        try await waitForListRender(view) {
            !view.isExpandingWindowForTesting
                && view.rawEntriesForTesting.count == 302
                && view.currentWindowStartIndexForTesting == 180
                && view.hasPendingWindowCommitForTesting
        }

        // Still deferred during drag -> displayed entries unchanged at 60
        #expect(view.displayedEntriesForTesting.count == 60)

        // End drag -> safe commit point atomically merges prepended 60 + existing 60 + 2 streaming = 122
        view.simulateUserScrollingForTesting = false
        view.scrollViewDidEndDragging(scrollView, willDecelerate: false)
        view.layoutIfNeeded()

        let afterEntries = view.displayedEntriesForTesting
        #expect(afterEntries.count == 122)
        #expect(afterEntries.last?.text == "Stream chunk B")
        #expect(view.isAutoScrollingToBottomForTesting == false)

        let anchorNewIndex = try #require(afterEntries.firstIndex(where: { $0.id == anchorEntryId }))
        #expect(anchorNewIndex == anchorOldIndex + 60)
        let newAnchorRect = view.rectForEntry(at: anchorNewIndex, in: afterEntries)
        let newRelativeY = newAnchorRect.minY - scrollView.contentOffset.y
        let drift = abs(newRelativeY - oldRelativeY)
        #expect(drift <= 2.0, "AC-03: Anchor row relative Y drift \(drift)pt exceeded 2pt tolerance")
        #expect(scrollView.contentOffset.y < scrollView.maximumContentOffset.y - 100, "AC-03: Must not jump to bottom")
        view.removeFromSuperview()
    }

    @MainActor
    @Test func testV5_TD1_AC04_SameSessionIncrementalUpdateKeepsExpandedWindowStart() async throws {
        // AC-04: Window expanded to index 180 -> 3 same-session streaming updates arrive -> start stays 180.
        var messages = makeLargeEntrySession(totalEntries: 300, lastUserPromptIndex: 280, seedPrefix: "ac04")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()
        let view = HighPerformanceChatListView(
            frame: window.bounds,
            markdownCache: ChatMarkdownPackageCache(maxEntries: 256),
            heightCache: ChatHeightCache(maxEntries: 1024)
        )
        window.addSubview(view)
        view.layoutIfNeeded()

        view.render(messages: messages, sessionId: "ac04-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count == 60
        }

        // Expand once from 240 -> 180
        let scrollView = view.scrollViewForTesting
        view.scrollViewWillBeginDragging(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: 50), animated: false)
        view.scrollViewDidScroll(scrollView)
        try await waitForListRender(view) {
            view.currentWindowStartIndexForTesting == 180 && view.displayedEntriesForTesting.count == 120
        }

        // Append 3 new streaming entries in same session
        for step in 1...3 {
            messages.append(ChatMessage(
                role: .assistant,
                content: "Incremental \(step)",
                isStreaming: false,
                segments: [AssistantSegment(kind: .message, text: "Incremental \(step)")]
            ))
        }
        view.render(messages: messages, sessionId: "ac04-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count == 123
        }

        #expect(view.currentWindowStartIndexForTesting == 180)
        #expect(view.displayedEntriesForTesting.last?.text == "Incremental 3")
        view.removeFromSuperview()
    }

    @MainActor
    @Test func testV5_TD1_AC05_SessionSwitchResetsWindowToNewSessionTail60() async throws {
        // AC-05: Old session expanded to 120 -> switch to new 200-entry session -> resets to tail 60 (index 140..199).
        let oldMessages = makeLargeEntrySession(totalEntries: 300, lastUserPromptIndex: 280, seedPrefix: "old")
        let newMessages = makeLargeEntrySession(totalEntries: 200, lastUserPromptIndex: 185, seedPrefix: "new")
        let newAllEntries = ChatEntryMapper().entries(from: newMessages)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.makeKeyAndVisible()
        let view = HighPerformanceChatListView(
            frame: window.bounds,
            markdownCache: ChatMarkdownPackageCache(maxEntries: 256),
            heightCache: ChatHeightCache(maxEntries: 1024)
        )
        window.addSubview(view)
        view.layoutIfNeeded()

        view.render(messages: oldMessages, sessionId: "session-old", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) { view.displayedEntriesForTesting.count == 60 }

        let scrollView = view.scrollViewForTesting
        view.scrollViewWillBeginDragging(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: 50), animated: false)
        view.scrollViewDidScroll(scrollView)
        try await waitForListRender(view) {
            view.currentWindowStartIndexForTesting == 180 && view.displayedEntriesForTesting.count == 120
        }

        // Switch to new session
        view.render(messages: newMessages, sessionId: "session-new", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.currentWindowStartIndexForTesting == 140 && view.displayedEntriesForTesting.count == 60
        }

        #expect(view.displayedEntriesForTesting.first?.id == newAllEntries[140].id)
        #expect(view.displayedEntriesForTesting.last?.id == newAllEntries[199].id)
        view.removeFromSuperview()
    }

    // MARK: - V5 UX-1: Last User Prompt Scroll Target & Four-Condition Visibility (AC-06 ~ AC-11)

    @Test func testV5_UX1_AC06_LongUserTextAlignsMaxYMinus52() {
        // AC-06: .userText height 140pt (> 52pt), minY=600, maxY=740 -> clamp(740 - 52, 0, 2040) = 688pt.
        let target = HighPerformanceChatListView.targetOffsetY(
            for: .userText,
            rowRect: CGRect(x: 0, y: 600, width: 393, height: 140),
            minimumOffsetY: 0,
            maximumOffsetY: 2040
        )
        #expect(target == 688)
    }

    @Test func testV5_UX1_AC07_ShortUserTextAlignsMinYMinus8() {
        // AC-07: .userText height 40pt (<= 52pt), minY=600, maxY=640 -> clamp(600 - 8, 0, 2040) = 592pt.
        let target = HighPerformanceChatListView.targetOffsetY(
            for: .userText,
            rowRect: CGRect(x: 0, y: 600, width: 393, height: 40),
            minimumOffsetY: 0,
            maximumOffsetY: 2040
        )
        #expect(target == 592)
    }

    @MainActor
    @Test func testV5_UX1_AC08_UserImagesAndImagePlaceholderAlignMinYMinus8AndShowButton() {
        // AC-08 Scenario A: .userImages (height 92pt > 52pt) must align minY - 8 = 592pt (never maxY - 52).
        let imageTarget = HighPerformanceChatListView.targetOffsetY(
            for: .userImages,
            rowRect: CGRect(x: 0, y: 600, width: 393, height: 92),
            minimumOffsetY: 0,
            maximumOffsetY: 2040
        )
        #expect(imageTarget == 592)

        // AC-08 Scenario B: Image-only placeholder user message (hasImagePlaceholder == true) recognized as user prompt,
        // single-line height < 52pt (< 80pt), aligns minY - 8 = 592pt, and shows button when > 24pt away.
        let placeholderMsg = ChatMessage(role: .user, content: "", isStreaming: false, hasImagePlaceholder: true)
        let aiMsg = ChatMessage(role: .assistant, content: "Long reply", isStreaming: false)
        let entries = ChatEntryMapper().entries(from: [placeholderMsg, aiMsg])
        let targetIdx = HighPerformanceChatListView.lastUserPromptTargetIndex(in: entries)
        #expect(targetIdx == 0)
        #expect(entries[0].kind == .userText)
        #expect(entries[0].isImagePlaceholder == true)

        let placeholderRowHeight = UserTextRowView.measuredRowHeight(
            for: entries[0].text,
            rowWidth: 365,
            showsRetryButton: false,
            isImagePlaceholder: true
        ) + HighPerformanceChatListView.rowInsets.bottom
        #expect(placeholderRowHeight < 52)
        #expect(placeholderRowHeight < 80)

        let placeholderTarget = HighPerformanceChatListView.targetOffsetY(
            for: entries[0].kind,
            rowRect: CGRect(x: 0, y: 600, width: 393, height: placeholderRowHeight),
            minimumOffsetY: 0,
            maximumOffsetY: 2040
        )
        #expect(placeholderTarget == 592)

        let visible = HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: targetIdx != nil,
            contentOffsetY: 1400,
            clampedTargetY: placeholderTarget,
            minimumOffsetY: 0,
            maximumOffsetY: 2040,
            isSlashOverlayEmpty: true
        )
        #expect(visible == true)
    }

    @Test func testV5_UX1_AC09_NoAssistantReplyClampsTargetToMaximumOffset() {
        // AC-09: Target exceeds maximumContentOffset.y -> strictly clamped to maxOffsetY.
        let target = HighPerformanceChatListView.targetOffsetY(
            for: .userText,
            rowRect: CGRect(x: 0, y: 900, width: 393, height: 140),
            minimumOffsetY: 0,
            maximumOffsetY: 600
        )
        #expect(target == 600)
    }

    @MainActor
    @Test func testV5_UX1_AC10_ScrollToLastPromptStopsAutoScrollAndResistsStreamingAppends() async throws {
        // AC-10: During active streaming (isAutoScrollingToBottom == true), calling scrollToLastUserPrompt()
        // immediately sets isAutoScrollingToBottom = false, and 5 subsequent streaming appends do NOT pull to bottom.
        var messages: [ChatMessage] = []
        for i in 0..<8 {
            messages.append(ChatMessage(role: .user, content: "Earlier prompt \(i)", isStreaming: false))
            messages.append(ChatMessage(role: .assistant, content: String(repeating: "Earlier answer \(i).\n", count: 8), isStreaming: false))
        }
        messages.append(ChatMessage(role: .user, content: "Latest prompt line 1\nLatest prompt line 2\nLatest prompt line 3\nLatest prompt line 4", isStreaming: false))
        var streamingText = String(repeating: "Streaming response paragraph.\n\n", count: 40)
        messages.append(ChatMessage(
            role: .assistant,
            content: streamingText,
            isStreaming: true,
            segments: [AssistantSegment(kind: .message, text: streamingText)]
        ))

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 700))
        window.makeKeyAndVisible()
        let view = HighPerformanceChatListView(
            frame: window.bounds,
            markdownCache: ChatMarkdownPackageCache(maxEntries: 256),
            heightCache: ChatHeightCache(maxEntries: 1024)
        )
        window.addSubview(view)
        view.layoutIfNeeded()

        view.render(messages: messages, sessionId: "ac10-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count >= 18 && view.scrollViewForTesting.maximumContentOffset.y > 500
        }

        #expect(view.isAutoScrollingToBottomForTesting == true)
        view.scrollToLastUserPrompt(animated: false)
        #expect(view.isAutoScrollingToBottomForTesting == false)
        let jumpedOffsetY = view.scrollViewForTesting.contentOffset.y

        // Append 5 streaming chunks and verify viewport is NOT pulled back to bottom
        for chunk in 1...5 {
            streamingText += "\nAppended live streaming chunk #\(chunk) with extra height.\n\n"
            messages[messages.count - 1].content = streamingText
            messages[messages.count - 1].segments = [AssistantSegment(kind: .message, text: streamingText)]
            view.render(messages: messages, sessionId: "ac10-session", animated: false, scrollToBottomAnimated: true)
            try await waitForListRender(view) {
                view.displayedEntriesForTesting.contains(where: { $0.text.contains("chunk #\(chunk)") })
            }
        }

        #expect(view.isAutoScrollingToBottomForTesting == false)
        #expect(abs(view.scrollViewForTesting.contentOffset.y - jumpedOffsetY) <= 2.0)
        #expect(view.scrollViewForTesting.contentOffset.y < view.scrollViewForTesting.maximumContentOffset.y - 100)
        view.removeFromSuperview()
    }

    @Test func testV5_UX1_AC11_FourConditionVisibilitySingleFaultIsolation() {
        // AC-11: Five single-fault contrast groups with exact boundary checks (minY + 8, 24pt).
        // Group 1: All 4 conditions satisfied -> true
        #expect(HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: true,
            contentOffsetY: 125,
            clampedTargetY: 100,
            minimumOffsetY: 0,
            maximumOffsetY: 200,
            isSlashOverlayEmpty: true
        ) == true)

        // Group 2: Only condition 1 fails (no user prompt) -> false
        #expect(HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: false,
            contentOffsetY: 125,
            clampedTargetY: 100,
            minimumOffsetY: 0,
            maximumOffsetY: 200,
            isSlashOverlayEmpty: true
        ) == false)

        // Group 3: Only condition 2 fails (maxY == minY + 8 boundary) -> false
        #expect(HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: true,
            contentOffsetY: 125,
            clampedTargetY: 100,
            minimumOffsetY: 0,
            maximumOffsetY: 8,
            isSlashOverlayEmpty: true
        ) == false)

        // Group 4: Only condition 3 fails (abs(offset - target) == 24pt boundary) -> false
        #expect(HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: true,
            contentOffsetY: 124,
            clampedTargetY: 100,
            minimumOffsetY: 0,
            maximumOffsetY: 200,
            isSlashOverlayEmpty: true
        ) == false)

        // Group 5: Only condition 4 fails (slash overlay visible) -> false
        #expect(HighPerformanceChatListView.shouldShowScrollToLastPromptButton(
            hasUserPrompt: true,
            contentOffsetY: 125,
            clampedTargetY: 100,
            minimumOffsetY: 0,
            maximumOffsetY: 200,
            isSlashOverlayEmpty: false
        ) == false)
    }

    // MARK: - V5 UX-2: Composer Usage Formatting, Mode Styles & Accessibility Labels (AC-12 ~ AC-14)

    @Test func testV5_UX2_AC12_UsageCompactTextAndFullAccessibilityLabel() {
        // AC-12: Real ACPUsageInfo with fraction & cost -> compact text "42%" (no $/cost/tok), label retains tokens & $0.0012.
        let usage = ACPUsageInfo(
            used: 42_000,
            size: 100_000,
            cost: ACPUsageCost(amount: 0.0012, currency: "USD")
        )
        #expect(usage.fraction == 0.42)

        let compact = ComposerFormatting.compactUsageText(usage)
        #expect(compact == "42%")
        #expect(!compact.contains("$"))
        #expect(!compact.lowercased().contains("cost"))
        #expect(!compact.lowercased().contains("tok"))

        let fullLabel = ComposerFormatting.usageAccessibilityLabel(usage)
        #expect(fullLabel.contains("42%"))
        #expect(fullLabel.contains("42000"))
        #expect(fullLabel.contains("100000"))
        #expect(fullLabel.contains("$0.0012"))
    }

    @Test func testV5_UX2_AC13_UsageZeroSizeAndNilFallbacks() {
        // AC-13: Three boundary states for real ACPUsageInfo?.
        let largeNoSize = ACPUsageInfo(used: 12_000, size: 0, cost: nil)
        #expect(largeNoSize.fraction == nil)
        #expect(ComposerFormatting.compactUsageText(largeNoSize) == "12k")

        let smallNoSize = ACPUsageInfo(used: 850, size: 0, cost: nil)
        #expect(smallNoSize.fraction == nil)
        #expect(ComposerFormatting.compactUsageText(smallNoSize) == "850")

        let zeroUsage = ACPUsageInfo(used: 0, size: 0, cost: nil)
        #expect(ComposerFormatting.compactUsageText(zeroUsage) == "—")
        #expect(ComposerFormatting.compactUsageText(nil) == "—")
    }

    @Test func testV5_UX2_AC14_ModeStylesConfigIconsAndAccessibilityLabels() {
        // AC-14: Full mode enum styles, config/cwd icons, and VoiceOver labels containing live values.
        let expectedModes: [(String, ComposerModeTone, String)] = [
            ("auto", .red, "bolt.fill"),
            ("yolo", .red, "bolt.fill"),
            ("accept-edits", .orange, "chevron.left.forwardslash.chevron.right"),
            ("auto-edit", .orange, "chevron.left.forwardslash.chevron.right"),
            ("code", .orange, "chevron.left.forwardslash.chevron.right"),
            ("plan", .purple, "list.bullet.clipboard"),
            ("architect", .purple, "list.bullet.clipboard"),
            ("default", .blue, "shield.lefthalf.filled"),
            ("ask", .blue, "bubble.left.and.bubble.right"),
            ("chat", .blue, "bubble.left.and.bubble.right"),
            ("debug", .green, "ladybug"),
        ]
        for (modeId, expectedTone, expectedIcon) in expectedModes {
            let style = ComposerFormatting.modeStyle(for: modeId)
            #expect(style.tone == expectedTone, "AC-14: tone mismatch for mode '\(modeId)'")
            #expect(style.iconName == expectedIcon, "AC-14: icon mismatch for mode '\(modeId)'")
        }

        #expect(ComposerFormatting.iconForConfigOption("model") == "cpu")
        #expect(ComposerFormatting.iconForConfigOption("thought_level") == "brain")
        #expect(ComposerFormatting.iconForConfigOption("custom_flag") == "slider.horizontal.3")
        #expect(ComposerFormatting.workingDirectoryIconName == "terminal")

        let modelOption = ACPSessionConfigOption(
            id: "model",
            name: "Model",
            description: nil,
            category: nil,
            kind: .select(options: [ACPSessionConfigOptionChoice(id: "g4", name: "Gemini 4 Hydrogen (XHigh)", description: nil)]),
            currentValue: .string("g4")
        )
        let thoughtOption = ACPSessionConfigOption(
            id: "thought_level",
            name: "Thinking",
            description: nil,
            category: nil,
            kind: .select(options: [ACPSessionConfigOptionChoice(id: "xhigh", name: "XHigh", description: nil)]),
            currentValue: .string("xhigh")
        )

        #expect(ComposerFormatting.modeAccessibilityLabel(modeName: "Accept Edits").contains("Accept Edits"))
        #expect(ComposerFormatting.configAccessibilityLabel(option: modelOption).contains("Gemini 4 Hydrogen (XHigh)"))
        #expect(ComposerFormatting.configAccessibilityLabel(option: thoughtOption).contains("XHigh"))
    }

    // MARK: - V5 UX-3: Context Menu Whole-Reply Copy & Reuse Isolation (AC-15 ~ AC-17)

    @MainActor
    @Test func testV5_UX3_AC15_WholeReplyRawMarkdownAcrossMermaidAndToolCallSplits() async throws {
        // AC-15 Scenario A: Single .message containing Mermaid fence split into 3 entries.
        let fullMermaidMarkdown = """
        Intro paragraph before diagram.

        ```mermaid
        graph TD
        A-->B
        ```

        Closing paragraph after diagram.
        """
        let mermaidMsg = ChatMessage(
            role: .assistant,
            content: fullMermaidMarkdown,
            isStreaming: false,
            segments: [AssistantSegment(kind: .message, text: fullMermaidMarkdown)]
        )
        let mermaidEntries = ChatEntryMapper().entries(from: [mermaidMsg])
        #expect(mermaidEntries.map(\.kind) == [.assistantMarkdown, .assistantMermaid, .assistantMarkdown])
        #expect(HighPerformanceChatListView.fullAssistantMarkdown(for: mermaidMsg) == fullMermaidMarkdown)

        // AC-15 Scenario B: Two .message segments separated by .toolCall and .thought.
        let toolMsg = ChatMessage(
            role: .assistant,
            content: "",
            isStreaming: false,
            segments: [
                AssistantSegment(kind: .thought, text: "Hidden internal thought"),
                AssistantSegment(kind: .message, text: "First reply part."),
                AssistantSegment(
                    kind: .toolCall,
                    text: "Read File.swift",
                    toolCall: ToolCallDisplay(toolCallId: "tc-1", title: "Read File.swift", kind: "read", status: "completed")
                ),
                AssistantSegment(kind: .message, text: "Second reply part."),
            ]
        )
        let toolEntries = ChatEntryMapper().entries(from: [toolMsg])
        let toolMarkdownEntries = toolEntries.filter { $0.kind == .assistantMarkdown }
        #expect(toolMarkdownEntries.count == 2)
        let expectedMerged = "First reply part.\n\nSecond reply part."
        #expect(HighPerformanceChatListView.fullAssistantMarkdown(for: toolMsg) == expectedMerged)

        // Verify live HighPerformanceChatListView configures both split cards with full raw Markdown
        let view = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
        var copiedTexts: [String] = []
        var selectedTexts: [String] = []
        var mermaidFullscreenSources: [String] = []
        view.actionHandlers = ChatEntryActionHandlers(
            onOpenMermaidFullscreen: { mermaidFullscreenSources.append($0) },
            onCopyFullText: { copiedTexts.append($0) },
            onSelectText: { selectedTexts.append($0) }
        )
        view.render(messages: [mermaidMsg, toolMsg], sessionId: "ac15-session", animated: false, scrollToBottomAnimated: false)
        try await waitForListRender(view) {
            view.displayedEntriesForTesting.count == mermaidEntries.count + toolEntries.count
        }

        let listView = view.scrollViewForTesting
        // Configure front & back MarkdownRowViews of Scenario A (Mermaid split)
        for idx in [0, 2] {
            let row = MarkdownRowView(style: .assistant)
            view.listView(listView, configureRowView: row, for: mermaidEntries[idx], at: idx)
            let menu = try #require(row.contextMenuForTesting())
            let actions = menu.children.compactMap { $0 as? UIAction }
            #expect(actions.count == 2)
            actions[0].performWithSender(nil, target: nil)
            actions[1].performWithSender(nil, target: nil)
        }
        #expect(copiedTexts == [fullMermaidMarkdown, fullMermaidMarkdown])
        #expect(selectedTexts == [fullMermaidMarkdown, fullMermaidMarkdown])

        // Verify MermaidRowView keeps independent fullscreen callback pointing to Mermaid block
        let mermaidRow = MermaidRowView()
        view.listView(listView, configureRowView: mermaidRow, for: mermaidEntries[1], at: 1)
        mermaidRow.currentFullscreenHandlerForTesting?("graph TD\nA-->B")
        #expect(mermaidFullscreenSources == ["graph TD\nA-->B"])

        // Configure both split MarkdownRowViews of Scenario B (toolCall split)
        copiedTexts.removeAll()
        for entry in toolMarkdownEntries {
            let row = MarkdownRowView(style: .assistant)
            view.listView(listView, configureRowView: row, for: entry, at: 0)
            let menu = try #require(row.contextMenuForTesting())
            let actions = menu.children.compactMap { $0 as? UIAction }
            actions[0].performWithSender(nil, target: nil)
        }
        #expect(copiedTexts == [expectedMerged, expectedMerged])
        #expect(!copiedTexts[0].contains("Hidden internal thought"))
        #expect(!copiedTexts[0].contains("Read File.swift"))
    }

    @MainActor
    @Test func testV5_UX3_AC16_ContextMenusAcrossAllFiveRowViewsAndGestureSafety() throws {
        // AC-16: Verify UIContextMenuInteraction & UIMenu actions across normal/failed UserText, failed UserImages, Markdown, System.
        var copied: [String] = []
        var selected: [String] = []
        var deleted: [UUID] = []

        // 1. Normal UserTextRowView
        let normalUserId = UUID()
        let normalUserRow = UserTextRowView()
        normalUserRow.configure(
            text: "Hello user",
            messageId: normalUserId,
            showsRetryButton: false,
            onRetry: nil,
            onDeleteFailedMessage: { deleted.append($0) },
            onCopyFullText: { copied.append($0) },
            onSelectText: { selected.append($0) }
        )
        #expect(normalUserRow.isTextLabelSelectableForTesting == false)
        #expect(normalUserRow.hasContextMenuInteractionForTesting == true)
        let normalUserActions = try #require(normalUserRow.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        #expect(normalUserActions.count == 2)
        normalUserActions[0].performWithSender(nil, target: nil)
        normalUserActions[1].performWithSender(nil, target: nil)
        #expect(copied == ["Hello user"])
        #expect(selected == ["Hello user"])

        // 2. Failed UserTextRowView appends destructive Delete Failed Message
        let failedUserId = UUID()
        let failedUserRow = UserTextRowView()
        failedUserRow.configure(
            text: "Failed prompt",
            messageId: failedUserId,
            showsRetryButton: true,
            onRetry: nil,
            onDeleteFailedMessage: { deleted.append($0) },
            onCopyFullText: { copied.append($0) },
            onSelectText: { selected.append($0) }
        )
        #expect(failedUserRow.isTextLabelSelectableForTesting == false)
        let failedUserActions = try #require(failedUserRow.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        #expect(failedUserActions.count == 3)
        #expect(failedUserActions[2].attributes.contains(.destructive))
        failedUserActions[2].performWithSender(nil, target: nil)
        #expect(deleted == [failedUserId])

        // 3. Failed UserImagesRowView mounts menu with ONLY destructive Delete Failed Message; non-failed returns nil
        let failedImageId = UUID()
        let imagesRow = UserImagesRowView()
        imagesRow.configure(images: [], messageId: failedImageId, showsRetryButton: false, onRetry: nil, onDeleteFailedMessage: { deleted.append($0) })
        #expect(imagesRow.hasContextMenuInteractionForTesting == true)
        #expect(imagesRow.contextMenuForTesting() == nil)

        imagesRow.configure(images: [], messageId: failedImageId, showsRetryButton: true, onRetry: nil, onDeleteFailedMessage: { deleted.append($0) })
        let failedImageActions = try #require(imagesRow.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        #expect(failedImageActions.count == 1)
        #expect(failedImageActions[0].attributes.contains(.destructive))
        failedImageActions[0].performWithSender(nil, target: nil)
        #expect(deleted == [failedUserId, failedImageId])

        // 4. MarkdownRowView
        let mdRow = MarkdownRowView(style: .assistant)
        let pkg = ChatMarkdownPackageCache.shared.package(for: "ac16-md", content: "AI **text**", theme: .default)
        mdRow.setMarkdown(
            pkg,
            renderToken: "ac16-md#1",
            accessibleText: "AI **text**",
            copyableText: "AI **text**",
            onCopyFullText: { copied.append($0) },
            onSelectText: { selected.append($0) }
        )
        #expect(mdRow.hasContextMenuInteractionForTesting == true)
        let mdActions = try #require(mdRow.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        #expect(mdActions.count == 2)
        mdActions[0].performWithSender(nil, target: nil)
        mdActions[1].performWithSender(nil, target: nil)
        #expect(copied.last == "AI **text**")
        #expect(selected.last == "AI **text**")

        // 5. SystemRowView
        let sysRow = SystemRowView(isError: true)
        sysRow.configure(
            text: "System warning",
            onCopyFullText: { copied.append($0) },
            onSelectText: { selected.append($0) }
        )
        #expect(sysRow.hasContextMenuInteractionForTesting == true)
        let sysActions = try #require(sysRow.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        #expect(sysActions.count == 2)
        sysActions[0].performWithSender(nil, target: nil)
        sysActions[1].performWithSender(nil, target: nil)
        #expect(copied.last == "System warning")
        #expect(selected.last == "System warning")
    }

    @MainActor
    @Test func testV5_UX3_AC17_MarkdownRowViewReuseIsolationPreservesIdLinkAndCopyText() throws {
        // AC-17: Bind M1 (L1, T1) -> prepareForReuse() -> bind M2 (L2, T2).
        let row = MarkdownRowView(style: .assistant)
        var m1Links: [String] = []
        var m2Links: [String] = []
        var m1Copies: [String] = []
        var m2Copies: [String] = []

        let pkg1 = ChatMarkdownPackageCache.shared.package(for: "ac17-m1", content: "See [L1](https://example.com/1)", theme: .default)
        row.setMarkdown(
            pkg1,
            renderToken: "ac17-m1#1",
            accessibleText: "T1",
            copyableText: "T1",
            onOpenLink: { m1Links.append($0) },
            onCopyFullText: { m1Copies.append($0) }
        )
        #expect(row.accessibilityIdentifier == "acp-markdown-row")

        // Reuse reset must clear linkHandler & context menu
        row.prepareForReuse()
        #expect(row.markdownViewForTesting.linkHandler == nil)
        #expect(row.contextMenuForTesting() == nil)

        // Rebind to M2
        let pkg2 = ChatMarkdownPackageCache.shared.package(for: "ac17-m2", content: "See [L2](https://example.com/2)", theme: .default)
        row.setMarkdown(
            pkg2,
            renderToken: "ac17-m2#2",
            accessibleText: "T2",
            copyableText: "T2",
            onOpenLink: { m2Links.append($0) },
            onCopyFullText: { m2Copies.append($0) }
        )

        #expect(row.accessibilityIdentifier == "acp-markdown-row")
        let url2 = try #require(URL(string: "https://example.com/2"))
        row.markdownViewForTesting.linkHandler?(.url(url2), NSRange(location: 0, length: 2), CGPoint.zero)
        #expect(m1Links.isEmpty)
        #expect(m2Links == ["https://example.com/2"])

        let actions = try #require(row.contextMenuForTesting()?.children.compactMap { $0 as? UIAction })
        actions[0].performWithSender(nil, target: nil)
        #expect(m1Copies.isEmpty)
        #expect(m2Copies == ["T2"])
    }

    // MARK: - V5 TD-8: Narrow 375pt Failed Dual Buttons & Single-Line Image Placeholder (AC-29 / AC-30)

    @MainActor
    @Test func testV5_TD8_AC29_Narrow375ptDualButtonsNoOverflowAndHeightConsistency() {
        // AC-29: At 375pt width, failed UserTextRowView (long multi-line) and failed UserImagesRowView (5 images)
        // place 28x28 gray X + 6pt + 28x28 orange retry, 8pt from content, with delete.minX >= 0 & heightFor parity.
        let listViewWidth: CGFloat = 375
        let chatList = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: listViewWidth, height: 812))
        chatList.layoutIfNeeded()

        // 1. Failed UserTextRowView with long wrapped text
        let textMsgId = UUID()
        let longText = "Long failed message on a 375pt narrow screen that must wrap across multiple lines without overlapping the dual delete and retry buttons on the left."
        let textEntry = ChatEntry.userText(messageId: textMsgId, text: longText, showsRetryButton: true)
        let measuredTextTotalHeight = chatList.listView(chatList.scrollViewForTesting, heightFor: textEntry, at: 0)

        let textRow = UserTextRowView(frame: CGRect(x: 0, y: 0, width: listViewWidth, height: measuredTextTotalHeight))
        textRow.configure(text: longText, messageId: textMsgId, showsRetryButton: true, onRetry: nil, onDeleteFailedMessage: nil)
        textRow.layoutIfNeeded()

        let textDelete = textRow.deleteButtonForTesting
        let textRetry = textRow.retryButtonForTesting
        let bubbleFrame = textRow.bubbleFrameForTesting

        #expect(textDelete.accessibilityIdentifier == "delete-failed-message-\(textMsgId.uuidString)")
        #expect(textRetry.accessibilityIdentifier == "retry-failed-message-\(textMsgId.uuidString)")
        #expect(textDelete.frame.size == CGSize(width: 28, height: 28))
        #expect(textRetry.frame.size == CGSize(width: 28, height: 28))
        #expect(abs((textRetry.frame.minX - textDelete.frame.maxX) - 6) <= 0.5)
        #expect(textDelete.frame.minX >= 0)
        #expect(textRetry.frame.maxX <= bubbleFrame.minX - 8 + 0.5)
        #expect(abs((bubbleFrame.height + HighPerformanceChatListView.rowInsets.bottom) - measuredTextTotalHeight) <= 1.0)

        // 2. Failed UserImagesRowView with 5 images (forces thumbnail compression at 375pt)
        UIGraphicsBeginImageContextWithOptions(CGSize(width: 10, height: 10), true, 1.0)
        UIColor.systemTeal.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: 10, height: 10))
        let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        let fiveImages = (0..<5).map { _ in
            ChatImageData(from: ImageAttachment(id: UUID(), image: img, mimeType: "image/jpeg", base64Data: "AAAA", originalSize: 16))
        }
        let imgMsgId = UUID()
        let imgEntry = ChatEntry.userImages(messageId: imgMsgId, images: fiveImages, showsRetryButton: true)
        let measuredImgTotalHeight = chatList.listView(chatList.scrollViewForTesting, heightFor: imgEntry, at: 0)
        #expect(UserImagesRowView.failedControlsReservedLeading == 70)
        #expect(measuredImgTotalHeight == 80 + HighPerformanceChatListView.rowInsets.bottom)

        let imagesRow = UserImagesRowView(frame: CGRect(x: 0, y: 0, width: listViewWidth, height: measuredImgTotalHeight))
        imagesRow.configure(images: fiveImages, messageId: imgMsgId, showsRetryButton: true, onRetry: nil, onDeleteFailedMessage: nil)
        imagesRow.layoutIfNeeded()

        let imgDelete = imagesRow.deleteButtonForTesting
        let imgRetry = imagesRow.retryButtonForTesting
        let groupFrame = imagesRow.imagesGroupFrameForTesting

        #expect(imgDelete.accessibilityIdentifier == "delete-failed-message-\(imgMsgId.uuidString)")
        #expect(imgRetry.accessibilityIdentifier == "retry-failed-message-\(imgMsgId.uuidString)")
        #expect(imgDelete.frame.size == CGSize(width: 28, height: 28))
        #expect(imgRetry.frame.size == CGSize(width: 28, height: 28))
        #expect(abs((imgRetry.frame.minX - imgDelete.frame.maxX) - 6) <= 0.5)
        #expect(imgDelete.frame.minX >= 0)
        #expect(imgRetry.frame.maxX <= groupFrame.minX - 8 + 0.5)
        #expect(groupFrame.height <= 80)
    }

    @MainActor
    @Test func testV5_TD8_AC30_ImagePlaceholderSingleLineBubbleUnder80pt() {
        // AC-30 rendering check: Image-only placeholder renders photo icon + localized "[Image]" at < 80pt height.
        let msg = ChatMessage(role: .user, content: "", isStreaming: false, hasImagePlaceholder: true)
        let entries = ChatEntryMapper().entries(from: [msg])
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.kind == .userText)
        #expect(entry.isImagePlaceholder == true)
        #expect(entry.text == AppLocalization.localized("[Image]"))

        let chatList = HighPerformanceChatListView(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        chatList.layoutIfNeeded()
        let measuredHeight = chatList.listView(chatList.scrollViewForTesting, heightFor: entry, at: 0)
        #expect(measuredHeight > 0 && measuredHeight < 80)

        let row = UserTextRowView(frame: CGRect(x: 0, y: 0, width: 375, height: measuredHeight))
        row.configure(text: entry.text, messageId: entry.messageId, showsRetryButton: false, isImagePlaceholder: true, onRetry: nil)
        row.layoutIfNeeded()
        #expect(row.isPlaceholderIconVisibleForTesting == true)
        #expect(row.bubbleFrameForTesting.height < 80)
    }
#endif
}
