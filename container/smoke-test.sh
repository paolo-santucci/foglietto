#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# shellcheck disable=SC2317,SC2329 # hooks and helpers are called by the framework
#
# container/smoke-test.sh — installed as `foglietto-smoke-test`. The common
# checks (user, environment, git, gh, git-filter-repo, vim, ripgrep and just
# exercised, host integration, the checkout) come from
# container/common/lib/smoke.sh; this file adds Foglietto's:
#
#   image (default)  JDK 17 and 21, the tools the structural gates use, the
#                    Android SDK if installed (a warning if not), the
#                    headless emulator when /dev/kvm is there, the Gradle
#                    seed. No network, no checkout.
#   --emulator       also boots the headless emulator, takes a screenshot
#                    and stops it (a few minutes; needs /dev/kvm)
#   --skip-android   with any level, for a container bootstrapped without
#                    the Android SDK: the SDK, the emulator, the debug APK
#                    and ./gradlew check are not checked
#   --project        also local.properties, the Gradle wrapper and its JDK
#                    toolchains, and a build: :shared:jvmTest and the debug
#                    APK (the first run downloads dependencies)
#   --full           also ./gradlew check and the structural gates, what
#                    quality.yml runs
#
# Exit status 0 when every check passed, 1 otherwise; warnings never fail.

CC_PROJECT=foglietto
CC_ENV_VARS=(JAVA_HOME JAVA_HOME_17 JAVA_HOME_21 ANDROID_HOME ANDROID_SDK_ROOT)
# What the build, the gates and tool/run_android.sh use.
CC_EXTRA_TOOLS=(shellcheck python3 pgrep setsid curl zip unzip jq)
CC_ROOT="${CC_ROOT:-/usr/local/lib/common-container}"

cc_is_checkout() { [[ -n "$1" && -x "$1/gradlew" && -f "$1/settings.gradle.kts" && -d "$1/shared" ]]; }

# shellcheck source=lib/smoke.sh
. "$CC_ROOT/lib/smoke.sh"
# shellcheck source=stacks/android-sdk/smoke.sh
. "$CC_ROOT/stacks/android-sdk/smoke.sh"
# shellcheck source=stacks/android-emulator/smoke.sh
. "$CC_ROOT/stacks/android-emulator/smoke.sh"
# shellcheck source=stacks/gradle/smoke.sh
. "$CC_ROOT/stacks/gradle/smoke.sh"

CC_ANDROID_PACKAGES=("platform-tools" "platforms;android-36" "build-tools;36.0.0")
# Keep in step with container/bootstrap.sh.
CC_ANDROID_EMULATOR_API=30
CC_ANDROID_EMULATOR_DEVICE=pixel_2
CC_ANDROID_EMULATOR_AVD=foglietto_api30
ANDROID_BUILD_TOOLS="36.0.0"
ANDROID_PLATFORM="android-36"

shellcheck_works() {
    printf '#!/usr/bin/env bash\necho "ok"\n' > "$CC_WORK/s.sh" && shellcheck "$CC_WORK/s.sh"
}

java_major() { "$1/bin/java" -XshowSettings:properties -version 2>&1 | awk -F' = ' '/java.specification.version/ {print $2; exit}'; }

# jdk_compiles MAJOR JAVA_HOME: compile and run a class with that JDK.
jdk_compiles() {
    local d="$CC_WORK/java$1"
    mkdir -p "$d" \
        && printf 'public class Hello { public static void main(String[] a) { System.out.println("hi " + Runtime.version().feature()); } }\n' > "$d/Hello.java" \
        && "$2/bin/javac" -d "$d" "$d/Hello.java" \
        && [[ "$("$2/bin/java" -cp "$d" Hello)" == "hi $1" ]]
}

