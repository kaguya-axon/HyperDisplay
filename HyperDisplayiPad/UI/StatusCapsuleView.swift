import UIKit

extension TouchOverlayView.TouchInputMode {
    var displayTitle: String {
        switch self {
        case .all: return "触控+Pencil"
        case .pencilOnly: return "仅 Pencil 防误触"
        case .displayLocked: return "纯显示锁定"
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "hand.tap"
        case .pencilOnly: return "applepencil.tip"
        case .displayLocked: return "lock"
        }
    }

    var next: TouchOverlayView.TouchInputMode {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

// MARK: - Compact capsule

/// `● 120 fps · 265 Mbps` — solid chrome, text replaced in place (no transitions over the video).
final class StatusCapsuleView: UIView {
    var onTap: (() -> Void)?

    private let led = StatusLEDView(size: 7)
    private let label = UILabel()
    private(set) var isDegraded = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyHDChrome(cornerRadius: 17)
        label.font = HDFont.digits(13, .semibold)
        label.textColor = HDTheme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(led)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            led.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            led.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: led.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        alpha = 0
        isHidden = true
        setLive(fps: 0, mbps: 0)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLive(fps: Int, mbps: Double) {
        isDegraded = false
        led.status = .live
        let text = String(format: "%d fps · %.0f Mbps", fps, mbps)
        if label.text != text { label.text = text }
        accessibilityLabel = "投屏中，\(fps) 帧每秒，\(Int(mbps.rounded())) 兆比特每秒"
        accessibilityHint = "轻点展开控制抽屉"
    }

    func setDegraded(_ message: String) {
        isDegraded = true
        led.status = .attention
        if label.text != message { label.text = message }
        accessibilityLabel = message
        accessibilityHint = "轻点刷新画面"
    }

    @objc private func tapped() {
        onTap?()
    }
}

// MARK: - Control drawer

final class ControlDrawerView: UIView {
    var onRefresh: (() -> Void)?
    var onCycleInputMode: (() -> Void)?
    var onToggleHandle: (() -> Void)?
    var onShowGuide: (() -> Void)?
    var onDisconnect: (() -> Void)?
    /// Any touch inside the drawer (used to postpone auto-collapse).
    var onInteraction: (() -> Void)?

    static let width: CGFloat = 384

    private let led = StatusLEDView(size: 8)
    private let titleLabel = UILabel()
    private let statsLabel = UILabel()
    private let refreshButton = DrawerActionButton(symbol: "arrow.clockwise", title: "刷新画面")
    private let inputButton = DrawerActionButton(symbol: "hand.tap", title: "输入模式")
    private let handleButton = DrawerActionButton(symbol: "eye.slash", title: "隐藏标签")
    private let guideButton = DrawerActionButton(symbol: "hand.draw", title: "手势指南")
    private let disconnectButton = DrawerActionButton(symbol: "power", title: "断开")

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyHDChrome(cornerRadius: 20)
        alpha = 0
        isHidden = true

        titleLabel.font = HDFont.text(15, .semibold)
        titleLabel.textColor = HDTheme.textPrimary
        statsLabel.font = HDFont.digits(12, .medium)
        statsLabel.textColor = HDTheme.textSecondary

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, statsLabel])
        titleStack.axis = .vertical
        titleStack.spacing = 2

        let header = UIStackView(arrangedSubviews: [led, titleStack])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 10

