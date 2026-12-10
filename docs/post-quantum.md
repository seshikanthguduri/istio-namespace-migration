# Post-quantum key exchange, as a stage after the migration

The migration plan in this repo ends at mesh-wide mTLS STRICT. This
page covers the step that comes after it: making the handshakes
themselves resistant to a future quantum attacker who records traffic
today and decrypts it later (harvest now, decrypt later).

## What Istio offers today

Istio 1.27 added a compliance policy value for exactly this. Setting
the istiod environment variable `COMPLIANCE_POLICY` to `pqc` makes the
control plane override the TLS settings of every runtime component,
Envoy proxies included:

- TLS 1.3 only.
- Key exchange restricted to one group, `X25519MLKEM768`, the hybrid
  of classical X25519 and ML-KEM-768 (FIPS 203). An attacker has to
  break both halves to recover a session key.
- Cipher suites restricted to `TLS_AES_128_GCM_SHA256` and
  `TLS_AES_256_GCM_SHA384`.

The upstream reference (pilot-discovery environment variables) labels
this policy experimental, and warns that setting the policy in the
control plane is necessary but not sufficient for a compliance claim:
validated cryptographic modules are a separate requirement.

## What it does not do

Key exchange and certificates are different problems.

- Workload certificates in Istio are still classical. Sidecars default
  to RSA or ECDSA keys, and the istiod CA signs with a classical key.
  Post-quantum signatures (ML-DSA, FIPS 204) are not in a released
  Istio at the time of writing. Upstream work is in progress.
- Anything outside the mesh (a client calling a gateway over plain
  TLS, a database connection) is only covered where the compliance
  policy reaches: in-mesh mTLS, gateway TLS, and the xDS channel.

So the honest claim after enabling this stage is: mesh handshakes use
a post-quantum-safe key exchange. It is not: the mesh is fully
post-quantum.

## Why it is a stage, not a default

A peer that cannot offer `X25519MLKEM768` fails the handshake once
this lands. That is the same shape of risk as the STRICT flip, so it
gets the same treatment:

1. Finish the namespace migration and the STRICT flip first.
2. Soak. Inventory anything that talks to the mesh from outside it
   (the cross-cluster caller inventory in `docs/multi-cluster.md`
   covers the multi-cluster version of this list).
3. Enable the PQC stage in its own window, one cluster at a time in a
   multi-cluster mesh, canary cluster first.
4. Roll back by removing the overlay and reinstalling, which restores
   the default curve list. Rollback is a config change, not a data
   migration.

Ambient mode note: in ambient, the policy must be set on ztunnel as
well as on istiod, or node-level traffic keeps negotiating classical
groups.

## The change in this repo

- `manifests/pqc/istiooperator-pqc.yaml` is an install overlay that
  sets `COMPLIANCE_POLICY` to `pqc` on istiod.
- `scripts/05-enable-pqc.sh` applies it, restarts istiod, and prints
  the setting back for verification.

## How to verify it worked

Do not trust the install output. Check the pushed config:

1. The env var is set on istiod:

   ```bash
   kubectl get deployment istiod -n istio-system \
     -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="COMPLIANCE_POLICY")].value}'
   ```

2. A proxy received the restricted profile. The TLS context of its
   listeners and clusters should list only the hybrid group:

   ```bash
   istioctl proxy-config listener <pod> -n <namespace> -o json | grep -i mlkem
   istioctl proxy-config cluster <pod> -n <namespace> -o json | grep -i mlkem
   ```

3. A classical-only client can no longer connect to an enrolled
   workload, while a normal in-mesh call still succeeds. The failure
   is the evidence the restriction is real.

The static checks for the overlay live in `tests/test_manifests.py`.
The live checks above are part of the kind run described in
`docs/validation.md`; see that file for what has actually been run.
