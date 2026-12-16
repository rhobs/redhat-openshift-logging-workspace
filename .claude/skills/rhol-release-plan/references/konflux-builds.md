# Konflux Build Identification (step 6b reference)

Identify the FBC builds and the eventrouter image for the release. Component and FBC builds live
in Konflux; dots in the stream become dashes in names. Prefer programmatic access via `oc`
(below); the UI is a JavaScript app and plain HTTP fetches of it return nothing.

## Programmatic access (preferred)

Requires the `oc` binary and an authenticated session. **Verify first:** run
`oc whoami` — if it errors, times out, or the current context points at another
cluster (e.g. `api.artc2023...` is the ART production cluster, **not** Konflux;
a stale kubeconfig may also point elsewhere), ask the user to run exactly:

```
oc login --web https://api.kflux-ocp-p01.7ayg.p1.openshiftapps.com:6443/
```

**Connection to the corporate VPN is required to complete the login** — API
timeouts during `oc login` or `oc whoami` usually mean the VPN is down.

All release artifacts live in the **`art-logging-tenant`** namespace.

- **Components:** `oc get components -n art-logging-tenant` — product components are prefixed
  `logging-<X-Y>` (e.g. `logging-6-5`); FBC components are prefixed `fbc-logging-<X-Y>`
  (e.g. `fbc-logging-6-5`).
- **Releases:** `oc get releases -n art-logging-tenant` — dev releases are prefixed
  `logging-<X-Y>` (e.g. `logging-6-5`); FBC stage releases are named per operator, like
  `fbc-ri-stage-logging-<X-Y>-cluster-logging-operator`
  (e.g. `fbc-ri-stage-logging-6-0-cluster-logging-operator`).

Inspect a single release's artifacts with `oc get release <name> -n art-logging-tenant -o yaml`
(or `-o json`) — the artifact list carries the image NVRs needed below, and the FBC builds'
results carry the image digests. Use `oc get <resource> <name> -o yaml` on any
component/release to see its full status, and check PipelineRuns
(`oc get pipelineruns -n art-logging-tenant`) to confirm builds succeeded.

Equivalent Konflux UI URLs (fallback or for handing the user a link; replace `X-Y`, e.g. `6-5`):

- Components: `https://konflux-ui.apps.kflux-ocp-p01.7ayg.p1.openshiftapps.com/ns/art-logging-tenant/applications/logging-<X-Y>/components`
- FBC: `https://konflux-ui.apps.kflux-ocp-p01.7ayg.p1.openshiftapps.com/ns/art-logging-tenant/applications/fbc-logging-<X-Y>/components`
- Releases: `https://konflux-ui.apps.kflux-ocp-p01.7ayg.p1.openshiftapps.com/ns/art-logging-tenant/applications/logging-<X-Y>/releases`

## Steps

1. **Check recent component builds** happened and were successful (PipelineRuns for the release,
   e.g. `logging-6.6`).
2. **Check recent staging releases** were successful and are **newer than the component builds**,
   comparing each component's builds against the staging releases (e.g. `logging-6-5` stage
   releases from `oc get releases`). This matters mostly for the **eventrouter** image — it is not
   part of the operators and thus the FBCs, so it must be mentioned separately in the release.
   Filter releases by name to find the relevant ones (e.g. names containing `event` for
   eventrouter releases). The last staging release was probably triggered by a bundle build
   (CLO or LO), unless the last change was to eventrouter.
3. **Pick the eventrouter candidate:** the most recent eventrouter release (found via the name
   filter above). Note the NVR for the eventrouter image from its release artifacts, e.g.
   `ose-logging-eventrouter-container-6.5.2-202608131800.p2.ge2c2ae9.assembly.stream.el9`.
