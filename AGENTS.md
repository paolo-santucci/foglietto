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
