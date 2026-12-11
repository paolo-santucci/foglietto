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
[common container rules](container/common/RULES.md). The Android emulator runs
outside it, in the `android-dev-support` distrobox
([Android emulator](#android-emulator)). The iOS app still needs macOS and
Xcode (see [README.md](README.md)).

- [What is in the image](#what-is-in-the-image)
- [Get the image](#get-the-image)
- [Use it with airtight-box](#use-it-with-airtight-box) (recommended for agents)
- [Use it with Podman](#use-it-with-podman)
- [Use it with Docker](#use-it-with-docker)
- [Bootstrap](#bootstrap)
- [Smoke tests](#smoke-tests)
- [Android emulator](#android-emulator)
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
    --home-mode shared --gui none --pids 4096 --memory 8g

airtight-box --enter foglietto
foglietto-bootstrap --clone          # clone into ~/foglietto, install the SDK, set up
cd ~/foglietto
./gradlew :androidApp:assembleDebug
```

- **Home:** `/home/foglietto` inside the container,
  `~/airtight-home/foglietto` on the host. With `--home-mode shared` you can
  open the checkout from the host as your own files, and the
  `android-dev-support` box can install the APKs you build. The image's `dev`
  account is renamed after the box (`foglietto`), like its home.
- **No GUI, GPU or KVM needed:** the emulator runs in the
  [android-dev-support](#android-emulator) distrobox. `--kvm` is only for
  running a headless emulator inside the box (instrumented tests by an agent).
- **Resources:** Gradle and the JVM need more than the airtight-box defaults;
  `--pids` also counts threads.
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
  --skip-gradle        do not warm the Gradle dependency cache
```

It ends with a summary of what is still to do by hand and exits with status 1
if anything failed.

## Smoke tests

`foglietto-smoke-test` checks that the environment is healthy. It runs every
check and reports all problems at once; warnings do not fail the run.

| Level | Checks |
| --- | --- |
| *(default)* image | Non-root user, writable home, image environment, UTF-8 locale. `git`, `gh`, `git-filter-repo`, `vim`, `rg`, `just`, `shellcheck`, each one exercised (commit, history rewrite, search, headless edit, a recipe, lint); `python3`, `pgrep`, `setsid`, `curl`, `zip`/`unzip`, `jq` found. JDK 17 and 21 compile and run a class, `JAVA_HOME` is 17. The Android SDK in `~/Android/Sdk`, if installed (a warning if not): accepted licence, packages, `adb`, `aapt2`, `d8`, `android.jar`. Gradle seed present and copied to `~/.gradle`. Host: display, GPU render node, session bus (warnings only) |
| `--project` | Also: the Android SDK is required, the checkout is readable by git and writable, `local.properties` is consistent and untracked, the wrapper runs the pinned Gradle on JDK 17, Gradle detects JDK 17 and 21 toolchains, then `./gradlew :shared:jvmTest :androidApp:assembleDebug` builds the debug APK |
| `--full` | Also: `./gradlew check` and the structural gates `tool/m8_gate.sh` (which chains m1, m4, m5, m6, m7) and `tool/sp_chrome_morph_gate.sh`, what `quality.yml` runs |

```bash
foglietto-smoke-test               # the image, in seconds, offline
foglietto-smoke-test --project     # plus a real build
foglietto-smoke-test --full        # plus what quality.yml runs
```

## Android emulator

The emulator does not run in this container: a rootless, SELinux-confined
container has no X server and no DRM primary node, so the emulator's renderer
cannot use the GPU there. It runs in the **android-dev-support** distrobox,
shared by every project, with its own window, the side panel and hardware
rendering ([guide](https://github.com/paolo-santucci/common-container/blob/main/docs/android-dev-support.md)).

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
does the whole cycle on a machine where the SDK, the emulator and the build
run together (your host, outside any container); its `--serial` option
targets a device that is already running.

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
| Push to `main` touching `container/**`, `.dockerignore`, `.gitmodules`, the workflow, `gradle/wrapper/**` or `gradle/libs.versions.toml` | yes | `latest`, `sha-<commit>` |
| Pull request to `main` touching the same paths | yes | no |
| Weekly schedule (Monday 03:17 UTC): Ubuntu security fixes, new `gh` and JDK patch releases | yes | `latest`, `sha-<commit>`, `YYYYMMDD` |
| Manual run (**Actions → Container image → Run workflow**) | yes | when run on `main` |

Every run lints the scripts in `container/` with shellcheck (following the
common frameworks), executes the image smoke test, then the bootstrap and the
`--project` smoke test against the checkout. The bootstrap installs the
Android SDK inside the throwaway test container, accepting the licences for
that run as `quality.yml` does; nothing of it reaches the published image. A
manual run can also tick *full_check* (adds `./gradlew check` and the gates).
Nothing is published unless every step passes.

Dependabot (`.github/dependabot.yml`) opens a pull request when
`container/common` changes; the same workflow tests it.

## What the image does not contain

- **The Android SDK:** its licence forbids redistribution;
  `foglietto-bootstrap` installs it into your home.
- **The emulator:** it runs in the android-dev-support distrobox.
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
| `podman build` fails on `container/common/...` | The submodule is not checked out: `git submodule update --init` |
| `adb install` in the box cannot find the APK | Create the container with `--home-mode shared`, and check the path under `/run/host` |

## Changes

**Common container parts.** The scripts are now built on
[common-container](https://github.com/paolo-santucci/common-container),
included as the `container/common` submodule: the common packages (now with
`just`), the user, the bootstrap and smoke-test frameworks are shared by every
project. The bootstrap's and smoke test's options are unchanged, except:

- **The emulator moved out of the image**, with its libraries, Mesa,
  `scrcpy`, Xwayland and `wayland-info`: it runs in the android-dev-support
  distrobox. `foglietto-bootstrap --with-emulator` and `foglietto-smoke-test
  --emulator` are gone; an SDK installed earlier keeps its emulator packages,
  which nothing in this image uses any more.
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
