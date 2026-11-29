import Foundation
import Observation

@MainActor
@Observable
final class TelemetryStore {
    struct Snapshot: Equatable, Sendable {
        var actualFPS: Double = 0
        var actualMbps: Double = 0
        var avgEncodeMs: Double = 0
        var p50EncodeMs: Double = 0
        var p95EncodeMs: Double = 0
        var usbRttMs: Double = 0
        var droppedFrames: UInt64 = 0
    }

    struct LogEntry: Identifiable, Equatable, Sendable {
        let id: UInt64
        let timestamp: String
        let message: String

        var formattedLine: String {
            "[\(timestamp)] \(message)"
        }
    }

    private static let maxHistorySamples = 60
    private static let maxLogEntries = 60
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private(set) var snapshot = Snapshot()
    private(set) var roundedFPS: Int = 0
    private(set) var fpsHistory: [Double] = []
    private(set) var encodeHistory: [Double] = []
    private(set) var logs: [LogEntry] = []

    @ObservationIgnored
    private var nextLogID: UInt64 = 1

    func publish(snapshot newSnapshot: Snapshot, isStreaming: Bool) {
        if snapshot != newSnapshot {
            snapshot = newSnapshot
        }

        let newRoundedFPS = isStreaming ? Int(newSnapshot.actualFPS.rounded()) : 0
        if roundedFPS != newRoundedFPS {
            roundedFPS = newRoundedFPS
        }

        if isStreaming {
            fpsHistory.append(newSnapshot.actualFPS)
            encodeHistory.append(newSnapshot.p50EncodeMs)
            if fpsHistory.count > Self.maxHistorySamples {
                fpsHistory.removeFirst(fpsHistory.count - Self.maxHistorySamples)
            }
            if encodeHistory.count > Self.maxHistorySamples {
                encodeHistory.removeFirst(encodeHistory.count - Self.maxHistorySamples)
            }
        } else if !fpsHistory.isEmpty || !encodeHistory.isEmpty {
            fpsHistory.removeAll()
            encodeHistory.removeAll()
        }
    }

    func appendLog(_ message: String) {
        let timestamp = Self.timeFormatter.string(from: Date())
        let entry = LogEntry(id: nextLogID, timestamp: timestamp, message: message)
        nextLogID &+= 1
        logs.append(entry)
        if logs.count > Self.maxLogEntries {
            logs.removeFirst(logs.count - Self.maxLogEntries)
        }
    }

    func resetLiveMetrics() {
        let zero = Snapshot()
        if snapshot != zero {
            snapshot = zero
        }
        if roundedFPS != 0 {
            roundedFPS = 0
        }
        if !fpsHistory.isEmpty {
            fpsHistory.removeAll()
        }
        if !encodeHistory.isEmpty {
            encodeHistory.removeAll()
        }
    }

    func formattedDiagnostics(summary: String) -> String {
        var lines: [String] = []
        lines.append("=== HyperDisplay 诊断信息 ===")
        lines.append(summary)
        lines.append(String(
            format: "遥测: %.1f FPS | %.1f Mbps | 编码 avg %.2f / P50 %.2f / P95 %.2f ms | USB RTT %.2f ms | 丢帧 %llu",
            snapshot.actualFPS,
            snapshot.actualMbps,
            snapshot.avgEncodeMs,
            snapshot.p50EncodeMs,
            snapshot.p95EncodeMs,
            snapshot.usbRttMs,
            snapshot.droppedFrames
        ))
        lines.append("--- 日志 (\(logs.count)) ---")
        for entry in logs {
            lines.append(entry.formattedLine)
        }
        return lines.joined(separator: "\n")
    }
}
