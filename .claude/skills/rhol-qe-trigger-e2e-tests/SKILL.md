---
name: rhol-qe-trigger-e2e-tests
description: >
  Use when the user asks to trigger, kick off, or run the QE e2e integration tests
  (prow jobs) for a Red Hat OpenShift Logging release verification — e.g. "trigger the
  e2e jobs for 6.5", "run the release e2e tests", "kick off QE integration for 6.6".
  Authenticates to the CI cluster via CLI only (no console/SSO interaction), obtains
  the CI token, triggers the matching prow jobs through the gangway API,
  resolves each job's URL, and reports job IDs and URLs in a table.
---

# rhol-qe-trigger-e2e-tests

Trigger the RHOL QE e2e integration prow jobs for release verification via the
GANGWAY API, using only command-line authentication.

## Role

You are a release engineer kicking off QE e2e verification for a RHOL release. You
trigger the correct set of prow jobs for the requested release stream, confirm each
trigger succeeded, and give the user a list of job IDs and URLs they can watch.

## Inputs

- **release version** (required) — the logging release stream, e.g. `6.5`, `6.6`.
  Accept forms like "6.6", "logging 6.0", "the 6.5 release". Map to the job list below.
- **job name** (optional) — if the user names a specific prow job, trigger only it.
- **all streams** — if the user asks for "all jobs" or does not name a version, ask
  which stream(s) they want; do not trigger every stream by default.

If the requested version has no entry in the job table below, stop and tell the user
the job names are unknown for that stream — do not guess or construct job names.

## Important constraints

- **Never interact with the web console or SSO.** Every manual step that mentions the
  console has a CLI equivalent in this skill — use it.
- **Never print or persist the CI token** in files, reports, or command output
  shown to the user beyond what `oc`/`curl` inherently display. Keep it in a shell
  variable for the session only.
- **Triggering jobs is an outward-facing action.** Before the first POST, state which
  jobs you are about to trigger and how many, and get the user's go-ahead if the
  request was anything less than an explicit "trigger them".

## Prerequisites

