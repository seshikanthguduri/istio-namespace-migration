# Istio Namespace Migration

A gradual, namespace by namespace migration of production workloads
into an Istio service mesh, with the plan, the manifests, a runnable
local demo, and the evidence to show the approach works.

## Overview

Most service mesh migrations fail on the rollout, not the technology.
This project demonstrates a rollout that treats migration as an
engagement and sequencing problem:

- Migrate **one namespace at a time**, cluster by cluster, with the
  owning team engaged for each namespace.
- Workloads pick up their sidecars **only at their own release
  windows**, so there is no migration outage and no forced restarts.
- The mesh runs **PERMISSIVE** mTLS during the migration, so migrated
  and unmigrated workloads keep talking.
- Namespace and workload level policies let ready teams go **STRICT**
  early, on their own scope only.
- The mesh-wide **STRICT** flip happens **last**, per cluster, as its
  own change, after every workload is migrated and every caller that
  will never join the mesh has been inventoried.

Two guardrails run through everything: workloads pull images only
from an internal registry (never Docker Hub directly), and no secrets
live in plain manifests (External Secrets Operator delivers them from
the organization's secret engine).

**Platform scope:** the production target this was written against is
Amazon EKS, and the demo and tests run on kind. The approach itself is
platform agnostic: it uses only standard Kubernetes and Istio APIs, so
the same manifests and the same sequence run on EKS, GKE, AKS, and
self-managed clusters. Only the registry name and the platform
identity plumbing change. See `docs/platform-notes.md`.

```mermaid
flowchart LR
    subgraph C1["Cluster 1 (for example EKS, production)"]
        A1["team-a<br/>catalog, checkout"]
        B1["team-b<br/>storefront, reviews"]
        O1["ops<br/>legacy client<br/>never in the mesh"]
    end
    subgraph C2["Cluster 2 (for example GKE)"]
        A2["team-a<br/>same manifests"]
        B2["team-b<br/>same manifests"]
        O2["ops<br/>same manifests"]
    end
    CA["Shared mesh CA and trust domain<br/>agreed before the first namespace migrates"]
    CA -.-> C1
    CA -.-> C2
    C1 -->|"sequence repeats per cluster<br/>STRICT flip is per cluster"| C2
```

## What is in the repo

| Path | What it holds |
| --- | --- |
| `docs/migration-plan.md` | The full rollout plan: feature case, downtime story, org scale, mTLS levels, rollback, risks |
| `docs/getting-started.md` | A beginner friendly walkthrough of the demo, step by step, with a glossary |
| `docs/guardrails.md` | The image and secret rules: internal registry mirroring, admission policy, External Secrets pattern |
| `docs/platform-notes.md` | Per-platform prerequisites for EKS, GKE, AKS, and self-managed or kind |
| `docs/multi-cluster.md` | Connecting several clusters into one mesh: shared trust, multi-primary, east-west gateways, locality failover, and how the migration sequence composes across clusters |
| `docs/disaster-scenarios.md` | The multi-cluster failure scenarios in a fixed shape (what happens, detection, response, recovery, prevention), plus a quarterly drill checklist |
| `docs/post-quantum.md` | Post-quantum key exchange as a stage after the migration: the COMPLIANCE_POLICY=pqc setting, what it covers, what it does not, and how to verify it |
| `docs/validation.md` | What was actually run and verified, and where |
| `SKILL.md` | The whole approach packaged as a reusable step by step skill |
| `manifests/` | Demo workloads: two services and a canary route in team-a, a client and a service in team-b, a non-mesh client in ops |
| `manifests/examples/` | Marked templates that are not part of the demo, including the ExternalSecret pattern |
| `policy/` | The staged PeerAuthentication objects: stage 1 PERMISSIVE, stage 2 STRICT, namespace and workload overrides |
| `scripts/` | The demo automation: cluster, install, image load, baseline, per-namespace enrollment, STRICT flip, verification, teardown |
| `tests/` | Static verification of the manifests, the policy staging, and both guardrails (Python, PyYAML) |
| `evidence/` | Real captured output from the runs done by the author, with a note on what could not run and why |

## Run the demo

You need Docker, kind, kubectl, and istioctl, and about 4 GB of free
memory. The beginner walkthrough in `docs/getting-started.md` explains
each step and what it proves.

```bash
scripts/run-demo.sh
```

Or step by step:

```bash
scripts/00-create-cluster.sh     # local kind cluster
scripts/01-install-istio.sh      # Istio, minimal profile, mesh PERMISSIVE
scripts/load-images.sh           # images loaded locally, no Docker Hub pull by nodes
scripts/02-deploy-baseline.sh    # workloads with no sidecars
scripts/verify.sh baseline
scripts/03-enroll-namespace.sh team-a
scripts/verify.sh permissive
scripts/03-enroll-namespace.sh team-b
kubectl apply -f policy/namespace-override/team-b-peerauthentication.yaml
scripts/verify.sh override
scripts/04-flip-strict.sh        # the final flip, mesh-wide STRICT
scripts/verify.sh strict
scripts/teardown.sh
```

Static checks, no cluster needed:

```bash
python3 -m unittest discover -s tests -v
```

## The claims, and how each is checked

| Claim | Checked by |
| --- | --- |
| A workload gains a sidecar when its namespace is enrolled and it restarts | `scripts/verify.sh` sidecar checks (live), test suite (manifest level) |
| Plaintext still works under PERMISSIVE, from meshed and non-mesh callers | `verify.sh baseline` and `verify.sh permissive` |
| A namespace policy overrides the mesh default | `verify.sh override` (team-b STRICT while the mesh is PERMISSIVE) |
| A workload policy overrides its namespace | `verify.sh workload` (catalog pinned STRICT on one port) |
| After the STRICT flip, plaintext fails and mTLS keeps working | `verify.sh strict` |
| Canary weights and mirroring survive every stage | Manifest tests on the DestinationRule and VirtualService |
| No workload pulls from a public registry | Guardrail tests: every image uses the internal registry placeholder |
| The same manifests run on EKS, GKE, and AKS | Portability test: only the registry name changes (see `evidence/02-portability-check.txt`) |

## License

MIT. See `LICENSE`.
