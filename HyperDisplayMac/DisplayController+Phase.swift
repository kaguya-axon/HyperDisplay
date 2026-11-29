import Foundation

enum ConnectionPhase: Equatable, Sendable {
    case needsPermission
    case waitingForCable
    case waitingForiPadApp
    case handshaking
    case starting
    case streaming
    case paused
    case macAsleep
    case recovering(since: Date)
    case failed(String)
}

extension DisplayController {
    var deviceProfile: DeviceProfile {
        DeviceProfile.make(from: connectedHello)
    }

    /// Pure truth-table projection of the controller's lifecycle state.
    var phase: ConnectionPhase {
        if !screenRecordingGranted {
            return .needsPermission
        }
        if !isTunnelOpen && connectedHello == nil {
            return usbDeviceCount == 0 ? .waitingForCable : .waitingForiPadApp
        }
        if isTunnelOpen && connectedHello == nil {
            return .handshaking
        }
        // connectedHello != nil
        if userPaused {
            return .paused
        }
        if isMacDisplayAsleep {
            return .macAsleep
        }
        if let since = recoveryStartedAt {
            return .recovering(since: since)
        }
        if let failure = lastFailure {
            return .failed(failure)
        }
        if isStreaming {
            return .streaming
        }
        return .starting
    }

    /// Computes the macOS HiDPI logical resolution matching VirtualDisplayManager's formula.
    func logicalResolutionLabel(for scale: Double) -> String {
        let rawW = connectedHello?.nativePixelWidth ?? 2420
        let rawH = connectedHello?.nativePixelHeight ?? 1668
        let evenW = max(640, (rawW / 2) * 2)
        let evenH = max(480, (rawH / 2) * 2)
        let logicalW = max(640, Int((Double(evenW) / 2.0) * scale))
        let logicalH = max(480, Int((Double(evenH) / 2.0) * scale))
        return "\(logicalW) × \(logicalH)"
    }
}
