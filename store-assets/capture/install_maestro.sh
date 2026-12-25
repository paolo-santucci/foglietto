#!/usr/bin/env bash
# Stessa versione e stesso SHA-256 usati da common-device-preview.
set -euo pipefail
curl -fsSL --retry 3 https://github.com/mobile-dev-inc/maestro/releases/download/cli-2.12.0/maestro.zip -o "$RUNNER_TEMP/maestro.zip"
echo "a6044a84542f522f434c5dc3d609e60c7446d423f3ed1b2ae513f5c48663ec5e  $RUNNER_TEMP/maestro.zip" | shasum -a 256 --check --strict
unzip -q "$RUNNER_TEMP/maestro.zip" -d "$RUNNER_TEMP/maestro-cli"
echo "$RUNNER_TEMP/maestro-cli/maestro/bin" >> "$GITHUB_PATH"
