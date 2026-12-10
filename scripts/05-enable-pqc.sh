#!/usr/bin/env bash
# Stage 3, optional and separate: turn on post-quantum key exchange
# across the mesh. Run this only after the stage 2 STRICT flip has
# soaked and every workload is enrolled. A peer that cannot offer the
# hybrid group X25519MLKEM768 fails its handshake once this lands, so
# treat it like the STRICT flip: its own change, its own window.
#
# What this does:
#   1. Reinstalls with the PQC overlay, which sets the istiod env var
#      COMPLIANCE_POLICY=pqc (Istio 1.27 or later, experimental).
#   2. Restarts istiod and waits for the rollout.
#   3. Prints the setting back so the change is verified, not assumed.
# Proxies pick up the restricted TLS profile on their next config push
# or restart. Restart workloads namespace by namespace, the same way
# the migration enrolled them, if you need the change to land at once.
set -euo pipefail

cd "$(dirname "$0")/.."

istioctl install --skip-confirmation \
  --set profile=minimal \
  --set values.pilot.resources.requests.cpu=100m \
  --set values.pilot.resources.requests.memory=256Mi \
  --set values.global.proxy.resources.requests.cpu=25m \
  --set values.global.proxy.resources.requests.memory=32Mi \
  -f manifests/pqc/istiooperator-pqc.yaml

kubectl rollout restart deployment/istiod -n istio-system
kubectl rollout status deployment/istiod -n istio-system

echo "COMPLIANCE_POLICY on istiod:"
kubectl get deployment istiod -n istio-system \
  -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="COMPLIANCE_POLICY")].value}'
echo
echo "Next: verify a proxy received the restricted profile, see docs/post-quantum.md"
