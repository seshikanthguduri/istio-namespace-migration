# Getting started: run the demo on your own machine

This guide is for someone new to Istio, and fairly new to Kubernetes.
It is written with one reader in mind: a developer whose own namespace
is being migrated, who wants to understand what is happening to their
workloads and how to check them. It walks through the demo in this
repo one step at a time, in plain language, and explains what each
step proves. By the end you will have watched a small platform migrate
into a service mesh the same way the production plan does it: one
namespace at a time, with no outage, and with encrypted traffic
enforced only at the end. If you only need the developer essentials,
skip to "If you are a developer, and it is your namespace being
migrated" near the end.

## Words used in this guide

- **Kubernetes**: the system that runs containers across machines. You
  give it descriptions of what should run (manifests), and it keeps
  them running.
- **Namespace**: a named area inside one Kubernetes cluster. Teams use
  namespaces to separate their workloads. This demo uses three:
  `team-a`, `team-b`, and `ops`.
- **Pod**: one running copy of a workload. A pod holds one or more
  containers that work together.
- **Service mesh**: a layer that handles communication between
  workloads for them, instead of every application doing it itself.
- **Istio**: the service mesh used here. It is the most widely used
  open source mesh.
- **Sidecar**: a helper container that Istio adds next to each
  application container inside the same pod. All traffic in and out of
  the pod passes through the sidecar, which is how Istio can encrypt,
  route, and observe traffic without changing the application.
- **mTLS**: mutual TLS. Both sides of a connection prove who they are
  with certificates and the traffic is encrypted. Regular TLS only
  proves one side.
- **PERMISSIVE**: an Istio setting that accepts both plain and
  encrypted traffic. Useful while migrating, because old and new
  workloads can still talk to each other.
- **STRICT**: an Istio setting that accepts encrypted mTLS traffic
  only. Plain traffic is refused.
- **PeerAuthentication**: the Istio object that sets PERMISSIVE or
  STRICT. It can apply to the whole mesh, to one namespace, or to one
  workload, and the most specific one wins.
- **DestinationRule**: the Istio object that tells clients how to talk
  to a service, including whether to use mTLS and which versions
  (subsets) exist for canary releases.
- **VirtualService**: the Istio object that routes traffic, for
  example sending 90 percent to version 1 and 10 percent to version 2,
  or copying a small share of traffic to a second version (mirroring).
- **kind**: "Kubernetes in Docker". It runs a small real Kubernetes
  cluster on your own machine, which is what this demo uses.

## What you need

- A machine with about 4 GB of free memory.
- Docker (or an equivalent kind supports), `kind`, `kubectl`, and
  `istioctl` installed.
- About 30 minutes.

Install links: kind (kind.sigs.k8s.io), kubectl
(kubernetes.io/docs/tasks/tools), Istio (istio.io/latest/docs/setup).

## The one command version

```bash
scripts/run-demo.sh
```

That runs every step below and saves the output of each step into the
`evidence/` folder. If you would rather see it happen step by step,
run the same scripts one at a time, in this order.

## Step by step

### Step 1: create the cluster and install Istio

```bash
scripts/00-create-cluster.sh
scripts/01-install-istio.sh
```

This starts a local cluster and installs Istio with small resource
settings. It also sets the mesh-wide PeerAuthentication to PERMISSIVE.

**What it proves:** the mesh is up, and it starts in the safe,
accept-everything mode the migration needs.

### Step 2: load images and deploy the demo workloads

```bash
scripts/load-images.sh
scripts/02-deploy-baseline.sh
scripts/verify.sh baseline
```

The workloads are two services in `team-a` (catalog and checkout), a
client and a service in `team-b` (storefront and reviews), and one
client in `ops` that will never join the mesh. Note the image step:
the cluster never pulls images from Docker Hub. The script loads them
from your machine, under internal registry names. Production does the
same thing with a real internal registry (see
`docs/guardrails.md`).

**What it proves:** before migration, everything talks in plain text
and everything works. The baseline checks pass with no sidecars
anywhere.

### Step 3: migrate team-a

```bash
scripts/03-enroll-namespace.sh team-a
scripts/verify.sh permissive
```

The script labels the namespace so new pods get a sidecar, then
restarts each workload one at a time, pausing between them. That pause
stands in for a real release window: in production, each workload
restarts when its own team ships a release.

**What it proves:** team-a now runs with sidecars, and nothing broke.
The client in `ops`, which has no sidecar, can still call team-a
because the mesh is PERMISSIVE.

### Step 4: migrate team-b

