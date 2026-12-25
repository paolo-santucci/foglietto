#!/usr/bin/env bash
# Crea e avvia un emulatore API 35 senza finestra. Non accetta licenze: usa quelle già presenti sul runner.
set -euo pipefail
sdk="${ANDROID_HOME:?}"; tools="$sdk/cmdline-tools/latest/bin"; image="system-images;android-35;google_apis;x86_64"
"$tools/sdkmanager" platform-tools emulator "$image" </dev/null >/dev/null
# avdmanager ed emulator devono usare la stessa cartella: con XDG_CONFIG_HOME, sul runner, divergono.
export ANDROID_AVD_HOME="$HOME/.android/avd"
mkdir -p "$ANDROID_AVD_HOME"
echo no | "$tools/avdmanager" create avd --force --name store --package "$image" --device pixel_7_pro
nohup "$sdk/emulator/emulator" -avd store -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect \
  -memory 4096 -cores 4 > "$RUNNER_TEMP/emulator.log" 2>&1 &
pid=$!
adb="$sdk/platform-tools/adb"
for ((i = 0; i < 180; i++)); do
  [ "$("$adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break
  kill -0 "$pid" 2>/dev/null || { cat "$RUNNER_TEMP/emulator.log"; echo "Emulatore terminato" >&2; exit 1; }
  sleep 2
done
[ "$i" -lt 180 ] || { cat "$RUNNER_TEMP/emulator.log"; echo "Emulatore non avviato in tempo" >&2; exit 1; }
for s in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$sdk/platform-tools/adb" shell settings put global "$s" 0
done
echo "$sdk/platform-tools" >> "$GITHUB_PATH"
