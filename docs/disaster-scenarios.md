# Disaster scenarios for multi-cluster Istio

Multi-cluster removes single points of failure and adds new ways to
fail. This document walks the scenarios that matter, in a fixed
shape: what happens, how you detect it, the immediate response,
recovery, and prevention. The background it assumes is in
`docs/multi-cluster.md`. The drill checklist at the end turns these
scenarios into a quarterly exercise.

## (a) Whole cluster loss

**What happens.** A cluster goes away: cloud region event, cluster
API failure, or an accidental deletion. Its workloads stop serving.
Callers in the surviving clusters still resolve the service, and
locality failover sends traffic to the same service in a surviving
cluster once the dead endpoints are ejected. Services that existed
only in the lost cluster are down until it returns; the mesh cannot
invent capacity.

**How you detect it.** Cross-cluster endpoint counts for services in
the lost cluster drop to zero, east-west gateway traffic from that
cluster stops, and the surviving clusters show a traffic step-up for
the failed-over services. Cluster level monitoring (API server,
nodes) fires alongside the mesh signals.

**Immediate response.** Confirm the loss is the cluster and not the
network path to it (scenario b looks similar from one side). Check
that failover actually happened: pick a failed-over service and
verify callers are landing in a surviving cluster. Watch capacity in
the surviving clusters, because they now carry the lost cluster's
share; shed or scale as needed.

**Recovery.** When the cluster returns, endpoints reappear through
normal discovery and traffic rebalances by locality on its own. Do
not rush it: verify the returning cluster's control plane is healthy
and its configuration matches Git before trusting its endpoints, and
expect a short period of uneven load while caches converge.

**Prevention.** No production service should exist in only one
cluster unless that is an accepted, written-down risk. Keep
surviving-cluster capacity headroom for the largest cluster's share.
Drill the loss (see the checklist) so the first real one is not the
first test.

## (b) Network partition between clusters

**What happens.** The clusters are both alive but cannot reach each
other: a peering or transit failure, a firewall change, a cloud
network event. Discovery goes stale on both sides. Each cluster
keeps serving its local workloads with the last endpoints it saw for
remote services, so cross-cluster calls fail or land on endpoints
that no longer exist. Unlike cluster loss, the remote endpoints may
not be ejected quickly, because from the data plane's point of view
the gateways are simply unreachable.

**How you detect it.** East-west gateway error rates spike in both
clusters at the same time, while intra-cluster traffic stays clean.
Cross-cluster endpoint counts stay frozen at their pre-partition
values instead of dropping, which is the tell that separates a
partition from a cluster loss.

**Immediate response.** Treat cross-cluster traffic as down and
local traffic as fine. If failover to local endpoints is not
automatic for a critical service, pin it temporarily with the
locality settings or a DestinationRule change through the normal
GitOps path. Tell product teams plainly: the system is running as
separate clusters until the partition heals.

**Recovery.** When connectivity returns, discovery reconverges on
its own. Verify endpoint counts move again and cross-cluster error
rates fall before removing any temporary pinning. Review what was
deployed during the partition in each cluster, because configuration
applied on one side may not have been visible to the other.

**Prevention.** Alert on frozen endpoint counts and gateway errors,
not just on endpoint loss. Keep the network path between clusters
(peering, transit, firewall rules) under the same change control as
the mesh itself, and include a partition in the quarterly drill.

## (c) CA expiry or botched certificate rotation

**What happens.** The mesh CA is the root of every workload identity.
If an intermediate expires, new workload certificates cannot be
issued in that cluster: new pods fail to start their sidecars or run
with certificates that peers reject. If a rotation is botched (wrong
root installed, chain file mismatched), cross-cluster mTLS fails
mesh-wide while intra-cluster traffic may keep working, which makes
it look like a network problem. An expired root is worse: everything
fails everywhere.

**How you detect it.** Certificate expiry metrics and alerts on the
intermediates and the root (these must exist before you need them).
Symptoms in the data plane: rising TLS handshake failures between
sidecars, `istioctl proxy-config secret` showing expired or missing
certificates, and new pods stuck without a ready sidecar.

**Immediate response.** Stop any rotation in progress. If a bad
intermediate or chain was just installed, reinstall the previous
known-good `cacerts` secret and restart istiod; sidecars pick up the
restored trust material. Do not improvise a new root during an
incident: a new root is a new trust domain in practice, and every
cluster must adopt it together.

