import CoreGraphics
import Foundation

@MainActor
final class ExternalDisplayHiDPIEngine {
    private var timeout: Task<Void, Never>?
    private(set) var deadline: ContinuousClock.Instant?
    func arm(_ revert: @escaping @MainActor () -> Void) {
        disarm()
        let end = ContinuousClock.now.advanced(by: .seconds(15))
        deadline = end
        timeout = Task {
            do {
                try await ContinuousClock().sleep(until: end)
                revert()
            } catch {}
        }
    }
    func disarm() {
        timeout?.cancel()
        timeout = nil
        deadline = nil
    }
    func switchMode(
        _ target: DisplayModeChoice, on id: ExternalDisplayID,
        scope: CGConfigureOption, validate: (ExternalDisplayID) throws -> Void
    ) throws {
        try validate(id)
        var ref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&ref) == .success, let ref else { throw DisplayFailure("系统无法开始显示配置事务") }
        let staged: Bool
        if let mode = target.quartz {
            staged = CGConfigureDisplayWithDisplayMode(ref, id.cgID, mode, nil) == .success
        } else {
            staged = PrivateDisplayBridge.stage(ref, id.cgID, target.number)
        }
        guard staged else {
            CGCancelDisplayConfiguration(ref)
            throw DisplayFailure("系统拒绝了此显示模式")
        }
        guard CGCompleteDisplayConfiguration(ref, scope) == .success else { throw DisplayFailure("系统未接受显示配置") }
        try validate(id)
        guard let active = CGDisplayCopyDisplayMode(id.cgID),
            active.ioDisplayModeID == target.number,
            ExternalDisplayInspector.catalog(id.cgID)?.current.summary.logicalSize == target.summary.logicalSize,
            active.pixelWidth * active.pixelHeight
                == Int(target.summary.pixelSize.width * target.summary.pixelSize.height),
            abs(active.refreshRate - Double(target.summary.refreshHz)) <= 0.51
        else {
            throw DisplayFailure("读回的分辨率或刷新率与请求不同")
        }
    }
    static func font() -> FontSmoothingState {
        let raw =
            CFPreferencesCopyValue(
                "AppleFontSmoothing" as CFString, kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? NSNumber
        return FontSmoothingState(
            current: raw.flatMap { FontSmoothingLevel(rawValue: $0.intValue) }, offeredLevels: [.off, nil])
    }
    static func font(_ level: FontSmoothingLevel?) -> Bool {
        CFPreferencesSetValue(
            "AppleFontSmoothing" as CFString, level.map { NSNumber(value: $0.rawValue) },
            kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return CFPreferencesSynchronize(
            kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
}
