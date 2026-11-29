import SwiftUI
import AppKit

// MARK: - Design Tokens (dark precision-instrument language, mirrors the R1-A black OLED icon)

enum HDTheme {
    static let bgBase = Color(hex: 0x0A0B0D)
    static let surface1 = Color(hex: 0x141518)
    static let surface2 = Color(hex: 0x1C1D21)
    static let hairline = Color.white.opacity(0.08)
    static let hairlineStrong = Color.white.opacity(0.14)

    static let textPrimary = Color(hex: 0xF2F3F5)
    static let textSecondary = Color.white.opacity(0.60)
    static let textTertiary = Color.white.opacity(0.36)

    static let silverHi = Color(hex: 0xE4E7EB)
    static let silverLo = Color(hex: 0xA7ADB6)
    static let silverGradient = LinearGradient(
        colors: [silverHi, silverLo],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let ledLive = Color(hex: 0x3BD98A)
    static let ledStandby = Color(hex: 0x9DB4D6)
    static let ledAttention = Color(hex: 0xF5B040)
    static let ledFault = Color(hex: 0xF0565C)

    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
}

enum HDFont {
    static let hero = Font.system(size: 17, weight: .semibold)
    static let button = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let caption = Font.system(size: 11, weight: .regular)
    static let sectionLabel = Font.system(size: 11, weight: .medium)
    static let readout = Font.system(size: 20, weight: .semibold).monospacedDigit()
    static let readoutSmall = Font.system(size: 15, weight: .semibold).monospacedDigit()
    static let unit = Font.system(size: 11, weight: .regular)
    static let mono = Font.system(size: 11, weight: .regular, design: .monospaced)
}

enum HDMotion {
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.86)
    static let reduced = Animation.easeInOut(duration: 0.15)

    static func standard(reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : spring
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Status LED (the single status light per surface)

enum HDStatus: Equatable {
    case live
    case standby
    case attention
    case fault

    var color: Color {
        switch self {
        case .live: return HDTheme.ledLive
        case .standby: return HDTheme.ledStandby
        case .attention: return HDTheme.ledAttention
        case .fault: return HDTheme.ledFault
        }
    }
}

struct StatusLED: View {
    let status: HDStatus
    var breathing: Bool = false
    var size: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Streaming / static states never run an infinite animation: the breathing variant is a
        // separate view that only exists while breathing is requested.
        if breathing && !reduceMotion {
            dot
                .phaseAnimator([1.0, 0.45]) { content, opacity in
                    content.opacity(opacity)
                } animation: { _ in
                    .easeInOut(duration: 1.2)
                }
        } else {
            dot
        }
    }

    private var dot: some View {
        Circle()
            .fill(status.color)
            .frame(width: size, height: size)
            .shadow(color: status.color.opacity(0.45), radius: 3.5)
            .accessibilityHidden(true)
    }
}

// MARK: - Surfaces & Labels

struct HDCardModifier: ViewModifier {
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(HDTheme.surface1, in: RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                    .strokeBorder(HDTheme.hairline, lineWidth: 1)
            )
    }
}

extension View {
    func hdCard(padding: CGFloat = 14) -> some View {
        modifier(HDCardModifier(padding: padding))
    }
}

struct HDSectionLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(HDFont.sectionLabel)
            .tracking(0.6)
            .foregroundStyle(HDTheme.textTertiary)
    }
}

// MARK: - Button Styles

/// The single primary action per surface: graphite fill, silver gradient hairline.
struct HDPrimaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 168
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(HDFont.button)
            .foregroundStyle(HDTheme.textPrimary)
            .padding(.horizontal, 18)
            .frame(minWidth: minWidth, minHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: HDTheme.controlRadius, style: .continuous)
                    .fill(configuration.isPressed ? HDTheme.surface1 : HDTheme.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: HDTheme.controlRadius, style: .continuous)
                    .strokeBorder(HDTheme.silverGradient, lineWidth: 1)
                    .opacity(0.7)
            )
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Rectangle())
    }
}

/// Quiet bordered control (secondary actions, placement chips).
struct HDSecondaryButtonStyle: ButtonStyle {
    var isSelected: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isSelected ? HDTheme.textPrimary : HDTheme.textSecondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected || configuration.isPressed ? HDTheme.surface2 : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isSelected ? HDTheme.hairlineStrong : HDTheme.hairline, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

/// Plain text link-style action.
struct HDTextButtonStyle: ButtonStyle {
    var tint: Color = HDTheme.textSecondary
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tint.opacity(configuration.isPressed ? 0.6 : 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

// MARK: - Collapsible Section

struct HDDisclosureSection<Content: View>: View {
    let title: String
    let symbol: String
    let summary: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(HDMotion.standard(reduceMotion: reduceMotion)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HDTheme.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(HDTheme.silverLo)
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HDTheme.textPrimary)
                    Spacer(minLength: 12)
                    Text(summary)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(HDTheme.textTertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isExpanded ? "已展开" : "已折叠")

            if isExpanded {
                Rectangle()
                    .fill(HDTheme.hairline)
                    .frame(height: 1)
                    .padding(.horizontal, 14)
                content()
                    .padding(14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(HDTheme.surface1, in: RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous)
                .strokeBorder(HDTheme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: HDTheme.cardRadius, style: .continuous))
    }
}

// MARK: - Shared formatting

enum HDFormat {
    static func codecLabel(_ codec: CodecProfileMode) -> String {
        switch codec {
        case .hevc42210: return "4:2:2 10-bit"
        case .hevc10: return "4:2:0 10-bit"
        case .hevc8: return "8-bit"
        }
    }

    static func ms(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

// MARK: - Host window screen reader

/// Reports which physical / virtual display hosts the SwiftUI window, plus that screen's usable height.
struct HostWindowScreenReader: NSViewRepresentable {
    struct Info: Equatable {
        var displayID: CGDirectDisplayID = 0
        var visibleHeight: CGFloat = 0
    }

    let onChange: (Info) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((Info) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var lastInfo = Info()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { return }
            let nc = NotificationCenter.default
            for name in [NSWindow.didChangeScreenNotification, NSWindow.didMoveNotification] {
                observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            observers.append(nc.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
            report()
        }

        private func report() {
            guard let screen = window?.screen else { return }
            var info = Info()
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                info.displayID = CGDirectDisplayID(number.uint32Value)
            }
            info.visibleHeight = screen.visibleFrame.height
            guard info != lastInfo else { return }
            lastInfo = info
            let callback = onChange
            DispatchQueue.main.async { callback?(info) }
        }

        private func removeObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        deinit {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}