**Recovery.** Once trust material is consistent in every cluster,
restart or wait for sidecars to refresh their certificates, then
verify cross-cluster calls succeed in both directions between every
pair of clusters. Post-incident, reconstruct the rotation timeline
to find where the chain broke.

**Prevention.** Monitor time-to-expiry for root and intermediates
with alerts at 90, 30, and 7 days. Rotate intermediates on a
schedule, one cluster at a time, with the previous secret kept for
fast rollback. The root rotates almost never, and when it must, it
is a planned mesh-wide change with its own window, not a side effect
of an intermediate rotation.

## (d) East-west gateway outage or misconfiguration in one cluster

**What happens.** The gateway is the only door into a cluster for
different-network traffic. If it is down, scaled to zero, or
misconfigured (wrong listener, broken SNI routing, a bad certificate
on the gateway itself), every cross-cluster call into that cluster
fails, while the cluster's internal traffic and its outbound calls
stay healthy. From the calling side it looks like the destination
services vanished.

**How you detect it.** Cross-cluster calls to that cluster fail with
connection errors at the gateway hop, while the same services answer
fine from inside their own cluster. Gateway pod and listener status
(`istioctl proxy-config listener` on the gateway) shows the problem
directly. Endpoint counts stay normal, which separates this from a
discovery failure.

**Immediate response.** Check the gateway like a workload, because it
is one: pods running, listener present, recent configuration changes.
If a change caused it, roll the gateway configuration back through
GitOps. If the gateway is down hard, failing traffic over to another
cluster that hosts the same services buys time, using the locality
settings.

**Recovery.** Restore the gateway, then verify an actual
cross-cluster call end to end, not just gateway health: a healthy
gateway with a wrong route still drops calls. Watch for the retry
storm when callers reconnect.

**Prevention.** Run the gateway with the same care as any production
tier: multiple replicas, pod disruption budget, its configuration in
Git with the same canary rollout as the rest of the mesh config.
Alert on gateway 5xx and on connection failures at the gateway
listener specifically, not only on service level errors.

## (e) Bad mesh config push propagating across clusters

**What happens.** A PeerAuthentication flipped to STRICT too early,
or an AuthorizationPolicy with a deny that matches real traffic,
gets applied to every cluster. Because the config is shared, the
mistake is shared: the same breakage appears everywhere at once, and
the blast radius is the whole mesh instead of one cluster.

**How you detect it.** A sudden, simultaneous rise in connection
failures or 403s across clusters, starting right after a mesh config
change. The correlation with the change is the detection: mesh config
changes are few and deliberate, so any fleet-wide symptom that
starts with one is guilty until proven innocent.

**Immediate response.** Revert the change. With GitOps that is a git
revert and a sync, which is exactly why mesh config lives in Git.
Do not debug the policy in place while traffic is broken; restore
the last known-good state first and debug the reverted change
offline.

**Recovery.** Confirm error rates return to baseline in every
cluster, not just the first one you check. Then re-introduce the
change the way it should have gone in: canary cluster, soak, promote.

**Prevention.** GitOps plus per-cluster rollout order is the whole
answer, and it only works if both halves hold. GitOps gives you a
reviewable change and a one-step revert. Per-cluster rollout (canary
cluster first, soak with real traffic, then promote) means a bad
change breaks one cluster's traffic, where the soak catches it,
instead of every cluster at the same moment. A process that applies
mesh config to all clusters simultaneously has chosen the maximum
blast radius on purpose; do not build one.

## (f) Control plane outage in one cluster

**What happens.** Istiod in one cluster goes down. The data plane
keeps running on its last received configuration: existing sidecars
keep routing, keep enforcing policy, and keep using their current
certificates until those certificates near expiry. What stops is
change: no new configuration, no endpoint updates, and no
certificates for new pods in the affected scope.

**How you detect it.** `istioctl proxy-status` shows proxies out of
sync or unreachable for the affected control plane. Endpoint changes
stop propagating (a scaled deployment does not appear in proxy
endpoint lists). New pods in the affected scope sit without a ready
sidecar.

