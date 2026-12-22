# AntiAway release and update process

This document maps the complete macOS release process: build, Developer ID
signing, Apple notarization, DMG packaging, GitHub Release publication,
Sparkle activation, and landing-page synchronization.

## System overview

```text
Swift source
    ↓
Developer ID signed .app
    ↓
Apple notarizes the app
    ↓
Signed and notarized DMG
    ↓
GitHub Release hosts the DMG and its Sparkle signature
    ↓
GitHub Actions verifies the release and updates appcast.xml
    ↓
Sparkle verifies and installs the update

Landing page ──────────→ serves the same notarized DMG
```

The two repositories have different responsibilities:

| Repository | Responsibility |
| --- | --- |
| `Andrescmm/anti-away` | Swift source, Sparkle feed, release scripts, and GitHub Releases |
| `Andrescmm/anti-away-landing` | Public website and automatic synchronization of the latest stable macOS DMG |

New users download the app from the landing page. Existing installations use
Sparkle and the GitHub Release asset.

## One-time configuration

The project is already configured with:

- Sparkle 2.9.6.
- `SUFeedURL` pointing to the public `appcast.xml` on GitHub.
- `SUPublicEDKey` containing the public Sparkle verification key.
- Developer ID signing for Fizz Software S.A.C.
- Hardened Runtime.
- The `AntiAwayNotary` Keychain profile for Apple notarization.
- The private Sparkle EdDSA key in the login Keychain under the `com.fizzsoftware.AntiAway`
  account.

The update feed is:

```text
https://raw.githubusercontent.com/Andrescmm/anti-away/main/appcast.xml
```

The private EdDSA key must never be committed. Keep a secure backup outside
the repository. The application only contains the corresponding public key.

Version 1.2.2 rotates the Sparkle key. The appcast script publishes full DMGs
so older clients can verify the Developer ID signature using the same Apple
team before validating the new EdDSA signature. Keep the full DMG available.
Before signing, compare `generate_keys --account com.fizzsoftware.AntiAway -p`
with `SUPublicEDKey` in the exported app.

## Version numbers

Every release must increment both target settings:

```text
MARKETING_VERSION = 1.2.2
CURRENT_PROJECT_VERSION = 8
```

- `MARKETING_VERSION` is the user-facing version.
- `CURRENT_PROJECT_VERSION` is the monotonically increasing build number that
  Sparkle uses to decide whether an update is newer.

Never reuse a build number. For example, after `1.2.1 (7)`, use at least
`1.2.2 (8)`.

## Release checklist

Run the following steps from the `anti-away` repository root. The commands use
`1.2.2` and build `8` as an example; replace the version for the actual
release.

### 1. Finish and test the source release

1. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the AntiAway
   target.
2. Add the Markdown notes in `docs/release-notes/AntiAway-X.Y.Z.md` and run the tests.
3. Commit and push the source before building the release.

```sh
git add AntiAway.xcodeproj AntiAway AntiAwayTests README.md docs
git commit -m "Prepare AntiAway 1.2.2"
git push origin main
```

Confirm the working tree is clean:

```sh
git status
```

### 2. Create the Developer ID archive

```sh
xcodebuild \
  -project AntiAway.xcodeproj \
  -scheme AntiAway \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath build/AntiAway-1.2.2.xcarchive \
  archive \
  DEVELOPMENT_TEAM=9XV8H38HB4 \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY='Developer ID Application: Fizz Software S.A.C (9XV8H38HB4)' \
  PROVISIONING_PROFILE_SPECIFIER=''
```

The archive must end with `** ARCHIVE SUCCEEDED **`.

### 3. Export the signed application

```sh
xcodebuild \
  -exportArchive \
  -archivePath build/AntiAway-1.2.2.xcarchive \
  -exportPath build/export-1.2.2 \
  -exportOptionsPlist ExportOptions.plist
```

The exported application is:

```text
build/export-1.2.2/AntiAway.app
```

Validate its version, signature, and Sparkle runpath:

