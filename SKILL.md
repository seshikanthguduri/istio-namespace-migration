# Skill: Migrate production workloads to Istio one namespace at a time

## What this skill does

Moves an organization's production workloads into an Istio service
mesh gradually, namespace by namespace and cluster by cluster, with no
migration outage, and ends with mesh-wide STRICT mTLS. It packages the
approach documented in `docs/migration-plan.md` as an ordered,
repeatable procedure with guardrails, verification checks, and
rollback steps.

## Two reading paths

This skill is written for two audiences, and each has its own path
through this one document:

- **Platform operator path:** you run the migration. Read the whole
  document: prerequisites, guardrails, the full procedure,
  verification checks, rollback. Start at "Prerequisites" below.
- **Developer path:** your namespace is being migrated and you want to
  know what it means for your application. Read "The developer path"
  section below. It covers what changes for your namespace, the few
  things you need to do, what you can check yourself, and what to do
  if something looks wrong. The case for why this is low effort and
  low risk for your team is in `docs/migration-plan.md`, in the
  section "The developer's case".

## When to use it (trigger conditions)

Use this skill when any of these is true:

- A platform team is adopting Istio (or moving to a new Istio version)
  on clusters that already run production workloads.
- mTLS must be enforced across services, but callers outside the mesh
  still exist and cannot all move at once.
- Multiple product teams share clusters, so a flag day migration is
  not acceptable.
- Canary releases, traffic mirroring, or other routing behavior must
  keep working during the migration.

Do not use it for a greenfield cluster with no running workloads;
there, enroll everything from the start and begin at STRICT.

## Prerequisites

- A conformant Kubernetes cluster (EKS, GKE, AKS, or self-managed).
  Platform specific setup is in `docs/platform-notes.md`.
- Istio installed with istioctl or Helm. A mesh-wide
  PeerAuthentication object exists in `istio-system`.
- An internal container registry. Workloads must not pull from public
  registries (see Guardrails).
- Secrets delivered by External Secrets Operator from the
  organization's secret engine, not stored in plain manifests (see
  Guardrails).
- Dashboards and alerts reading sidecar telemetry, or a plan to add
  them before the first namespace migrates.
- An inventory habit: every namespace has a named owning team.

## Guardrails (apply at every step)

1. **Images:** manifests reference only the internal registry. The
   registry name is a single placeholder to substitute per
   environment. No `docker.io` or other public registry references.
   Enforce at admission where possible (image policy).
2. **Secrets:** no secret values in manifests or values files.
   Workloads read Kubernetes Secrets created by External Secrets
   Operator from the chosen secret engine (Vault is the worked
   example; AWS Secrets Manager and others swap in by changing only
   the ClusterSecretStore).
3. **Scope:** change one namespace at a time, one cluster at a time.
   Never enroll two namespaces in the same change.
4. **Timing:** workloads restart only at their own release windows.
   No forced restarts to meet a migration schedule.
5. **Policy order:** mesh PERMISSIVE first, STRICT last. Never flip
   the mesh to STRICT while any workload or caller is unaccounted for.
6. **Generic manifests:** production manifests contain no platform
   specific APIs. Platform specifics live in platform notes and marked
   templates only.

## Procedure

### Phase 0: platform preparation

1. Confirm the mesh CA and trust domain; for multi-cluster, confirm
   they are consistent across clusters before anything migrates.
2. Install Istio. Apply the stage 1 mesh policy
   (`policy/stage-1-permissive/`): PeerAuthentication `default` in
   `istio-system`, mode PERMISSIVE.
3. Confirm the image guardrail and the secrets pattern are live
   (internal registry reachable, ESO syncing a test secret).
4. Build the caller inventory skeleton: for each namespace, its owning
   team and the callers that will never join the mesh.

### Phase 1: per cluster, per namespace (repeat)

For each cluster, and inside it for each namespace, in the order
agreed with the owning teams:

5. Engage the owning team. Agree the window and the validation owner.
6. Prepare the namespace. Drain it only if its configuration is being
   rebuilt; otherwise leave workloads running.
7. Enroll the namespace: label it `istio-injection=enabled` (or the
   revision label under a managed add-on).
8. Migrate workloads one at a time at their release windows. Each
   workload restarts once and gains its sidecar. Set its
   DestinationRule TLS mode to `ISTIO_MUTUAL` explicitly.
9. Run the verification checks (below) for the namespace before
   starting the next one.

### Phase 2: optional early STRICT for ready teams

10. A team that finishes early may apply a namespace level
    PeerAuthentication set to STRICT for its own namespace
    (`policy/namespace-override/`), or a workload level policy for a
    single workload. Verify the override behaves (checks below).

### Phase 3: soak

11. With every namespace in the cluster migrated, soak in PERMISSIVE.
    Watch for unexplained connection failures. Complete the non-mesh
    caller inventory and give every entry an owner and a decision:
    migrate, exempt with a targeted policy, or retire.

