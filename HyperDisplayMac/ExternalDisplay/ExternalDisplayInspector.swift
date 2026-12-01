import AppKit
import ColorSync
import IOKit

struct DisplayModeChoice {
    let number: Int32
    let quartz: CGDisplayMode?
    var summary: ModeSummary
    init(number: Int32, quartz: CGDisplayMode?, summary: ModeSummary) {
        self.number = number
        self.quartz = quartz
        self.summary = summary
    }
    init(_ mode: CGDisplayMode) {
        number = mode.ioDisplayModeID
        quartz = mode
        let retina = mode.pixelWidth > mode.width && mode.pixelHeight > mode.height
        let isSkyLightMirrorHiDPI = retina && (mode.ioFlags & 0x0020_0000 != 0)
        summary = ModeSummary(
            logicalSize: CGSize(width: mode.width, height: mode.height),
            pixelSize: CGSize(width: mode.pixelWidth, height: mode.pixelHeight),
            refreshHz: Int(mode.refreshRate.rounded()), isHiDPI: retina,
            path: isSkyLightMirrorHiDPI ? .skyLightNative : (retina ? .native : .standard))
    }
}

@MainActor
enum ExternalDisplayInspector {
    static func uuid(_ id: UInt32) -> String? {
        CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    }
    static func screens() -> [(UInt32, NSScreen)] {
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
                ($0.uint32Value, screen)
            }
        }
    }
    static func onlineIDs() -> [UInt32] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [UInt32](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    static func accepts(
        vendor: UInt32, model: UInt32, name: String, builtin: Bool, excluded: Bool,
        virtualDevice: Bool, physicalConnection: Bool
    ) -> Bool {
        !builtin && !excluded && !virtualDevice && (![0, 0xffff, UInt32.max].contains(vendor) || physicalConnection)
            && !(vendor == 0x1337 && [0x1200, 0x1201].contains(model))
            && !["sidecar", "airplay", "hyperdisplay", "virtual", "dummy"].contains(where: name.lowercased().contains)
    }

    static func targets(excluding virtual: UInt32?, ownedMirrors: [ExternalDisplayID: UInt32] = [:]) -> [(
        ExternalDisplayID, String
    )] {
        let named = Dictionary(uniqueKeysWithValues: screens())
        return onlineIDs().compactMap { id -> (ExternalDisplayID, String)? in
            guard id != virtual, CGDisplayIsBuiltin(id) == 0, let uuid = uuid(id) else { return nil }
            let target = ExternalDisplayID(uuid: uuid, cgID: id)
            let source = CGDisplayMirrorsDisplay(id)
            guard source == 0 || ownedMirrors[target] == source else { return nil }
            let info = PrivateDisplayBridge.displayInfo(id)
            let names = info["DisplayProductName"] as? [String: String]
            let physicalName = names?["en_US"] ?? names?.values.first
            let name = (source == 0 ? named[id]?.localizedName : physicalName) ?? physicalName ?? "外接显示器"
            let isVirtual =
                info["kCGDisplayIsVirtualDevice"] as? Bool == true || info["kCGDisplayIsAirPlay"] as? Bool == true
            let registryPath = info["IODisplayLocation"] as? String
            let physical =
                registryPath?.hasPrefix("IOService:") == true
                && (info["kCGDisplayIsVirtualDevice"] as? Bool == false || info["IODisplayIsDigital"] is NSNumber
                    || info["IODisplayEDID"] is Data)
            guard
                accepts(
                    vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                    name: name + " " + (physicalName ?? ""), builtin: false,
                    excluded: false, virtualDevice: isVirtual, physicalConnection: physical)
            else { return nil }
            return (target, name)
        }.sorted { CGDisplayBounds($0.0.cgID).minX < CGDisplayBounds($1.0.cgID).minX }
    }

    struct Catalog {
        let current: DisplayModeChoice
        let modes: [DisplayModeChoice]
        let native: CGSize
    }
    static func sameAspect(_ a: CGSize, _ b: CGSize) -> Bool {
        guard min(a.width, a.height, b.width, b.height) > 0 else { return false }
        return abs((a.width / a.height) / (b.width / b.height) - 1) <= 0.03
    }
    static func oriented(_ mode: DisplayModeChoice, transpose: Bool) -> DisplayModeChoice {
        guard transpose else { return mode }
        var result = mode
        let m = mode.summary
        result.summary.logicalSize = CGSize(width: m.logicalSize.height, height: m.logicalSize.width)
        result.summary.pixelSize = CGSize(width: m.pixelSize.height, height: m.pixelSize.width)
        return result
    }
    static func catalog(_ id: UInt32) -> Catalog? {
        guard let active = CGDisplayCopyDisplayMode(id) else { return nil }
        let bounds = CGDisplayBounds(id)
        let raw = DisplayModeChoice(active)
        let rotated = Int(CGDisplayRotation(id).rounded()) % 180 != 0
        let transpose = rotated && (active.width < active.height) != (bounds.width < bounds.height)
        let current = oriented(raw, transpose: transpose)
        let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let quartz = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] ?? [])
            .filter { $0.isUsableForDesktopGUI() && $0.ioFlags & 3 == 3 }
        let publicModes = quartz.map { oriented(DisplayModeChoice($0), transpose: transpose) }
        let standard = publicModes.filter { !$0.summary.isHiDPI }
        let flagged = standard.filter { ($0.quartz?.ioFlags ?? 0) & 0x0200_0000 != 0 }
        let info = PrivateDisplayBridge.displayInfo(id)
        var reported: CGSize?
        if let w = info["kCGDisplayPixelWidth"] as? Int, let h = info["kCGDisplayPixelHeight"] as? Int,
            (1...32768).contains(w), (1...32768).contains(h)
        {
            let portrait =
                rotated
                ? bounds.height > bounds.width : current.summary.logicalSize.height > current.summary.logicalSize.width
            reported = (h > w) == portrait ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
        }
        let native =
            flagged.max { $0.summary.pixelSize.width < $1.summary.pixelSize.width }?.summary.pixelSize
            ?? reported ?? standard.filter { sameAspect($0.summary.logicalSize, current.summary.logicalSize) }
            .max { $0.summary.pixelSize.width < $1.summary.pixelSize.width }?.summary.pixelSize
            ?? current.summary.pixelSize
        let numbers = Set(publicModes.map(\.number))
        let hidden = PrivateDisplayBridge.hiddenModes(id, anchor: active).map { oriented($0, transpose: transpose) }
            .filter { !numbers.contains($0.number) && sameAspect($0.summary.logicalSize, native) }
        return Catalog(
            current: hidden.first { $0.number == current.number } ?? current,
            modes: choices(publicModes + hidden, native: native), native: native)
    }

    private static func balancedSize(_ s: CGSize, native: CGSize) -> Bool {
        let scale = s.width / native.width
        let longEdge = max(s.width, s.height)
        let compact = max(native.width, native.height) <= 1920
        return longEdge >= min(1280, max(native.width, native.height)) && scale >= 0.62
            && (scale <= 0.85 || (compact && scale <= 1.01))
    }
    /// Add virtual choices only when the whole native catalog lacks a balanced option.
    static func choices(_ modes: [DisplayModeChoice], native: CGSize) -> [DisplayModeChoice] {
        guard native.width > 0, native.height > 0,
            !modes.contains(where: {
                $0.summary.isHiDPI && sameAspect($0.summary.logicalSize, native)
                    && balancedSize($0.summary.logicalSize, native: native)
            })
        else { return modes }
        var scales = [0.75, 0.8, 1.0]
        if max(native.width, native.height) <= 1920 { scales.append(5.0 / 6.0) }
        var sizes: [CGSize] = []
        for scale in scales {
            let size = CGSize(
                width: (native.width * scale / 2).rounded() * 2, height: (native.height * scale / 2).rounded() * 2)
            if min(size.width, size.height) >= 200,
                max(size.width, size.height) >= min(1280, max(native.width, native.height)),
                !sizes.contains(size)
            {
                sizes.append(size)
            }
        }
        return modes
            + sizes.map { size in
                DisplayModeChoice(
                    number: -1, quartz: nil,
                    summary: ModeSummary(
                        logicalSize: size,
                        pixelSize: CGSize(width: size.width * 2, height: size.height * 2), refreshHz: 0, isHiDPI: true,
                        path: .virtualMirror))
            }
    }

    static func preferredMode(_ modes: [DisplayModeChoice]) -> DisplayModeChoice? {
        modes.sorted {
            if $0.summary.refreshHz != $1.summary.refreshHz { return $0.summary.refreshHz > $1.summary.refreshHz }
            if ($0.quartz != nil) != ($1.quartz != nil) { return $0.quartz != nil }
            return $0.number < $1.number
        }.first
    }

    static func tiers(_ modes: [DisplayModeChoice], native: CGSize, current: ModeSummary, physicalMM: CGSize = .zero)
        -> [ClarityTier]
    {
        let same = modes.filter { sameAspect($0.summary.logicalSize, native) }
        let retina = same.filter { $0.summary.isHiDPI }
        let synthetic = retina.filter { $0.summary.path == .virtualMirror }
        let real = retina.filter { $0.summary.path != .virtualMirror }
        let diagonal = hypot(physicalMM.width, physicalMM.height)
        let ppi = diagonal > 0 ? hypot(native.width, native.height) * 25.4 / diagonal : 0
        let targetScale = ppi > 0 ? max(0.62, min(0.80, 110 / ppi)) : 0.75
        let half = real.filter { abs($0.summary.logicalSize.width / native.width - 0.5) <= 0.085 }
        let balanced =
            synthetic.isEmpty
            ? real.filter { (0.48...1.02).contains($0.summary.logicalSize.width / native.width) } : synthetic
        let standard = same.filter { !$0.summary.isHiDPI && $0.summary.pixelSize == native }
        let groups: [(ClarityTier.Kind, [DisplayModeChoice], Double)] = [
            (.largeText, half, 0.5), (.balanced, balanced, targetScale), (.native, standard, 1),
        ]
        return groups.map { kind, list, scale in
            let candidates =
                kind == .balanced && synthetic.isEmpty
                ? list.filter { balancedSize($0.summary.logicalSize, native: native) } : list
            let peak = candidates.map { $0.summary.refreshHz }.max() ?? 0
            // Preserve a native high-refresh desktop when public low-Hz compatibility timings also exist.
            let fast = candidates.filter { Double($0.summary.refreshHz) >= Double(peak) * 0.90 }
            let publicFast = fast.filter { $0.summary.path == .native }
            let pool = publicFast.isEmpty ? fast : publicFast
            let goal = native.width * scale
            let size = pool.min { abs($0.summary.logicalSize.width - goal) < abs($1.summary.logicalSize.width - goal) }?
                .summary.logicalSize
            let best = preferredMode(pool.filter { $0.summary.logicalSize == size })?.summary
            let variants = list.map { $0.summary.logicalSize }.sorted { $0.width < $1.width }.reduce(into: [CGSize]()) {
                if $0.last != $1 { $0.append($1) }
            }
            let hz = best?.refreshHz ?? 0
            return ClarityTier(
                id: kind, logicalSize: best?.logicalSize ?? .zero, variants: variants, isHiDPI: kind != .native,
                path: best?.path ?? .standard, maxHz: hz > 0 ? .declared(hz) : .unknown, isAvailable: best != nil,
                unavailableReason: best == nil ? "系统未提供匹配模式" : nil,
                isCurrent: list.contains {
                    $0.summary.logicalSize == current.logicalSize && $0.summary.path == current.path
                }
                    && (kind != .balanced || !half.contains { $0.summary == current }),
                isRecommended: kind == .balanced && best != nil)
        }
    }

    static func panel(_ id: UInt32) -> (PanelGamut?, Double?) {
        // CoreDisplay keys are per connection, including devices without a mobile framebuffer
        // and repeated EDID serial numbers. Registry metadata only supplements this result.
        let info = PrivateDisplayBridge.displayInfo(id)
        func primary(_ name: String) -> XY? {
            guard let x = info["Display" + name + "PointX"] as? Double,
                let y = info["Display" + name + "PointY"] as? Double
            else { return nil }
            return XY(x, y)
        }
        var connectionGamut: PanelGamut?
        if let r = primary("Red"), let g = primary("Green"), let b = primary("Blue"), let w = primary("White") {
            connectionGamut = PanelGamut(red: r, green: g, blue: b, white: w).validated
        }
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator)
                == KERN_SUCCESS
        else { return (connectionGamut, nil) }
        defer { IOObjectRelease(iterator) }
        var matches = [(PanelGamut, Double?)]()
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            guard
                let a = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, nil, 0)?
                    .takeRetainedValue() as? [String: Any],
                let p = a["ProductAttributes"] as? [String: Any],
                p["LegacyManufacturerID"] as? UInt32 == CGDisplayVendorNumber(id),
                p["ProductID"] as? UInt32 == CGDisplayModelNumber(id),
                (p["SerialNumber"] as? UInt32 ?? 0) == CGDisplaySerialNumber(id),
                let c = a["Chromaticity"] as? [String: Any]
            else { continue }
            func xy(_ raw: Any?) -> XY? {
                guard let d = raw as? [String: Double], let x = d["X"], let y = d["Y"] else { return nil }
                return XY(x, y) / 65536
            }
            guard let r = xy(c["Red"]), let g = xy(c["Green"]), let b = xy(c["Blue"]),
                let w = xy(a["DefaultWhitePoint"])
            else { continue }
            let peak = (a["Luminance"] as? [String: Double])?["Max"].map { $0 / 65536 }
            matches.append((PanelGamut(red: r, green: g, blue: b, white: w), peak))
        }
        return (
            connectionGamut ?? (matches.count == 1 ? matches[0].0.validated : nil),
            matches.count == 1 ? matches[0].1 : nil
        )
    }

    private static func transport(_ id: UInt32) -> SignalInfo.Transport {
        let info = PrivateDisplayBridge.displayInfo(id)
        guard let path = info["IODisplayLocation"] as? String else { return .unknown }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return .unknown }
        defer { IOObjectRelease(entry) }
        let transport =
            IORegistryEntryCreateCFProperty(entry, "Transport" as CFString, nil, 0)?.takeRetainedValue()
            as? [String: Any]
        switch (transport?["Downstream"] as? String)?.uppercased() {
        case "DP", "DISPLAYPORT": return .displayPort
        case "HDMI": return .hdmi
        default: return .unknown
        }
    }

    static func effectiveHDR(_ id: ExternalDisplayID) -> Bool? {
        let hdr = PrivateDisplayBridge.hdr(id.cgID)
        if let enabled = hdr.enabled { return enabled }
        if hdr.supported == false { return false }
        guard let active = CGDisplayCopyDisplayMode(id.cgID) else { return nil }
        return signal(id, current: DisplayModeChoice(active).summary).hdrActive
    }

    static func signal(_ id: ExternalDisplayID, current: ModeSummary) -> SignalInfo {
        let hdr = PrivateDisplayBridge.hdr(id.cgID)
        let result = SignalInfo(
            transport: transport(id.cgID), encoding: .unknown, range: .unknown, hdrSupported: hdr.supported,
            hdrActive: hdr.enabled ?? (hdr.supported == false ? false : nil))
        let url = URL(fileURLWithPath: "/Library/Preferences/com.apple.windowserver.displays.plist")
        guard let data = try? Data(contentsOf: url),
            let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let sets = p["DisplayAnyUserSets"] as? [String: Any], let configs = sets["Configs"] as? [[String: Any]]
        else { return result }
        let online = Set(screens().compactMap { uuid($0.0) })
        let links = configs.compactMap { config -> [String: Int]? in
            guard let entries = config["DisplayConfig"] as? [[String: Any]],
                Set(entries.compactMap { $0["UUID"] as? String }) == online,
                let d = entries.first(where: { $0["UUID"] as? String == id.uuid }),
                let info = d["CurrentInfo"] as? [String: Any], info["Wide"] as? CGFloat == current.logicalSize.width,
                info["High"] as? CGFloat == current.logicalSize.height,
                let hz = info["Hz"] as? Double, abs(hz - Double(current.refreshHz)) < 1,
                let link = d["LinkDescription"] as? [String: Int]
            else { return nil }
            return link
        }
        guard let link = links.first, links.allSatisfy({ $0 == link }) else { return result }
        return decodeLink(link, hdr: result)
    }
    static func decodeLink(_ link: [String: Int], hdr: SignalInfo) -> SignalInfo {
        var result = hdr
        let plistEOTF = link["EOTF"]
        let hdrMismatch =
            (result.hdrActive == false && plistEOTF == 2) || (result.hdrActive == true && plistEOTF == 0)
        result.encoding = [0: .rgb, 1: .ycbcr444, 2: .ycbcr422, 3: .ycbcr420][link["PixelEncoding"] ?? -1] ?? .unknown
        result.range = [1: .full, 0: .limited][link["Range"] ?? -1] ?? .unknown
        if hdrMismatch {
            result.eotf = nil
            result.bitDepth = nil
            result.encoding = .unknown
            result.range = .unknown
        } else {
            result.bitDepth = link["BitDepth"]
            result.eotf = plistEOTF
            if result.hdrActive == nil { result.hdrActive = [0: false, 2: true, 3: true][plistEOTF ?? -1] }
        }
        return result
    }
}
