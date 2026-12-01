import AppKit
import ColorSync
import Observation

private final class DisplayStoreCallback: @unchecked Sendable {
    weak var store: ExternalDisplayStore?
    init(_ store: ExternalDisplayStore) { self.store = store }
}

@MainActor @Observable
final class ExternalDisplayStore {
    private(set) var displays: [ExternalDisplaySnapshot] = []
    private(set) var referenceDisplayID: CGDirectDisplayID?
    private(set) var pendingChange: PendingDisplayChange?
    private(set) var studio: StudioSession?
    private(set) var fontSmoothing = ExternalDisplayHiDPIEngine.font()
    private(set) var lastError: String?
    var requestedLane: ExternalDisplayID?

    var hasPendingConfiguration: Bool { trial != nil || deferredRestore != nil }
    private let virtual: () -> UInt32?
    private let modeEngine = ExternalDisplayHiDPIEngine()
    @ObservationIgnored private lazy var color = ExternalDisplayColorEngine(validate: validate)
    private struct Trial {
        let id: ExternalDisplayID
        let original: DisplayModeChoice
        var candidate: DisplayModeChoice
        var hdr: Bool?
        var binding: ExternalDisplayColorEngine.Binding?
        var permanent = false
    }
    @ObservationIgnored private var trial: Trial?
    @ObservationIgnored private var errors = [ExternalDisplayID: String]()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var observers = [(NotificationCenter, NSObjectProtocol)]()
    @ObservationIgnored private var context: UnsafeMutableRawPointer?
    @ObservationIgnored private var deferredRestore: Trial?
    @ObservationIgnored private var restoreAttemptID: UInt32?
    @ObservationIgnored private var sampler: DisplayRateSampler?

