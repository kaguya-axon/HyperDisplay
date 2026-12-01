import AppKit

/// A process-owned mirror source for one physical output. No USB or streaming resources are shared.
@MainActor
final class ExternalVirtualCanvasEngine {
    struct Session {
        let display: CGVirtualDisplay
        let physical: ExternalDisplayInspector.Catalog
        let selected: DisplayModeChoice
        var measuredHz: Int?
    }
    private(set) var sessions = [ExternalDisplayID: Session]()
    private let queue = DispatchQueue(label: "com.hyperdisplay.external.canvas")
    var mirrorSources: [ExternalDisplayID: UInt32] { sessions.mapValues { $0.display.displayID } }

    static func isCanvas(_ id: UInt32) -> Bool {
        id != 0 && CGDisplayVendorNumber(id) == 0x1337 && CGDisplayModelNumber(id) == 0x1201
    }
    func isMirroring(_ id: ExternalDisplayID) -> Bool {
        guard let session = sessions[id], ExternalDisplayInspector.uuid(id.cgID) == id.uuid else { return false }
        return CGDisplayMirrorsDisplay(id.cgID) == session.display.displayID
    }
    func recordRate(_ hz: Int, on id: ExternalDisplayID, source: UInt32) {
        guard sessions[id]?.display.displayID == source, isMirroring(id) else { return }
        sessions[id]?.measuredHz = hz
    }
    func verify(_ id: ExternalDisplayID, choice: DisplayModeChoice) throws {
        guard let session = sessions[id], isMirroring(id),
            let mode = CGDisplayCopyDisplayMode(session.display.displayID),
            mode.width == Int(choice.summary.logicalSize.width), mode.height == Int(choice.summary.logicalSize.height),
            mode.pixelWidth == mode.width * 2, mode.pixelHeight == mode.height * 2
        else {
            throw DisplayFailure("系统未确认外接屏的 2× 镜像画布")
        }
    }
    func activate(_ choice: DisplayModeChoice, on id: ExternalDisplayID, catalog: ExternalDisplayInspector.Catalog)
        throws
    {
        guard choice.summary.path == .virtualMirror,
            catalog.modes.contains(where: {
                $0.summary.path == .virtualMirror && $0.summary.logicalSize == choice.summary.logicalSize
            }),
            sessions[id] == nil, CGDisplayIsInMirrorSet(id.cgID) == 0,
            ExternalDisplayInspector.uuid(id.cgID) == id.uuid
        else { throw DisplayFailure("当前连接无法创建独立画布") }
        let size = choice.summary.logicalSize
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.name = "HyperDisplay HiDPI"
        descriptor.queue = queue
        descriptor.vendorID = 0x1337
        descriptor.productID = 0x1201
        descriptor.serialNum = max(1, id.uuid.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 })
        descriptor.maxPixelsWide = UInt32(size.width) * 2
        descriptor.maxPixelsHigh = UInt32(size.height) * 2
        let physical = CGDisplayScreenSize(id.cgID)
        let portrait = size.height > size.width
        let mm =
            physical.width > 0 && physical.height > 0
            ? physical : CGSize(width: size.width * 25.4 / 110, height: size.height * 25.4 / 110)
        descriptor.sizeInMillimeters =
            (mm.height > mm.width) == portrait ? mm : CGSize(width: mm.height, height: mm.width)
        let gamut = ExternalDisplayInspector.panel(id.cgID).0 ?? .srgb
        descriptor.redPrimary = CGPoint(x: gamut.red.x, y: gamut.red.y)
        descriptor.greenPrimary = CGPoint(x: gamut.green.x, y: gamut.green.y)
        descriptor.bluePrimary = CGPoint(x: gamut.blue.x, y: gamut.blue.y)
        descriptor.whitePoint = CGPoint(x: gamut.white.x, y: gamut.white.y)
        let origin = CGDisplayBounds(id.cgID).origin
        guard let display = CGVirtualDisplay(descriptor: descriptor) else { throw DisplayFailure("系统无法分配此尺寸的虚拟画布") }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        let declared = catalog.current.summary.refreshHz
        let hz = declared > 0 ? min(120, declared) : 60
        settings.modes = [
            CGVirtualDisplayMode(width: UInt32(size.width), height: UInt32(size.height), refreshRate: Double(hz))
        ]
        guard display.apply(settings) else { throw DisplayFailure("系统未接受虚拟画布尺寸") }
        let source = display.displayID
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let available = CGDisplayCopyAllDisplayModes(source, options) as? [CGDisplayMode] ?? []
        guard
            let mode = available.first(where: {
                $0.width == Int(size.width) && $0.height == Int(size.height) && $0.pixelWidth == Int(size.width) * 2
                    && $0.pixelHeight == Int(size.height) * 2
            })
        else {
            throw DisplayFailure("虚拟屏未提供所需的 2× 模式")
        }
        // Retain before the first mirror transaction, including readback failures.
        sessions[id] = Session(display: display, physical: catalog, selected: choice)
        do {
            guard CGDisplayIsOnline(id.cgID) != 0, ExternalDisplayInspector.uuid(id.cgID) == id.uuid,
                CGDisplayIsInMirrorSet(id.cgID) == 0
            else { throw DisplayFailure("目标屏连接已改变") }
            try transaction { config in
                CGConfigureDisplayWithDisplayMode(config, source, mode, nil) == .success
                    && CGConfigureDisplayOrigin(config, source, Int32(origin.x), Int32(origin.y)) == .success
                    && CGConfigureDisplayMirrorOfDisplay(config, id.cgID, source) == .success
            }
            try verify(id, choice: choice)
        } catch {
            try detach(id)
            throw error
        }
    }

    func detach(_ id: ExternalDisplayID) throws {
        guard let session = sessions[id] else { return }
        // A disconnected sink has already left the mirror set. Never send an
        // unmirror command to a new display which reused its numeric ID.
        if CGDisplayIsOnline(id.cgID) != 0, ExternalDisplayInspector.uuid(id.cgID) == id.uuid,
            CGDisplayMirrorsDisplay(id.cgID) == session.display.displayID
        {
            try transaction { CGConfigureDisplayMirrorOfDisplay($0, id.cgID, kCGNullDirectDisplay) == .success }
            guard CGDisplayMirrorsDisplay(id.cgID) != session.display.displayID else {
                throw DisplayFailure("系统尚未解除画布镜像")
            }
        }
        sessions.removeValue(forKey: id)
    }

    private func transaction(_ stage: (CGDisplayConfigRef) -> Bool) throws {
        var ref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&ref) == .success, let ref else { throw DisplayFailure("无法开始镜像事务") }
        guard stage(ref) else {
            CGCancelDisplayConfiguration(ref)
            throw DisplayFailure("系统拒绝了镜像配置")
        }
        guard CGCompleteDisplayConfiguration(ref, .forAppOnly) == .success else { throw DisplayFailure("镜像配置提交失败") }
    }
}
