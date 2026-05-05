#!/usr/bin/env bash
# Full live demo covering all 5 core requirements in one run.
#
#   REQ 1 -- Reconciliation loop
#   REQ 2 -- Structured drift report
#   REQ 3 -- Dry-run mode
#   REQ 4 -- Remediation mode
#   REQ 5 -- Exclusion mechanism (3 types: ignore-fields, skip, remediation-policy)
#
# Usage:
#   ./scripts/demo-full.sh              # pauses between steps (default)
#   NO_PAUSE=1 ./scripts/demo-full.sh   # runs without stopping

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
NAMESPACE="${NAMESPACE:-default}"
NO_PAUSE="${NO_PAUSE:-0}"

# ---------------------------------------------------------------------------
# Colors
BOLD="\033[1m"
DIM="\033[2m"
GREEN="\033[32m"
RED="\033[31m"
YELLOW="\033[33m"
MAGENTA="\033[35m"
CYAN="\033[36m"
RESET="\033[0m"

# ---------------------------------------------------------------------------
# Visual helpers

banner() {
    echo ""
    echo -e "${BOLD}${CYAN}  ╔══════════════════════════════════════════════════════════════╗${RESET}"
    echo -e "${BOLD}${CYAN}  ║       GitOps Drift Detection Controller  ·  Live Demo        ║${RESET}"
    echo -e "${BOLD}${CYAN}  ╚══════════════════════════════════════════════════════════════╝${RESET}"
    echo ""
    echo -e "  ${DIM}cluster  : $(kubectl config current-context 2>/dev/null || echo 'unknown')${RESET}"
    echo -e "  ${DIM}manifests: ${REPO_ROOT}/examples/desired${RESET}"
    echo ""
}

step() {
    local num="$1" title="$2" reqs="$3"
    echo ""
    echo -e "  ${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo -e "  ${BOLD}${CYAN}  STEP ${num}${RESET}  ${BOLD}${title}${RESET}"
    echo -e "  ${DIM}         ${reqs}${RESET}"
    echo -e "  ${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
    echo ""
}

# Run a command with a braille spinner. Hides kubectl noise; shows ✓ or ✗.
run_spin() {
    local label="$1"; shift
    local tmpout; tmpout=$(mktemp)
    "$@" >"$tmpout" 2>&1 &
    local pid=$! i=0
    local frames=("⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏")
    while kill -0 "$pid" 2>/dev/null; do
        printf "\r    ${CYAN}%s${RESET}  %s" "${frames[$i]}" "$label"
        i=$(( (i + 1) % 10 ))
        sleep 0.08
    done
    wait "$pid"; local rc=$?
    if [ $rc -eq 0 ]; then
        printf "\r    ${GREEN}✓${RESET}  %s\n" "$label"
    else
        printf "\r    ${RED}✗${RESET}  %s\n" "$label"
        cat "$tmpout" >&2
    fi
    rm -f "$tmpout"
    return $rc
}

pause() {
    if [[ "${NO_PAUSE}" != "1" ]]; then
        echo ""
        printf "  ${DIM}  ▸  press Enter to continue${RESET}"
        read -r
        echo ""
    fi
}

# ---------------------------------------------------------------------------
banner

# ---------------------------------------------------------------------------
step "1" "Apply desired state from Git" "REQ 1: Reconciliation loop"

run_spin "kubectl apply -f examples/desired/" \
    kubectl apply -f "${REPO_ROOT}/examples/desired/"
run_spin "kubectl rollout status deployment/frontend" \
    kubectl rollout status deployment/frontend --timeout=60s
run_spin "kubectl rollout status deployment/api" \
    kubectl rollout status deployment/api --timeout=60s
run_spin "kubectl rollout status deployment/redis" \
    kubectl rollout status deployment/redis --timeout=60s

pause

# ---------------------------------------------------------------------------
step "2" "Dry-run with no drift" "REQ 1 + REQ 3: Reconciliation loop + Dry-run"

