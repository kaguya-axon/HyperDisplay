import Foundation

@MainActor
final class StreamHealthMonitor {
    enum StreamHealthState: Equatable, Sendable {
        case idle
        case awaitingFirstFrame
        case live
        case stalled(seconds: Int)
        case error(String)
    }

    private(set) var state: StreamHealthState = .idle
    private(set) var lastFPS: Int = 0
    private(set) var lastMbps: Double = 0

    var onStateChanged: ((StreamHealthState) -> Void)?

    private var isConnected: Bool = false
    private var hasReceivedAnyFrame: Bool = false
    private var zeroFrameSeconds: Int = 0
    private var activeDecodeError: String?

    func setConnected(_ connected: Bool) {
        isConnected = connected
        hasReceivedAnyFrame = false
        zeroFrameSeconds = 0
        activeDecodeError = nil
        lastFPS = 0
        lastMbps = 0
        transition(to: connected ? .awaitingFirstFrame : .idle)
    }

    func recordStreamReset() {
        hasReceivedAnyFrame = false
        zeroFrameSeconds = 0
        activeDecodeError = nil
        transition(to: isConnected ? .awaitingFirstFrame : .idle)
    }

    func recordDecodeError(_ message: String) {
        guard isConnected else { return }
        activeDecodeError = message
        transition(to: .error(message))
    }

    func recordTick(frames: Int, bytes: Int) {
        lastFPS = frames
        lastMbps = Double(bytes) * 8.0 / 1_000_000.0

        guard isConnected else {
            transition(to: .idle)
            return
        }

        if frames > 0 {
            hasReceivedAnyFrame = true
            zeroFrameSeconds = 0
            activeDecodeError = nil
            transition(to: .live)
            return
        }

        if let errorMessage = activeDecodeError {
            transition(to: .error(errorMessage))
            return
        }

        zeroFrameSeconds += 1
        if zeroFrameSeconds >= 2 {
            transition(to: .stalled(seconds: zeroFrameSeconds))
        } else {
            transition(to: hasReceivedAnyFrame ? .live : .awaitingFirstFrame)
        }
    }

    private func transition(to nextState: StreamHealthState) {
        guard state != nextState else { return }
        state = nextState
        onStateChanged?(nextState)
    }
}