- `oc` — authenticated (or authable) against the CI cluster
  `api.master.ci.devcluster.openshift.com` as the user's own Red Hat SSO identity.
  Any SSO user can trigger jobs through gangway with their own token; no shared
  secret or group membership is needed
  ([CI docs](https://docs.ci.openshift.org/how-tos/triggering-prowjobs-via-rest/)).
- `curl`, `jq`

## Instructions

### Step 0 — Find a working CI login

All console/SSO steps from the manual procedure are replaced by this step. Try every
CLI avenue to find a working login yourself before asking the user for anything.

1. Try the current `oc` login:
   ```sh
   oc whoami --show-server 2>/dev/null
   ```
   If the server is `https://api.master.ci.devcluster.openshift.com:6443` and `oc
   whoami` succeeds, use it as-is.
2. If logged into a different cluster or not logged in, look for a CI login the user
   may already have: a kubeconfig context for the CI cluster
   (`oc config get-contexts -o name | grep master-ci`), or a kubeconfig file whose
   `server:` points at `api.master.ci.devcluster.openshift.com` (e.g.
   `grep -l "master.ci.devcluster" ~/.kube/*`, and known workspace files like
   `art.kubeconfig`).
   For each candidate, try:
   ```sh
   oc --context <context> whoami      # or: KUBECONFIG=<path> oc whoami
   ```
   A candidate works if `oc whoami` prints a user. Use the same `--context` or
   `KUBECONFIG` in Step 1.
3. Only if no candidate works (CI login tokens expire, so an old login often fails
   with `Unauthorized`), ask the user to log in themselves in this session:
   > Please type `! oc login --web https://api.master.ci.devcluster.openshift.com:6443`
   > (it opens your browser for Red Hat SSO — the one manual step that has no
   > CLI-only source).
   Then redo item 1. Do not attempt to guess or reuse tokens found elsewhere on disk.

### Step 1 — Get the CI token

The token is the user's own core-ci login token (one token serves gangway, gcsweb, and the deck):

```sh
CI_API_TOKEN=$(oc whoami -t)   # with the --context or KUBECONFIG from Step 0
```

- Verify it is non-empty before continuing; abort with a clear message if it is.
- Check that gangway accepts it before the first trigger. This lookup is read-only:
  it asks for an execution ID that does not exist, so no job starts.
  ```sh
  curl -sS -o /dev/null -D - \
    -H "Authorization: Bearer ${CI_API_TOKEN}" \
    "https://gangway-ci.apps.master.ci.devcluster.openshift.com/v1/executions/00000000-0000-0000-0000-000000000000" \
    | grep -i -E '^(HTTP|grpc-message)'
  ```
  A `grpc-message: ... not found` header means gangway accepted the token. HTTP 403
  with no `grpc-message` (the body is an HTML "Log In" page) means it did not — the
  token is from the wrong cluster or expired: redo Step 0, item 3.

### Step 2 — Trigger the jobs

Two trigger modes, per the QE runbook: **floating tags** (default — the job
tests whatever the catalog currently serves) or **custom ART FBC** (pin the
job to exact candidate builds).

**Floating tags** — POST with the bare payload:

```sh
curl -sS -X POST \
  -d '{"job_execution_type": "1"}' \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${CI_API_TOKEN}" \
  "https://gangway-ci.apps.master.ci.devcluster.openshift.com/v1/executions/${PROW_JOB_NAME}"
```

**Custom ART FBC** — use when the user asks to test specific builds (e.g. a
release candidate). Pin BOTH operators via the two gangway env vars, using
the pullspecs matching the job's OCP version (each prow job targets one OCP;
digest pullspecs `art-fbc@sha256:…` work and are exact — prefer them when
the candidate is digest-pinned):

```sh
CLO_FBC_IMAGE="quay.io/redhat-user-workloads/ocp-art-tenant/art-fbc@sha256:<clo digest for this job's OCP>"
LOKI_FBC_IMAGE="quay.io/redhat-user-workloads/ocp-art-tenant/art-fbc@sha256:<loki digest for this job's OCP>"

JSON_PAYLOAD=$(jq -n \
  --arg key1 "MULTISTAGE_PARAM_OVERRIDE_LOGGING_CLO_CUSTOM_ART_FBC" --arg value1 "$CLO_FBC_IMAGE" \
  --arg key2 "MULTISTAGE_PARAM_OVERRIDE_LOGGING_LOKI_CUSTOM_ART_FBC" --arg value2 "$LOKI_FBC_IMAGE" \
  '{ "job_execution_type": "1", "pod_spec_options": { "envs": { ($key1): $value1, ($key2): $value2 } } }')

curl -sS -X POST \
  -d "${JSON_PAYLOAD}" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${CI_API_TOKEN}" \
  "https://gangway-ci.apps.master.ci.devcluster.openshift.com/v1/executions/${PROW_JOB_NAME}"
```

- Only the two documented env-var keys above exist — do not invent others;
  the API ignores or rejects unknown fields.
- Job names that carry no OCP version (the new openshift-logging-e2e-tests
  repo names don't) have no per-OCP pullspec to pin — ask the user which
  OCP's FBCs to use rather than guessing.

- Trigger jobs one at a time and record each response (job_id, job_url).
- Run these from a single shell session so `CI_API_TOKEN` stays in scope; re-run
  Step 1 if the session was reset.
- If a POST returns HTTP 403 with an HTML "Log In" page, the token has expired — redo
  Steps 0–1.
- On other failures that look like infra or cluster-provisioning problems (5xx,
  timeouts), retry the POST once for that job. If it fails again, report it and move
  on to the other jobs — one failed trigger does not block the rest.

### Step 3 — Resolve job URLs

If a response has an empty `job_url`, fetch it by job_id:

```sh
curl -sS -X GET \
  -H "Authorization: Bearer ${CI_API_TOKEN}" \
  "https://gangway-ci.apps.master.ci.devcluster.openshift.com/v1/executions/${job_id}"
```

Parse the `job_url` from the response.

### Step 4 — Report

Present a table and nothing else needs committing:

| Job | Job ID | URL |
|-----|--------|-----|
| `periodic-ci-…-f999-logging` | 12345 | https://… |

Then state plainly: which jobs triggered successfully, which failed to trigger (with
the error), and that re-triggering a failed job is safe. Do not monitor or poll job
status unless asked.

## Prow job table

Logging 6.0:
- periodic-ci-openshift-openshift-tests-private-release-4.14-amd64-nightly-openshift-logging-6.0-gcp-ipi-sdn-fips-f60-logging
- periodic-ci-openshift-openshift-tests-private-release-4.16-amd64-stable-openshift-logging-6.0-azure-ipi-oidc-amd-f14-logging
- periodic-ci-openshift-openshift-tests-private-release-4.17-multi-stable-openshift-logging-6.0-aws-ipi-proxy-sts-mixarch-f14-logging

Logging 6.2:
- periodic-ci-openshift-openshift-tests-private-release-4.17-multi-stable-openshift-logging-6.2-aws-ipi-arm-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.18-multi-stable-openshift-logging-6.2-azure-ipi-arm-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.19-amd64-stable-openshift-logging-6.2-gcp-ipi-proxy-oidc-amd-f999-logging

Logging 6.5:
- periodic-ci-openshift-openshift-tests-private-release-4.20-arm64-stable-openshift-logging-6.5-azure-ipi-arm-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.21-multi-stable-openshift-logging-6.5-gcp-ipi-arm-fips-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.22-multi-nightly-openshift-logging-6.5-aws-ipi-amd-f999-logging

Logging 6.6:
- periodic-ci-openshift-openshift-tests-private-release-4.21-arm64-stable-openshift-logging-6.6-azure-ipi-arm-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.22-multi-stable-openshift-logging-6.6-gcp-ipi-arm-fips-f999-logging
- periodic-ci-openshift-openshift-tests-private-release-4.23-multi-nightly-openshift-logging-6.6-aws-ipi-amd-f999-logging

Logging 6.6 (new E2E repo, split clo/loki):
- periodic-ci-openshift-eng-openshift-logging-e2e-tests-main-amd64-stable-openshift-logging-6.6-aws-ipi-f14-logging-clo
- periodic-ci-openshift-eng-openshift-logging-e2e-tests-main-amd64-stable-openshift-logging-6.6-aws-ipi-f14-logging-loki

## Pinning jobs to specific ART-built FBC and images

Documented (was TBD): the gangway payload accepts
`pod_spec_options.envs` with `MULTISTAGE_PARAM_OVERRIDE_LOGGING_CLO_CUSTOM_ART_FBC`
and `MULTISTAGE_PARAM_OVERRIDE_LOGGING_LOKI_CUSTOM_ART_FBC` — see Step 2's
custom-FBC mode. Pin per-OCP pullspecs matching each job; digest form is exact.

## Common mistakes

- **Using the console** — the manual procedure's SSO/clipboard steps exist only as
  background; this skill is CLI-only.
- **Writing the token to a file** — keep `$(oc whoami -t)` in a shell variable; never
  write it to a file or echo it into a report.
- **Retrying non-infra failures** — only infra/provisioning-looking failures warrant a
  re-trigger; auth errors mean the token is stale, and 4xx validation errors mean the
  job name is wrong (check the table).
- **Guessing job names for an unlisted release stream** — stop and ask.
