#!/usr/bin/env bash
# CAPTURE_CMD di capture_ios.sh e capture_android.sh: mette le note inventate in
# Note recenti ed esegue i flow con il tema chiaro e poi con quello scuro.
# Riceve DEVICE_ID, LOCALE, SHOTS_DIR, APP_ID; legge PLATFORM (ios|android).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
notes="$here/notes/$LOCALE"
debug="$here/../raw/_debug/$PLATFORM-$LOCALE-$(date +%s)"

seed() {
  local f
  if [ "$PLATFORM" = ios ]; then
    xcrun simctl terminate "$DEVICE_ID" "$APP_ID" 2>/dev/null || true
    local data; data="$(xcrun simctl get_app_container "$DEVICE_ID" "$APP_ID" data)"
    mkdir -p "$data/Documents"; rm -f "$data/Documents/"*.txt
    cp "$notes/"*.txt "$data/Documents/"
  else
    adb -s "$DEVICE_ID" shell am force-stop "$APP_ID"
    adb -s "$DEVICE_ID" shell "run-as $APP_ID sh -c 'mkdir -p files/recovery; rm -f files/recovery/*.txt'"
    for f in "$notes/"*.txt; do
      adb -s "$DEVICE_ID" shell "run-as $APP_ID sh -c 'cat > files/recovery/$(basename "$f")'" < "$f"
    done
  fi
}

appearance() {
  if [ "$PLATFORM" = ios ]; then xcrun simctl ui "$DEVICE_ID" appearance "$1"
  else adb -s "$DEVICE_ID" shell cmd uimode night "$([ "$1" = dark ] && echo yes || echo no)" >/dev/null; fi
  sleep 5
}

# Subito dopo il cambio di densità la barra di stato può ignorare la modalità demo: ripetila.
status_bar() {
  [ "$PLATFORM" = android ] || return 0
  local c
  for c in "enter" "clock -e hhmm 0941" "battery -e level 100 -e plugged false" \
           "network -e wifi show -e level 4 -e fully true" "network -e mobile hide" "notifications -e visible false"; do
    adb -s "$DEVICE_ID" shell "am broadcast -a com.android.systemui.demo -e command $c" >/dev/null
  done
}

flow() {
  local try
  for try in 1 2 3; do
    seed
    status_bar
    if (cd "$SHOTS_DIR" && maestro --device "$DEVICE_ID" test --test-output-dir "$SHOTS_DIR" \
          --debug-output "$debug/$1-$try" --flatten-debug-output -e APP_ID="$APP_ID" "$here/$1.yaml"); then
      # Maestro 2.12 salva le catture nella cartella di debug.
      find "$debug/$1-$try" -name 'shot_*.png' -exec cp {} "$SHOTS_DIR/" \;
      return 0
    fi
    echo "Flow $1 fallito, tentativo $try" >&2
  done
  return 1
}

# Testo di sistema più grande, come lo può impostare chiunque: nelle miniature si legge meglio.
if [ "$PLATFORM" = ios ]; then xcrun simctl ui "$DEVICE_ID" content_size extra-extra-large
else adb -s "$DEVICE_ID" shell settings put system font_scale 1.3; fi

appearance light
flow flow_light
appearance dark
flow flow_dark
appearance light
