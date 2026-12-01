import SwiftUI

/// External display lane root: hero → clarity → colour → info. Never references `TelemetryStore`.
struct ExternalDisplayPane: View {
    let store: ExternalDisplayStore
    let display: ExternalDisplaySnapshot
    var animates: Bool = true

    @State private var infoExpanded = false

    var body: some View {
        // Any trial (or parked rollback) locks every mode / colour control to prevent stacking.
        let locked = store.pendingChange != nil || store.hasPendingConfiguration

        VStack(spacing: 12) {
            ExternalHeroView(store: store, display: display, animates: animates)
                .padding(.vertical, 6)

            ClaritySection(store: store, display: display, isLocked: locked)

            ColorSection(store: store, display: display, isLocked: locked)

            DisplayInfoSection(store: store, display: display, isLocked: locked, isExpanded: $infoExpanded)
        }
    }
}
