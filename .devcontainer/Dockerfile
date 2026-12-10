# .devcontainer/Dockerfile — the prebuilt Foglietto development image.
#
# Published by .github/workflows/devcontainer.yml as
#   ghcr.io/paolo-santucci/foglietto-devcontainer
# and documented in DEVCONTAINER.md.
#
# What is inside (the same toolchain quality.yml / android-release.yml use):
#   - JDK 17 (default JAVA_HOME — the Gradle toolchain the build pins) and
#     JDK 21 (the JVM that runs the full Robolectric API 26 + 36 matrix)
#   - Android SDK: cmdline-tools, platform-tools, platforms;android-36,
#     build-tools;36.0.0, licences accepted
#   - The Gradle 9.1.0 distribution the wrapper pins, pre-downloaded
#   - git, git-filter-repo, gh, vim, ripgrep and the usual shell tooling
#   - a non-root user `vscode` (uid/gid 1000) with passwordless sudo
#
# Build context is the REPOSITORY ROOT (the wrapper files are copied in):
#   docker build -f .devcontainer/Dockerfile -t foglietto-devcontainer .
#   podman build -f .devcontainer/Dockerfile -t foglietto-devcontainer .
#
# Kept to plain Dockerfile syntax (no BuildKit heredocs or cache mounts) so the
# same file builds unchanged with Docker, Buildah and Podman.
#
# linux/amd64 only: Google publishes the Android build tools (aapt2, the
# emulator) for x86_64 Linux only, so an arm64 image could not build the app.

FROM ubuntu:24.04

ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=1000

# Android SDK pins — keep in step with quality.yml / android-release.yml.
ARG ANDROID_CMDLINE_TOOLS_VERSION=15859902
# Optional integrity pin for the cmdline-tools zip. When set, the download is
# verified against it and the build fails on a mismatch.
ARG ANDROID_CMDLINE_TOOLS_SHA256=""
ARG ANDROID_PLATFORM=android-36
ARG ANDROID_BUILD_TOOLS=36.0.0

LABEL org.opencontainers.image.title="foglietto-devcontainer" \
      org.opencontainers.image.description="Prebuilt development environment for Foglietto (Kotlin Multiplatform + Android)" \
      org.opencontainers.image.source="https://github.com/paolo-santucci/foglietto" \
      org.opencontainers.image.licenses="GPL-3.0-only"

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Etc/UTC

# ---------------------------------------------------------------------------
# Base packages: the tools the task requires (vim, git, git-filter-repo,
# ripgrep; gh comes from its own repository below) plus what the build, the
# structural gates (tool/*.sh) and day-to-day work need.
# ---------------------------------------------------------------------------
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        bash-completion \
        ca-certificates \
        curl \
        file \
        git \
        git-filter-repo \
        gnupg \
        jq \
        less \
        locales \
        nano \
        openjdk-17-jdk-headless \
        openjdk-21-jdk-headless \
        openssh-client \
        procps \
        python3 \
        ripgrep \
        shellcheck \
        sudo \
        tree \
        tzdata \
        unzip \
        vim \
        wget \
        xz-utils \
        zip \
 && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# GitHub CLI from GitHub's own apt repository (Ubuntu's package lags behind).
# ---------------------------------------------------------------------------
RUN install -d -m 0755 /etc/apt/keyrings \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Non-root user. ubuntu:24.04 ships a user `ubuntu` on uid 1000; it is removed
# so the development user can take uid/gid 1000 (what VS Code, the Dev
# Containers CLI and `podman --userns=keep-id` expect).
# ---------------------------------------------------------------------------
RUN if id -u ubuntu >/dev/null 2>&1; then userdel --remove ubuntu; fi \
 && groupadd --gid "${USER_GID}" "${USERNAME}" \
 && useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash "${USERNAME}" \
 && echo "${USERNAME} ALL=(root) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}" \
 && chmod 0440 "/etc/sudoers.d/${USERNAME}" \
 && mkdir -p /workspaces \
 && chown "${USERNAME}:${USERNAME}" /workspaces

# ---------------------------------------------------------------------------
# Java. JDK 17 is the default (the Gradle toolchain the project pins, and the
# JDK CI runs Gradle on). JDK 21 sits next to it: run Gradle with
# JAVA_HOME=$JAVA_HOME_21 to execute the API 36 leg of the Robolectric matrix.
# The /usr/lib/jvm/java-NN symlinks keep the paths free of the architecture
# suffix Debian puts in the directory names.
# ---------------------------------------------------------------------------
RUN j17="$(dirname "$(dirname "$(readlink -f /usr/lib/jvm/java-17-openjdk-*/bin/javac)")")" \
 && j21="$(dirname "$(dirname "$(readlink -f /usr/lib/jvm/java-21-openjdk-*/bin/javac)")")" \
 && ln -s "${j17}" /usr/lib/jvm/java-17 \
 && ln -s "${j21}" /usr/lib/jvm/java-21 \
 && update-alternatives --set java  "${j17}/bin/java" \
 && update-alternatives --set javac "${j17}/bin/javac"

