#!/usr/bin/env bash
# Scrive le catture nel log come base64, per chi non raggiunge gli artifact.
set -euo pipefail
cd store-assets/raw 2>/dev/null || exit 0
find . -name '*.png' -not -path './_debug/*' | sort > "$RUNNER_TEMP/shots"
[ -s "$RUNNER_TEMP/shots" ] && [ "${1:-}" = success ] || find ./_debug -name '*.png' 2>/dev/null | sort | tail -n 6 >> "$RUNNER_TEMP/shots" || true
while IFS= read -r f; do
  echo "-----BEGIN SHOT ${f#./}-----"; openssl base64 -in "$f"; echo "-----END SHOT ${f#./}-----"
done < "$RUNNER_TEMP/shots"
