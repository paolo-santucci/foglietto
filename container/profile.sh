# shellcheck shell=sh
# SPDX-License-Identifier: GPL-3.0-only
# container/profile.sh — installed as /etc/profile.d/10-foglietto.sh and
# sourced from /etc/bash.bashrc.
#
# The image sets these variables with ENV, but not every way of entering a
# container keeps that environment: `su -`, SSH, some terminal integrations
# and `exec` wrappers start from a clean or host environment. This file gives
# every shell the same defaults. A value that is already set is never
# overridden.
#
# POSIX sh: /etc/profile is read by sh and dash as well as bash.

# UTF-8 is required: the structural gates scan UTF-8 sources. Only LANG is
# defaulted, so an LC_* value the user chose still wins.
export LANG="${LANG:-C.UTF-8}"

export JAVA_HOME="${JAVA_HOME:-/usr/lib/jvm/java-17}"
export JAVA_HOME_17="${JAVA_HOME_17:-/usr/lib/jvm/java-17}"
export JAVA_HOME_21="${JAVA_HOME_21:-/usr/lib/jvm/java-21}"
# The Android SDK is not in the image (its licence forbids redistribution):
# foglietto-bootstrap installs it here, in the user's home, which survives
# image updates. Android Studio uses the same default path.
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"

case ":${PATH}:" in
    *":${ANDROID_HOME}/platform-tools:"*) ;;
    *) PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}" ;;
esac
export PATH

# Marker so the helper scripts can tell that these defaults are loaded.
export FOGLIETTO_DEV_PROFILE=1
