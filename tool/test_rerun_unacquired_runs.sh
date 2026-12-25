#!/usr/bin/env bash
# tool/test_rerun_unacquired_runs.sh — tests for tool/rerun_unacquired_runs.sh
#
# Runs the script against a fake `gh`, one case per rule, and checks which run
# ids it re-runs and what it logs. No network and no token.
# Run from the repo root: bash tool/test_rerun_unacquired_runs.sh
#
# Same idioms as the gates (tool/m8_gate.sh): PASS/FAIL counters, result() and
# finish(); exit 0 only when every case passes. Needs jq.

set -uo pipefail

PASS=0
FAIL=0
SCRIPT="tool/rerun_unacquired_runs.sh"
WORKFLOW=".github/workflows/rerun-unacquired.yml"
NO_RUNNER="The job was not acquired by Runner of type hosted even after multiple attempts"
CAPACITY="Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times."

result() {
    local label="$1"
    local status="$2"
    local detail="${3:-}"
    if [[ "$status" == "ok" ]]; then
        echo "  PASS: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL: $label${detail:+ — $detail}" >&2
        FAIL=$((FAIL + 1))
    fi
}

finish() {
    echo ""
    echo "=== rerun_unacquired_runs tests: $PASS passed, $FAIL failed ==="
    if [[ "$FAIL" -gt 0 ]]; then
        exit 1
    fi
    exit 0
}

[[ -f "$SCRIPT" ]] || { echo "Run from the repo root" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The fake gh serves the files of $FAKE and records every call. A URL that
# contains $FAKE_FAIL answers with an error.
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
if [[ -n "${FAKE_FAIL:-}" && "$*" == *"$FAKE_FAIL"* ]]; then
    echo "gh: Server Error (HTTP 500)" >&2
    exit 1
fi
case "$*" in
    "api -X POST repos/o/r/actions/runs/"*"/rerun-failed-jobs") echo '{}' ;;
    "api repos/o/r/actions/workflows/"*"/runs?"*)
        name="${2#*/workflows/}"
        cat "$FAKE/runs-${name%%/*}" 2>/dev/null || echo '{"workflow_runs":[]}'
        ;;
    "api repos/o/r/actions/runs/"*"/jobs?"*) id="${2#*/runs/}"; cat "$FAKE/jobs-${id%%/*}" ;;
    "api repos/o/r/check-runs/"*"/annotations"*) id="${2#*/check-runs/}"; cat "$FAKE/annotations-${id%%/*}" ;;
    "api repos/o/r/git/matching-refs/heads/"*) cat "$FAKE/refs" ;;
    "api repos/o/r/pulls?state=open"*) cat "$FAKE/pulls" ;;
    *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"

# ---------------------------------------------------------------------------
# new_case: run 7 of ios.yml, a push to main at commit abc, first attempt, whose
#   two macOS jobs never got a runner. Each case changes what it needs to.
# set_run <event> <branch> <attempt> [workflow]
# set_jobs "<id> <name> <conclusion>"...
# annotate <job-id> <message>...
# set_heads <branch-sha> <pull-request-sha>
# ---------------------------------------------------------------------------
new_case() {
    FAKE=$(mktemp -d "$tmp/case.XXXXXX")
    export FAKE
    unset FAKE_FAIL
    set_run push main 1
    set_jobs "1 build_ios cancelled" "2 test_ios cancelled" "3 deploy_testflight skipped"
    annotate 1 "$NO_RUNNER" "$CAPACITY"
    annotate 2 "$NO_RUNNER"
    set_heads abc other
}

set_run() {
    rm -f "$FAKE"/runs-*
    jq -n --arg e "$1" --arg b "$2" --argjson a "$3" \
        '{workflow_runs: [{id: 7, event: $e, head_branch: $b, head_sha: "abc", run_attempt: $a}]}' \
        > "$FAKE/runs-${4:-ios.yml}"
    BRANCH="$2"
}

