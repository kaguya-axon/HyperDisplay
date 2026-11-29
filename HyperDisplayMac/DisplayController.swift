import Foundation
import Combine
import CoreGraphics
import ApplicationServices
import AppKit

@MainActor
final class DisplayController: ObservableObject {
    static let preferredSceneDefaultsKey = "com.hyperdisplay.mac.preferredScene"

    @Published var connectionStatus: String = "等待通过 USB-C 连接 iPad Pro..."
    @Published var isStreaming: Bool = false
    @Published var connectedHello: ClientHello?
    @Published var usbDeviceCount: Int = 0

    // User-configurable parameters
    @Published var preferredCodecMode: CodecProfileMode = .hevc10
    @Published var autoMatchDeviceCodec: Bool = true
    @Published var prioritizeSpeed: Bool = true
    @Published var targetFPS: Int = 120
    @Published var bitrateMbps: Int = 200
    @Published var scaleMultiplier: Double = 1.0

    // Mirrored state machine properties (written only behind pipelineGeneration / lifecycle guards)
    @Published private(set) var isTunnelOpen: Bool = false
    @Published private(set) var isMacDisplayAsleep: Bool = false
    @Published private(set) var recoveryStartedAt: Date? = nil
    @Published private(set) var lastFailure: String? = nil
    @Published private(set) var userPaused: Bool = false
    @Published private(set) var activeScene: StreamScene? = .auto
    @Published private(set) var pendingScene: StreamScene? = nil
    @Published private(set) var codecFallbackNotice: String? = nil
    @Published private(set) var activeVirtualDisplayID: CGDirectDisplayID? = nil

    // Active pipeline labels & permissions
    @Published var activeCodecLabel: String = "-"
    @Published var activeResolutionLabel: String = "-"
    @Published var screenRecordingGranted: Bool = false
    @Published var accessibilityGranted: Bool = false

    // Decoupled @Observable stores for high-frequency telemetry and real CGDisplay topology
    let telemetry = TelemetryStore()
    let topology = DisplayTopologyMonitor()

    // Compatibility computed getters backed by TelemetryStore (used by LocalAPI & transitional views)
    var actualFPS: Double { telemetry.snapshot.actualFPS }
    var actualMbps: Double { telemetry.snapshot.actualMbps }
    var avgEncodeMs: Double { telemetry.snapshot.avgEncodeMs }
    var p50EncodeMs: Double { telemetry.snapshot.p50EncodeMs }
    var p95EncodeMs: Double { telemetry.snapshot.p95EncodeMs }
    var usbRttMs: Double { telemetry.snapshot.usbRttMs }
    var droppedFrames: UInt64 { telemetry.snapshot.droppedFrames }
    var fpsHistory: [Double] { telemetry.fpsHistory }
    var encodeHistory: [Double] { telemetry.encodeHistory }
    var logs: [String] { telemetry.logs.map(\.formattedLine) }

    private final class StatsAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var intervalFrames: Int = 0
        private var intervalBytes: Int = 0
        private var intervalEncodeSamples: [Double] = []
        private var latestDropped: UInt64 = 0
        private var latestUsbRttMs: Double = 0

        func recordFrame(bytes: Int, encodeMs: Double, dropped: UInt64) {
            lock.lock()
            intervalFrames += 1
            intervalBytes += bytes
            intervalEncodeSamples.append(encodeMs)
            latestDropped = dropped
            lock.unlock()
        }

        func recordRTT(_ rttMs: Double) {
            lock.lock()
            latestUsbRttMs = rttMs
            lock.unlock()
        }

        func reset(resetRTT: Bool) {
            lock.lock()
            intervalFrames = 0
            intervalBytes = 0
            intervalEncodeSamples.removeAll(keepingCapacity: true)
            latestDropped = 0
            if resetRTT {
                latestUsbRttMs = 0
            }
            lock.unlock()
        }

