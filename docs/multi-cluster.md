# Multi-cluster: connecting Istio clusters into one mesh

The migration plan in this repo runs inside one cluster at a time.
This document covers what happens when the organization has several
clusters and wants them to behave as one mesh: a workload in cluster
A calls a workload in cluster B by its normal service name, and the
mesh routes the call, encrypts it, and applies the same policy as if
both workloads were in the same cluster.

## The mental model: one mesh, many cells

Multi-cluster Istio is not clusters talking to each other as
strangers. It is one logical mesh whose workloads happen to live in
several clusters:

- **One trust domain.** Every workload identity in the mesh sits in
  the same SPIFFE trust domain, so an identity issued in one cluster
  verifies in every other cluster.
- **One service registry view.** Each control plane sees the services
  and endpoints of all clusters, so routing decisions are made with
  the full picture.
- **One policy model.** PeerAuthentication, AuthorizationPolicy, and
  telemetry mean the same thing in every cluster.
- **Clusters are cells.** A cluster is a failure unit. Losing one
  cluster loses one cell, not the mesh. Locality routing shifts
  traffic to the surviving cells.

```mermaid
flowchart TB
    subgraph MA["Cluster A (primary)"]
        IA["istiod"]
        GWA["east-west gateway"]
        WA["workloads with sidecars"]
        IA --> WA
    end
    subgraph MB["Cluster B (primary)"]
        IB["istiod"]
        GWB["east-west gateway"]
        WB["workloads with sidecars"]
        IB --> WB
    end
    ROOT["Shared root CA<br/>one trust domain"]
    ROOT -.-> IA
    ROOT -.-> IB
    IA <-->|"remote secret:<br/>watches cluster B API"| MB
    IB <-->|"remote secret:<br/>watches cluster A API"| MA
    WA -->|"same network: direct<br/>different network: via gateway"| GWB
    WB -->|"same network: direct<br/>different network: via gateway"| GWA
```

## Prerequisites and how-to, in order

Do these in order. Each step depends on the one before it, and
skipping the trust step is the most common cause of cross-cluster
failures that look like application bugs.

### 1. Shared trust: one root CA, one trust domain

- Create one root CA for the mesh and keep it offline or in the
  organization's secret engine. Issue an intermediate CA per cluster
  from that root.
- Install the intermediates as the `cacerts` secret in `istio-system`
  in each cluster (keys: `ca-cert.pem`, `ca-key.pem`, `root-cert.pem`,
  `cert-chain.pem`).
- Set the same trust domain in every cluster's mesh configuration
  (for example `cluster.local`). The trust domain is part of every
  workload identity, so a mismatch here means cross-cluster mTLS can
  never verify, no matter what else is configured.
- Plan rotation before you need it: intermediates rotate on a
  schedule, the root almost never. See `docs/disaster-scenarios.md`
  for what happens when this goes wrong.

### 2. Control plane topology: multi-primary by default

- **Multi-primary (recommended):** every cluster runs its own istiod,
  and every istiod watches the Kubernetes APIs of all clusters. Any
  cluster keeps serving configuration and certificates if another
  cluster's control plane or API is down. This matches the cell
  model: no cluster is a single point of failure for the others.
- **Primary-remote:** one cluster runs istiod; remote clusters have
  no local control plane and depend on the primary for configuration
  and certificate signing. It is simpler to install and uses fewer
  resources, but a primary outage or a network partition freezes the
  remotes (existing proxies keep running on their last configuration,
  new pods cannot get certificates or config). Use it only where the
  dependency is acceptable and understood.
- This repo assumes multi-primary in everything that follows.

### 3. Cross-cluster discovery: remote secrets

- In each cluster, create a remote secret for every other cluster so
  the local istiod can watch that cluster's services and endpoints:

  ```bash
  istioctl create-remote-secret --name cluster-b | kubectl apply -f - 
  ```

  Run it with credentials for cluster B, apply the result in cluster
  A, and repeat in both directions for every pair.
- The generated secret carries the label
  `istio.io/cluster-secret` (older flows used the
  `istio/multiCluster=true` annotation on the secret); istiod picks
  up labeled secrets automatically.
- The service account inside the remote secret needs only read access
  to services, endpoints, and pods in the remote cluster. Scope it to
  that, and rotate it like any other credential.
- Verify with `istioctl proxy-config endpoints` on a workload: after
  discovery converges, endpoints from the remote cluster appear next
  to the local ones.

### 4. East-west gateways and networks

- Install a dedicated east-west gateway in every cluster. It is a
  normal Istio gateway (an Envoy with a Gateway resource or the
  classic Gateway plus VirtualService pair) whose job is to expose
  mesh services to other clusters, routing by SNI.
- Label each cluster's network on the system namespace and on the
  gateway: `topology.istio.io/network` (for example `network-a`).
  Istio uses the network label to decide how traffic may flow.
- **Same network:** clusters share a flat network (pod IPs are
  routable across clusters, for example two VPCs joined by peering
  with non-overlapping pod CIDRs). Sidecars connect directly to the
  remote pod.
- **Different networks:** pod IPs are not routable across clusters.
  All cross-cluster traffic goes through the destination cluster's
  east-west gateway, which terminates the SNI route and forwards to
  the pod. This is the normal case across clouds, accounts, and most
  VPC boundaries.
- The gateway exposes every mesh service by SNI by design. Harden it
  like a door you installed on purpose: keep its listener limited to
  the mesh port, restrict which source networks may reach it, and let
  AuthorizationPolicy decide who may call what behind it.