set_jobs() {
    printf '%s\n' "$@" \
        | jq -Rn '{jobs: [inputs | capture("^(?<id>[0-9]+) (?<name>.+) (?<conclusion>[a-z_]+)$") | .id |= tonumber]}' \
        > "$FAKE/jobs-7"
}

annotate() {
    local id="$1"
    shift
    jq -n '[$ARGS.positional[] | {message: .}]' --args "$@" > "$FAKE/annotations-$id"
}

set_heads() {
    jq -n --arg b "refs/heads/$BRANCH" --arg s "$1" \
        '[{ref: ($b + "-2"), object: {sha: "abc"}}, {ref: $b, object: {sha: $s}}]' > "$FAKE/refs"
    jq -n --arg s "$2" '[{head: {sha: "zzz"}}, {head: {sha: $s}}]' > "$FAKE/pulls"
}

# expect <label> <re-run ids, or none> <text in the log> [exit status]
#   DRY and FAIL_ON set DRY_RUN and FAKE_FAIL for this case.
expect() {
    local label="$1" want="$2" text="$3" want_rc="${4:-0}" log rc got
    log=$(PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=o/r DRY_RUN="${DRY-false}" \
        FAKE_FAIL="${FAIL_ON:-}" bash "$SCRIPT" 2>&1)
    rc=$?
    got=$(sed -n 's|^api -X POST repos/o/r/actions/runs/\([0-9]*\)/rerun-failed-jobs$|\1|p' "$FAKE/calls" 2>/dev/null | paste -sd' ' -)
    if [[ "${got:-none}" != "$want" ]]; then
        result "$label" fail "re-run: ${got:-none}, expected: $want. Log: $log"
    elif [[ "$rc" -ne "$want_rc" ]]; then
        result "$label" fail "exit $rc, expected $want_rc. Log: $log"
    elif ! grep -qF -- "$text" <<<"$log"; then
        result "$label" fail "'$text' not in the log: $log"
    else
        result "$label" ok
    fi
}

echo "[1] runs that never got a runner are re-run ..."
new_case
expect "push to main" 7 "run 7 (push, main, abc, attempt 1): re-run, attempt 2"

new_case
set_run pull_request topic/x 1
set_heads other abc
expect "open pull request" 7 "re-run, attempt 2"

new_case
set_run workflow_dispatch topic/x 1
set_heads abc other
expect "manual run on a branch" 7 "re-run, attempt 2"

new_case
set_jobs "1 build_ios cancelled" "2 test_ios success" "3 deploy_testflight skipped"
annotate 2 "Node.js 20 is deprecated"
expect "one job without a runner, the other successful" 7 "re-run, attempt 2"

new_case
set_run pull_request topic/x 1 device-preview.yml
set_jobs "1 iOS simulator cancelled" "2 Android emulator success"
set_heads other abc
expect "device-preview.yml" 7 "device-preview.yml run 7"

echo "[2] any other failure is left alone ..."
new_case
annotate 1 "Process completed with exit code 65."
annotate 2 "Process completed with exit code 1."
expect "every job really failed" none "skipped: at least one job failed for another reason"

new_case
annotate 2 "Process completed with exit code 65."
expect "one job without a runner, one really failed" none "skipped: at least one job failed for another reason"

new_case
annotate 2 "The operation was canceled."
expect "one job cancelled by hand" none "skipped: at least one job failed for another reason"

new_case
annotate 2
expect "a job without annotations" none "skipped: at least one job failed for another reason"

new_case
annotate 2 "Log: $NO_RUNNER"
expect "annotation that only quotes the message" none "skipped: at least one job failed for another reason"

new_case
set_jobs "1 build_ios success" "3 deploy_testflight skipped"
expect "no unsuccessful job" none "skipped: at least one job failed for another reason"

echo "[3] only the current commit is re-run ..."
new_case
set_heads def abc
expect "main has moved on" none "skipped: its commit is no longer the head"

new_case
echo '[]' > "$FAKE/refs"
expect "deleted branch" none "skipped: its commit is no longer the head"

