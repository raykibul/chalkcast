import Foundation

/// What `AppShell` needs from the update framework, which only the app target links.
@MainActor
public protocol AppUpdater: AnyObject {
    /// Starts checking in the background. Called once, and only if updates are set up (see `UpdateFeed`).
    func start(delegate: any AppUpdaterDelegate) throws
    /// Checks now and shows the result, or brings an update found earlier to the front.
    func checkForUpdates()
    /// Checks now like the regular background checks do, without showing anything.
    func checkInBackground()
    var checksAutomatically: Bool { get set }
}

@MainActor
public protocol AppUpdaterDelegate: AnyObject {
    /// False while a lesson is being recorded: nothing may open then.
    var allowsUpdateChecks: Bool { get }
    /// A background check was due but not allowed. The framework would only try again a day later.
    func updateCheckWasPutOff()
    /// A background check found this version. Nothing is shown until the user asks; nil when there is nothing to show any more.
    func updateFound(version: String?)
}

/// Where updates come from and how they are verified. Both values are in Info.plist, set in project.yml. They stay empty
/// until the owner has a feed and a signing key (docs/releasing.md), and then there are no updates and no network calls.
struct UpdateFeed: Equatable {
    let url: URL
    let publicKey: String

    init?(infoDictionary: [String: Any]?) {
        guard let address = infoDictionary?["SUFeedURL"] as? String, let url = URL(string: address),
            url.scheme == "https", url.host() != nil,
            let key = infoDictionary?["SUPublicEDKey"] as? String,
            // An Ed25519 public key.
            Data(base64Encoded: key)?.count == 32
        else { return nil }
        self.url = url
        publicKey = key
    }
}
