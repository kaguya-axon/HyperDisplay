import ColorSync
import Foundation
import simd

typealias XY = SIMD2<Double>
private typealias Vector = SIMD3<Double>
struct PanelGamut {
    var red, green, blue, white: XY
    static let p3 = PanelGamut(
        red: XY(0.68, 0.32), green: XY(0.265, 0.69), blue: XY(0.15, 0.06), white: XY(0.3127, 0.329))
    static let srgb = PanelGamut(red: XY(0.64, 0.33), green: XY(0.30, 0.60), blue: XY(0.15, 0.06), white: p3.white)
    var validated: PanelGamut? {
        let points = [red, green, blue, white]
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.x + $0.y <= 1.0001 }),
            (0.55..<0.75).contains(red.x), (0.22..<0.43).contains(red.y),
            (0.15..<0.38).contains(green.x), (0.55..<0.82).contains(green.y),
            (0.10..<0.23).contains(blue.x), (0.015..<0.16).contains(blue.y),
            (0.25..<0.40).contains(white.x), (0.25..<0.42).contains(white.y), area > 0.06
        else { return nil }
        return self
    }
    var wideGamut: Bool { (coverage(of: .p3) ?? 0) >= 0.85 }
    var area: Double {
        let a = red - blue
        let b = green - blue
        return abs(a.x * b.y - a.y * b.x) / 2
    }
    /// Fraction of the reference xy triangle inside this EDID triangle.
    func coverage(of reference: PanelGamut) -> Double? {
        func cross(_ u: XY, _ v: XY) -> Double { u.x * v.y - u.y * v.x }
        guard area > 0, reference.area > 0 else { return nil }
        let boundary = [red, green, blue]
        let winding: Double = cross(green - red, blue - red) >= 0 ? 1 : -1
        var polygon = [reference.red, reference.green, reference.blue]
        for i in boundary.indices {
            guard var previous = polygon.last else { return 0 }
            let origin = boundary[i]
            let edge = boundary[(i + 1) % 3] - origin
            func distance(_ p: XY) -> Double { winding * cross(edge, p - origin) }
            var clipped: [XY] = []
            for point in polygon {
                let previousDistance = distance(previous)
                let currentDistance = distance(point)
                if (previousDistance >= 0) != (currentDistance >= 0) {
                    clipped.append(
                        previous + (point - previous) * (previousDistance / (previousDistance - currentDistance)))
                }
                if currentDistance >= 0 { clipped.append(point) }
                previous = point
            }
            polygon = clipped
        }
        var twiceArea = 0.0
        for i in polygon.indices { twiceArea += cross(polygon[i], polygon[(i + 1) % polygon.count]) }
        return min(1, abs(twiceArea) / (2 * reference.area))
    }

}

extension Data {
    fileprivate mutating func word<T: FixedWidthInteger>(_ value: T) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
    fileprivate mutating func fixed(_ value: Double) { word(Int32((value * 65536).rounded())) }
    fileprivate mutating func pad() { while count % 4 != 0 { append(0) } }
    fileprivate mutating func ascii(_ text: String) { append(contentsOf: text.utf8) }
}

struct ICCProfileBuilder {
    private let matrix: simd_double3x3
    private let adaptation: simd_double3x3
    private let gains: Vector
    private let contrast: Double
    private let preset: ColorPreset
    private static let d50 = Vector(0.9642, 1, 0.8249)
    private static func xyz(_ p: XY) -> Vector { Vector(p.x / p.y, 1, (1 - p.x - p.y) / p.y) }

