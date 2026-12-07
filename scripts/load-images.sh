#!/usr/bin/env bash
# Load the demo images into the kind cluster from the operator machine,
# so cluster nodes never pull from Docker Hub.
#
# How this maps to production: in production the same image names are
# served by the internal registry (on EKS, an ECR registry) and nodes
# pull from there. Here, the operator pulls the two public images once,
# retags them to the internal registry names used by the manifests, and
# kind loads them straight into the node. The manifests never change.
#
# Requires: docker (or podman with a docker compatible socket) and kind
# on the operator machine.
set -euo pipefail

CLUSTER_NAME="${CLUSTER_NAME:-istio-migration}"
REGISTRY="${INTERNAL_REGISTRY:-registry.internal.example.com}"

IMAGES=(
  "kennethreitz/httpbin:latest ${REGISTRY}/demo/httpbin:latest"
  "curlimages/curl:latest ${REGISTRY}/demo/curl:latest"
)

for pair in "${IMAGES[@]}"; do
  # shellcheck disable=SC2086
  set -- ${pair}
  echo "Pulling $1 on the operator machine and retagging as $2"
  docker pull "$1"
  docker tag "$1" "$2"
  echo "Loading $2 into kind cluster ${CLUSTER_NAME}"
  kind load docker-image --name "${CLUSTER_NAME}" "$2"
done

echo "Images loaded. Nodes will use the local copies (imagePullPolicy: IfNotPresent)."