```sh
/usr/libexec/PlistBuddy \
  -c 'Print :CFBundleShortVersionString' \
  build/export-1.2.2/AntiAway.app/Contents/Info.plist

/usr/libexec/PlistBuddy \
  -c 'Print :CFBundleVersion' \
  build/export-1.2.2/AntiAway.app/Contents/Info.plist

codesign --verify --deep --strict --verbose=2 \
  build/export-1.2.2/AntiAway.app

otool -l build/export-1.2.2/AntiAway.app/Contents/MacOS/AntiAway \
  | grep -A2 LC_RPATH
```

The output must include `@executable_path/../Frameworks`; Sparkle will not load
without that runpath.

### 4. Notarize and staple the application

```sh
ditto -c -k --keepParent \
  build/export-1.2.2/AntiAway.app \
  build/AntiAway-1.2.2.zip

xcrun notarytool submit \
  build/AntiAway-1.2.2.zip \
  --keychain-profile AntiAwayNotary \
  --wait
```

Continue only when Apple returns `status: Accepted`.

```sh
xcrun stapler staple build/export-1.2.2/AntiAway.app
xcrun stapler validate build/export-1.2.2/AntiAway.app
```

### 5. Create and notarize the DMG

The packaging script copies the app, adds the Applications shortcut, creates
and signs the DMG, submits the exact DMG to Apple, and staples the accepted
ticket.

```sh
SIGNING_IDENTITY='Developer ID Application: Fizz Software S.A.C (9XV8H38HB4)' \
NOTARY_PROFILE=AntiAwayNotary \
./scripts/package_dmg.sh \
  build/export-1.2.2/AntiAway.app \
  build/AntiAway-1.2.2.dmg
```

The signing identity above overrides the older certificate fingerprint in
the packaging script. If several certificates match, set `SIGNING_IDENTITY`
to the fingerprint of the valid Developer ID used for the app.

Validate the final artifact as follows.

```sh
xcrun stapler validate build/AntiAway-1.2.2.dmg
spctl -a -t open --context context:primary-signature \
  -v build/AntiAway-1.2.2.dmg
shasum -a 256 build/AntiAway-1.2.2.dmg
```

Gatekeeper must report `accepted` and `source=Notarized Developer ID`.

### 6. Check the release on the signing Mac

Use the version of the new build in place of `X.Y.Z`. The publisher expects
`build/AntiAway-X.Y.Z.dmg` and the committed release notes from step 1.
It requires Xcode, Python 3.9+, GitHub CLI and Sparkle's `sign_update`.
Set `SPARKLE_SIGN_UPDATE` to the path of that binary if it is outside the
AntiAway DerivedData or `build/ReleaseDerivedData` directories.

The following preflight is optional. Publishing runs the same checks.

```sh
./scripts/publish_release.sh X.Y.Z --check
```

The script signs the final stapled DMG with the local Sparkle account and
writes `build/AntiAway-X.Y.Z.dmg.sig`. This detached signature is public.
The private key stays in Keychain. Test the release on macOS before publishing.

### 7. Publish the stable release

Use a clean checkout that matches the tip of `main` on GitHub.

```sh
gh auth status
./scripts/publish_release.sh X.Y.Z
```

The script publishes the DMG and signature together as `vX.Y.Z`, marks
the release **Latest**, and uses the committed Markdown notes. When using
the GitHub UI, attach both files to a draft before publishing. A DMG alone
cannot activate a new Sparkle update.

### 8. Check the automatic Sparkle update

