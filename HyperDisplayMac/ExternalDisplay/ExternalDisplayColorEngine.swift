import AppKit
import ColorSync
import simd

@MainActor
final class ExternalDisplayColorEngine {
    struct Settings: Codable {
        var preset: ColorPreset = .macMatch
        var adjustment: ColorAdjustment = .neutral
        var enabled = false
        var installed: URL?
    }
    struct Binding: Codable {
        let key: String
        let custom: URL?
        let factory: URL?
        let activeBytes: Data
        let customBytes: Data?
        let factoryBytes: Data?
        let settings: Settings
    }
    typealias Validate = (ExternalDisplayID) throws -> Void
    let validate: Validate
    init(validate: @escaping Validate) { self.validate = validate }
    private let fm = FileManager.default
    private var owned: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "ownedDisplayProfiles") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "ownedDisplayProfiles") }
    }
    private var previewTables = [ExternalDisplayID: [[Float]]]()
    private var compares = [ExternalDisplayID: Binding]()
    private var previews = [ExternalDisplayID: Task<Void, Never>]()
    private var previewBase = [ExternalDisplayID: Binding]()
    private var lastPreview = [ExternalDisplayID: ContinuousClock.Instant]()
    private var undos = [UndoToken: (ExternalDisplayID, Binding, ContinuousClock.Instant)]()
    private var profiles: URL {
        fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/ColorSync/Profiles")
    }
    private func backupURL(_ id: ExternalDisplayID) -> URL {
        fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/HyperDisplay/Color Backups")
            .appendingPathComponent(id.uuid + ".plist")
    }
    /// Quartz owns the lifetime of forAppOnly modes. HDR and ColorSync bindings
    /// survive process death, so keep one atomic baseline per temporary edit.
    private struct Recovery: Codable {
        let original: Binding
        let hdr: Bool?
    }
    private var activeRecovery = Set<String>()
    private var attemptedRecovery = Set<ExternalDisplayID>()
    func updateConnections(_ connected: Set<ExternalDisplayID>) {
        attemptedRecovery.formIntersection(connected)
        let transient = Set(compares.keys).union(previewBase.keys).union(previewTables.keys)
        for id in transient.subtracting(connected) {
            previews.removeValue(forKey: id)?.cancel()
            compares[id] = nil
            previewBase[id] = nil
            previewTables[id] = nil
            lastPreview[id] = nil
            activeRecovery.remove(id.uuid)
        }
    }
    private func recoveryURL(_ id: ExternalDisplayID) -> URL {
        backupURL(id).deletingLastPathComponent().appendingPathComponent(id.uuid + "-pending.plist")
    }
    func beginTemporary(_ id: ExternalDisplayID, original: Binding, hdr: Bool? = nil) throws {
        guard !activeRecovery.contains(id.uuid) else { return }
        let url = recoveryURL(id)
        guard !fm.fileExists(atPath: url.path) else { throw DisplayFailure("上一次临时校色仍待恢复") }
        try PropertyListEncoder().encode(Recovery(original: original, hdr: hdr)).write(to: url, options: .atomic)
        activeRecovery.insert(id.uuid)
    }
    func finishTemporary(_ id: ExternalDisplayID) throws {
        guard activeRecovery.contains(id.uuid) else { return }
        try fm.removeItem(at: recoveryURL(id))
        activeRecovery.remove(id.uuid)
    }
    func recoverInterruptedEdit(_ id: ExternalDisplayID) throws {
        let url = recoveryURL(id)
        guard !activeRecovery.contains(id.uuid), !attemptedRecovery.contains(id), fm.fileExists(atPath: url.path) else {
            return
        }
        try validate(id)
        attemptedRecovery.insert(id)
        let recovery = try PropertyListDecoder().decode(Recovery.self, from: Data(contentsOf: url))
        guard let (_, active, factory) = info(id) else { throw DisplayFailure("等候 ColorSync 注册目标设备") }
        // A third profile chosen outside the application supersedes the trial.
        if active == nil || active == factory || active == recovery.original.custom
            || active.flatMap({ owned[$0.path] }) == id.uuid
        {
            if recovery.hdr == true {
                try restore(recovery.original, id)
                try setHDRModeEnabled(true, on: id)
            } else {
                if let hdr = recovery.hdr { try setHDRModeEnabled(hdr, on: id) }
                try restore(recovery.original, id)
            }
        }
        try fm.removeItem(at: url)
        attemptedRecovery.remove(id)
    }

    private func settings(_ id: ExternalDisplayID) -> Settings {
        UserDefaults.standard.data(forKey: "color." + id.uuid).flatMap {
            try? PropertyListDecoder().decode(Settings.self, from: $0)
        } ?? Settings()
    }
    private func save(_ s: Settings, _ id: ExternalDisplayID) throws {
        UserDefaults.standard.set(try PropertyListEncoder().encode(s), forKey: "color." + id.uuid)
    }

    private func info(_ id: ExternalDisplayID) -> (String, URL?, URL?)? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id.cgID)?.takeRetainedValue(),
            let info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), uuid)?
                .takeRetainedValue() as? [String: Any],
            let factory = info["FactoryProfiles"] as? [String: Any],
            let key = factory["DeviceDefaultProfileID"] as? String
        else { return nil }
        return (
            key, (info["CustomProfiles"] as? [String: Any])?[key] as? URL,
            (factory[key] as? [String: Any])?["DeviceProfileURL"] as? URL
        )
    }
    func capture(_ id: ExternalDisplayID) throws -> Binding {
        try validate(id)
        guard let (key, custom, factory) = info(id),
            let p = ColorSyncProfileCreateWithDisplayID(id.cgID)?.takeRetainedValue(),
            let bytes = ColorSyncProfileCopyData(p, nil)?.takeRetainedValue() as Data?
        else { throw DisplayFailure("无法备份当前显示器的描述文件") }
        let binding = Binding(
            key: key, custom: custom, factory: factory, activeBytes: bytes,
            customBytes: try custom.map { try Data(contentsOf: $0) },
            factoryBytes: try factory.map { try Data(contentsOf: $0) }, settings: settings(id))
        let url = backupURL(id)
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(binding).write(to: url, options: .atomic)
        }
        return binding
    }
    private func bind(_ url: URL?, _ id: ExternalDisplayID, key: String) throws {
        try validate(id)
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id.cgID)?.takeRetainedValue(), info(id)?.0 == key,
            ColorSyncDeviceSetCustomProfiles(
                kColorSyncDisplayDeviceClass.takeUnretainedValue(), uuid,
                [key: (url as AnyObject?) ?? NSNull()] as CFDictionary),
            let (_, actual, factory) = info(id),
            actual == url || (url == nil && actual == factory)
        else { throw DisplayFailure("系统未确认此屏的 ColorSync 绑定") }
        if let target = url ?? factory {
            let expected = try Data(contentsOf: target)
            let deadline = Date().addingTimeInterval(0.4)
            var matched = false
            while true {
                if let profile = ColorSyncProfileCreateWithDisplayID(id.cgID)?.takeRetainedValue(),
                    let data = ColorSyncProfileCopyData(profile, nil)?.takeRetainedValue() as Data?,
                    data == expected
                {
                    matched = true
                    break
                }
                if Date() >= deadline { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard matched else { throw DisplayFailure("活动 ICC 与目标文件不符") }
        }
    }
    func restore(_ b: Binding, _ id: ExternalDisplayID) throws {
        try validate(id)
        // If the captured binding pointed to the system factory profile (nil or equal to factory),
        // unbind custom overrides (nil) instead of cloning a timestamp-shifted copy of the system
        // ICC into ~/Library/ColorSync/Profiles (which would also lock out macOS HDR).
        let wasFactory = b.custom == nil || b.custom == b.factory
        var url: URL? = wasFactory ? nil : b.custom
        if let original = url, let bytes = b.customBytes, (try? Data(contentsOf: original)) != bytes {
            let replacement = try write(bytes, id)
            owned[replacement.path] = id.uuid
            url = replacement
        }
        let replaced = settings(id)
        try bind(url, id, key: b.key)
        var s = b.settings
        if wasFactory {
            s.enabled = false
            s.installed = nil
        } else if s.installed == b.custom {
            s.installed = url
        }
        try save(s, id)
        clean(replaced, id)
    }
    /// Unbinds any custom SDR ICC before re-enabling HDR, because macOS WindowServer refuses
    /// HDR10 activation while a custom SDR ColorSync profile is bound.
    func prepareForHDR(_ id: ExternalDisplayID) throws {
        try validate(id)
        guard let (key, custom, _) = info(id), custom != nil else { return }
        let replaced = settings(id)
        if CGDisplayGammaTableCapacity(id.cgID) >= 2 {
            let n = Int(CGDisplayGammaTableCapacity(id.cgID))
            let identity = (0..<n).map { Float($0) / Float(n - 1) }
            try setTable([identity, identity, identity], id)
        }
        try bind(nil, id, key: key)
        var s = replaced
        s.enabled = false
        s.installed = nil
        try save(s, id)
        clean(replaced, id)
    }
    private func write(_ data: Data, _ id: ExternalDisplayID) throws -> URL {
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        let prefix =
            "HyperDisplay-\(id.uuid)-v"
        let existing = try fm.contentsOfDirectory(atPath: profiles.path)
        var n =
            existing.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".icc") }
            .compactMap { Int($0.dropFirst(prefix.count).dropLast(4)) }.max() ?? 0
        let counter = "iccVersion." + prefix
        n = max(n, UserDefaults.standard.integer(forKey: counter))
        while n < Int.max {
            n += 1
            let url = profiles.appendingPathComponent(prefix + String(n) + ".icc")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                UserDefaults.standard.set(n, forKey: counter)
                return url
            } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw DisplayFailure("无法分配新的 ICC 文件版本")
    }
    private func clean(_ old: Settings, _ id: ExternalDisplayID) {
        guard let url = old.installed,
            url.deletingLastPathComponent().standardizedFileURL.path == profiles.standardizedFileURL.path,
            url.lastPathComponent.hasPrefix("HyperDisplay-"), let (_, active, factory) = info(id),
            active != url, factory != url
        else { return }
        guard compares[id]?.custom != url, previewBase[id]?.custom != url, owned[url.path] == id.uuid else { return }
        for (other, _) in ExternalDisplayInspector.screens() where other != id.cgID {
            guard let uuid = ExternalDisplayInspector.uuid(other),
                let (_, custom, factory) = info(.init(uuid: uuid, cgID: other)), custom != url, factory != url
            else { return }
        }
        do {
            try fm.removeItem(at: url)
            owned[url.path] = nil
        } catch { return }
    }
    private static func xyz(_ profile: ColorSyncProfile, _ tag: String) -> XY? {
        guard let d = ColorSyncProfileCopyTag(profile, tag as CFString)?.takeRetainedValue() as Data?,
            d.count >= 20, d.prefix(4) == Data("XYZ ".utf8)
        else { return nil }
        let v = [8, 12, 16].map { i in
            Double(Int32(bitPattern: d[i..<i + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })) / 65536
        }
        let sum = v.reduce(0, +)
        return sum > 0 ? XY(v[0], v[1]) / sum : nil
    }
    func state(_ id: ExternalDisplayID, hdr: Bool?, panel: PanelGamut?) -> (ColorState, Bool) {
        let p = ColorSyncProfileCreateWithDisplayID(id.cgID)?.takeRetainedValue()
        let s = settings(id)
        let i = info(id)
        let applied = s.enabled && s.installed != nil && i?.1 == s.installed
        let state = ColorState(
            preset: applied ? s.preset : nil, adjustment: applied ? s.adjustment : .neutral,
            isFactory: i != nil && (i?.1 == nil || i?.1 == i?.2),
            profileName: p.flatMap { ColorSyncProfileCopyDescriptionString($0)?.takeRetainedValue() as String? }
                ?? "未知",
            hdrLocksColor: hdr != false, isComparingOriginal: compares[id] != nil)
        return (state, Self.overWide(profile: p, panel: panel))
    }

    static func overWide(profile: ColorSyncProfile?, panel: PanelGamut?) -> Bool {
        guard let p = profile, let panel = panel?.validated, let r = xyz(p, "rXYZ"), let g = xyz(p, "gXYZ"),
            let b = xyz(p, "bXYZ")
        else { return false }
        // Compare D50 PCS colorants against the D50-adapted ITU-2020 matrix.
        let rec = PanelGamut(red: XY(0.708, 0.292), green: XY(0.170, 0.797), blue: XY(0.131, 0.046), white: .zero)
        return simd_distance(r, XY(0.7085, 0.2936)) < 0.008 && simd_distance(g, XY(0.1902, 0.7754)) < 0.008
            && simd_distance(b, XY(0.1293, 0.0471)) < 0.008 && rec.area > panel.area * 1.12
    }

    private func builder(_ id: ExternalDisplayID, _ preset: ColorPreset, _ a: ColorAdjustment) throws
        -> ICCProfileBuilder
    {
        try validate(id)
        guard ExternalDisplayInspector.effectiveHDR(id) == false else { throw DisplayFailure("请先关闭 HDR 再应用 SDR 校色") }
        let reference = ExternalDisplayInspector.screens().first {
            CGDisplayIsBuiltin($0.0) != 0 && CGDisplayIsAsleep($0.0) == 0
        }
        .flatMap { ColorSyncProfileCreateWithDisplayID($0.0)?.takeRetainedValue() }
        // Apple v2 display profiles expose native white in wtpt. D50 PCS
        // white alone does not identify the device white.
        let refWhite = reference.flatMap { Self.xyz($0, "wtpt") }.flatMap {
            simd_distance($0, XY(0.3457, 0.3585)) < 0.002 ? nil : $0
        }
        return try ICCProfileBuilder(
            preset: preset, adjustment: a, panel: ExternalDisplayInspector.panel(id.cgID).0, referenceWhite: refWhite)
    }
    private func setTable(_ table: [[Float]], _ id: ExternalDisplayID) throws {
        try validate(id)
        guard CGSetDisplayTransferByTable(id.cgID, UInt32(table[0].count), table[0], table[1], table[2]) == .success
        else {
            throw DisplayFailure("此屏不接受调节曲线")
        }
    }
    private func startLUT(_ id: ExternalDisplayID) throws {
        guard previewTables[id] == nil else { return }
        let n = Int(CGDisplayGammaTableCapacity(id.cgID))
        guard (2...65536).contains(n) else { throw DisplayFailure("此屏不支持实时预览") }
        var r = [Float](repeating: 0, count: n)
        var g = r
        var b = r
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id.cgID, UInt32(n), &r, &g, &b, &count) == .success, count >= 2, count <= n
        else {
            throw DisplayFailure("无法备份显示器曲线")
        }
        previewTables[id] = [r, g, b].map { Array($0.prefix(Int(count))) }
    }
    func apply(_ preset: ColorPreset, _ a: ColorAdjustment, _ id: ExternalDisplayID) throws {
        previews.removeValue(forKey: id)?.cancel()
        let maker = try builder(id, preset, a)
        let data = try maker.profile()
        let before = try capture(id)
        let url = try write(data, id)
        owned[url.path] = id.uuid
        do {
            if CGDisplayGammaTableCapacity(id.cgID) >= 2 { try startLUT(id) }
            if let n = previewTables[id]?.first?.count {
                let identity = (0..<n).map { Float($0) / Float(n - 1) }
                try setTable([identity, identity, identity], id)
            }
            try bind(url, id, key: before.key)
            try save(Settings(preset: preset, adjustment: a, enabled: true, installed: url), id)
            previewTables[id] = nil
            clean(before.settings, id)
        } catch {
            try restore(before, id)
            if let table = previewTables[id] {
                try setTable(table, id)
                previewTables[id] = nil
            }
            clean(Settings(installed: url), id)
            throw error
        }
    }
    func commit(_ preset: ColorPreset, _ a: ColorAdjustment, _ id: ExternalDisplayID) throws {
        do {
            try apply(preset, a, id)
            if let base = previewBase[id] {
                try finishTemporary(id)
                previewBase[id] = nil
                clean(base.settings, id)
            }
        } catch {
            try cancelPreview(id)
            throw error
        }
    }
    func preview(_ a: ColorAdjustment, _ id: ExternalDisplayID, changed: @escaping (Error?) -> Void) throws {
        try validate(id)
        let base = try previewBase[id] ?? capture(id)
        try beginTemporary(id, original: base)
        previewBase[id] = base
        let s = settings(id)
        let preset = s.enabled ? s.preset : .macMatch
        if lastPreview[id].map({ $0.duration(to: .now) >= .milliseconds(16) }) ?? true {
            let maker = try builder(id, preset, a)
            if CGDisplayGammaTableCapacity(id.cgID) >= 2 {
                try startLUT(id)
                if let n = previewTables[id]?.first?.count { try setTable(maker.table(count: n), id) }
            }
            lastPreview[id] = .now
        }
        previews.removeValue(forKey: id)?.cancel()
        if a.vibrance != (s.enabled ? s.adjustment.vibrance : 0) {
            previews[id] = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    try self?.apply(preset, a, id)
                    changed(nil)
                } catch is CancellationError {} catch { changed(error) }
            }
        }
    }
    func cancelPreview(_ id: ExternalDisplayID) throws {
        previews.removeValue(forKey: id)?.cancel()
        if let table = previewTables[id] {
            try setTable(table, id)
            previewTables[id] = nil
        }
        if let base = previewBase[id] {
            if info(id)?.1 != base.custom { try restore(base, id) }
            try finishTemporary(id)
            previewBase[id] = nil
        }
    }
    func setHDRModeEnabled(_ enabled: Bool, on id: ExternalDisplayID) throws {
        try validate(id)
        try PrivateDisplayBridge.setHDR(enabled, id.cgID)
    }
    func beginCompare(_ id: ExternalDisplayID) throws {
        guard compares[id] == nil else { return }
        guard ExternalDisplayInspector.effectiveHDR(id) == false else { throw DisplayFailure("请先关闭 HDR 再对比 SDR 校色") }
        try cancelPreview(id)
        let current = try capture(id)
        let original = try PropertyListDecoder().decode(Binding.self, from: Data(contentsOf: backupURL(id)))
        try beginTemporary(id, original: current)
        compares[id] = current
        do { try restore(original, id) } catch {
            try endCompare(id)
            throw error
        }
    }
    func endCompare(_ id: ExternalDisplayID) throws {
        if let b = compares[id] {
            try restore(b, id)
            try finishTemporary(id)
            compares[id] = nil
        }
    }
    func reset(_ id: ExternalDisplayID, token: UndoToken) throws {
        try endCompare(id)
        try cancelPreview(id)
        let b = try capture(id)
        do {
            try bind(nil, id, key: b.key)
            try save(Settings(), id)
        } catch {
            try restore(b, id)
            throw error
        }
        clean(b.settings, id)
        undos = undos.filter { $0.value.0 != id && $0.value.2 > .now }
        undos[token] = (id, b, .now.advanced(by: .seconds(8)))
    }
    func undo(_ token: UndoToken) throws {
        guard let (id, b, time) = undos.removeValue(forKey: token), time > .now, !settings(id).enabled else { return }
        try restore(b, id)
    }
    func cleanTemporary() throws {
        var failure: Error?
        for id in Set(compares.keys).union(previewTables.keys).union(previewBase.keys) {
            do {
                try endCompare(id)
                try cancelPreview(id)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}
