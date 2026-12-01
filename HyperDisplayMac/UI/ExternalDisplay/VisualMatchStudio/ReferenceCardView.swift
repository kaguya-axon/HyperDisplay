import SwiftUI

/// Static reference card rendered identically on the reference and target displays. Every patch
/// uses an explicit colour space (no theme colours), so ColorSync maps the same intent through each
/// display's profile and any visible difference is the calibration difference. SDR only, no
/// animation, no timers.
struct ReferenceCardView: View {
    let title: String
    let subtitle: String

    static let size = CGSize(width: 320, height: 236)

    private static let grayscale: [Double] = (0...10).map { Double($0) / 10 }
    private static let nearBlack: [Double] = [0, 0.01, 0.02, 0.03, 0.05, 0.08]
    /// ColorChecker-derived sRGB approximations: dark skin, light skin, medium skin, sky, foliage.
    private static let skin: [(Double, Double, Double)] = [
        (115, 82, 68), (194, 150, 130), (160, 112, 88),
    ]
    private static let sky = (98.0, 122.0, 157.0)
    private static let foliage = (87.0, 108.0, 67.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HDTheme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(HDTheme.textTertiary)
                    .lineLimit(1)
            }

            // 11-step grayscale 0 → 100 %.
            HStack(spacing: 0) {
                ForEach(Self.grayscale, id: \.self) { v in
                    Rectangle().fill(Color(.sRGB, white: v, opacity: 1))
                }
            }
            .frame(height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            // Near-black 0 / 1 / 2 / 3 / 5 / 8 %, on a pure-black backdrop.
            HStack(spacing: 2) {
                ForEach(Self.nearBlack, id: \.self) { v in
                    Rectangle().fill(Color(.sRGB, white: v, opacity: 1))
                        .overlay(alignment: .bottomTrailing) {
                            Text(v == 0 ? "0" : "\(Int((v * 100).rounded()))")
                                .font(.system(size: 7.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(Color(.sRGB, white: 0.32, opacity: 1))
                                .padding(.trailing, 2)
                        }
                }
            }
            .frame(height: 18)
            .padding(2)
            .background(Color(.sRGB, white: 0, opacity: 1))
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            // White-balance pair with crisp black / white text samples.
            HStack(spacing: 4) {
                whitePatch(background: Color(.sRGB, white: 0.5, opacity: 1), secondary: Color(.sRGB, white: 1, opacity: 1))
                whitePatch(background: Color(.sRGB, white: 1, opacity: 1), secondary: Color(.sRGB, white: 0, opacity: 1))
            }
            .frame(height: 60)

            // Gamut: Display P3 primaries vs sRGB primaries.
            HStack(spacing: 10) {
                primaries(label: "P3", space: .displayP3)
                primaries(label: "sRGB", space: .sRGB)
            }
            .frame(height: 20)

            // Memory colours.
            HStack(spacing: 6) {
                ForEach(0..<Self.skin.count, id: \.self) { i in
                    Circle().fill(rgb(Self.skin[i])).frame(width: 18, height: 18)
                }
                caption("肤色")
                Spacer(minLength: 4)
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(rgb(Self.sky)).frame(width: 26, height: 18)
                caption("天空")
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(rgb(Self.foliage)).frame(width: 26, height: 18)
                caption("叶绿")
            }
            .frame(height: 20)
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .allowedDynamicRange(.standard)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("参考卡：灰阶、近黑、白平衡、色域与记忆色")
    }

    private func whitePatch(background: Color, secondary: Color) -> some View {
        VStack(spacing: 3) {
            Text("Aa 清晰 0123")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(.sRGB, white: 0, opacity: 1))
            Text("Aa 清晰 0123")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private func primaries(label: String, space: Color.RGBColorSpace) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Rectangle()
                    .fill(Color(space, red: i == 0 ? 1 : 0, green: i == 1 ? 1 : 0, blue: i == 2 ? 1 : 0, opacity: 1))
                    .frame(width: 22, height: 18)
            }
            caption(label)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5))
            .foregroundStyle(HDTheme.textTertiary)
            .fixedSize()
    }

    private func rgb(_ c: (Double, Double, Double)) -> Color {
        Color(.sRGB, red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, opacity: 1)
    }
}
