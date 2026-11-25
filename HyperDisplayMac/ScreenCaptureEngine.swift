import Foundation
import ScreenCaptureKit
import CoreVideo
import CoreMedia
import CoreGraphics

final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer, UInt64) -> Void)?
    var onError: ((String) -> Void)?
    var onStreamStopped: ((String) -> Void)?

    private let streamLock = NSLock()
    private var stream: SCStream?
    private let captureQueue = DispatchQueue(label: "com.axonter.hyperdisplay.capture", qos: .userInteractive)

    func start(
        displayID: CGDirectDisplayID,
        pixelWidth: Int,
        pixelHeight: Int,
        fps: Int,
        codecMode: CodecProfileMode
    ) async throws {
        await stop()
        try Task.checkCancellation()

        var targetDisplay: SCDisplay?
        for attempt in 0..<2 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            try Task.checkCancellation()
            if let found = content.displays.first(where: { $0.displayID == displayID }) {
                targetDisplay = found
                break
            }
            if attempt == 0 {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        guard let targetDisplay else {
            throw NSError(domain: "HyperDisplay", code: -1, userInfo: [NSLocalizedDescriptionKey: "未在 ScreenCaptureKit 中找到虚拟显示器 #\(displayID)"])
        }

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.queueDepth = 2
        config.showsCursor = true
        config.capturesAudio = false
        config.colorSpaceName = CGColorSpace.displayP3

        switch codecMode {
        case .hevc42210:
            config.pixelFormat = kCVPixelFormatType_ARGB2101010LEPacked
        case .hevc10:
            config.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case .hevc8:
            config.pixelFormat = kCVPixelFormatType_32BGRA
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await newStream.startCapture()

        if Task.isCancelled {
            try? await newStream.stopCapture()
            throw CancellationError()
        }

        streamLock.withLock {
            self.stream = newStream
        }
    }

    func stop() async {
        let active: SCStream? = streamLock.withLock {
            let current = stream
            stream = nil
            return current
        }

        guard let active else { return }
        try? await active.stopCapture()
    }

    private func clearStreamIfMatching(_ target: SCStream) -> Bool {
        streamLock.lock()
        defer { streamLock.unlock() }
        if stream === target {
            stream = nil
            return true
        }
        return false
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw) else {
            return
        }
        if status == .stopped {
            if clearStreamIfMatching(stream) {
                onStreamStopped?("截屏流已停止 (SCFrameStatus.stopped)")
            }
            return
        }
        guard status == .complete else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pixelBuffer, MonotonicClock.nowNs())
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard clearStreamIfMatching(stream) else { return }
        let msg = "截屏流中断: \(error.localizedDescription)"
        onError?(msg)
        onStreamStopped?(msg)
    }
}
