#!/usr/bin/env bash
# Delete the demo cluster.
set -euo pipefail
CLUSTER_NAME="${CLUSTER_NAME:-istio-migration}"
kind delete cluster --name "${CLUSTER_NAME}"
echo "Cluster ${CLUSTER_NAME} deleted."