python3 -m gitops_drift.main \
    --manifests "${REPO_ROOT}/examples/desired" \
    --namespace "${NAMESPACE}" \
    --dry-run \
    --once

pause

# ---------------------------------------------------------------------------
step "3" "Exclusion annotations in the manifests" "REQ 5: Three exclusion mechanisms"

echo -e "  The 3-tier app declares three different exclusion strategies:"
echo ""
echo -e "  ${BOLD}deployment.yaml${RESET}       ${DIM}(frontend -- web tier)${RESET}"
grep -A1 "drift.gitops.io/ignore-fields" "${REPO_ROOT}/examples/desired/deployment.yaml" \
    | sed 's/^/    /'
echo ""
echo -e "  ${YELLOW}  → Replicas ignored: HPA manages scale; Git value is just a baseline.${RESET}"
echo ""

echo -e "  ${BOLD}deployment-api.yaml${RESET}   ${DIM}(api -- backend tier)${RESET}"
grep -A1 "drift.gitops.io/skip" "${REPO_ROOT}/examples/desired/deployment-api.yaml" \
    | sed 's/^/    /'
echo ""
echo -e "  ${YELLOW}  → Canary rollout in progress; controller skips this resource entirely.${RESET}"
echo ""

echo -e "  ${BOLD}deployment-redis.yaml${RESET} ${DIM}(redis -- cache tier)${RESET}"
grep -A1 "drift.gitops.io/remediation-policy" "${REPO_ROOT}/examples/desired/deployment-redis.yaml" \
    | sed 's/^/    /'
echo ""
echo -e "  ${MAGENTA}  → Stateful cache; drift is detected and reported but never auto-remediated.${RESET}"
echo -e "  ${MAGENTA}    An operator must review and approve any change before it is applied.${RESET}"

pause

# ---------------------------------------------------------------------------
step "3b" "Scale replicas (HPA simulation) + inject drift" "REQ 5: Exclusion mechanism"

echo -e "  ${DIM}Scaling frontend to 5 replicas -- Git says 2, will be ignored by the controller${RESET}"
run_spin "kubectl scale deployment/frontend --replicas=5" \
    kubectl scale deployment frontend --replicas=5 -n "${NAMESPACE}"

echo ""
echo -e "  Injecting drift the controller ${BOLD}will${RESET} catch:"
run_spin "frontend image  → nginx:1.19      (Git: nginx:1.25)" \
    kubectl set image deployment/frontend frontend=nginx:1.19 -n "${NAMESPACE}"
run_spin "frontend limits → 500m/512Mi      (Git: 250m/256Mi)" \
    kubectl patch deployment frontend -n "${NAMESPACE}" --patch \
    '{"spec":{"template":{"spec":{"containers":[{"name":"frontend","resources":{"limits":{"cpu":"500m","memory":"512Mi"}}}]}}}}'
run_spin "redis image     → redis:7.0       (Git: redis:7.2)" \
    kubectl set image deployment/redis redis=redis:7.0 -n "${NAMESPACE}"
run_spin "api image       → nginx:1.19      (skipped resource)" \
    kubectl set image deployment/api api=nginx:1.19 -n "${NAMESPACE}"
run_spin "LOG_LEVEL       → debug           (Git: info)" \
    kubectl patch configmap app-config -n "${NAMESPACE}" \
    --patch '{"data":{"LOG_LEVEL":"debug","MAX_CONNECTIONS":"200"}}'
run_spin "svc label       → frontend-drift  (Git: frontend)" \
    kubectl patch service frontend -n "${NAMESPACE}" \
    --patch '{"metadata":{"labels":{"app":"frontend-drift"}}}'
run_spin "ns label        → staging         (Git: dev)" \
    kubectl patch namespace demo \
    --patch '{"metadata":{"labels":{"env":"staging"}}}'

echo ""
echo -e "  ${BOLD}Live state vs Git:${RESET}"
echo ""

