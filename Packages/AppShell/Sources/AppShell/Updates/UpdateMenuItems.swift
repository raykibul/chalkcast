import SwiftUI

/// About and updates, in the menu bar menu and the app menu.
struct AboutMenuSection: View {
    let services: AppServices

    var body: some View {
        Button("About Chalkcast", systemImage: "info.circle") { services.updates.aboutWindow.show() }
        if services.updates.isAvailable { CheckForUpdatesButton(updates: services.updates) }
    }
}

struct CheckForUpdatesButton: View {
    let updates: UpdateCoordinator

    var body: some View {
        Button(title, systemImage: "arrow.triangle.2.circlepath", action: updates.checkForUpdates)
            // Its windows would be recorded.
            .disabled(!updates.allowsUpdateChecks)
            .help(updates.allowsUpdateChecks ? "" : "Not available while recording")
    }

    private var title: String {
        updates.foundVersion.map { "Update to Version \($0)…" } ?? "Check for Updates…"
    }
}

struct AutomaticUpdatesToggle: View {
    @Bindable var updates: UpdateCoordinator

    var body: some View {
        Toggle(isOn: $updates.checksAutomatically) {
            Text("Check for updates automatically")
            Text("The only thing Chalkcast uses the internet for")
        }
    }
}
