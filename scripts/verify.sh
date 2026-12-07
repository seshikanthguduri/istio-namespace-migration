#!/usr/bin/env bash
# Verify the claims of the migration at whatever stage the cluster is in.
#
# Usage: scripts/verify.sh <stage>
#   stage = baseline | permissive | override | workload | strict
#
# Checks, mapped to the claims in docs/migration-plan.md:
#   1. Sidecar present on enrolled workloads (2 containers per pod).
#   2. Plaintext call from the non-mesh legacy client succeeds under
#      PERMISSIVE and fails after the STRICT flip.
#   3. mTLS call from the meshed storefront client succeeds at every
#      stage, including after STRICT.
#   4. With the namespace override applied, plaintext into team-b fails
#      while plaintext into team-a still succeeds, proving the namespace
#      policy overrides the mesh default.
# Exit code is 0 only if every check for the stage passes.
set -uo pipefail

STAGE="${1:?usage: verify.sh <baseline|permissive|override|workload|strict>}"
CATALOG_URL="http://catalog.team-a.svc.cluster.local/get"
FAILURES=0

note() { echo "CHECK: $1"; }
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }

call_from() {
  # $1 namespace, $2 deployment. Prints the HTTP status code, or 000.
  kubectl exec -n "$1" "deployment/$2" -c "$(kubectl get deployment "$2" -n "$1" -o jsonpath='{.spec.template.spec.containers[0].name}')" \
    -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${CATALOG_URL}" 2>/dev/null || echo "000"
}

expect_call() {
  # $1 label, $2 namespace, $3 deployment, $4 want: ok|blocked
  local code
  code="$(call_from "$2" "$3")"
  if [ "$4" = "ok" ] && [ "${code}" = "200" ]; then
    pass "$1 (HTTP ${code})"
  elif [ "$4" = "blocked" ] && [ "${code}" != "200" ]; then
    pass "$1 (HTTP ${code}, blocked as expected)"
  else
    fail "$1 (HTTP ${code}, wanted $4)"
  fi
}

sidecar_check() {
  # $1 namespace, $2 label selector
  local total withsidecar
  total="$(kubectl get pods -n "$1" -l "$2" --no-headers 2>/dev/null | wc -l)"
  withsidecar="$(kubectl get pods -n "$1" -l "$2" --no-headers 2>/dev/null | awk '$2 ~ /^2\// {c++} END {print c+0}')"
  if [ "${total}" -gt 0 ] && [ "${total}" = "${withsidecar}" ]; then
    pass "sidecars present on all ${total} pod(s) matching $2 in $1"
  else
    fail "sidecars in $1 for $2: ${withsidecar}/${total} pods have a sidecar"
  fi
}

case "${STAGE}" in
  baseline)
    note "baseline: no sidecars, plaintext works from everywhere"
    expect_call "legacy client (ops) to catalog, plaintext" ops legacy-client ok
    expect_call "storefront (team-b) to catalog, plaintext" team-b storefront ok
    ;;
  permissive)
    note "permissive: team-a and team-b enrolled, mesh still PERMISSIVE"
    sidecar_check team-a app=catalog
    sidecar_check team-b app=storefront
    expect_call "legacy client (ops) to catalog, plaintext still allowed" ops legacy-client ok
    expect_call "storefront (team-b) to catalog, mTLS" team-b storefront ok
    ;;
  override)
    note "override: team-b namespace policy is STRICT while mesh is PERMISSIVE"
    REVIEWS_URL="http://reviews.team-b.svc.cluster.local/get"
    code="$(kubectl exec -n ops deployment/legacy-client -c legacy-client -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${REVIEWS_URL}" 2>/dev/null || echo "000")"
    if [ "${code}" != "200" ]; then
      pass "legacy client (ops) to reviews in team-b, plaintext blocked by namespace override (HTTP ${code})"
    else
      fail "legacy client (ops) to reviews in team-b, plaintext got through (HTTP ${code})"
    fi
    expect_call "legacy client (ops) to catalog in team-a, plaintext still allowed by mesh default" ops legacy-client ok
    expect_call "storefront (team-b) to catalog, mTLS still fine" team-b storefront ok
    ;;
  workload)
    note "workload: catalog pinned to STRICT on port 8080 while its namespace stays PERMISSIVE"
    expect_call "legacy client (ops) to catalog, plaintext blocked by workload policy" ops legacy-client blocked
    CHECKOUT_URL="http://checkout.team-a.svc.cluster.local/get"
    code="$(kubectl exec -n ops deployment/legacy-client -c legacy-client -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${CHECKOUT_URL}" 2>/dev/null || echo "000")"
    if [ "${code}" = "200" ]; then
      pass "legacy client (ops) to checkout in the same namespace, plaintext still allowed (HTTP ${code})"
    else
      fail "legacy client (ops) to checkout, plaintext blocked but the workload policy should not affect it (HTTP ${code})"
    fi
    expect_call "storefront (team-b) to catalog, mTLS still fine" team-b storefront ok
    ;;
  strict)
    note "strict: mesh-wide STRICT after the flip"
    sidecar_check team-a app=catalog
    sidecar_check team-b app=storefront
    expect_call "legacy client (ops) to catalog, plaintext now blocked" ops legacy-client blocked
    expect_call "storefront (team-b) to catalog, mTLS still works" team-b storefront ok
    ;;
  *)
    echo "Unknown stage: ${STAGE}" >&2
    exit 2
    ;;
esac

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "RESULT: all checks passed for stage ${STAGE}."
else
  echo "RESULT: ${FAILURES} check(s) failed for stage ${STAGE}."
  exit 1
fi
