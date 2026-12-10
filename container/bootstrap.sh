#!/usr/bin/env bash
# container/bootstrap.sh — per-user, per-checkout set-up for the Foglietto
# development container. Installed in the image as `foglietto-bootstrap`.
#
# The image carries every package that may be redistributed. This script
# covers what an image must not or cannot carry, because it is personal,
# needs your consent, or belongs to one checkout:
#
#   1. git identity (user.name / user.email)       personal data
#   2. GitHub CLI login                             a personal secret
#   3. the checkout: found, or cloned with --clone
#   4. git safe.directory, only when git refuses a checkout owned by another uid
#   5. the Android SDK, installed into ~/Android/Sdk after you accept its
#      licences (they forbid shipping it in an image); with --with-emulator
#      also the emulator and the system image tool/run_android.sh boots
#   6. local.properties pointing at that SDK (gitignored)
#   7. the Gradle distribution, copied from the image's seed into ~/.gradle,
#      and the project's dependencies, warmed per checkout
#   8. a report on what the emulator needs from the host: /dev/kvm, a GPU
#      render node, a Wayland display for scrcpy
#   9. a final smoke test (foglietto-smoke-test)
#
# Release signing material (upload keystore, Play service account) is NEVER
# set up here or stored in the image: it exists only as CI secrets.
#
# Idempotent: every step checks before it changes anything, so it is safe to
# run again at any time. It never needs root.

set -uo pipefail

INTERACTIVE="auto"
SKIP_GRADLE=0
SKIP_SDK=0
WITH_EMULATOR=0
ACCEPT_LICENSES=0
SKIP_SMOKE=0
SMOKE_LEVEL=""
REPO_DIR=""
CLONE_DIR=""
REPO_URL="${FOGLIETTO_REPO_URL:-https://github.com/paolo-santucci/foglietto.git}"
GRADLE_SEED=/opt/gradle-seed

# Android SDK pins: keep in step with quality.yml / android-release.yml.
ANDROID_CMDLINE_TOOLS_VERSION="${ANDROID_CMDLINE_TOOLS_VERSION:-15859902}"
# Optional: the published SHA-256 of the command-line tools zip.
ANDROID_CMDLINE_TOOLS_SHA256="${ANDROID_CMDLINE_TOOLS_SHA256:-}"
ANDROID_PACKAGES=("platform-tools" "platforms;android-36" "build-tools;36.0.0")
# The default system image of tool/run_android.sh.
EMULATOR_IMAGE="${FOGLIETTO_EMULATOR_IMAGE:-system-images;android-30;google_apis;x86_64}"

usage() {
    cat <<EOF
Usage: foglietto-bootstrap [options]

  --non-interactive    never prompt; steps that need input are reported instead
  --interactive        prompt even when stdin does not look like a terminal
  --repo DIR           the checkout (default: git top level of the current
                       directory, then /workspace, then ~/foglietto)
  --clone[=DIR]        clone the repository into DIR (default ~/foglietto)
                       when no checkout is found
  --accept-android-licenses
                       accept the Android SDK licences without showing them.
                       Use it only if you have read and agree to them:
                       https://developer.android.com/studio/terms
  --with-emulator      also install the emulator and its system image
                       (about 2 GB; the emulator needs /dev/kvm)
  --skip-android-sdk   do not install or update the Android SDK
  --skip-gradle        do not warm the Gradle dependency cache
  --skip-smoke-test    do not run foglietto-smoke-test at the end
  --smoke-level LEVEL  image | project | full  (default: image)
  -h, --help           show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --non-interactive) INTERACTIVE=0 ;;
        --interactive)     INTERACTIVE=1 ;;
        --skip-gradle)     SKIP_GRADLE=1 ;;
        --skip-android-sdk) SKIP_SDK=1 ;;
        --with-emulator)   WITH_EMULATOR=1 ;;
        --accept-android-licenses) ACCEPT_LICENSES=1 ;;
        --skip-smoke-test) SKIP_SMOKE=1 ;;
        --smoke-level)     [[ $# -ge 2 ]] || { echo "--smoke-level needs a value" >&2; exit 2; }
                           SMOKE_LEVEL="$2"; shift ;;
        --smoke-level=*)   SMOKE_LEVEL="${1#*=}" ;;
        --repo)            [[ $# -ge 2 ]] || { echo "--repo needs a directory" >&2; exit 2; }
                           REPO_DIR="$2"; shift ;;
        --repo=*)          REPO_DIR="${1#*=}" ;;
        --clone)           CLONE_DIR="$HOME/foglietto" ;;
        --clone=*)         CLONE_DIR="${1#*=}" ;;
        -h|--help)         usage; exit 0 ;;
        *)                 echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

