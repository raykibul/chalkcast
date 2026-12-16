import Foundation

/// Version and license notices from the app bundle.
struct AppInformation {
    struct Notice: Identifiable {
        let name: String
        let text: String
        var id: String { name }
    }

    let version: String
    let notices: [Notice]

    static let main = AppInformation(
        infoDictionary: Bundle.main.infoDictionary,
        notices: Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    )

    /// `notices` is Markdown with one `## ` heading for each project.
    init(infoDictionary: [String: Any]?, notices: String?) {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        let build = infoDictionary?["CFBundleVersion"] as? String
        version = "Version \(short)" + (build.map { " (\($0))" } ?? "")
        self.notices = "\n\(notices ?? "")".components(separatedBy: "\n## ").dropFirst().map { section in
            let parts = section.split(separator: "\n", maxSplits: 1)
            return Notice(
                name: String(parts.first ?? ""),
                text: parts.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }
}
