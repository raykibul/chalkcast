# Releasing Chalkcast

| Command | Result |
|---|---|
| `make dmg` | `build/Chalkcast-<version>-development.dmg`: universal, signed for development. For this Mac only; other Macs refuse it. |
| `make verify-dmg` | Builds that DMG, mounts it, checks signature and architectures, and lets a copy of the app test itself in a sandbox. Installs nothing. |
| `make notarize` | `build/Chalkcast-<version>.dmg`: signed with Developer ID, notarized and stapled. This is the one to publish. |
| `make icon` | Draws the app icon again, after a change to `scripts/make-icon.swift`. |

Symbols for reading crash reports are in `build/Chalkcast.xcarchive/dSYMs`. Keep them for every published version.

## Set up once

These steps create certificates and keys, so only the owner can do them.

### 1. Developer ID certificate

Needs the paid Apple Developer Program. In Xcode > Settings > Accounts > Manage Certificates, the Account Holder adds a **Developer ID Application** certificate for the team in `project.yml`. Export it with its private key as a `.p12` file and keep a copy in a safe place.

macOS ties permissions to the signature. Everybody who used a development build has to grant screen recording, camera and microphone once more after switching to the Developer ID build.

### 2. Notary service

Make an app-specific password at account.apple.com, then store it in the keychain under the name that `make notarize` uses:

```bash
xcrun notarytool store-credentials chalkcast --apple-id <Apple ID> --team-id <team ID>
```

### 3. A public place for downloads

This repository is public, so its GitHub releases can hold the downloads. A website works too. The address of the feed is built into every copy of the app, so choose one that can stay, preferably on a domain you own.

### 4. Signing key for updates

Sparkle only installs updates signed with this key. Build the app once so that Sparkle's tools are there, then:

```bash
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys              # makes the key, prints the public half
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x key.txt   # exports the private half
```

Store the exported file in a password manager and delete it from the disk. Never commit it. If both this key and the Developer ID certificate are lost, existing installations can never be updated.

### 5. Turn updates on

In `project.yml` set `SUFeedURL` (must start with `https://`) and `SUPublicEDKey`, then run `make project` and commit `project.yml` and `App/Info.plist`. "Check for Updates…" appears in the menu and a switch in Settings > General. While either value is missing or malformed there is no updater, no menu item and no network access. In a sandbox there never is.

Do this before the first public version: copies without a feed cannot learn about newer ones. `make notarize` therefore stops if one of the values is missing or malformed. To publish without updates on purpose, run `make notarize UPDATES=off`.

## Every release

1. In `project.yml` raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. Sparkle compares the second one, so it has to grow every time.
2. Go through the manual test matrix in section 14 of the spec.
3. Run `make notarize`.
4. Open the DMG on a Mac that never had Chalkcast, drag the app to Applications and start it.
5. Put the DMG in a folder with the earlier ones and update the feed. The tool signs with the key from the keychain:

   ```bash
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
       --download-url-prefix https://<where the DMGs are>/ <folder>
   ```

6. Upload the DMG first, then `appcast.xml`. As soon as the feed is online, copies of the app offer the update.
7. Tag the commit.

Before the first update that matters, publish two test versions to a separate feed and update from one to the other. This has not been tried yet.

## On GitHub

The **Release** workflow does step 3 on a macOS runner, plus the feed entry when the update key is there, and keeps the results as a build artifact. It publishes nothing. Start it by hand under Actions; macOS runners cost ten times the normal minutes of a private repository. It needs these repository secrets:

| Secret | Content |
|---|---|
| `DEVELOPER_ID_P12` | the certificate with its private key, `base64 -i certificate.p12` |
| `DEVELOPER_ID_PASSWORD` | password of the `.p12` file |
| `NOTARY_KEY` | an App Store Connect API key (the `.p8` file as text) |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | its key ID and issuer ID |
| `SPARKLE_PRIVATE_KEY` | the exported update key, optional |

## Homebrew

Until a notarized download exists, `scripts/install.sh` builds the app from source on the user's own Mac, signed to run there only, and puts it in Applications. It needs Xcode, and asks for the permissions again after each update.

Once a release is notarized, Homebrew can install it as a cask from a tap of your own:

1. Make a public repository named `homebrew-tap` under the same account, with a folder `Casks`.
2. Attach the notarized `Chalkcast-<version>.dmg` to a GitHub release tagged `v<version>` in this repository.
3. Copy `packaging/homebrew/chalkcast.rb` to `Casks/chalkcast.rb` in the tap, set `version`, and set `sha256` to the output of `shasum -a 256` on the DMG.
4. Check it with `brew audit --cask --new raykibul/tap/chalkcast` and `brew install --cask raykibul/tap/chalkcast`.

People then install with `brew install --cask raykibul/tap/chalkcast`. Update the version and checksum in the tap with every release. Once the Sparkle feed is on, add `auto_updates true` to the cask, so Homebrew leaves updates to the app.

Don't publish the cask for a build that isn't notarized: macOS would refuse to open it, and Homebrew is phasing out its option to skip that check.
