import UIKit

/// Thin assembler: permanent video layer + touch overlay + standby page + zero-blur stream controls.
///
/// Red lines kept here:
/// - `videoView` is a permanent singleton `AVSampleBufferDisplayLayer` host, never wrapped / rebuilt.
/// - `server.onConfigReceived` resets the decoder synchronously on the USB read queue *before*
///   subsequent frames are enqueued, then requests a keyframe; UI updates hop to main afterwards.
/// - Nothing above the 120 Hz video uses `UIVisualEffectView` or runs a persistent animation.
final class DisplayViewController: UIViewController {
    private let videoView = VideoDisplayView()
    private let touchOverlay = TouchOverlayView()
    private let server = USBServer()
    private let health = StreamHealthMonitor()

    private let standbyView = StandbyView()
    private let controls = StreamControlsView()
    private let coachMarks = CoachMarksView()
    private let gestureGuide = GestureGuideView()

    private var displayLink: CADisplayLink?
    private var isDisplayLinkHighRate = false
    private var statsTimer: Timer?
    private let statsLock = NSLock()
    private var receivedFrames = 0
    private var receivedBytes = 0

    private var currentConfig: StreamConfig?
    private var serverPhase: USBServer.ServerPhase = .idle
    private var isConnected = false
    private var sessionHasVideo = false
    private var userPaused = false
    private var hadConnection = false
    private var hasAnnouncedPencil = false
    private var isStreamingUI = false

    private let modelIdentifier = DisplayViewController.readModelIdentifier()
    private lazy var marketingName = DeviceProfile.marketingName(modelIdentifier: modelIdentifier)

    private static let degradedMessage = "画面暂停或异常 · 轻点刷新"