case "$SMOKE_LEVEL" in
    ""|image)  SMOKE_FLAG="" ;;
    project)   SMOKE_FLAG="--project" ;;
    full)      SMOKE_FLAG="--full" ;;
    *)         echo "--smoke-level must be image, project or full" >&2; exit 2 ;;
esac

if [[ "$INTERACTIVE" == "auto" ]]; then
    if [[ -t 0 && -t 1 ]]; then INTERACTIVE=1; else INTERACTIVE=0; fi
fi

# Same environment defaults as login shells get (see profile.sh): the
# container may have been entered without the image's ENV.
PROFILE=/etc/profile.d/10-foglietto.sh
[[ -r "$PROFILE" ]] || PROFILE="$(dirname "$(readlink -f "$0")")/profile.sh"
# shellcheck source-path=SCRIPTDIR source=profile.sh
[[ -r "$PROFILE" ]] && . "$PROFILE"

step()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info()  { printf '    %s\n' "$*"; }
todo()  { TODOS+=("$*"); printf '    \033[33mTODO\033[0m %s\n' "$*"; }
error() { ERRORS+=("$*"); printf '    \033[31mERROR\033[0m %s\n' "$*" >&2; }
TODOS=()
ERRORS=()

ask() { # ask <prompt> <var>: read a line from the terminal
    local _reply
    read -r -p "    $1" _reply </dev/tty || return 1
    printf -v "$2" '%s' "$_reply"
}

is_checkout() { [[ -n "$1" && -x "$1/gradlew" && -f "$1/settings.gradle.kts" ]]; }

# ---------------------------------------------------------------------------
# 0. Where are we?
# ---------------------------------------------------------------------------
step "Environment"
if [[ -f /run/.containerenv || -f /.dockerenv ]]; then
    info "running inside a container ($(id -un), uid $(id -u), HOME=$HOME)"
else
    info "not inside a container: the script still works, but it is meant for the Foglietto image"
fi
if [[ "$(id -u)" -eq 0 ]]; then
    error "running as root: run the bootstrap as the development user"
fi

# ---------------------------------------------------------------------------
# 1. git identity
# ---------------------------------------------------------------------------
step "git: identity"
name=$(git config --global user.name 2>/dev/null || true)
email=$(git config --global user.email 2>/dev/null || true)
if [[ -n "$name" && -n "$email" ]]; then
    info "user.name / user.email already set ($name)"
elif [[ "$INTERACTIVE" == 1 ]]; then
    [[ -n "$name" ]]  || { ask "git user.name: " name  && [[ -n "$name" ]]  && git config --global user.name "$name"; }
    [[ -n "$email" ]] || { ask "git user.email: " email && [[ -n "$email" ]] && git config --global user.email "$email"; }
    if [[ -n "$(git config --global user.name)" && -n "$(git config --global user.email)" ]]; then
        info "git identity saved"
    else
        todo "git identity incomplete: git config --global user.name '...' ; git config --global user.email '...'"
    fi
else
    todo "set your git identity: git config --global user.name '...' ; git config --global user.email '...'"
fi

# Sensible defaults that do not override anything the user configured.
git config --global --get init.defaultBranch >/dev/null 2>&1 || git config --global init.defaultBranch main
git config --global --get core.editor       >/dev/null 2>&1 || git config --global core.editor vim

# ---------------------------------------------------------------------------
# 2. GitHub CLI
# ---------------------------------------------------------------------------
step "GitHub CLI"
gh_ready=0
if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
    info "using the token from GH_TOKEN/GITHUB_TOKEN"
    gh_ready=1
