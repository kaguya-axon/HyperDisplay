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

    var hasPendingConfiguration: Bool {
        trial != nil
            || deferredRestores.values.contains {
                CGDisplayIsOnline($0.id.cgID) != 0 && ExternalDisplayInspector.uuid($0.id.cgID) == $0.id.uuid
            }
    }
    private let virtual: () -> UInt32?
    private let canvases = ExternalVirtualCanvasEngine()
    private let modeEngine = ExternalDisplayHiDPIEngine()
    @ObservationIgnored private lazy var color = ExternalDisplayColorEngine { [weak self] id in
        guard let self else { throw DisplayFailure("外接屏会话已结束") }
        try self.validate(id)
    }
    private struct Trial {
        let id: ExternalDisplayID
        let original: DisplayModeChoice
        var candidate: DisplayModeChoice
        var underlyingMode: DisplayModeChoice?
        var hdr: Bool?
        var binding: ExternalDisplayColorEngine.Binding?
        var permanent = false
    }
    @ObservationIgnored private var trial: Trial?
    @ObservationIgnored private var errors = [ExternalDisplayID: String]()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var observers = [(NotificationCenter, NSObjectProtocol)]()
    @ObservationIgnored private var context: UnsafeMutableRawPointer?
    @ObservationIgnored private var deferredRestores = [String: Trial]()
    @ObservationIgnored private var restoreAttempts = [String: UInt32]()
    @ObservationIgnored private var samplers = [ExternalDisplayID: DisplayRateSampler]()
    @ObservationIgnored private var awaitingScreen = [ExternalDisplayID: DisplayModeChoice]()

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
        guard
            ExternalDisplayInspector.targets(excluding: virtual(), ownedMirrors: canvases.mirrorSources).contains(
                where: { $0.0 == id }),
            CGDisplayIsInMirrorSet(id.cgID) == 0 || canvases.isMirroring(id)
        else { throw DisplayFailure("目标显示器已断开、更换或正在镜像") }
    }
    private func reference() -> UInt32? {
        ExternalDisplayInspector.screens().first { CGDisplayIsBuiltin($0.0) != 0 && CGDisplayIsAsleep($0.0) == 0 }?.0
    }
    func presentationDisplayID(for id: ExternalDisplayID) -> UInt32 {
        if canvases.isMirroring(id), let source = canvases.mirrorSources[id] { return source }
        return id.cgID
    }
    private func catalog(_ id: ExternalDisplayID) -> ExternalDisplayInspector.Catalog? {
        if let session = canvases.sessions[id], canvases.isMirroring(id) {
            return .init(current: session.selected, modes: session.physical.modes, native: session.physical.native)
        }
        return ExternalDisplayInspector.catalog(id.cgID)
    }
    private func refresh() {
        for id in Array(canvases.sessions.keys) where !canvases.isMirroring(id) || CGDisplayIsOnline(id.cgID) == 0 {
            do { try canvases.detach(id) } catch { record(error, id) }
        }
        let targets = ExternalDisplayInspector.targets(excluding: virtual(), ownedMirrors: canvases.mirrorSources)
        let connected = Set(targets.map { $0.0 })
        for id in Set(samplers.keys).union(awaitingScreen.keys).subtracting(connected) {
            samplers.removeValue(forKey: id)?.stop()
            awaitingScreen[id] = nil
        }
        for (id, mode) in awaitingScreen where canvases.isMirroring(id) { measure(id, mode) }
        color.updateConnections(connected)
        for saved in Array(deferredRestores.values) where trial == nil {
            if let id = targets.first(where: { $0.0.uuid == saved.id.uuid })?.0,
                CGDisplayIsInMirrorSet(id.cgID) == 0 || canvases.isMirroring(id)
            {
                if restoreAttempts[id.uuid] != id.cgID {
                    restoreAttempts[id.uuid] = id.cgID
                    do {
                        try restore(saved, on: id)
                        deferredRestores[id.uuid] = nil
                        restoreAttempts[id.uuid] = nil
                    } catch { record(error, id) }
                }
            } else {
                restoreAttempts[saved.id.uuid] = nil
            }
        }
        displays = targets.compactMap { id, name in
            do { try color.recoverInterruptedEdit(id) } catch { record(error, id) }
            guard let catalog = catalog(id) else { return nil }
            var current = catalog.current.summary
            let mm = CGDisplayScreenSize(id.cgID)
            var tiers = ExternalDisplayInspector.tiers(
                catalog.modes, native: catalog.native, current: current, physicalMM: mm)
            if let i = tiers.firstIndex(where: { $0.isCurrent && $0.id != .native }) {
                tiers[i].logicalSize = current.logicalSize
                tiers[i].path = current.path
                let hz =
                    catalog.modes.filter {
                        $0.summary.logicalSize == current.logicalSize && $0.summary.path == current.path
                    }
                    .map { $0.summary.refreshHz }.max() ?? 0
                tiers[i].maxHz = hz > 0 ? .declared(hz) : .unknown
            }
            if let hz = canvases.sessions[id]?.measuredHz, current.path == .virtualMirror {
                current.refreshHz = hz
                if let index = tiers.firstIndex(where: { $0.id == .balanced }) {
                    tiers[index].logicalSize = current.logicalSize
                    tiers[index].maxHz = .measured(hz)
                }
            }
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
            let hz =
                current.path == .virtualMirror
                ? []
                : Set(
                    catalog.modes.filter {
                        $0.summary.logicalSize == current.logicalSize && $0.summary.pixelSize == current.pixelSize
                    }.map { $0.summary.refreshHz }
                ).filter { $0 > 0 }.sorted(by: >)
            let signal = ExternalDisplayInspector.signal(
                id, current: CGDisplayCopyDisplayMode(id.cgID).map { DisplayModeChoice($0).summary } ?? current)
            let (gamut, nits) = ExternalDisplayInspector.panel(id.cgID)
            let diagonal = hypot(mm.width, mm.height)
            let ppi = diagonal > 0 ? hypot(catalog.native.width, catalog.native.height) * 25.4 / diagonal : 0
            let panel = PanelInfo(
                physicalSizeMM: mm, ppi: ppi, peakNits: nits, srgbCoverage: gamut?.coverage(of: .srgb),
                p3Coverage: gamut?.coverage(of: .p3))
            let (state, overWide) = color.state(id, hdr: signal.hdrActive, panel: gamut)
            let diagnoses = Self.diagnoses(
                current: current, ppi: ppi, state: state, gamut: gamut, signal: signal, overWide: overWide)
            return ExternalDisplaySnapshot(
                id: id, name: name, current: current, tiers: tiers, refreshRates: hz, color: state,
                signal: signal, panel: panel, diagnoses: diagnoses,
                isMirrored: CGDisplayIsInMirrorSet(id.cgID) != 0 && !canvases.isMirroring(id),
                lastError: errors[id])
        }
        referenceDisplayID = reference()
        if let s = studio {
            if !targets.contains(where: { $0.0 == s.target }) {
                closeStudio()
            } else if s.reference != referenceDisplayID {
                studio = StudioSession(target: s.target, reference: referenceDisplayID)
            }
        }
        if let trial, !targets.contains(where: { $0.0 == trial.id }) { revertPendingChange() }
    }
    static func diagnoses(
        current: ModeSummary, ppi: Double, state: ColorState, gamut: PanelGamut?, signal: SignalInfo, overWide: Bool
    ) -> [Diagnosis] {
        var diagnoses = [Diagnosis]()
        if signal.hdrActive == true { diagnoses.append(.hdrActive) }
        if overWide { diagnoses.append(.bt2020OverWideICC) }
        if signal.range == .limited || (signal.encoding != .unknown && signal.encoding != .rgb) {
            diagnoses.append(.limitedSignal(signal.encoding, signal.range))
        }
        diagnoses.append(current.isHiDPI ? .hiDPIActive(current.path) : .notHiDPI(ppi: ppi))
        if state.isFactory {
            diagnoses.append(.factoryColor(wideGamut: gamut?.wideGamut == true))
        } else if let preset = state.preset {
            diagnoses.append(.calibrated(preset))
        }
        return diagnoses
    }
    func snapshot(_ id: ExternalDisplayID) -> ExternalDisplaySnapshot? { displays.first { $0.id == id } }
    private func record(_ error: Error, _ id: ExternalDisplayID) {
        errors[id] = error.localizedDescription
        lastError = error.localizedDescription
    }
    private func run(_ id: ExternalDisplayID, _ work: () throws -> Void) {
        guard trial == nil, deferredRestores[id.uuid] == nil else { return }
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
        guard trial == nil, deferredRestores[id.uuid] == nil else { return }
        do {
            try validate(id)
            try color.endCompare(id)
            try color.cancelPreview(id)
            guard let before = catalog(id) else { throw DisplayFailure("无法读取当前模式") }
            trial = Trial(
                id: id, original: before.current, candidate: before.current,
                underlyingMode: canvases.sessions[id]?.physical.current)
            if kind == .optimize {
                let backup = try color.capture(id)
                trial?.binding = backup
                let hdr = ExternalDisplayInspector.effectiveHDR(id)
                trial?.hdr = hdr
                try color.beginTemporary(id, original: backup, hdr: hdr)
            }
            modeEngine.arm { [weak self] in self?.revertPendingChange() }
            try canvases.detach(id)
            if trial?.hdr == true { try color.setHDRModeEnabled(false, on: id) }
            guard let c = ExternalDisplayInspector.catalog(id.cgID) else { throw DisplayFailure("显示模式列表暂不可用") }
            var fallbackReason: String?
            var target = try select(c.modes, c.native, c.current.summary)
            do {
                if target.summary.path == .virtualMirror {
                    try validate(id)
                    try canvases.activate(target, on: id, catalog: c)
                } else {
                    try modeEngine.switchMode(target, on: id, scope: .forAppOnly, validate: validate)
                }
            } catch {
                guard target.summary.path == .skyLightNative else { throw error }
                try modeEngine.switchMode(c.current, on: id, scope: .forAppOnly, validate: validate)
                let quartz = c.modes.filter { $0.quartz != nil && $0.summary.isHiDPI }
                guard
                    let fallback = (try? select(quartz, c.native, c.current.summary))
                        ?? (try? tier(.largeText, nil, quartz, c.native, c.current.summary, on: id))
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
            if deferredRestores[id.uuid] == nil { record(error, id) }
        }
        refresh()
    }
    private func tier(
        _ kind: ClarityTier.Kind, _ variant: CGSize?, _ modes: [DisplayModeChoice], _ native: CGSize,
        _ current: ModeSummary, on id: ExternalDisplayID
    ) throws -> DisplayModeChoice {
        let tiers = ExternalDisplayInspector.tiers(
            modes, native: native, current: current, physicalMM: CGDisplayScreenSize(id.cgID))
        guard let tier = tiers.first(where: { $0.id == kind }), tier.isAvailable,
            let result = ExternalDisplayInspector.preferredMode(
                modes.filter({
                    $0.summary.logicalSize == (variant ?? tier.logicalSize) && $0.summary.isHiDPI == tier.isHiDPI
                        && ($0.summary.path == .virtualMirror) == (tier.path == .virtualMirror)
                        && tier.variants.contains($0.summary.logicalSize)
                }))
        else {
            throw DisplayFailure("此档位当前不可用")
        }
        return result
    }
    func oneTapOptimize(_ id: ExternalDisplayID) {
        if let c = catalog(id) {
            let tiers = ExternalDisplayInspector.tiers(
                c.modes, native: c.native, current: c.current.summary, physicalMM: CGDisplayScreenSize(id.cgID))
            let hasHiDPITier = tiers.contains { $0.isAvailable && $0.isHiDPI }
            if c.current.summary.isHiDPI || !hasHiDPITier {
                run(id) {
                    try color.endCompare(id)
                    try color.cancelPreview(id)
                    let backup = try color.capture(id)
                    let hdr = ExternalDisplayInspector.effectiveHDR(id)
                    if hdr == true { try color.setHDRModeEnabled(false, on: id) }
                    do {
                        try color.commit(.macMatch, .neutral, id)
                    } catch {
                        if hdr == true {
                            try? color.restore(backup, id)
                            try? color.setHDRModeEnabled(true, on: id)
                        }
                        throw error
                    }
                }
                return
            }
        }
        begin(id, kind: .optimize) { modes, native, current in
            let tiers = ExternalDisplayInspector.tiers(
                modes, native: native, current: current, physicalMM: CGDisplayScreenSize(id.cgID))
            guard
                let best = tiers.first(where: { $0.isRecommended })
                    ?? tiers.first(where: { $0.isAvailable && $0.isHiDPI })
            else { throw DisplayFailure("此屏没有可用的 HiDPI 模式") }
            return try self.tier(best.id, nil, modes, native, current, on: id)
        }
    }
    func applyClarityTier(_ tier: ClarityTier.Kind, variant: CGSize?, on id: ExternalDisplayID) {
        begin(id, kind: .clarity) { try self.tier(tier, variant, $0, $1, $2, on: id) }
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
        try canvases.detach(id)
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
            guard var c = ExternalDisplayInspector.catalog(id.cgID) else { throw DisplayFailure("无法读取恢复模式") }
            let desired = t.underlyingMode ?? t.original
            let available = c.modes + [c.current]
            guard
                let original = available.first(where: { $0.number == desired.number && $0.summary == desired.summary })
                    ?? available.first(where: { $0.summary == desired.summary })
            else { throw DisplayFailure("原显示模式已不可用") }
            if c.current.number != original.number || t.permanent {
                try modeEngine.switchMode(
                    original, on: id, scope: t.permanent ? .permanently : .forAppOnly, validate: validate)
            }
            if t.original.summary.path == .virtualMirror {
                guard let restored = ExternalDisplayInspector.catalog(id.cgID) else { throw DisplayFailure("无法恢复原画布") }
                c = restored
                try canvases.activate(t.original, on: id, catalog: c)
            }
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
            deferredRestores[t.id.uuid] = t
            restoreAttempts[t.id.uuid] = t.id.cgID
            record(error, t.id)
        }
    }
    func revertPendingChange() {
        if trial == nil { restoreAttempts.removeAll() }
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
            if t.candidate.summary.path == .virtualMirror {
                try canvases.verify(t.id, choice: t.candidate)
            } else {
                guard CGDisplayCopyDisplayMode(t.id.cgID)?.ioDisplayModeID == t.candidate.number else {
                    throw DisplayFailure("显示模式在确认前发生变化")
                }
                trial?.permanent = true
                try modeEngine.switchMode(t.candidate, on: t.id, scope: .permanently, validate: validate)
            }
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
        guard trial == nil, deferredRestores[id.uuid] == nil, snapshot(id)?.color.isComparingOriginal == false else {
            return
        }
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
        guard trial == nil else { return }
        do { try color.undo(token) } catch { lastError = error.localizedDescription }
        refresh()
    }
    static func studioSession(target: ExternalDisplayID, connected: [ExternalDisplayID], builtin: UInt32?)
        -> StudioSession?
    {
        guard connected.contains(target) else { return nil }
        return StudioSession(target: target, reference: builtin)
    }
    func openStudio(target id: ExternalDisplayID) {
        guard let session = Self.studioSession(target: id, connected: displays.map(\.id), builtin: reference()) else {
            return
        }
        closeStudio()
        studio = session
        referenceDisplayID = session.reference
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
        for sampler in samplers.values { sampler.stop() }
        samplers.removeAll()
        awaitingScreen.removeAll()
        rollback()
        do { try color.cleanTemporary() } catch { lastError = error.localizedDescription }
        for id in Array(canvases.sessions.keys) {
            do { try canvases.detach(id) } catch { record(error, id) }
        }
    }
    private func rateKey(_ id: ExternalDisplayID, _ mode: DisplayModeChoice) -> String {
        "displayHz.\(id.uuid).\(mode.number).\(Int(mode.summary.pixelSize.width)).\(mode.summary.refreshHz)"
    }
    private func measure(_ id: ExternalDisplayID, _ m: DisplayModeChoice) {
        samplers.removeValue(forKey: id)?.stop()
        awaitingScreen[id] = nil
        let source = presentationDisplayID(for: id)
        guard let screen = ExternalDisplayInspector.screens().first(where: { $0.0 == source })?.1 else {
            if m.summary.path == .virtualMirror { awaitingScreen[id] = m }
            return
        }
        let requested =
            canvases.sessions[id].map { min(120, $0.physical.current.summary.refreshHz) } ?? m.summary.refreshHz
        samplers[id] = DisplayRateSampler(screen: screen, hz: requested) { [weak self] hz in
            guard let self, ExternalDisplayInspector.uuid(id.cgID) == id.uuid else { return }
            if m.summary.path == .virtualMirror {
                self.canvases.recordRate(hz, on: id, source: source)
                if var pending = self.pendingChange, pending.displayID == id, pending.to.path == .virtualMirror {
                    pending.to.refreshHz = hz
                    self.pendingChange = pending
                }
            } else {
                guard CGDisplayCopyDisplayMode(id.cgID)?.ioDisplayModeID == m.number else { return }
                UserDefaults.standard.set(hz, forKey: self.rateKey(id, m))
            }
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
