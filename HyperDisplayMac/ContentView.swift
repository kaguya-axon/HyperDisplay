import SwiftUI

/// Thin shell kept for scene wiring; the console lives in `UI/MainConsoleView.swift`.
struct ContentView: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        MainConsoleView(controller: controller)
    }
}