```bash
scripts/03-enroll-namespace.sh team-b
```

**What it proves:** the pattern repeats. A second team, a second
namespace, same steps, same checks.

### Step 5: watch a namespace override the mesh default

```bash
kubectl apply -f policy/namespace-override/team-b-peerauthentication.yaml
scripts/verify.sh override
```

This sets team-b to STRICT while the rest of the mesh is still
PERMISSIVE.

**What it proves:** the namespace setting wins over the mesh setting.
Plain calls into team-b now fail, while plain calls into team-a still
work. A team that is ready early does not have to wait for everyone
else.

### Step 6: watch a workload override its namespace

```bash
kubectl apply -f policy/namespace-override/team-a-workload-peerauthentication.yaml
scripts/verify.sh workload
kubectl delete -f policy/namespace-override/team-a-workload-peerauthentication.yaml
```

This pins only the catalog workload, only on its service port, to
STRICT, while its namespace stays PERMISSIVE.

**What it proves:** the third and finest level of control works.
Plain calls to catalog fail; plain calls to checkout, in the same
namespace, still work.

### Step 7: flip the whole mesh to STRICT

```bash
scripts/04-flip-strict.sh
scripts/verify.sh strict
```

One object changes: the mesh-wide PeerAuthentication goes from
PERMISSIVE to STRICT.

**What it proves:** the end state of the migration. The client in
`ops`, with no sidecar, can no longer call anything in the mesh. The
client in `team-b`, with a sidecar, still can. Encryption is now
enforced everywhere, and the only caller that broke is the one that
was never migrated, which is exactly the caller the production plan
tells you to inventory before this step.

### Step 8: clean up

```bash
scripts/teardown.sh
```

Deletes the local cluster.

## How to read the verification output

Every stage ends with `scripts/verify.sh` printing one line per check:

```text
CHECK: strict: mesh-wide STRICT after the flip
  PASS: sidecars present on all 1 pod(s) matching app=catalog in team-a
  PASS: legacy client (ops) to catalog, plaintext now blocked (HTTP 000, blocked as expected)
  PASS: storefront (team-b) to catalog, mTLS still works (HTTP 200)
RESULT: all checks passed for stage strict.
```

How to read it:

- `CHECK` names the stage being tested. `PASS` and `FAIL` are exactly
  what they sound like. The script fails as a whole if any line says
  FAIL, and the last line gives the summary.
- `HTTP 200` means the call went through and the service answered.
- `HTTP 000` means the call never got an answer at all: the connection
  was refused or reset. After the STRICT flip that is the expected
  result for a caller with no sidecar, and the check says so.
- A blocked check that unexpectedly shows `HTTP 200` means traffic got
  through that should not have. That is the failure worth stopping
  for: encryption is configured but not enforced.

## If you are a developer, and it is your namespace being migrated

You do not need to run this demo to follow a real migration. This
section is the short version for application developers.

**What a sidecar means for your pods.** After your namespace is
enrolled, each of your pods runs two containers instead of one: your
application, unchanged, and the Istio sidecar next to it. Traffic in
and out of the pod goes through the sidecar. Your code, your ports,
and your service name do not change. The sidecar uses a small amount
of CPU and memory, and it adds a fraction of a millisecond to each
call. In return, your traffic is encrypted and authenticated without
you writing any of that.

**Check your own workloads with three commands.**

```bash
kubectl get pods -n <your-namespace>
```

READY shows `2/2` when the sidecar is in. `1/1` means that pod has not
restarted since enrollment.

```bash
kubectl exec -n <your-namespace> deploy/<your-app> -c istio-proxy -- \
  curl -s localhost:15000/ready
```

Look for `"LIVE"` in the reply. That means your sidecar is up and
talking to the control plane.

```bash
istioctl proxy-config routes deploy/<your-app> -n <your-namespace>
```

This lists the routes your sidecar knows. If a service you depend on
is missing from the list, report it, with this output, in the
migration channel.

**If something looks wrong.** Note the time and the failing call, and
tell the platform team. Rollback is a namespace label change plus a
restart; it does not touch your code or your data, and asking for it
is always allowed. The fuller developer checklist is in `SKILL.md`,
under "The developer path".

## Where to go next

- The production rollout plan: `docs/migration-plan.md`.
- The rules for images and secrets: `docs/guardrails.md`.
- What changes on EKS, GKE, AKS, or a self-managed cluster:
  `docs/platform-notes.md`.
- What was actually run and verified by the author, and where:
  `docs/validation.md` and the `evidence/` folder.