        let divider = UIView()
        divider.backgroundColor = HDTheme.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: HDTheme.hairlineWidth).isActive = true

        let row1 = UIStackView(arrangedSubviews: [refreshButton, inputButton, handleButton])
        let row2 = UIStackView(arrangedSubviews: [guideButton, disconnectButton])
        for row in [row1, row2] {
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
        }
        disconnectButton.tint = HDTheme.ledFault

        let stack = UIStackView(arrangedSubviews: [header, divider, row1, row2])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(14, after: header)
        stack.setCustomSpacing(14, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])

        refreshButton.addTarget(self, action: #selector(refreshTapped), for: .touchUpInside)
        inputButton.addTarget(self, action: #selector(inputTapped), for: .touchUpInside)
        handleButton.addTarget(self, action: #selector(handleTapped), for: .touchUpInside)
        guideButton.addTarget(self, action: #selector(guideTapped), for: .touchUpInside)
        disconnectButton.addTarget(self, action: #selector(disconnectTapped), for: .touchUpInside)

        led.status = .live
        accessibilityViewIsModal = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onInteraction?()
        // Swallow: touches inside the drawer must never reach the Mac.
    }

    func update(title: String, stats: String, status: HDStatus) {
        if titleLabel.text != title { titleLabel.text = title }
        if statsLabel.text != stats { statsLabel.text = stats }
        led.status = status
    }

    func setInputMode(_ mode: TouchOverlayView.TouchInputMode) {
        inputButton.configure(symbol: mode.symbolName, title: "输入模式", value: mode.displayTitle)
    }

    func setHandleHidden(_ hidden: Bool) {
        handleButton.configure(symbol: hidden ? "eye" : "eye.slash", title: hidden ? "显示标签" : "隐藏标签", value: nil)
    }

    @objc private func refreshTapped() { onInteraction?(); onRefresh?() }
    @objc private func inputTapped() { onInteraction?(); onCycleInputMode?() }
    @objc private func handleTapped() { onInteraction?(); onToggleHandle?() }
    @objc private func guideTapped() { onShowGuide?() }
    @objc private func disconnectTapped() { onDisconnect?() }
}

final class DrawerActionButton: UIControl {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()

    var tint: UIColor = HDTheme.silverHi {
        didSet { iconView.tintColor = tint }
    }

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        backgroundColor = HDTheme.surfaceRaised.withAlphaComponent(0.9)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = HDTheme.hairlineWidth
        layer.borderColor = HDTheme.hairline.cgColor

        iconView.tintColor = tint
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        titleLabel.font = HDFont.text(13, .medium)
        titleLabel.textColor = HDTheme.textPrimary
        titleLabel.textAlignment = .center
        valueLabel.font = HDFont.text(11)
        valueLabel.textColor = HDTheme.textSecondary
        valueLabel.textAlignment = .center
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.8

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, valueLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            iconView.heightAnchor.constraint(equalToConstant: 22),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        configure(symbol: symbol, title: title, value: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbol: String, title: String, value: String?) {
        iconView.image = UIImage(systemName: symbol)
        titleLabel.text = title
        valueLabel.text = value
        valueLabel.isHidden = (value == nil)
        accessibilityLabel = value.map { "\(title)：\($0)" } ?? title
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted
                ? HDTheme.surfaceRaised
                : HDTheme.surfaceRaised.withAlphaComponent(0.9)
            transform = isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
        }
    }
}

// MARK: - Streaming controls layer

/// Edge handle → capsule (auto-collapses after 4s) → drawer. Sits above `TouchOverlayView`;
/// touches on its controls are consumed, everything else falls through to the Mac.
final class StreamControlsView: PassthroughView {
    enum Presentation {
        case collapsed
        case capsule
        case drawer
    }

    var onRefresh: (() -> Void)?
    var onCycleInputMode: (() -> Void)?
    var onShowGuide: (() -> Void)?
    var onDisconnect: (() -> Void)?

    let handle = EdgeHandleView()
    private let capsule = StatusCapsuleView()
    private let drawer = ControlDrawerView()
    let toast = HintToastView()

    private(set) var presentation: Presentation = .collapsed
    private(set) var isStreaming = false
    private var degradedMessage: String?
    private var collapseWorkItem: DispatchWorkItem?

    private var deviceTitle = "iPad"
    private var lastFPS = 0
    private var lastMbps: Double = 0
    private var codecText = ""

    private static let capsuleTimeout: TimeInterval = 4
    private static let drawerTimeout: TimeInterval = 12

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addSubview(handle)
        addSubview(capsule)
        addSubview(drawer)
        addSubview(toast)
        toast.isHidden = true

        handle.onTap = { [weak self] in self?.handleTapped() }
        capsule.onTap = { [weak self] in self?.capsuleTapped() }
        drawer.onRefresh = { [weak self] in
            self?.onRefresh?()
            self?.toast.show("正在刷新画面…")
        }
        drawer.onCycleInputMode = { [weak self] in self?.onCycleInputMode?() }
        drawer.onToggleHandle = { [weak self] in self?.toggleHandleHidden() }
        drawer.onShowGuide = { [weak self] in
            self?.setPresentation(.collapsed)
            self?.onShowGuide?()
        }
        drawer.onDisconnect = { [weak self] in
            self?.setPresentation(.collapsed)
            self?.onDisconnect?()
        }
        drawer.onInteraction = { [weak self] in self?.scheduleCollapse() }
        drawer.setHandleHidden(handle.isHiddenByUser)
        drawer.setInputMode(.all)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Inputs

    func setStreaming(_ streaming: Bool) {
        guard streaming != isStreaming else { return }
        isStreaming = streaming
        if !streaming {
            degradedMessage = nil
            setPresentation(.collapsed, animated: false)
            handle.setPresented(false)
        } else {
            handle.setPresented(true)
        }
        setNeedsLayout()
    }

    func setDevice(title: String) {
        deviceTitle = title
        refreshContent()
    }

    func setCodec(_ text: String) {
        codecText = text
        refreshContent()
    }

    func updateStats(fps: Int, mbps: Double) {
        lastFPS = fps
        lastMbps = mbps
        // Only touch labels that are on screen.
        if presentation != .collapsed || degradedMessage != nil {
            refreshContent()
        }
    }

    func setInputMode(_ mode: TouchOverlayView.TouchInputMode) {
        drawer.setInputMode(mode)
    }

    /// Pins an amber capsule while frames are stalled / failing; nil restores normal behaviour.
    func setDegraded(_ message: String?) {
        guard message != degradedMessage else { return }
        degradedMessage = message
        guard isStreaming else { return }
        if message != nil {
            if presentation != .drawer {
                setPresentation(.capsule)
            }
            collapseWorkItem?.cancel()
        } else if presentation == .capsule {
            setPresentation(.collapsed)
        }
        refreshContent()
    }

    /// Three-finger tap shortcut.
    func toggleFromGesture() {
        guard isStreaming else { return }
        if degradedMessage != nil {
            setPresentation(presentation == .drawer ? .capsule : .drawer)
            return
        }
        switch presentation {
        case .collapsed: setPresentation(.capsule)
        case .capsule, .drawer: setPresentation(.collapsed)
        }
    }

    func collapse() {
        setPresentation(degradedMessage != nil ? .capsule : .collapsed)
    }

    // MARK: State machine

    private func handleTapped() {
        guard isStreaming else { return }
        if degradedMessage != nil {
            setPresentation(presentation == .drawer ? .capsule : .drawer)
        } else {
            setPresentation(presentation == .collapsed ? .capsule : .collapsed)
        }
    }

    private func capsuleTapped() {
        if degradedMessage != nil {
            onRefresh?()
            toast.show("正在刷新画面…")
        } else {
            setPresentation(.drawer)
        }
    }

    private func toggleHandleHidden() {
        handle.isHiddenByUser.toggle()
        drawer.setHandleHidden(handle.isHiddenByUser)
        handle.setPresented(isStreaming)
        toast.show(handle.isHiddenByUser ? "已隐藏标签 · 三指轻点可随时唤出" : "已显示边缘标签", duration: 2.0)
    }

    private func setPresentation(_ next: Presentation, animated: Bool = true) {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        presentation = next
        onBackgroundTap = (next == .drawer) ? { [weak self] in self?.collapse() } : nil
        refreshContent()
        setNeedsLayout()
        layoutIfNeeded()

        let showCapsule = (next == .capsule) || (next == .collapsed && degradedMessage != nil && isStreaming)
        let showDrawer = (next == .drawer)
        transition(capsule, visible: showCapsule, animated: animated)
        transition(drawer, visible: showDrawer, animated: animated)
        if next != .collapsed {
            handle.wake()
        }
        scheduleCollapse()
    }

    private func scheduleCollapse() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        let timeout: TimeInterval
        switch presentation {
        case .collapsed: return
        case .capsule:
            guard degradedMessage == nil else { return }
            timeout = Self.capsuleTimeout
        case .drawer:
            timeout = Self.drawerTimeout
        }
        let item = DispatchWorkItem { [weak self] in self?.collapse() }
        collapseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: item)
    }

    private func transition(_ view: UIView, visible: Bool, animated: Bool) {
        if visible {
            guard view.isHidden || view.alpha < 1 else { return }
            if view.isHidden {
                view.alpha = 0
                view.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
                view.isHidden = false
            }
            let animations = {
                view.alpha = 1
                view.transform = .identity
            }
            animated ? HDMotion.spring(animations) : animations()
        } else {
            guard !view.isHidden else { return }
            let animations = {
                view.alpha = 0
                view.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            }
            let completion: (Bool) -> Void = { _ in
                if view.alpha == 0 {
                    view.isHidden = true
                    view.transform = .identity
                }
            }
            if animated {
                HDMotion.spring(animations, completion: completion)
            } else {
                animations()
                completion(true)
            }
        }
    }

    private func refreshContent() {
        if let message = degradedMessage {
            capsule.setDegraded(message)
        } else {
            capsule.setLive(fps: lastFPS, mbps: lastMbps)
        }
        var parts = ["\(lastFPS) fps", String(format: "%.0f Mbps", lastMbps)]
        if !codecText.isEmpty { parts.append(codecText) }
        drawer.update(
            title: deviceTitle,
            stats: parts.joined(separator: " · "),
            status: degradedMessage == nil ? .live : .attention
        )
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds
        guard area.width > 0, area.height > 0 else { return }

        if !handle.isDragging {
            handle.reposition(in: area)
        }
        let anchorY = area.minY + area.height * handle.normalizedY
        let safe = area.inset(by: safeAreaInsets)
        let edgeInset: CGFloat = 30

        let capsuleSize = capsule.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let capsuleX = handle.side == .right ? area.maxX - edgeInset - capsuleSize.width : area.minX + edgeInset
        capsule.bounds = CGRect(origin: .zero, size: capsuleSize)
        capsule.center = CGPoint(x: capsuleX + capsuleSize.width / 2, y: anchorY)

        let drawerSize = drawer.systemLayoutSizeFitting(
            CGSize(width: ControlDrawerView.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let drawerX = handle.side == .right ? area.maxX - edgeInset - drawerSize.width : area.minX + edgeInset
        let minY = safe.minY + 16
        let maxY = safe.maxY - 16 - drawerSize.height
        let drawerY = min(max(anchorY - drawerSize.height / 2, minY), max(minY, maxY))
        drawer.bounds = CGRect(origin: .zero, size: drawerSize)
        drawer.center = CGPoint(x: drawerX + drawerSize.width / 2, y: drawerY + drawerSize.height / 2)

        let toastSize = toast.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        toast.bounds = CGRect(origin: .zero, size: toastSize)
        toast.center = CGPoint(x: area.midX, y: safe.minY + 44 + toastSize.height / 2)
    }
}
