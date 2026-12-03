import SwiftUI
import UIKit

/// Persistent single-touch UIKit press tracker that never takes exclusive touch ownership,
/// ignores all secondary touches (allowing concurrent transcript scrolling with the other hand),
/// and stays mounted with identical instance identity across `idle`/`arming`/`hold`/`hold-cancel`.
public final class VoicePressTrackUIView: UIView {
    public var onPressBegan: (() -> Void)?
    public var onDragUpwardChanged: ((CGFloat) -> Void)?
    public var onPressEnded: (() -> Void)?
    public var onPressCancelled: (() -> Void)?

    private weak var trackedTouch: UITouch?
    private var startWindowY: CGFloat = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .clear
        isExclusiveTouch = false
        isMultipleTouchEnabled = false
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isUserInteractionEnabled else { return }
        if trackedTouch != nil {
            return
        }
        guard let primary = touches.first else { return }
        trackedTouch = primary
        startWindowY = primary.location(in: window ?? self).y
        onPressBegan?()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let primary = trackedTouch, touches.contains(primary) else { return }
        let currentY = primary.location(in: window ?? self).y
        let upwardDistance = max(0, startWindowY - currentY)
        onDragUpwardChanged?(upwardDistance)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let primary = trackedTouch, touches.contains(primary) else { return }
        trackedTouch = nil
        onPressEnded?()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let primary = trackedTouch, touches.contains(primary) else { return }
        trackedTouch = nil
        onPressCancelled?()
    }
}

struct VoicePressTrackView: UIViewRepresentable {
    let isInteractionEnabled: Bool
    let onPressBegan: () -> Void
    let onDragUpwardChanged: (CGFloat) -> Void
    let onPressEnded: () -> Void
    let onPressCancelled: () -> Void
    var onViewCreated: ((VoicePressTrackUIView) -> Void)? = nil

    func makeUIView(context: Context) -> VoicePressTrackUIView {
        let view = VoicePressTrackUIView(frame: .zero)
        view.isUserInteractionEnabled = isInteractionEnabled
        view.onPressBegan = onPressBegan
        view.onDragUpwardChanged = onDragUpwardChanged
        view.onPressEnded = onPressEnded
        view.onPressCancelled = onPressCancelled
        onViewCreated?(view)
        return view
    }

    func updateUIView(_ uiView: VoicePressTrackUIView, context: Context) {
        uiView.isExclusiveTouch = false
        uiView.isMultipleTouchEnabled = false
        uiView.isUserInteractionEnabled = isInteractionEnabled
        uiView.onPressBegan = onPressBegan
        uiView.onDragUpwardChanged = onDragUpwardChanged
        uiView.onPressEnded = onPressEnded
        uiView.onPressCancelled = onPressCancelled
    }
}
