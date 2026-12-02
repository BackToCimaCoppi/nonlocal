#if canImport(UIKit)
import Litext
import UIKit

private func makeRetryFailedMessageButton(target: Any, action: Selector) -> UIButton {
    let button = UIButton(type: .system)
    let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    button.setImage(UIImage(systemName: "arrow.counterclockwise", withConfiguration: symbolConfig), for: .normal)
    button.tintColor = .white
    button.backgroundColor = .systemOrange
    button.layer.cornerRadius = UserTextRowView.retryButtonSize / 2
    button.layer.cornerCurve = .continuous
    button.clipsToBounds = true
    button.isHidden = true
    button.accessibilityLabel = String(localized: "action.retry_send", defaultValue: "Retry sending")
    button.addTarget(target, action: action, for: .touchUpInside)
    return button
}

private func makeDeleteFailedMessageButton(target: Any, action: Selector) -> UIButton {
    let button = UIButton(type: .system)
    let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    button.setImage(UIImage(systemName: "xmark", withConfiguration: symbolConfig), for: .normal)
    button.tintColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 209.0 / 255.0, green: 209.0 / 255.0, blue: 214.0 / 255.0, alpha: 1.0)
            : UIColor(red: 99.0 / 255.0, green: 99.0 / 255.0, blue: 102.0 / 255.0, alpha: 1.0)
    }
    button.backgroundColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 142.0 / 255.0, green: 142.0 / 255.0, blue: 147.0 / 255.0, alpha: 0.28)
            : UIColor(red: 142.0 / 255.0, green: 142.0 / 255.0, blue: 147.0 / 255.0, alpha: 0.22)
    }
    button.layer.cornerRadius = UserTextRowView.retryButtonSize / 2
    button.layer.cornerCurve = .continuous
    button.clipsToBounds = true
    button.isHidden = true
    button.accessibilityLabel = AppLocalization.localized("Delete Failed Message")
    button.addTarget(target, action: action, for: .touchUpInside)
    return button
}

final class UserTextRowView: BaseRowView, UIContextMenuInteractionDelegate {
    static let retryButtonSize: CGFloat = 28
    static let failedButtonsInterSpacing: CGFloat = 6
    static let retryButtonSpacing: CGFloat = 8
    /// Reserved leading space when horizontal delete + retry buttons are displayed: 28 + 6 + 28 + 8 + 14 = 84pt.
    static let failedDualButtonReservedLeading: CGFloat = 84
    static let placeholderIconSize: CGFloat = 15
    static let placeholderIconSpacing: CGFloat = 5

    static func maxBubbleWidth(for rowWidth: CGFloat, showsRetryButton: Bool) -> CGFloat {
        let reservedLeading: CGFloat = showsRetryButton ? failedDualButtonReservedLeading : 50
        return max(0, rowWidth - reservedLeading)
    }

    static func measuredRowHeight(
        for text: String,
        rowWidth: CGFloat,
        showsRetryButton: Bool,
        isImagePlaceholder: Bool = false
    ) -> CGFloat {
        let maxWidth = maxBubbleWidth(for: rowWidth, showsRetryButton: showsRetryButton)
        let iconAllowance: CGFloat = isImagePlaceholder ? (placeholderIconSize + placeholderIconSpacing) : 0
        let textMaxWidth = max(0, maxWidth - 20 - iconAllowance)
        let textSize = ChatTextMetrics.measureSize(
            for: text,
            font: textFont,
            maxWidth: textMaxWidth,
            lineLimit: isImagePlaceholder ? 1 : 0
        )
        let contentHeight = isImagePlaceholder
            ? max(ceil(textSize.height), placeholderIconSize)
            : ceil(textSize.height)
        let bubbleHeight = contentHeight + 14
        return showsRetryButton ? max(bubbleHeight, retryButtonSize) : bubbleHeight
    }

    var text: String = "" {
        didSet {
            guard text != oldValue else { return }
            cachedMeasuredWidth = -1
            cachedMeasuredSize = .zero
            applyAttributedText()
            setNeedsLayout()
        }
    }

