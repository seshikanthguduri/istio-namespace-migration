#!/usr/bin/env bash
# Create the local kind cluster used by the demo.
# One cluster is enough to prove the migration mechanics. The plan in
# docs/migration-plan.md repeats the same sequence per cluster in a real
# rollout. A second cluster can be added with CLUSTER_NAME=cluster-2.
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-istio-migration}"

if kind get clusters | grep -qx "${CLUSTER_NAME}"; then
  echo "Cluster ${CLUSTER_NAME} already exists, reusing it."
else
  kind create cluster --name "${CLUSTER_NAME}" --wait 120s
fi

kubectl cluster-info --context "kind-${CLUSTER_NAME}"
echo "Cluster ${CLUSTER_NAME} is ready."