    // Offset the measured reference white along the daylight locus in mired,
    // then along its normal in CIE 1960 UCS.
    private static func daylightUV(_ mired: Double) -> XY {
        let t = 1e6 / mired
        let x =
            t <= 7000
            ? -4.607e9 / pow(t, 3) + 2.9678e6 / pow(t, 2) + 99.11 / t + 0.244063
            : -2.0064e9 / pow(t, 3) + 1.9018e6 / pow(t, 2) + 247.48 / t + 0.23704
        return uv(XY(x, -3 * x * x + 2.87 * x - 0.275))
    }
    private static func uv(_ p: XY) -> XY {
        XY(4 * p.x, 6 * p.y) / (-2 * p.x + 12 * p.y + 3)
    }
    private static func adjustment(_ value: Int) -> Double { Double(max(-50, min(50, value))) / 50 }

    init(preset: ColorPreset, adjustment a: ColorAdjustment, panel: PanelGamut?, referenceWhite: XY?) throws {
        self.preset = preset
        let base = preset == .srgb ? PanelGamut.srgb : panel?.validated ?? .srgb
        let requestedScale =
            (preset == .vivid ? (base.wideGamut ? 0.90 : 0.96) : 1) - Self.adjustment(a.vibrance) * 0.09
        // Stop expanding at the boundary of the xy chromaticity triangle.
        // Permit the one-LSB rounding error of fixed-point EDID coordinates.
        var maxScale = Double.infinity
        for p in [base.red, base.green, base.blue] {
            let delta = p - base.white
            for (origin, change) in [
                (base.white.x, delta.x), (base.white.y, delta.y),
                (1 - base.white.x - base.white.y, -delta.x - delta.y),
            ] where change < 0 {
                maxScale = min(maxScale, (origin + 1.0 / 65536) / (-change))
            }
        }
        let k = min(requestedScale, maxScale)
        func basis(_ k: Double) throws -> simd_double3x3 {
            let points = [base.red, base.green, base.blue].map { base.white + k * ($0 - base.white) }
            guard
                ([base.white] + points).allSatisfy({
                    $0.x.isFinite && $0.y.isFinite && $0.y > 0.005 && $0.x > 0 && $0.x < 0.95 && $0.y < 0.95
                        && $0.x + $0.y <= 1.0001
                })
            else { throw DisplayFailure("原色色度无效") }
            let u = simd_double3x3(columns: (Self.xyz(points[0]), Self.xyz(points[1]), Self.xyz(points[2])))
            let weights = u.inverse * Self.xyz(base.white)
            guard abs(u.determinant) > 0.001, weights.min() > 0.001 else { throw DisplayFailure("面板色彩矩阵不可逆") }
            let m = u * simd_double3x3(diagonal: weights)
            func norm(_ v: simd_double3x3) -> Double {
                (simd_abs(v.columns.0) + simd_abs(v.columns.1) + simd_abs(v.columns.2)).max()
            }
            guard norm(m) * norm(m.inverse) < 200 else { throw DisplayFailure("面板色彩矩阵不稳定") }
            return m
        }
        let physical = try basis(1)
        let white = preset == .macMatch ? referenceWhite ?? PanelGamut.p3.white : base.white
        let mid = 1e6 / 6504.0
        let mired = mid + Self.adjustment(a.temperature) * 60
        let tangent = simd_normalize(Self.daylightUV(mired + 1) - Self.daylightUV(mired - 1))
        let uv =
            Self.uv(white) + Self.daylightUV(mired) - Self.daylightUV(mid) + XY(-tangent.y, tangent.x)
            * Self.adjustment(a.tint) * 0.009
        let xy = XY(3 * uv.x, 2 * uv.y) / (2 * uv.x - 8 * uv.y + 4)
        let gain = physical.inverse * Self.xyz(xy)
        guard gain.min() > 0, gain.max().isFinite else { throw DisplayFailure("参考白点超出面板色域") }
        gains = gain / gain.max()
        contrast = Self.adjustment(a.blackLevel) * 0.55 + (preset == .vivid ? 0.12 : 0)
        let bradford = simd_double3x3(rows: [
            Vector(0.8951, 0.2664, -0.1614), Vector(-0.7502, 1.7135, 0.0367), Vector(0.0389, -0.0685, 1.0296),
        ])
        let calibrated = try basis(k) * simd_double3x3(diagonal: gains)
        let w = calibrated * Vector(repeating: 1)
        adaptation =
            bradford.inverse * simd_double3x3(diagonal: (bradford * Self.d50) / (bradford * (w / w.y))) * bradford
        matrix = adaptation * calibrated * (1 / w.y)
    }

