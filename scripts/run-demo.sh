#!/usr/bin/env bash
# Run the whole demo end to end and capture the output of every stage
# into evidence/ as text files. On a machine with Docker (or another
# kind provider), this is the single command that reproduces the run:
#
#   scripts/run-demo.sh
#
# Stages:
#   00 cluster, 01 istio install, 02 image load and baseline,
#   03 enroll team-a,
#   04 enroll team-b, 05 namespace override, 06 workload override,
#   07 STRICT flip,
#   with scripts/verify.sh run after each stage.
set -uo pipefail

cd "$(dirname "$0")/.."
mkdir -p evidence

run_stage() {
  local file="$1"; shift
  echo "=== $* ==="
  "$@" 2>&1 | tee "evidence/${file}"
  return "${PIPESTATUS[0]}"
}

run_stage 01-cluster-and-istio.txt bash -c './scripts/00-create-cluster.sh && ./scripts/01-install-istio.sh'
run_stage 02-baseline.txt bash -c './scripts/load-images.sh && ./scripts/02-deploy-baseline.sh && ./scripts/verify.sh baseline'
run_stage 03-enroll-team-a.txt bash -c './scripts/03-enroll-namespace.sh team-a && ./scripts/verify.sh permissive'
run_stage 04-enroll-team-b.txt bash -c './scripts/03-enroll-namespace.sh team-b'
run_stage 05-namespace-override.txt bash -c 'kubectl apply -f policy/namespace-override/team-b-peerauthentication.yaml && ./scripts/verify.sh override'
run_stage 06-workload-override.txt bash -c 'kubectl apply -f policy/namespace-override/team-a-workload-peerauthentication.yaml && ./scripts/verify.sh workload && kubectl delete -f policy/namespace-override/team-a-workload-peerauthentication.yaml'
run_stage 07-strict-flip.txt bash -c './scripts/04-flip-strict.sh && ./scripts/verify.sh strict'

echo
echo "Demo run complete. Evidence files:"
ls -1 evidence/