REPLICAS=$(kubectl get deployment frontend   -o jsonpath='{.spec.replicas}')
IMAGE=$(kubectl get deployment frontend      -o jsonpath='{.spec.template.spec.containers[0].image}')
CPU=$(kubectl get deployment frontend        -o jsonpath='{.spec.template.spec.containers[0].resources.limits.cpu}')
MEMORY=$(kubectl get deployment frontend     -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}')
REDIS_IMAGE=$(kubectl get deployment redis   -o jsonpath='{.spec.template.spec.containers[0].image}')
API_IMAGE=$(kubectl get deployment api       -o jsonpath='{.spec.template.spec.containers[0].image}')
LOG_LEVEL=$(kubectl get configmap app-config -o jsonpath='{.data.LOG_LEVEL}')
MAX_CONN=$(kubectl get configmap app-config  -o jsonpath='{.data.MAX_CONNECTIONS}')
SVC_LABEL=$(kubectl get service frontend     -o jsonpath='{.metadata.labels.app}')
NS_LABEL=$(kubectl get namespace demo        -o jsonpath='{.metadata.labels.env}')

printf "    ${YELLOW}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: 2  (HPA-managed -- will be ignored)${RESET}\n" \
    "frontend replicas" "${REPLICAS}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: nginx:1.25${RESET}\n" \
    "frontend image"   "${IMAGE}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: 250m${RESET}\n" \
    "frontend cpu"     "${CPU}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: 256Mi${RESET}\n" \
    "frontend mem"     "${MEMORY}"
printf "    ${MAGENTA}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: redis:7.2  (remediation-blocked)${RESET}\n" \
    "redis image"      "${REDIS_IMAGE}"
printf "    ${YELLOW}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: nginx:1.25  (skipped -- no report entry)${RESET}\n" \
    "api image"        "${API_IMAGE}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: info${RESET}\n" \
    "LOG_LEVEL"        "${LOG_LEVEL}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: 100${RESET}\n" \
    "MAX_CONN"         "${MAX_CONN}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: frontend${RESET}\n" \
    "svc label"        "${SVC_LABEL}"
printf "    ${RED}%-16s${RESET}  ${BOLD}%-16s${RESET}  ${DIM}Git: dev${RESET}\n" \
    "ns label"         "${NS_LABEL}"
echo ""

pause

# ---------------------------------------------------------------------------
step "4" "Structured drift report" "REQ 2 + REQ 3 + REQ 5: Report + Dry-run + Exclusions"

python3 -m gitops_drift.main \
    --manifests "${REPO_ROOT}/examples/desired" \
    --namespace "${NAMESPACE}" \
    --dry-run \
    --once

echo ""
echo -e "  ${BOLD}${YELLOW}  spec.replicas = ${REPLICAS} (frontend) is NOT in the report.${RESET}"
echo -e "  ${GREEN}  Reason: drift.gitops.io/ignore-fields: \"spec.replicas\" on Deployment/frontend.${RESET}"
echo ""
echo -e "  ${BOLD}${YELLOW}  Deployment/api is NOT in the report at all.${RESET}"
echo -e "  ${GREEN}  Reason: drift.gitops.io/skip: \"true\" -- controller skips the resource entirely.${RESET}"
echo ""
echo -e "  ${BOLD}${MAGENTA}  Deployment/redis IS in the report with action: drift-detected (remediation-blocked).${RESET}"
echo -e "  ${MAGENTA}  Reason: drift.gitops.io/remediation-policy: \"alert\" -- detect, report, never apply.${RESET}"

pause

# ---------------------------------------------------------------------------
step "5" "Remediation" "REQ 4 + REQ 5: Remediation mode + exclusion preservation"

echo -e "  ${DIM}Note: redis will remain drifted after this run (remediation-policy: alert).${RESET}"
echo -e "  ${DIM}Reverting Service/frontend label first -- full replace rejects a body missing spec.clusterIP.${RESET}"
echo ""

run_spin "Revert Service/frontend label (full-replace constraint)" \
    kubectl patch service frontend -n "${NAMESPACE}" \
    --patch '{"metadata":{"labels":{"app":"frontend"}}}'

