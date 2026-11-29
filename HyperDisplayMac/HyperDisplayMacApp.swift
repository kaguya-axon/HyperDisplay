import SwiftUI
import AppKit

@MainActor
final class HyperDisplayAppDelegate: NSObject, NSApplicationDelegate {
    /// Owned by the delegate so the USB service lifecycle is bound to the app, not to a window.
    let controller = DisplayController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Idempotent (guarded by isServiceStarted); no longer tied to the main window's .onAppear.
        controller.startService()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronous teardown so no orphan CGVirtualDisplay survives the process.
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
            ContentView(controller: appDelegate.controller)
                .containerBackground(HDTheme.bgBase, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)

        MenuBarExtra {
            MenuBarPanel(controller: appDelegate.controller)
        } label: {
            MenuBarStatusLabel(controller: appDelegate.controller)
        }
        .menuBarExtraStyle(.window)
    }
}
