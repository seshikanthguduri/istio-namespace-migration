#!/usr/bin/env bash
# The final step of the migration, run only after every namespace is
# enrolled and the PERMISSIVE soak is clean: flip the mesh-wide
# PeerAuthentication from PERMISSIVE to STRICT.
# This is one field on one object, and it is the point of no easy return,
# so the plan treats it as its own change with its own approval.
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Before:"
kubectl get peerauthentication default -n istio-system -o jsonpath='{.spec.mtls.mode}'
echo

kubectl apply -f policy/stage-2-strict/mesh-peerauthentication.yaml

echo "After:"
kubectl get peerauthentication default -n istio-system -o jsonpath='{.spec.mtls.mode}'
echo
echo "Give the new policy a few seconds to reach every sidecar before verifying."
sleep 10
