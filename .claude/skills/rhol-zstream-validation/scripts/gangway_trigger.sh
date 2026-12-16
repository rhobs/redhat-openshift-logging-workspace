#!/usr/bin/env bash
# Trigger the z-stream QE prow jobs through the Gangway CI API and record
# the executions in the run state.
#
# Usage: gangway_trigger.sh <target> [--pin-fbcs] <job-name> [<job-name> ...]
#
#   <target>    z-stream version used for state, e.g. 6.2.14
#   --pin-fbcs  pin each job to the candidate FBC builds: derive the job's
#               OCP version from its name (…-release-4.20-…), look up the
#               matching cluster-logging-operator and loki-operator digests
#               in builds[-1], and POST the runbook-documented custom-FBC
#               payload (pod_spec_options.envs with
#               MULTISTAGE_PARAM_OVERRIDE_LOGGING_CLO_CUSTOM_ART_FBC and
#               …_LOKI_CUSTOM_ART_FBC) so CI tests the exact candidate.
#               $FBC_IMAGE_REPO overrides the pullspec repository prefix.
#   <job-name>  verbatim prow job names. The CALLER enforces the job-table
#               policy (references/job-table.md: curated only — halt on an
#               unknown target, never guess a name); this wrapper fires
#               exactly what it is given.
#
# Token (never echoed, never recorded in state): $CI_API_TOKEN (the token
# itself) or $CI_API_TOKEN_FILE (path to a file holding it) — the core-ci
# login token (oc login https://api.master.ci.devcluster.openshift.com:6443
# --web; oc whoami -t), which also serves gcsweb and the deck.
#
# Per job: POST /v1/executions/<job-name> with the body
# {"job_execution_type":"1"} (floating tags) or, with --pin-fbcs, the
# custom-FBC payload above — the runbook-documented shapes. The POST
# response's job_url is always EMPTY —
# gangway_poll.sh resolves it by polling. The trigger appends one batch to
# the state's `gangway` key (a list of batches, like `builds`; the current
# batch is the LAST one) with one {job, execution_id, job_status, job_url,
# complete} entry per job. On a mid-loop failure the PARTIAL batch is
# recorded before exiting (every entry carries complete: false, so a
# resumed run can tell a partial batch from a full one) — already-triggered
# executions stay observable, but a re-run RE-FIRES them: check the deck
# for orphaned runs before retrying. The failure itself is recorded under
# `failures` and the wrapper exits nonzero.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE="$SKILL_DIR/scripts/lib/state.py"
GANGWAY_API_BASE="${GANGWAY_API_BASE:-https://gangway-ci.apps.master.ci.devcluster.openshift.com}"
STATE_DIR="${ZSTREAM_STATE_DIR:-.zstream-validation}"
# -m invocation: lib/http.py shadows the stdlib http package as a plain script.
export PYTHONPATH="$SKILL_DIR${PYTHONPATH:+:$PYTHONPATH}"