elif gh auth status >/dev/null 2>&1; then
    info "already authenticated: $(gh auth status 2>&1 | grep -m1 -oE 'account [^ ]+' || echo ok)"
    gh_ready=1
elif [[ "$INTERACTIVE" == 1 ]]; then
    info "starting 'gh auth login' (choose GitHub.com, HTTPS, login with a web browser)"
    if gh auth login --hostname github.com --git-protocol https </dev/tty; then
        gh auth setup-git && info "gh is now git's credential helper for github.com"
        gh_ready=1
    else
        todo "GitHub CLI not authenticated: run 'gh auth login && gh auth setup-git'"
    fi
else
    todo "authenticate the GitHub CLI: gh auth login && gh auth setup-git"
fi

# ---------------------------------------------------------------------------
# 3. Checkout
# ---------------------------------------------------------------------------
step "Checkout"
if [[ -z "$REPO_DIR" ]]; then
    for candidate in \
        "$(git rev-parse --show-toplevel 2>/dev/null || true)" \
        "$(pwd)" \
        /workspace \
        "$HOME/foglietto"; do
        if is_checkout "$candidate"; then REPO_DIR="$candidate"; break; fi
    done
fi
if [[ -z "$REPO_DIR" && -n "$CLONE_DIR" ]]; then
    if [[ -e "$CLONE_DIR" ]] && ! is_checkout "$CLONE_DIR"; then
        error "$CLONE_DIR exists and is not a Foglietto checkout: choose another directory with --clone=DIR"
    elif is_checkout "$CLONE_DIR"; then
        REPO_DIR="$CLONE_DIR"
    else
        info "cloning $REPO_URL into $CLONE_DIR"
        if ((gh_ready)) && gh repo clone "$REPO_URL" "$CLONE_DIR" >/dev/null 2>&1; then
            REPO_DIR="$CLONE_DIR"
        elif git clone --quiet "$REPO_URL" "$CLONE_DIR"; then
            REPO_DIR="$CLONE_DIR"
        else
            error "could not clone $REPO_URL (network? authentication?)"
        fi
    fi
fi
if is_checkout "$REPO_DIR"; then
    REPO_DIR=$(cd "$REPO_DIR" && pwd -P)
    info "checkout: $REPO_DIR"
else
    REPO_DIR=""
    todo "no Foglietto checkout found: run 'foglietto-bootstrap --clone' (clones into ~/foglietto) or pass --repo DIR"
fi

# ---------------------------------------------------------------------------
# 4. git safe.directory (only for a checkout owned by another uid)
# ---------------------------------------------------------------------------
step "git: safe.directory"
if [[ -n "$REPO_DIR" ]]; then
    if git -C "$REPO_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        info "git can read the checkout"
    else
        git config --global --add safe.directory "$REPO_DIR"
        info "marked safe: $REPO_DIR (it belongs to $(stat -c '%U' "$REPO_DIR"))"
    fi
else
    info "skipped (no checkout)"
fi

# ---------------------------------------------------------------------------
# 5. Android SDK, in the user's home
# ---------------------------------------------------------------------------
step "Android SDK ($ANDROID_HOME)"
SDKMANAGER="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"

install_cmdline_tools() {
    local tmp url
    url="https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip"
    tmp=$(mktemp -d) || return 1
    info "downloading the command-line tools (build $ANDROID_CMDLINE_TOOLS_VERSION)"
    if ! curl -fsSL --retry 3 -o "$tmp/tools.zip" "$url"; then
        rm -rf "$tmp"; return 1
    fi
    if [[ -n "$ANDROID_CMDLINE_TOOLS_SHA256" ]] \
        && ! sha256sum -c - <<<"$ANDROID_CMDLINE_TOOLS_SHA256  $tmp/tools.zip" >/dev/null; then
        error "checksum mismatch for $url"
        rm -rf "$tmp"; return 1
    fi
    unzip -q "$tmp/tools.zip" -d "$tmp" \
        && mkdir -p "$ANDROID_HOME/cmdline-tools" \
        && rm -rf "$ANDROID_HOME/cmdline-tools/latest" \
        && mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
    local rc=$?
    rm -rf "$tmp"
    return "$rc"
}