The [Sync Sparkle workflow](https://github.com/Andrescmm/anti-away/actions/workflows/sparkle.yml)
runs on publication. It checks the latest stable tag, download URLs, lengths
and SHA-256 digests. It verifies the Sparkle signature before mounting the DMG
read-only, checks the notarization ticket and code signature, and reads the
version, build and minimum macOS version from the app.

The workflow checks the bundle identifier, team, feed URL and public key.
Both the version and build must increase. Only after verification does the
workflow commit `appcast.xml` to `main`, retaining the five newest entries.
A repeat run for an identical release leaves the feed unchanged.

```sh
gh run list --workflow sparkle.yml --limit 3
curl -fsSL https://raw.githubusercontent.com/Andrescmm/anti-away/main/appcast.xml \
  | grep -E 'shortVersionString|sparkle:version|enclosure' | head -3
```

Check the first entry against the release and try **Check for Updates…**
from an older installed version. The public feed may be cached. Run
`git pull --ff-only` to pick up the automation commit locally.

### 9. Recover from a failed sync

Inspect the failed step in GitHub Actions. If the signature asset is missing,
verify the local DMG matches the published bytes and attach the corresponding
`.dmg.sig` to the release. After correcting the problem, run the workflow on
`main` to recheck the current **Latest** release.

```sh
gh workflow run sparkle.yml --ref main
```

The website runs independently and can update even when the Sparkle checks
fail. Confirm both channels before announcing the release.

### 10. Verify the automatic landing update

Every five minutes, the website checks the stable release marked **Latest**
on GitHub. Use a tag of the form `vX.Y.Z` and upload the notarized DMG as
`AntiAway-X.Y.Z.dmg`. The website syncs independently of the Sparkle feed.

The server checks the asset URL, size and SHA-256 digest against GitHub's
metadata before switching the download and both language labels together.
If a check fails, the previous download stays available until a sync succeeds.
Routine app releases require no landing repository changes or redeployment.

After the next sync, set `version` to the release being verified and run
these checks from the app repository.

```sh
(
  set -e
  version=1.2.4
  site=https://antiaway.fizz.software
  curl -fsSL "$site/" | grep -F "Version $version · Universal app" >/dev/null
  curl -fsSL "$site/downloads/AntiAway.dmg" -o "build/landing-$version.dmg"
  cmp "build/AntiAway-$version.dmg" "build/landing-$version.dmg"
)
```

## How an installed app updates

```text
AntiAway reads appcast.xml
        ↓
Sparkle compares sparkle:version with CFBundleVersion
        ↓
Sparkle downloads the GitHub Release DMG
        ↓
The EdDSA signature is verified with SUPublicEDKey
        ↓
The Developer ID signature and notarization remain intact
        ↓
Sparkle replaces AntiAway.app and relaunches it
```

Users may enable automatic checks or select **Check for Updates…** manually.
Update checks occur while AntiAway is running.

Settings normally persist because they live in `UserDefaults`, and macOS
normally preserves Accessibility authorization because the bundle identifier,
path, and Developer ID signing identity remain stable.

Do not change these release identity values without planning a migration:

```text
Bundle identifier: com.fizzsoftware.AntiAway
Team ID: 9XV8H38HB4
Signing identity: Developer ID Application: Fizz Software S.A.C
```

## Security layers

Every release uses three independent protections:

1. **Sparkle EdDSA signature** — proves that the update was signed with the
   AntiAway update key.
2. **Developer ID signature** — identifies Fizz Software S.A.C as the macOS
   developer.
3. **Apple notarization** — confirms that Apple processed and accepted the
   submitted app and DMG.

Any change to the DMG invalidates its EdDSA signature. Sign the final stapled
bytes before uploading.

## Failure and recovery rules

- If notarization fails, inspect the submission log and do not publish the
  artifact.
- If an upload fails, inspect the draft and verify both assets before publishing.
- Never replace a published DMG silently. Publish a new version and build
  number instead.
- Keep old GitHub Release assets and appcast entries available so older clients
  retain an upgrade path.
- If an incorrect appcast is published, immediately restore the previous valid
  feed or publish a corrected feed whose asset already exists.
- Never commit the private EdDSA key, Apple credentials, app-specific
  passwords, certificates with private keys, or notarization secrets.

## Compact checklist

```text
[ ] Implement and test changes
[ ] Increment MARKETING_VERSION
[ ] Increment CURRENT_PROJECT_VERSION
[ ] Commit and push source and release notes
[ ] Create Developer ID archive
[ ] Export signed app
[ ] Notarize and staple app
[ ] Create, notarize, and staple DMG
[ ] Run scripts/publish_release.sh X.Y.Z to sign and publish the DMG and signature
[ ] Check the Sync Sparkle run and verify the public appcast
[ ] Verify the landing version and compare the public download with the notarized DMG
[ ] Test Check for Updates from an older installed version
```
