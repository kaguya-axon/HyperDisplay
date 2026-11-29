import UIKit

// MARK: - Design Tokens (pure OLED black + silver, mirrors the R1-A icon)

enum HDTheme {
    static let void = UIColor.black
    static let surface = UIColor(hex: 0x0A0B0D, alpha: 0.88)
    static let surfaceSolid = UIColor(hex: 0x0A0B0D)
    static let surfaceRaised = UIColor(hex: 0x1C1D21)
    static let hairline = UIColor(white: 1, alpha: 0.12)

    static let textPrimary = UIColor(hex: 0xF2F3F5)
    static let textSecondary = UIColor(white: 1, alpha: 0.60)
    static let textTertiary = UIColor(white: 1, alpha: 0.36)

    static let silverHi = UIColor(hex: 0xE4E7EB)
    static let silverLo = UIColor(hex: 0xA7ADB6)

    static let ledLive = UIColor(hex: 0x3BD98A)
    static let ledStandby = UIColor(hex: 0x9DB4D6)
    static let ledAttention = UIColor(hex: 0xF5B040)
    static let ledFault = UIColor(hex: 0xF0565C)

    static let hairlineWidth: CGFloat = 0.5
}

enum HDFont {
    static func text(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func digits(_ size: CGFloat, _ weight: UIFont.Weight = .semibold) -> UIFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

enum HDStatus {
    case live
    case standby
    case attention
    case fault

    var color: UIColor {
        switch self {
        case .live: return HDTheme.ledLive
        case .standby: return HDTheme.ledStandby
        case .attention: return HDTheme.ledAttention
        case .fault: return HDTheme.ledFault
        }
    }
}

enum HDMotion {
    /// Light-damped 0.22s spring for capsule / drawer; collapses to a short fade with Reduce Motion.
    static func spring(_ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: animations, completion: completion)
        } else {
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction],
                animations: animations,
                completion: completion
            )
        }
    }

    static func fade(_ duration: TimeInterval, _ animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        UIView.animate(
            withDuration: UIAccessibility.isReduceMotionEnabled ? min(duration, 0.15) : duration,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
            animations: animations,
            completion: completion
        )
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
}

// MARK: - Status LED

/// 6–8pt status dot with a soft same-color glow. Breathing is an explicit, removable layer animation.
final class StatusLEDView: UIView {
    private static let breathKey = "hd.breath"

    var status: HDStatus = .standby {
        didSet { applyColor() }
    }

    private(set) var isBreathing = false

    init(size: CGFloat = 8) {
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = size / 2
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 3.5
        layer.shadowOffset = .zero
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
        isAccessibilityElement = false
        applyColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setBreathing(_ breathing: Bool) {
        let shouldBreathe = breathing && !UIAccessibility.isReduceMotionEnabled
        guard shouldBreathe != isBreathing else { return }
        isBreathing = shouldBreathe
        if shouldBreathe {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.45
            pulse.duration = 1.2
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.isRemovedOnCompletion = false
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: Self.breathKey)
        } else {
            layer.removeAnimation(forKey: Self.breathKey)
        }
    }

    private func applyColor() {
        backgroundColor = status.color
        layer.shadowColor = status.color.cgColor
    }
}

// MARK: - Surfaces

extension UIView {
    /// Solid micro-translucent chrome: no UIVisualEffectView over the 120 Hz video layer.
    func applyHDChrome(cornerRadius: CGFloat) {
        backgroundColor = HDTheme.surface
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = HDTheme.hairlineWidth
        layer.borderColor = HDTheme.silverHi.withAlphaComponent(0.35).cgColor
    }
}

/// Container that lets touches fall through to views underneath except on its interactive subviews.
class PassthroughView: UIView {
    /// When set, taps on the container itself are captured and reported (e.g. dismiss drawer on outside tap).
    var onBackgroundTap: (() -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self {
            return onBackgroundTap == nil ? nil : self
        }
        return hit
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let onBackgroundTap {
            onBackgroundTap()
        } else {
            super.touchesEnded(touches, with: event)
        }
    }
}

// MARK: - Toast

/// Brief top hint (input mode switch, Pencil ready…). Solid chrome, static once shown.
final class HintToastView: UIView {
    private let label = UILabel()
    private var hideWorkItem: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyHDChrome(cornerRadius: 15)
        isUserInteractionEnabled = false
        alpha = 0
        label.font = HDFont.text(13, .medium)
        label.textColor = HDTheme.textPrimary
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 30)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ text: String, duration: TimeInterval = 1.5) {
        label.text = text
        superview?.setNeedsLayout()
        superview?.layoutIfNeeded()
        UIAccessibility.post(notification: .announcement, argument: text)
        hideWorkItem?.cancel()
        isHidden = false
        HDMotion.fade(0.18) { self.alpha = 1 }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            HDMotion.fade(0.25, { self.alpha = 0 }) { _ in
                if self.alpha == 0 { self.isHidden = true }
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
}
