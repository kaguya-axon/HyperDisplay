import CoreGraphics
import Foundation

enum HiDPIPath: Equatable, Sendable { case native, skyLightNative, virtualMirror, standard }

struct ExternalDisplayID: Hashable, Sendable, Codable {
    let uuid: String
    var cgID: CGDirectDisplayID
}

struct ExternalDisplaySnapshot: Identifiable, Equatable, Sendable {
    var id: ExternalDisplayID
    var name: String
    var current: ModeSummary
    var tiers: [ClarityTier]
    var refreshRates: [Int]
    var color: ColorState
    var signal: SignalInfo
    var panel: PanelInfo
    var diagnoses: [Diagnosis]
    var isMirrored: Bool
    var lastError: String?
}

struct ModeSummary: Equatable, Sendable {
    var logicalSize: CGSize
    var pixelSize: CGSize
    var refreshHz: Int
    var isHiDPI: Bool
    var path: HiDPIPath
}

struct ClarityTier: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case largeText, balanced, native }
    var id: Kind
    var logicalSize: CGSize
    var variants: [CGSize]
    var isHiDPI: Bool
    var path: HiDPIPath
    var maxHz: HzInfo
    var isAvailable: Bool
    var unavailableReason: String?
    var isCurrent: Bool
    var isRecommended: Bool
}
enum HzInfo: Equatable, Sendable {
    case measured(Int)
    case declared(Int)
    case unknown
}

struct ColorState: Equatable, Sendable {
    var preset: ColorPreset?
    var adjustment: ColorAdjustment
    var isFactory: Bool
    var profileName: String
    var hdrLocksColor: Bool
    var isComparingOriginal: Bool
}
enum ColorPreset: String, CaseIterable, Codable, Sendable { case macMatch, vivid, srgb }
struct ColorAdjustment: Equatable, Sendable, Codable {
    var temperature: Int
    var tint: Int
    var blackLevel: Int
    var vibrance: Int
    static let neutral = ColorAdjustment(temperature: 0, tint: 0, blackLevel: 0, vibrance: 0)
}

struct SignalInfo: Equatable, Sendable {
    enum Encoding: Sendable { case rgb, ycbcr444, ycbcr422, ycbcr420, unknown }
    enum Transport: Sendable { case displayPort, hdmi, unknown }
    var transport: Transport = .unknown
    enum Range: Sendable { case full, limited, unknown }
    var encoding: Encoding
    var range: Range
    var bitDepth: Int?
    var eotf: Int?
    var hdrSupported: Bool?
    var hdrActive: Bool?
}
struct PanelInfo: Equatable, Sendable {
    var physicalSizeMM: CGSize
    var ppi: Double
    var peakNits: Double?
    var srgbCoverage: Double?
    var p3Coverage: Double?
}

enum Diagnosis: Equatable, Sendable {
    case hdrActive, bt2020OverWideICC
    case limitedSignal(SignalInfo.Encoding, SignalInfo.Range)
    case notHiDPI(ppi: Double)
    case factoryColor(wideGamut: Bool)
    case calibrated(ColorPreset?)
    case hiDPIActive(HiDPIPath)
}

struct PendingDisplayChange: Equatable, Sendable {
    enum Kind: Sendable { case clarity, refreshRate, optimize }
    var displayID: ExternalDisplayID
    var kind: Kind
    var from: ModeSummary
    var to: ModeSummary
    var deadline: Date
    var fallbackReason: String?
}
struct StudioSession: Equatable, Sendable {
    var target: ExternalDisplayID
    var reference: CGDirectDisplayID?
}
enum FontSmoothingLevel: Int, CaseIterable, Sendable {
    case off = 0
    case light = 1
    case medium = 2
    case strong = 3
}
struct FontSmoothingState: Equatable, Sendable {
    var current: FontSmoothingLevel?
    var offeredLevels: [FontSmoothingLevel?]
}
struct UndoToken: Hashable, Sendable { let id: UUID }

struct DisplayFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
