import Foundation
import AppKit

extension DisplayController {
    /// Controller-owned 250 ms trailing debounce shared by the main window and menu bar panel.
    /// Closing a popover right after a click still commits reliably; newer intents cancel it.
    func selectSceneDebounced(_ scene: StreamScene) {
        scheduleDebouncedSceneSelection(scene)
    }

    /// Applies a user-facing scene preset using the active device capability profile.
    /// Never destroys CGVirtualDisplay; only performs an in-place encoder/capture reconfiguration.
    func selectScene(_ scene: StreamScene) {
        cancelPendingSceneSelection()
        UserDefaults.standard.set(scene.rawValue, forKey: Self.preferredSceneDefaultsKey)

        let profile = deviceProfile
        let recommendation = profile.recommended(for: scene)
        let safeCodec = profile.clamp(recommendation.codec)
        let wantAutoMatch = (scene == .auto)

        let noEffectiveChange =
            activeScene == scene &&
            autoMatchDeviceCodec == wantAutoMatch &&
            preferredCodecMode == safeCodec &&
            bitrateMbps == recommendation.bitrateMbps &&
            prioritizeSpeed == recommendation.prioritizeSpeed &&
            codecFallbackNotice == nil

        guard !noEffectiveChange else { return }

        setCodecFallbackNoticeState(nil)
        performProgrammaticSettingUpdate {
            autoMatchDeviceCodec = wantAutoMatch
            setActiveSceneState(scene)
            preferredCodecMode = safeCodec
            bitrateMbps = recommendation.bitrateMbps
            prioritizeSpeed = recommendation.prioritizeSpeed
            if !isStreaming {
                targetFPS = recommendation.fps
            }
        }

        appendLog("切换场景: \(scene.title) (\(safeCodec.shortLabel), \(recommendation.bitrateMbps) Mbps)")
        if isStreaming {
            reconfigureEncoderInPlace()
        }
    }

    func resetToAutomatic() {
        selectScene(.auto)
    }

    func userSetCodec(_ codec: CodecProfileMode) {
        cancelPendingSceneSelection()
        let profile = deviceProfile
        let safeCodec = profile.clamp(codec)

        if !profile.allows(codec) {
            let notice = "\(profile.marketingName) 不支持 \(codec.shortLabel)，已自动使用 \(safeCodec.shortLabel)"
            setCodecFallbackNoticeState(notice)
            appendLog("设备能力闸门：\(notice)")
        } else {
            setCodecFallbackNoticeState(nil)
        }

        let changed = (preferredCodecMode != safeCodec) || autoMatchDeviceCodec || activeScene != nil
        guard changed else { return }

        let codecChanged = (preferredCodecMode != safeCodec)
        performProgrammaticSettingUpdate {
            autoMatchDeviceCodec = false
            setActiveSceneState(nil)
            preferredCodecMode = safeCodec
        }

        if codecChanged {
            reconfigureEncoderInPlace()
        }
    }

    func userSetPrioritizeSpeed(_ enabled: Bool) {
        cancelPendingSceneSelection()
        guard prioritizeSpeed != enabled else { return }
        performProgrammaticSettingUpdate {
            setActiveSceneState(nil)
            prioritizeSpeed = enabled
        }
        reconfigureEncoderInPlace()
    }

    func commitBitrate(_ mbps: Int) {
        cancelPendingSceneSelection()
        let clamped = max(60, min(1000, mbps))
        performProgrammaticSettingUpdate {
            setActiveSceneState(nil)
        }
        updateLiveBitrate(clamped)
    }

    func applyDisplayGeometry(fps: Int, scale: Double) {
        let maxHz = deviceProfile.maxRefreshRate >= 120 ? 120 : 60
        let safeFPS = min(max(60, fps), maxHz)
        let changed = (targetFPS != safeFPS) || (abs(scaleMultiplier - scale) > 0.001)
        guard changed else { return }

        performProgrammaticSettingUpdate {
            targetFPS = safeFPS
            scaleMultiplier = scale
        }

        if connectedHello != nil && !userPaused {
            applySettingsAndRestartStream()
        }
    }

    func pauseStreaming() {
        performPausePipeline()
    }

    func resumeStreaming() {
        performResumePipeline()
    }

    func userRequestReconnect() {
        performReconnectRequest()
    }

    func placeDisplay(at edge: DisplayTopologyMonitor.RelativeEdge) {
        if !topology.placeVirtualDisplay(at: edge) {
            openDisplaySettings()
        }
    }

    func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openDesktopSpacesSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunchApp() {
        stopServiceSynchronouslyForTermination()
        let appURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}