**Immediate response.** Under **multi-primary**, the impact is
limited to the cluster whose istiod is down: other clusters keep
their own control planes, and cross-cluster discovery from healthy
clusters keeps working with the last endpoints they received from
the sick one. Restore istiod in the sick cluster; there is rarely a
reason to touch the healthy clusters. Under **primary-remote**, the
same outage freezes every remote cluster at once, because they all
depend on the one control plane: restoring the primary is the only
fix, and the freeze lasts exactly as long as the outage does. This
asymmetry is the reason multi-primary is the default in
`docs/multi-cluster.md`.

**Recovery.** When istiod returns, proxies resync on their own.
Verify with `istioctl proxy-status` that every proxy is synced, spot
check that endpoint updates flow again, and confirm new pods get
certificates. If the outage lasted long enough for workload
certificates to approach expiry, expect a burst of renewals and
watch for stragglers.

**Prevention.** Run istiod with multiple replicas and a disruption
budget in every primary cluster. Alert on proxy sync status and on
certificate time-to-expiry, since a long control plane outage
becomes a certificate outage on a timer. Keep primary-remote only
where its freeze behavior is an accepted trade.

## (g) STRICT flipped while a cross-cluster caller is still plaintext

**What happens.** Cluster A flips its mesh PeerAuthentication to
STRICT. A caller in cluster B has no sidecar yet, so it sends
plaintext through cluster B's path into cluster A. Cluster A's
sidecars now refuse plaintext, and the caller's traffic fails with
connection resets. Nothing is wrong with cluster B, the caller, or
the network: cluster A is enforcing exactly what it was told to
enforce, and the caller was never inventoried.

**How you detect it.** The failures start at the flip, affect only
cross-cluster calls from the unmigrated caller, and show as TLS or
connection errors on the destination sidecars. In-cluster callers
and meshed cross-cluster callers keep working, which narrows it
fast. The destination's sidecar logs show plaintext arriving on a
port that now requires mTLS.

**Immediate response.** Two honest options. Give the destination
workload a temporary namespace or workload level PeerAuthentication
set back to PERMISSIVE, scoped to exactly that workload, with an
owner and a removal date. Or roll cluster A back to the stage 1
PERMISSIVE policy if the unmigrated caller set turns out to be large
or unknown. What not to do: leave the caller broken while a debate
happens. Pick the scoped exception for a known small set, the
rollback for an unknown set.

**Recovery.** Migrate the caller in cluster B (enroll its namespace,
restart at its release window), verify its traffic is mTLS, then
remove the exception or redo the flip. Record the caller in the
non-mesh caller inventory so the next cluster's flip checks for it.

**Prevention.** This scenario is the reason the migration plan makes
the caller inventory a gating step with named owners, and why
`docs/multi-cluster.md` extends that inventory across clusters
before any cluster flips. Also use the soak: run the destination
namespace at STRICT as an override before the mesh flip, and let
PERMISSIVE-period telemetry show which callers still arrive in
plaintext. A caller you can see coming is a caller you can migrate.

## Quarterly disaster drill checklist

Run these in a staging mesh or against a canary cluster, once a
quarter, and write down what actually happened each time.

- [ ] Kill one cluster's worth of endpoints for a test service
      (scale to zero) and confirm callers fail over to another
      cluster and fail back when it returns.
- [ ] Block traffic between two clusters (firewall rule or gateway
      shutdown) and confirm alerts fire on gateway errors and frozen
      endpoint counts, and that local traffic stays clean.
- [ ] Check the certificate dashboard: root and every intermediate
      show time-to-expiry, and the 90, 30, and 7 day alerts exist
      and reach a human.
- [ ] Rotate one intermediate CA in the canary cluster using the
      runbook, including the rollback step, and time it.
- [ ] Scale the east-west gateway in one cluster to zero and confirm
      detection, the failover decision, and restoration all match
      scenario (d).
- [ ] Push a deliberately bad AuthorizationPolicy to the canary
      cluster only, confirm the soak catches it, and practice the
      git revert path end to end.
- [ ] Stop istiod in the canary cluster and confirm existing traffic
      continues, proxy sync alerts fire, and recovery resyncs every
      proxy.
- [ ] Pick one real cross-cluster caller and prove from telemetry
      whether it arrives as mTLS or plaintext, so the caller
      inventory is checked against reality, not memory.
- [ ] Review the drill notes from last quarter and confirm every
      follow-up item was closed or explicitly carried over.