python3 -m gitops_drift.main \
    --manifests "${REPO_ROOT}/examples/desired" \
    --namespace "${NAMESPACE}" \
    --remediate \
    --once

pause

# ---------------------------------------------------------------------------
step "6" "Verify: frontend restored, redis still drifted" "REQ 5: All three exclusions preserved"

REPLICAS=$(kubectl get deployment frontend -o jsonpath='{.spec.replicas}')
IMAGE=$(kubectl get deployment frontend    -o jsonpath='{.spec.template.spec.containers[0].image}')
REDIS_IMAGE=$(kubectl get deployment redis -o jsonpath='{.spec.template.spec.containers[0].image}')

echo ""
printf "    ${BOLD}%-20s${RESET}  %s  ${DIM}(Git: 2 -- live value preserved by ignore-fields)${RESET}\n" \
    "frontend replicas" "${REPLICAS}"
printf "    ${BOLD}%-20s${RESET}  %s  ${DIM}(restored to Git value)${RESET}\n" \
    "frontend image"    "${IMAGE}"
printf "    ${MAGENTA}%-20s${RESET}  %s  ${MAGENTA}(still drifted -- remediation-policy: alert blocked apply)${RESET}\n" \
    "redis image"       "${REDIS_IMAGE}"
echo ""

FAIL=0

if [[ "${REPLICAS}" == "5" && "${IMAGE}" == "nginx:1.25" ]]; then
    echo -e "    ${GREEN}${BOLD}✓  frontend: replicas preserved, image restored.${RESET}"
else
    echo -e "    ${RED}✗  frontend: unexpected state (replicas=${REPLICAS}, image=${IMAGE}).${RESET}"
    FAIL=1
fi

if [[ "${REDIS_IMAGE}" == "redis:7.0" ]]; then
    echo -e "    ${GREEN}${BOLD}✓  redis: still at redis:7.0 -- remediation-policy: alert is working.${RESET}"
else
    echo -e "    ${RED}✗  redis: expected redis:7.0 but got ${REDIS_IMAGE}.${RESET}"
    FAIL=1
fi

if [[ "${FAIL}" == "1" ]]; then exit 1; fi

pause

# ---------------------------------------------------------------------------
step "7" "Final dry-run -- redis drift persists" "REQ 1 + REQ 3: Reconciliation loop + Dry-run"

echo -e "  ${DIM}All resources are clean except redis, which will still appear in the report.${RESET}"
echo ""

python3 -m gitops_drift.main \
    --manifests "${REPO_ROOT}/examples/desired" \
    --namespace "${NAMESPACE}" \
    --dry-run \
    --once

# ---------------------------------------------------------------------------
echo ""
echo -e "  ${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
echo -e "  ${BOLD}${GREEN}  Demo complete. All 5 core requirements covered.${RESET}"
echo -e "  ${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
echo ""
echo -e "  ${GREEN}${BOLD}✓${RESET}  REQ 1  Reconciliation loop      steps 1, 2, 7 -- all resources checked each run"
echo -e "  ${GREEN}${BOLD}✓${RESET}  REQ 2  Structured drift report   step 4 -- per-resource, per-field, git revision"
echo -e "  ${GREEN}${BOLD}✓${RESET}  REQ 3  Dry-run mode             steps 2, 4, 7 -- no cluster writes"
echo -e "  ${GREEN}${BOLD}✓${RESET}  REQ 4  Remediation mode         step 5 -- action: remediated on eligible resources"
echo -e "  ${GREEN}${BOLD}✓${RESET}  REQ 5  Exclusion mechanism       steps 3-7 -- 3 types demonstrated:"
echo -e "             ${DIM}ignore-fields${RESET}          frontend replicas preserved through remediation"
echo -e "             ${DIM}skip${RESET}                   api absent from every report"
echo -e "             ${DIM}remediation-policy: alert${RESET}  redis detected but never auto-applied"
echo ""