4. **Check the FBC builds** for the release (e.g. `fbc-logging-6.6`). Each release targets one
   FBC run per supported OCP version per operator — the count varies by stream (logging 6.2
   covers 4.16–4.20, i.e. two groups of five runs / ten digests; older streams targeted four
   OCPs / eight digests). The operators build independently — one operator's group may be
   newer than the other's. Identify the latest successful **complete group** for each operator,
   one run per OCP. FBC component builds appear as snapshots named `fbc-logging-<X-Y>-<timestamp>-000`
   (plus suffixed variants like `...-000-qq` — legitimate, parse them like unsuffixed ones);
   each carries annotations `test.appstudio.openshift.io/result-image-url`
   (e.g. `...art-fbc:cluster-logging-operator-fbc-6.5.4-20261109224212.ocp4.20`, which names the
   operator, the assembly, and the OCP version) and a `build-pipelinerun` label naming the
   component. List them chronologically:
   `oc get snapshots -n art-logging-tenant --sort-by=.metadata.creationTimestamp`.
5. **Note the FBC IMAGE_DIGEST for each run.** Each FBC build records its image digest in the
   results section of the PipelineRun details. Programmatically it is the annotation
   `test.appstudio.openshift.io/result-image-digest` on the PipelineRun, and the same digest is
   carried on the build's snapshot alongside `result-image-url`
   (e.g. `sha256:ebf5812f36378b9eef6e3546e62d282fd81c60b8c0ab5aebecde7ff9733c234d`). Collect one
   digest per PipelineRun in each operator's latest successful complete group.
6. You now have one eventrouter image and **one FBC image digest per operator per OCP**. Append
   each digest to the repository to form the full image name:
   `quay.io/redhat-user-workloads/ocp-art-tenant/art-fbc@sha256:ebf5812f36378b9eef6e3546e62d282fd81c60b8c0ab5aebecde7ff9733c234d`

   As a cross-check, `rhol-zstream-validation`'s
   `scripts/find_fbc_builds.sh <version>` harvests exactly these digests (with per-operator
   completeness gates); read its result with
   `python3 .claude/skills/rhol-zstream-validation/scripts/lib/state.py <version> get builds`.

## Gotchas

- Never mix FBC runs from different groups — each operator's runs must come from the same
  latest successful group. **Exception (live-validated 6.2.15):** a group deliberately completed
  by an ART retrigger is legitimate — when one operator's group is missing one OCP's build, ART
  can retrigger just that branch (e.g. retrigger run `2aq0ai` completed the loki 4.16 FBC at
  16:46 while its batch-mates were built at ~09:30 the same day). Verify the retriggered run
  carries the SAME operator NVR/assembly as the group before accepting it.
- **Verifying digests on quay.io** (live-validated 2026-12-15): pull an anonymous bearer token
  first — `curl 'https://quay.io/v2/auth?service=quay.io&scope=repository:redhat-user-workloads/ocp-art-tenant/art-fbc:pull'`
  — then GET `https://quay.io/v2/redhat-user-workloads/ocp-art-tenant/art-fbc/manifests/sha256:<digest>`
  with `Authorization: Bearer <token>` and `Accept: application/vnd.oci.image.manifest.v1+json`.
  The path MUST include the `redhat-user-workloads/` namespace (the shorter `ocp-art-tenant/art-fbc`
  path 404s). Fresh art-fbc copies lag the art-images pushes by a few minutes — an initial 404 on
  a just-built digest is expected; retry before treating it as missing.
- Never use a staging release that is older than the component builds it should contain.
- FBC PipelineRuns are pruned quickly (only a handful retained) — read the digest from the
  results annotations while the runs are retained, or from the corresponding snapshots, which
  keep the digest annotation after run pruning. Do not fall back to `v<ocp>__operator_nvr__`
  tags: the release now ships digests, and tag-derived pullspecs are registry-unverified.
- Newer fbc component builds may exist than the newest stage release for that operator; if so,
  flag it in the 6c summary — they most likely re-pin the same operator NVR, but a newer operator
  build would change the digests.
- The Konflux UI is a JavaScript app: plain HTTP fetches return nothing. Use the `oc` programmatic
  access above, or ask the user to paste the digests/NVR from the UI.