foglietto_java_smoke() {
    local major v var home
    cc_section "Java"
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/javac" ]]; then
        major=$(java_major "$JAVA_HOME")
        if [[ "$major" == "17" ]]; then
            cc_ok "JAVA_HOME is a JDK 17 ($JAVA_HOME)"
        else
            cc_warn "JAVA_HOME is JDK $major, not 17: CI runs Gradle on 17; fine if you switched on purpose"
        fi
    else
        cc_bad "JAVA_HOME" "JAVA_HOME '${JAVA_HOME:-<unset>}' is not a JDK"
    fi
    for v in 17 21; do
        var="JAVA_HOME_$v"
        home="${!var:-}"
        if [[ -n "$home" && -x "$home/bin/javac" && "$(java_major "$home")" == "$v" ]]; then
            cc_ok "$var is a JDK $v ($home)"
            cc_check "JDK $v compiles and runs a class" jdk_compiles "$v" "$home"
        else
            cc_bad "$var" "$var '${home:-<unset>}' is not a JDK $v"
        fi
    done
    if [[ "$(java_major "$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")")" == "17" ]]; then
        cc_ok "'java' on PATH is JDK 17"
    else
        cc_warn "'java' on PATH is not JDK 17: $(java -version 2>&1 | head -n 1)"
    fi
}

# Image level: the image's toolchains, the per-user SDK if installed.
cc_smoke_image() {
    local sdk="${ANDROID_HOME:-$HOME/Android/Sdk}" bt
    cc_section "Gate tools"
    cc_check "shellcheck lints a script" shellcheck_works
    foglietto_java_smoke
    cc_android_sdk_smoke
    cc_android_emulator_smoke
    bt="$sdk/build-tools/$ANDROID_BUILD_TOOLS"
    if ((!CC_SKIP_ANDROID)) && [[ -x "$bt/d8" ]]; then
        cc_check "d8 runs (build-tools $ANDROID_BUILD_TOOLS)" "$bt/d8" --version
        cc_check "android.jar present for $ANDROID_PLATFORM" test -s "$sdk/platforms/$ANDROID_PLATFORM/android.jar"
    fi
    if [[ "${ANDROID_SDK_ROOT:-}" != "${ANDROID_HOME:-}" ]]; then
        cc_warn "ANDROID_SDK_ROOT ('${ANDROID_SDK_ROOT:-<unset>}') differs from ANDROID_HOME ('${ANDROID_HOME:-<unset>}')"
    fi
    cc_gradle_smoke
}

# --project and --full, run inside the checkout.
cc_smoke_project() {
    local sdk_dir want_gradle gv tc v gate
    cc_section "Foglietto checkout"
    if [[ -f local.properties ]]; then
        sdk_dir=$(sed -n 's/^sdk\.dir=//p' local.properties | tail -n 1)
        if [[ -z "$sdk_dir" || "$sdk_dir" == "${ANDROID_HOME:-}" || "$sdk_dir" -ef "${ANDROID_HOME:-}" ]]; then
            cc_ok "local.properties is consistent with ANDROID_HOME"
        else
            cc_bad "local.properties" "local.properties sets sdk.dir=$sdk_dir but the container SDK is $ANDROID_HOME (a host file leaked in? run foglietto-bootstrap)"
        fi
    else
        cc_ok "no local.properties (Gradle uses ANDROID_HOME)"
    fi
    if [[ -z "$(git ls-files -- local.properties 2>/dev/null)" ]]; then
        cc_ok "local.properties is not tracked"
    else
        cc_bad "local.properties tracked" "local.properties is tracked by git: it must stay local"
    fi

    # The version the wrapper pins, e.g. .../gradle-9.1.0-bin.zip -> 9.1.0
    want_gradle=$(sed -n 's#^distributionUrl=.*/gradle-\([0-9][0-9.]*\)-[a-z]*\.zip$#\1#p' gradle/wrapper/gradle-wrapper.properties 2>/dev/null)
    gv=$(./gradlew --no-daemon --version 2>&1)
    if grep -q "^Gradle ${want_gradle:-[0-9]}" <<<"$gv" && grep -Eq '^Daemon JVM:.*17|^Launcher JVM:[[:space:]]+17' <<<"$gv"; then
        cc_ok "Gradle wrapper runs: Gradle ${want_gradle:-?} on JDK 17"
    elif grep -q '^Gradle [0-9]' <<<"$gv"; then
        cc_warn "Gradle runs, but not as expected (want ${want_gradle:-?} on JDK 17): $(grep -E '^Gradle |JVM:' <<<"$gv" | tr '\n' ' ')"
    else
        cc_bad "gradle wrapper" "./gradlew --version failed"
        printf '%s\n' "$gv" | tail -n 15 | sed 's/^/        | /'
    fi

    # Toolchains: the build pins JDK 17 and the Robolectric matrix needs 21;
    # Gradle must find both in /usr/lib/jvm on its own.
    tc=$(./gradlew --no-daemon --console=plain javaToolchains 2>&1)
    for v in 17 21; do
        if grep -Eq "Language Version:[[:space:]]+$v\b" <<<"$tc"; then
            cc_ok "Gradle detects a JDK $v toolchain"
        else
            cc_bad "toolchain $v" "Gradle does not detect a JDK $v toolchain (./gradlew javaToolchains)"
        fi
    done

    cc_section "Build (needs network on the first run)"
    if ((CC_SKIP_ANDROID)); then
        cc_check "./gradlew :shared:jvmTest" ./gradlew --no-daemon --console=plain :shared:jvmTest
        cc_skip "debug APK (--skip-android)"
    else
        cc_check "./gradlew :shared:jvmTest :androidApp:assembleDebug" \
            ./gradlew --no-daemon --console=plain :shared:jvmTest :androidApp:assembleDebug
        cc_check "debug APK produced" \
            bash -c 'compgen -G "androidApp/build/outputs/apk/debug/*.apk" >/dev/null'
    fi

    if cc_level_at_least full; then
        cc_section "Full verification (what quality.yml runs)"
        if ((CC_SKIP_ANDROID)); then
            cc_skip "./gradlew check, which builds the Android app (--skip-android)"
        else
            cc_check "./gradlew check" ./gradlew --no-daemon --console=plain check
        fi
        # m8 chains m1, m4, m5, m6 and m7; the chrome-morph gate is separate.
        for gate in tool/m8_gate.sh tool/sp_chrome_morph_gate.sh; do
            if [[ -f "$gate" ]]; then
                cc_check "bash $gate" bash "$gate"
            else
                cc_warn "$gate not found: skipped"
            fi
        done
    fi
}

cc_smoke_main "$@"
