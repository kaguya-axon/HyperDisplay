import SwiftUI
import AppKit

@MainActor
final class HyperDisplayAppDelegate: NSObject, NSApplicationDelegate {
    /// Owned by the delegate so the USB service lifecycle is bound to the app, not to a window.
    let controller = DisplayController()

    lazy var externalDisplays = ExternalDisplayStore(activeVirtualDisplayID: { [weak self] in
        self?.controller.activeVirtualDisplayID
    })

    /// 15 s confirm bar on the changed display + Visual Match Studio panels (UI only; both observe
    /// `externalDisplays` and never touch the iPad virtual display).
    private var modeConfirmPanel: ModeConfirmPanelController?
    private var studioPanels: StudioPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Idempotent (guarded by isServiceStarted); no longer tied to the main window's .onAppear.
        let store = externalDisplays
        controller.topology.hasPendingDisplayChange = { [weak store] in store?.hasPendingConfiguration == true }
        controller.startService()

        let excludeVirtual: () -> CGDirectDisplayID? = { [weak self] in self?.controller.activeVirtualDisplayID }
        modeConfirmPanel = ModeConfirmPanelController(store: store, excludedDisplayID: excludeVirtual)
        studioPanels = StudioPanelController(store: store, excludedDisplayID: excludeVirtual)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous teardown so no orphan CGVirtualDisplay survives the process.
        externalDisplays.handleAppTermination()
        controller.stopServiceSynchronouslyForTermination()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct HyperDisplayMacApp: App {
    @NSApplicationDelegateAdaptor(HyperDisplayAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("HyperDisplay", id: "main") {
            ContentView(controller: appDelegate.controller, externalDisplays: appDelegate.externalDisplays)
                .containerBackground(HDTheme.bgBase, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)

        MenuBarExtra {
            MenuBarPanel(controller: appDelegate.controller, external: appDelegate.externalDisplays)
        } label: {
            MenuBarStatusLabel(controller: appDelegate.controller)
        }
        .menuBarExtraStyle(.window)
    }
}
