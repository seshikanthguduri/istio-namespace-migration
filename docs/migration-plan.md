# Migrating Production Workloads to Istio, One Namespace at a Time

A rollout plan for moving an organization's production workloads into an
Istio service mesh without a flag day, without a migration outage, and
without breaking the callers that are not in the mesh yet. The companion
demo in this repo runs the same sequence on a local cluster so the plan
can be shown, not just described.

## The approach in one line

Do not enable the mesh everywhere at once. Migrate one namespace at a
time, cluster by cluster, with the owning team engaged for each
namespace, and flip mTLS to STRICT globally only after every workload
is inside the mesh.

## Platform scope

The production target this plan was written against is **Amazon
EKS**. The demo and tests in this repo run on **kind**. The approach
is platform agnostic: everything in the sequence below uses standard
Kubernetes and Istio APIs only, so the same plan and the same
manifests run on EKS, GKE, AKS, and self-managed clusters. What
changes per platform is the plumbing at the edges (internal registry,
identity for the secrets operator, cluster creation), never the
rollout. Per-platform prerequisites are in `docs/platform-notes.md`,
and the portability claim is exercised by the test suite (see
`evidence/02-portability-check.txt`).

## The feature case: what the mesh buys the organization

A platform team does not migrate to a mesh for its own sake. The
features that justify the work, in the order product teams usually feel
them:

- **Encrypted, authenticated service to service traffic.** mTLS with
  workload identity replaces a flat network where any pod can call any
  pod and prove nothing about who it is. For organizations with
  compliance obligations, this is usually the deciding feature.
- **Traffic control that lives with the platform, not the code.**
  Canary releases, A/B splits, retries, timeouts, and traffic mirroring
  become configuration on the route, not a library every team has to
  adopt and keep current in every language.
- **One telemetry shape for every service.** Metrics, logs, and traces
  come from the sidecar in a consistent format, so dashboards and
  alerts work the same way for a Java service and a Go service.
- **Policy at the platform layer.** Authorization rules about which
  workload may call which workload are enforced by the mesh, reviewed
  in one place, and applied uniformly.
- **Safer platform change.** Because these controls are configuration,
  a bad change is a config rollback, not a redeploy of every service.

The catch is the migration itself. Turning on a mesh changes how every
packet in the platform moves. That is why the rollout below is staged
the way it is: the features arrive namespace by namespace, and the one
irreversible step is saved for last.

## The developer's case

This is the case the platform team makes to product teams, because the
migration only works if product teams agree to it. The proof points,
from the application developer's point of view:

- **One restart, at your own release window.** Your workloads pick up
  the sidecar when they restart for a release you were already
  shipping. There is no separate migration restart and no
  platform-imposed schedule.
- **No code changes.** No new libraries, no SDK, no configuration
  change in your application. The sidecar is added by the platform at
  pod level. Your image is untouched.
- **No manifest changes on your side.** The enrollment is a namespace
  label the platform team applies. Anything else you might need (a
  DestinationRule for a service you own) is prepared with you in
  advance, and for most teams there is nothing.
- **Nothing breaks mid-migration.** The mesh runs PERMISSIVE until the
  very end, so your service can be called by migrated and unmigrated
  callers alike, and you can call services in either state. Your
  migration does not depend on your neighbors going first, or after
  you.
- **Rollback is a label change.** If anything looks wrong in your
  window, removing the namespace label and restarting returns your
  workloads to exactly how they ran before. No code or data is
  involved.
- **You can check it yourself.** Two or three commands show whether
  your pods have sidecars and whether your sidecar is healthy. The
  developer path in `SKILL.md` lists them.

The honest costs, stated up front so the case stays credible: your
pods carry the sidecar's CPU and memory share, long-lived connections
drain on the restart, and the final STRICT flip can break callers
nobody inventoried. The plan handles the first by sizing, the second
by window choice, and the third by making the inventory a gating step
with named owners. What a product team is being asked for, in total,
is one agreed window and attention during it.

## How downtime is minimized

The plan has no migration outage. The mechanisms that keep it that way:

- **Workloads pick up sidecars only at their own release windows.** A
  workload gets its sidecar when it restarts for its next normal
  release. The platform team never force-restarts a product team's
  workload mid-cycle to meet a migration schedule.
- **One planned restart per workload.** The restart that adds the
  sidecar is the same restart the release was going to do anyway. From
  the team's point of view, the release notes gain one line.
- **PERMISSIVE mode during the whole migration.** While the mesh-wide
  policy is PERMISSIVE, a workload with a sidecar and a workload
  without one can still talk. Nothing breaks because a neighbor
  migrated first.