    private let bubble = UIView()
    private let placeholderIconView = UIImageView()
    // Render with CoreText-backed LTXLabel instead of UILabel to avoid TextKit's
    // multi-second layout/draw hang on large (e.g. 50KB+) user prompts.
    private let textView = LTXLabel()
    private lazy var deleteButton = makeDeleteFailedMessageButton(target: self, action: #selector(handleDeleteTap))
    private lazy var retryButton = makeRetryFailedMessageButton(target: self, action: #selector(handleRetryTap))
    private var messageId: UUID?
    private var showsRetryButton: Bool = false
    private var isImagePlaceholder: Bool = false
    private var copyableText: String = ""
    private var onRetry: ((UUID) -> Void)?
    private var onDeleteFailedMessage: ((UUID) -> Void)?
    private var onCopyFullText: ((String) -> Void)?
    private var onSelectText: ((String) -> Void)?
    private var cachedMeasuredWidth: CGFloat = -1
    private var cachedMeasuredSize: CGSize = .zero
    private var lastUserInterfaceStyle: UIUserInterfaceStyle = .unspecified

    private static var textFont: UIFont {
        .preferredFont(forTextStyle: .callout)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        bubble.backgroundColor = UIColor.tintColor.withAlphaComponent(0.15)
        bubble.layer.cornerRadius = 12
        bubble.layer.cornerCurve = .continuous
        bubble.isUserInteractionEnabled = true
        bubble.addInteraction(UIContextMenuInteraction(delegate: self))
        rowContainer.addSubview(bubble)
        rowContainer.addSubview(deleteButton)
        rowContainer.addSubview(retryButton)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        placeholderIconView.image = UIImage(systemName: "photo", withConfiguration: symbolConfig)
        placeholderIconView.tintColor = .tintColor
        placeholderIconView.contentMode = .scaleAspectFit
        placeholderIconView.isHidden = true
        bubble.addSubview(placeholderIconView)

        textView.isSelectable = false
        textView.isUserInteractionEnabled = false
        textView.backgroundColor = .clear
        bubble.addSubview(textView)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (self: UserTextRowView, _) in
            self.cachedMeasuredWidth = -1
            self.cachedMeasuredSize = .zero
            self.applyAttributedText()
            self.setNeedsLayout()
        }
    }

    func configure(
        text: String,
        messageId: UUID,
        showsRetryButton: Bool,
        isImagePlaceholder: Bool = false,
        onRetry: ((UUID) -> Void)?,
        onDeleteFailedMessage: ((UUID) -> Void)? = nil,
        onCopyFullText: ((String) -> Void)? = nil,
        onSelectText: ((String) -> Void)? = nil
    ) {
        self.text = text
        self.copyableText = isImagePlaceholder ? "" : text
        self.messageId = messageId
        self.onRetry = onRetry
        self.onDeleteFailedMessage = onDeleteFailedMessage
        self.onCopyFullText = onCopyFullText
        self.onSelectText = onSelectText

        let layoutFlagsChanged = self.showsRetryButton != showsRetryButton || self.isImagePlaceholder != isImagePlaceholder
        self.showsRetryButton = showsRetryButton
        self.isImagePlaceholder = isImagePlaceholder

        placeholderIconView.isHidden = !isImagePlaceholder
        deleteButton.isHidden = !showsRetryButton
        retryButton.isHidden = !showsRetryButton
        deleteButton.accessibilityIdentifier = showsRetryButton
            ? "delete-failed-message-\(messageId.uuidString)"
            : nil
        retryButton.accessibilityIdentifier = showsRetryButton
            ? "retry-failed-message-\(messageId.uuidString)"
            : nil
        if layoutFlagsChanged {
            cachedMeasuredWidth = -1
            cachedMeasuredSize = .zero
            setNeedsLayout()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        text = ""
        copyableText = ""
        messageId = nil
        showsRetryButton = false
        isImagePlaceholder = false
        onRetry = nil
        onDeleteFailedMessage = nil
        onCopyFullText = nil
        onSelectText = nil
        placeholderIconView.isHidden = true
        deleteButton.isHidden = true
        deleteButton.accessibilityIdentifier = nil
        retryButton.isHidden = true
        retryButton.accessibilityIdentifier = nil
    }

    @objc private func handleRetryTap() {
        guard let messageId else { return }
        onRetry?(messageId)
    }

    @objc private func handleDeleteTap() {
        guard let messageId else { return }
        onDeleteFailedMessage?(messageId)
    }

    private func buildContextMenu() -> UIMenu? {
        var actions: [UIAction] = []
        if !isImagePlaceholder && !copyableText.isEmpty {
            let textSnapshot = copyableText
            actions.append(
                UIAction(
                    title: AppLocalization.localized("Copy Full Text"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { [weak self] _ in
                    self?.onCopyFullText?(textSnapshot)
                }
            )
            actions.append(
                UIAction(
                    title: AppLocalization.localized("Select Text"),
                    image: UIImage(systemName: "text.cursor")
                ) { [weak self] _ in
                    self?.onSelectText?(textSnapshot)
                }
            )
        }
        if showsRetryButton, let msgId = messageId {
            actions.append(
                UIAction(
                    title: AppLocalization.localized("Delete Failed Message"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { [weak self] _ in
                    self?.onDeleteFailedMessage?(msgId)
                }
            )
        }
        guard !actions.isEmpty else { return nil }
        return UIMenu(title: "", children: actions)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = buildContextMenu() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            menu
        }
    }

    // MARK: - Testing Accessors

    var isTextLabelSelectableForTesting: Bool { textView.isSelectable }
    var hasContextMenuInteractionForTesting: Bool {
        bubble.interactions.contains(where: { $0 is UIContextMenuInteraction })
    }
    var deleteButtonForTesting: UIButton { deleteButton }
    var retryButtonForTesting: UIButton { retryButton }
    var bubbleFrameForTesting: CGRect { bubble.frame }
    var isPlaceholderIconVisibleForTesting: Bool { !placeholderIconView.isHidden }
    func contextMenuForTesting() -> UIMenu? { buildContextMenu() }

    private func applyAttributedText() {
        guard !text.isEmpty else {
            textView.attributedText = NSAttributedString()
            return
        }
        let resolvedColor = UIColor.label.resolvedColor(with: traitCollection)
        lastUserInterfaceStyle = traitCollection.userInterfaceStyle
        textView.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: Self.textFont,
                .foregroundColor: resolvedColor,
            ]
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if traitCollection.userInterfaceStyle != lastUserInterfaceStyle && !text.isEmpty {
            applyAttributedText()
        }
        let maxWidth = Self.maxBubbleWidth(for: rowContainer.bounds.width, showsRetryButton: showsRetryButton)
        let iconAllowance: CGFloat = isImagePlaceholder ? (Self.placeholderIconSize + Self.placeholderIconSpacing) : 0
        let textMaxWidth = max(0, maxWidth - 20 - iconAllowance)
        let textSize: CGSize
        if abs(cachedMeasuredWidth - textMaxWidth) <= 0.5 {
            textSize = cachedMeasuredSize
        } else {
            textSize = ChatTextMetrics.measureSize(
                for: text,
                font: Self.textFont,
                maxWidth: textMaxWidth,
                lineLimit: isImagePlaceholder ? 1 : 0
            )
            cachedMeasuredWidth = textMaxWidth
            cachedMeasuredSize = textSize
        }
        let contentHeight = isImagePlaceholder
            ? max(ceil(textSize.height), Self.placeholderIconSize)
            : ceil(textSize.height)
        let bubbleWidth = min(maxWidth, ceil(textSize.width) + 20 + iconAllowance)
        let bubbleHeight = contentHeight + 14
        let rowHeight = showsRetryButton ? max(bubbleHeight, Self.retryButtonSize) : bubbleHeight
        let bubbleY = floor((rowHeight - bubbleHeight) / 2)
        bubble.frame = CGRect(
            x: rowContainer.bounds.width - bubbleWidth,
            y: bubbleY,
            width: bubbleWidth,
            height: bubbleHeight
        )

        if isImagePlaceholder {
            placeholderIconView.isHidden = false
            placeholderIconView.frame = CGRect(
                x: 10,
                y: floor((bubbleHeight - Self.placeholderIconSize) / 2),
                width: Self.placeholderIconSize,
                height: Self.placeholderIconSize
            )
            let textX = placeholderIconView.frame.maxX + Self.placeholderIconSpacing
            let textHeight = ceil(textSize.height)
            let textWidth = max(0, bubble.bounds.width - textX - 10)
            textView.preferredMaxLayoutWidth = textWidth
            textView.frame = CGRect(
                x: textX,
                y: floor((bubbleHeight - textHeight) / 2),
                width: textWidth,
                height: textHeight
            )
        } else {
            placeholderIconView.isHidden = true
            placeholderIconView.frame = .zero
            let contentFrame = bubble.bounds.insetBy(dx: 10, dy: 7)
            textView.preferredMaxLayoutWidth = contentFrame.width
            textView.frame = contentFrame
        }

        if showsRetryButton {
            let buttonY = floor((rowHeight - Self.retryButtonSize) / 2)
            let retryX = max(Self.retryButtonSize + Self.failedButtonsInterSpacing, bubble.frame.minX - Self.retryButtonSpacing - Self.retryButtonSize)
            retryButton.frame = CGRect(
                x: retryX,
                y: buttonY,
                width: Self.retryButtonSize,
                height: Self.retryButtonSize
            )
            let deleteX = max(0, retryButton.frame.minX - Self.failedButtonsInterSpacing - Self.retryButtonSize)
            deleteButton.frame = CGRect(
                x: deleteX,
                y: buttonY,
                width: Self.retryButtonSize,
                height: Self.retryButtonSize
            )
        } else {
            deleteButton.frame = .zero
            retryButton.frame = .zero
        }
    }
}

final class UserImagesRowView: BaseRowView, UIContextMenuInteractionDelegate {
    static let retryButtonSize: CGFloat = 28
    static let failedButtonsInterSpacing: CGFloat = 6
    static let retryButtonSpacing: CGFloat = 8
    /// Reserved leading space for horizontal delete + retry buttons: 28 + 6 + 28 + 8 = 70pt.
    static let failedControlsReservedLeading: CGFloat = 70

    var images: [ChatImageData] = [] {
        didSet {
            rebuildImageViews()
        }
    }

    private let imagesContainer = UIView()
    private var imageViews: [UIImageView] = []
    private lazy var deleteButton = makeDeleteFailedMessageButton(target: self, action: #selector(handleDeleteTap))
    private lazy var retryButton = makeRetryFailedMessageButton(target: self, action: #selector(handleRetryTap))
    private var messageId: UUID?
    private var showsRetryButton: Bool = false
    private var onRetry: ((UUID) -> Void)?
    private var onDeleteFailedMessage: ((UUID) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imagesContainer.backgroundColor = .clear
        imagesContainer.isUserInteractionEnabled = true
        imagesContainer.addInteraction(UIContextMenuInteraction(delegate: self))
        rowContainer.addSubview(imagesContainer)
        rowContainer.addSubview(deleteButton)
        rowContainer.addSubview(retryButton)
    }

    func configure(
        images: [ChatImageData],
        messageId: UUID,
        showsRetryButton: Bool,
        onRetry: ((UUID) -> Void)?,
        onDeleteFailedMessage: ((UUID) -> Void)? = nil
    ) {
        self.images = images
        self.messageId = messageId
        self.onRetry = onRetry
        self.onDeleteFailedMessage = onDeleteFailedMessage
        self.showsRetryButton = showsRetryButton
        deleteButton.isHidden = !showsRetryButton
        retryButton.isHidden = !showsRetryButton
        deleteButton.accessibilityIdentifier = showsRetryButton
            ? "delete-failed-message-\(messageId.uuidString)"
            : nil
        retryButton.accessibilityIdentifier = showsRetryButton
            ? "retry-failed-message-\(messageId.uuidString)"
            : nil
        setNeedsLayout()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        messageId = nil
        showsRetryButton = false
        onRetry = nil
        onDeleteFailedMessage = nil
        deleteButton.isHidden = true
        deleteButton.accessibilityIdentifier = nil
        retryButton.isHidden = true
        retryButton.accessibilityIdentifier = nil
    }

    @objc private func handleRetryTap() {
        guard let messageId else { return }
        onRetry?(messageId)
    }

    @objc private func handleDeleteTap() {
        guard let messageId else { return }
        onDeleteFailedMessage?(messageId)
    }

    private func buildContextMenu() -> UIMenu? {
        guard showsRetryButton, let msgId = messageId else { return nil }
        let deleteAction = UIAction(
            title: AppLocalization.localized("Delete Failed Message"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.onDeleteFailedMessage?(msgId)
        }
        return UIMenu(title: "", children: [deleteAction])
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = buildContextMenu() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            menu
        }
    }

    // MARK: - Testing Accessors

    var hasContextMenuInteractionForTesting: Bool {
        imagesContainer.interactions.contains(where: { $0 is UIContextMenuInteraction })
    }
    var deleteButtonForTesting: UIButton { deleteButton }
    var retryButtonForTesting: UIButton { retryButton }
    var imagesGroupFrameForTesting: CGRect { imagesContainer.frame }
    func contextMenuForTesting() -> UIMenu? { buildContextMenu() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let count = imageViews.count
        guard count > 0 else {
            imagesContainer.frame = .zero
            deleteButton.frame = .zero
            retryButton.frame = .zero
            return
        }

        let spacing: CGFloat = 6
        let baseSize: CGFloat = 80
        let reservedLeading: CGFloat = showsRetryButton ? Self.failedControlsReservedLeading : 0
        let maxGroupWidth = max(0, rowContainer.bounds.width - reservedLeading)
        let totalSpacing = CGFloat(max(0, count - 1)) * spacing
        let naturalGroupWidth = CGFloat(count) * baseSize + totalSpacing
        let itemSize: CGFloat
        if naturalGroupWidth <= maxGroupWidth || maxGroupWidth <= 0 {
            itemSize = baseSize
        } else {
            itemSize = max(24, floor((maxGroupWidth - totalSpacing) / CGFloat(count)))
        }
        let itemY = floor((baseSize - itemSize) / 2)
        let actualGroupWidth = CGFloat(count) * itemSize + totalSpacing
        let leftmostMinX = rowContainer.bounds.width - actualGroupWidth

        imagesContainer.frame = CGRect(
            x: leftmostMinX,
            y: itemY,
            width: actualGroupWidth,
            height: itemSize
        )

        var localX: CGFloat = 0
        for imageView in imageViews {
            imageView.frame = CGRect(x: localX, y: 0, width: itemSize, height: itemSize)
            localX += itemSize + spacing
        }

        if showsRetryButton {
            let buttonY = floor((baseSize - Self.retryButtonSize) / 2)
            let retryX = max(Self.retryButtonSize + Self.failedButtonsInterSpacing, leftmostMinX - Self.retryButtonSpacing - Self.retryButtonSize)
            retryButton.frame = CGRect(
                x: retryX,
                y: buttonY,
                width: Self.retryButtonSize,
                height: Self.retryButtonSize
            )
            let deleteX = max(0, retryButton.frame.minX - Self.failedButtonsInterSpacing - Self.retryButtonSize)
            deleteButton.frame = CGRect(
                x: deleteX,
                y: buttonY,
                width: Self.retryButtonSize,
                height: Self.retryButtonSize
            )
        } else {
            deleteButton.frame = .zero
            retryButton.frame = .zero
        }
    }

    private func rebuildImageViews() {
        for view in imageViews {
            view.removeFromSuperview()
        }
        imageViews.removeAll(keepingCapacity: true)

        for image in images {
            let imageView = UIImageView(image: image.thumbnail)
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = 10
            imageView.layer.cornerCurve = .continuous
            imageView.layer.borderWidth = 1
            imageView.layer.borderColor = UIColor.tintColor.withAlphaComponent(0.3).cgColor
            imagesContainer.addSubview(imageView)
            imageViews.append(imageView)
        }

        setNeedsLayout()
    }
}
#endif
