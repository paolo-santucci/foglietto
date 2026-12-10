#!/usr/bin/env bash
# .devcontainer/bootstrap.sh — per-user, per-checkout set-up for the Foglietto
# dev container. Installed in the image as `foglietto-bootstrap`; the Dev
# Container runs it once after creation (postCreateCommand).
#
# The image carries every tool and SDK. This script covers what an image must
# not or cannot carry:
#
#   1. git safe.directory for the bind-mounted checkout (it is owned by the
#      host user, so git refuses it until it is marked safe)
#   2. git identity (user.name / user.email) — personal data
#   3. GitHub CLI authentication — a personal secret
#   4. local.properties pointing at the container's Android SDK — gitignored,
#      per-checkout; a copy from the host would point at a host path
#   5. Gradle project dependencies (plugins + Maven artifacts) — change with
#      every edit to the version catalog, so they are warmed per checkout into
#      the Gradle cache volume rather than baked into the image
#   6. optional: Android emulator + system image (~2 GB, needs /dev/kvm), only
#      with --with-emulator
#   7. a final smoke test (foglietto-smoke-test)
#
# Release signing material (upload keystore, Play service account) is NEVER
# set up here or stored in the image: it only exists as CI secrets. See
# DEVCONTAINER.md, "What the bootstrap does not do".
#
# Idempotent: every step checks before it changes anything, so it is safe to
# run again at any time.

set -uo pipefail

INTERACTIVE="auto"
WITH_EMULATOR=0
SKIP_GRADLE=0
SKIP_SMOKE=0
SMOKE_LEVEL=""
REPO_DIR=""

# Defaults that match tool/run_android.sh.
EMULATOR_IMAGE="system-images;android-30;google_apis;x86_64"
# Runtime libraries of the emulator binary on Ubuntu 24.04 (headless included).
EMULATOR_APT_PACKAGES=(
    libasound2t64 libdrm2 libegl1 libgbm1 libgl1 libnss3 libpulse0
    libx11-xcb1 libxcomposite1 libxcursor1 libxdamage1 libxi6 libxkbfile1
    libxrandr2 libxtst6
)

