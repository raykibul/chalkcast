import PlatformKit
import SwiftUI

struct ShortcutsSettingsPane: View {
    let services: AppServices

    var body: some View {
        Form {
            ForEach(HotkeyAction.allCases) { HotkeyRecorderRow($0, manager: services.hotkeys) }
        }
    }
}
