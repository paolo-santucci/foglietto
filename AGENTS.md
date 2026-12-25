# Instructions for coding agents

## Development container

The development environment is the image `ghcr.io/paolo-santucci/foglietto`
(`container/`, guide `CONTAINER.md`), built by the rules in
`container/common/RULES.md`. When you work inside it:

- Run `foglietto-bootstrap` once per container (idempotent; it never needs
  root) and `foglietto-smoke-test` when the environment seems broken. Use
  `--project` to include the checkout, `--full` for what CI runs.
- There is **no sudo**. Never try to obtain root, add packages at run time or
  disable SELinux; if a package or tool is missing, change
  `container/Containerfile` and say so.
- Never accept a licence on the user's behalf (`--accept-…` flags): ask.
- Never store tokens, keys or personal data in the repository, the image or
  logs.

In a cloud session (Claude Code on the web) you are outside the container:
create it with Docker as described in `CONTAINER.md`, "Cloud". It works without
the Android SDK; to see the app, use the `Device preview` workflow below.

When you change the container:

- Follow `container/common/RULES.md`: names, layout, required packages,
  what goes in the image and what in the bootstrap.
- **Never edit `container/common/`**: it is a submodule. Common changes go to
  `paolo-santucci/common-container`, then the submodule is updated.
- Keep `CONTAINER.md` in sync in the same commit (sections and tables listed
  in `RULES.md`, section 12) and `README.md`'s container section.
- Before committing: `shellcheck container/*.sh`, `bash -n` on every
  changed script, and parse `.github/workflows/container.yml` as YAML.
- The `Container image` workflow is the proof: an image change is done when
  it is green on the pull request. Report the run; do not claim checks you
  did not run.

Android apps: the user runs them on the windowed emulator of the
`android-dev-support` distrobox. Never run this repository's scripts or
builds in that box. You run the app yourself on the **headless emulator in
this container** (`CONTAINER.md`, "Android emulator"):

```bash
android-headless start                 # boots foglietto_api30, prints emulator-5554
bash tool/run_android.sh --serial emulator-5554   # build, install, launch
android-headless screenshot /tmp/screen.png       # then look at the PNG
android-headless stop                  # when you are done
```

It needs `/dev/kvm`: if `android-headless start` reports none, say that the
box must be recreated with `--kvm`; do not try to work around it.

## Looking at the app on a device (Device preview)

Without `/dev/kvm` there is no emulator, and iOS builds need macOS. To see or
operate the app, use the `Device preview` workflow
(`.github/workflows/device-preview.yml`): GitHub-hosted runners build the app,
run one [Maestro](https://docs.maestro.dev) flow on the Android emulator and on
an iOS simulator, and return screenshots, the view hierarchy and logs. It is a
batch run, not a live session: write the whole interaction first, then read
what happened. Expect 15 to 30 minutes, so plan a flow that answers several
questions at once.

1. **Write the flow** as a `.yaml` file under `.maestro/`, starting from
   `.maestro/preview.yaml` (keep `appId: ${APP_ID}`). Select elements by
   visible text or accessible name; do not add test hooks to the app for it.
   Add `takeScreenshot: <name>` after every step you want to see. Commit and
   push it. A pull request that changes `.maestro/**`, `device-preview/**` or
   the workflow runs the default flow, `.maestro/preview.yaml`, by itself.
2. **Dispatch** any other flow on your branch (`target`: `both`, `android` or
   `ios`):

   ```sh
   gh api -X POST repos/paolo-santucci/foglietto/actions/workflows/device-preview.yml/dispatches \
     -f ref=<branch> -f 'inputs[target]=both' -f 'inputs[flow]=.maestro/<flow>.yaml'
   ```

3. **Find the run**, and check that `head_sha` is your commit. Look again
   after several minutes; do not poll in a loop.

   ```sh
   gh api 'repos/paolo-santucci/foglietto/actions/workflows/device-preview.yml/runs?branch=<branch>&per_page=1' \
     --jq '.workflow_runs[0] | [.id, .head_sha, .status, .conclusion] | @tsv'
   gh api repos/paolo-santucci/foglietto/actions/runs/<run-id>/jobs \
     --jq '.jobs[] | [.id, .name, .status, .conclusion] | @tsv'
   ```

4. **Extract the screenshots** from the job log, then open and look at them:

   ```sh
   gh api repos/paolo-santucci/foglietto/actions/jobs/<job-id>/logs > job.log
   awk '/^[^ ]+ -----BEGIN DEVICE PREVIEW PNG/ { name = $0; sub(/^.*PNG (android|ios) /, "", name); sub(/-----$/, "", name)
          gsub(/\//, "_", name); out = name ".b64"; next }
        /^[^ ]+ -----END DEVICE PREVIEW PNG/ { close(out); out = ""; next }
        out != "" { sub(/^[^ ]+ /, ""); print > out }' job.log
   for f in *.b64; do openssl base64 -d -in "$f" -out "${f%.b64}"; done
   ```

   The step "Print the accessible text of the last screen" lists the names a
   flow can select. The artifacts `device-preview-android` and
   `device-preview-ios` hold everything.
5. **Report what you saw**, with the run URL and the commit. A failed,
   cancelled or timed-out run is not a look at the app, and a hosted emulator
   or simulator is not a physical device.

The common parts live in
[`paolo-santucci/common-device-preview`](https://github.com/paolo-santucci/common-device-preview):
change them there, then update the commit pinned in the workflow.

## Red runs that never started

A job with the annotation "The job was not acquired by Runner" did not fail:
GitHub had no free runner. `.github/workflows/rerun-unacquired.yml` re-runs such
runs every 30 minutes, up to three times, on `main` and on open pull requests
(rules: `tool/rerun_unacquired_runs.sh`). Do not change code or push a commit to
get another run. Runs from `v*` tags publish and stay manual: ask the user.
When you change the script, run `bash tool/test_rerun_unacquired_runs.sh`.