- **New releases carry the change, old releases do not.** At any moment
  mid-migration, the fleet is a mix, and the mix is safe by design.
- **The known exception: long-lived connections.** Streaming,
  websocket, and long-lived gRPC connections drain when a pod restarts.
  Workloads with those patterns are scheduled into low-traffic windows,
  and their teams are told plainly, in advance.

## How this scales to an organization

An organization is not one cluster and one team. It is many product
teams, many namespaces, and usually several clusters. The plan scales
along three axes:

- **Per team:** every namespace has an owning team. Migration order is
  agreed with the teams, not announced at them. The platform team runs
  the pattern; the product team owns its window and its validation.
- **Per cluster:** the full sequence (engage, enroll, migrate, soak)
  runs inside one cluster and completes there before the next cluster
  starts. Lessons from cluster one change the runbook for cluster two.
- **Per organization:** standards are shared (the policy staging, the
  validation checks, the definition of done), while timing stays local
  to each team and cluster. The only global act is the last one: the
  STRICT flip, and even that is per cluster, gated on that cluster
  being fully migrated.

```mermaid
flowchart TB
    subgraph ORG["Organization rollout"]
        direction TB
        P0["Phase 0: platform prep<br/>mesh CA and trust domain agreed<br/>telemetry reading sidecar data<br/>runbook and checks written"]
        subgraph C1["Cluster 1"]
            C1A["Engage teams, agree namespace order"]
            C1B["Migrate namespaces one at a time"]
            C1C["PERMISSIVE soak"]
            C1D["STRICT flip for cluster 1"]
            C1A --> C1B --> C1C --> C1D
        end
        subgraph C2["Cluster 2"]
            C2A["Engage teams, agree namespace order"]
            C2B["Migrate namespaces one at a time"]
            C2C["PERMISSIVE soak"]
            C2D["STRICT flip for cluster 2"]
            C2A --> C2B --> C2C --> C2D
        end
        NOTE["Runbook updated from cluster 1 lessons"]
        P0 --> C1A
        C1D --> NOTE --> C2A
    end
```

## Sequence per cluster

1. **Engage the owning teams first.** Agree the order of namespaces,
   the change windows, and who approves each step.
2. **Prepare the namespace.** Confirm the namespace is in a clean state
   before enrolling it. Where the namespace configuration itself is
   being rebuilt, the namespace is emptied first so no workload is
   running while its mesh configuration is put in place. Where only
   sidecar enrollment is needed, skip the drain; a rolling restart per
   workload achieves it. Decide per namespace, with the owning team.
3. **Enroll the namespace.** Apply the sidecar injection label to the
   namespace. From this point, any pod that starts in the namespace
   gets a sidecar.
4. **Migrate workloads one at a time, at their own release windows.**
   No forced restarts. Each workload picks up the sidecar when it is
   next released or restarted.
5. **Validate each workload before moving on.** Sidecar present, proxy
   config correct (`istioctl proxy-config`), no unexpected 503s,
   application health unchanged.
6. **Repeat for the next namespace.** Only start the next namespace
   when the current one is fully migrated and stable.

```mermaid
sequenceDiagram
    participant PT as Platform team
    participant NS as Namespace
    participant W1 as Workload 1
    participant W2 as Workload 2
    participant V as Validation checks
    PT->>NS: agree order and windows with owning team
    PT->>NS: label namespace istio-injection=enabled
    Note over W1: waits for its own release window
    W1->>W1: release restarts pods, sidecar injected
    PT->>V: check sidecar, proxy config, error rates
    V-->>PT: workload 1 healthy
    Note over W2: waits for its own, later, release window
    W2->>W2: release restarts pods, sidecar injected
    PT->>V: check sidecar, proxy config, error rates
    V-->>PT: namespace fully migrated
    Note over PT,NS: only now does the next namespace start
```

## mTLS sequencing and enforcement levels

Istio enforces mTLS through PeerAuthentication policies, and they exist
at three levels. The more specific level wins:

- **Mesh (cluster) level:** a PeerAuthentication named `default` in the
  `istio-system` namespace sets the default for every workload.
- **Namespace level:** a PeerAuthentication in a workload namespace
  overrides the mesh default for that namespace.
- **Workload level:** a PeerAuthentication with a selector, optionally
  with per-port settings, overrides both for one workload.

```mermaid
flowchart TB
    MESH["Mesh level: PeerAuthentication/default<br/>in istio-system<br/>stage 1 PERMISSIVE, stage 2 STRICT"]
    NSA["Namespace level: team-a<br/>no own policy, inherits mesh default"]
    NSB["Namespace level: team-b<br/>own policy STRICT<br/>overrides the mesh default"]
    WLA["Workload level: catalog in team-a<br/>selector app=catalog, port 8080 STRICT<br/>overrides namespace and mesh"]
    WLB["Workload level: reviews in team-b<br/>no own policy, inherits team-b STRICT"]
    MESH --> NSA --> WLA
    MESH --> NSB --> WLB
```

