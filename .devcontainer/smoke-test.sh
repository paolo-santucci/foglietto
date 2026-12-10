#!/usr/bin/env bash
# The *_works helpers below are called indirectly through check(); shellcheck
# cannot see that and reports them as unreachable.
# shellcheck disable=SC2317
#
# .devcontainer/smoke-test.sh — health checks for the Foglietto dev container.
#
# Installed in the image as `foglietto-smoke-test`. Three levels, each one
# including the previous:
#
#   (default)   image checks: user, locale, required tools (exercised, not just
#               found on PATH), both JDKs, the Android SDK packages, the cached
#               Gradle distribution. No repository, no network.
#   --project   also checks the checkout in the current directory (or --repo
#               DIR): git can read it, local.properties, the Gradle wrapper
#               runs on JDK 17, then builds the debug APK and runs the shared
#               JVM tests. Needs network the first time (Maven dependencies).
#   --full      also runs `./gradlew check` and the structural gates, i.e. what
#               quality.yml runs in CI.
#
# Exit status: 0 when every check passed (warnings allowed), 1 otherwise.
# Every failing check prints what is wrong; the run does not stop at the first
# failure, so one invocation reports everything that needs fixing.

set -uo pipefail

LEVEL="image"
REPO_DIR=""

usage() {
    cat <<'EOF'
Usage: foglietto-smoke-test [--project | --full] [--repo DIR]

  (no flag)    check the image only (tools, JDKs, Android SDK, Gradle cache)
  --project    also check the repository and build it (assembleDebug + jvmTest)
  --full       also run ./gradlew check and the tool/*_gate.sh structural gates
  --repo DIR   repository to check (default: the git top level of the current
               directory)
  -h, --help   show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --project) LEVEL="project" ;;
        --full)    LEVEL="full" ;;
        --repo)    [[ $# -ge 2 ]] || { echo "--repo needs a directory" >&2; exit 2; }
                   REPO_DIR="$2"; shift ;;
        --repo=*)  REPO_DIR="${1#*=}" ;;
        -h|--help) usage; exit 0 ;;
        *)         echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

# ---------------------------------------------------------------------------
# Environment defaults. The image sets these with ENV, but `su -`, distrobox,
# toolbox, SSH and similar entry points can drop them. Record which ones the
# calling shell lacked (reported below), then load the image's defaults so the
# rest of the checks test the installation rather than the entry point.
# ---------------------------------------------------------------------------
MISSING_ENV=()
for v in JAVA_HOME JAVA_HOME_17 JAVA_HOME_21 ANDROID_HOME ANDROID_SDK_ROOT; do
    [[ -n "${!v:-}" ]] || MISSING_ENV+=("$v")
done
PROFILE=/etc/profile.d/10-foglietto-devcontainer.sh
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
    bad "non-root user" "running as root — the image's user is 'vscode'; do not start the container with --user root"
fi

if [[ -n "${HOME:-}" && -d "$HOME" && -w "$HOME" ]]; then
    ok "HOME ($HOME) exists and is writable"
else
    bad "writable HOME" "HOME '${HOME:-<unset>}' is missing or not writable"
fi

if sudo -n true >/dev/null 2>&1; then
    ok "passwordless sudo available"
else
    warn "passwordless sudo is not available (fine with rootless setups, but apt-get will not work)"
fi

if [[ ${#MISSING_ENV[@]} -eq 0 ]]; then
    ok "image environment variables present in this shell"
elif [[ -r /etc/profile.d/10-foglietto-devcontainer.sh ]]; then
    warn "this shell lacked ${MISSING_ENV[*]} (entered without the image's ENV: su -, distrobox, toolbox, exec as another user?). Defaults loaded for this run; open a login shell (bash -l) or 'source /etc/profile.d/10-foglietto-devcontainer.sh' to get them in your shell"
else
    bad "image environment" "this shell lacks ${MISSING_ENV[*]} and the image has no /etc/profile.d/10-foglietto-devcontainer.sh — pull a newer image"
fi

charmap=$(locale charmap 2>/dev/null || true)
if [[ "$charmap" == "UTF-8" ]]; then
    ok "locale charmap is UTF-8 (LANG=${LANG:-unset})"
else
    bad "UTF-8 locale" "locale charmap is '$charmap', expected UTF-8 (the gates scan UTF-8 sources)"
fi

# ---------------------------------------------------------------------------
# 2. Required command-line tools — each one is exercised, not only located.
# ---------------------------------------------------------------------------
section "Command-line tools"

for tool in git gh git-filter-repo vim rg curl unzip zip jq shellcheck python3 bash; do
    if command -v "$tool" >/dev/null 2>&1; then
        ok "$tool on PATH: $(tool_version "$tool")"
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
    warn "gh is not authenticated — run 'foglietto-bootstrap' (or 'gh auth login') when you need GitHub"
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
        warn "JAVA_HOME is JDK $major, not 17 — CI runs Gradle on 17; fine if you switched on purpose"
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
# 4. Android SDK
# ---------------------------------------------------------------------------
section "Android SDK"

ANDROID_PLATFORM="android-36"
ANDROID_BUILD_TOOLS="36.0.0"

if [[ -n "${ANDROID_HOME:-}" && -d "$ANDROID_HOME" ]]; then
    ok "ANDROID_HOME exists ($ANDROID_HOME)"
    if [[ "${ANDROID_SDK_ROOT:-}" == "$ANDROID_HOME" ]]; then
        ok "ANDROID_SDK_ROOT matches ANDROID_HOME"
    else
        warn "ANDROID_SDK_ROOT ('${ANDROID_SDK_ROOT:-<unset>}') differs from ANDROID_HOME"
    fi
    if [[ -w "$ANDROID_HOME" ]]; then
        ok "ANDROID_HOME is writable (sdkmanager can add packages)"
    else
        warn "ANDROID_HOME is not writable by $(id -un): 'foglietto-bootstrap --with-emulator' will fail"
    fi
else
    bad "ANDROID_HOME" "ANDROID_HOME '${ANDROID_HOME:-<unset>}' does not exist"
fi

if command -v sdkmanager >/dev/null 2>&1; then
    # First column of `sdkmanager --list_installed` is the package path.
    installed=$(sdkmanager --list_installed 2>/dev/null | awk -F'|' 'NF > 1 { gsub(/[[:space:]]/, "", $1); print $1 }')
    for pkg in "platform-tools" "platforms;$ANDROID_PLATFORM" "build-tools;$ANDROID_BUILD_TOOLS"; do
        if grep -qxF -- "$pkg" <<<"$installed"; then
            ok "SDK package installed: $pkg"
        else
            bad "SDK $pkg" "SDK package missing: $pkg (sdkmanager \"$pkg\")"
        fi
    done
else
    bad "sdkmanager" "sdkmanager not on PATH (expected \$ANDROID_HOME/cmdline-tools/latest/bin)"
fi

if [[ -f "${ANDROID_HOME:-/nonexistent}/licenses/android-sdk-license" ]]; then
    ok "Android SDK licence accepted"
else
    bad "SDK licences" "no accepted Android SDK licence (yes | sdkmanager --licenses)"
fi

check "adb runs" adb version
BT="${ANDROID_HOME:-/nonexistent}/build-tools/$ANDROID_BUILD_TOOLS"
check "aapt2 runs (build-tools $ANDROID_BUILD_TOOLS)" "$BT/aapt2" version
check "d8 runs (build-tools $ANDROID_BUILD_TOOLS)" "$BT/d8" --version
check "android.jar present for $ANDROID_PLATFORM" test -s "${ANDROID_HOME:-/nonexistent}/platforms/$ANDROID_PLATFORM/android.jar"

# ---------------------------------------------------------------------------
# 5. Gradle
# ---------------------------------------------------------------------------
section "Gradle"

GUH="${GRADLE_USER_HOME:-$HOME/.gradle}"
if [[ -d "$GUH" && -w "$GUH" ]]; then
    ok "GRADLE_USER_HOME is writable ($GUH)"
elif [[ ! -e "$GUH" && -w "$(dirname "$GUH")" ]]; then
    ok "GRADLE_USER_HOME ($GUH) does not exist yet; Gradle will create it"
else
    bad "GRADLE_USER_HOME" "GRADLE_USER_HOME '$GUH' is missing or not writable (a volume mounted with the wrong owner?)"
fi

if compgen -G "$GUH/wrapper/dists/gradle-9.1.0-*/*/gradle-9.1.0/bin/gradle" >/dev/null; then
    ok "Gradle 9.1.0 distribution is cached (no download on first build)"
else
    warn "Gradle 9.1.0 distribution not cached in $GUH — the first ./gradlew will download it"
fi

if grep -qs 'org.gradle.java.installations.fromEnv=.*JAVA_HOME_17' "$GUH/gradle.properties"; then
    ok "Gradle toolchain detection sees JAVA_HOME_17/JAVA_HOME_21"
elif [[ -x /usr/lib/jvm/java-17/bin/javac && -x /usr/lib/jvm/java-21/bin/javac ]]; then
    ok "Gradle toolchains: both JDKs are in /usr/lib/jvm, which Gradle auto-detects"
else
    warn "Gradle may not find the JDK 17 toolchain (no fromEnv entry in $GUH/gradle.properties, no /usr/lib/jvm/java-17)"
fi

# ---------------------------------------------------------------------------
# 6. Repository (--project / --full)
# ---------------------------------------------------------------------------
if [[ "$LEVEL" != "image" ]]; then
    section "Repository"

    if [[ -z "$REPO_DIR" ]]; then
        REPO_DIR=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
    fi

    if [[ ! -x "$REPO_DIR/gradlew" || ! -f "$REPO_DIR/settings.gradle.kts" ]]; then
        bad "repository" "'$REPO_DIR' is not a Foglietto checkout (no executable gradlew / settings.gradle.kts)"
    else
        ok "Foglietto checkout found at $REPO_DIR"
        cd "$REPO_DIR" || exit 1

        if git status --porcelain >/dev/null 2>&1; then
            ok "git can read the checkout (safe.directory is fine)"
        else
            bad "git safe.directory" "git refuses the checkout: run 'git config --global --add safe.directory $REPO_DIR' (foglietto-bootstrap does this)"
        fi

        if [[ -w "$REPO_DIR" ]]; then
            ok "checkout is writable by $(id -un)"
        else
            bad "writable checkout" "$REPO_DIR is not writable by $(id -un) — with rootless Podman use --userns=keep-id (see DEVCONTAINER.md)"
        fi

        if [[ -f local.properties ]]; then
            sdk_dir=$(sed -n 's/^sdk\.dir=//p' local.properties | tail -n 1)
            if [[ -z "$sdk_dir" || "$sdk_dir" == "${ANDROID_HOME:-}" ]]; then
                ok "local.properties is consistent with ANDROID_HOME"
            else
                bad "local.properties" "local.properties sets sdk.dir=$sdk_dir but the container SDK is $ANDROID_HOME (a host file leaked in? run foglietto-bootstrap)"
            fi
        else
            ok "no local.properties (Gradle uses ANDROID_HOME)"
        fi

        if [[ "$(git ls-files -- local.properties)" == "" ]]; then
            ok "local.properties is not tracked"
        else
            bad "local.properties tracked" "local.properties is tracked by git — it must stay local"
        fi

        gv=$(./gradlew --no-daemon --version 2>&1)
        if grep -q '^Gradle 9\.1\.0' <<<"$gv" && grep -Eq '^Daemon JVM:.*17|^Launcher JVM:[[:space:]]+17' <<<"$gv"; then
            ok "Gradle wrapper runs: Gradle 9.1.0 on JDK 17"
        elif grep -q '^Gradle 9\.1\.0' <<<"$gv"; then
            warn "Gradle 9.1.0 runs, but not on JDK 17: $(grep -E 'JVM:' <<<"$gv" | head -n 1)"
        else
            bad "gradle wrapper" "./gradlew --version failed"
            printf '%s\n' "$gv" | tail -n 15 | sed 's/^/        | /'
        fi

        section "Build (needs network on the first run)"
        check "./gradlew :shared:jvmTest :androidApp:assembleDebug" \
            ./gradlew --no-daemon --console=plain :shared:jvmTest :androidApp:assembleDebug
        check "debug APK produced" \
            bash -c 'compgen -G "androidApp/build/outputs/apk/debug/*.apk" >/dev/null'

        if [[ "$LEVEL" == "full" ]]; then
            section "Full verification (what quality.yml runs)"
            check "./gradlew check" ./gradlew --no-daemon --console=plain check
            # m8 chains m1, m4, m5, m6 and m7; the chrome-morph gate is separate.
            for gate in tool/m8_gate.sh tool/sp_chrome_morph_gate.sh; do
                if [[ -f "$gate" ]]; then
                    check "bash $gate" bash "$gate"
                else
                    warn "$gate not found — skipped"
                fi
            done
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf '\n%sSummary (%s level):%s %d passed, %d warnings, %d failed\n' \
    "$C_HEAD" "$LEVEL" "$C_OFF" "$PASS" "$WARN" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then
    printf '%sFailed:%s %s\n' "$C_FAIL" "$C_OFF" "${FAILED_CHECKS[*]}"
    exit 1
fi
echo "The development environment is healthy."
exit 0
