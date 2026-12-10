# Validation: what was actually run, and where

An honest record, kept the same way as the author's earlier project
repos: what was verified, in which environment, and what is scripted
but not yet run live. Nothing in this file claims a result that was
not observed.

## Verified in this environment (the build sandbox)

Environment: a small Linux VM (4 vCPU visible, about 8 GB RAM) with no
working container runtime. Details and the raw output are in
`evidence/00-environment-check.txt`.

| Check | Result |
| --- | --- |
| Static test suite (`tests/test_manifests.py`), 24 tests: namespace setup, workload manifests, policy staging (PERMISSIVE then STRICT as the same object), three enforcement levels, canary and mirror config, script wiring, plus the PQC stage overlay and its script (added Dec 9, 2026) | All 24 passed. Output: `evidence/01-static-verification.txt` |
| PQC stage facts checked against the upstream pilot-discovery reference (istio.io, read Dec 9, 2026): COMPLIANCE_POLICY=pqc enforces X25519MLKEM768, TLS 1.3, and the two AES-GCM suites, and is labeled experimental | Matched the reference text. The live kind run of the PQC stage has NOT been done in this environment (no container runtime, same blocker as the main demo); the verification commands in `docs/post-quantum.md` are scripted, not yet observed live |
| Guardrail tests: no public registry references in production manifests, every image uses the internal registry placeholder, no platform specific APIs in production manifests, ExternalSecret template marked and value free | Passed, part of the 24 |
| Portability check: the same manifests rendered with EKS (ECR), GKE (Artifact Registry), and AKS (ACR) registry names; parsed YAML identical except image fields; image paths identical across platforms | Passed. Output: `evidence/02-portability-check.txt` |
| Shell syntax of every script (`bash -n`) | Passed for all scripts in `scripts/` |
| YAML validity of every manifest and policy file | Passed (parsed by the test suite) |

## Not run live, and why

The full demo (`scripts/run-demo.sh`: kind cluster, Istio install,
staged enrollment, live traffic checks) was **not** run in this
environment. The blocker is concrete and was observed, not assumed:

- No Docker daemon, and no `kind`, `kubectl`, or `istioctl` binaries
  installed.
- Podman is present, but it cannot start containers here: its
  fuse-overlayfs mount fails with "fuse: device not found" because
  there is no `/dev/fuse` device in the sandbox. kind needs a working
  container runtime, so a cluster cannot start.

The raw evidence is in `evidence/00-environment-check.txt`. No live
output, screenshots, or traffic results are presented anywhere in this
repo, because none were produced here.

## What is scripted and ready to run

On any machine with Docker, kind, kubectl, and istioctl (about 4 GB
of free memory), one command reproduces the full live run and writes
real output for every stage into `evidence/`:

```bash
scripts/run-demo.sh
```

Stages it runs and verifies live, in order: cluster and Istio install
(mesh PERMISSIVE), baseline with no sidecars (plaintext works from
every caller), enroll team-a, enroll team-b, namespace override
(team-b STRICT early), workload override (catalog pinned STRICT on
one port), and the mesh-wide STRICT flip (plaintext from the non-mesh
client fails, mTLS from the meshed client succeeds). The live checks
are implemented in `scripts/verify.sh`, one stage argument per phase.

## Known gaps between the demo and production

- The demo runs one kind cluster. The plan's multi-cluster sequence is
  documented and diagrammed but exercised only as a repeated
  per-cluster procedure, not as a live two cluster run.
- The ExternalSecret manifest is a marked template. ESO was not
  installed in this environment (no cluster), so the secrets pattern
  is verified statically: template shape, placeholder paths, no
  values.
- Demo images are the public httpbin and curl images, loaded locally
  under internal registry names. In production they are mirrored
  images in the internal registry, per `docs/guardrails.md`.
- The Istio minimal profile is used to fit small machines. Production
  installs would normally use the default or demo profile and an
  ingress gateway; neither changes the migration sequence.