licences_accepted() { [[ -f "$ANDROID_HOME/licenses/android-sdk-license" ]]; }

if [[ "$SKIP_SDK" == 1 ]]; then
    info "skipped (--skip-android-sdk)"
elif ! mkdir -p "$ANDROID_HOME" 2>/dev/null || [[ ! -w "$ANDROID_HOME" ]]; then
    error "$ANDROID_HOME is not writable by $(id -un)"
else
    if [[ -x "$SDKMANAGER" ]]; then
        info "command-line tools present"
    elif ! install_cmdline_tools; then
        error "could not install the Android command-line tools (network?)"
    fi
    if [[ -x "$SDKMANAGER" ]]; then
        if licences_accepted; then
            info "licences already accepted"
        elif [[ "$ACCEPT_LICENSES" == 1 ]]; then
            yes 2>/dev/null | "$SDKMANAGER" --licenses >/dev/null 2>&1 || true
            info "licences accepted (--accept-android-licenses)"
        elif [[ "$INTERACTIVE" == 1 ]]; then
            info "read each licence and answer y to accept it"
            "$SDKMANAGER" --licenses </dev/tty || true
        fi
        if ! licences_accepted; then
            todo "accept the Android SDK licences: run 'foglietto-bootstrap' in a terminal, or add --accept-android-licenses once you have read them"
        else
            wanted=("${ANDROID_PACKAGES[@]}")
            [[ "$WITH_EMULATOR" == 1 ]] && wanted+=("emulator" "$EMULATOR_IMAGE")
            installed=$("$SDKMANAGER" --list_installed 2>/dev/null \
                | awk -F'|' 'NF > 1 { gsub(/[[:space:]]/, "", $1); print $1 }')
            missing=()
            for pkg in "${wanted[@]}"; do
                grep -qxF -- "$pkg" <<<"$installed" || missing+=("$pkg")
            done
            if [[ ${#missing[@]} -eq 0 ]]; then
                info "packages up to date: ${wanted[*]}"
            else
                info "installing: ${missing[*]}"
                if "$SDKMANAGER" --install "${missing[@]}" </dev/null >/dev/null; then
                    info "installed"
                else
                    error "sdkmanager could not install ${missing[*]} (network? a licence not accepted yet?)"
                fi
            fi
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 6. local.properties
# ---------------------------------------------------------------------------
step "Android: local.properties"
if [[ -n "$REPO_DIR" ]]; then
    lp="$REPO_DIR/local.properties"
    if [[ ! -f "$lp" ]]; then
        printf '%s\n' \
            '# Written by foglietto-bootstrap for the container. Not committed (.gitignore).' \
            "sdk.dir=$ANDROID_HOME" > "$lp"
        info "created local.properties (sdk.dir=$ANDROID_HOME)"
    else
        current=$(sed -n 's/^sdk\.dir=//p' "$lp" | tail -n 1)
        if [[ -z "$current" || "$current" == "$ANDROID_HOME" ]]; then
            info "local.properties already consistent"
        else
            # A host-side file (e.g. from Android Studio) is shared through a
            # bind mount; keep it and tell the user instead of rewriting it.
            todo "local.properties points sdk.dir at '$current' (a host path?). Inside the container it must be $ANDROID_HOME: move the host file aside or remove the sdk.dir line"
        fi
    fi
else
    info "skipped (no checkout)"
fi

# ---------------------------------------------------------------------------
# 7. Gradle: distribution from the image seed, then project dependencies
# ---------------------------------------------------------------------------
step "Gradle"
GUH="${GRADLE_USER_HOME:-$HOME/.gradle}"
if [[ -d "$GRADLE_SEED/wrapper/dists" ]]; then
    mkdir -p "$GUH/wrapper/dists"
    copied=0
    for dist in "$GRADLE_SEED"/wrapper/dists/*; do
        [[ -d "$dist" ]] || continue
        if [[ ! -e "$GUH/wrapper/dists/${dist##*/}" ]]; then
            cp -a "$dist" "$GUH/wrapper/dists/" && copied=1
        fi
    done
    if ((copied)); then
        info "Gradle distribution copied from the image into $GUH"
    else
        info "Gradle distribution already in $GUH"
    fi
else
    info "no Gradle seed in this image: the first ./gradlew downloads the distribution"
fi
if [[ -n "$REPO_DIR" && "$SKIP_GRADLE" == 0 && ! -x "$SDKMANAGER" ]]; then
    info "dependency warm-up skipped: the Android SDK is not installed yet"
elif [[ -n "$REPO_DIR" && "$SKIP_GRADLE" == 0 ]]; then
    # Configuring every project resolves the plugins (AGP, Kotlin) and the
    # dependency graph declared in gradle/libs.versions.toml.
    if (cd "$REPO_DIR" && ./gradlew --no-daemon --console=plain --quiet help \
            :shared:dependencies :androidApp:dependencies >/dev/null); then
        info "plugins and dependencies are cached in $GUH"
    else
        error "Gradle could not resolve the build (network? proxy?). Re-run: foglietto-bootstrap --skip-smoke-test"
    fi
else
    info "dependency warm-up skipped"
fi

# ---------------------------------------------------------------------------
# 8. Emulator: what it needs from the host
# ---------------------------------------------------------------------------
step "Android emulator"
if [[ ! -x "$ANDROID_HOME/emulator/emulator" ]]; then
    todo "the emulator is not installed: run 'foglietto-bootstrap --with-emulator' (needs /dev/kvm to be useful)"
elif [[ ! -e /dev/kvm ]]; then
    todo "/dev/kvm is not in the container: recreate it with --kvm (airtight-box) or --device /dev/kvm (podman). See CONTAINER.md, 'Android emulator'"
elif [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    todo "/dev/kvm is present but $(id -un) cannot open it ($(stat -c '%U:%G %a' /dev/kvm)). Rootless Podman: add --group-add keep-groups and check 'ls -l /dev/kvm' on the host"
elif accel=$("$ANDROID_HOME/emulator/emulator" -accel-check 2>&1); then
    info "KVM acceleration works: $(grep -m1 -i 'kvm' <<<"$accel" || echo ok)"
else
    error "/dev/kvm is present but 'emulator -accel-check' failed:"
    printf '%s\n' "$accel" | tail -n 5 | sed 's/^/        | /'
fi
if compgen -G '/dev/dri/renderD*' >/dev/null; then
    info "GPU render node present: tool/run_android.sh uses -gpu host"
else
    info "no GPU render node: the emulator uses software rendering (slower)"
fi
if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    info "Wayland display set: tool/run_android.sh mirrors the emulator with scrcpy"
else
    info "no Wayland display: the emulator runs headless (use adb, or a container with GUI access)"
fi

# ---------------------------------------------------------------------------
# 9. Smoke test
# ---------------------------------------------------------------------------
smoke_rc=0
if [[ "$SKIP_SMOKE" == 0 ]]; then
    step "Smoke test"
    smoke=$(command -v foglietto-smoke-test || echo "$(dirname "$(readlink -f "$0")")/smoke-test.sh")
    args=()
    [[ -n "$SMOKE_FLAG" ]] && args+=("$SMOKE_FLAG")
    [[ -n "$REPO_DIR" ]] && args+=(--repo "$REPO_DIR")
    bash "$smoke" "${args[@]}" || smoke_rc=$?
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
step "Bootstrap summary"
if [[ ${#TODOS[@]} -gt 0 ]]; then
    info "Still to do by hand:"
    for t in "${TODOS[@]}"; do info "  - $t"; done
fi
if [[ ${#ERRORS[@]} -gt 0 || "$smoke_rc" -ne 0 ]]; then
    for e in "${ERRORS[@]}"; do info "  ! $e"; done
    [[ "$smoke_rc" -ne 0 ]] && info "  ! the smoke test failed (see above)"
    exit 1
fi
info "Done. Run 'foglietto-bootstrap' again any time; it only changes what is missing."
exit 0
