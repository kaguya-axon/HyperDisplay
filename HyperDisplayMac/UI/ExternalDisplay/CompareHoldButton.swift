import SwiftUI
import AppKit

/// Press-and-hold A/B against the original profile. Compare always ends: on release, on dragging
/// out of the button, on app deactivation and when the view disappears (`endCompareOriginal`
/// is idempotent in the engine).
struct CompareHoldButton: View {
    let onBegin: () -> Void
    let onEnd: () -> Void

    @State private var holding = false

    var body: some View {
        Button {} label: {
            Label(holding ? "松开回到校色" : "按住对比原色", systemImage: HDSymbol.compare)
        }
        .buttonStyle(PressReportingButtonStyle { pressed in
            pressed ? begin() : end()
        })
        .onDisappear { end() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            end()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            end()
        }
        .help("按住时显示该屏的原始色彩，松开恢复")
        .accessibilityLabel("对比原色")
        .accessibilityAction(named: "对比原色 3 秒") {
            begin()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                end()
            }
        }
    }

    private func begin() {
        guard !holding else { return }
        holding = true
        onBegin()
    }

    private func end() {
        guard holding else { return }
        holding = false
        onEnd()
    }
}

/// `HDSecondaryButtonStyle` look that also reports press-state transitions.
private struct PressReportingButtonStyle: ButtonStyle {
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        HDSecondaryButtonStyle(isSelected: configuration.isPressed)
            .makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
    }
}