new_case
set_run pull_request topic/x 1
set_heads abc def
expect "pull request updated or closed" none "skipped: its commit is no longer the head"

echo "[4] at most three re-runs ..."
new_case
set_run push main 3
set_heads abc other
expect "third re-run" 7 "re-run, attempt 4"

new_case
set_run push main 4
set_heads abc other
expect "no fourth re-run" none "skipped: already re-run 3 times"

echo "[5] runs that publish stay manual ..."
new_case
set_run push v1.0.0-rc.20261223 1
set_heads abc other
expect "version tag" none "skipped: started from a version tag"

new_case
set_run workflow_dispatch v1.0.0 1
set_heads abc other
expect "manual run on a version tag" none "skipped: started from a version tag"

new_case
set_jobs "1 build_ios cancelled" "3 deploy_testflight cancelled"
annotate 3 "$NO_RUNNER"
expect "publishing job without a runner" none "skipped: it has a publishing job"

new_case
set_run pull_request v2-editor 1
set_heads other abc
expect "a pull request branch named like a tag is not one" 7 "re-run, attempt 2"

echo "[6] dry run ..."
new_case
DRY=true expect "re-runs nothing and says so" none "would be re-run (dry run)"
if grep -q -- '-X' "$FAKE/calls"; then
    result "sends no write request" fail
else
    result "sends no write request" ok
fi

new_case
DRY=yes expect "an unclear DRY_RUN stops the script" none "DRY_RUN must be true or false" 2

echo "[7] errors are reported, not taken for a rule ..."
new_case
FAIL_ON=matching-refs expect "head not readable" none "ERROR: could not read the current head" 1
new_case
FAIL_ON=/jobs expect "jobs not readable" none "ERROR: could not read the jobs" 1
new_case
FAIL_ON=/annotations expect "annotations not readable" none "ERROR: could not read the annotations" 1
new_case
FAIL_ON=rerun-failed-jobs expect "re-run refused" 7 "ERROR: GitHub refused the re-run" 1
new_case
set_run pull_request topic/x 1 device-preview.yml
set_heads other abc
FAIL_ON=workflows/ios.yml expect "one workflow not readable, the next still examined" 7 "ios.yml: could not read the runs" 1

echo "[8] only failed runs of the last 24 hours are requested ..."
new_case
expect "nothing else to do" 7 "re-run"
created=$(sed -n 's|.*workflows/ios.yml/runs?status=failure&.*created=%3E%3D\(.*\)$|\1|p' "$FAKE/calls")
age=$(($(date +%s) - $(date -d "${created:-now}" +%s)))
if ((age >= 86400 && age < 86460)); then
    result "status=failure and created in the last 24 hours" ok
else
    result "status=failure and created in the last 24 hours" fail "created: '$created'"
fi

echo "[9] the workflow and the list of watched workflows ..."
watched=$(sed -n 's/^WATCHED_WORKFLOWS=(\(.*\))$/\1/p' "$SCRIPT")
while IFS= read -r file; do
    if [[ " $watched " == *" ${file##*/} "* ]]; then
        result "${file##*/} has a macOS job and is watched" ok
    else
        result "${file##*/} has a macOS job and is watched" fail "add it to WATCHED_WORKFLOWS in $SCRIPT"
    fi
done < <(grep -lE '^[^#]*macos-' .github/workflows/*.yml)

permissions=$(awk '/^permissions:/ { on = 1; next } on && /^[^ ]/ { exit } on && NF { print $1 $2 }' "$WORKFLOW" | sort | paste -sd' ' -)
if [[ "$permissions" == "actions:write checks:read contents:read pull-requests:read" ]]; then
    result "minimal permissions" ok
else
    result "minimal permissions" fail "found: $permissions"
fi
if grep -q 'secrets\.' "$WORKFLOW"; then
    result "no secrets" fail
else
    result "no secrets" ok
fi
if grep -qF "run: bash $SCRIPT" "$WORKFLOW"; then
    result "calls the script" ok
else
    result "calls the script" fail
fi

finish
