#!/usr/bin/env bash
# Deploy the demo workloads with no sidecars. This is the state of a
# platform before migration starts: everything talks plaintext and
# everything works. The verification at this stage should pass with
# plaintext calls from every client, including the ops namespace.
set -euo pipefail

cd "$(dirname "$0")/.."

kubectl apply -f manifests/namespaces.yaml
kubectl apply -f manifests/team-a/
kubectl apply -f manifests/team-b/
kubectl apply -f manifests/ops/

kubectl rollout status deployment/catalog-v1 -n team-a --timeout=180s
kubectl rollout status deployment/checkout-v1 -n team-a --timeout=180s
kubectl rollout status deployment/storefront -n team-b --timeout=180s
kubectl rollout status deployment/reviews -n team-b --timeout=180s
kubectl rollout status deployment/legacy-client -n ops --timeout=180s

echo "Baseline deployed. Pod container counts (expect 1/1, no sidecars yet):"
kubectl get pods -n team-a -n team-b -n ops
