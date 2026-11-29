import Foundation

public enum DeviceClass: String, Equatable, Sendable {
    case proAdvanced
    case proStandard
}

public enum StreamScene: String, CaseIterable, Identifiable, Equatable, Sendable {
    case auto
    case lowLatency
    case maxQuality

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "自动最优"
        case .lowLatency: return "超低延迟"
        case .maxQuality: return "极致画质"
        }
    }

    public var subtitle: String {
        switch self {
        case .auto: return "按 iPad 芯片自动平衡文字锐度与低延迟"
        case .lowLatency: return "降低编码与传输负担，优先跟手响应"
        case .maxQuality: return "提高目标码率，优先细字与色彩还原"
        }
    }
}

public struct SceneRecommendation: Equatable, Sendable {
    public let codec: CodecProfileMode
    public let bitrateMbps: Int
    public let fps: Int
    public let prioritizeSpeed: Bool

    public init(codec: CodecProfileMode, bitrateMbps: Int, fps: Int, prioritizeSpeed: Bool) {
        self.codec = codec
        self.bitrateMbps = bitrateMbps
        self.fps = fps
        self.prioritizeSpeed = prioritizeSpeed
    }
}

public struct DeviceProfile: Equatable, Sendable {
    public let deviceClass: DeviceClass
    public let marketingName: String
    public let supportsHEVC42210: Bool
    public let maxRefreshRate: Int
    public let modelIdentifier: String

    public init(
        deviceClass: DeviceClass,
        marketingName: String,
        supportsHEVC42210: Bool,
        maxRefreshRate: Int,
        modelIdentifier: String
    ) {
        self.deviceClass = deviceClass
        self.marketingName = marketingName
        self.supportsHEVC42210 = supportsHEVC42210
        self.maxRefreshRate = maxRefreshRate
        self.modelIdentifier = modelIdentifier
    }

    public var availableCodecs: [CodecProfileMode] {
        supportsHEVC42210 ? [.hevc42210, .hevc10, .hevc8] : [.hevc10, .hevc8]
    }

    public static func make(from hello: ClientHello?) -> DeviceProfile {
        guard let hello else {
            return DeviceProfile(
                deviceClass: .proStandard,
                marketingName: "iPad",
                supportsHEVC42210: false,
                maxRefreshRate: 120,
                modelIdentifier: ""
            )
        }
        let supports422 = hello.supportsHEVC42210
        let deviceClass: DeviceClass = supports422 ? .proAdvanced : .proStandard
        let safeMaxRefresh = hello.maxRefreshRate > 0 ? hello.maxRefreshRate : 60
        return DeviceProfile(
            deviceClass: deviceClass,
            marketingName: marketingName(modelIdentifier: hello.modelIdentifier),
            supportsHEVC42210: supports422,
            maxRefreshRate: safeMaxRefresh,
            modelIdentifier: hello.modelIdentifier
        )
    }

    public static func marketingName(modelIdentifier: String) -> String {
        switch modelIdentifier {
        // M4 iPad Pro (11" / 13")
        case "iPad16,3", "iPad16,4", "iPad16,5", "iPad16,6":
            return "M4 iPad Pro"
        // M2 iPad Pro (11" / 12.9")
        case "iPad14,3", "iPad14,4", "iPad14,5", "iPad14,6":
            return "M2 iPad Pro"
        // M1 iPad Pro (11" / 12.9")
        case "iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7",
             "iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11":
            return "M1 iPad Pro"
        // M3 iPad Air (11" / 13")
        case "iPad15,3", "iPad15,4", "iPad15,5", "iPad15,6":
            return "M3 iPad Air"
        // M2 iPad Air (11" / 13")
        case "iPad14,8", "iPad14,9", "iPad14,10", "iPad14,11":
            return "M2 iPad Air"
        // M1 iPad Air (5th gen)
        case "iPad13,16", "iPad13,17":
            return "M1 iPad Air"
        // iPad mini (A17 Pro / 6th / 5th gen)
        case "iPad16,1", "iPad16,2", "iPad14,1", "iPad14,2", "iPad11,1", "iPad11,2":
            return "iPad mini"
        // Pre-M1 iPad Pro (A12X / A12Z)
        case "iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4",
             "iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8",
             "iPad8,9", "iPad8,10", "iPad8,11", "iPad8,12":
            return "iPad Pro"
        // Pre-M1 iPad Air (4th gen)
        case "iPad13,1", "iPad13,2":
            return "iPad Air"
        default:
            return "iPad"
        }
    }

    public func allows(_ codec: CodecProfileMode) -> Bool {
        switch codec {
        case .hevc42210: return supportsHEVC42210
        case .hevc10, .hevc8: return true
        }
    }

    public func clamp(_ codec: CodecProfileMode) -> CodecProfileMode {
        allows(codec) ? codec : .hevc10
    }

    public func recommended(for scene: StreamScene) -> SceneRecommendation {
        let fps = min(120, max(60, maxRefreshRate))
        switch deviceClass {
        case .proAdvanced:
            switch scene {
            case .auto:
                return SceneRecommendation(codec: .hevc42210, bitrateMbps: 260, fps: fps, prioritizeSpeed: true)
            case .lowLatency:
                return SceneRecommendation(codec: .hevc10, bitrateMbps: 180, fps: fps, prioritizeSpeed: true)
            case .maxQuality:
                return SceneRecommendation(codec: .hevc42210, bitrateMbps: 420, fps: fps, prioritizeSpeed: true)
            }
        case .proStandard:
            switch scene {
            case .auto:
                return SceneRecommendation(codec: .hevc10, bitrateMbps: 200, fps: fps, prioritizeSpeed: true)
            case .lowLatency:
                return SceneRecommendation(codec: .hevc10, bitrateMbps: 160, fps: fps, prioritizeSpeed: true)
            case .maxQuality:
                return SceneRecommendation(codec: .hevc10, bitrateMbps: 300, fps: fps, prioritizeSpeed: true)
            }
        }
    }
}