The migration uses the levels in this order:

- During migration the mesh level stays **PERMISSIVE**. Meshed and
  non-meshed workloads can still talk, which is what makes a gradual
  rollout possible at all.
- Per-workload DestinationRules set the client TLS mode explicitly
  (`ISTIO_MUTUAL`) as each workload migrates, instead of relying on
  mesh-wide defaults.
- Namespace and workload level policies are the fine-tuning tools: a
  team that is ready early can go STRICT in its own namespace (the demo
  does this for team-b) without forcing the rest of the platform.
- **Only when every workload in the cluster is migrated** does the
  mesh level flip to **STRICT**. Flipping earlier breaks every caller
  that is not yet in the mesh.
- Before the STRICT flip, inventory the callers that will never be in
  the mesh: batch jobs, external integrations, tooling in other
  clusters. Each one needs an explicit exception or a plan, decided
  before the flip, not discovered after it.

## Preserving existing behavior during the transition

- Traffic mirroring rules stay in place throughout. Mirroring is
  configured per VirtualService, so each workload keeps its mirroring
  behavior as it migrates. The demo keeps a 5 percent mirror on the
  catalog route at every stage.
- Canary releases and A/B testing continue during migration. Subsets
  are defined in the DestinationRule for each workload, and traffic
  weights shift in the VirtualService as before. The demo runs a
  90/10 split on catalog at every stage.
- The newer Istio version is validated through these same canary
  releases, so the upgrade path and the migration path are the same
  controlled motion.

## Multi-cluster notes

- The trust domain and mesh CA must be consistent across clusters
  before the first namespace migrates anywhere. Cross-cluster mTLS
  failures caused by mismatched trust look exactly like application
  bugs and burn days.
- Migrate and flip STRICT per cluster. A cluster that is fully STRICT
  and a cluster still in PERMISSIVE can coexist; cross-cluster callers
  are part of the non-mesh caller inventory for the STRICT cluster
  until the second cluster catches up.
- The demo in this repo runs on one cluster to keep the resource
  footprint small. The sequence is the per-cluster sequence above;
  nothing about it changes when it is repeated on the next cluster.

## Rollback

- **Per namespace:** remove the injection label, roll the workloads,
  confirm sidecars are gone and traffic is clean.
- **Per workload:** a workload that misbehaves after enrollment is
  rolled back on its own, without touching the rest of the namespace.
- **The STRICT flip** is the point of no easy return. Treat it as its
  own change, with its own window and its own approval, after a soak
  period in PERMISSIVE with everything migrated. Reverting it is
  possible (reapply the stage 1 policy) but every caller that adapted
  to STRICT has to be re-checked.

## Risks and open questions

- **Emptying a namespace first is the most disruptive option in this
  plan.** It is only worth its cost when the namespace configuration
  itself is being rebuilt. Default to rolling restarts.
- **Cross-namespace callers:** a workload in a migrated namespace
  calling one that has not migrated yet works under PERMISSIVE, but
  its DestinationRule TLS mode must match what the server side accepts.
  Test the pairs, not just the workloads.
- **Certificate and identity:** confirm the mesh CA and trust domain
  are consistent across clusters before the first namespace migrates.
- **Observability:** confirm dashboards and alerts read sidecar
  telemetry from day one, or the migration flies blind exactly when
  visibility matters most.
- **Sidecar resource cost:** every pod gains a proxy. Small per pod,
  real at fleet scale. Size it, measure it, and put the number in the
  plan for capacity review.

## Definition of done

- Every namespace enrolled, every workload running with a sidecar.
- PERMISSIVE soak complete with no unexplained connection failures.
- Non-mesh caller inventory signed off.
- Namespace and workload level exceptions documented, with owners.
- Global PeerAuthentication set to STRICT in its own change window,
  per cluster.
- Rollback steps tested at least once on a non-critical namespace.

## Multi-cluster and disaster readiness

The notes above treat several clusters as repetitions of the
per-cluster sequence. When the clusters are connected into one mesh,
two companion documents take over: `docs/multi-cluster.md` covers
shared trust, the multi-primary topology, east-west gateways,
locality failover, and how this plan's per-cluster STRICT flip
composes with cross-cluster callers; `docs/disaster-scenarios.md`
covers the failure modes that only exist once clusters are
connected, and ends with a quarterly drill checklist.
