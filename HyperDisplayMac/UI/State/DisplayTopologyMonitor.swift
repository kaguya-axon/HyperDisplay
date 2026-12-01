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
        enum Kind: Sendable, Equatable { case builtin, external, hyperDisplayIPad, hiDPICanvas }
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
        let ids = ExternalDisplayInspector.onlineIDs()
        let names = Dictionary(uniqueKeysWithValues: ExternalDisplayInspector.screens().map { ($0.0,$0.1.localizedName) })
        let destinations = ids.filter { ExternalVirtualCanvasEngine.isCanvas(CGDisplayMirrorsDisplay($0)) }
        var nextDisplays: [DisplayRect] = []
        for id in ids {
            let source = CGDisplayMirrorsDisplay(id)
            let canvas = ExternalVirtualCanvasEngine.isCanvas(id)
            if canvas && destinations.contains(where:{ CGDisplayMirrorsDisplay($0) == id }) { continue }
            let managedMirror = destinations.contains(id)
            guard managedMirror || (source == 0 && CGDisplayIsActive(id) != 0) else { continue }
            let geometry = managedMirror ? source : id
            let bounds = CGDisplayBounds(geometry)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let isVirtual = id == virtualDisplayID || (CGDisplayVendorNumber(id) == 0x1337 && CGDisplayModelNumber(id) == 0x1200)
            let kind: DisplayRect.Kind = isVirtual ? .hyperDisplayIPad : canvas ? .hiDPICanvas : CGDisplayIsBuiltin(id) != 0 ? .builtin : .external
            let uuid = kind == .external ? ExternalDisplayInspector.uuid(id) : nil
            let cached = uuid.flatMap { key in displays.first { $0.externalUUID == key }?.name }
            let product = managedMirror ? PrivateDisplayBridge.displayInfo(id)["DisplayProductName"] as? [String:String] : nil
            let name = product?["en_US"] ?? cached ?? names[id] ?? (isVirtual ? "HyperDisplay" : kind == .builtin ? "Mac 主屏" : "外接显示器")
            nextDisplays.append(DisplayRect(kind:kind,externalUUID:uuid,id:id,name:name,bounds:bounds,
                isMain:CGDisplayIsMain(geometry) != 0 || CGDisplayIsMain(id) != 0,isVirtual:isVirtual))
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

        // A process-owned mirror source disappears on exit. Persisting the whole
        // arrangement while it is present would save that transient display too.
        let hasCanvas = ExternalDisplayInspector.onlineIDs().contains(where: ExternalVirtualCanvasEngine.isCanvas)
        let completeStatus = CGCompleteDisplayConfiguration(config, hasCanvas ? .forAppOnly : .permanently)
        guard completeStatus == .success else {
            return false
        }

        refresh()
        return true
    }

    private func computeVirtualEdge(from list: [DisplayRect]) -> RelativeEdge? {
        guard let main = list.first(where: \.isMain),
              let virt = list.first(where: { $0.kind == .hyperDisplayIPad }) else {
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