    // MARK: System chrome

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    /// While streaming, the first edge swipe only reveals the system indicator instead of
    /// backgrounding the app (which would kill the stream).
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        isStreamingUI ? .all : []
    }

    /// The hello always reports landscape pixels, so the live picture is locked to landscape.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        isStreamingUI ? .landscape : .all
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HDTheme.void
        // Keep the app alive & foreground so plug-and-play reconnect works.
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true

        installViews()
        wireTouchOverlay()
        wireChrome()
        wireHealth()
        setupDisplayLink()
        setupServer()
        startStatsTimer()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleBatteryStateChanged), name: UIDevice.batteryStateDidChangeNotification, object: nil)

        updatePresentation()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateCapabilityText()
    }

    deinit {
        displayLink?.invalidate()
        statsTimer?.invalidate()
        server.stop()
    }

    // MARK: Assembly

    private func installViews() {
        // Order matters: video → touch → standby → controls → one-time / modal layers.
        for subview in [videoView, touchOverlay, standbyView, controls, coachMarks, gestureGuide] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.topAnchor.constraint(equalTo: view.topAnchor),
                subview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                subview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }
        controls.setDevice(title: marketingName)
        gestureGuide.setFooter("诊断信息 · USB 端口 \(WireConstants.usbPort) · \(modelIdentifier)")
    }

    private func wireTouchOverlay() {
        touchOverlay.onTouchInput = { [weak self] input in
            self?.server.sendTouch(input)
        }
        touchOverlay.onToggleHUD = { [weak self] in
            self?.controls.toggleFromGesture()
        }
        touchOverlay.onInputModeChanged = { [weak self] mode in
            guard let self else { return }
            self.controls.setInputMode(mode)
            self.controls.toast.show("输入模式：\(mode.displayTitle)")
        }
        touchOverlay.onPencilDetected = { [weak self] in
            guard let self, self.isStreamingUI, !self.hasAnnouncedPencil else { return }
            self.hasAnnouncedPencil = true
            self.controls.toast.show("Apple Pencil 已就绪")
        }
        videoView.onRequestKeyframe = { [weak self] in
            self?.server.requestKeyframe()
        }
        videoView.onDecodeError = { [weak self] message in
            DispatchQueue.main.async {
                self?.health.recordDecodeError(message)
            }
        }
    }

    private func wireChrome() {
        standbyView.onResume = { [weak self] in self?.resumeConnection() }
        standbyView.onShowGestureGuide = { [weak self] in self?.gestureGuide.present() }

        controls.onRefresh = { [weak self] in self?.refreshPicture() }
        controls.onCycleInputMode = { [weak self] in
            guard let self else { return }
            self.touchOverlay.inputMode = self.touchOverlay.inputMode.next
        }
        controls.onShowGuide = { [weak self] in self?.gestureGuide.present() }
        controls.onDisconnect = { [weak self] in self?.disconnectByUser() }
        controls.setInputMode(touchOverlay.inputMode)
    }

    private func wireHealth() {
        health.onStateChanged = { [weak self] state in
            self?.handleHealth(state)
        }
    }

    // MARK: Display link (60 Hz in standby, 120 Hz once a Mac connects)

    private func setupDisplayLink() {
        let link = CADisplayLink(target: self, selector: #selector(onDisplayTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        isDisplayLinkHighRate = false
    }

    private func setDisplayLinkHighRate(_ high: Bool) {
        guard let link = displayLink, high != isDisplayLinkHighRate else { return }
        isDisplayLinkHighRate = high
        link.preferredFrameRateRange = high
            ? CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    }

    @objc private func onDisplayTick() {}

    // MARK: Server

    private func setupServer() {
        server.onPhaseChanged = { [weak self] phase in
            DispatchQueue.main.async {
                self?.handleServerPhase(phase)
            }
        }

        server.onConfigReceived = { [weak self] cfg in
            guard let self else { return }
            // RED LINE: synchronous decoder reset on the read queue before later frames are queued.
            self.videoView.reset(sync: true)
            self.server.requestKeyframe()
            DispatchQueue.main.async {
                self.handleConfig(cfg)
            }
        }

        server.onVideoFrameReceived = { [weak self] header, payload in
            guard let self else { return }
            self.videoView.enqueueVideoFrame(header: header, payload: payload)
            self.statsLock.lock()
            self.receivedFrames += 1
            self.receivedBytes += payload.count
            self.statsLock.unlock()
        }

        server.start()
    }

    private func handleServerPhase(_ phase: USBServer.ServerPhase) {
        serverPhase = phase
        switch phase {
        case .connected:
            userPaused = false
            isConnected = true
            sessionHasVideo = false
            hadConnection = true
            health.setConnected(true)
            touchOverlay.resetSessionInputState()
        case .disconnected, .idle:
            if isConnected {
                endSession()
            }
        case .listening, .bindFailed:
            break
        }
        updatePresentation()
    }

    private func handleConfig(_ cfg: StreamConfig) {
        currentConfig = cfg
        touchOverlay.updateVideoAspect(pixelWidth: cfg.pixelWidth, pixelHeight: cfg.pixelHeight)
        controls.setCodec(cfg.codecMode.shortLabel)
        health.recordStreamReset()
    }

    private func endSession() {
        isConnected = false
        sessionHasVideo = false
        currentConfig = nil
        health.setConnected(false)
        videoView.reset()
        videoView.alpha = 1
        touchOverlay.resetSessionInputState()
        controls.setDegraded(nil)
    }

    // MARK: Stream health (stall / decode error self-healing UI)

    private func handleHealth(_ state: StreamHealthMonitor.StreamHealthState) {
        switch state {
        case .live:
            let isFirstFrame = isConnected && !sessionHasVideo
            if isConnected {
                sessionHasVideo = true
            }
            setVideoDimmed(false)
            controls.setDegraded(nil)
            updatePresentation()
            if isFirstFrame {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self, self.isStreamingUI else { return }
                    self.coachMarks.presentIfNeeded()
                }
            }
        case .stalled, .error:
            // Covers f == 0 ticks and decode errors: keep the last frame but signal it is stale.
            if sessionHasVideo {
                setVideoDimmed(true)
                controls.setDegraded(Self.degradedMessage)
            }
            updatePresentation()
        case .awaitingFirstFrame, .idle:
            updatePresentation()
        }
    }

    private func setVideoDimmed(_ dimmed: Bool) {
        let target: CGFloat = dimmed ? 0.6 : 1.0
        guard abs(videoView.alpha - target) > 0.01 else { return }
        HDMotion.fade(0.3) { self.videoView.alpha = target }
    }

    private func startStatsTimer() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.statsTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }

    private func statsTick() {
        statsLock.lock()
        let frames = receivedFrames
        let bytes = receivedBytes
        receivedFrames = 0
        receivedBytes = 0
        statsLock.unlock()

        health.recordTick(frames: frames, bytes: bytes)
        if isStreamingUI {
            controls.updateStats(fps: frames, mbps: Double(bytes) * 8.0 / 1_000_000.0)
        }
    }

    // MARK: User intents

    private func refreshPicture() {
        videoView.reset(sync: false)
        server.requestKeyframe()
        health.recordStreamReset()
    }

    /// "断开": stop listening so the Mac's 1s auto-reconnect cannot immediately re-attach.
    private func disconnectByUser() {
        userPaused = true
        server.stop()
        if isConnected {
            endSession()
        }
        updatePresentation()
    }

    private func resumeConnection() {
        userPaused = false
        server.start()
        updatePresentation()
    }

    @objc private func handleWillEnterForeground() {
        videoView.reset()
        server.requestKeyframe()
        if isConnected {
            health.recordStreamReset()
        }
    }

    @objc private func handleBatteryStateChanged() {
        updatePresentation()
    }

    // MARK: Presentation

    private func updatePresentation() {
        let streaming = isConnected && sessionHasVideo

        standbyView.update(standbyModel())
        // Hidden standby = isHidden + timers/animations stopped (no idle work behind the stream).
        standbyView.setActive(!streaming)
        controls.setStreaming(streaming)
        if !streaming {
            coachMarks.dismissWithoutCompleting()
            setVideoDimmed(false)
        }
        setDisplayLinkHighRate(isConnected)

        if streaming != isStreamingUI {
            isStreamingUI = streaming
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            setNeedsUpdateOfSupportedInterfaceOrientations()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }

    private func standbyModel() -> StandbyView.Model {
        var model = StandbyView.Model()
        let battery = UIDevice.current.batteryState
        model.cablePowered = (battery == .charging || battery == .full)

        if userPaused {
            model.link = .paused
        } else if case .bindFailed(let code) = serverPhase {
            model.link = .failed(code)
        } else if isConnected {
            model.link = .connected
        } else if hadConnection {
            model.link = .disconnected
        } else {
            model.link = .waiting
        }

        if isConnected && !sessionHasVideo {
            switch health.state {
            case .stalled:
                model.videoHint = "Mac 尚未输出画面（可能已暂停或休眠）"
            case .error:
                model.videoHint = "画面解码异常 · 正在请求关键帧"
            default:
                model.videoHint = nil
            }
        }
        return model
    }

    private func updateCapabilityText() {
        guard let screen = hostScreen() else {
            standbyView.setCapabilityText("\(marketingName) · 120 Hz")
            return
        }
        let native = screen.nativeBounds
        let w = Int(max(native.width, native.height).rounded())
        let h = Int(min(native.width, native.height).rounded())
        standbyView.setCapabilityText("\(marketingName) · \(w) × \(h) · \(screen.maximumFramesPerSecond) Hz")
    }

    /// Replaces deprecated `UIScreen.main`: the hosting window scene's screen, then any connected scene.
    private func hostScreen() -> UIScreen? {
        if let screen = view.window?.windowScene?.screen {
            return screen
        }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .screen
    }

    private static func readModelIdentifier() -> String {
        var sysInfo = utsname()
        uname(&sysInfo)
        return withUnsafePointer(to: &sysInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }
}
