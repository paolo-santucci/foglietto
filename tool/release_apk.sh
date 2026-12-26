#!/usr/bin/env bash
# Build the signed APK that a stable tag publishes on GitHub Releases.
#
# F-Droid rebuilds the same tag and serves this file only if its own build is
# identical apart from the signature. So the version must come from
# gradle.properties, never from ANDROID_VERSION_CODE / ANDROID_VERSION_NAME.
#
# Usage: tool/release_apk.sh v<versionName> <output directory>
# Needs JDK 17, ANDROID_HOME and the four ANDROID_KEY* signing variables.
set -euo pipefail

TAG="${1:?usage: release_apk.sh v<versionName> <output directory>}"
OUT="${2:?usage: release_apk.sh v<versionName> <output directory>}"
cd "$(dirname "$0")/.."

for name in ANDROID_KEYSTORE_PATH ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_ALIAS ANDROID_KEY_PASSWORD; do
  if [ -z "${!name:-}" ]; then
    echo "ERROR: $name is not set: the APK would not be signed." >&2
    exit 1
  fi
done

VERSION=$(sed -n 's/^foglietto\.versionName=//p' gradle.properties)
if [ "$TAG" != "v$VERSION" ]; then
  echo "ERROR: the tag is $TAG but gradle.properties says $VERSION. Raise foglietto.versionName and foglietto.versionCode, then tag again." >&2
  exit 1
fi

env -u ANDROID_VERSION_CODE -u ANDROID_VERSION_NAME \
  ./gradlew :androidApp:assembleRelease --no-daemon

APK=androidApp/build/outputs/apk/release/androidApp-release.apk
APKSIGNER=$(find "$ANDROID_HOME/build-tools" -name apksigner -type f | sort -V | tail -1)
# Fails when the APK is missing, unsigned or damaged.
CERTS=$("$APKSIGNER" verify --print-certs "$APK")
sed -n 's/^.*certificate SHA-256 digest: /Signing certificate SHA-256: /p' <<< "$CERTS"

mkdir -p "$OUT"
cp "$APK" "$OUT/foglietto-$VERSION.apk"
ls -l "$OUT/foglietto-$VERSION.apk"
