# shellcheck shell=sh
# .devcontainer/profile.sh — installed as /etc/profile.d/10-foglietto-devcontainer.sh
# and sourced from /etc/bash.bashrc.
#
# The image sets these variables with Dockerfile ENV, but not every way of
# entering a container keeps that environment: `su -`, `sudo -i`, distrobox,
# toolbox, SSH and some `exec` wrappers start from a clean or host environment.
# This file gives every shell the same defaults. A value that is already set
# (by ENV, by the user, by VS Code) is never overridden.
#
# POSIX sh: /etc/profile is read by sh and dash as well as bash.

# UTF-8 is required: the structural gates scan UTF-8 sources. Only LANG is
# defaulted, so an LC_* value the user chose still wins.
export LANG="${LANG:-C.UTF-8}"

export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-17}"
export JAVA_HOME_17="${JAVA_HOME_17:-/usr/lib/jvm/java-17}"
export JAVA_HOME_21="${JAVA_HOME_21:-/usr/lib/jvm/java-21}"
export ANDROID_HOME="${ANDROID_HOME:-/opt/android-sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"

case ":${PATH}:" in
    *":${ANDROID_HOME}/platform-tools:"*) ;;
    *) PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}" ;;
esac
export PATH

# GRADLE_USER_HOME is deliberately not defaulted here: Gradle's own default
# (~/.gradle) is right for any user. The image's ENV value
# (/home/vscode/.gradle) is only writable by vscode, so another user who
# inherited it falls back to that default instead of failing on every build.
if [ "${GRADLE_USER_HOME:-}" = "/home/vscode/.gradle" ] && [ ! -w /home/vscode/.gradle ]; then
    unset GRADLE_USER_HOME
fi

# Marker so the helper scripts can tell that these defaults are loaded.
export FOGLIETTO_DEVCONTAINER_PROFILE=1
