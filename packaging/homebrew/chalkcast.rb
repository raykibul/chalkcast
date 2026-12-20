# Homebrew cask for Chalkcast. Copy it to Casks/chalkcast.rb in the tap repository raykibul/homebrew-tap, after a
# notarized DMG is attached to a GitHub release; see "Homebrew" in docs/releasing.md. Only a notarized app opens without
# a Gatekeeper warning, so publish the cask with such a release only.
cask "chalkcast" do
  version "0.1.0"
  # shasum -a 256 build/Chalkcast-0.1.0.dmg
  sha256 "REPLACE_WITH_THE_SHA256_OF_THE_DMG"

  url "https://github.com/raykibul/chalkcast/releases/download/v#{version}/Chalkcast-#{version}.dmg"
  name "Chalkcast"
  desc "Draw on screen and record lessons with a webcam that removes your background"
  homepage "https://github.com/raykibul/chalkcast"

  depends_on macos: ">= :sequoia"

  app "Chalkcast.app"

  # Recordings in ~/Movies/Chalkcast are the user's and stay.
  zap trash: [
    "~/Library/Application Support/Chalkcast",
    "~/Library/Caches/com.raykibul.chalkcast",
    "~/Library/Preferences/com.raykibul.chalkcast.plist",
  ]
end
