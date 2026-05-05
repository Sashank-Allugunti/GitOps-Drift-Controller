#!/usr/bin/env bash
# Injects the same drift used in the runbook without changing Git manifests.
# Assumes a running cluster with the desired manifests already applied.

set -euo pipefail

NAMESPACE="${NAMESPACE:-default}"

echo "==> Deployment/frontend: changing image to nginx:1.19..."
kubectl set image deployment/frontend frontend=nginx:1.19 -n "${NAMESPACE}"

echo "==> Deployment/frontend: bumping resource limits..."
kubectl patch deployment frontend -n "${NAMESPACE}" --patch \
  '{"spec":{"template":{"spec":{"containers":[{"name":"frontend","resources":{"limits":{"cpu":"500m","memory":"512Mi"}}}]}}}}'

echo "==> Deployment/redis: changing image to redis:7.0..."
kubectl set image deployment/redis redis=redis:7.0 -n "${NAMESPACE}"

echo "==> Deployment/api: changing image to nginx:1.19 (skipped resource)..."
kubectl set image deployment/api api=nginx:1.19 -n "${NAMESPACE}"

echo "==> ConfigMap/app-config: changing config values..."
kubectl patch configmap app-config -n "${NAMESPACE}" \
  --patch '{"data":{"LOG_LEVEL":"debug","MAX_CONNECTIONS":"200"}}'

echo "==> Service/frontend: changing metadata label..."
kubectl patch service frontend -n "${NAMESPACE}" \
  --patch '{"metadata":{"labels":{"app":"frontend-drift"}}}'

echo "==> Namespace/demo: changing env label..."
kubectl patch namespace demo \
  --patch '{"metadata":{"labels":{"env":"staging"}}}'

echo ""
echo "Drift injected. Run dry-run detection next:"
echo "  python3 -m gitops_drift.main --manifests ./examples/desired --namespace ${NAMESPACE} --dry-run --once"
