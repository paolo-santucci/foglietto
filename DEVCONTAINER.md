# Dev Container

Foglietto ships a prebuilt development container: one image with everything
needed to build, test and verify the shared Kotlin Multiplatform module and the
Android app. GitHub Actions builds it, tests it, and publishes it to GitHub
Container Registry:

```text
ghcr.io/paolo-santucci/foglietto-devcontainer:latest
```

It works with VS Code Dev Containers, GitHub Codespaces, the Dev Containers CLI,
Docker and Podman (rootless included).

> The iOS app is **not** covered: Xcode only runs on macOS. Inside the container
> you can build and test everything that `quality.yml` runs on Linux, which
> includes the shared module and its tests, the Android app and the structural
> gates in `tool/`.

- [What is in the image](#what-is-in-the-image)
- [Files](#files)
- [Quick start: VS Code + Docker](#quick-start-vs-code--docker)
- [GitHub Codespaces](#github-codespaces)
- [Dev Containers CLI](#dev-containers-cli)
- [Podman](#podman)
- [Plain `docker run`](#plain-docker-run)
- [Bootstrap script](#bootstrap-script)
- [Smoke tests](#smoke-tests)
- [Working in the container](#working-in-the-container)
- [How the image is built and published](#how-the-image-is-built-and-published)
- [Changing the image](#changing-the-image)
- [Troubleshooting](#troubleshooting)

## What is in the image

| Component | Version / detail | Why |
| --- | --- | --- |
| Base | Ubuntu 24.04, `linux/amd64` | Google ships the Android build tools for x86_64 Linux only |
| User | `vscode`, uid/gid 1000, passwordless `sudo` | Non-root work; matches VS Code and `podman --userns=keep-id` |
| JDK 17 | OpenJDK 17, default `JAVA_HOME` (`/usr/lib/jvm/java-17`) | The Gradle toolchain the build pins, and the JDK CI runs Gradle on |
| JDK 21 | OpenJDK 21 at `$JAVA_HOME_21` (`/usr/lib/jvm/java-21`) | Runs the Robolectric API 36 leg (see [below](#running-the-full-robolectric-matrix-jdk-21)) |
| Android SDK | `$ANDROID_HOME` = `/opt/android-sdk`: cmdline-tools `15859902`, `platform-tools`, `platforms;android-36`, `build-tools;36.0.0`; licences accepted | `compileSdk`/`targetSdk` 36, same pins as `quality.yml` |
| Gradle | 9.1.0 distribution pre-downloaded in `~/.gradle` | No 200 MB download on the first `./gradlew` |
| `git` | Ubuntu package | |
| `git-filter-repo` | Ubuntu package (`git filter-repo`) | History rewriting |
| `gh` | GitHub CLI from GitHub's official apt repository | |
| `vim` | Ubuntu package, also the default `core.editor` | |
| `ripgrep` | `rg` | |
| Other tools | `curl`, `wget`, `jq`, `zip`/`unzip`, `xz`, `shellcheck`, `python3`, `tree`, `less`, `nano`, `openssh-client`, `bash-completion` | Build scripts, the `tool/*.sh` gates, everyday use |
| Helpers | `foglietto-bootstrap`, `foglietto-smoke-test` on `PATH` | See below |

Environment variables set in the image: `JAVA_HOME`, `JAVA_HOME_17`,
`JAVA_HOME_21`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `GRADLE_USER_HOME`,
`LANG=C.UTF-8`. `~/.gradle/gradle.properties` contains
`org.gradle.java.installations.fromEnv=JAVA_HOME_17,JAVA_HOME_21` so Gradle
toolchains can find both JDKs.

By using the image you accept the
[Android SDK licence terms](https://developer.android.com/studio/terms), which
are accepted during the image build.

## Files

```text
.devcontainer/
  Dockerfile                 the image (build context = repository root)
  devcontainer.json          default: prebuilt image, Docker / Codespaces
  podman/devcontainer.json   prebuilt image, rootless Podman
  local/devcontainer.json    builds the Dockerfile locally instead of pulling
  emulator/devcontainer.json         Docker + /dev/kvm + emulator installed
  emulator-podman/devcontainer.json  rootless Podman + /dev/kvm + emulator installed
  bootstrap.sh               per-user set-up  → foglietto-bootstrap
  smoke-test.sh              health checks    → foglietto-smoke-test
.dockerignore                keeps the build context down to what the image needs
.github/workflows/devcontainer.yml   build → smoke test → publish to GHCR
```

When the repository has more than one `devcontainer.json`, VS Code asks which
one to use.

## Quick start: VS Code + Docker

Requirements: Docker Engine or Docker Desktop, VS Code with the
[Dev Containers](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.remote-containers)
extension. Give Docker at least 4 CPUs, 8 GB of RAM and about 15 GB of disk.

1. Clone the repository and open the folder in VS Code.
2. Run **Dev Containers: Reopen in Container** and pick **Foglietto**.
3. On first start VS Code pulls the image, creates the container and runs
   `bootstrap.sh --non-interactive` (see [Bootstrap script](#bootstrap-script)).
   The log ends with the smoke-test summary and a list of what is left to do by
   hand. Usually that is the git identity and `gh` login, if VS Code did not
   already copy your `~/.gitconfig` into the container.
4. Open a terminal in the container and finish the interactive steps:

   ```bash
   foglietto-bootstrap
   ```

5. Build:

   ```bash
   ./gradlew check
   ./gradlew :androidApp:assembleDebug
   ```

Gradle caches are kept in a Docker volume called `foglietto-gradle-cache`, so
rebuilding the container does not download dependencies again.

On Apple silicon the image runs under emulation (`--platform=linux/amd64`, done
by Rosetta in Docker Desktop). It works, but Gradle builds are slower than on
an x86_64 host.

## GitHub Codespaces

Create a codespace from the repository (**Code → Codespaces → Create
codespace**). Codespaces reads `.devcontainer/devcontainer.json`, pulls the
prebuilt image and runs the same bootstrap. Choose a machine with at least 4
cores and 8 GB of RAM (`hostRequirements` asks for that). `gh` is already
authenticated inside a codespace.

## Dev Containers CLI

Without VS Code, use the [Dev Containers CLI](https://github.com/devcontainers/cli):

```bash
npm install -g @devcontainers/cli

devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . bash        # a shell in the container
devcontainer exec --workspace-folder . ./gradlew check
```

Add `--config .devcontainer/local/devcontainer.json` to build the image from
the Dockerfile instead of pulling it.

## Podman

The image works with Podman, rootless included. The only difference from
Docker is the user mapping. Rootless Podman runs the container in a user
namespace, so without extra options the bind-mounted checkout would appear to
be owned by `root` (or `nobody`) inside the container. `vscode` could not write
to it, and files created in the container would get odd owners on the host.
`--userns=keep-id:uid=1000,gid=1000` maps **your** host user onto the image's
`vscode` user (uid 1000). The checkout is then writable, and everything the
container creates belongs to you on the host. This needs **Podman 4.3 or
later**.

### VS Code with Podman

1. Install Podman and tell the Dev Containers extension to use it. In VS Code
   settings (user settings, not the workspace):

   ```json
   "dev.containers.dockerPath": "podman"
   ```

   If you use `podman compose` elsewhere, also set
   `"dev.containers.dockerComposePath": "podman-compose"`. This container does
   not need it.

2. **Dev Containers: Reopen in Container**, then pick **Foglietto (Podman)**
   (`.devcontainer/podman/devcontainer.json`). It uses the same image as the
   default configuration and adds:

   - `--userns=keep-id:uid=1000,gid=1000`: the user mapping described above
   - `--security-opt=label=disable`: lets the container read bind mounts on
     SELinux hosts (Fedora, RHEL, CentOS Stream)
   - `updateRemoteUserUID: false`: keep-id already maps the uid, and VS Code's
     own remapping would undo it
   - `HOME=/home/vscode`

### Dev Containers CLI with Podman

```bash
devcontainer up \
  --docker-path podman \
  --workspace-folder . \
  --config .devcontainer/podman/devcontainer.json

devcontainer exec \
  --docker-path podman \
  --workspace-folder . \
  --config .devcontainer/podman/devcontainer.json \
  bash
```

### Plain `podman run`

From the repository root:

```bash
podman pull ghcr.io/paolo-santucci/foglietto-devcontainer:latest
podman volume create foglietto-gradle-cache

podman run --rm -it \
  --platform=linux/amd64 \
  --userns=keep-id:uid=1000,gid=1000 \
  --security-opt label=disable \
  -v "$PWD":/workspaces/foglietto \
  -v foglietto-gradle-cache:/home/vscode/.gradle \
  -w /workspaces/foglietto \
  ghcr.io/paolo-santucci/foglietto-devcontainer:latest \
  bash -l
```

Then, inside the container:

```bash
foglietto-bootstrap          # first time only; safe to run again
./gradlew check
```

Notes:

- **SELinux:** instead of `--security-opt label=disable` you can relabel the
  mount with `-v "$PWD":/workspaces/foglietto:Z`. This changes the SELinux
  label of your checkout on the host. Do not use `:Z` on your home directory.
- **Gradle volume:** a new named volume is filled with the image's
  `~/.gradle` the first time it is mounted, so the pre-downloaded Gradle
  distribution carries over. If an old volume ends up with the wrong owner,
  `foglietto-smoke-test` reports `GRADLE_USER_HOME ... not writable`. Remove it
  with `podman volume rm foglietto-gradle-cache` and start again.
- **Rootful Podman** (`sudo podman`) behaves like Docker: leave out
  `--userns=keep-id` (see [Plain `docker run`](#plain-docker-run)).
- **macOS / Windows:** Podman runs containers in a `podman machine` VM. Give it
  enough resources first:
  `podman machine init --cpus 4 --memory 8192 --disk-size 60` (or
  `podman machine set ...` on an existing machine). On Apple silicon the
  amd64 image runs under emulation. Enable Rosetta in the machine where your
  Podman version supports it, for speed.

### Building the image with Podman

The Dockerfile uses plain syntax (no BuildKit-only features), so Podman and
Buildah build it unchanged. The build context is the repository root:

```bash
podman build --platform=linux/amd64 \
  -f .devcontainer/Dockerfile \
  -t foglietto-devcontainer:local .
```

Use `foglietto-devcontainer:local` in place of the GHCR name in the commands
above.

## Plain `docker run`

```bash
docker run --rm -it \
  --platform=linux/amd64 \
  -v "$PWD":/workspaces/foglietto \
  -v foglietto-gradle-cache:/home/vscode/.gradle \
  -w /workspaces/foglietto \
  ghcr.io/paolo-santucci/foglietto-devcontainer:latest \
  bash -l
```

The container runs as `vscode` (uid 1000). On a Linux host where your uid is
not 1000, the checkout is not writable from the container. Use the
[Dev Containers CLI](#dev-containers-cli), which remaps `vscode` to your uid
(`updateRemoteUserUID`), or rootless Podman with keep-id. Docker Desktop on
macOS and Windows does not have this problem.

### Other ways of entering the container

Some tools start shells without the image's `ENV`: distrobox and toolbox
(which also use your host user and home directory), `su -`, `sudo -i`, SSH,
or `docker exec`/`podman exec` as a user other than `vscode`. For those
shells the image repeats its defaults in
`/etc/profile.d/10-foglietto-devcontainer.sh`: `JAVA_HOME`, `JAVA_HOME_17`,
`JAVA_HOME_21`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, the SDK directories on
`PATH`, and `LANG=C.UTF-8`. Login shells read the file, and so do
interactive bash shells through `/etc/bash.bashrc`. A value that is already
set is never overridden.

If a command runs without a shell (for example
`podman exec CONTAINER ./gradlew ...`), use `bash -lc '...'` or load the
file first:

```bash
. /etc/profile.d/10-foglietto-devcontainer.sh
```

`foglietto-smoke-test` and `foglietto-bootstrap` load it themselves. The
smoke test warns, naming the variables, when the calling shell did not have
them.

As a user other than `vscode`:

- Gradle uses `~/.gradle` in your own home directory, so the first build
  downloads the Gradle distribution.
- `/opt/android-sdk` is read-only unless your uid is 1000, so
  `foglietto-bootstrap --with-emulator` cannot add packages. Run
  `sudo chown -R "$(id -u)" /opt/android-sdk` if you have `sudo`.

## Bootstrap script

`.devcontainer/bootstrap.sh`, also on `PATH` as `foglietto-bootstrap`, handles
what an image must not or cannot contain. Every step checks first and changes
only what is missing, so the script is safe to re-run.

| Step | What it does | Why it is not in the image |
| --- | --- | --- |
| git `safe.directory` | Marks the checkout safe for git | The bind mount is owned by the host user; the path is only known at run time |
| git identity | Prompts for `user.name` / `user.email` if they are not set | Personal data |
| GitHub CLI | `gh auth login` + `gh auth setup-git` if not logged in; skipped when `GH_TOKEN`/`GITHUB_TOKEN` is set | A personal secret |
| `local.properties` | Creates it with `sdk.dir=$ANDROID_HOME` if missing. If it already points at another SDK (for example a host file from Android Studio on macOS), it is left alone and reported | Gitignored, per checkout |
| Gradle warm-up | `./gradlew help :shared:dependencies :androidApp:dependencies` downloads the plugins and Maven dependencies into the Gradle volume | Changes with every edit of `gradle/libs.versions.toml` |
| Emulator (optional) | `--with-emulator` installs `emulator` and `system-images;android-30;google_apis;x86_64` (the default of `tool/run_android.sh`) and checks `/dev/kvm` | About 2 GB, and useless without KVM |
| Smoke test | Runs `foglietto-smoke-test` at the end | |

Options:

```text
foglietto-bootstrap [--non-interactive | --interactive] [--with-emulator]
                    [--skip-gradle] [--skip-smoke-test]
                    [--smoke-level image|project|full] [--repo DIR]
```

`devcontainer.json` runs it as `bash .devcontainer/bootstrap.sh
--non-interactive`. In that mode it never prompts. It lists what is left as
`TODO` lines, and you finish those by running `foglietto-bootstrap` in a
terminal.

### What the bootstrap does not do

Release signing stays out of the container on purpose. The upload keystore and
the Play service account (`ANDROID_KEYSTORE_*`, `ANDROID_KEY_*`,
`PLAY_SERVICE_ACCOUNT_JSON_BASE64`) exist only as GitHub secrets for
`android-release.yml`. Without them `assembleRelease`/`bundleRelease` still
build, unsigned, exactly as on a fork (see `androidApp/build.gradle.kts`). If
you have to sign locally, export the four `ANDROID_KEYSTORE_PATH`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`
variables in your shell for that session only. Never write them into a file in
the repository.

## Smoke tests

`.devcontainer/smoke-test.sh`, also on `PATH` as `foglietto-smoke-test`, checks
that the environment is healthy. Each tool is actually exercised: for example,
`git filter-repo` rewrites a throwaway repository and the script checks that
the path is gone. The script reports every problem in one run, with the cause
and the fix, and exits non-zero if any check failed. Warnings do not fail the
run.

```bash
foglietto-smoke-test             # image only: no repository, no network
foglietto-smoke-test --project   # + the checkout, then assembleDebug + jvmTest
foglietto-smoke-test --full      # + ./gradlew check and the structural gates
```

| Level | Checks |
| --- | --- |
| image | non-root user, writable `HOME`, `sudo`, UTF-8 locale; `git`, `gh`, `git-filter-repo`, `vim`, `rg`, `curl`, `zip`/`unzip`, `jq`, `shellcheck`, `python3`, each one exercised (commit, history rewrite, search, headless edit, lint); JDK 17 and 21 compile and run a class, `JAVA_HOME` is 17; `ANDROID_HOME`, the three SDK packages, accepted licence, `adb`, `aapt2`, `d8`, `android.jar`; writable `GRADLE_USER_HOME`, Gradle 9.1.0 cached, toolchain configuration. `gh` not logged in is a warning |
| project | git can read the checkout (`safe.directory`), the checkout is writable, `local.properties` matches the container SDK and is untracked, the wrapper runs Gradle 9.1.0 on JDK 17, then `./gradlew :shared:jvmTest :androidApp:assembleDebug` and the APK exists |
| full | `./gradlew check`, `tool/m8_gate.sh` (which chains m1, m4, m5, m6 and m7) and `tool/sp_chrome_morph_gate.sh`, the same as `quality.yml` |

The `project` and `full` levels need network access the first time, to
download Maven dependencies.

## Working in the container

```bash
./gradlew check                        # what quality.yml runs
./gradlew :shared:jvmTest              # shared module only
./gradlew :androidApp:assembleDebug    # debug APK → androidApp/build/outputs/apk/debug/
bash tool/m8_gate.sh                   # Android structural gates (chains m1–m7)
```

### Running the full Robolectric matrix (JDK 21)

The Robolectric suites pin API 26 and 36. The API 36 sandbox needs Java 21, so
on JDK 17 Gradle runs only the API 26 leg and logs a warning (see
`shared/build.gradle.kts`). To run both legs, start Gradle on JDK 21. The code
still compiles with the JDK 17 toolchain:

```bash
./gradlew --stop
JAVA_HOME=$JAVA_HOME_21 ./gradlew check
```

### Running the app

The container has no display. Pick one:

- **Physical device over the network** (Android 11+, Wireless debugging):
  `adb pair HOST:PORT`, then `adb connect HOST:PORT`, then
  `bash tool/run_android.sh --serial HOST:PORT`.
- **Emulator on the host:** build in the container, then install from the
  host. The checkout is bind-mounted, so the APK is already on your machine:
  `adb install -r androidApp/build/outputs/apk/debug/androidApp-debug.apk`.
- **Emulator in the container** (Linux hosts with KVM only): see the next
  section.

### Android emulator in the container

The emulator needs hardware virtualisation, which the container gets from the
host's `/dev/kvm`. It works on **Linux hosts only**. Docker Desktop and
`podman machine` on macOS or Windows run containers in a VM that has no
`/dev/kvm` to pass on, so there use a physical device or an emulator on the
host instead (see above).

`--device=/dev/kvm` is an option of `docker run`/`podman run`. It is not in the
default configurations, because a container that asks for a missing device does
not start. Two ready-made configurations add it:

| Configuration | Use with |
| --- | --- |
| `.devcontainer/emulator/devcontainer.json`: **Foglietto (with Android emulator)** | Docker |
| `.devcontainer/emulator-podman/devcontainer.json`: **Foglietto (Podman, with Android emulator)** | Rootless Podman |

Both are the normal configuration plus `--device=/dev/kvm`. Their
`postCreateCommand` runs `foglietto-bootstrap --with-emulator`, which:

- installs the emulator's system libraries (`apt`);
- installs the `emulator` and `system-images;android-30;google_apis;x86_64`
  packages, about 2 GB;
- makes `/dev/kvm` usable by `vscode`;
- checks the result with `emulator -accel-check`.

**1. Check the host first:**

```bash
ls -l /dev/kvm      # must exist; note the mode and the group
groups              # with mode 0660, your user should be in that group (usually kvm)
```

If `/dev/kvm` is missing, enable virtualisation (VT-x/AMD-V) in the firmware
and load the module (`sudo modprobe kvm_intel` or `kvm_amd`). If your user is
not in the group:

```bash
sudo usermod -aG kvm "$USER"    # then log out and in again
```

**2. Start the container with the device.**

- **VS Code:** **Dev Containers: Reopen in Container** (or **Rebuild
  Container**), then pick one of the two configurations above.
- **Dev Containers CLI:**

  ```bash
  devcontainer up --workspace-folder . --config .devcontainer/emulator/devcontainer.json
  # Podman:
  devcontainer up --docker-path podman --workspace-folder . \
    --config .devcontainer/emulator-podman/devcontainer.json
  ```

- **`docker run`:** add `--device /dev/kvm` to the command in
  [Plain `docker run`](#plain-docker-run).
- **`podman run`:** add `--device /dev/kvm --group-add keep-groups` to the
  command in [Plain `podman run`](#plain-podman-run).

A container that already exists cannot gain a device. Recreate it (VS Code:
**Rebuild Container**).

**3. Install and run.** The emulator configurations already do the first
step:

```bash
foglietto-bootstrap --with-emulator   # emulator + system image + KVM check
bash tool/run_android.sh              # creates the AVD, boots it headless, installs and starts the app
```

How `/dev/kvm` access works in the container:

- **Docker** creates a private device node for the container, owned by the
  host's `kvm` group, which `vscode` is not in. The bootstrap makes that node
  accessible with `sudo chmod`. This changes only the container's copy of the
  device, not the host's.
- **Rootless Podman** passes the host's own node, so it cannot be changed from
  inside. `--group-add keep-groups` keeps your host groups (`kvm` included) in
  the container. This needs the **crun** runtime, the default on Fedora and in
  recent Podman releases. Check with `podman info --format
  '{{.Host.OCIRuntime.Name}}'`. With `runc` the option has no effect. On many
  distributions, Fedora among them, `/dev/kvm` is mode 0666, so plain
  `--userns=keep-id` is already enough.

Optional: if the host has a GPU render node, also pass `--device /dev/dri`.
`tool/run_android.sh` then uses `-gpu host`, which boots faster than software
rendering.

The emulator runs headless. `tool/run_android.sh` can mirror it with scrcpy
when a display is available; see `bash tool/run_android.sh --help`.

## How the image is built and published

`.github/workflows/devcontainer.yml`:

| Trigger | Builds and tests | Publishes |
| --- | --- | --- |
| Push to `main` touching `.devcontainer/**`, `.dockerignore`, the workflow, `gradle/wrapper/**` or `gradle/libs.versions.toml` | yes | `latest`, `sha-<commit>` |
| Pull request to `main` touching the same paths | yes | no |
| Weekly schedule (Monday 03:17 UTC): picks up Ubuntu security fixes and new `gh`/JDK patch releases | yes | `latest`, `sha-<commit>`, `YYYYMMDD` |
| Manual run (**Actions → Dev Container → Run workflow**); tick *full_check* to also run `./gradlew check` and the gates | yes | when run on `main` |

Steps:

1. Build the image with Buildx, using the GitHub Actions layer cache.
2. Run `foglietto-smoke-test` in the image.
3. Mount the checkout and run `foglietto-bootstrap --non-interactive
   --smoke-level project` (or `full`), so the image builds the debug APK and
   runs the shared tests the way a developer would.
4. Only if every step passed, push the image to
   `ghcr.io/paolo-santucci/foglietto-devcontainer`.

The image is labelled with `org.opencontainers.image.source`, so GHCR links the
package to this repository.

**One-off setup after the first publish:** GHCR can create a new package as
private. Open the package (**Profile → Packages → foglietto-devcontainer →
Package settings**) and set **Change visibility → Public**, so anyone can pull
it without logging in. While it is private, log in first:

```bash
# A classic personal access token with the read:packages scope
echo "$GHCR_TOKEN" | docker login ghcr.io -u YOUR_GITHUB_USER --password-stdin
echo "$GHCR_TOKEN" | podman login ghcr.io -u YOUR_GITHUB_USER --password-stdin
```

To use a specific build instead of `latest`, pin the tag in
`devcontainer.json`, for example
`ghcr.io/paolo-santucci/foglietto-devcontainer:sha-417de21`.

## Changing the image

1. Edit `.devcontainer/Dockerfile`. If a tool is added or a version changes,
   add a check for it in `.devcontainer/smoke-test.sh`.
2. Build and test locally:

   ```bash
   docker build --platform=linux/amd64 -f .devcontainer/Dockerfile -t foglietto-devcontainer:local .
   docker run --rm foglietto-devcontainer:local foglietto-smoke-test
   ```

   Or reopen VS Code with **Foglietto (build locally)**
   (`.devcontainer/local/devcontainer.json`).
3. Open a pull request. The workflow builds and tests the image without
   publishing it. Merging to `main` publishes it.

Keep the Android pins (`ANDROID_CMDLINE_TOOLS_VERSION`, `ANDROID_PLATFORM`,
`ANDROID_BUILD_TOOLS`) in step with `quality.yml`, `android-release.yml` and
`compileSdk` in the Gradle files. When the Gradle wrapper changes, also update
the `9.1.0` checks in `smoke-test.sh`. To pin the cmdline-tools download by
checksum, pass `--build-arg ANDROID_CMDLINE_TOOLS_SHA256=<sha256>` or set the
default in the Dockerfile. A mismatch then fails the build.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `fatal: detected dubious ownership in repository` | Run `foglietto-bootstrap`, which adds `safe.directory` |
| `Permission denied` writing to the checkout (Podman) | Rootless Podman without `--userns=keep-id:uid=1000,gid=1000`; use `.devcontainer/podman/devcontainer.json` or the `podman run` command above |
| `Permission denied` on SELinux hosts even with keep-id | Add `--security-opt label=disable` or mount with `:Z` |
| `SDK location not found` / sdk.dir points at `/Users/...` | A host `local.properties` is shared through the bind mount. Move it aside, then run `foglietto-bootstrap` |
| `GRADLE_USER_HOME ... not writable` | A Gradle volume created with another uid: `docker volume rm foglietto-gradle-cache` (or `podman volume rm ...`) and recreate the container |
| `denied` / `unauthorized` pulling from ghcr.io | The package is still private; make it public or `docker login ghcr.io` (see above) |
| `exec format error` or very slow builds on Apple silicon | The image is amd64-only; keep `--platform=linux/amd64` and enable Rosetta (Docker Desktop: *Use Rosetta for x86_64/amd64 emulation*) |
| Robolectric warns that only API 26 ran | Expected on JDK 17; see [the JDK 21 section](#running-the-full-robolectric-matrix-jdk-21) |
| `JAVA_HOME '<unset>'`, `ANDROID_HOME '<unset>'`, `sdkmanager not on PATH` | The shell was started without the image's `ENV` (distrobox, toolbox, `su -`, exec as another user). Use a login shell (`bash -l`) or `. /etc/profile.d/10-foglietto-devcontainer.sh`; see [Other ways of entering the container](#other-ways-of-entering-the-container). Images published before this fix do not have that file, so pull the latest image |
| `/dev/kvm is not in the container` | The container was started without `--device /dev/kvm`. Use an emulator configuration and recreate the container; see [Android emulator in the container](#android-emulator-in-the-container) |
| `/dev/kvm is present but vscode cannot open it` (Podman) | Add `--group-add keep-groups` (crun runtime) and put your host user in the `kvm` group |
| `sdkmanager could not install the emulator packages` | The lines under the error are `sdkmanager`'s own message. If you are not `vscode`, the SDK is read-only for you: the bootstrap then runs `sdkmanager` as `vscode` through `sudo`, or says what to do when there is no `sudo` |
| `WARNING: The SDK Manager CLI tool (sdkmanager) is deprecated` | Informational: Google is introducing the `android sdk` command. `sdkmanager` still works, and the warning is not an error |
| `postCreateCommand failed` when VS Code opens the container | The smoke test found a problem; the log shows which check failed and how to fix it. The container stays usable. Run `foglietto-smoke-test` again after fixing |
