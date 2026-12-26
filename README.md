# Foglietto

A small, temporary notepad for iPhone and Android. Open it, write something,
copy or share it, and move on. **Every time you come back the page is blank**;
the last ten notes you were writing are kept in **Recent notes** in case you
need one back.

Foglietto is built with native SwiftUI and UIKit on iOS 26, and native Jetpack
Compose on Android, over a Kotlin Multiplatform module for editing logic,
settings and local recovery storage. Each platform uses its own design language:
Liquid Glass and native menus on iOS, Material 3 on Android.

## What you can do

- Write plain text with automatic Markdown list continuation.
- Copy and paste the whole buffer, and indent or unindent lines from the bottom
  toolbar.
- Share text through the system share panel.
- Clear the page. The text goes to Recent notes first, so it is not lost: on iOS
  the clear is a normal undo, on Android you get a one-tap restore in the
  confirmation bar.
- Restore one of the last ten saved notes from the menu.
- On iOS, open the recovery text files directly through the Files app, in
  Foglietto's `recovery` folder. The app asks iOS to leave them out of backups.

Text is saved to Recent notes when the app goes to the background, when you
clear the page, and before an incoming share replaces it. A page that is only
whitespace is never saved. Recovery is a short safety net for an ephemeral
notepad, not a notebook: older notes fall out as new ones arrive.

The interface follows the system appearance — light and dark — and the strings
are localized with an English fallback.

**Nothing leaves your device.** Foglietto has no account, no sync, no
analytics, and asks for no network permission. What you write stays in local
files.

## Availability

The iOS version requires **iOS 26 or later** and is being tested through
TestFlight. The Android version is tested through Google Play internal testing.
Both are still under development.

## Development

```text
shared/         Kotlin Multiplatform domain and data code, with common and JVM tests
iosApp/         Native iOS app, Swift package bridge, unit tests and UI tests
androidApp/     Native Android app (Jetpack Compose)
tool/           Structural verification scripts and CI helpers
container/      Development container image, bootstrap and smoke tests (see CONTAINER.md)
.github/        Quality checks, the iOS and Android build/release workflows, the container image build, and the re-run of jobs that got no runner
docs/           Product vision, behaviour spec and UI design bible (kept locally, not versioned)
```

### Development container

A container image has the Linux toolchain for the shared code and the Android
app: JDK 17 and 21, Gradle, `git`, `git-filter-repo`, `gh`, `vim`, `ripgrep`
and `just`. The Android SDK cannot be redistributed, so `foglietto-bootstrap`
installs it into your home after you accept its licences. GitHub Actions
publishes the image to GHCR as `ghcr.io/paolo-santucci/foglietto`; its common
parts come from the `container/common` submodule
([common-container](https://github.com/paolo-santucci/common-container)).

```bash
podman run -it --rm --userns=keep-id:uid=1000,gid=1000 \
    -v "$PWD":/workspace:Z -v foglietto-home:/home/dev \
    ghcr.io/paolo-santucci/foglietto:latest
foglietto-bootstrap
```

How to use it with Podman or airtight-box, the bootstrap script, the smoke
tests and the Android emulators (headless in the container for agents,
windowed in the `android-dev-support` distrobox) are described in
**[CONTAINER.md](CONTAINER.md)**.

### Shared code on Linux or macOS

Install **JDK 17**, then run:

```bash
./gradlew check
```

For a scoped test run:

```bash
./gradlew :shared:jvmTest
```

### iOS app on macOS

Use **Xcode 26** and JDK 17. Build the shared framework first:

```bash
./gradlew :shared:assembleSharedReleaseXCFramework
open iosApp/iosApp.xcodeproj
```

Select the `iosApp` scheme and an iOS 26 simulator or device. Device builds
require your own signing configuration. The local Swift package at
`iosApp/SharedPackage/Package.swift` references the generated XCFramework;
CocoaPods is not required.

GitHub Actions runs shared tests and structural checks on Linux, plus iOS
archives and simulator tests on macOS. Release tags beginning with `v` also
run the signed TestFlight upload using repository secrets.

When GitHub has no free macOS runner it cancels the job, and the run turns red
without having started. The *Re-run unacquired* workflow looks every 30 minutes
at the failed runs of the last 24 hours and re-runs those, at most three times
each, if their commit is still current. Runs that really failed stay red, and
runs started from a `v*` tag are never re-run automatically because they
publish: re-run those by hand. Started by hand, the workflow only reports what
it would do, unless you clear `dry_run`. The rules are in
`tool/rerun_unacquired_runs.sh`; a new workflow with a macOS job must be added
to its list.

### Android app

Install **JDK 17** and an Android SDK with platform 36, then:

```bash
./gradlew :androidApp:assembleDebug
```

GitHub Actions builds a signed release bundle and a release APK on every push
and pull request. On a `v*` tag — or a manual *Android Release* dispatch — it
uploads that bundle to the Google Play Console (internal testing by default).
The workflow needs these repository secrets:

- `ANDROID_KEYSTORE_BASE64` — the upload keystore, base64-encoded.
- `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
- `PLAY_SERVICE_ACCOUNT_JSON_BASE64` — a Play Developer API service-account key,
  base64-encoded.

Without them the release bundle still builds, unsigned, and the log says so.

In that workflow `versionName` defaults to `1.0.0` and `versionCode` starts from
the Actions run number. Set the repository variables `ANDROID_MARKETING_VERSION` and
`ANDROID_BUILD_NUMBER_OFFSET` to pin them (the offset must exceed any
versionCode already uploaded to Play).

Every other build, F-Droid's included, takes its version from
`foglietto.versionCode` and `foglietto.versionName` in `gradle.properties`.
F-Droid looks for tags such as `v1.0.0` and reads the version there, so raise
both values before you tag a stable release. A stable tag also publishes a
signed APK on GitHub Releases, which F-Droid serves if its own build matches.
Never change the signing key after the first release: updates would stop
working. The text and images of the F-Droid
page are in `fastlane/metadata/android/`.

## License

The Kotlin Multiplatform and native iOS/Android implementation is by Paolo
Santucci. Licensed under the [GNU General Public License v3.0](LICENSE).