usage() {
    cat <<EOF
Usage: foglietto-bootstrap [options]

  --non-interactive    never prompt (what postCreateCommand uses); steps that
                       need input are reported instead
  --interactive        prompt even when stdin does not look like a terminal
  --with-emulator      also install the Android emulator and
                       $EMULATOR_IMAGE
                       (the image tool/run_android.sh boots by default)
  --skip-gradle        do not warm the Gradle dependency cache
  --skip-smoke-test    do not run foglietto-smoke-test at the end
  --smoke-level LEVEL  image | project | full  (default: image)
  --repo DIR           the checkout (default: git top level of the current
                       directory, then /workspaces/foglietto)
  -h, --help           show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --non-interactive) INTERACTIVE=0 ;;
        --interactive)     INTERACTIVE=1 ;;
        --with-emulator)   WITH_EMULATOR=1 ;;
        --skip-gradle)     SKIP_GRADLE=1 ;;
        --skip-smoke-test) SKIP_SMOKE=1 ;;
        --smoke-level)     [[ $# -ge 2 ]] || { echo "--smoke-level needs a value" >&2; exit 2; }
                           SMOKE_LEVEL="$2"; shift ;;
        --smoke-level=*)   SMOKE_LEVEL="${1#*=}" ;;
        --repo)            [[ $# -ge 2 ]] || { echo "--repo needs a directory" >&2; exit 2; }
                           REPO_DIR="$2"; shift ;;
        --repo=*)          REPO_DIR="${1#*=}" ;;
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
PROFILE=/etc/profile.d/10-foglietto-devcontainer.sh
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

# ---------------------------------------------------------------------------
# 0. Where are we?
# ---------------------------------------------------------------------------
step "Environment"
if [[ -f /.dockerenv || -f /run/.containerenv ]]; then
    info "running inside a container ($(id -un), uid $(id -u))"
else
    info "not inside a container — the script still works, but it is meant for the dev container"
fi

if [[ -z "$REPO_DIR" ]]; then
    REPO_DIR=$(git rev-parse --show-toplevel 2>/dev/null || true)
    # git refuses an unsafe directory, so fall back to the path itself.
    if [[ -z "$REPO_DIR" && -x ./gradlew ]]; then REPO_DIR=$(pwd); fi
    if [[ -z "$REPO_DIR" && -x /workspaces/foglietto/gradlew ]]; then REPO_DIR=/workspaces/foglietto; fi
fi
if [[ -n "$REPO_DIR" && -x "$REPO_DIR/gradlew" ]]; then
    REPO_DIR=$(cd "$REPO_DIR" && pwd -P)
    info "checkout: $REPO_DIR"
else
    info "no Foglietto checkout found — the per-checkout steps are skipped"
    REPO_DIR=""
fi

# ---------------------------------------------------------------------------
# 1. git safe.directory
# ---------------------------------------------------------------------------
step "git: safe.directory"
if [[ -n "$REPO_DIR" ]]; then
    if git config --global --get-all safe.directory 2>/dev/null | grep -qxF -- "$REPO_DIR"; then
        info "already marked safe: $REPO_DIR"
    else
        git config --global --add safe.directory "$REPO_DIR"
        info "marked safe: $REPO_DIR"
    fi
else
    info "skipped (no checkout)"
fi

# ---------------------------------------------------------------------------
# 2. git identity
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
# 3. GitHub CLI
# ---------------------------------------------------------------------------
step "GitHub CLI"
if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
    info "using the token from GH_TOKEN/GITHUB_TOKEN"
elif gh auth status >/dev/null 2>&1; then
    info "already authenticated: $(gh auth status 2>&1 | grep -m1 -oE 'account [^ ]+' || echo ok)"
elif [[ "$INTERACTIVE" == 1 ]]; then
    info "starting 'gh auth login' (choose GitHub.com, HTTPS, login with a web browser)"
    if gh auth login --hostname github.com --git-protocol https </dev/tty; then
        gh auth setup-git && info "gh is now git's credential helper for github.com"
    else
        todo "GitHub CLI not authenticated: run 'gh auth login'"
    fi
else
    todo "authenticate the GitHub CLI: gh auth login && gh auth setup-git"
fi

# ---------------------------------------------------------------------------
# 4. local.properties
# ---------------------------------------------------------------------------
step "Android: local.properties"
if [[ -n "$REPO_DIR" ]]; then
    lp="$REPO_DIR/local.properties"
    if [[ ! -f "$lp" ]]; then
        printf '%s\n' \
            '# Written by foglietto-bootstrap for the dev container. Not committed (.gitignore).' \
            "sdk.dir=$ANDROID_HOME" > "$lp"
        info "created local.properties (sdk.dir=$ANDROID_HOME)"
    else
        current=$(sed -n 's/^sdk\.dir=//p' "$lp" | tail -n 1)
        if [[ -z "$current" || "$current" == "$ANDROID_HOME" ]]; then
            info "local.properties already consistent"
        else
            # A host-side file (e.g. from Android Studio on macOS) is shared through
            # the bind mount; keep it and tell the user instead of rewriting it.
            todo "local.properties points sdk.dir at '$current' (a host path?). Inside the container it must be $ANDROID_HOME — move the host file aside or remove the sdk.dir line"
        fi
    fi
else
    info "skipped (no checkout)"
fi

# ---------------------------------------------------------------------------
# 5. Gradle dependency cache
# ---------------------------------------------------------------------------
step "Gradle: warm the dependency cache"
if [[ -n "$REPO_DIR" && "$SKIP_GRADLE" == 0 ]]; then
    # Configuring every project resolves the plugins (AGP, Kotlin) and the
    # dependency graph declared in gradle/libs.versions.toml.
    if (cd "$REPO_DIR" && ./gradlew --no-daemon --console=plain --quiet help \
            :shared:dependencies :androidApp:dependencies >/dev/null); then
        info "plugins and dependencies are cached in ${GRADLE_USER_HOME:-$HOME/.gradle}"
    else
        error "Gradle could not resolve the build (network? proxy?). Re-run: foglietto-bootstrap --skip-smoke-test"
    fi
else
    info "skipped"
fi

# ---------------------------------------------------------------------------
# 6. Optional: emulator
# ---------------------------------------------------------------------------
step "Android emulator (optional)"
if [[ "$WITH_EMULATOR" == 1 ]]; then
    # Shared libraries the emulator binary links against even when it runs
    # headless (-no-window). They are not in the image because most work never
    # starts an emulator. Skipped when already present or when sudo is missing.
    if ! dpkg -s "${EMULATOR_APT_PACKAGES[@]}" >/dev/null 2>&1; then
        if sudo -n true >/dev/null 2>&1; then
            info "installing the emulator's system libraries (apt)"
            if ! { sudo apt-get update -qq \
                    && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${EMULATOR_APT_PACKAGES[@]}"; } >/dev/null 2>&1; then
                error "apt-get could not install: ${EMULATOR_APT_PACKAGES[*]}"
            fi
        else
            todo "install the emulator's libraries as root: apt-get install ${EMULATOR_APT_PACKAGES[*]}"
        fi
    fi

    # The SDK belongs to the image's user (vscode, uid 1000). Another user
    # (distrobox, toolbox, exec --user) cannot write to it: then sdkmanager runs
    # as the owner through sudo, which avoids a chown -R of the whole SDK layer.
    sdk_owner=$(stat -c '%U' "$ANDROID_HOME" 2>/dev/null || echo vscode)
    sdkm=("$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager")
    if [[ ! -w "$ANDROID_HOME" ]]; then
        if sudo -n -u "$sdk_owner" true >/dev/null 2>&1; then
            info "$ANDROID_HOME belongs to $sdk_owner: running sdkmanager as $sdk_owner"
            sdkm=(sudo -n -u "$sdk_owner" -H env "JAVA_HOME=$JAVA_HOME" "ANDROID_HOME=$ANDROID_HOME" "${sdkm[@]}")
        else
            sdkm=()
            todo "$ANDROID_HOME belongs to $sdk_owner and $(id -un) cannot write to it or use sudo. Install the emulator as $sdk_owner (e.g. docker/podman exec --user $sdk_owner CONTAINER foglietto-bootstrap --with-emulator), or work as $sdk_owner"
        fi
    fi

    if [[ ${#sdkm[@]} -gt 0 ]]; then
        # Fed through process substitution, not `yes | sdkmanager`: under
        # pipefail the pipeline fails whenever sdkmanager exits without draining
        # `yes` (SIGPIPE), e.g. when the licences are already accepted.
        if sdk_out=$("${sdkm[@]}" --install "emulator" "$EMULATOR_IMAGE" < <(yes) 2>&1); then
            info "installed: emulator, $EMULATOR_IMAGE"
        else
            error "sdkmanager could not install the emulator packages; its output (deprecation notices removed):"
            # Google's notice that sdkmanager is superseded by `android sdk` is
            # informational and says nothing about this failure.
            printf '%s\n' "$sdk_out" | grep -v -i -E 'deprecated|Android CLI|android sdk|d\.android\.com|^\[=*' \
                | grep -v '^[[:space:]]*$' | tail -n 15 | sed 's/^/        | /'
        fi
    fi

    # /dev/kvm: the device must be passed in (--device=/dev/kvm) AND usable by
    # this user. Docker creates a container-local device node owned by the
    # host's kvm gid, which vscode is not in; making that node accessible
    # affects only this container. Under rootless Podman the node is the host's
    # own and cannot be changed here: --group-add=keep-groups gives access.
    if [[ ! -e /dev/kvm ]]; then
        todo "/dev/kvm is not in the container. Recreate it with the 'Foglietto (with Android emulator)' configuration (.devcontainer/emulator/, or emulator-podman/ for Podman), or add --device=/dev/kvm to docker/podman run. Host side: KVM enabled and /dev/kvm present (Linux only). See DEVCONTAINER.md, 'Android emulator in the container'"
    else
        if [[ ! -r /dev/kvm || ! -w /dev/kvm ]] && sudo -n true >/dev/null 2>&1; then
            sudo chmod 0666 /dev/kvm 2>/dev/null \
                && info "made the container's /dev/kvm usable by $(id -un)"
        fi
        if [[ -r /dev/kvm && -w /dev/kvm ]]; then
            if accel=$("$ANDROID_HOME/emulator/emulator" -accel-check 2>&1); then
                info "KVM acceleration works: $(grep -m1 -i 'kvm' <<<"$accel" || echo ok)"
                info "start the app on an emulator with: bash tool/run_android.sh"
            else
                error "/dev/kvm is present but 'emulator -accel-check' failed:"
                printf '%s\n' "$accel" | tail -n 5 | sed 's/^/        | /'
            fi
        else
            todo "/dev/kvm is present but $(id -un) cannot open it ($(stat -c '%U:%G %a' /dev/kvm)). Rootless Podman: add --group-add=keep-groups (needs the crun runtime) and make sure your host user is in the kvm group, or check 'ls -l /dev/kvm' on the host (many distributions make it 0666). See DEVCONTAINER.md, 'Android emulator in the container'"
        fi
    fi
else
    info "skipped (use --with-emulator; most work needs only ./gradlew)"
fi

# ---------------------------------------------------------------------------
# 7. Smoke test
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
