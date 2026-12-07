#!/usr/bin/env bash
# Enroll ONE namespace into the mesh, then migrate its workloads one at a
# time at simulated release windows.
#
# Usage: scripts/03-enroll-namespace.sh <namespace> [deployment ...]
#
# With no deployment list, every deployment in the namespace is migrated.
# The sleep between restarts stands in for the real release windows in
# the plan: in production each workload restarts when its own team ships
# its next release, not when the platform team says so.
set -euo pipefail

NS="${1:?usage: 03-enroll-namespace.sh <namespace> [deployment ...]}"
shift || true

echo "Enrolling namespace ${NS}: adding the injection label."
kubectl label namespace "${NS}" istio-injection=enabled --overwrite

if [ "$#" -gt 0 ]; then
  DEPLOYMENTS="$@"
else
  DEPLOYMENTS="$(kubectl get deployments -n "${NS}" -o jsonpath='{.items[*].metadata.name}')"
fi

for dep in ${DEPLOYMENTS}; do
  echo "Release window for ${dep}: rolling restart so new pods get a sidecar."
  kubectl rollout restart "deployment/${dep}" -n "${NS}"
  kubectl rollout status "deployment/${dep}" -n "${NS}" --timeout=180s
  echo "Pods for ${dep} now:"
  kubectl get pods -n "${NS}" -l "app=$(kubectl get deployment "${dep}" -n "${NS}" -o jsonpath='{.spec.selector.matchLabels.app}')"
  sleep "${RELEASE_WINDOW_GAP:-5}"
done

echo "Namespace ${NS} migrated. Sidecar check:"
kubectl get pods -n "${NS}"
