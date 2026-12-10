#!/usr/bin/env bash
# The *_works helpers below are called indirectly through check(); shellcheck
# cannot see that and reports them as unreachable (SC2317) or never invoked
# (SC2329, newer releases).
# shellcheck disable=SC2317,SC2329
#
# container/smoke-test.sh — health checks for the Foglietto development
# container. Installed in the image as `foglietto-smoke-test`.
#
# Levels, each one including the previous:
#
#   (default)   image: user, locale, required tools (exercised, not just found
#               on PATH), both JDKs, the emulator's runtime, the Gradle seed,
#               the Android SDK in the user's home if foglietto-bootstrap has
#               installed it (a warning if not), and what the host passed in
#               (/dev/kvm, GPU render node, Wayland display). No repository,
#               no network.
#   --project   also the Android SDK (required from this level on) and the
#               checkout in the current directory (or --repo DIR):
#               git can read it, local.properties, the Gradle wrapper runs on
#               JDK 17 and finds both toolchains, then builds the debug APK and
#               runs the shared JVM tests. Needs network the first time.
#   --full      also `./gradlew check` and the structural gates, i.e. what
#               quality.yml runs in CI.
#
#   --emulator  in addition to any level: boots the emulator, installs and
#               starts the app (tool/run_android.sh --no-scrcpy --shutdown).
#               Needs /dev/kvm and a checkout; takes a few minutes.
#
# Exit status: 0 when every check passed (warnings allowed), 1 otherwise.
# Every failing check prints what is wrong; the run does not stop at the first
# failure, so one invocation reports everything that needs fixing.

set -uo pipefail

LEVEL="image"
REPO_DIR=""
EMULATOR_RUN=0

