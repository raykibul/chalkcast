import SwiftUI

struct LibraryMenuSection: View {
    let services: AppServices

    var body: some View {
        Button("Show Library") { services.library.showLibrary() }
            .keyboardShortcut("l")
    }
}
