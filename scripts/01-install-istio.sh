#!/usr/bin/env bash
# Install Istio with the minimal profile and the stage 1 policy:
# the mesh-wide PeerAuthentication starts at PERMISSIVE.
# The minimal profile installs istiod only, which is all the demo needs
# for pod to pod mTLS inside the cluster. On a bigger machine the demo
# profile also works; it just uses more memory.
set -euo pipefail

cd "$(dirname "$0")/.."

istioctl install --skip-confirmation \
  --set profile=minimal \
  --set values.pilot.resources.requests.cpu=100m \
  --set values.pilot.resources.requests.memory=256Mi \
  --set values.global.proxy.resources.requests.cpu=25m \
  --set values.global.proxy.resources.requests.memory=32Mi

kubectl apply -f policy/stage-1-permissive/mesh-peerauthentication.yaml

echo "Istio installed. Mesh-wide mTLS mode:"
kubectl get peerauthentication default -n istio-system -o jsonpath='{.spec.mtls.mode}'
echo
