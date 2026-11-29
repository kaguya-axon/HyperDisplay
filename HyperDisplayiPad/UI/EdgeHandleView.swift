import UIKit

/// The only element on top of the live picture: a 4×36pt silver tab at the screen edge.
/// Fades to 12% after 3s idle, can be dragged vertically and snaps to the left / right edge.
/// Never placed over the macOS menu bar (top) or Dock (bottom) bands.
final class EdgeHandleView: UIView {
    enum Side: String {
        case left
        case right
    }

    private enum Keys {
        static let side = "hd.edgeHandle.side"
        static let y = "hd.edgeHandle.normalizedY"
        static let hidden = "hd.edgeHandle.hiddenByUser"
    }

    static let pillSize = CGSize(width: 4, height: 36)
    static let hitSize = CGSize(width: 34, height: 76)
    /// Keeps the tab clear of the macOS menu bar and Dock regions.
    private static let allowedYRange: ClosedRange<CGFloat> = 0.2...0.8
    private static let idleAlpha: CGFloat = 0.12
    private static let idleDelay: TimeInterval = 3

    var onTap: (() -> Void)?

    private(set) var side: Side
    private(set) var normalizedY: CGFloat
    var isHiddenByUser: Bool {
        didSet { UserDefaults.standard.set(isHiddenByUser, forKey: Keys.hidden) }
    }

    private(set) var isDragging = false
    private let pill = UIView()
    private var idleWorkItem: DispatchWorkItem?
    private var dragOrigin: CGPoint = .zero

    override init(frame: CGRect) {
        let defaults = UserDefaults.standard
        side = Side(rawValue: defaults.string(forKey: Keys.side) ?? "") ?? .right
        if defaults.object(forKey: Keys.y) != nil {
            normalizedY = min(max(CGFloat(defaults.double(forKey: Keys.y)), Self.allowedYRange.lowerBound), Self.allowedYRange.upperBound)
        } else {
            normalizedY = 0.5
        }
        isHiddenByUser = defaults.bool(forKey: Keys.hidden)
        super.init(frame: CGRect(origin: .zero, size: Self.hitSize))

        backgroundColor = .clear
        pill.backgroundColor = HDTheme.silverHi
        pill.layer.cornerRadius = Self.pillSize.width / 2
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.5
        pill.layer.shadowRadius = 2
        pill.layer.shadowOffset = .zero
        pill.isUserInteractionEnabled = false
        addSubview(pill)

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "HyperDisplay 控制"
        accessibilityHint = "轻点显示状态胶囊"
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = side == .right ? bounds.maxX - 6 - Self.pillSize.width : bounds.minX + 6
        pill.frame = CGRect(
            x: x,
            y: bounds.midY - Self.pillSize.height / 2,
            width: Self.pillSize.width,
            height: Self.pillSize.height
        )
    }

    /// Positions the handle inside its container from the persisted side / normalized Y.
    func reposition(in container: CGRect) {
        guard container.width > 0, container.height > 0 else { return }
        let centerY = container.minY + container.height * normalizedY
        let originX = side == .right ? container.maxX - Self.hitSize.width : container.minX
        frame = CGRect(
            x: originX,
            y: centerY - Self.hitSize.height / 2,
            width: Self.hitSize.width,
            height: Self.hitSize.height
        )
        setNeedsLayout()
    }

    // MARK: Visibility

    func setPresented(_ presented: Bool) {
        let shouldShow = presented && !isHiddenByUser
        if !shouldShow {
            idleWorkItem?.cancel()
            idleWorkItem = nil
            layer.removeAllAnimations()
            isHidden = true
            return
        }
        if isHidden {
            alpha = 0
            isHidden = false
        }
        wake()
    }

    /// Full opacity now, back to 12% after 3s without interaction.
    func wake() {
        guard !isHidden else { return }
        idleWorkItem?.cancel()
        HDMotion.fade(0.2) { self.alpha = 1 }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isHidden else { return }
            HDMotion.fade(0.6) { self.alpha = Self.idleAlpha }
        }
        idleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDelay, execute: item)
    }

    // MARK: Gestures

    @objc private func handleTap() {
        wake()
        onTap?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let container = superview?.bounds else { return }
        switch gesture.state {
        case .began:
            isDragging = true
            idleWorkItem?.cancel()
            alpha = 1
            dragOrigin = center
        case .changed:
            let t = gesture.translation(in: superview)
            let minY = container.minY + container.height * Self.allowedYRange.lowerBound
            let maxY = container.minY + container.height * Self.allowedYRange.upperBound
            center = CGPoint(
                x: min(max(dragOrigin.x + t.x, container.minX + Self.hitSize.width / 2), container.maxX - Self.hitSize.width / 2),
                y: min(max(dragOrigin.y + t.y, minY), maxY)
            )
        case .ended, .cancelled, .failed:
            isDragging = false
            side = center.x < container.midX ? .left : .right
            normalizedY = min(max((center.y - container.minY) / container.height, Self.allowedYRange.lowerBound), Self.allowedYRange.upperBound)
            UserDefaults.standard.set(side.rawValue, forKey: Keys.side)
            UserDefaults.standard.set(Double(normalizedY), forKey: Keys.y)
            HDMotion.spring {
                self.reposition(in: container)
                self.layoutIfNeeded()
            }
            wake()
            superview?.setNeedsLayout()
        default:
            break
        }
    }
}
