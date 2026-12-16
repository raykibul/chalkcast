import SwiftUI

struct GeneralSettingsPane: View {
    let services: AppServices

    var body: some View { Form { LibraryFolderRow(services: services) } }
}