### Phase 4: the STRICT flip (per cluster)

12. As its own change, with its own approval and window, apply the
    stage 2 mesh policy (`policy/stage-2-strict/`): the same
    PeerAuthentication object with mode STRICT.
13. Run the full verification checks. Confirm meshed callers still
    work and non-mesh callers fail in the ways the inventory predicted.

## Verification checks

At each stage, confirm:

- Sidecar present: every pod in an enrolled namespace shows 2 of 2
  containers ready, and `istioctl proxy-config` reads the workload's
  proxy without error.
- Under PERMISSIVE: a plaintext call from a non-mesh client to a
  migrated service succeeds; an mTLS call from a meshed client
  succeeds.
- With a namespace override at STRICT: plaintext into that namespace
  fails while plaintext into a PERMISSIVE namespace still succeeds.
- After the mesh STRICT flip: plaintext from any non-mesh client
  fails; mTLS from meshed clients succeeds; canary weights and mirror
  rules behave as configured.
- No new 503s or error budget burn attributable to the migration.

`scripts/verify.sh` in this repo automates these checks for the demo
stages (baseline, permissive, override, workload, strict).

## Rollback

- **Workload:** roll back the workload's release; it returns without a
  sidecar if the namespace label is removed first, or keep the sidecar
  and revert the workload's own config if the issue is local.
- **Namespace:** remove the injection label, roll the workloads,
  confirm sidecars are gone and traffic is clean.
- **Namespace or workload policy:** delete the overriding
  PeerAuthentication; the mesh default applies again within seconds.
- **STRICT flip:** reapply the stage 1 policy to return the mesh to
  PERMISSIVE, then re-check every caller that adapted to STRICT.
  Treat this as an incident path, not a routine step.

## Definition of done

- Every namespace enrolled, every workload running with a sidecar.
- PERMISSIVE soak clean; caller inventory signed off.
- Mesh PeerAuthentication at STRICT, per cluster, via its own change.
- Exceptions (namespace or workload policies) documented with owners.
- Rollback tested at least once on a non-critical namespace.

## The developer path

Read this if your namespace is being migrated. The platform team runs
the procedure above. This section is your side of it.

### What changes for your namespace

- Your pods gain a second container, the sidecar proxy. Your
  application container does not change: same image, same ports, same
  configuration. All traffic to and from your pods passes through the
  sidecar, which is what makes encryption and traffic control possible
  without touching your code.
- Your service keeps its name and address. Callers reach you exactly
  as before.
- Your pods use a little more CPU and memory (the sidecar's share).
  The platform team sizes this; if your resource limits are tight,
  tell them before your window.

### What you need to do

1. Agree a release window with the platform team. Your workloads pick
   up the sidecar when they restart for that release, and only then.
2. Ship your release as usual. No code changes, no new libraries, no
   manifest changes on your side beyond anything the platform team
   hands you in advance (for most teams: nothing).
3. Watch your own service during the window: your normal dashboards
   and alerts. If your error rate moves, say so in the migration
   channel right away. You are the first to know, and the checks are
   built to pause on your word.

### What you can verify yourself

Two or three commands tell you almost everything:

```bash
kubectl get pods -n <your-namespace>
```

Look at the READY column. `2/2` means the sidecar is there. `1/1`
means the pod has not picked it up yet.

```bash
kubectl exec -n <your-namespace> deploy/<your-app> -c istio-proxy -- \
  curl -s localhost:15000/ready
```

A short JSON reply with `"LIVE"` means your sidecar is running and
connected to the control plane. (If your platform team disabled the
admin interface, skip this and use the first command plus
`istioctl proxy-config` below.)

```bash
istioctl proxy-config routes deploy/<your-app> -n <your-namespace>
```

This lists the routes your sidecar knows about. If a service you call
is missing here, that is worth reporting, with this output attached.

And the simplest end to end check: call your own service the way your
callers do, and call one service you depend on. If both behave as they
did before the window, your migration worked.

### What to do if something looks wrong

- **Do not debug the mesh yourself for more than a few minutes.** Note
  the time, the failing call (source, destination, what you expected),
  and tell the platform team in the migration channel. Rollback is
  their job and it is quick.
- The usual suspects, so you can describe symptoms well: calls failing
  with connection resets right after the mesh went STRICT usually mean
  a caller without a sidecar (the platform team's inventory missed
  one, and that is on the inventory, not on you). A single route
  misbehaving while others work usually means a routing rule for that
  service, not your deployment.
- Rollback for your namespace is a label change plus a restart of your
  workloads. Nothing about it touches your code or your data, and you
  can ask for it at any point in your window.

## References

- Full plan and rationale: `docs/migration-plan.md`
- Image and secret guardrails: `docs/guardrails.md`
- Per-platform prerequisites: `docs/platform-notes.md`
- Beginner walkthrough of the demo: `docs/getting-started.md`
- What was actually run and verified: `docs/validation.md`