        func drainInterval() -> (frames: Int, bytes: Int, samples: [Double], dropped: UInt64, rttMs: Double) {
            lock.lock()
            let result = (intervalFrames, intervalBytes, intervalEncodeSamples, latestDropped, latestUsbRttMs)
            intervalFrames = 0
            intervalBytes = 0
            intervalEncodeSamples.removeAll(keepingCapacity: true)
            lock.unlock()
            return result
        }
    }

    private final class ControlSocketBox: @unchecked Sendable {
        private let lock = NSLock()
        private var fd: Int32 = -1

        func set(_ newFD: Int32) {
            lock.lock()
            let previous = fd
            fd = newFD
            lock.unlock()
            if previous >= 0 && previous != newFD {
                Darwin.close(previous)
            }
        }

        func matches(_ candidate: Int32) -> Bool {
            lock.lock()
            let equal = (fd == candidate)
            lock.unlock()
            return equal
        }

        func closeIfOpen() {
            lock.lock()
            let current = fd
            fd = -1
            lock.unlock()
            if current >= 0 {
                Darwin.close(current)
            }
        }
    }

    private let usbClient = USBMuxClient()
    private let displayManager = VirtualDisplayManager()
    private let captureEngine = ScreenCaptureEngine()
    private nonisolated(unsafe) let encoder = VideoEncoder()
    private nonisolated(unsafe) let inputInjector = InputInjector()

    private var frameSeq: UInt32 = 0
    private nonisolated let stats = StatsAccumulator()

    private var statsTimer: Timer?
    private var pingTimer: Timer?
    private nonisolated let controlSocket = ControlSocketBox()
    private let controlQueue = DispatchQueue(label: "com.axonter.hyperdisplay.localcontrol")

    // Pipeline lifecycle, generation & programmatic SwiftUI .onChange suppression
    private var isServiceStarted: Bool = false
    private var pipelineTask: Task<Void, Never>?
    private var pipelineGeneration: UInt64 = 0
    private var recoveryTask: Task<Void, Never>?
    private var sceneDebounceTask: Task<Void, Never>?
    private var connectedUSBSerial: String = ""
    private var isScreenAsleep: Bool = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var programmaticUpdateDepth: Int = 0
    private var programmaticResetWorkItem: DispatchWorkItem?
    private(set) var isApplyingDeviceDefaults: Bool = false

    init() {
        restorePersistedScene()
        refreshPermissions()
        wireCallbacks()
        setupWorkspaceObservers()
        setupAppObservers()
    }

    deinit {
        let workspaceNC = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceNC.removeObserver(observer)
        }
        let defaultNC = NotificationCenter.default
        for observer in appObservers {
            defaultNC.removeObserver(observer)
        }
    }

    func startService() {
        refreshPermissions()
        guard !isServiceStarted else { return }
        isServiceStarted = true
        usbClient.start()
        startTimers()
        startLocalControlServer()
        topology.refresh()
        appendLog("HyperDisplay Mac 服务已启动 (USB: \(WireConstants.usbPort), LocalAPI: 127.0.0.1:\(WireConstants.localControlPort))")
    }

    func stopService() {
        isServiceStarted = false
        cancelPendingSceneSelection()
        statsTimer?.invalidate()
        statsTimer = nil
        pingTimer?.invalidate()
        pingTimer = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryStartedAt = nil
        isTunnelOpen = false
        controlSocket.closeIfOpen()
        pipelineGeneration &+= 1
        let previousTask = pipelineTask
        previousTask?.cancel()
        pipelineTask = Task { @MainActor [weak self] in
            await previousTask?.value
            await self?.teardownPipeline()
        }
        usbClient.stop()
    }

    /// Synchronous teardown for NSApplicationDelegate.applicationWillTerminate so no orphan
    /// CGVirtualDisplay remains registered when the app quits.
    func stopServiceSynchronouslyForTermination() {
        isServiceStarted = false
        cancelPendingSceneSelection()
        statsTimer?.invalidate()
        statsTimer = nil
        pingTimer?.invalidate()
        pingTimer = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryStartedAt = nil
        isTunnelOpen = false
        controlSocket.closeIfOpen()
        pipelineGeneration &+= 1
        pipelineTask?.cancel()
        pipelineTask = nil
        isStreaming = false
        usbClient.stop()
        encoder.invalidate()
        displayManager.destroyDisplay()
        activeVirtualDisplayID = nil
        topology.setVirtualDisplayID(0)
        inputInjector.setDisplayID(0)
        telemetry.resetLiveMetrics()
    }

    func refreshPermissions() {
        let screenOK = CGPreflightScreenCaptureAccess()
        let axOK = AXIsProcessTrusted()
        if screenRecordingGranted != screenOK {
            screenRecordingGranted = screenOK
        }
        if accessibilityGranted != axOK {
            accessibilityGranted = axOK
        }
    }

    func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func applySettingsAndRestartStream() {
        guard !userPaused, let hello = connectedHello else { return }
        schedulePipelineStart(for: hello, preserveRecoveryState: false)
    }

    /// Reconfigures capture pixel format & VideoToolbox encoder WITHOUT destroying CGVirtualDisplay,
    /// so windows on the iPad screen stay put during live codec/speed/bitrate switches.
    func reconfigureEncoderInPlace(reason: String? = nil) {
        guard !userPaused else { return }
        guard isStreaming, let hello = connectedHello, displayManager.displayID != 0 else {
            applySettingsAndRestartStream()
            return
        }
        recoveryTask?.cancel()
        recoveryTask = nil
        pipelineGeneration &+= 1
        let gen = pipelineGeneration
        let previousTask = pipelineTask
        previousTask?.cancel()
        pipelineTask = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self, !Task.isCancelled, gen == self.pipelineGeneration else { return }
            await self.performReconfigureEncoderInPlace(for: hello, generation: gen, reason: reason)
        }
    }

    private func performReconfigureEncoderInPlace(for hello: ClientHello, generation gen: UInt64, reason: String?) async {
        guard !userPaused, connectedHello != nil, displayManager.displayID != 0 else { return }
        let dispID = displayManager.displayID
        let targetW = displayManager.currentPixelWidth
        let targetH = displayManager.currentPixelHeight
        await captureEngine.stop()
        guard !Task.isCancelled, gen == self.pipelineGeneration else { return }

        let safePreferred = deviceProfile.clamp(preferredCodecMode)
        let chosenMode = encoder.configure(
            width: targetW,
            height: targetH,
            fps: targetFPS,
            bitrateMbps: bitrateMbps,
            preferredMode: safePreferred,
            prioritizeSpeed: prioritizeSpeed
        )
        let config = StreamConfig(
            pixelWidth: targetW,
            pixelHeight: targetH,
            targetFPS: targetFPS,
            bitrateMbps: bitrateMbps,
            codecMode: chosenMode
        )
        if let cfgData = try? JSONEncoder().encode(config) {
            usbClient.enqueueControlPacket(type: .config, payload: cfgData)
        }
        usbClient.resetDroppedCount()
        resetStatsCounters(resetRTT: false)

        do {
            try await captureEngine.start(
                displayID: dispID,
                pixelWidth: targetW,
                pixelHeight: targetH,
                fps: targetFPS,
                codecMode: chosenMode
            )
            guard !Task.isCancelled, gen == self.pipelineGeneration else {
                await captureEngine.stop()
                return
            }
            isStreaming = true
            recoveryStartedAt = nil
            lastFailure = nil
            activeCodecLabel = chosenMode.shortLabel
            activeResolutionLabel = "\(targetW) × \(targetH) @ \(targetFPS)Hz"
            connectionStatus = "已连接 \(hello.chipLabel) — USB 有线输出中"
            encoder.requestKeyframe()
            if let reason {
                appendLog("已自动重建截屏流 (\(reason))")
            }
        } catch {
            guard !Task.isCancelled, gen == self.pipelineGeneration else { return }
            let message = "热切换编码器失败: \(error.localizedDescription)"
            appendLog(message)
            if reason != nil, let currentHello = self.connectedHello, !self.userPaused, isDisplayCurrentlyAwake() {
                schedulePipelineStart(for: currentHello, preserveRecoveryState: true)
            } else {
                isStreaming = false
                recoveryStartedAt = nil
                lastFailure = message
                connectionStatus = message
            }
        }
    }

    func updateLiveBitrate(_ mbps: Int) {
        let clamped = max(60, min(1000, mbps))
        bitrateMbps = clamped
        encoder.updateBitrate(clamped)
    }

    func applyPreset(codec: CodecProfileMode, bitrate: Int, fps: Int, speed: Bool) {
        let profile = deviceProfile
        let safeCodec = profile.clamp(codec)
        let safeFPS = min(fps, profile.maxRefreshRate >= 120 ? 120 : 60)
        let safeBitrate = max(60, min(1000, bitrate))
        let fpsChanged = (targetFPS != safeFPS)

        if safeCodec != codec {
            codecFallbackNotice = "\(profile.marketingName) 不支持 \(codec.shortLabel)，已自动使用 \(safeCodec.shortLabel)"
            appendLog("设备能力闸门：\(codecFallbackNotice!)")
        } else {
            codecFallbackNotice = nil
        }

        performProgrammaticSettingUpdate {
            autoMatchDeviceCodec = false
            activeScene = nil
            preferredCodecMode = safeCodec
            bitrateMbps = safeBitrate
            targetFPS = safeFPS
            prioritizeSpeed = speed
        }
        if fpsChanged {
            applySettingsAndRestartStream()
        } else {
            reconfigureEncoderInPlace()
        }
    }

    // MARK: - Internal State Helpers for DisplayController+Intents

    func performProgrammaticSettingUpdate(_ updates: () -> Void) {
        programmaticResetWorkItem?.cancel()
        programmaticUpdateDepth += 1
        isApplyingDeviceDefaults = true
        updates()
        programmaticUpdateDepth -= 1
        if programmaticUpdateDepth == 0 {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.programmaticUpdateDepth == 0 else { return }
                self.isApplyingDeviceDefaults = false
            }
            programmaticResetWorkItem = item
            // Keep suppression active past the next SwiftUI layout / .onChange delivery pass.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: item)
        }
    }

    func setActiveSceneState(_ scene: StreamScene?) {
        activeScene = scene
    }

    func setPendingSceneState(_ scene: StreamScene?) {
        if pendingScene != scene {
            pendingScene = scene
        }
    }

    func cancelPendingSceneSelection() {
        sceneDebounceTask?.cancel()
        sceneDebounceTask = nil
        if pendingScene != nil {
            pendingScene = nil
        }
    }

    func scheduleDebouncedSceneSelection(_ scene: StreamScene, delayMs: Int = 250) {
        sceneDebounceTask?.cancel()
        pendingScene = scene
        sceneDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            self.sceneDebounceTask = nil
            self.pendingScene = nil
            self.selectScene(scene)
        }
    }

    func setCodecFallbackNoticeState(_ notice: String?) {
        codecFallbackNotice = notice
    }

    func clearFailureState() {
        lastFailure = nil
    }

    func performPausePipeline() {
        cancelPendingSceneSelection()
        userPaused = true
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryStartedAt = nil
        lastFailure = nil
        pipelineGeneration &+= 1
        let previousTask = pipelineTask
        previousTask?.cancel()
        pipelineTask = Task { @MainActor [weak self] in
            await previousTask?.value
            await self?.teardownPipeline()
        }
        if let hello = connectedHello {
            connectionStatus = "已暂停 \(hello.chipLabel) 推流"
        } else {
            connectionStatus = "已暂停推流"
        }
        appendLog("已手动暂停推流（保持 USB 通道待命）")
    }

    func performResumePipeline() {
        userPaused = false
        lastFailure = nil
        if let hello = connectedHello {
            appendLog("恢复推流: \(hello.chipLabel)")
            schedulePipelineStart(for: hello, preserveRecoveryState: false)
        }
    }

    func performReconnectRequest() {
        userPaused = false
        lastFailure = nil
        refreshPermissions()
        if let hello = connectedHello {
            appendLog("手动重新连接推流: \(hello.chipLabel)")
            schedulePipelineStart(for: hello, preserveRecoveryState: false)
        }
    }

    func appendLog(_ text: String) {
        telemetry.appendLog(text)
    }

    private func restorePersistedScene() {
        let savedRaw = UserDefaults.standard.string(forKey: Self.preferredSceneDefaultsKey)
        let scene = savedRaw.flatMap(StreamScene.init(rawValue:)) ?? .auto
        let rec = DeviceProfile.make(from: nil).recommended(for: scene)
        activeScene = scene
        autoMatchDeviceCodec = (scene == .auto)
        preferredCodecMode = rec.codec
        bitrateMbps = rec.bitrateMbps
        targetFPS = rec.fps
        prioritizeSpeed = rec.prioritizeSpeed
    }

    private func setupAppObservers() {
        let nc = NotificationCenter.default
        appObservers.append(
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPermissions()
                    self?.topology.refresh()
                }
            }
        )
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenAsleep = true
                    self?.isMacDisplayAsleep = true
                    self?.recoveryTask?.cancel()
                    self?.recoveryTask = nil
                    self?.recoveryStartedAt = nil
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenAsleep = true
                    self?.isMacDisplayAsleep = true
                    self?.recoveryTask?.cancel()
                    self?.recoveryTask = nil
                    self?.recoveryStartedAt = nil
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenAsleep = false
                    self.isMacDisplayAsleep = false
                    self.scheduleStreamRecovery(reason: "屏幕唤醒", checkHardwareSleepImmediately: false)
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenAsleep = false
                    self.isMacDisplayAsleep = false
                    self.scheduleStreamRecovery(reason: "系统唤醒", checkHardwareSleepImmediately: false)
                }
            }
        )
    }

    private func isDisplayCurrentlyAwake() -> Bool {
        return !isScreenAsleep && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }

    private func scheduleStreamRecovery(reason: String, checkHardwareSleepImmediately: Bool = true) {
        guard !userPaused, (isStreaming || recoveryStartedAt != nil), connectedHello != nil, displayManager.displayID != 0 else { return }
        if checkHardwareSleepImmediately && !isDisplayCurrentlyAwake() {
            isMacDisplayAsleep = true
            recoveryStartedAt = nil
            appendLog("屏幕休眠中，等待唤醒后恢复截屏流")
            return
        }
        if recoveryStartedAt == nil {
            recoveryStartedAt = Date()
        }
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            guard !self.userPaused, (self.isStreaming || self.recoveryStartedAt != nil),
                  self.connectedHello != nil, self.displayManager.displayID != 0 else {
                self.recoveryStartedAt = nil
                return
            }
            guard self.isDisplayCurrentlyAwake() else {
                self.isMacDisplayAsleep = true
                self.recoveryStartedAt = nil
                return
            }
            self.reconfigureEncoderInPlace(reason: reason)
        }
    }

    func schedulePipelineStart(for hello: ClientHello, preserveRecoveryState: Bool = false) {
        recoveryTask?.cancel()
        recoveryTask = nil
        if !preserveRecoveryState {
            recoveryStartedAt = nil
        }
        lastFailure = nil
        pipelineGeneration &+= 1
        let gen = pipelineGeneration
        let previousTask = pipelineTask
        previousTask?.cancel()
        pipelineTask = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self, !Task.isCancelled, gen == self.pipelineGeneration else { return }
            await self.startPipeline(for: hello, generation: gen, preserveRecoveryState: preserveRecoveryState)
        }
    }

    private func resetStatsCounters(resetRTT: Bool = false) {
        stats.reset(resetRTT: resetRTT)
    }

    private func destroyDisplayIfMatchingAndSync(_ dispID: CGDirectDisplayID) {
        displayManager.destroyDisplay(ifMatching: dispID)
        if displayManager.displayID == 0 {
            activeVirtualDisplayID = nil
            topology.setVirtualDisplayID(0)
        }
    }

    private func wireCallbacks() {
        usbClient.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }
        usbClient.onDevicesChanged = { [weak self] devs in
            Task { @MainActor in
                self?.usbDeviceCount = devs.count
                if self?.isStreaming == false {
                    self?.connectionStatus = devs.isEmpty
                        ? "未检测到 USB-C 连接的 iPad"
                        : "已检测到 \(devs.count) 台 USB 设备，请在 iPad 打开 HyperDisplay"
                }
            }
        }
        usbClient.onConnected = { [weak self] dev in
            Task { @MainActor in
                self?.connectedUSBSerial = dev.serialNumber
                self?.isTunnelOpen = true
                self?.lastFailure = nil
                self?.connectionStatus = "USB 隧道已打通 (#\(dev.deviceID))，等待 iPad 握手..."
            }
        }
        usbClient.onDisconnected = { [weak self] reason in
            Task { @MainActor in
                guard let self else { return }
                self.cancelPendingSceneSelection()
                self.isTunnelOpen = false
                self.connectionStatus = reason
                self.connectedHello = nil
                self.connectedUSBSerial = ""
                self.recoveryTask?.cancel()
                self.recoveryTask = nil
                self.recoveryStartedAt = nil
                self.lastFailure = nil
                self.codecFallbackNotice = nil
                self.pipelineGeneration &+= 1
                let previousTask = self.pipelineTask
                previousTask?.cancel()
                self.pipelineTask = Task { @MainActor [weak self] in
                    await previousTask?.value
                    await self?.teardownPipeline()
                }
            }
        }
        usbClient.onPacketReceived = { [weak self] header, payload in
            self?.handleIncomingPacket(header: header, payload: payload)
        }
        usbClient.onDroppedFrameNeedsKeyframe = { [weak self] in
            self?.encoder.requestKeyframe()
        }

        captureEngine.onFrame = { [weak self] pixelBuffer, captureTs in
            self?.encoder.encode(pixelBuffer: pixelBuffer, captureTimestampNs: captureTs)
        }
        captureEngine.onError = { [weak self] err in
            Task { @MainActor in self?.appendLog(err) }
        }
        captureEngine.onStreamStopped = { [weak self] reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog(reason)
                self.scheduleStreamRecovery(reason: "截屏流中断恢复", checkHardwareSleepImmediately: true)
            }
        }

        encoder.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog(msg) }
        }
        encoder.onEncodedFrame = { [weak self] payload, isKeyframe, captureTs, encodeMs in
            guard let self else { return }
            self.frameSeq &+= 1
            var flags: PacketFlags = []
            if isKeyframe { flags.insert(.keyframe) }
            if self.encoder.activeMode == .hevc42210 {
                flags.insert(.tenBit)
                flags.insert(.chroma422)
            } else if self.encoder.activeMode == .hevc10 {
                flags.insert(.tenBit)
            }
            let dropped = self.usbClient.enqueueVideoFrame(
                flags: flags,
                timestampNs: captureTs,
                payload: payload,
                sequence: self.frameSeq
            )
            self.stats.recordFrame(bytes: payload.count, encodeMs: encodeMs, dropped: dropped)
        }
    }

    private nonisolated func handleIncomingPacket(header: PacketHeader, payload: Data) {
        switch header.type {
        case .hello:
            if let hello = try? JSONDecoder().decode(ClientHello.self, from: payload) {
                Task { @MainActor in
                    self.handleClientHello(hello)
                }
            }
        case .touchInput:
            if let touch = TouchInputPacket.decode(payload) {
                inputInjector.handle(touch)
            }
        case .keyframeRequest:
            encoder.requestKeyframe()
        case .pong:
            let now = MonotonicClock.nowNs()
            if now >= header.timestampNs {
                let rtt = Double(now - header.timestampNs) / 1_000_000.0
                stats.recordRTT(rtt)
            }
        default:
            break
        }
    }

    private func handleClientHello(_ hello: ClientHello) {
        connectedHello = hello
        isTunnelOpen = true
        lastFailure = nil

        let profile = DeviceProfile.make(from: hello)
        var fallbackMessage: String?

        performProgrammaticSettingUpdate {
            if autoMatchDeviceCodec {
                let rec = profile.recommended(for: .auto)
                preferredCodecMode = rec.codec
                bitrateMbps = rec.bitrateMbps
                prioritizeSpeed = rec.prioritizeSpeed
                targetFPS = rec.fps
                activeScene = .auto
            } else if let scene = activeScene {
                let rec = profile.recommended(for: scene)
                preferredCodecMode = rec.codec
                bitrateMbps = rec.bitrateMbps
                prioritizeSpeed = rec.prioritizeSpeed
                targetFPS = rec.fps
            } else {
                let requestedCodec = preferredCodecMode
                if !profile.allows(requestedCodec) {
                    let clamped = profile.clamp(requestedCodec)
                    preferredCodecMode = clamped
                    fallbackMessage = "\(profile.marketingName) 不支持 \(requestedCodec.shortLabel)，已自动回落至 \(clamped.shortLabel)"
                }
                let maxHz = profile.maxRefreshRate >= 120 ? 120 : 60
                targetFPS = min(targetFPS, maxHz)
            }
        }

        codecFallbackNotice = fallbackMessage
        if let fallbackMessage {
            appendLog("设备能力闸门：\(fallbackMessage)")
        }

        appendLog("已握手: \(profile.marketingName) (\(hello.modelIdentifier)) \(hello.nativePixelWidth)x\(hello.nativePixelHeight) @ \(hello.maxRefreshRate)Hz")

        if userPaused {
            connectionStatus = "已连接 \(profile.marketingName)（已暂停推流）"
            appendLog("当前处于暂停状态，已记录设备信息，等待手动恢复推流")
            return
        }

        schedulePipelineStart(for: hello, preserveRecoveryState: false)
    }

    private func startPipeline(for hello: ClientHello, generation gen: UInt64, preserveRecoveryState: Bool) async {
        await teardownPipeline()
        guard !Task.isCancelled, gen == self.pipelineGeneration else { return }

        lastFailure = nil
        if !preserveRecoveryState {
            recoveryStartedAt = nil
        }

        refreshPermissions()
        guard screenRecordingGranted else {
            recoveryStartedAt = nil
            connectionStatus = "缺少「屏幕录制」权限，请先授权后点击重新连接"
            appendLog("缺少屏幕录制权限，无法启动 ScreenCaptureKit")
            return
        }

        let targetW = max(640, (hello.nativePixelWidth / 2) * 2)
        let targetH = max(480, (hello.nativePixelHeight / 2) * 2)
        let deviceIdentifier = connectedUSBSerial.isEmpty
            ? "\(hello.modelIdentifier)-\(targetW)x\(targetH)"
            : "\(hello.modelIdentifier)-\(connectedUSBSerial)"

        guard let dispID = displayManager.createDisplay(
            name: "HyperDisplay \(hello.chipLabel)",
            deviceIdentifier: deviceIdentifier,
            pixelWidth: targetW,
            pixelHeight: targetH,
            scaleFactor: scaleMultiplier,
            refreshRate: Double(targetFPS)
        ) else {
            recoveryStartedAt = nil
            lastFailure = "创建虚拟显示器失败"
            connectionStatus = "创建虚拟显示器失败"
            activeVirtualDisplayID = nil
            topology.setVirtualDisplayID(0)
            appendLog("CGVirtualDisplay 创建失败")
            return
        }

        activeVirtualDisplayID = dispID
        topology.setVirtualDisplayID(dispID)
        inputInjector.setDisplayID(dispID)
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled, gen == self.pipelineGeneration else {
            destroyDisplayIfMatchingAndSync(dispID)
            return
        }
        topology.refresh()

        let safePreferred = deviceProfile.clamp(preferredCodecMode)
        let chosenMode = encoder.configure(
            width: targetW,
            height: targetH,
            fps: targetFPS,
            bitrateMbps: bitrateMbps,
            preferredMode: safePreferred,
            prioritizeSpeed: prioritizeSpeed
        )

        let config = StreamConfig(
            pixelWidth: targetW,
            pixelHeight: targetH,
            targetFPS: targetFPS,
            bitrateMbps: bitrateMbps,
            codecMode: chosenMode
        )
        if let cfgData = try? JSONEncoder().encode(config) {
            usbClient.enqueueControlPacket(type: .config, payload: cfgData)
        }

        usbClient.resetDroppedCount()
        resetStatsCounters(resetRTT: false)

        do {
            try await captureEngine.start(
                displayID: dispID,
                pixelWidth: targetW,
                pixelHeight: targetH,
                fps: targetFPS,
                codecMode: chosenMode
            )
            guard !Task.isCancelled, gen == self.pipelineGeneration else {
                await captureEngine.stop()
                destroyDisplayIfMatchingAndSync(dispID)
                return
            }
            isStreaming = true
            recoveryStartedAt = nil
            lastFailure = nil
            activeCodecLabel = chosenMode.shortLabel
            activeResolutionLabel = "\(targetW) × \(targetH) @ \(targetFPS)Hz"
            connectionStatus = "已连接 \(hello.chipLabel) — USB 有线输出中"
            topology.refresh()
            encoder.requestKeyframe()
        } catch {
            guard !Task.isCancelled, gen == self.pipelineGeneration else {
                destroyDisplayIfMatchingAndSync(dispID)
                return
            }
            isStreaming = false
            recoveryStartedAt = nil
            let message = "截屏启动失败: \(error.localizedDescription)"
            lastFailure = message
            appendLog(message)
            connectionStatus = message
            destroyDisplayIfMatchingAndSync(dispID)
        }
    }

    private func teardownPipeline() async {
        isStreaming = false
        await captureEngine.stop()
        encoder.invalidate()
        displayManager.destroyDisplay()
        activeVirtualDisplayID = nil
        topology.setVirtualDisplayID(0)
        inputInjector.setDisplayID(0)
        resetStatsCounters(resetRTT: true)
        telemetry.resetLiveMetrics()
    }

    private func startTimers() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let drained = self.stats.drainInterval()

                var snap = TelemetryStore.Snapshot()
                snap.actualFPS = Double(drained.frames)
                snap.actualMbps = Double(drained.bytes) * 8.0 / 1_000_000.0
                if !drained.samples.isEmpty {
                    let sorted = drained.samples.sorted()
                    let avg = sorted.reduce(0, +) / Double(sorted.count)
                    let p50 = sorted[sorted.count / 2]
                    let p95Idx = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
                    snap.avgEncodeMs = avg
                    snap.p50EncodeMs = p50
                    snap.p95EncodeMs = sorted[p95Idx]
                }
                snap.usbRttMs = self.isStreaming ? drained.rttMs : 0
                snap.droppedFrames = drained.dropped

                self.telemetry.publish(snapshot: snap, isStreaming: self.isStreaming)
            }
        }

        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStreaming else { return }
                self.usbClient.enqueueControlPacket(type: .ping, payload: Data())
            }
        }
    }

    // Localhost-only telemetry & benchmark control server (127.0.0.1:24121)
    private func startLocalControlServer() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = WireConstants.localControlPort.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ok == 0, Darwin.listen(fd, 8) == 0 else {
                Darwin.close(fd)
                return
            }
            self.controlSocket.set(fd)

            while self.controlSocket.matches(fd) {
                var caddr = sockaddr_in()
                var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let cfd = withUnsafeMutablePointer(to: &caddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(fd, $0, &clen)
                    }
                }
                if cfd < 0 { break }
                self.handleControlClient(cfd)
                Darwin.close(cfd)
            }
        }
    }

    private nonisolated func handleControlClient(_ fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 1024)
        let n = Darwin.recv(fd, &buf, buf.count - 1, 0)
        guard n > 0 else { return }
        let cmd = String(decoding: buf.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

        let sema = DispatchSemaphore(value: 0)
        var responseStr = "{}\n"

        Task { @MainActor in
            if cmd.hasPrefix("SET ") {
                let tokens = cmd.dropFirst(4).split(separator: " ")
                var parsedPairs: [(String, String)] = []
                var forceCodec = false
                for tok in tokens {
                    let kv = tok.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let k = String(kv[0]), v = String(kv[1])
                    if k == "force" {
                        forceCodec = (v == "1" || v.lowercased() == "true")
                    } else {
                        parsedPairs.append((k, v))
                    }
                }

                var needReconfig = false
                let profile = self.deviceProfile
                self.performProgrammaticSettingUpdate {
                    for (k, v) in parsedPairs {
                        switch k {
                        case "codec":
                            if let requested = CodecProfileMode.fromCLIKey(v) {
                                let target = forceCodec ? requested : profile.clamp(requested)
                                if !forceCodec && target != requested {
                                    let notice = "\(profile.marketingName) 不支持 \(requested.shortLabel)，已自动回落至 \(target.shortLabel)"
                                    self.codecFallbackNotice = notice
                                    self.appendLog("LocalAPI 能力闸门：\(notice)（加 force=1 可强制覆盖）")
                                } else {
                                    self.codecFallbackNotice = nil
                                }
                                if target != self.preferredCodecMode {
                                    self.autoMatchDeviceCodec = false
                                    self.activeScene = nil
                                    self.preferredCodecMode = target
                                    needReconfig = true
                                }
                            }
                        case "speed":
                            let b = (v == "1" || v.lowercased() == "true")
                            if b != self.prioritizeSpeed {
                                self.activeScene = nil
                                self.prioritizeSpeed = b
                                needReconfig = true
                            }
                        case "bitrate":
                            if let mbps = Int(v), mbps >= 20, mbps <= 1000 {
                                self.activeScene = nil
                                self.bitrateMbps = mbps
                                if !needReconfig {
                                    self.encoder.updateBitrate(mbps)
                                }
                            }
                        case "resetdrop":
                            if v == "1" {
                                self.usbClient.resetDroppedCount()
                                self.resetStatsCounters(resetRTT: false)
                            }
                        default:
                            break
                        }
                    }
                }
                if needReconfig {
                    self.reconfigureEncoderInPlace()
                }
            }

            let snap = self.telemetry.snapshot
            let dict: [String: Any] = [
                "isStreaming": self.isStreaming,
                "actualFPS": snap.actualFPS,
                "actualMbps": snap.actualMbps,
                "encodeAvgMs": snap.avgEncodeMs,
                "encodeP50Ms": snap.p50EncodeMs,
                "encodeP95Ms": snap.p95EncodeMs,
                "usbRttMs": snap.usbRttMs,
                "droppedFrames": snap.droppedFrames,
                "codec": self.preferredCodecMode.cliKey,
                "activeCodec": self.activeCodecLabel,
                "bitrateMbps": self.bitrateMbps,
                "prioritizeSpeed": self.prioritizeSpeed,
                "targetFPS": self.targetFPS,
                "resolution": self.activeResolutionLabel
            ]
            if let data = try? JSONSerialization.data(withJSONObject: dict),
               let s = String(data: data, encoding: .utf8) {
                responseStr = s + "\n"
            }
            sema.signal()
        }

        _ = sema.wait(timeout: .now() + 2.0)
        if let data = responseStr.data(using: .utf8) {
            _ = SocketIO.sendAll(fd: fd, data: data)
        }
    }
}
