import Foundation
import CoreGraphics
import AppKit
import Observation

@MainActor
@Observable
final class DisplayTopologyMonitor {
    enum RelativeEdge: String, CaseIterable, Identifiable, Sendable {
        case left
        case right
        case above
        case below

        var id: String { rawValue }

        var title: String {
            switch self {
            case .left: return "左侧"
            case .right: return "右侧"
            case .above: return "上方"
            case .below: return "下方"
            }
        }

        var directionHint: String {
            switch self {
            case .left: return "← 主屏左侧"
            case .right: return "主屏右侧 →"
            case .above: return "↑ 主屏上方"
            case .below: return "↓ 主屏下方"
            }
        }

        var symbolName: String {
            switch self {
            case .left: return "arrow.left"
            case .right: return "arrow.right"
            case .above: return "arrow.up"
            case .below: return "arrow.down"
            }
        }
    }

    struct DisplayRect: Identifiable, Equatable, Sendable {
        enum Kind: Sendable, Equatable { case builtin, external, hyperDisplayIPad }
        var kind: Kind = .external
        var externalUUID: String?
        let id: CGDirectDisplayID
        let name: String
        let bounds: CGRect
        let isMain: Bool
        let isVirtual: Bool
    }

    private final class WeakBox: @unchecked Sendable {
        weak var monitor: DisplayTopologyMonitor?
        init(_ monitor: DisplayTopologyMonitor) {
            self.monitor = monitor
        }
    }

    private(set) var displays: [DisplayRect] = []
    private(set) var virtualDisplayID: CGDirectDisplayID = 0
    private(set) var virtualEdge: RelativeEdge? = nil
    private(set) var spacesHaveSeparateSpaces: Bool? = nil

    @ObservationIgnored var hasPendingDisplayChange: () -> Bool = { false }

    var mainDisplay: DisplayRect? {
        displays.first(where: \.isMain)
    }

    var virtualDisplay: DisplayRect? {
        displays.first(where: \.isVirtual)
    }

    var boundingBox: CGRect {
        guard let first = displays.first else { return .zero }
        return displays.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
    }

    @ObservationIgnored
    private var callbackContext: UnsafeMutableRawPointer?

    init() {
        let box = WeakBox(self)
        let ptr = Unmanaged.passRetained(box).toOpaque()
        callbackContext = ptr
        CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback, ptr)
        refresh()
    }

    deinit {
        if let ptr = callbackContext {
            CGDisplayRemoveReconfigurationCallback(Self.reconfigurationCallback, ptr)
            Unmanaged<WeakBox>.fromOpaque(ptr).release()
            callbackContext = nil
        }
    }

    func setVirtualDisplayID(_ id: CGDirectDisplayID) {
        if virtualDisplayID != id {
            virtualDisplayID = id
        }
        refresh()
    }

    func refresh() {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displayIDs.count), &displayIDs, &count) == .success else {
            return
        }

        var screenNames: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                screenNames[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }

        let activeIDs = displayIDs.prefix(Int(count))
        var nextDisplays: [DisplayRect] = []
        nextDisplays.reserveCapacity(activeIDs.count)

        for id in activeIDs {
            let bounds = CGDisplayBounds(id)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let isMain = CGDisplayIsMain(id) != 0
            let isVirtual = (virtualDisplayID != 0 && id == virtualDisplayID)
            let fallbackName = isVirtual ? "HyperDisplay" : (isMain ? "Mac 主屏" : "外接显示器")
            let name = screenNames[id] ?? fallbackName
            nextDisplays.append(DisplayRect(
                kind: isVirtual ? .hyperDisplayIPad : CGDisplayIsBuiltin(id) != 0 ? .builtin : .external,
                externalUUID: !isVirtual && CGDisplayIsBuiltin(id) == 0 ? ExternalDisplayInspector.uuid(id) : nil,
                id: id,
                name: name,
                bounds: bounds,
                isMain: isMain,
                isVirtual: isVirtual
            ))
        }

        if displays != nextDisplays {
            displays = nextDisplays
        }

        let nextEdge = computeVirtualEdge(from: nextDisplays)
        if virtualEdge != nextEdge {
            virtualEdge = nextEdge
        }

        let nextSeparateSpaces: Bool?
        if let spans = UserDefaults(suiteName: "com.apple.spaces")?.object(forKey: "spans-displays") as? Bool {
            nextSeparateSpaces = !spans
        } else {
            nextSeparateSpaces = nil
        }
        if spacesHaveSeparateSpaces != nextSeparateSpaces {
            spacesHaveSeparateSpaces = nextSeparateSpaces
        }
    }

    /// Repositions the virtual display centered along the chosen edge of the main display
    /// without destroying CGVirtualDisplay or restarting the stream.
    @discardableResult
    func placeVirtualDisplay(at edge: RelativeEdge) -> Bool {
        let virtID = virtualDisplayID
        guard !hasPendingDisplayChange(), virtID != 0 else { return false }

        let mainID = CGMainDisplayID()
        guard mainID != 0, mainID != virtID else { return false }

        let mainBounds = CGDisplayBounds(mainID)
        let virtBounds = CGDisplayBounds(virtID)
        guard mainBounds.width > 0, mainBounds.height > 0,
              virtBounds.width > 0, virtBounds.height > 0 else {
            return false
        }

        let originX: Int32
        let originY: Int32
        switch edge {
        case .left:
            originX = Int32((mainBounds.minX - virtBounds.width).rounded())
            originY = Int32((mainBounds.midY - virtBounds.height / 2.0).rounded())
        case .right:
            originX = Int32(mainBounds.maxX.rounded())
            originY = Int32((mainBounds.midY - virtBounds.height / 2.0).rounded())
        case .above:
            originX = Int32((mainBounds.midX - virtBounds.width / 2.0).rounded())
            originY = Int32((mainBounds.minY - virtBounds.height).rounded())
        case .below:
            originX = Int32((mainBounds.midX - virtBounds.width / 2.0).rounded())
            originY = Int32(mainBounds.maxY.rounded())
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return false
        }

        guard CGConfigureDisplayOrigin(config, virtID, originX, originY) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }

        let completeStatus = CGCompleteDisplayConfiguration(config, .permanently)
        guard completeStatus == .success else {
            return false
        }

        refresh()
        return true
    }

    private func computeVirtualEdge(from list: [DisplayRect]) -> RelativeEdge? {
        guard let main = list.first(where: \.isMain),
              let virt = list.first(where: \.isVirtual) else {
            return nil
        }

        let dx = virt.bounds.midX - main.bounds.midX
        let dy = virt.bounds.midY - main.bounds.midY
        let halfW = max(1.0, (main.bounds.width + virt.bounds.width) / 2.0)
        let halfH = max(1.0, (main.bounds.height + virt.bounds.height) / 2.0)
        let normX = dx / halfW
        let normY = dy / halfH

        if abs(normX) >= abs(normY) {
            return dx < 0 ? .left : .right
        } else {
            // CoreGraphics Y increases downward.
            return dy < 0 ? .above : .below
        }
    }

    private nonisolated static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
        guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
        let box = Unmanaged<WeakBox>.fromOpaque(userInfo).takeUnretainedValue()
        Task { @MainActor in
            box.monitor?.refresh()
        }
    }
}
