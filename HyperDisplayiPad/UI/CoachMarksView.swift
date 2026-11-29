import UIKit

/// One-time light onboarding shown on the first live stream: 3 core tips, skippable, persisted.
final class CoachMarksView: UIView {
    private static let doneKey = "hd.coachMarks.v1.done"

    static var hasCompleted: Bool {
        UserDefaults.standard.bool(forKey: doneKey)
    }

    private struct Tip {
        let symbol: String
        let title: String
        let detail: String
    }

    private let tips: [Tip] = [
        Tip(symbol: "hand.point.up.left",
            title: "单指滑动 = 滚动",
            detail: "按住停顿 0.22s 再拖，可以移动窗口或选中文字。"),
        Tip(symbol: "hand.tap",
            title: "原地长按 0.55s = 右键",
            detail: "双指轻点同样是右键；双指捏合可缩放。"),
        Tip(symbol: "rectangle.portrait.and.arrow.right",
            title: "边缘银色标签 = 控制",
            detail: "轻点查看状态，再点展开刷新、输入模式与断开。三指轻点也能唤出。")
    ]

    var onFinish: (() -> Void)?

    private var index = 0
    private let card = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let pageLabel = UILabel()
    private let skipButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.55)
        isHidden = true
        alpha = 0
        accessibilityViewIsModal = true
        build()
        render()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func presentIfNeeded() {
        guard !Self.hasCompleted, isHidden else { return }
        index = 0
        render()
        isHidden = false
        superview?.bringSubviewToFront(self)
        HDMotion.fade(0.25) { self.alpha = 1 }
        UIAccessibility.post(notification: .screenChanged, argument: card)
    }

    func dismissWithoutCompleting() {
        guard !isHidden else { return }
        alpha = 0
        isHidden = true
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        HDMotion.fade(0.2, { self.alpha = 0 }) { _ in
            if self.alpha == 0 { self.isHidden = true }
        }
        onFinish?()
    }

    private func build() {
        card.backgroundColor = HDTheme.surfaceSolid
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = HDTheme.hairlineWidth
        card.layer.borderColor = HDTheme.silverHi.withAlphaComponent(0.3).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        iconView.tintColor = HDTheme.silverHi
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 30, weight: .light)
        iconView.contentMode = .scaleAspectFit

        titleLabel.font = HDFont.text(20, .semibold)
        titleLabel.textColor = HDTheme.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.font = HDFont.text(15)
        detailLabel.textColor = HDTheme.textSecondary
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        pageLabel.font = HDFont.digits(12, .medium)
        pageLabel.textColor = HDTheme.textTertiary
        pageLabel.textAlignment = .center

        skipButton.setTitle("跳过", for: .normal)
        skipButton.titleLabel?.font = HDFont.text(15, .medium)
        skipButton.tintColor = HDTheme.textSecondary
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)

        var nextConfig = UIButton.Configuration.plain()
        nextConfig.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 22, bottom: 9, trailing: 22)
        nextConfig.baseForegroundColor = HDTheme.textPrimary
        nextConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var out = attrs
            out.font = HDFont.text(15, .semibold)
            return out
        }
        nextButton.configuration = nextConfig
        nextButton.backgroundColor = HDTheme.surfaceRaised
        nextButton.layer.cornerRadius = 18
        nextButton.layer.cornerCurve = .continuous
        nextButton.layer.borderWidth = HDTheme.hairlineWidth
        nextButton.layer.borderColor = HDTheme.silverHi.withAlphaComponent(0.45).cgColor
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        let buttons = UIStackView(arrangedSubviews: [skipButton, UIView(), pageLabel, UIView(), nextButton])
        buttons.axis = .horizontal
        buttons.alignment = .center
        buttons.distribution = .equalCentering

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, detailLabel, buttons])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.setCustomSpacing(26, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 420),
            iconView.heightAnchor.constraint(equalToConstant: 40),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 26),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -26)
        ])
    }

    private func render() {
        let tip = tips[index]
        iconView.image = UIImage(systemName: tip.symbol)
        titleLabel.text = tip.title
        detailLabel.text = tip.detail
        pageLabel.text = "\(index + 1) / \(tips.count)"
        nextButton.configuration?.title = index == tips.count - 1 ? "开始使用" : "下一条"
        card.accessibilityLabel = "\(tip.title)。\(tip.detail)"
    }

    @objc private func skipTapped() {
        finish()
    }

    @objc private func nextTapped() {
        if index < tips.count - 1 {
            index += 1
            UIView.transition(with: card, duration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, options: .transitionCrossDissolve) {
                self.render()
            }
            UIAccessibility.post(notification: .layoutChanged, argument: titleLabel)
        } else {
            finish()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        finish()
        return true
    }
}
