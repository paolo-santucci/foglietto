#!/usr/bin/env bash
# tool/rerun_unacquired_runs.sh — re-run CI runs that never got a runner
#
# When GitHub has no free runner (macOS above all) it cancels the job after some
# minutes with the annotation "The job was not acquired by Runner …" and the run
# turns red without having started. This script re-runs those runs, and only
# those. .github/workflows/rerun-unacquired.yml calls it every 30 minutes.
#
# It looks at the failed runs, created in the last LOOKBACK_HOURS, of the
# workflows in WATCHED_WORKFLOWS, and re-runs the failed jobs of a run when ALL
# of these hold:
#   - the run does not publish: it was not started from a v* tag, and none of
#     its deploy/publish/release jobs was due to run (a skipped one is fine);
#   - it has had fewer than MAX_RERUNS re-runs (run_attempt starts at 1);
#   - its commit is still the head of its branch or, for a pull_request run, of
#     an open pull request;
#   - every job that is neither successful nor skipped has the annotation.
# It prints one line per run: re-run, or the reason it was skipped.
#
# WATCHED_WORKFLOWS lists the workflows with macOS jobs. The Linux-only ones
# (quality, android-release, container) do not suffer the shortage, and the last
# two also publish. tool/test_rerun_unacquired_runs.sh fails when a workflow with
# a macOS job is missing from the list.
#
# Environment:
#   GITHUB_REPOSITORY  owner/name (required)
#   GH_TOKEN           token for gh
#   DRY_RUN            true: only report, re-run nothing (default false)
#   LOOKBACK_HOURS     default 24
# Needs gh, jq and GNU date. Try it with:
#   DRY_RUN=true GITHUB_REPOSITORY=paolo-santucci/foglietto bash tool/rerun_unacquired_runs.sh
#
# Exit 1 when GitHub could not be read or a re-run was refused; the other runs
# are still examined.

set -euo pipefail

WATCHED_WORKFLOWS=(ios.yml device-preview.yml)
MAX_RERUNS=3
NO_RUNNER='The job was not acquired by Runner'
PUBLISHING_JOB='^(deploy|publish|release)'

repo="${GITHUB_REPOSITORY:?set it to owner/name}"
dry_run="${DRY_RUN:-false}"
case "$dry_run" in
    true | false) ;;
    *)
        echo "DRY_RUN must be true or false, not '$dry_run'" >&2
        exit 2
        ;;
esac
since=$(date -u -d "${LOOKBACK_HOURS:-24} hours ago" +%Y-%m-%dT%H:%M:%SZ)

# The checks below answer 0 (yes), 1 (no) or 2 (GitHub could not be read), so
# that an API error is never reported as a rule.

# is_current <event> <branch> <sha>
is_current() {
    local json ref
    if [[ "$1" == pull_request ]]; then
        json=$(gh api "repos/$repo/pulls?state=open&per_page=100") || return 2
        jq -e --arg sha "$3" 'any(.[]; .head.sha == $sha)' >/dev/null <<<"$json" || return 1
    else
        # matching-refs answers [] for a deleted branch, where branches/ is a 404.
        ref=$(jq -rn --arg b "$2" '$b | @uri') || return 2
        json=$(gh api "repos/$repo/git/matching-refs/heads/$ref") || return 2
        jq -e --arg ref "refs/heads/$2" --arg sha "$3" \
            'any(.[]; .ref == $ref and .object.sha == $sha)' >/dev/null <<<"$json" || return 1
    fi
}

# publishes <jobs-json>
publishes() {
    jq -e --arg re "$PUBLISHING_JOB" \
        'any(.jobs[]; .conclusion != "skipped" and (.name | test($re; "i")))' >/dev/null <<<"$1"
}

# never_acquired <jobs-json>: at least one job did not succeed, and none of
# those ever got a runner.
never_acquired() {
    local ids id json
    ids=$(jq -r '.jobs[] | select(.conclusion != "success" and .conclusion != "skipped") | .id' <<<"$1") || return 2
    [[ -n "$ids" ]] || return 1
    for id in $ids; do
        json=$(gh api "repos/$repo/check-runs/$id/annotations?per_page=100") || return 2
        jq -e --arg m "$NO_RUNNER" 'any(.[]; .message | startswith($m))' >/dev/null <<<"$json" || return 1
    done
}

# examine <event> <branch> <sha> <attempt> <run-id>: prints the outcome and
# returns 1 on an error.
examine() {
    local event="$1" branch="$2" sha="$3" attempt="$4" id="$5" jobs rc

    if [[ "$event" != pull_request && "$branch" == v[0-9]* ]]; then
        echo "skipped: started from a version tag, publishing stays manual"
        return 0
    fi
    if ((attempt > MAX_RERUNS)); then
        echo "skipped: already re-run $((attempt - 1)) times"
        return 0
    fi

    rc=0
    is_current "$event" "$branch" "$sha" || rc=$?
    case "$rc" in
        0) ;;
        1)
            echo "skipped: its commit is no longer the head of a branch or open pull request"
            return 0
            ;;
        *)
            echo "ERROR: could not read the current head"
            return 1
            ;;
    esac

    if ! jobs=$(gh api "repos/$repo/actions/runs/$id/jobs?filter=latest&per_page=100"); then
        echo "ERROR: could not read the jobs"
        return 1
    fi
    if publishes "$jobs"; then
        echo "skipped: it has a publishing job, which stays manual"
        return 0
    fi

    rc=0
    never_acquired "$jobs" || rc=$?
    case "$rc" in
        0) ;;
        1)
            echo "skipped: at least one job failed for another reason"
            return 0
            ;;
        *)
            echo "ERROR: could not read the annotations"
            return 1
            ;;
    esac

    if [[ "$dry_run" == true ]]; then
        echo "would be re-run (dry run)"
    elif gh api -X POST "repos/$repo/actions/runs/$id/rerun-failed-jobs" >/dev/null; then
        echo "re-run, attempt $((attempt + 1))"
    else
        echo "ERROR: GitHub refused the re-run"
        return 1
    fi
}

echo "Failed runs of ${WATCHED_WORKFLOWS[*]} since $since (dry run: $dry_run)"
status=0
for workflow in "${WATCHED_WORKFLOWS[@]}"; do
    if ! runs=$(gh api "repos/$repo/actions/workflows/$workflow/runs?status=failure&per_page=100&created=%3E%3D$since"); then
        echo "::error::$workflow: could not read the runs"
        status=1
        continue
    fi
    rows=$(jq -r '.workflow_runs[] | [.id, .event, .head_branch, .head_sha, .run_attempt] | @tsv' <<<"$runs")
    if [[ -z "$rows" ]]; then
        echo "$workflow: no failed runs"
        continue
    fi
    while IFS=$'\t' read -r id event branch sha attempt; do
        label="$workflow run $id ($event, $branch, ${sha:0:7}, attempt $attempt)"
        if outcome=$(examine "$event" "$branch" "$sha" "$attempt" "$id" </dev/null); then
            echo "$label: $outcome"
        else
            echo "::error::$label: $outcome"
            status=1
        fi
    done <<<"$rows"
done
exit "$status"
