import CoreGraphics
import Darwin
import Foundation

/// The descriptions are a private wire format. Require redundant fields and a
/// known public anchor to agree before offering any private mode to the user.
enum PrivateDisplayBridge {
    private static func framework(_ name: String) -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LOCAL | RTLD_LAZY)
    }
    private static let sky = framework("SkyLight")
    private static let core =
        dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LOCAL | RTLD_LAZY)
        ?? framework("CoreDisplay")
    private static func symbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, _: T.Type) -> T? {
        guard let handle, let address = dlsym(handle, name) else { return nil }
        return unsafeBitCast(address, to: T.self)
    }
    private typealias Count = @convention(c) (UInt32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias Describe = @convention(c) (UInt32, Int32, UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Configure = @convention(c) (CGDisplayConfigRef, UInt32, Int32) -> Int32
    private typealias Query = @convention(c) (UInt32) -> Bool
    private typealias SetHDR = @convention(c) (UInt32, Bool) -> Void
    private static let count = symbol(sky, "SLSGetNumberOfDisplayModes", Count.self)
    private static let describe = symbol(sky, "SLSGetDisplayModeDescriptionOfLength", Describe.self)
    private static let configure = symbol(sky, "SLSConfigureDisplayMode", Configure.self)
    private static let supports = symbol(core, "CoreDisplay_Display_SupportsHDRMode", Query.self)
    private static let enabled = symbol(core, "CoreDisplay_Display_IsHDRModeEnabled", Query.self)
    private static let toggle = symbol(core, "CoreDisplay_Display_SetHDRModeEnabled", SetHDR.self)

    private typealias CopyInfo = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private static let copyInfo = symbol(core, "CoreDisplay_DisplayCreateInfoDictionary", CopyInfo.self)
    static func displayInfo(_ id: UInt32) -> [String: Any] {
        copyInfo?(id)?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    static func hdr(_ id: UInt32) -> (supported: Bool?, enabled: Bool?) { (supports?(id), enabled?(id)) }
    static func setHDR(_ value: Bool, _ id: UInt32) throws {
        guard enabled?(id) != value else { return }
        guard supports?(id) == true, let enabled, let toggle else { throw DisplayFailure("系统未提供 HDR 开关") }
        toggle(id, value)
        if waitForHDR(value, id: id, enabled: enabled, timeout: 2.5) { return }
        // macOS WindowServer can ignore an HDR-on request when the display remains on the exact
        // same mode ID after a prior SDR custom-ICC session. Briefly bouncing to another refresh
        // rate at the same resolution forces a fresh link/pipe negotiation without changing geometry.
        if value, bounceRefreshRateForHDR(id: id, enabled: enabled, toggle: toggle) { return }
        guard enabled(id) == value else { throw DisplayFailure("HDR 状态未通过读回核验") }
    }
    private static func waitForHDR(_ target: Bool, id: UInt32, enabled: Query, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if enabled(id) == target { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return enabled(id) == target
    }
    private static func bounceRefreshRateForHDR(id: UInt32, enabled: Query, toggle: SetHDR) -> Bool {
        guard let original = CGDisplayCopyDisplayMode(id) else { return false }
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
        guard let alternate = modes.first(where: {
            $0.isUsableForDesktopGUI()
                && $0.ioFlags & 3 == 3
                && $0.width == original.width
                && $0.height == original.height
                && $0.pixelWidth == original.pixelWidth
                && $0.pixelHeight == original.pixelHeight
                && abs($0.refreshRate - original.refreshRate) >= 1.0
        }) else { return false }
        func applyMode(_ mode: CGDisplayMode) -> Bool {
            var ref: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&ref) == .success, let ref else { return false }
            guard CGConfigureDisplayWithDisplayMode(ref, id, mode, nil) == .success else {
                CGCancelDisplayConfiguration(ref)
                return false
            }
            return CGCompleteDisplayConfiguration(ref, .forAppOnly) == .success
        }
        guard applyMode(alternate) else { return false }
        defer { _ = applyMode(original) }
        Thread.sleep(forTimeInterval: 0.5)
        toggle(id, true)
        guard waitForHDR(true, id: id, enabled: enabled, timeout: 2.0) else { return false }
        guard applyMode(original) else { return false }
        return waitForHDR(true, id: id, enabled: enabled, timeout: 1.5)
    }
    static func stage(_ config: CGDisplayConfigRef, _ id: UInt32, _ number: Int32) -> Bool {
        configure?(config, id, number) == 0
    }
    static func hiddenModes(_ id: UInt32, anchor: CGDisplayMode) -> [DisplayModeChoice] {
        #if arch(arm64)
            guard (15...27).contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
                let count, let describe, configure != nil
            else { return [] }
            var total: Int32 = 0
            guard count(id, &total) == 0, (1...8192).contains(total) else { return [] }
            var choices = [DisplayModeChoice]()
            var anchored = false
            for index in 0..<total {
                var words = [UInt32](repeating: 0, count: 53)
                let ok = words.withUnsafeMutableBytes { describe(id, index, $0.baseAddress!, 0xD4) == 0 }
                guard ok, words[0] == UInt32(index), words[49] == words[0], words[46] == 212,
                    (1...16).contains(words[4])
                else { continue }
                let width = words[2]
                let height = words[3]
                let hz = words[9] & 0xffff
                let density = Float(bitPattern: words[52])
                guard (1...32768).contains(width), (1...32768).contains(height),
                    density == 1 || density == 2,
                    words[50] == width * UInt32(density), words[51] == height * UInt32(density)
                else { continue }
                if index == anchor.ioDisplayModeID, width == anchor.width, height == anchor.height,
                    words[50] == anchor.pixelWidth, words[51] == anchor.pixelHeight,
                    words[48] == anchor.ioFlags
                {
                    anchored = true
                }
                guard words[48] & 0x0020_0003 == 0x0020_0003, density == 2, (1...2000).contains(hz) else { continue }
                choices.append(
                    .init(
                        number: index, quartz: nil,
                        summary: .init(
                            logicalSize: CGSize(width: Int(width), height: Int(height)),
                            pixelSize: CGSize(width: Int(words[50]), height: Int(words[51])),
                            refreshHz: Int(hz), isHiDPI: true, path: .skyLightNative)))
            }
            return anchored ? choices : []
        #else
            return []
        #endif
    }
}
