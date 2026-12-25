# Development container

One image has everything that may be redistributed to develop and test the
Android side of Foglietto on Linux: both JDKs, Gradle and the command-line
tools. The Android SDK cannot ship in an image (its licence forbids
redistribution), so a bootstrap script installs it into your home after you
accept its licences. The same script sets up your personal state (git
identity, GitHub login, Gradle caches), which also lives in your home, not in
the image.

The image is published as **`ghcr.io/paolo-santucci/foglietto`**, built from
[`container/Containerfile`](container/Containerfile) following the
[common container rules](container/common/RULES.md). There are two Android
emulators ([Android emulator](#android-emulator)): agents run a headless one
inside the container, created with `/dev/kvm`; you run the windowed one, with
the GPU, in the `android-dev-support` distrobox. The iOS app still needs
macOS and Xcode (see [README.md](README.md)).

- [What is in the image](#what-is-in-the-image)
- [Get the image](#get-the-image)
- [Use it with airtight-box](#use-it-with-airtight-box) (recommended for agents)
- [Use it with Podman](#use-it-with-podman)
- [Use it with Docker](#use-it-with-docker)
- [Bootstrap](#bootstrap)
- [Smoke tests](#smoke-tests)
- [Android emulator](#android-emulator)
- [Cloud](#cloud)
- [Build the image locally](#build-the-image-locally)
- [How CI builds and publishes the image](#how-ci-builds-and-publishes-the-image)
- [What the image does not contain](#what-the-image-does-not-contain)
- [Troubleshooting](#troubleshooting)
- [Changes](#changes)

## What is in the image

| Component | Details |
| --- | --- |
| Base | Ubuntu 24.04, `linux/amd64` only (Google ships the Android build tools for x86_64 Linux only) |
| Java | JDK 17 (`JAVA_HOME`, the toolchain the build pins) and JDK 21 (`JAVA_HOME_21`, for the API 36 leg of the Robolectric matrix). Both in `/usr/lib/jvm`, where Gradle finds them |
| Android SDK | **Not in the image.** `foglietto-bootstrap` installs cmdline-tools, platform-tools, `platforms;android-36` and `build-tools;36.0.0` into `~/Android/Sdk` once you accept the licences |
| Gradle | The distribution pinned by the wrapper, as a seed in `/opt/gradle-seed` that the bootstrap copies into `~/.gradle` |
| Tools | `git`, `git-filter-repo`, `gh`, `vim`, `ripgrep` (`rg`), `just`, `shellcheck`, `jq`, `python3`, `curl`, `zip`/`unzip`, `openssh-client`, `procps`, `bash-completion` |
| User | `dev`, uid/gid 1000, **no sudo** |
| Helpers | `foglietto-bootstrap`, `foglietto-smoke-test` |

Environment: `JAVA_HOME`, `JAVA_HOME_17` and `JAVA_HOME_21` are set in the
image. `/etc/profile.d/10-foglietto.sh`, read by login shells and by
interactive bash, adds `ANDROID_HOME` and `ANDROID_SDK_ROOT` (`~/Android/Sdk`,
the Android Studio default) and puts the SDK's `cmdline-tools` and
`platform-tools` on `PATH`. Shells that do not inherit the image environment
(`su -`, SSH, some terminal integrations) get the Java variables from the
same file.

## Get the image

```bash
podman pull ghcr.io/paolo-santucci/foglietto:latest
```

Tags: `latest` (default branch), `sha-<commit>` (every published build) and
`YYYYMMDD` (weekly rebuild). To build it yourself, see
[Build the image locally](#build-the-image-locally).

## Use it with airtight-box

[airtight-box](https://github.com/paolo-santucci/airtight-box) runs the image
as a persistent rootless Podman container with its own home, no access to
your real home, and SELinux enforcing. It is the recommended way to let coding
agents work on Foglietto.

```bash
airtight-box foglietto --image ghcr.io/paolo-santucci/foglietto:latest \
    --home-mode shared --gui none --kvm --pids 4096 --memory 16g

airtight-box --enter foglietto
foglietto-bootstrap --clone          # clone into ~/foglietto, install the SDK and the emulator
cd ~/foglietto
./gradlew :androidApp:assembleDebug
```

- **Home:** `/home/foglietto` inside the container,
  `~/airtight-home/foglietto` on the host. With `--home-mode shared` you can
  open the checkout from the host as your own files, and the
  `android-dev-support` box can install the APKs you build. The image's `dev`
  account is renamed after the box (`foglietto`), like its home.
- **KVM, no GUI or GPU:** `--kvm` lets agents run the
  [headless emulator](#android-emulator) inside the box. It runs the box in
  the `podman_isolated.process` SELinux domain (install its policy once, see
  airtight-box's README) and adds kernel surface: leave it out if agents
  never need to run the app; the bootstrap then skips the emulator. The
  windowed emulator runs in the android-dev-support distrobox.
- **Resources:** Gradle, the JVM and the emulator need more than the
  airtight-box defaults; `--pids` also counts threads. Without `--kvm`,
  `--memory 8g` is enough.
- **Root:** there is no sudo. Run administrative commands from the host with
  `airtight-box --root-run foglietto COMMAND` (create the box with
  `--packages` if you need `apt-get`).
- **Updating the image:** pull the new image, remove the container and create
  it again with the same command. The home is kept; run `foglietto-bootstrap`
  again, it only changes what is missing.

## Use it with Podman

Rootless Podman, with your checkout on the host mounted into the container:

```bash
cd ~/src/foglietto                       # your checkout on the host
podman run -d --name foglietto \
    --userns=keep-id:uid=1000,gid=1000 \
    -v "$PWD":/workspace:Z \
    -v foglietto-home:/home/dev \
    --memory 8g --pids-limit 4096 \
    ghcr.io/paolo-santucci/foglietto:latest sleep infinity

podman exec -it foglietto bash -l
foglietto-bootstrap
```

| Option | Why |
| --- | --- |
| `--userns=keep-id:uid=1000,gid=1000` | Maps your host user onto `dev`, so the checkout is writable and new files belong to you |
| `-v "$PWD":/workspace:Z` | The checkout. `:Z` gives it a private SELinux label for this container, so SELinux stays on (do not use `--security-opt label=disable`). Use `:Z` only on your own project directories |
| `-v foglietto-home:/home/dev` | A named volume for the home: the Android SDK, git configuration, GitHub login and Gradle caches survive a new container |
| `--memory`, `--pids-limit` | Room for Gradle; the pids limit counts threads |

Add `--device /dev/kvm` (and `--memory 16g`) for the
[headless emulator](#android-emulator).

For a one-off shell instead of a long-running container:

```bash
podman run -it --rm --userns=keep-id:uid=1000,gid=1000 \
    -v "$PWD":/workspace:Z -v foglietto-home:/home/dev \
    ghcr.io/paolo-santucci/foglietto:latest
```

Root commands: `podman exec --user root foglietto apt-get install -y PACKAGE`.
Changes made this way stay in that container only; add lasting packages to
the Containerfile.

## Use it with Docker

The image works with Docker as well, on Linux:

```bash
docker run -it --rm -v "$PWD":/workspace -w /workspace \
    ghcr.io/paolo-santucci/foglietto:latest
```

The development user is uid 1000: the checkout must be writable by uid 1000
(or pass `--user "$(id -u):$(id -g)"`).

## Bootstrap

`foglietto-bootstrap` sets up what an image cannot carry, because it is
personal, needs your consent or belongs to one checkout. It never needs root
and every step checks before it changes anything, so you can run it again at
any time.

| Step | What it does |
| --- | --- |
| git identity | Asks for `user.name` and `user.email` if they are missing; sets `init.defaultBranch=main` and `core.editor=vim` only when unset |
| GitHub CLI | Uses `GH_TOKEN`/`GITHUB_TOKEN` if set, otherwise runs `gh auth login` and `gh auth setup-git` |
| Checkout | Finds the checkout (current directory, `/workspace`, `~/foglietto`) or clones it with `--clone[=DIR]` |
| safe.directory | Marks the checkout safe only if git refuses it (owned by another uid) |
| Android SDK | Downloads the command-line tools into `~/Android/Sdk`, shows you the licences (`sdkmanager --licenses`), then installs platform-tools, `platforms;android-36` and `build-tools;36.0.0`. Without a terminal it needs `--accept-android-licenses` |
| Headless emulator | Only with a usable `/dev/kvm`: installs the emulator and `system-images;android-30;google_apis;x86_64` into the same SDK (same licence), then creates the AVD `foglietto_api30` on the `pixel_2` profile, the one `tool/run_android.sh` uses. Without `/dev/kvm` it downloads nothing and leaves a TODO |
| `local.properties` | Writes `sdk.dir=$ANDROID_HOME`; leaves a host file pointing elsewhere alone and tells you |
| Gradle | Copies the seeded distribution into `~/.gradle`, then resolves the plugins and dependencies of the checkout |
| Smoke test | Runs `foglietto-smoke-test` at the level you choose |

```text
foglietto-bootstrap [options]
  --non-interactive    never prompt; steps that need input are reported instead
  --interactive        prompt even when stdin does not look like a terminal
  --repo DIR           the checkout
  --clone[=DIR]        clone the repository into DIR (default ~/foglietto)
  --skip-project-setup skip the Android SDK, local.properties and Gradle steps
  --skip-smoke-test    do not run the smoke test at the end
  --smoke-level LEVEL  image | project | full  (default: image)
  --accept-android-licenses
                       accept the Android SDK licences without showing them
                       (only once you have read and agree to them)
  --skip-android-sdk   do not install or update the Android SDK
  --skip-android-emulator
                       do not install the headless Android emulator, its
                       system image or its virtual device
  --skip-gradle        do not warm the Gradle dependency cache
```

It ends with a summary of what is still to do by hand and exits with status 1
if anything failed.

## Smoke tests

`foglietto-smoke-test` checks that the environment is healthy. It runs every
check and reports all problems at once; warnings do not fail the run.

| Level | Checks |
| --- | --- |
| *(default)* image | Non-root user, writable home, image environment, UTF-8 locale. `git`, `gh`, `git-filter-repo`, `vim`, `rg`, `just`, `shellcheck`, each one exercised (commit, history rewrite, search, headless edit, a recipe, lint); `python3`, `pgrep`, `setsid`, `curl`, `zip`/`unzip`, `jq` found. JDK 17 and 21 compile and run a class, `JAVA_HOME` is 17. The Android SDK in `~/Android/Sdk`, if installed (a warning if not): accepted licence, packages, `adb`, `aapt2`, `d8`, `android.jar`. Gradle seed present and copied to `~/.gradle`. With `/dev/kvm`: `android-headless`, the emulator (`-version`, `-accel-check`, its libraries), the system image and the AVD (warnings while missing). Host: display, GPU render node, session bus (warnings only) |
| `--project` | Also: the Android SDK is required, the checkout is readable by git and writable, `local.properties` is consistent and untracked, the wrapper runs the pinned Gradle on JDK 17, Gradle detects JDK 17 and 21 toolchains, then `./gradlew :shared:jvmTest :androidApp:assembleDebug` builds the debug APK |
| `--full` | Also: `./gradlew check` and the structural gates `tool/m8_gate.sh` (which chains m1, m4, m5, m6, m7) and `tool/sp_chrome_morph_gate.sh`, what `quality.yml` runs |

`--emulator` can be added to any level: it boots the headless emulator, takes
a screenshot, checks that it is a real PNG and stops the emulator. It takes a
few minutes and fails without `/dev/kvm`.

`--skip-android` can be added to any level too, for a container bootstrapped
with `--skip-android-sdk --skip-android-emulator`, for example because the SDK
licences were not accepted. It leaves out what needs the SDK: the SDK itself,
the emulator, the debug APK and `./gradlew check`. The JDKs, Gradle,
`:shared:jvmTest` and the structural gates are still checked. It cannot be
combined with `--emulator`.

```bash
foglietto-smoke-test               # the image, in seconds, offline
foglietto-smoke-test --project     # plus a real build
foglietto-smoke-test --full        # plus what quality.yml runs
foglietto-smoke-test --emulator    # plus a boot of the headless emulator
foglietto-smoke-test --full --skip-android   # everything that works without the Android SDK
```

## Android emulator

There are two emulators, for two jobs:

| | Headless, in this container | Windowed, in `android-dev-support` |
| --- | --- | --- |
| For | Agents and scripts: run the app, screenshots, instrumented tests | You, by hand |
| Needs | `/dev/kvm` (airtight-box `--kvm`) | The distrobox |
| Rendering | Software: slower, fine for screenshots and tests | The GPU, with its own window |
| Project code | Runs here: the container is the sandbox | Never |

### Headless, for agents

The bootstrap installs the emulator, the API 30 system image and the AVD
`foglietto_api30` when the container has `/dev/kvm`
([guide](https://github.com/paolo-santucci/common-container/blob/main/docs/android-headless-emulator.md)).
`android-headless` drives it:

```bash
android-headless start                   # cold boot, waits for Android; prints emulator-5554
bash tool/run_android.sh --serial emulator-5554   # build, install and launch the app
android-headless screenshot /tmp/home.png
./gradlew :androidApp:connectedDebugAndroidTest   # instrumented tests, if you need them
android-headless stop
```

`android-headless status` tells whether it is booted; the emulator keeps
running after the terminal that started it closes, until `stop` or the box
stops. Its log is `~/.local/state/android-headless/emulator.log`. Without
`--serial`, `tool/run_android.sh` starts its own emulator on the same AVD: use
one or the other, not both at once.

The AVD uses API 30 because that is the image `tool/run_android.sh` measured
to boot under nested virtualisation (API 36 did not); the app's minSdk 26
accepts it.

### Windowed, for you

A rootless, SELinux-confined container has no X server and no DRM primary
node, so a windowed emulator cannot use the GPU there. It runs in the
**android-dev-support** distrobox, shared by every project, with its own
window, the side panel and hardware rendering
([guide](https://github.com/paolo-santucci/common-container/blob/main/docs/android-dev-support.md)).

Build here, install from the box:

```bash
# in the foglietto container
./gradlew :androidApp:assembleDebug

# in the android-dev-support box
android-emulator &
adb wait-for-device
adb install -r -t /run/host/var/home/$USER/airtight-home/foglietto/foglietto/androidApp/build/outputs/apk/debug/androidApp-debug.apk
adb shell am start -n com.paolosantucci.foglietto/.MainActivity
```

The path is the APK seen from the box: your host home is under `/run/host`
(on Silverblue `/run/host/var/home/<you>`), and with airtight-box
`--home-mode shared` the container's home is `~/airtight-home/foglietto`.

Never run this repository's scripts (`./gradlew`, `tool/*.sh`) in the box: it
is not a sandbox, and agents can change those files. `tool/run_android.sh`
does the whole cycle where the SDK, the emulator and the build run together:
this container with `/dev/kvm` (above); its `--serial` option targets a device
that is already running.

## Cloud

A cloud session of a coding agent (Claude Code on the web) can run the image
with Docker, without the Android SDK: the licences are yours to accept, and
there is no `/dev/kvm`. The shared code, its JVM tests and the structural
gates work; the app itself is built and shown by the `Device preview`
workflow (see [AGENTS.md](AGENTS.md)).

**Network.** Besides the default hosts, the environment must allow
`pkg-containers.githubusercontent.com` (the image layers) and `dl.google.com`
(the Android command-line tools and Google's Maven repository). Whoever owns
the environment adds them in its settings.

**Create the container** from the checkout, as root on the cloud machine.
Outbound traffic goes through a proxy on the machine's loopback, with its own
certificate authority:

```bash
docker info >/dev/null 2>&1 || { dockerd >/tmp/dockerd.log 2>&1 & sleep 5; }
git submodule update --init
git config --global --add safe.directory "$PWD"   # root keeps using git here
chown -R 1000:1000 .                              # the image's user is uid 1000

docker run -d --name foglietto --init --network host \
    --memory 12g --pids-limit 4096 \
    -v "$PWD":/workspace -v foglietto-home:/home/dev \
    -v /etc/ssl/certs/java/cacerts:/etc/ssl/certs/java/cacerts:ro \
    -v /root/.ccr/ca-bundle.crt:/etc/ssl/certs/ca-certificates.crt:ro \
    -e HTTPS_PROXY -e https_proxy -e NO_PROXY -e no_proxy -e JAVA_TOOL_OPTIONS \
    ghcr.io/paolo-santucci/foglietto:latest sleep infinity
```

| Option | Why |
| --- | --- |
| `--network host` | The proxy listens on `127.0.0.1` of the machine |
| The two certificate mounts | `curl`, `git` and the JVM trust the proxy's certificate authority |
| `-e ...` | The proxy address, for command-line tools and for the JVM. No token is passed: `git push` and `gh` stay outside the container |

**Maven Central mirror.** From the cloud, `repo.maven.apache.org` sometimes
answers 404 for files that exist. Gradle remembers the 404, so the build keeps
failing with `Could not find ...`. Use Google's mirror, in the container's
home only:

```bash
docker exec -i foglietto bash -c 'mkdir -p ~/.gradle/init.d &&
    cat > ~/.gradle/init.d/maven-central-mirror.init.gradle.kts' <<'EOF'
val mirror = uri("https://maven-central.storage-download.googleapis.com/maven2/")
fun RepositoryHandler.useMirror() = withType<MavenArtifactRepository>().configureEach {
    if (url.host == "repo.maven.apache.org") url = mirror
}
settingsEvaluated {
    pluginManagement.repositories.useMirror()
    dependencyResolutionManagement.repositories.useMirror()
}
EOF
```

**Bootstrap and check:**

```bash
docker exec foglietto foglietto-bootstrap --non-interactive \
    --skip-android-emulator --skip-smoke-test
docker exec foglietto foglietto-smoke-test --skip-android --full
```

The bootstrap ends with three things to do by hand (git identity, GitHub
login, Android licences): none is needed here. If the smoke test answers
`Unknown option: --skip-android`, the published image is older than the
option: run the checkout's copy.

```bash
docker exec -e CC_ROOT=/workspace/container/common foglietto \
    bash /workspace/container/smoke-test.sh --skip-android --full
```

Then work with `docker exec foglietto ./gradlew :shared:jvmTest` and the
like. The machine is temporary: push what you want to keep.

## Build the image locally

The build context is the repository root, and the common parts come from the
`container/common` submodule:

```bash
git submodule update --init
podman build -f container/Containerfile -t foglietto .
```

Then use `localhost/foglietto` instead of `ghcr.io/paolo-santucci/foglietto:latest`
in the commands above.

The Android SDK pins live in `container/bootstrap.sh` (keep them in step with
`quality.yml` and `android-release.yml`). The bootstrap also reads
`ANDROID_CMDLINE_TOOLS_VERSION` and `ANDROID_CMDLINE_TOOLS_SHA256` (when set,
the download is verified) from the environment.

Only the files in `container/`, the common parts and the Gradle wrapper are
sent to the build (`.dockerignore`, which Podman reads too).

## How CI builds and publishes the image

`.github/workflows/container.yml`:

| Trigger | Builds and tests | Publishes |
| --- | --- | --- |
| Push to `main` touching `container/**`, `.dockerignore`, `.gitmodules`, the workflow or `gradle/wrapper/**` (the Gradle version the image caches) | yes | `latest`, `sha-<commit>` |
| Pull request to `main` touching the same paths | yes | no |
| Weekly schedule (Monday 03:17 UTC): Ubuntu security fixes, new `gh` and JDK patch releases | yes | `latest`, `sha-<commit>`, `YYYYMMDD` |
| Manual run (**Actions → Container image → Run workflow**) | yes | when run on `main` |

The image is the environment, not the application: a change to the sources,
to the Gradle version catalogue, or to any other file outside the paths above does not
rebuild it. The seeds catch up at the weekly rebuild; until then the
bootstrap and the package manager fetch what is missing.

Every run lints the scripts in `container/` with shellcheck (following the
common frameworks), executes the image smoke test, then the bootstrap and the
`--project` smoke test against the checkout, with `/dev/kvm`. The bootstrap
installs the Android SDK and the headless emulator inside the throwaway test
container, accepting the licences for that run as `quality.yml` does; nothing
of it reaches the published image. Then `foglietto-smoke-test --emulator`
boots the emulator and takes a screenshot, kept as an artifact: the weekly run
catches a broken emulator or system image release. A manual run can also tick
*full_check* (adds `./gradlew check` and the gates). Nothing is published
unless every step passes.

Dependabot (`.github/dependabot.yml`) opens a pull request when
`container/common` changes; the same workflow tests it.

## What the image does not contain

- **The Android SDK:** its licence forbids redistribution;
  `foglietto-bootstrap` installs it into your home.
- **The emulator and its system image:** same licence as the SDK;
  `foglietto-bootstrap` installs them into your home when the container has
  `/dev/kvm`. The image only carries the libraries they load and
  `android-headless`. The windowed emulator runs in the android-dev-support
  distrobox.
- **The iOS toolchain:** it needs macOS and Xcode.
- **Release signing material:** the upload keystore and the Play service
  account exist only as CI secrets.
- **Anything personal:** git identity, GitHub login and caches are created in
  your home by the bootstrap.
- **sudo:** the development user cannot become root. Root work goes through
  the host (`podman exec --user root`, `airtight-box --root-run`), so an agent
  working as the development user cannot either.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `Permission denied` on `/workspace` | Rootless Podman: use `--userns=keep-id:uid=1000,gid=1000` and mount with `:Z` |
| `git` refuses the checkout (`dubious ownership`) | Run `foglietto-bootstrap` (marks it safe) |
| `the Android SDK is not installed` | Run `foglietto-bootstrap` in a terminal and accept the licences |
| `accept the Android SDK licences` (TODO in the bootstrap) | The bootstrap had no terminal: run it in one, or pass `--accept-android-licenses` once you have read them |
| `local.properties sets sdk.dir=...` | A host file leaked in through the mount: move it aside or remove the `sdk.dir` line |
| The first `./gradlew` downloads Gradle | Run `foglietto-bootstrap`, which copies the seeded distribution into `~/.gradle` |
| `this shell lacked JAVA_HOME ...` | You entered without the image environment; open a login shell (`bash -l`) |
| `Could not find ...` for a library that exists, in a cloud session | Use the Maven Central mirror ([Cloud](#cloud)) |
| `Unknown option: --skip-android` from `foglietto-smoke-test` | The image is older than the option: pull it again, or run the checkout's copy ([Cloud](#cloud)) |
| `podman build` fails on `container/common/...` | The submodule is not checked out: `git submodule update --init` |
| `adb install` in the box cannot find the APK | Create the container with `--home-mode shared`, and check the path under `/run/host` |
| `no /dev/kvm in this container` (TODO in the bootstrap), `no usable /dev/kvm` from `android-headless` | Recreate the box with `--kvm` (same name and image; the home is kept), then run `foglietto-bootstrap` |
| `the emulator exited before Android booted` | Read the log lines it prints (full log in `~/.local/state/android-headless/emulator.log`); too little `--memory` or `--pids` also kills it |
| `Running multiple emulators with the same AVD` | `tool/run_android.sh` and `android-headless` both started one: stop one of them, or pass `--serial emulator-5554` to the script |

## Changes

**Headless emulator for agents.** Agents can run the app again inside the
container, without a window: with `/dev/kvm` the bootstrap installs the
emulator, the API 30 system image and the AVD `foglietto_api30`,
`android-headless` starts it and takes screenshots, and
`foglietto-smoke-test --emulator` is back as a boot test (CI runs it). The
airtight-box command adds `--kvm` and `--memory 16g`. The windowed emulator
stays in the android-dev-support distrobox.

**Common container parts.** The scripts are now built on
[common-container](https://github.com/paolo-santucci/common-container),
included as the `container/common` submodule: the common packages (now with
`just`), the user, the bootstrap and smoke-test frameworks are shared by every
project. The bootstrap's and smoke test's options are unchanged, except:

- **The windowed emulator moved out of the image**, with Mesa, `scrcpy`,
  Xwayland and `wayland-info`: it runs in the android-dev-support distrobox.
  `foglietto-bootstrap --with-emulator` is gone (the headless emulator above
  replaces it).
- The `USERNAME`, `USER_UID` and `USER_GID` build arguments are gone: the
  user is always `dev`, uid/gid 1000.

**From the old dev container.** The VS Code dev container configuration
(`.devcontainer/`, `DEVCONTAINER.md`) was replaced by this setup:

- The image is now `ghcr.io/paolo-santucci/foglietto`;
  `foglietto-devcontainer` is no longer updated.
- The user is `dev` instead of `vscode`, without passwordless sudo, and the
  checkout is mounted at `/workspace` instead of `/workspaces/foglietto`.
- The Android SDK stays out of the image: `foglietto-bootstrap` installs it
  into `~/Android/Sdk`, in your persistent home.
- `GRADLE_USER_HOME` is no longer set: Gradle uses `~/.gradle` in your home.
- The Podman instructions keep SELinux on (`:Z`) instead of
  `--security-opt label=disable`.