ENV JAVA_HOME=/usr/lib/jvm/java-17 \
    JAVA_HOME_17=/usr/lib/jvm/java-17 \
    JAVA_HOME_21=/usr/lib/jvm/java-21 \
    ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    GRADLE_USER_HOME=/home/${USERNAME}/.gradle
ENV PATH=${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}

# ---------------------------------------------------------------------------
# Android SDK. Owned by the development user so `sdkmanager` can add packages
# later (the bootstrap script's --with-emulator option does exactly that).
# Licences are accepted at build time; see DEVCONTAINER.md.
# ---------------------------------------------------------------------------
RUN mkdir -p "${ANDROID_HOME}/cmdline-tools" \
 && curl -fsSL -o /tmp/cmdline-tools.zip \
        "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip" \
 && if [ -n "${ANDROID_CMDLINE_TOOLS_SHA256}" ]; then \
        echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/cmdline-tools.zip" | sha256sum -c -; \
    fi \
 && unzip -q /tmp/cmdline-tools.zip -d /tmp/cmdline-tools \
 && mv /tmp/cmdline-tools/cmdline-tools "${ANDROID_HOME}/cmdline-tools/latest" \
 && rm -rf /tmp/cmdline-tools /tmp/cmdline-tools.zip \
 && yes | sdkmanager --licenses > /dev/null \
 && sdkmanager --install \
        "platform-tools" \
        "platforms;${ANDROID_PLATFORM}" \
        "build-tools;${ANDROID_BUILD_TOOLS}" \
 && chown -R "${USERNAME}:${USERNAME}" "${ANDROID_HOME}"

# ---------------------------------------------------------------------------
# The same environment for shells that do not inherit the ENV above (su -,
# sudo -i, distrobox, toolbox, SSH): login shells read /etc/profile.d, and
# interactive non-login bash shells read /etc/bash.bashrc.
# ---------------------------------------------------------------------------
COPY .devcontainer/profile.sh /etc/profile.d/10-foglietto-devcontainer.sh
RUN chmod 0644 /etc/profile.d/10-foglietto-devcontainer.sh \
 && printf '\n# Foglietto dev container defaults (see /etc/profile.d/10-foglietto-devcontainer.sh)\n. /etc/profile.d/10-foglietto-devcontainer.sh\n' \
        >> /etc/bash.bashrc

# ---------------------------------------------------------------------------
# Helper scripts, installed on PATH:
#   foglietto-smoke-test   environment health checks
#   foglietto-bootstrap    per-user set-up that cannot be baked into an image
# ---------------------------------------------------------------------------
COPY .devcontainer/smoke-test.sh /usr/local/share/foglietto-devcontainer/smoke-test.sh
COPY .devcontainer/bootstrap.sh  /usr/local/share/foglietto-devcontainer/bootstrap.sh
RUN chmod 0755 /usr/local/share/foglietto-devcontainer/*.sh \
 && ln -s /usr/local/share/foglietto-devcontainer/smoke-test.sh /usr/local/bin/foglietto-smoke-test \
 && ln -s /usr/local/share/foglietto-devcontainer/bootstrap.sh  /usr/local/bin/foglietto-bootstrap

USER ${USERNAME}
WORKDIR /home/${USERNAME}

# ---------------------------------------------------------------------------
# Gradle: point toolchain detection at both JDKs and pre-download the exact
# distribution gradle/wrapper/gradle-wrapper.properties pins, so the first
# ./gradlew in a fresh container does not fetch ~200 MB. Project dependencies
# change too often to bake in; the bootstrap script warms them per checkout.
# ---------------------------------------------------------------------------
COPY --chown=${USERNAME}:${USERNAME} gradlew /tmp/gradle-warmup/gradlew
COPY --chown=${USERNAME}:${USERNAME} gradle/wrapper /tmp/gradle-warmup/gradle/wrapper
RUN mkdir -p "${GRADLE_USER_HOME}" \
 && printf '%s\n' \
        '# Written by .devcontainer/Dockerfile: let Gradle toolchains find both JDKs.' \
        'org.gradle.java.installations.fromEnv=JAVA_HOME_17,JAVA_HOME_21' \
        > "${GRADLE_USER_HOME}/gradle.properties" \
 && cd /tmp/gradle-warmup \
 && touch settings.gradle.kts \
 && ./gradlew --no-daemon --version \
 && cd / \
 && rm -rf /tmp/gradle-warmup "${GRADLE_USER_HOME}/daemon" "${GRADLE_USER_HOME}/native" \
 && mkdir -p /home/${USERNAME}/.local/bin

ENV PATH=/home/${USERNAME}/.local/bin:${PATH}

CMD ["bash", "-l"]