### 5. Locality load balancing and failover

- Turn on locality-aware routing in the mesh configuration so a
  caller prefers endpoints in its own zone, then its region, then
  anywhere. Locality comes from the standard topology labels on the
  nodes (`topology.kubernetes.io/zone` and `region`).
- Cross-cluster endpoints act as the outer failover tier: when a
  local cluster has no healthy endpoints for a service, traffic fails
  over to the same service in another cluster through its east-west
  gateway.
- Failover only works if endpoints get ejected when they fail. Each
  service's DestinationRule needs outlier detection, for example:

  ```yaml
  trafficPolicy:
    outlierDetection:
      consecutive5xxErrors: 5
      interval: 10s
      baseEjectionTime: 30s
    loadBalancer:
      localityLbSetting:
        enabled: true
        failover:
        - from: us-east-1
          to: us-west-2
  ```

- Test failover before you trust it: scale a service to zero in one
  cluster and watch the callers land in the other. The drill in
  `docs/disaster-scenarios.md` includes this.

### 6. Identity and policy consistency: GitOps

- The same PeerAuthentication, AuthorizationPolicy, and routing
  objects should exist in every cluster. The practical way to keep
  that true is GitOps: one repository (this pattern is in the repo
  you are reading) applied to every cluster by the same tool, with
  per-cluster values limited to names, networks, and endpoints.
- Hand-applied mesh configuration in one cluster is drift waiting to
  become an incident. If a change is not in Git, it does not survive
  the next sync, and it should not.
- Roll out mesh config changes to one cluster first, soak, then
  promote. The disaster scenarios doc explains why this ordering
  matters for bad pushes.

## Per-platform notes

The manifests and policies do not change per platform. What changes
is the plumbing around the east-west gateway and how clusters reach
each other, in the same spirit as `docs/platform-notes.md`.

- **EKS:** the east-west gateway Service is annotated for an NLB
  (internal, cross-zone enabled). Clusters in separate VPCs or
  accounts need VPC peering or a transit gateway for the
  different-network path, plus security groups that allow the gateway
  port between clusters. Private clusters (no public API endpoint)
  are fine: the remote secret reaches the API from wherever istiod
  runs, so give istiod a network path to the remote API endpoint.
- **GKE:** the east-west gateway Service uses the GKE Gateway or a
  LoadBalancer with the GCP internal load balancer annotation when
  clusters share a VPC network. Private clusters work the same way
  as on EKS: the requirement is a routable path from istiod to the
  remote cluster's API server, which on GCP usually means the
  clusters share a VPC or sit behind VPC peering.
- **AKS:** the east-west gateway Service takes the Azure internal
  load balancer annotation (`service.beta.kubernetes.io/azure-load-balancer-internal`)
  when clusters share a VNet. With the AKS managed Istio add-on,
  multi-cluster is the add-on's own configuration surface; the
  policies and the sequence in this repo still apply unchanged.
- **kind demo:** the demo in this repo is single-cluster on purpose,
  to keep the footprint small. Extending it to two kind clusters is
  mechanical: create a second cluster, install the same intermediate
  CA pattern with a shared root, install istiod in both, exchange
  remote secrets both ways, and install the east-west gateway in
  each. Every manifest under `manifests/` and `policy/` applies to
  the second cluster unchanged.

## Management practices

- **Upgrade order: canary cluster first.** Upgrade istiod and the
  gateways in the least critical cluster, soak with real traffic,
  then promote cluster by cluster. Never upgrade all clusters in one
  window.
- **Version skew policy:** adjacent Istio minor versions across
  clusters are supported and expected during an upgrade. Two or more
  minors of skew is a smell: finish the rollout instead of starting
  something else. Track the same rule for the data plane by watching
  proxy versions in `istioctl proxy-status`.
- **Config drift prevention:** GitOps sync status is a monitored
  signal, not a convenience. Alert when a cluster's applied revision
  differs from Git, and treat a manual `kubectl apply` of mesh config
  as an incident precursor: capture it into Git or revert it.
- **Observability across clusters:** use one telemetry shape (the
  sidecars already emit it) and one place to look. Tag metrics and
  traces with the cluster name so a cross-cluster call shows both
  sides. The signals that matter most for multi-cluster health:
  east-west gateway error rates, cross-cluster endpoint counts per
  service (a drop to zero is a discovery problem until proven
  otherwise), and certificate expiry for the intermediates.

## How the namespace migration composes with multi-cluster

The per-namespace sequence in `docs/migration-plan.md` does not
change. Multi-cluster adds one level above it:

1. Run the full sequence (engage, enroll, migrate, soak) inside one
   cluster at a time, exactly as the plan says.
2. Flip STRICT per cluster, canary cluster first, only after that
   cluster is fully migrated.
3. **Before flipping a cluster, inventory its cross-cluster callers.**
   A caller in cluster B without a sidecar is a non-mesh caller from
   cluster A's point of view. Under PERMISSIVE that is fine. The
   moment cluster A flips to STRICT, that caller breaks, exactly as
   a plaintext caller inside the same cluster would. Either migrate
   the caller first, or give the destination an explicit exception,
   decided before the flip.
4. A STRICT cluster and a PERMISSIVE cluster coexist without trouble
   as long as rule 3 was followed. Meshed cross-cluster traffic is
   mTLS in both directions once both sides have sidecars, regardless
   of either cluster's stage.
