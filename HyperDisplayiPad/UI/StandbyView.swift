import UIKit

/// Pure-black OLED standby page: silver line-art topology, three-step progress, minimal capability line.
/// When hidden it is fully inert: `isHidden = true`, burn-in timers invalidated, breathing removed.
final class StandbyView: UIView {
    enum Link: Equatable {
        case waiting
        case connected
        case disconnected
        case paused
        case failed(Int32)
    }

    struct Model: Equatable {
        var link: Link = .waiting
        var cablePowered: Bool = false
        /// Step ③ detail while the tunnel is up but no frame has arrived yet.
        var videoHint: String? = nil
    }

    var onResume: (() -> Void)?
    var onShowGestureGuide: (() -> Void)?

    private(set) var model = Model()
    private(set) var isActive = false

    private let content = UIView()
    private let art = StandbyTopologyArt()
    private let titleLabel = UILabel()
    private let steps = [StandbyStepView(index: 1), StandbyStepView(index: 2), StandbyStepView(index: 3)]
    private let resumeButton = UIButton(type: .system)
    private let capabilityLabel = UILabel()
    private let guideButton = UIButton(type: .system)

    private var shiftTimer: Timer?
    private var dimTimer: Timer?
    private static let shiftInterval: TimeInterval = 60
    private static let dimDelay: TimeInterval = 180
    private static let dimmedAlpha: CGFloat = 0.3

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = HDTheme.void
        isHidden = true
        buildHierarchy()
        apply(model)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        shiftTimer?.invalidate()
        dimTimer?.invalidate()
    }

    // MARK: Public

    func setCapabilityText(_ text: String) {
        capabilityLabel.text = text
    }

    func update(_ newModel: Model) {
        let linkChanged = newModel.link != model.link
        guard newModel != model else { return }
        model = newModel
        apply(newModel)
        if linkChanged && isActive {
            wake()
        }
    }

    /// Hiding is immediate and stops every timer / animation so nothing idles behind the stream.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            isHidden = false
            content.alpha = 1
            content.transform = .identity
            apply(model)
            startBurnInProtection()
        } else {
            isHidden = true
            stopBurnInProtection()
            steps.forEach { $0.stopAnimations() }
            content.layer.removeAllAnimations()
        }
    }

    // MARK: Layout

    private func buildHierarchy() {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        titleLabel.text = "HyperDisplay"
        titleLabel.font = HDFont.text(30, .semibold)
        titleLabel.textColor = HDTheme.silverHi
        titleLabel.accessibilityTraits = .header

        let stepsRow = UIStackView(arrangedSubviews: steps)
        stepsRow.axis = .horizontal
        stepsRow.alignment = .top
        stepsRow.distribution = .fillEqually
        stepsRow.spacing = 28
        stepsRow.translatesAutoresizingMaskIntoConstraints = false

        var resumeConfig = UIButton.Configuration.plain()
        resumeConfig.title = "已暂停连接 · 轻点重新开启"
        resumeConfig.image = UIImage(systemName: "power")
        resumeConfig.imagePadding = 8
        resumeConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
        resumeConfig.baseForegroundColor = HDTheme.textPrimary
        resumeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var out = attrs
            out.font = HDFont.text(16, .semibold)
            return out
        }
        resumeButton.configuration = resumeConfig
        resumeButton.backgroundColor = HDTheme.surfaceSolid
        resumeButton.layer.cornerRadius = 22
        resumeButton.layer.cornerCurve = .continuous
        resumeButton.layer.borderWidth = HDTheme.hairlineWidth
        resumeButton.layer.borderColor = HDTheme.silverHi.withAlphaComponent(0.45).cgColor
        resumeButton.addTarget(self, action: #selector(resumeTapped), for: .touchUpInside)

        capabilityLabel.font = HDFont.digits(13, .regular)
        capabilityLabel.textColor = HDTheme.textTertiary
        capabilityLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [art, titleLabel, stepsRow, resumeButton, capabilityLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 22
        stack.setCustomSpacing(30, after: art)
        stack.setCustomSpacing(36, after: titleLabel)
        stack.setCustomSpacing(30, after: stepsRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        var guideConfig = UIButton.Configuration.plain()
        guideConfig.title = "手势指南 ›"
        guideConfig.baseForegroundColor = HDTheme.textSecondary
        guideConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        guideConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var out = attrs
            out.font = HDFont.text(14, .medium)
            return out
        }
        guideButton.configuration = guideConfig
        guideButton.translatesAutoresizingMaskIntoConstraints = false
        guideButton.addTarget(self, action: #selector(guideTapped), for: .touchUpInside)
        content.addSubview(guideButton)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),

            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor, constant: -12),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -32),

            art.widthAnchor.constraint(equalToConstant: StandbyTopologyArt.size.width),
            art.heightAnchor.constraint(equalToConstant: StandbyTopologyArt.size.height),
            stepsRow.widthAnchor.constraint(lessThanOrEqualToConstant: 760),

            guideButton.trailingAnchor.constraint(equalTo: content.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            guideButton.bottomAnchor.constraint(equalTo: content.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        let preferredStepsWidth = stepsRow.widthAnchor.constraint(equalToConstant: 720)
        preferredStepsWidth.priority = .defaultHigh
        preferredStepsWidth.isActive = true

        let wakeTap = UITapGestureRecognizer(target: self, action: #selector(userTouched))
        wakeTap.cancelsTouchesInView = false
        addGestureRecognizer(wakeTap)
    }

    // MARK: Model → views

    private func apply(_ model: Model) {
        let connected = model.link == .connected
        let cableDone = model.cablePowered || connected

        // ① Cable
        if cableDone {
            steps[0].configure(
                state: .done,
                title: "线缆已连接",
                detail: connected ? "USB 通道已建立" : "检测到线缆供电"
            )
        } else {
            steps[0].configure(state: .active(.standby), title: "连接 USB-C 线", detail: "用数据线连接 iPad 与 Mac")
        }

        // ② Mac app
        switch model.link {
        case .waiting:
            steps[1].configure(
                state: cableDone ? .active(.standby) : .pending,
                title: "打开 Mac 上的 HyperDisplay",
                detail: "打开后会自动连接，无需其他操作"
            )
        case .connected:
            steps[1].configure(state: .done, title: "已连接 Mac", detail: "握手完成")
        case .disconnected:
            steps[1].configure(
                state: .alert(.attention),
                title: "连接已断开",
                detail: "与 Mac 的连接已断开，插好线会自动重连"
            )
        case .paused:
            steps[1].configure(state: .alert(.standby), title: "已暂停连接", detail: "Mac 不会自动重连，直到你重新开启")
        case .failed(let code):
            steps[1].configure(
                state: .alert(.fault),
                title: "无法开启连接",
                detail: "USB 监听启动失败（错误 \(code)），请重新打开 App"
            )
        }

        // ③ Streaming
        if connected {
            steps[2].configure(
                state: .active(.standby),
                title: "开始投屏",
                detail: model.videoHint ?? "正在等待 Mac 输出画面…"
            )
        } else {
            steps[2].configure(state: .pending, title: "开始投屏", detail: "连接后自动显示 Mac 画面")
        }

        resumeButton.isHidden = model.link != .paused
        art.setLinkState(ipadSideSolid: cableDone, macSideSolid: connected)

        if !isActive {
            steps.forEach { $0.stopAnimations() }
        }
    }

    // MARK: OLED burn-in protection

    private func startBurnInProtection() {
        stopBurnInProtection()
        let shift = Timer(timeInterval: Self.shiftInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.shiftContent() }
        }
        RunLoop.main.add(shift, forMode: .common)
        shiftTimer = shift
        scheduleDim()
    }

    private func stopBurnInProtection() {
        shiftTimer?.invalidate()
        shiftTimer = nil
        dimTimer?.invalidate()
        dimTimer = nil
    }

    private func scheduleDim() {
        dimTimer?.invalidate()
        dimTimer = nil
        guard model.link != .connected else { return }
        let timer = Timer(timeInterval: Self.dimDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.model.link != .connected else { return }
                HDMotion.fade(2.0) { self.content.alpha = Self.dimmedAlpha }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dimTimer = timer
    }

    private func shiftContent() {
        guard isActive else { return }
        let dx = CGFloat.random(in: -4...4)
        let dy = CGFloat.random(in: -4...4)
        HDMotion.fade(1.6) {
            self.content.transform = CGAffineTransform(translationX: dx, y: dy)
        }
    }

    private func wake() {
        if content.alpha < 1 {
            HDMotion.fade(0.35) { self.content.alpha = 1 }
        }
        scheduleDim()
    }

    @objc private func userTouched() {
        guard isActive else { return }
        wake()
    }

    @objc private func resumeTapped() {
        onResume?()
    }

    @objc private func guideTapped() {
        onShowGestureGuide?()
    }
}

// MARK: - Step

final class StandbyStepView: UIView {
    enum State: Equatable {
        case pending
        case active(HDStatus)
        case alert(HDStatus)
        case done
    }

    private let index: Int
    private let indicator = UIView()
    private let numberLabel = UILabel()
    private let checkView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let led = StatusLEDView(size: 8)
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private var state: State = .pending

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func build() {
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.layer.cornerRadius = 10
        indicator.layer.borderWidth = 1

        numberLabel.text = "\(index)"
        numberLabel.font = HDFont.digits(11, .semibold)
        numberLabel.textAlignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        indicator.addSubview(numberLabel)

        checkView.tintColor = HDTheme.silverHi
        checkView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        checkView.translatesAutoresizingMaskIntoConstraints = false
        indicator.addSubview(checkView)
        indicator.addSubview(led)

        titleLabel.font = HDFont.text(16, .semibold)
        titleLabel.textColor = HDTheme.textPrimary
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2

        detailLabel.font = HDFont.text(13)
        detailLabel.textColor = HDTheme.textSecondary
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 3

        let stack = UIStackView(arrangedSubviews: [indicator, titleLabel, detailLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(12, after: indicator)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: 20),
            indicator.heightAnchor.constraint(equalToConstant: 20),
            numberLabel.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            numberLabel.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
            checkView.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            checkView.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),
            led.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
            led.centerYAnchor.constraint(equalTo: indicator.centerYAnchor),

            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        isAccessibilityElement = true
    }

    func configure(state newState: State, title: String, detail: String) {
        state = newState
        titleLabel.text = title
        detailLabel.text = detail

        switch newState {
        case .done:
            checkView.isHidden = false
            numberLabel.isHidden = true
            led.isHidden = true
            led.setBreathing(false)
            indicator.layer.borderColor = UIColor.clear.cgColor
            titleLabel.textColor = HDTheme.textSecondary
            detailLabel.textColor = HDTheme.textTertiary
        case .active(let status):
            checkView.isHidden = true
            numberLabel.isHidden = true
            led.isHidden = false
            led.status = status
            led.setBreathing(true)
            indicator.layer.borderColor = HDTheme.hairline.cgColor
            titleLabel.textColor = HDTheme.textPrimary
            detailLabel.textColor = HDTheme.textSecondary
        case .alert(let status):
            checkView.isHidden = true
            numberLabel.isHidden = true
            led.isHidden = false
            led.status = status
            led.setBreathing(false)
            indicator.layer.borderColor = status.color.withAlphaComponent(0.35).cgColor
            titleLabel.textColor = status == .standby ? HDTheme.textPrimary : status.color
            detailLabel.textColor = HDTheme.textSecondary
        case .pending:
            checkView.isHidden = true
            numberLabel.isHidden = false
            led.isHidden = true
            led.setBreathing(false)
            numberLabel.textColor = HDTheme.textTertiary
            indicator.layer.borderColor = HDTheme.hairline.cgColor
            titleLabel.textColor = HDTheme.textTertiary
            detailLabel.textColor = HDTheme.textTertiary
        }

        let stateText: String
        switch newState {
        case .done: stateText = "已完成"
        case .active: stateText = "进行中"
        case .alert: stateText = "需要注意"
        case .pending: stateText = "未开始"
        }
        accessibilityLabel = "第 \(index) 步，\(title)，\(stateText)。\(detail)"
    }

    func stopAnimations() {
        led.setBreathing(false)
    }
}

// MARK: - Line art

/// Silver line-art Mac + iPad (R1-A icon language). Cable halves turn solid as each link is confirmed.
final class StandbyTopologyArt: UIView {
    static let size = CGSize(width: 300, height: 112)

    private let outlineGradient = CAGradientLayer()
    private let outlineMask = CAShapeLayer()
    private let macSideCable = CAShapeLayer()
    private let ipadSideCable = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = false

        outlineGradient.colors = [HDTheme.silverHi.cgColor, HDTheme.silverLo.cgColor]
        outlineGradient.startPoint = CGPoint(x: 0, y: 0)
        outlineGradient.endPoint = CGPoint(x: 1, y: 1)
        outlineMask.fillColor = UIColor.clear.cgColor
        outlineMask.strokeColor = UIColor.white.cgColor
        outlineMask.lineWidth = 1.5
        outlineMask.lineJoin = .round
        outlineMask.lineCap = .round
        outlineGradient.mask = outlineMask
        layer.addSublayer(outlineGradient)

        for cable in [macSideCable, ipadSideCable] {
            cable.fillColor = UIColor.clear.cgColor
            cable.lineWidth = 1.5
            cable.lineCap = .round
            layer.addSublayer(cable)
        }
        setLinkState(ipadSideSolid: false, macSideSolid: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        outlineGradient.frame = bounds
        outlineMask.frame = bounds

        let outline = UIBezierPath()
        // Mac: display lid + base.
        let lid = CGRect(x: 6, y: 6, width: 150, height: 92)
        outline.append(UIBezierPath(roundedRect: lid, cornerRadius: 7))
        outline.append(UIBezierPath(roundedRect: lid.insetBy(dx: 6, dy: 6), cornerRadius: 3))
        let base = UIBezierPath()
        base.move(to: CGPoint(x: -4 + 6, y: 102))
        base.addLine(to: CGPoint(x: 166 - 4, y: 102))
        base.addLine(to: CGPoint(x: 158, y: 106))
        base.addLine(to: CGPoint(x: 4 + 6, y: 106))
        base.close()
        outline.append(base)

        // iPad (landscape).
        let pad = CGRect(x: 202, y: 26, width: 94, height: 68)
        outline.append(UIBezierPath(roundedRect: pad, cornerRadius: 9))
        outline.append(UIBezierPath(roundedRect: pad.insetBy(dx: 5, dy: 5), cornerRadius: 5))
        outlineMask.path = outline.cgPath

        let midX: CGFloat = 182
        let y: CGFloat = 60
        let macPath = UIBezierPath()
        macPath.move(to: CGPoint(x: 162, y: y))
        macPath.addLine(to: CGPoint(x: midX, y: y))
        macSideCable.path = macPath.cgPath

        let padPath = UIBezierPath()
        padPath.move(to: CGPoint(x: midX, y: y))
        padPath.addLine(to: CGPoint(x: 202, y: y))
        ipadSideCable.path = padPath.cgPath
    }

    func setLinkState(ipadSideSolid: Bool, macSideSolid: Bool) {
        style(ipadSideCable, solid: ipadSideSolid)
        style(macSideCable, solid: macSideSolid)
    }

    private func style(_ cable: CAShapeLayer, solid: Bool) {
        cable.strokeColor = (solid ? HDTheme.silverHi : HDTheme.textTertiary).cgColor
        cable.lineDashPattern = solid ? nil : [2, 4]
    }
}