    func table(count: Int) -> [[Float]] {
        (0..<3).map { channel in
            (0..<count).map { i in
                let x = Double(i) / Double(count - 1)
                let tone = x + contrast * x * (1 - x) * (2 * x - 1)
                let linear = tone <= 0.04045 ? tone / 12.92 : pow((tone + 0.055) / 1.055, 2.4)
                let v = gains[channel] * linear
                return Float(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
            }
        }
    }

    func profile() throws -> Data {
        func tag(_ type: String) -> Data { Data(type.utf8) + Data(count: 4) }
        func xyz(_ v: Vector) -> Data {
            var d = tag("XYZ ")
            for i in 0..<3 { d.fixed(v[i]) }
            return d
        }
        var desc = tag("desc")
        let name = "HyperDisplay " + preset.rawValue + "\0"
        desc.word(UInt32(name.utf8.count))
        desc.ascii(name)
        desc.append(Data(count: 78))
        var copyright = tag("text")
        copyright.ascii("HyperDisplay\0")
        var curve = tag("curv")
        curve.word(UInt32(1024))
        for i in 0..<1024 {
            let x = Double(i) / 1023
            let linear = x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            curve.word(UInt16((65535 * linear).rounded()))
        }
        var chad = tag("sf32")
        for row in 0..<3 { for col in 0..<3 { chad.fixed(adaptation[col][row]) } }
        var vcgt = tag("vcgt")
        vcgt.word(UInt32(0))
        for n: UInt16 in [3, 1024, 2] { vcgt.word(n) }
        for channel in table(count: 1024) {
            for y in channel { vcgt.word(UInt16((min(1, max(0, y)) * 65535).rounded())) }
        }
        let tags = [
            ("desc", desc), ("cprt", copyright), ("wtpt", xyz(Self.d50)),
            ("rXYZ", xyz(matrix.columns.0)), ("gXYZ", xyz(matrix.columns.1)), ("bXYZ", xyz(matrix.columns.2)),
            ("rTRC", curve), ("gTRC", curve), ("bTRC", curve), ("chad", chad), ("vcgt", vcgt),
        ]
        var d = Data(count: 8)
        d.word(UInt32(0x0240_0000))
        d.ascii("mntrRGB XYZ ")
        let utc = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: Date())
        for n in [utc.year, utc.month, utc.day, utc.hour, utc.minute, utc.second] { d.word(UInt16(n ?? 0)) }
        d.ascii("acspAPPL")
        d.append(Data(count: 20))
        d.word(UInt32(1))
        for i in 0..<3 { d.fixed(Self.d50[i]) }
        d.append(Data(count: 128 - d.count))
        d.word(UInt32(tags.count))
        let start = 132 + 12 * tags.count
        var payload = Data()
        for (key, value) in tags {
            d.ascii(key)
            d.word(UInt32(start + payload.count))
            d.word(UInt32(value.count))
            payload += value
            payload.pad()
        }
        d += payload
        var size = Data()
        size.word(UInt32(d.count))
        d.replaceSubrange(0..<4, with: size)
        var error: Unmanaged<CFError>?
        var warning: Unmanaged<CFError>?
        defer {
            error?.release()
            warning?.release()
        }
        guard let profile = ColorSyncProfileCreate(d as CFData, &error)?.takeRetainedValue(),
            ColorSyncProfileVerify(profile, &error, &warning), error == nil, warning == nil
        else {
            throw DisplayFailure("ColorSync 未通过描述文件验证")
        }
        return d
    }
}
