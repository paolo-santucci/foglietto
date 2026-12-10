# Development container

One image has everything that may be redistributed to develop, test and run
the Android side of Foglietto on Linux: both JDKs, the emulator's runtime,
Gradle and the command-line tools. The Android SDK cannot ship in an image (its
licence forbids redistribution), so a bootstrap script installs it into your
home after you accept its licences. The same script sets up your personal
state (git identity, GitHub login, Gradle caches), which also lives in your
home, not in the image.

The image is published as **`ghcr.io/paolo-santucci/foglietto`** and built
from [`container/Containerfile`](container/Containerfile). The iOS app still
needs macOS and Xcode (see [README.md](README.md)).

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
- [Changes from the old dev container](#changes-from-the-old-dev-container)

## What is in the image

| Component | Details |
| --- | --- |
| Base | Ubuntu 24.04, `linux/amd64` only (Google ships the Android build tools and the emulator for x86_64 Linux only) |
| Java | JDK 17 (`JAVA_HOME`, the toolchain the build pins) and JDK 21 (`JAVA_HOME_21`, for the API 36 leg of the Robolectric matrix). Both in `/usr/lib/jvm`, where Gradle finds them |
| Android SDK | **Not in the image.** `foglietto-bootstrap` installs cmdline-tools, platform-tools, `platforms;android-36` and `build-tools;36.0.0` into `~/Android/Sdk` once you accept the licences |
| Emulator | The runtime libraries of the emulator, Mesa for `-gpu host`, `scrcpy` (with `libdecor`, for a title bar on Wayland), `Xwayland`, `wayland-info`. The emulator itself and `system-images;android-30;google_apis;x86_64` (the default of `tool/run_android.sh`) are SDK packages: `foglietto-bootstrap --with-emulator` installs them |
| Gradle | The distribution pinned by the wrapper, as a seed in `/opt/gradle-seed` that the bootstrap copies into `~/.gradle` |
| Tools | `git`, `git-filter-repo`, `gh`, `vim`, `ripgrep` (`rg`), `shellcheck`, `jq`, `python3`, `curl`, `zip`/`unzip`, `openssh-client`, `procps`, `bash-completion` |
| User | `dev`, uid/gid 1000, **no sudo** |
| Helpers | `foglietto-bootstrap`, `foglietto-smoke-test` |

Environment: `JAVA_HOME`, `JAVA_HOME_17` and `JAVA_HOME_21` are set in the
image. `/etc/profile.d/10-foglietto.sh`, read by login shells and by
interactive bash, adds `ANDROID_HOME` and `ANDROID_SDK_ROOT` (`~/Android/Sdk`,
the Android Studio default) and puts the SDK's `cmdline-tools`,
`platform-tools` and `emulator` directories on `PATH`. Shells that do not
inherit the image environment (`su -`, SSH, some terminal integrations) get
the Java variables from the same file.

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
    --home-mode shared --gpu auto --gui wayland --kvm \
    --pids 4096 --memory 16g

airtight-box --enter foglietto
foglietto-bootstrap --clone --with-emulator   # clone into ~/foglietto, install the SDK, set up
cd ~/foglietto
./gradlew :androidApp:assembleDebug
bash tool/run_android.sh             # emulator, install, launch, scrcpy window
```

- **Home:** `/home/foglietto` inside the container, `~/podman-home/foglietto`
  on the host. With `--home-mode shared` you can open the checkout from the
  host as your own files. The image's `dev` account becomes your login name.
- **GUI:** `--gui wayland` lets scrcpy and other apps open windows on your
  desktop. It needs the airtight-box SELinux domain, installed once (see the
  airtight-box README). Without it, use `--gui none` and run the emulator
  headless.
- **KVM:** `--kvm` passes `/dev/kvm` for the emulator.
- **Resources:** the emulator, Gradle and the JVM need more than the
  airtight-box defaults; `--pids` also counts threads.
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
    --device /dev/kvm --group-add keep-groups \
    --device /dev/dri \
    --memory 16g --pids-limit 4096 \
    ghcr.io/paolo-santucci/foglietto:latest sleep infinity

podman exec -it foglietto bash -l
foglietto-bootstrap --with-emulator
```

What each option does:

| Option | Why |
| --- | --- |
| `--userns=keep-id:uid=1000,gid=1000` | Maps your host user onto `dev`, so the checkout is writable and new files belong to you |
| `-v "$PWD":/workspace:Z` | The checkout. `:Z` gives it a private SELinux label for this container, so SELinux stays on (do not use `--security-opt label=disable`). Use `:Z` only on your own project directories |
| `-v foglietto-home:/home/dev` | A named volume for the home: the Android SDK, git configuration, GitHub login, Gradle caches and the emulator's AVDs survive a new container |
| `--device /dev/kvm --group-add keep-groups` | The emulator's hardware acceleration. On Fedora `/dev/kvm` is mode 0666; elsewhere your user must be in the `kvm` group, which `keep-groups` carries into the container (crun runtime) |
| `--device /dev/dri` | GPU render nodes: the emulator then uses `-gpu host` |
| `--memory`, `--pids-limit` | The emulator and Gradle together need room; the pids limit counts threads |

Leave out the two `--device` lines if you only build and test. For a one-off
shell instead of a long-running container:

```bash
podman run -it --rm --userns=keep-id:uid=1000,gid=1000 \
    -v "$PWD":/workspace:Z -v foglietto-home:/home/dev \
    ghcr.io/paolo-santucci/foglietto:latest
```

Root commands: `podman exec --user root foglietto apt-get install -y PACKAGE`.
Changes made this way stay in that container only; add lasting packages to
the Containerfile.

**Windows on your desktop (scrcpy, the emulator's window):** with plain Podman,
SELinux does not let a container connect to your session's Wayland socket, and
turning SELinux off for the container is not worth it. Run the emulator
headless (`bash tool/run_android.sh --no-scrcpy`, then `adb`), or use
airtight-box with `--gui wayland`.

## Use it with Docker

The image works with Docker as well, on Linux:

```bash
docker run -it --rm -v "$PWD":/workspace -w /workspace \
    ghcr.io/paolo-santucci/foglietto:latest
```

The development user is uid 1000: the checkout must be writable by uid 1000
(or pass `--user "$(id -u):$(id -g)"`). For the emulator add `--device
/dev/kvm --group-add "$(getent group kvm | cut -d: -f3)"`. Docker Desktop on
macOS and Windows has no `/dev/kvm` to pass in.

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
| Android SDK | Downloads the command-line tools into `~/Android/Sdk`, shows you the licences (`sdkmanager --licenses`), then installs platform-tools, `platforms;android-36` and `build-tools;36.0.0`; with `--with-emulator` also the emulator and its system image. Without a terminal it needs `--accept-android-licenses` |
| `local.properties` | Writes `sdk.dir=$ANDROID_HOME`; leaves a host file pointing elsewhere alone and tells you |
| Gradle | Copies the seeded distribution into `~/.gradle`, then resolves the plugins and dependencies of the checkout |
| Emulator | Reports whether `/dev/kvm` is usable (`emulator -accel-check`), whether a GPU render node and a Wayland display are available |
| Smoke test | Runs `foglietto-smoke-test` at the level you choose |

```text
foglietto-bootstrap [options]
  --non-interactive    never prompt; steps that need input are reported instead
  --interactive        prompt even when stdin does not look like a terminal
  --repo DIR           the checkout
  --clone[=DIR]        clone the repository into DIR (default ~/foglietto)
  --accept-android-licenses
                       accept the Android SDK licences without showing them
                       (only once you have read and agree to them)
  --with-emulator      also install the emulator and its system image (~2 GB)
  --skip-android-sdk   do not install or update the Android SDK
  --skip-gradle        do not warm the Gradle dependency cache
  --skip-smoke-test    do not run the smoke test at the end
  --smoke-level LEVEL  image | project | full  (default: image)
```

It ends with a summary of what is still to do by hand and exits with status 1
if anything failed.

## Smoke tests

`foglietto-smoke-test` checks that the environment is healthy. It runs every
check and reports all problems at once; warnings do not fail the run.

| Level | Checks |
| --- | --- |
| *(default)* image | Non-root user, writable home, image environment, UTF-8 locale. `git`, `gh`, `git-filter-repo`, `vim`, `rg`, `curl`, `zip`/`unzip`, `jq`, `shellcheck`, `python3`, `pgrep`, `setsid`, each one exercised (commit, history rewrite, search, headless edit, lint). JDK 17 and 21 compile and run a class, `JAVA_HOME` is 17. `scrcpy` runs, `Xwayland` is installed. The Android SDK in `~/Android/Sdk`, if installed (a warning if not): accepted licence, packages, `adb`, `aapt2`, `d8`, `android.jar`, and, if installed, the emulator binary (`-version` proves its libraries are in the image) and its system image. Host devices: `/dev/kvm` usable (`emulator -accel-check` when the emulator is installed), GPU render node, Wayland display reachable (`wayland-info`); missing devices are warnings. Gradle seed present and copied to `~/.gradle` |
| `--project` | Also: the Android SDK is required, the checkout is readable by git and writable, `local.properties` is consistent and untracked, the wrapper runs the pinned Gradle on JDK 17, Gradle detects JDK 17 and 21 toolchains, then `./gradlew :shared:jvmTest :androidApp:assembleDebug` builds the debug APK |
| `--full` | Also: `./gradlew check` and the structural gates `tool/m8_gate.sh` (which chains m1, m4, m5, m6, m7) and `tool/sp_chrome_morph_gate.sh`, what `quality.yml` runs |
| `--emulator` | With any level: `tool/run_android.sh --no-scrcpy --shutdown` boots the emulator, installs and starts the app, then stops the emulator. Needs `/dev/kvm` |

```bash
foglietto-smoke-test                       # the image, in seconds, offline
foglietto-smoke-test --project             # plus a real build
foglietto-smoke-test --full --emulator     # everything
```

## Android emulator

Requirements on the host: Linux with hardware virtualisation enabled and
`/dev/kvm` present. Pass it in with airtight-box `--kvm` or Podman `--device
/dev/kvm`. Install the emulator once (it stays in your home):

```bash
foglietto-bootstrap --with-emulator
bash tool/run_android.sh
```

The script creates the AVD `foglietto_api30` in `~/.android/avd` (your home,
so it persists), boots the emulator headless, builds and installs the debug
APK, starts the app and, when a Wayland display is available, mirrors the
device in a scrcpy window. Stop the emulator with `adb emu kill`. See `bash
tool/run_android.sh --help` for every option.

- **GPU:** the emulator's host renderer creates its OpenGL context through
  GLX, so `-gpu host` needs an X display as well as a render node in
  `/dev/dri`. With only a Wayland socket (airtight-box `--gui wayland`), start
  a private Xwayland first:

  ```bash
  Xwayland :1 >/tmp/xwayland.log 2>&1 &
  DISPLAY=:1 bash tool/run_android.sh
  ```

  Without `DISPLAY` the script uses software rendering
  (`swiftshader_indirect`): it works, slowly. `FOGLIETTO_ANDROID_GPU`
  overrides the choice.
- **The scrcpy window:** it mirrors the headless emulator, so it has no
  emulator side panel; use scrcpy's shortcuts (Alt or Super with `h` home,
  `b` back, `s` recent apps, `p` power, arrows for volume, `r` rotate). The
  mirror is capped at 1024 pixels on its longer side
  (`FOGLIETTO_SCRCPY_MAX_SIZE`, `0` for the device resolution). Close it with
  its title-bar button, Alt+F4 or `pkill scrcpy`.
- **The emulator's own window:** the Qt bundled with the emulator only has the
  X11 platform plugin. Start an X server inside the container and point the
  emulator at it:

  ```bash
  Xwayland :1 -geometry 1080x2200 &
  DISPLAY=:1 QT_QPA_PLATFORM=xcb bash tool/run_android.sh --window --no-scrcpy
  ```

- **Other system images:** the SDK is yours, so you can add one, for example
  `sdkmanager "system-images;android-36;google_apis;x86_64"`, then
  `bash tool/run_android.sh --image "system-images;android-36;google_apis;x86_64"
  --device pixel_7 --avd foglietto_api36`. It stays in your home, so it
  survives a new container.
- **Resources:** an emulator that dies a few minutes into its boot often hit
  the container's memory or pids limit. Check `journalctl -k | grep -i oom` on
  the host and give the container more room.

## Build the image locally

The build context is the repository root:

```bash
podman build -f container/Containerfile -t foglietto .
```

Then use `localhost/foglietto` instead of `ghcr.io/paolo-santucci/foglietto:latest`
in the commands above. Build arguments:

| Argument | Default |
| --- | --- |
| `USERNAME`, `USER_UID`, `USER_GID` | `dev`, `1000`, `1000` |

The Android SDK pins live in `container/bootstrap.sh` (keep them in step with
`quality.yml` and `android-release.yml`). The bootstrap also reads
`ANDROID_CMDLINE_TOOLS_VERSION`, `ANDROID_CMDLINE_TOOLS_SHA256` (when set, the
download is verified) and `FOGLIETTO_EMULATOR_IMAGE` from the environment.

Only the Gradle wrapper and the three files in `container/` are sent to the
build (`.dockerignore`, which Podman reads too).

## How CI builds and publishes the image

`.github/workflows/container.yml`:

| Trigger | Builds and tests | Publishes |
| --- | --- | --- |
| Push to `main` touching `container/**`, `.dockerignore`, the workflow, `gradle/wrapper/**` or `gradle/libs.versions.toml` | yes | `latest`, `sha-<commit>` |
| Pull request to `main` touching the same paths | yes | no |
| Weekly schedule (Monday 03:17 UTC): Ubuntu security fixes, new `gh` and JDK patch releases | yes | `latest`, `sha-<commit>`, `YYYYMMDD` |
| Manual run (**Actions → Container image → Run workflow**) | yes | when run on `main` |

Every run lints the scripts in `container/` with shellcheck, executes the
image smoke test, then the bootstrap and the `--project` smoke test against the
checkout. The bootstrap installs the Android SDK inside the throwaway test
container, accepting the licences for that run as `quality.yml` does; nothing
of it reaches the published image. A manual run can also tick
*full_check* (adds `./gradlew check` and the gates) and *emulator_check*
(boots the emulator on the runner's KVM and starts the app). Nothing is
published unless every step passes.

## What the image does not contain

- **The Android SDK and the emulator:** their licence forbids redistribution;
  `foglietto-bootstrap` installs them into your home.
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
| `/dev/kvm not passed in` | Recreate the container with `--kvm` (airtight-box) or `--device /dev/kvm` (Podman) |
| `/dev/kvm is present but ... cannot open it` | Add `--group-add keep-groups` and check `ls -l /dev/kvm` on the host |
| `Wayland display reachable` fails | airtight-box: `airtight-box --gui-status foglietto`; after a new login, `airtight-box --restart foglietto` |
| The emulator dies during boot | Memory or pids limit; see [Android emulator](#android-emulator) |
| `this shell lacked JAVA_HOME ...` | You entered without the image environment; open a login shell (`bash -l`) |

## Changes from the old dev container

The VS Code dev container configuration (`.devcontainer/`, `DEVCONTAINER.md`)
was replaced by this setup:

- The image is now `ghcr.io/paolo-santucci/foglietto`;
  `foglietto-devcontainer` is no longer updated.
- The user is `dev` instead of `vscode`, without passwordless sudo, and the
  checkout is mounted at `/workspace` instead of `/workspaces/foglietto`.
- The Android SDK stays out of the image: `foglietto-bootstrap` installs it
  into `~/Android/Sdk`, in your persistent home, and `--with-emulator` adds
  the emulator and its system image. The emulator's runtime libraries are in
  the image.
- `GRADLE_USER_HOME` is no longer set: Gradle uses `~/.gradle` in your home.
- The Podman instructions keep SELinux on (`:Z`) instead of
  `--security-opt label=disable`.
