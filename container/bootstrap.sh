#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# shellcheck disable=SC2317,SC2329 # hooks are called by the framework
#
# container/bootstrap.sh — installed as `foglietto-bootstrap`. Sets up what
# the image cannot carry (container/common/RULES.md, section 6). The common
# steps (git identity, GitHub CLI, checkout or --clone, safe.directory, smoke
# test, summary) come from container/common/lib/bootstrap.sh; this file adds
# Foglietto's:
#
#   - the Android SDK, installed into ~/Android/Sdk after you accept its
#     licences (they forbid shipping it in an image)
#   - with /dev/kvm (airtight-box --kvm): the headless emulator, its API 30
#     system image and the AVD foglietto_api30, for agents
#     (android-headless; the same AVD tool/run_android.sh uses)
#   - local.properties pointing at that SDK (gitignored)
#   - the Gradle distribution, copied from the image's seed into ~/.gradle,
#     and the project's dependencies, warmed per checkout
#
# Release signing material (upload keystore, Play service account) is NEVER
# set up here or stored in the image: it exists only as CI secrets.
#
# Idempotent: every step checks before it changes anything. It never needs
# root.

CC_PROJECT=foglietto
CC_REPO_URL="${FOGLIETTO_REPO_URL:-https://github.com/paolo-santucci/foglietto.git}"
CC_REPO_BRANCH=""
CC_ROOT="${CC_ROOT:-/usr/local/lib/common-container}"

cc_is_checkout() { [[ -n "$1" && -x "$1/gradlew" && -f "$1/settings.gradle.kts" && -d "$1/shared" ]]; }

# shellcheck source=lib/bootstrap.sh
. "$CC_ROOT/lib/bootstrap.sh"
# shellcheck source=stacks/android-sdk/bootstrap.sh
. "$CC_ROOT/stacks/android-sdk/bootstrap.sh"
# shellcheck source=stacks/android-emulator/bootstrap.sh
. "$CC_ROOT/stacks/android-emulator/bootstrap.sh"
# shellcheck source=stacks/gradle/bootstrap.sh
. "$CC_ROOT/stacks/gradle/bootstrap.sh"

# Android SDK pins: keep in step with quality.yml / android-release.yml.
CC_ANDROID_PACKAGES=("platform-tools" "platforms;android-36" "build-tools;36.0.0")
# The headless emulator: the image, profile and AVD name tool/run_android.sh
# defaults to (API 30 is what boots reliably under nested virtualisation;
# minSdk 26 accepts it). Keep in step with container/smoke-test.sh.
CC_ANDROID_EMULATOR_API=30
CC_ANDROID_EMULATOR_DEVICE=pixel_2
CC_ANDROID_EMULATOR_AVD=foglietto_api30

FOGLIETTO_SKIP_GRADLE=0
foglietto_options() {
    case "$1" in
        --skip-gradle) FOGLIETTO_SKIP_GRADLE=1; CC_SHIFT=1 ;;
    esac
}
foglietto_usage() {
    echo "  --skip-gradle        do not warm the Gradle dependency cache"
}
CC_OPTION_HANDLERS+=(foglietto_options)
CC_USAGE_HANDLERS+=(foglietto_usage)

# local.properties: sdk.dir must be the container's SDK. A file that came
# from the host through a bind mount (Android Studio writes one) is kept and
# reported instead of rewritten.
foglietto_local_properties_step() {
    local lp current
    cc_step "Android: local.properties"
    if [[ -z "$CC_REPO_DIR" ]]; then
        cc_info "skipped (no checkout)"
        return 0
    fi
    lp="$CC_REPO_DIR/local.properties"
    if [[ ! -f "$lp" ]]; then
        printf '%s\n' \
            '# Written by foglietto-bootstrap for the container. Not committed (.gitignore).' \
            "sdk.dir=$ANDROID_HOME" > "$lp"
        cc_info "created local.properties (sdk.dir=$ANDROID_HOME)"
        return 0
    fi
    current=$(sed -n 's/^sdk\.dir=//p' "$lp" | tail -n 1)
    if [[ -z "$current" || "$current" == "$ANDROID_HOME" ]]; then
        cc_info "local.properties already consistent"
    else
        cc_todo "local.properties points sdk.dir at '$current' (a host path?). Inside the container it must be $ANDROID_HOME: move the host file aside or remove the sdk.dir line"
    fi
}

# Configuring every project resolves the plugins (AGP, Kotlin) and the
# dependency graph declared in gradle/libs.versions.toml.
foglietto_gradle_warmup_step() {
    cc_step "Gradle dependencies"
    if [[ -z "$CC_REPO_DIR" ]] || ((FOGLIETTO_SKIP_GRADLE)); then
        cc_info "skipped"
    elif [[ ! -x "$(cc_android_sdkmanager)" ]]; then
        cc_info "skipped: the Android SDK is not installed yet"
    elif (cd "$CC_REPO_DIR" && ./gradlew --no-daemon --console=plain --quiet help \
            :shared:dependencies :androidApp:dependencies >/dev/null); then
        cc_info "plugins and dependencies are cached in ${GRADLE_USER_HOME:-$HOME/.gradle}"
    else
        cc_error "Gradle could not resolve the build (network? proxy?). Re-run: foglietto-bootstrap --skip-smoke-test"
    fi
}

cc_project_steps() {
    cc_android_sdk_step
    cc_android_emulator_step
    foglietto_local_properties_step
    cc_gradle_seed_step
    foglietto_gradle_warmup_step
}

cc_bootstrap_main "$@"
