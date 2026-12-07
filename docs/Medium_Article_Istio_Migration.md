# Turning On mTLS Without Taking the Mesh Down: A Namespace at a Time

## How to migrate production workloads into Istio gradually, keep every caller working, and save the one dangerous step for last

![A service mesh lighting up one neighborhood at a time](images/header.png)

Every service mesh migration talk I have heard ends at the same slide: mTLS everywhere, STRICT mode, zero trust, done. Nobody shows the middle. The middle is where the migration actually lives, and the middle is where it usually breaks.

Here is the break, concretely. You flip the mesh to STRICT on a Friday because the security review wants it done. On Monday, a batch job that was never part of the mesh cannot reach the services it has called for two years. An external integration starts failing TLS handshakes. A tooling pod in a namespace nobody owns gets connection resets. None of these callers did anything wrong. They were simply never in the mesh, and STRICT does not care why a caller has no sidecar. It just refuses the connection.

So the real problem of a mesh migration is not turning mTLS on. Istio makes that part easy. The real problem is sequencing: getting every workload inside the mesh, in an order the product teams can live with, while the callers that will never join are found and dealt with before they become an outage. This is the approach I use, and I have written it up as an open plan with a runnable demo so it can be shown instead of just described.

## The one rule that shapes everything else

Do not enable the mesh everywhere at once. Migrate one namespace at a time, cluster by cluster, with the owning team engaged for each namespace. Flip mTLS to STRICT globally only after every workload is inside the mesh.

Everything else in the plan is a consequence of that rule. The mesh runs PERMISSIVE for the whole migration, which means a workload with a sidecar and a workload without one can still talk to each other. That single setting is what makes a gradual rollout possible at all. A team that migrates in week two does not break the team migrating in week nine, and neither of them breaks the batch job that will never migrate.

![The phased rollout: platform prep, namespace enrollment, a PERMISSIVE soak, and the STRICT flip as its own final change](images/rollout-stages.png)

*The four stages. STRICT is the last step, not the first, and it gets its own change window.*

## How a namespace actually migrates

The sequence per namespace is short, and it is deliberately boring.

**Engage the owning team first.** Agree the order of namespaces, the change windows, and who approves each step. This sounds like process for its own sake until you skip it once and force a restart on a team in the middle of their own release.

**Prepare the namespace.** Confirm it is in a clean state before enrolling it. Where the namespace configuration itself is being rebuilt, empty the namespace first so nothing is running while its mesh configuration goes in. Where only sidecar enrollment is needed, skip the drain. A rolling restart per workload achieves the same thing with less drama. Decide per namespace, with the owning team.

**Enroll with a label.** Applying the sidecar injection label to the namespace is the whole enrollment. From that point, any pod that starts in the namespace gets a sidecar.

**Let workloads migrate at their own release windows.** This is the part people push back on, because it feels slow. It is also the part that makes the migration survivable. A workload picks up its sidecar when it restarts for its next normal release. The platform team never force restarts a product team's workload mid cycle to meet a migration schedule. The restart that adds the sidecar is the same restart the release was going to do anyway, so from the team's point of view, the release notes gain one line.

**Validate before moving on.** Sidecar present, proxy config correct, no unexpected 503s, application health unchanged. Only when a namespace is fully migrated and stable does the next one start.

## The developer's case, because the migration needs it

A mesh migration is a negotiation whether you admit it or not. Product teams can stall it forever with perfectly reasonable objections, so the plan has to answer those objections in the developer's terms, not the platform team's.

- **No code changes.** No new libraries, no SDK, no configuration change in the application. The sidecar is added by the platform at pod level. The image is untouched.
- **One restart, at your own release window.** There is no separate migration restart and no platform imposed schedule.
- **Nothing breaks mid migration.** PERMISSIVE mode means migrated and unmigrated callers can both reach the service, and the service can call out to either.
- **Rollback is a label.** If anything looks wrong in the window, removing the namespace label and restarting returns the workloads to exactly how they ran before. No code or data is involved.
- **You can check it yourself.** Two or three commands show whether the pods have sidecars and whether the sidecar is healthy.

The honest costs get stated up front, because a case that hides them stops being believed. Pods carry the sidecar's CPU and memory share. Long lived connections, streaming, websockets, long lived gRPC, drain on the restart, so those workloads go into low traffic windows and their teams hear about it in advance, plainly. And the final STRICT flip can break callers nobody inventoried, which is why the inventory is a gating step with named owners, not a hope.

