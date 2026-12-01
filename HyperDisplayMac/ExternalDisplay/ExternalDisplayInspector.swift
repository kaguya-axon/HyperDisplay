import AppKit
import ColorSync
import IOKit

struct DisplayModeChoice {
    let number: Int32
    let quartz: CGDisplayMode?
    let summary: ModeSummary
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
    static func targets(excluding virtual: UInt32?) -> [(ExternalDisplayID, String)] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [UInt32](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        let named = Dictionary(uniqueKeysWithValues: screens())
        return ids.prefix(Int(count)).compactMap { id -> (ExternalDisplayID, String)? in
            let vendor = CGDisplayVendorNumber(id)
            guard id != virtual, CGDisplayIsBuiltin(id) == 0, vendor != 0,
                !(vendor == 0x1337 && CGDisplayModelNumber(id) == 0x1200),
                CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay, let name = named[id]?.localizedName,
                !["sidecar", "airplay", "hyperdisplay"].contains(where: name.lowercased().contains),
                let uuid = uuid(id)
            else { return nil }
            return (.init(uuid: uuid, cgID: id), name)
        }.sorted { CGDisplayBounds($0.0.cgID).minX < CGDisplayBounds($1.0.cgID).minX }
    }
    static func catalog(_ id: UInt32) -> (current: DisplayModeChoice, modes: [DisplayModeChoice], native: CGSize)? {
        guard let active = CGDisplayCopyDisplayMode(id) else { return nil }
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let publicModes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? [])
            .filter { $0.isUsableForDesktopGUI() && $0.ioFlags & 3 == 3 }
        let native = publicModes.first { $0.ioFlags & 0x0200_0000 != 0 && $0.pixelWidth == $0.width }
        let size = native.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        let numbers = Set(publicModes.map(\.ioDisplayModeID))
        let hidden = PrivateDisplayBridge.hiddenModes(id, anchor: active).filter {
            let s = $0.summary.logicalSize
            return !numbers.contains($0.number) && size.height > 0
                && abs(s.width / s.height - size.width / size.height) < 0.012
        }
        return (
            hidden.first { $0.number == active.ioDisplayModeID } ?? DisplayModeChoice(active),
            publicModes.map(DisplayModeChoice.init) + hidden, size
        )
    }
    static func tiers(_ modes: [DisplayModeChoice], native: CGSize, current: ModeSummary) -> [ClarityTier] {
        let summaries = modes.map(\.summary)
        let half = CGSize(width: native.width / 2, height: native.height / 2)
        var tiers = [ClarityTier.Kind.largeText, .balanced, .native].map { kind in
            var candidates = summaries.filter { m in
                switch kind {
                case .largeText: return m.isHiDPI && m.logicalSize == half
                case .native: return !m.isHiDPI && m.logicalSize == native
                case .balanced:
                    return m.isHiDPI
                        && [
                            CGSize(width: 1600, height: 900), CGSize(width: 1920, height: 1080),
                            CGSize(width: 2048, height: 1152), CGSize(width: 2560, height: 1440),
                        ].contains(m.logicalSize)
                }
            }
            if kind == .balanced && candidates.isEmpty {
                candidates = summaries.filter { $0.isHiDPI && $0.logicalSize == half }
            }
            func rank(_ mode: ModeSummary) -> Int {
                let priority = [2048, 1920, 1600, 2560].firstIndex(of: Int(mode.logicalSize.width)) ?? 4
                return (mode.refreshHz >= 120 ? 100000 : 0) - priority * 3000 + mode.refreshHz
            }
            let preferred = candidates.max { rank($0) < rank($1) }
            let sizes = Set(candidates.map { Int($0.logicalSize.width) }).sorted().compactMap { w in
                candidates.first { Int($0.logicalSize.width) == w }?.logicalSize
            }
            let hz = preferred?.refreshHz ?? 0
            return ClarityTier(
                id: kind, logicalSize: preferred?.logicalSize ?? .zero, variants: sizes,
                isHiDPI: kind != .native, path: preferred?.path ?? .standard,
                maxHz: hz > 0 ? .declared(hz) : .unknown, isAvailable: preferred != nil,
                unavailableReason: preferred == nil ? "系统未提供匹配模式" : nil,
                isCurrent: candidates.contains(current), isRecommended: kind == .balanced && hz >= 120)
        }
        if !tiers.contains(where: { $0.isRecommended }),
            let large = tiers.firstIndex(where: { $0.id == .largeText && $0.isAvailable })
        {
            tiers[large].isRecommended = true
        }
        return tiers
    }

    static func panel(_ id: UInt32) -> (PanelGamut?, Double?) {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &iterator)
                == KERN_SUCCESS
        else { return (nil, nil) }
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
                p["SerialNumber"] as? UInt32 == CGDisplaySerialNumber(id),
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
        return matches.count == 1 ? matches[0] : (nil, nil)
    }

    static func signal(_ id: ExternalDisplayID, current: ModeSummary) -> SignalInfo {
        let hdr = PrivateDisplayBridge.hdr(id.cgID)
        var result = SignalInfo(
            encoding: .unknown, range: .unknown, hdrSupported: hdr.supported, hdrActive: hdr.enabled)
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
        let plistEOTF = link["EOTF"]
        let hdrMismatch =
            (result.hdrActive == false && plistEOTF == 2) || (result.hdrActive == true && plistEOTF == 0)
        result.encoding = [0: .rgb, 1: .ycbcr444, 2: .ycbcr422, 3: .ycbcr420][link["PixelEncoding"] ?? -1] ?? .unknown
        result.range = [1: .full, 0: .limited][link["Range"] ?? -1] ?? .unknown
        if hdrMismatch {
            result.eotf = result.hdrActive == false ? 0 : nil
            result.bitDepth = nil
        } else {
            result.bitDepth = link["BitDepth"]
            result.eotf = plistEOTF
        }
        return result
    }
}