usage() {
    cat <<'EOF'
Usage: foglietto-smoke-test [--project | --full] [--emulator] [--repo DIR]

  (no flag)    check the image and what the host passed in (KVM, GPU, Wayland)
  --project    also check the repository and build it (assembleDebug + jvmTest)
  --full       also run ./gradlew check and the tool/*_gate.sh structural gates
  --emulator   also boot the emulator and start the app (needs /dev/kvm)
  --repo DIR   repository to check (default: the git top level of the current
               directory)
  -h, --help   show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --project)  LEVEL="project" ;;
        --full)     LEVEL="full" ;;
        --emulator) EMULATOR_RUN=1 ;;
        --repo)     [[ $# -ge 2 ]] || { echo "--repo needs a directory" >&2; exit 2; }
                    REPO_DIR="$2"; shift ;;
        --repo=*)   REPO_DIR="${1#*=}" ;;
        -h|--help)  usage; exit 0 ;;
        *)          echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Environment defaults. The image sets these with ENV, but `su -`, SSH and
# some terminal integrations can drop them. Record which ones the calling
# shell lacked (reported below), then load the image's defaults so the rest of
# the checks test the installation rather than the entry point.
# ---------------------------------------------------------------------------
MISSING_ENV=()
for v in JAVA_HOME JAVA_HOME_17 JAVA_HOME_21 ANDROID_HOME ANDROID_SDK_ROOT; do
    [[ -n "${!v:-}" ]] || MISSING_ENV+=("$v")
done
PROFILE=/etc/profile.d/10-foglietto.sh
[[ -r "$PROFILE" ]] || PROFILE="$(dirname "$(readlink -f "$0")")/profile.sh"
# shellcheck source-path=SCRIPTDIR source=profile.sh
[[ -r "$PROFILE" ]] && . "$PROFILE"

# ---------------------------------------------------------------------------
# Reporting
# ---------------------------------------------------------------------------
PASS=0
FAIL=0
WARN=0
FAILED_CHECKS=()

if [[ -t 1 ]]; then
    C_OK=$'\e[32m'; C_FAIL=$'\e[31m'; C_WARN=$'\e[33m'; C_HEAD=$'\e[1m'; C_OFF=$'\e[0m'
else
    C_OK=""; C_FAIL=""; C_WARN=""; C_HEAD=""; C_OFF=""
fi

section() { printf '\n%s== %s ==%s\n' "$C_HEAD" "$*" "$C_OFF"; }
ok()      { PASS=$((PASS + 1)); printf '  %sPASS%s  %s\n' "$C_OK" "$C_OFF" "$*"; }
warn()    { WARN=$((WARN + 1)); printf '  %sWARN%s  %s\n' "$C_WARN" "$C_OFF" "$*"; }
# bad <check name> [explanation]: the explanation, when given, is what is printed.
bad()     { FAIL=$((FAIL + 1)); FAILED_CHECKS+=("[$1]"); printf '  %sFAIL%s  %s\n' "$C_FAIL" "$C_OFF" "${2:-$1}"; }

# check <description> <command...>: PASS when the command exits 0. On failure
# the last lines of its output are shown so the cause is visible.
check() {
    local desc="$1"; shift
    local out
    if out=$("$@" 2>&1); then
        ok "$desc"
    else
        bad "$desc"
        printf '%s\n' "$out" | tail -n 15 | sed 's/^/        | /'
    fi
}

# first_line <command...>: the first line a command prints (for version output).
first_line() { local out; out=$("$@" 2>&1); echo "${out%%$'\n'*}"; }

# tool_version <tool>: the first output line that carries a version number.
tool_version() {
    local flag="--version"
    case "$1" in zip|unzip) flag="-v" ;; esac
    local out line
    out=$("$1" "$flag" 2>&1)
    # Capture first: grep -m 1 on a pipe could SIGPIPE the tool under pipefail.
    line=$(grep -m 1 -E '[0-9]+\.[0-9]+|[0-9a-f]{12}' <<<"$out")
    echo "${line:-(no version output)}"
}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/foglietto-smoke.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# 1. User and shell environment
# ---------------------------------------------------------------------------
section "User and environment"

if [[ "$(id -u)" -ne 0 ]]; then
    ok "running as non-root user '$(id -un)' (uid $(id -u))"
else
    bad "non-root user" "running as root: start the container as the development user (uid 1000)"
fi

if [[ -n "${HOME:-}" && -d "$HOME" && -w "$HOME" ]]; then
    ok "HOME ($HOME) exists and is writable"
else
    bad "writable HOME" "HOME '${HOME:-<unset>}' is missing or not writable"
fi

if [[ ${#MISSING_ENV[@]} -eq 0 ]]; then
    ok "image environment variables present in this shell"
elif [[ -r /etc/profile.d/10-foglietto.sh ]]; then
    warn "this shell lacked ${MISSING_ENV[*]} (entered without the image's ENV: su -, SSH, a terminal integration?). Defaults loaded for this run; open a login shell (bash -l) to get them in your shell"
else
    bad "image environment" "this shell lacks ${MISSING_ENV[*]} and the image has no /etc/profile.d/10-foglietto.sh: pull a newer image"
fi

charmap=$(locale charmap 2>/dev/null || true)
if [[ "$charmap" == "UTF-8" ]]; then
    ok "locale charmap is UTF-8 (LANG=${LANG:-unset})"
else
    bad "UTF-8 locale" "locale charmap is '$charmap', expected UTF-8 (the gates scan UTF-8 sources)"
fi

# ---------------------------------------------------------------------------
# 2. Command-line tools: each one is exercised, not only located.
# ---------------------------------------------------------------------------
section "Command-line tools"

for tool in git gh git-filter-repo vim rg curl unzip zip jq shellcheck python3 bash pgrep setsid; do
    if command -v "$tool" >/dev/null 2>&1; then
        ok "$tool on PATH: $(tool_version "$tool")"
    elif [[ "$tool" == git-filter-repo ]] && git filter-repo --version >/dev/null 2>&1; then
        # Fedora installs it in git's exec path, not on PATH.
        ok "git-filter-repo in git's exec path: $(git filter-repo --version 2>&1)"
    else
        bad "$tool installed" "$tool not found on PATH"
    fi
done

# git: create a repository and a commit.
git_works() {
    local r="$WORK/git-basic"
    git init -q -b main "$r" \
        && printf 'hello\n' > "$r/a.txt" \
        && git -C "$r" add a.txt \
        && git -C "$r" -c user.name=smoke -c user.email=smoke@example.invalid commit -q -m init \
        && [[ "$(git -C "$r" rev-list --count HEAD)" == 1 ]]
}
check "git can init, add and commit" git_works

# git-filter-repo: rewrite history to drop a path and confirm it is gone.
filter_repo_works() {
    local r="$WORK/git-filter"
    git init -q -b main "$r" || return 1
    printf 'keep\n' > "$r/keep.txt"
    printf 'secret\n' > "$r/secret.txt"
    git -C "$r" add . || return 1
    git -C "$r" -c user.name=smoke -c user.email=smoke@example.invalid commit -q -m init || return 1
    git -C "$r" filter-repo --force --quiet --invert-paths --path secret.txt || return 1
    [[ -z "$(git -C "$r" log --all --format= --name-only -- secret.txt)" ]] \
        && [[ -n "$(git -C "$r" ls-files keep.txt)" ]]
}
check "git filter-repo rewrites history (drops a path)" filter_repo_works

# ripgrep: find a known line, and only that line.
rg_works() {
    local d="$WORK/rg"
    mkdir -p "$d" \
        && printf 'alpha\nneedle 42\nomega\n' > "$d/f.txt" \
        && [[ "$(rg --no-filename --no-line-number 'needle \d+' "$d")" == "needle 42" ]]
}
check "ripgrep finds a pattern" rg_works

# vim: edit a file headlessly (Ex mode, no user vimrc) and check the result.
vim_works() {
    local f="$WORK/vim.txt"
    printf 'one\n' > "$f" \
        && vim -N -u NONE -i NONE -es -c 'normal! Gotwo' -c 'wq' "$f" </dev/null \
        && [[ "$(cat "$f")" == $'one\ntwo' ]]
}
check "vim edits a file in Ex mode" vim_works

# gh: the binary works offline; authentication is the bootstrap script's job.
check "gh runs (help, no network)" gh help
if gh auth status >/dev/null 2>&1 || [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
    ok "gh is authenticated (or a GH_TOKEN/GITHUB_TOKEN is set)"
else
    warn "gh is not authenticated: run 'foglietto-bootstrap' (or 'gh auth login') when you need GitHub"
fi

# The gates in tool/ are bash: keep the shellcheck linter usable.
shellcheck_works() {
    printf '#!/usr/bin/env bash\necho "ok"\n' > "$WORK/s.sh" && shellcheck "$WORK/s.sh"
}
check "shellcheck lints a script" shellcheck_works

# ---------------------------------------------------------------------------
# 3. Java
# ---------------------------------------------------------------------------
section "Java"

java_major() { "$1/bin/java" -XshowSettings:properties -version 2>&1 | awk -F' = ' '/java.specification.version/ {print $2; exit}'; }

if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/javac" ]]; then
    major=$(java_major "$JAVA_HOME")
    if [[ "$major" == "17" ]]; then
        ok "JAVA_HOME is a JDK 17 ($JAVA_HOME)"
    else
        warn "JAVA_HOME is JDK $major, not 17: CI runs Gradle on 17; fine if you switched on purpose"
    fi
else
    bad "JAVA_HOME" "JAVA_HOME '${JAVA_HOME:-<unset>}' is not a JDK"
fi

# jdk_compiles <major> <java home>: compile and run a class with that JDK.
jdk_compiles() {
    local d="$WORK/java$1"
    mkdir -p "$d" \
        && printf 'public class Hello { public static void main(String[] a) { System.out.println("hi " + Runtime.version().feature()); } }\n' > "$d/Hello.java" \
        && "$2/bin/javac" -d "$d" "$d/Hello.java" \
        && [[ "$("$2/bin/java" -cp "$d" Hello)" == "hi $1" ]]
}

for v in 17 21; do
    var="JAVA_HOME_$v"
    home="${!var:-}"
    if [[ -n "$home" && -x "$home/bin/javac" && "$(java_major "$home")" == "$v" ]]; then
        ok "$var is a JDK $v ($home)"
    else
        bad "$var" "$var '${home:-<unset>}' is not a JDK $v"
        continue
    fi
    check "JDK $v compiles and runs a class" jdk_compiles "$v" "$home"
done

if [[ "$(java_major "$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")")" == "17" ]]; then
    ok "'java' on PATH is JDK 17"
else
    warn "'java' on PATH is not JDK 17: $(first_line java -version)"
fi

# ---------------------------------------------------------------------------
# 4. Android SDK (installed by foglietto-bootstrap into the user's home) and
#    the emulator runtime (in the image)
# ---------------------------------------------------------------------------
section "Android SDK and emulator"

ANDROID_PLATFORM="android-36"
ANDROID_BUILD_TOOLS="36.0.0"
EMULATOR_IMAGE="${FOGLIETTO_EMULATOR_IMAGE:-system-images;android-30;google_apis;x86_64}"
SDK="${ANDROID_HOME:-/nonexistent}"
EMULATOR_BIN="$SDK/emulator/emulator"

# missing_sdk <name> <explanation>: a failure from --project on, a warning for
# the image alone (the SDK is per user and may simply not be installed yet).
missing_sdk() {
    if [[ "$LEVEL" == "image" && "$EMULATOR_RUN" == 0 ]]; then warn "$2"; else bad "$1" "$2"; fi
}

if [[ "${ANDROID_SDK_ROOT:-}" == "${ANDROID_HOME:-}" ]]; then
    ok "ANDROID_HOME=${ANDROID_HOME:-<unset>} (ANDROID_SDK_ROOT matches)"
else
    warn "ANDROID_SDK_ROOT ('${ANDROID_SDK_ROOT:-<unset>}') differs from ANDROID_HOME ('${ANDROID_HOME:-<unset>}')"
fi

if [[ ! -x "$SDK/cmdline-tools/latest/bin/sdkmanager" ]]; then
    missing_sdk "Android SDK" "the Android SDK is not installed in $SDK yet: run 'foglietto-bootstrap'"
else
    ok "Android command-line tools installed in $SDK"
    if [[ -w "$SDK" ]]; then
        ok "ANDROID_HOME is writable (sdkmanager can add packages)"
    else
        warn "ANDROID_HOME is not writable by $(id -un) (uid $(id -u)): sdkmanager cannot add packages"
    fi
    if [[ -f "$SDK/licenses/android-sdk-license" ]]; then
        ok "Android SDK licence accepted"
    else
        bad "SDK licences" "no accepted Android SDK licence: run 'foglietto-bootstrap' in a terminal"
    fi
    # First column of `sdkmanager --list_installed` is the package path.
    installed=$("$SDK/cmdline-tools/latest/bin/sdkmanager" --list_installed 2>/dev/null \
        | awk -F'|' 'NF > 1 { gsub(/[[:space:]]/, "", $1); print $1 }')
    for pkg in "platform-tools" "platforms;$ANDROID_PLATFORM" "build-tools;$ANDROID_BUILD_TOOLS"; do
        if grep -qxF -- "$pkg" <<<"$installed"; then
            ok "SDK package installed: $pkg"
        else
            bad "SDK $pkg" "SDK package missing: $pkg (run 'foglietto-bootstrap')"
        fi
    done
    check "adb runs" "$SDK/platform-tools/adb" version
    BT="$SDK/build-tools/$ANDROID_BUILD_TOOLS"
    check "aapt2 runs (build-tools $ANDROID_BUILD_TOOLS)" "$BT/aapt2" version
    check "d8 runs (build-tools $ANDROID_BUILD_TOOLS)" "$BT/d8" --version
    check "android.jar present for $ANDROID_PLATFORM" test -s "$SDK/platforms/$ANDROID_PLATFORM/android.jar"

    if [[ -x "$EMULATOR_BIN" ]]; then
        # -version loads the emulator and its shared libraries without a device.
        check "emulator runs (the image has its runtime libraries)" "$EMULATOR_BIN" -version
        if grep -qxF -- "$EMULATOR_IMAGE" <<<"$installed"; then
            ok "system image installed: $EMULATOR_IMAGE"
        else
            missing_sdk "system image" "system image missing: $EMULATOR_IMAGE (foglietto-bootstrap --with-emulator)"
        fi
    elif [[ "$EMULATOR_RUN" == 1 ]]; then
        bad "emulator" "the emulator is not installed: run 'foglietto-bootstrap --with-emulator'"
    else
        warn "the emulator is not installed (optional): 'foglietto-bootstrap --with-emulator'"
    fi
fi

check "scrcpy runs" scrcpy --version
if command -v Xwayland >/dev/null 2>&1; then
    ok "Xwayland installed (for the emulator's own X11 window)"
else
    bad "Xwayland" "Xwayland not found"
fi

# ---------------------------------------------------------------------------
# 5. What the host passed in: KVM, GPU, Wayland. A missing device is a
#    warning (most work needs none of them); a present but broken one fails.
# ---------------------------------------------------------------------------
section "Host devices"

if [[ ! -e /dev/kvm ]]; then
    warn "/dev/kvm not passed in: the emulator cannot run (airtight-box --kvm, or podman --device /dev/kvm)"
elif [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    bad "KVM access" "/dev/kvm is present but $(id -un) cannot open it ($(stat -c '%U:%G %a' /dev/kvm)); add --group-add keep-groups"
elif [[ -x "$EMULATOR_BIN" ]]; then
    check "KVM acceleration usable (emulator -accel-check)" "$EMULATOR_BIN" -accel-check
else
    ok "/dev/kvm is passed in and usable by $(id -un)"
fi

if compgen -G '/dev/dri/renderD*' >/dev/null; then
    ok "GPU render node present ($(compgen -G '/dev/dri/renderD*' | head -n 1)): the emulator can use -gpu host"
else
    warn "no GPU render node: the emulator falls back to software rendering"
fi

if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    check "Wayland display reachable (wayland-info)" wayland-info
else
    warn "no Wayland display: scrcpy cannot open a window (headless use only)"
fi

# ---------------------------------------------------------------------------
# 6. Gradle
# ---------------------------------------------------------------------------
section "Gradle"

GUH="${GRADLE_USER_HOME:-$HOME/.gradle}"
if [[ -d "$GUH" && -w "$GUH" ]]; then
    ok "Gradle user home is writable ($GUH)"
elif [[ ! -e "$GUH" && -w "$(dirname "$GUH")" ]]; then
    ok "Gradle user home ($GUH) does not exist yet; Gradle will create it"
else
    bad "Gradle user home" "'$GUH' is missing or not writable (a volume mounted with the wrong owner?)"
fi

seed_bin=$(compgen -G "/opt/gradle-seed/wrapper/dists/gradle-*/*/gradle-*/bin/gradle" | head -n 1)
if [[ -n "$seed_bin" ]]; then
    seed_dist=${seed_bin#/opt/gradle-seed/wrapper/dists/}
    seed_dist=${seed_dist%%/*}
    ok "Gradle distribution seeded in the image ($seed_dist)"
    if [[ -d "$GUH/wrapper/dists/$seed_dist" ]]; then
        ok "Gradle distribution available in $GUH (no download on first build)"
    else
        warn "$seed_dist is not in $GUH yet: run 'foglietto-bootstrap' (copies it) or the first ./gradlew downloads it"
    fi
else
    bad "Gradle seed" "no Gradle distribution under /opt/gradle-seed: rebuild or pull the image"
fi

# ---------------------------------------------------------------------------
# 7. Repository (--project / --full / --emulator)
# ---------------------------------------------------------------------------
if [[ "$LEVEL" != "image" || "$EMULATOR_RUN" == 1 ]]; then
    section "Repository"

    if [[ -z "$REPO_DIR" ]]; then
        REPO_DIR=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
    fi

    if [[ ! -x "$REPO_DIR/gradlew" || ! -f "$REPO_DIR/settings.gradle.kts" ]]; then
        bad "repository" "'$REPO_DIR' is not a Foglietto checkout (no executable gradlew / settings.gradle.kts): run 'foglietto-bootstrap --clone' or pass --repo DIR"
        REPO_DIR=""
    fi
fi

if [[ -n "$REPO_DIR" && ( "$LEVEL" != "image" || "$EMULATOR_RUN" == 1 ) ]]; then
    ok "Foglietto checkout found at $REPO_DIR"
    cd "$REPO_DIR" || exit 1

    if git status --porcelain >/dev/null 2>&1; then
        ok "git can read the checkout"
    else
        bad "git safe.directory" "git refuses the checkout: run 'foglietto-bootstrap' (adds it to safe.directory)"
    fi

    if [[ -w "$REPO_DIR" ]]; then
        ok "checkout is writable by $(id -un)"
    else
        bad "writable checkout" "$REPO_DIR is not writable by $(id -un): with rootless Podman use --userns=keep-id:uid=1000,gid=1000 (see CONTAINER.md)"
    fi

    if [[ -f local.properties ]]; then
        sdk_dir=$(sed -n 's/^sdk\.dir=//p' local.properties | tail -n 1)
        if [[ -z "$sdk_dir" || "$sdk_dir" == "${ANDROID_HOME:-}" || "$sdk_dir" -ef "${ANDROID_HOME:-}" ]]; then
            ok "local.properties is consistent with ANDROID_HOME"
        else
            bad "local.properties" "local.properties sets sdk.dir=$sdk_dir but the container SDK is $ANDROID_HOME (a host file leaked in? run foglietto-bootstrap)"
        fi
    else
        ok "no local.properties (Gradle uses ANDROID_HOME)"
    fi

    if [[ "$(git ls-files -- local.properties 2>/dev/null)" == "" ]]; then
        ok "local.properties is not tracked"
    else
        bad "local.properties tracked" "local.properties is tracked by git: it must stay local"
    fi

    # The version the wrapper pins, e.g. .../gradle-9.1.0-bin.zip -> 9.1.0
    want_gradle=$(sed -n 's#^distributionUrl=.*/gradle-\([0-9][0-9.]*\)-[a-z]*\.zip$#\1#p' gradle/wrapper/gradle-wrapper.properties 2>/dev/null)
    gv=$(./gradlew --no-daemon --version 2>&1)
    if grep -q "^Gradle ${want_gradle:-[0-9]}" <<<"$gv" && grep -Eq '^Daemon JVM:.*17|^Launcher JVM:[[:space:]]+17' <<<"$gv"; then
        ok "Gradle wrapper runs: Gradle ${want_gradle:-?} on JDK 17"
    elif grep -q '^Gradle [0-9]' <<<"$gv"; then
        warn "Gradle runs, but not as expected (want ${want_gradle:-?} on JDK 17): $(grep -E '^Gradle |JVM:' <<<"$gv" | tr '\n' ' ')"
    else
        bad "gradle wrapper" "./gradlew --version failed"
        printf '%s\n' "$gv" | tail -n 15 | sed 's/^/        | /'
    fi

    # Toolchains: the build pins JDK 17 and the Robolectric matrix needs 21;
    # Gradle must find both in /usr/lib/jvm on its own.
    tc=$(./gradlew --no-daemon --console=plain javaToolchains 2>&1)
    for v in 17 21; do
        if grep -Eq "Language Version:[[:space:]]+$v\b" <<<"$tc"; then
            ok "Gradle detects a JDK $v toolchain"
        else
            bad "toolchain $v" "Gradle does not detect a JDK $v toolchain (./gradlew javaToolchains)"
        fi
    done

    if [[ "$LEVEL" != "image" ]]; then
        section "Build (needs network on the first run)"
        check "./gradlew :shared:jvmTest :androidApp:assembleDebug" \
            ./gradlew --no-daemon --console=plain :shared:jvmTest :androidApp:assembleDebug
        check "debug APK produced" \
            bash -c 'compgen -G "androidApp/build/outputs/apk/debug/*.apk" >/dev/null'
    fi

    if [[ "$LEVEL" == "full" ]]; then
        section "Full verification (what quality.yml runs)"
        check "./gradlew check" ./gradlew --no-daemon --console=plain check
        # m8 chains m1, m4, m5, m6 and m7; the chrome-morph gate is separate.
        for gate in tool/m8_gate.sh tool/sp_chrome_morph_gate.sh; do
            if [[ -f "$gate" ]]; then
                check "bash $gate" bash "$gate"
            else
                warn "$gate not found: skipped"
            fi
        done
    fi

    if [[ "$EMULATOR_RUN" == 1 ]]; then
        section "Emulator (boot, install, launch)"
        if [[ -r /dev/kvm && -w /dev/kvm ]]; then
            check "tool/run_android.sh boots the emulator and starts the app" \
                bash tool/run_android.sh --no-scrcpy --shutdown
        else
            bad "emulator run" "--emulator needs a usable /dev/kvm in the container"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
summary_level="$LEVEL"
[[ "$EMULATOR_RUN" == 1 ]] && summary_level="$LEVEL + emulator"
printf '\n%sSummary (%s level):%s %d passed, %d warnings, %d failed\n' \
    "$C_HEAD" "$summary_level" "$C_OFF" "$PASS" "$WARN" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then
    printf '%sFailed:%s %s\n' "$C_FAIL" "$C_OFF" "${FAILED_CHECKS[*]}"
    exit 1
fi
echo "The development environment is healthy."
exit 0