    init(activeVirtualDisplayID: @escaping () -> UInt32? = { nil }) {
        virtual = activeVirtualDisplayID
        let ptr = Unmanaged.passRetained(DisplayStoreCallback(self)).toOpaque()
        context = ptr
        CGDisplayRegisterReconfigurationCallback(Self.callback, ptr)
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void)
        {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { action() }
            }
            observers.append((center, token))
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { [weak self] in
            self?.handleAppTermination()
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { [weak self] in
            self?.scheduleRefresh()
        }
        observe(.default, NSWindow.didChangeScreenProfileNotification) { [weak self] in self?.scheduleRefresh() }
        observe(
            DistributedNotificationCenter.default(),
            Notification.Name(kColorSyncDisplayDeviceProfilesNotification.takeUnretainedValue() as String)
        ) { [weak self] in self?.scheduleRefresh() }
        refresh()
    }
    deinit {
        if let context {
            CGDisplayRemoveReconfigurationCallback(Self.callback, context)
            Unmanaged<DisplayStoreCallback>.fromOpaque(context).release()
        }
        for (center, token) in observers { center.removeObserver(token) }
    }
    private nonisolated static let callback: CGDisplayReconfigurationCallBack = { _, flags, ptr in
        guard !flags.contains(.beginConfigurationFlag), let ptr else { return }
        let box = Unmanaged<DisplayStoreCallback>.fromOpaque(ptr).takeUnretainedValue()
        Task { @MainActor in box.store?.scheduleRefresh() }
    }
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                self?.refresh()
            } catch {}
        }
    }
    private func validate(_ id: ExternalDisplayID) throws {
        guard ExternalDisplayInspector.targets(excluding: virtual()).contains(where: { $0.0 == id }),
            CGDisplayIsInMirrorSet(id.cgID) == 0
        else { throw DisplayFailure("目标显示器已断开、更换或正在镜像") }
    }
    private func reference(excluding target: UInt32?) -> UInt32? {
        let screens = ExternalDisplayInspector.screens().map(\.0)
        return screens.first { CGDisplayIsBuiltin($0) != 0 }
            ?? ExternalDisplayInspector.targets(excluding: virtual()).map { $0.0.cgID }.filter { $0 != target }
            .sorted { CGDisplayIsMain($0) > CGDisplayIsMain($1) }.first
    }
    private func refresh() {
        let targets = ExternalDisplayInspector.targets(excluding: virtual())
        color.updateConnections(Set(targets.map { $0.0 }))
        if let saved = deferredRestore {
            if let id = targets.first(where: { $0.0.uuid == saved.id.uuid })?.0, CGDisplayIsInMirrorSet(id.cgID) == 0 {
                if restoreAttemptID != id.cgID {
                    restoreAttemptID = id.cgID
                    do {
                        try restore(saved, on: id)
                        deferredRestore = nil
                    } catch { record(error, id) }
                }
            } else {
                restoreAttemptID = nil
            }
        }
        displays = targets.compactMap { id, name in
            do { try color.recoverInterruptedEdit(id) } catch { record(error, id) }
            guard let catalog = ExternalDisplayInspector.catalog(id.cgID) else { return nil }
            let current = catalog.current.summary
            var tiers = ExternalDisplayInspector.tiers(catalog.modes, native: catalog.native, current: current)
            for i in tiers.indices {
                if case .declared(let hz) = tiers[i].maxHz,
                    let m = catalog.modes.first(where: {
                        $0.summary.logicalSize == tiers[i].logicalSize && $0.summary.path == tiers[i].path
                            && $0.summary.refreshHz == hz
                    }),
                    let measured = UserDefaults.standard.object(forKey: rateKey(id, m)) as? Int
                {
                    tiers[i].maxHz = .measured(measured)
                }
            }
            let hz = Set(
                catalog.modes.filter {
                    $0.summary.logicalSize == current.logicalSize && $0.summary.pixelSize == current.pixelSize
                }.map { $0.summary.refreshHz }
            ).filter { $0 > 0 }.sorted(by: >)
            let signal = ExternalDisplayInspector.signal(id, current: current)
            let (gamut, nits) = ExternalDisplayInspector.panel(id.cgID)
            let mm = CGDisplayScreenSize(id.cgID)
            let ppi = mm.width > 0 ? catalog.native.width * 25.4 / mm.width : 0
            let panel = PanelInfo(
                physicalSizeMM: mm, ppi: ppi, peakNits: nits, srgbCoverage: gamut?.coverage(of: .srgb),
                p3Coverage: gamut?.coverage(of: .p3))
            let (state, overWide) = color.state(id, hdr: signal.hdrActive, panel: gamut)
            var diagnoses = [Diagnosis]()
            if signal.hdrActive == true { diagnoses.append(.hdrActive) }
            if overWide { diagnoses.append(.bt2020OverWideICC) }
            if signal.range == .limited || (signal.encoding != .unknown && signal.encoding != .rgb) {
                diagnoses.append(.limitedSignal(signal.encoding, signal.range))
            }
            diagnoses.append(current.isHiDPI ? .hiDPIActive(current.path) : .notHiDPI(ppi: ppi))
            if state.isFactory {
                diagnoses.append(.factoryColor(wideGamut: (gamut?.area ?? 0) > PanelGamut.srgb.area * 1.1))
            } else if let preset = state.preset {
                diagnoses.append(.calibrated(preset))
            }
            return ExternalDisplaySnapshot(
                id: id, name: name, current: current, tiers: tiers, refreshRates: hz, color: state,
                signal: signal, panel: panel, diagnoses: diagnoses, isMirrored: CGDisplayIsInMirrorSet(id.cgID) != 0,
                lastError: errors[id])
        }
        if let s = studio,
            !targets.contains(where: { $0.0 == s.target })
                || !ExternalDisplayInspector.screens().contains(where: { $0.0 == s.reference })
        {
            closeStudio()
        }
        referenceDisplayID = reference(excluding: studio?.target.cgID ?? displays.first?.id.cgID)
        if let trial, !targets.contains(where: { $0.0 == trial.id }) { revertPendingChange() }
    }
    func snapshot(_ id: ExternalDisplayID) -> ExternalDisplaySnapshot? { displays.first { $0.id == id } }
    private func record(_ error: Error, _ id: ExternalDisplayID) {
        errors[id] = error.localizedDescription
        lastError = error.localizedDescription
    }
    private func run(_ id: ExternalDisplayID, _ work: () throws -> Void) {
        guard trial == nil, deferredRestore == nil else { return }
        do {
            try validate(id)
            try work()
            errors[id] = nil
            lastError = nil
        } catch { record(error, id) }
        refresh()
    }
    private func begin(
        _ id: ExternalDisplayID, kind: PendingDisplayChange.Kind,
        select: ([DisplayModeChoice], CGSize, ModeSummary) throws -> DisplayModeChoice
    ) {
        guard trial == nil, deferredRestore == nil else { return }
        do {
            try validate(id)
            try color.endCompare(id)
            try color.cancelPreview(id)
            guard let before = ExternalDisplayInspector.catalog(id.cgID) else { throw DisplayFailure("无法读取当前模式") }
            trial = Trial(id: id, original: before.current, candidate: before.current)
            if kind == .optimize {
                let backup = try color.capture(id)
                trial?.binding = backup
                let hdr = PrivateDisplayBridge.hdr(id.cgID).enabled
                trial?.hdr = hdr
                try color.beginTemporary(id, original: backup, hdr: hdr)
            }
            if trial?.hdr == true { try color.setHDRModeEnabled(false, on: id) }
            modeEngine.arm { [weak self] in self?.revertPendingChange() }
            guard let c = ExternalDisplayInspector.catalog(id.cgID) else { throw DisplayFailure("显示模式列表暂不可用") }
            var fallbackReason: String?
            var target = try select(c.modes, c.native, c.current.summary)
            do { try modeEngine.switchMode(target, on: id, scope: .forAppOnly, validate: validate) } catch {
                guard target.summary.path == .skyLightNative else { throw error }
                try modeEngine.switchMode(c.current, on: id, scope: .forAppOnly, validate: validate)
                let quartz = c.modes.filter { $0.quartz != nil && $0.summary.isHiDPI }
                guard
                    let fallback = (try? select(quartz, c.native, c.current.summary))
                        ?? (try? tier(.largeText, nil, quartz, c.native, c.current.summary))
                else { throw error }
                fallbackReason = "系统未确认隐藏 HiDPI 模式，已切换为公开 HiDPI。"
                target = fallback
                try modeEngine.switchMode(target, on: id, scope: .forAppOnly, validate: validate)
            }
            trial?.candidate = target
            if kind == .optimize { try color.commit(.macMatch, .neutral, id) }
            guard let end = modeEngine.deadline, end > .now else { throw DisplayFailure("显示配置耗时过长，已取消试用") }
            let remaining = ContinuousClock.now.duration(to: end).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            errors[id] = nil
            lastError = nil
            pendingChange = .init(
                displayID: id, kind: kind, from: before.current.summary, to: target.summary,
                deadline: Date().addingTimeInterval(seconds), fallbackReason: fallbackReason)
            measure(id, target)
        } catch {
            if trial != nil { rollback() }
            if deferredRestore == nil { record(error, id) }
        }
        refresh()
    }
    private func tier(
        _ kind: ClarityTier.Kind, _ variant: CGSize?, _ modes: [DisplayModeChoice], _ native: CGSize,
        _ current: ModeSummary
    ) throws -> DisplayModeChoice {
        let tiers = ExternalDisplayInspector.tiers(modes, native: native, current: current)
        guard let tier = tiers.first(where: { $0.id == kind }), tier.isAvailable,
            let result = modes.filter({
                $0.summary.logicalSize == (variant ?? tier.logicalSize) && $0.summary.isHiDPI == tier.isHiDPI
                    && tier.variants.contains($0.summary.logicalSize)
            }).max(by: { $0.summary.refreshHz < $1.summary.refreshHz })
        else {
            throw DisplayFailure("此档位当前不可用")
        }
        return result
    }
    func oneTapOptimize(_ id: ExternalDisplayID) {
        begin(id, kind: .optimize) { modes, native, current in
            let tiers = ExternalDisplayInspector.tiers(modes, native: native, current: current)
            guard
                let best = tiers.first(where: { $0.isRecommended })
                    ?? tiers.first(where: { $0.isAvailable && $0.isHiDPI })
            else { throw DisplayFailure("此屏没有可用的 HiDPI 模式") }
            return try self.tier(best.id, nil, modes, native, current)
        }
    }
    func applyClarityTier(_ tier: ClarityTier.Kind, variant: CGSize?, on id: ExternalDisplayID) {
        begin(id, kind: .clarity) { try self.tier(tier, variant, $0, $1, $2) }
    }
    func setRefreshRate(_ hz: Int, on id: ExternalDisplayID) {
        begin(id, kind: .refreshRate) { modes, _, current in
            guard
                let result = modes.first(where: {
                    $0.summary.logicalSize == current.logicalSize && $0.summary.pixelSize == current.pixelSize
                        && $0.summary.refreshHz == hz
                })
            else {
                throw DisplayFailure("此尺寸没有请求的刷新率")
            }
            return result
        }
    }
    private func restore(_ t: Trial, on id: ExternalDisplayID) throws {
        try validate(id)
        var failures = [String]()
        // When restoring HDR back ON, unbind custom SDR ICC *before* setHDR(true);
        // macOS WindowServer refuses HDR10 while a custom SDR ICC is bound.
        let restoreColorBeforeHDR = (t.hdr == true)
        if restoreColorBeforeHDR, let b = t.binding {
            do { try color.restore(b, id) } catch { failures.append(error.localizedDescription) }
        }
        if t.hdr == false {
            do { try color.setHDRModeEnabled(false, on: id) } catch { failures.append(error.localizedDescription) }
        }
        do {
            guard let c = ExternalDisplayInspector.catalog(id.cgID),
                let original = (c.modes + [c.current]).first(where: {
                    $0.number == t.original.number && $0.summary == t.original.summary
                }) ?? c.modes.first(where: { $0.summary == t.original.summary })
            else { throw DisplayFailure("原显示模式已不可用") }
            try modeEngine.switchMode(
                original, on: id, scope: t.permanent ? .permanently : .forAppOnly, validate: validate)
        } catch { failures.append(error.localizedDescription) }
        if t.hdr == true {
            do { try color.setHDRModeEnabled(true, on: id) } catch { failures.append(error.localizedDescription) }
        }
        if !restoreColorBeforeHDR, let b = t.binding {
            do { try color.restore(b, id) } catch { failures.append(error.localizedDescription) }
        }
        if !failures.isEmpty { throw DisplayFailure(failures.joined(separator: "，")) }
        if t.binding != nil { try color.finishTemporary(id) }
    }
    private func rollback() {
        modeEngine.disarm()
        guard let t = trial else { return }
        trial = nil
        pendingChange = nil
        do { try restore(t, on: t.id) } catch {
            deferredRestore = t
            restoreAttemptID = t.id.cgID
            record(error, t.id)
        }
    }
    func revertPendingChange() {
        if trial == nil { restoreAttemptID = nil }
        rollback()
        refresh()
    }
    func confirmPendingChange() {
        guard let t = trial else { return }
        guard let deadline = modeEngine.deadline, ContinuousClock.now < deadline else {
            revertPendingChange()
            return
        }
        do {
            guard CGDisplayCopyDisplayMode(t.id.cgID)?.ioDisplayModeID == t.candidate.number else {
                throw DisplayFailure("显示模式在确认前发生变化")
            }
            trial?.permanent = true
            try modeEngine.switchMode(t.candidate, on: t.id, scope: .permanently, validate: validate)
            if t.binding != nil { try color.finishTemporary(t.id) }
            modeEngine.disarm()
            trial = nil
            pendingChange = nil
        } catch {
            record(error, t.id)
            rollback()
        }
        refresh()
    }
    func setFontSmoothing(_ level: FontSmoothingLevel?) {
        if !ExternalDisplayHiDPIEngine.font(level) { lastError = "字体平滑偏好未能保存" }
        fontSmoothing = ExternalDisplayHiDPIEngine.font()
    }
    func setHDRModeEnabled(_ enabled: Bool, on id: ExternalDisplayID) {
        run(id) {
            try color.endCompare(id)
            try color.cancelPreview(id)
            _ = try color.capture(id)
            if enabled { try color.prepareForHDR(id) }
            try color.setHDRModeEnabled(enabled, on: id)
        }
    }
    func applyColorPreset(_ preset: ColorPreset, on id: ExternalDisplayID) {
        run(id) {
            try color.endCompare(id)
            try color.commit(preset, .neutral, id)
        }
    }
    func beginCompareOriginal(on id: ExternalDisplayID) { run(id) { try color.beginCompare(id) } }
    func endCompareOriginal(on id: ExternalDisplayID) { run(id) { try color.endCompare(id) } }
    func previewColorAdjustment(_ adj: ColorAdjustment, on id: ExternalDisplayID) {
        guard trial == nil, deferredRestore == nil, snapshot(id)?.color.isComparingOriginal == false else { return }
        do {
            try color.preview(adj, id) { [weak self] error in
                if let error { self?.record(error, id) }
                self?.scheduleRefresh()
            }
        } catch {
            record(error, id)
            scheduleRefresh()
        }
    }
    func commitColorAdjustment(_ adj: ColorAdjustment, on id: ExternalDisplayID) {
        run(id) {
            try color.endCompare(id)
            try color.commit(snapshot(id)?.color.preset ?? .macMatch, adj, id)
        }
    }
    @discardableResult func resetColorToFactory(on id: ExternalDisplayID) -> UndoToken {
        let token = UndoToken(id: UUID())
        run(id) { try color.reset(id, token: token) }
        return token
    }
    func undo(_ token: UndoToken) {
        guard trial == nil, deferredRestore == nil else { return }
        do { try color.undo(token) } catch { lastError = error.localizedDescription }
        refresh()
    }
    func openStudio(target id: ExternalDisplayID) {
        guard snapshot(id) != nil, let ref = reference(excluding: id.cgID) else { return }
        closeStudio()
        studio = StudioSession(target: id, reference: ref)
        referenceDisplayID = ref
    }
    func closeStudio() {
        if let s = studio {
            do {
                try color.endCompare(s.target)
                try color.cancelPreview(s.target)
            } catch { record(error, s.target) }
        }
        studio = nil
    }
    func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
    func handleAppTermination() {
        sampler?.stop()
        sampler = nil
        rollback()
        do { try color.cleanTemporary() } catch { lastError = error.localizedDescription }
    }
    private func rateKey(_ id: ExternalDisplayID, _ mode: DisplayModeChoice) -> String {
        "displayHz.\(id.uuid).\(mode.number).\(Int(mode.summary.pixelSize.width)).\(mode.summary.refreshHz)"
    }
    private func measure(_ id: ExternalDisplayID, _ m: DisplayModeChoice) {
        sampler?.stop()
        guard let screen = ExternalDisplayInspector.screens().first(where: { $0.0 == id.cgID })?.1 else { return }
        sampler = DisplayRateSampler(screen: screen, hz: m.summary.refreshHz) { [weak self] hz in
            guard let self, ExternalDisplayInspector.uuid(id.cgID) == id.uuid,
                CGDisplayCopyDisplayMode(id.cgID)?.ioDisplayModeID == m.number
            else { return }
            UserDefaults.standard.set(hz, forKey: self.rateKey(id, m))
            self.scheduleRefresh()
        }
    }
}

@MainActor private final class DisplayRateSampler: NSObject {
    private var link: CADisplayLink?
    private var start: Double?
    private var last: Double?
    private var intervals = [Double]()
    private let completion: (Int) -> Void
    init(screen: NSScreen, hz: Int, completion: @escaping (Int) -> Void) {
        self.completion = completion
        super.init()
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        if hz > 0 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: Float(hz), preferred: Float(hz))
        }
        self.link = link
        link.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if let last, now > last { intervals.append(now - last) }
        last = now
        if start == nil { start = now }
        if now - (start ?? now) >= 1 {
            stop()
            let sorted = intervals.sorted()
            if sorted.count >= 5 { completion(Int((1 / sorted[sorted.count / 2]).rounded())) }
        }
    }
    func stop() {
        link?.invalidate()
        link = nil
    }
}
