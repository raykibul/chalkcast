import PlatformKit
import SwiftUI

struct AnnotationMenuSection: View {
    let services: AppServices

    var body: some View {
        let annotation = services.annotation
        Button(annotation.mode == .draw ? "Stop and Keep Drawings" : "Draw on Screen") {
            annotation.toggleDrawPointer()
        }
        .keyboardShortcut(services.hotkeys.keyboardShortcut(for: .toggleDraw))
        Button(annotation.whiteboard.isVisible ? "Hide Whiteboard" : "Show Whiteboard") {
            annotation.toggleWhiteboard()
        }
        .keyboardShortcut(services.hotkeys.keyboardShortcut(for: .toggleWhiteboard))
        Button("Clear Drawings") { annotation.clear() }
            .keyboardShortcut(services.hotkeys.keyboardShortcut(for: .clearDrawings))
            .disabled(!annotation.canClear)
        if annotation.mode == .idle {
            Button("Show Drawings") { annotation.setMode(.pointer) }
        } else {
            Button(annotation.mode == .draw ? "Stop and Hide Drawings" : "Hide Drawings") { annotation.setMode(.idle) }
        }
        Button(services.settings.showsControlBar ? "Hide Control Bar" : "Show Control Bar") {
            services.settings.showsControlBar.toggle()
        }
    }
}
