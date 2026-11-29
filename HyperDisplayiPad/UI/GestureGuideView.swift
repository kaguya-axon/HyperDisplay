import UIKit

/// Gesture reference grouped by finger count. Every threshold here mirrors `TouchOverlayView` exactly:
/// hold-to-drag 0.22s, long-press right click 0.55s, slide > 9pt starts scrolling, 3-finger swipe ≥ 65pt.
final class GestureGuideView: UIView {
    struct Item {
        let action: String
        let detail: String
    }

    struct Group {
        let symbol: String
        let title: String
        let items: [Item]
    }

    static let groups: [Group] = [
        Group(symbol: "hand.point.up.left", title: "单指", items: [
            Item(action: "轻点", detail: "左键单击；快速连点两下 / 三下 = 双击 / 三击"),
            Item(action: "直接滑动", detail: "自然滚动，松手带惯性"),
            Item(action: "按住停顿 0.22s 再拖", detail: "按住左键拖拽：移动窗口、选中文字"),
            Item(action: "轻点后立即在原处按住拖", detail: "跳过停顿，直接开始拖拽"),
            Item(action: "原地长按 0.55s", detail: "右键菜单（伴随轻触感反馈）")
        ]),
        Group(symbol: "hand.tap", title: "双指", items: [
            Item(action: "轻点", detail: "右键"),
            Item(action: "捏合 / 张开", detail: "缩放（⌘− / ⌘+）"),
            Item(action: "平移", detail: "精细滚动")
        ]),
        Group(symbol: "hand.raised", title: "三指", items: [
            Item(action: "上滑", detail: "调度中心"),
            Item(action: "左右滑", detail: "切换桌面空间"),
            Item(action: "轻点", detail: "显示 / 隐藏状态胶囊")
        ]),
        Group(symbol: "applepencil.tip", title: "Apple Pencil", items: [
            Item(action: "悬停", detail: "移动光标，不点击（支持悬停的 iPad Pro）"),
            Item(action: "落笔 / 拖动", detail: "精准左键点击与拖拽，带压感"),
            Item(action: "双击笔身 / 捏一下", detail: "右键（Pencil 2 / Pencil Pro）")
        ])
    ]

    var onClose: (() -> Void)?

    private let card = UIView()
    private let scroll = UIScrollView()
    private let gridStack = UIStackView()
    private let footerLabel = UILabel()
    private var cardHeightLimit: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Solid dim (no blur): may be shown over the live 120 Hz picture.
        backgroundColor = UIColor.black.withAlphaComponent(0.78)
        isHidden = true
        alpha = 0
        accessibilityViewIsModal = true
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setFooter(_ text: String) {
        footerLabel.text = text
    }

    func present() {
        isHidden = false
        superview?.bringSubviewToFront(self)
        HDMotion.fade(0.2) { self.alpha = 1 }
        UIAccessibility.post(notification: .screenChanged, argument: card)
    }

    func dismiss() {
        HDMotion.fade(0.18, { self.alpha = 0 }) { _ in
            if self.alpha == 0 { self.isHidden = true }
        }
        onClose?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let wide = card.bounds.width >= 900
        let axis: NSLayoutConstraint.Axis = wide ? .horizontal : .vertical
        if gridStack.axis != axis {
            gridStack.axis = axis
        }
        cardHeightLimit?.constant = max(240, bounds.height - 80)
    }

    private func build() {
        card.backgroundColor = HDTheme.surfaceSolid
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = HDTheme.hairlineWidth
        card.layer.borderColor = HDTheme.silverHi.withAlphaComponent(0.3).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let title = UILabel()
        title.text = "手势指南"
        title.font = HDFont.text(22, .semibold)
        title.textColor = HDTheme.textPrimary
        title.accessibilityTraits = .header

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)), for: .normal)
        close.tintColor = HDTheme.textSecondary
        close.accessibilityLabel = "关闭手势指南"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true
        close.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let header = UIStackView(arrangedSubviews: [title, UIView(), close])
        header.axis = .horizontal
        header.alignment = .center

        let groups = Self.groups.map(GestureGroupView.init(group:))
        let rowA = UIStackView(arrangedSubviews: [groups[0], groups[1]])
        let rowB = UIStackView(arrangedSubviews: [groups[2], groups[3]])
        for row in [rowA, rowB] {
            row.axis = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = 28
        }
        gridStack.addArrangedSubview(rowA)
        gridStack.addArrangedSubview(rowB)
        gridStack.axis = .vertical
        gridStack.alignment = .fill
        gridStack.distribution = .fillEqually
        gridStack.spacing = 28

        let modes = UILabel()
        modes.numberOfLines = 0
        modes.font = HDFont.text(13)
        modes.textColor = HDTheme.textSecondary
        modes.text = "输入模式（控制抽屉中切换）：触控+Pencil = 全部手势；仅 Pencil 防误触 = 忽略单指操作与双指轻点，保留捏合、双指滚动与三指手势；纯显示锁定 = 只保留三指轻点唤出控制。"

        footerLabel.numberOfLines = 0
        footerLabel.font = HDFont.digits(11, .regular)
        footerLabel.textColor = HDTheme.textTertiary

        let content = UIStackView(arrangedSubviews: [gridStack, modes, footerLabel])
        content.axis = .vertical
        content.spacing = 22
        content.setCustomSpacing(10, after: modes)
        content.translatesAutoresizingMaskIntoConstraints = false

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        scroll.indicatorStyle = .white
        scroll.addSubview(content)

        let outer = UIStackView(arrangedSubviews: [header, scroll])
        outer.axis = .vertical
        outer.spacing = 16
        outer.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(outer)

        let fitHeight = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        fitHeight.priority = .defaultHigh
        let limit = card.heightAnchor.constraint(lessThanOrEqualToConstant: 700)
        cardHeightLimit = limit

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 1040),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),
            limit,

            outer.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            outer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
            outer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            outer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -12),
            fitHeight
        ])
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 1040)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true

        let backgroundTap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        addGestureRecognizer(backgroundTap)
    }

    @objc private func closeTapped() {
        dismiss()
    }

    @objc private func backgroundTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if !card.frame.contains(point) {
            dismiss()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss()
        return true
    }
}

private final class GestureGroupView: UIView {
    init(group: GestureGuideView.Group) {
        super.init(frame: .zero)

        let icon = UIImageView(image: UIImage(systemName: group.symbol))
        icon.tintColor = HDTheme.silverHi
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = group.title
        title.font = HDFont.text(15, .semibold)
        title.textColor = HDTheme.textPrimary

        let header = UIStackView(arrangedSubviews: [icon, title])
        header.axis = .horizontal
        header.spacing = 8
        header.alignment = .center

        let divider = UIView()
        divider.backgroundColor = HDTheme.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: HDTheme.hairlineWidth).isActive = true

        let stack = UIStackView(arrangedSubviews: [header, divider])
        stack.axis = .vertical
        stack.spacing = 10
        for item in group.items {
            let action = UILabel()
            action.text = item.action
            action.font = HDFont.digits(13, .semibold)
            action.textColor = HDTheme.silverHi
            action.numberOfLines = 0

            let detail = UILabel()
            detail.text = item.detail
            detail.font = HDFont.text(13)
            detail.textColor = HDTheme.textSecondary
            detail.numberOfLines = 0

            let pair = UIStackView(arrangedSubviews: [action, detail])
            pair.axis = .vertical
            pair.spacing = 2
            pair.isAccessibilityElement = true
            pair.accessibilityLabel = "\(group.title)\(item.action)：\(item.detail)"
            stack.addArrangedSubview(pair)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