target="${1:?usage: gangway_trigger.sh <target> [--pin-fbcs] <job-name> [<job-name> ...]}"
shift
if [[ ! "$target" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "gangway_trigger.sh: version must look like 6.2.14 (got '$target')" >&2
    exit 64
fi
PIN_FBCS=""
if [ "${1:-}" = "--pin-fbcs" ]; then
    PIN_FBCS=1
    shift
fi
if [ "$#" -eq 0 ]; then
    echo "gangway_trigger.sh: at least one job name is required" >&2
    exit 64
fi

state() {
    python3 "$STATE" --state-dir "$STATE_DIR" "$@"
}

record_failure() {  # record_failure <error-message> — token must never appear here
    local error_json
    error_json="$(python3 -c 'import json, sys; print(json.dumps(sys.stdin.read()))' <<<"$1")"
    state "$target" record failures \
        "{\"phase\": \"ci\", \"command\": \"gangway_trigger.sh $target\", \"error\": $error_json}" || true
}

record_batch() {  # append the current (full or partial) batch to state
    local batch_json
    batch_json="$(printf '%s\n' "${batch_entries[@]}" | python3 -c 'import json, sys; print(json.dumps([json.loads(line) for line in sys.stdin if line.strip()]))')"
    state "$target" record gangway "$batch_json"
}

abort() {  # abort <error-message>: record the failure AND any partial batch, then exit 1
    record_failure "$1"
    if [ "${#batch_entries[@]}" -gt 0 ]; then
        if record_batch; then
            echo "gangway_trigger.sh: recorded the partial batch — ${#batch_entries[@]} job(s) already triggered (a re-run RE-FIRES them; check the deck for orphaned runs first)" >&2
        else
            echo "gangway_trigger.sh: WARNING: could not record the partial batch — ${#batch_entries[@]} job(s) already triggered but NOT in state" >&2
        fi
    fi
    exit 1
}

token=""
if [ -n "${CI_API_TOKEN:-}" ]; then
    token="$CI_API_TOKEN"
elif [ -n "${CI_API_TOKEN_FILE:-}" ]; then
    if [ ! -r "$CI_API_TOKEN_FILE" ]; then
        echo "gangway_trigger.sh: CI_API_TOKEN_FILE is not readable: $CI_API_TOKEN_FILE" >&2
        exit 1
    fi
    token="$(tr -d '[:space:]' <"$CI_API_TOKEN_FILE")"
fi
if [ -z "$token" ]; then
    cat >&2 <<'EOF'
gangway_trigger.sh: no CI token.
Set CI_API_TOKEN to your core-ci login token (oc whoami -t, after
oc login https://api.master.ci.devcluster.openshift.com:6443 --web), or
CI_API_TOKEN_FILE to the path of a file containing it.
EOF
    exit 1
fi

# POST one job; sets the globals http_status and body. The job name goes in
# the URL PATH (runbook-documented shape: POST /v1/executions/<job-name> —
# never a job_name field). The Bearer header goes in via a curl config on
# stdin (-K -) so the token never appears in the process arguments.
gangway_post() {  # gangway_post <job-name> <payload-json>
    response="$(curl -sS --max-time 60 -K - -X POST "$GANGWAY_API_BASE/v1/executions/$1" \
        -H "Content-Type: application/json" -d "$2" -w '\n%{http_code}' \
        <<< "header = \"Authorization: Bearer $token\"")"
    http_status="${response##*$'\n'}"
    body="${response%$'\n'*}"
}

# Build the custom-FBC payload for one job from builds[-1]; prints the JSON
# on stdout, errors on stderr + nonzero when the job's OCP cannot be derived
# or no matching build exists (deterministic — abort, never fall back to
# floating tags silently).
pin_payload_for() {  # pin_payload_for <job> <builds-json>
    python3 - "$1" "$2" <<'PY'
import json, os, re, sys
job, builds_json = sys.argv[1], sys.argv[2]
m = re.search(r'release-(\d+\.\d+)-', job)
if not m:
    sys.stderr.write(
        "cannot derive the OCP version from job name '%s' — pinning needs an "
        "old-style name (...-release-4.20-...); trigger it without --pin-fbcs "
        "or pin manually\n" % job)
    sys.exit(1)
ocp = m.group(1)
batches = json.loads(builds_json)
builds = batches[-1] if batches else []
repo = os.environ.get("FBC_IMAGE_REPO",
                      "quay.io/redhat-user-workloads/ocp-art-tenant/art-fbc")
want = {"cluster-logging-operator": None, "loki-operator": None}
for b in builds:
    if b.get("ocp") == ocp and b.get("package") in want and want[b["package"]] is None:
        d = b.get("digest", "")
        if not d.startswith("sha256:"):
            sys.stderr.write("build digest for %s ocp %s is not sha256:-prefixed: %r\n"
                             % (b.get("package"), ocp, d))
            sys.exit(1)
        want[b["package"]] = "%s@%s" % (repo, d)
missing = sorted(p for p, v in want.items() if v is None)
if missing:
    sys.stderr.write("no build in builds[-1] for ocp %s (missing: %s) — run the "
                     "builds phase first\n" % (ocp, ", ".join(missing)))
    sys.exit(1)
print(json.dumps({
    "job_execution_type": "1",
    "pod_spec_options": {"envs": {
        "MULTISTAGE_PARAM_OVERRIDE_LOGGING_CLO_CUSTOM_ART_FBC":
            want["cluster-logging-operator"],
        "MULTISTAGE_PARAM_OVERRIDE_LOGGING_LOKI_CUSTOM_ART_FBC":
            want["loki-operator"],
    }},
}))
PY
}

batch_entries=()
builds_json=""
if [ -n "$PIN_FBCS" ]; then
    builds_json="$(state "$target" get builds)" \
        || abort "could not read the builds batch from state for pinning"
fi

for job in "$@"; do
    payload='{"job_execution_type":"1"}'
    if [ -n "$PIN_FBCS" ]; then
        if ! payload="$(pin_payload_for "$job" "$builds_json")"; then
            abort "could not build the pinned-FBC payload for $job"
        fi
        echo "    pinning to candidate FBCs (ocp-matched digests from builds[-1])" >&2
    fi
    echo ">>> triggering $job" >&2
    if ! gangway_post "$job" "$payload"; then
        abort "curl POST failed for $job"
    fi
    if ! verdict="$(printf '%s' "$body" | python3 -m scripts.lib.gangway classify "$http_status")"; then
        abort "could not classify the gangway POST response for $job (HTTP $http_status)"
    fi
    case "$verdict" in
        ok) ;;
        auth-fail)
            abort "gangway rejected the token (HTTP $http_status) for $job"
            ;;
        *)
            abort "gangway POST error (HTTP $http_status) for $job: $body"
            ;;
    esac
    if ! fields="$(printf '%s' "$body" | python3 -m scripts.lib.gangway fields)"; then
        abort "no execution id in the gangway POST response for $job: $body"
    fi
    # Unit separator: bash read collapses empty IFS-whitespace fields, and
    # job_url is always empty in a POST response.
    IFS=$'\x1f' read -r exec_id job_status job_url <<<"$fields"
    echo "    execution $exec_id ($job_status)" >&2
    batch_entries+=("$(python3 -c 'import json, sys; print(json.dumps({"job": sys.argv[1], "execution_id": sys.argv[2], "job_status": sys.argv[3], "job_url": sys.argv[4], "complete": False}))' \
        "$job" "$exec_id" "$job_status" "$job_url")")
done

if ! record_batch; then
    record_failure "failed to record the gangway batch in state"
    exit 1
fi
echo "gangway_trigger.sh: triggered $# job(s) for $target (job_url resolves on poll)" >&2