## Enforcement has levels, and the levels are the tool

Istio enforces mTLS through PeerAuthentication policies, and they exist at three levels: mesh, namespace, and workload. The more specific level wins. Most migration pain comes from treating the mesh level as the only switch. It is not. It is the bluntest of the three.

During the migration the mesh level stays PERMISSIVE. Per workload DestinationRules set the client TLS mode explicitly as each workload migrates, instead of relying on mesh wide defaults. And the namespace level is the fine tuning tool: a team that is ready early can go STRICT inside its own namespace without forcing the rest of the platform. In the demo, one team does exactly that while the mesh around it is still PERMISSIVE.

![Each namespace soaks in PERMISSIVE after enrolling, can go STRICT on its own scope, and the mesh flips only when every workload is in](images/permissive-to-strict.png)

*Namespaces move on their own clocks. The caller that never joins the mesh is inventoried and gets an explicit exception, not a surprise.*

Only when every workload in the cluster is migrated does the mesh level flip to STRICT, per cluster, as its own change with its own window and approval. Before that flip, the non mesh callers get inventoried: batch jobs, external integrations, tooling in other clusters. Each one needs an explicit exception or a plan, decided before the flip rather than discovered after it.

The behavior teams already depend on survives all of this. Traffic mirroring is configured per route, so a workload keeps its mirroring as it migrates. Canary releases and A/B splits live in the same route configuration they always did. The demo keeps a canary split and a small mirror running at every stage to prove the point, and the newer Istio version gets validated through those same canary releases, so the upgrade path and the migration path are the same controlled motion.

## Two guardrails that are not optional

**Images come from the internal registry only.** Workloads never pull from Docker Hub directly. Public images get mirrored into the organization's own registry, ECR, Artifact Registry, ACR, whichever the platform uses, and the demo follows the same rule by loading images locally instead of letting nodes pull from a public registry. A mesh migration that quietly introduces a public registry dependency has traded one problem for another.

**Secrets never sit in plain manifests.** The External Secrets pattern delivers them from the secret engine the organization already chose, Vault or an equivalent, and the manifests carry references, not values. This matters during a migration specifically because mesh configuration multiplies the number of YAML files people copy around, and copied YAML is where secrets go to leak.

## It runs anywhere Kubernetes runs

The production target this plan was written against is EKS, and the demo runs on kind, because a demo you can run on a laptop is a demo people actually run. But nothing in the sequence depends on either. Everything uses standard Kubernetes and Istio APIs, so the same manifests and the same order of operations run on EKS, GKE, AKS, and self managed clusters. What changes per platform is the plumbing at the edges: the registry name, and the identity the secrets operator uses, IRSA on EKS, Workload Identity on GKE and AKS. The rollout itself never changes. The repo includes per platform notes and a portability check that renders the same manifests against the different registry names and confirms only the image fields move.

## What I verified, and what I did not

Honesty section, because mesh writing has too little of it.

The manifests, the policy staging, and both guardrails are covered by a static test suite, 22 checks, and they pass. The portability claim above is exercised by that suite, not just asserted. The demo scripts run the full sequence on kind: create the cluster, install Istio in PERMISSIVE, deploy the workloads without sidecars, enroll one namespace, enroll the second, apply its namespace level STRICT override, then flip the mesh to STRICT and verify that plaintext fails while mTLS keeps working.

What I did not do is run that live sequence on the machine I wrote this on, because it has no Docker on it, and I am not going to dress up static verification as a live run. The evidence folder in the repo says exactly that, in plain words, and the run script reproduces the whole thing end to end on any machine with Docker and kind. If you run it and something breaks, that is a bug report I want.

## The point

Mesh migrations fail on sequencing and consent, not on technology. The technology has a PERMISSIVE mode precisely so you do not have to do this in one jump. Use it. Migrate a namespace at a time, at the pace of the teams who own the workloads, let the ready teams go STRICT early on their own scope, inventory the callers who will never join, and save the global flip for the day it is boring. A STRICT flip that is boring is a STRICT flip that worked.

The full plan, the manifests, the staged policies, the demo scripts, the tests, and the evidence are here: https://github.com/seshikanthguduri/istio-namespace-migration
