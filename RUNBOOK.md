# GitOps Drift Detection Controller: Runbook

Quick reference for running the controller locally, injecting drift, and verifying both dry-run and remediation.

## Prerequisites

- Python 3.9+
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) or [k3d](https://k3d.io/#installation)
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- [jq](https://jqlang.github.io/jq/)
- Docker Desktop (needs to be running before anything else)

```bash
brew install python@3.11 kind kubectl jq
```

Docker Desktop has to be installed separately. Start it before moving on:

```bash
docker info
```

---

## Optional shortcut: skip steps 1-4 with Docker

If you have Docker and kind installed, `scripts/docker-demo.sh` handles setup and a first dry-run without a local Python environment:

```bash
./scripts/docker-demo.sh
```

To keep the cluster running and continue from step 5:

```bash
KEEP_CLUSTER=true ./scripts/docker-demo.sh
```

> **Linux note:** Docker Desktop is Mac/Windows only. On Linux, set `DOCKER_HOST_ADDR=172.17.0.1` before running the script.

---

## 1. Create a local cluster (kind or k3d)

### kind

```bash
./scripts/setup-kind.sh
```

Creates a cluster called `drift-demo`. If you already have a cluster, skip this and check that `kubectl config current-context` points at the right one.

To create it manually:

```bash
kind create cluster --name drift-demo
kubectl cluster-info --context kind-drift-demo
```

### k3d

k3d runs k3s inside Docker. The controller works against k3s the same way it does against kind.

```bash
brew install k3d
k3d cluster create drift-demo
kubectl config use-context k3d-drift-demo
```

Steps 2 onwards are the same for both. The only difference is the context prefix (`k3d-` vs `kind-`).

To delete a k3d cluster:

```bash
k3d cluster delete drift-demo
```

---

## 2. Install dependencies

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -e ".[dev]"
```

In a new terminal, run `source .venv/bin/activate` from the repo root before running any commands.

```bash
python3 -m gitops_drift.main --help
```

---

## 3. Apply the desired manifests

```bash
kubectl apply -f examples/desired/
```

Check the namespaced resources:

```bash
kubectl get deployments,services,configmaps -n default
```

```
NAME                          READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/api           1/1     1            1           30s
deployment.apps/frontend      2/2     2            2           30s
deployment.apps/redis         1/1     1            1           30s

NAME               TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE
service/frontend   ClusterIP   10.96.xxx.xxx   <none>        80/TCP    30s

NAME                  DATA   AGE
configmap/app-config  5      30s
```

Namespaces are cluster-scoped, so check the demo namespace separately:

```bash
kubectl get namespace demo
```

```
NAME   STATUS   AGE
demo   Active   30s
```

---

## 4. Dry-run with no drift

```bash
python3 -m gitops_drift.main \
  --manifests ./examples/desired \
  --namespace default \
  --dry-run \
  --once
```

```
No drift detected.
  Git revision : <12-char SHA>
```

---

## 5. Inject drift

Start by scaling `frontend` to 5 replicas. The manifest declares `spec.replicas: 2`, but [`drift.gitops.io/ignore-fields: "spec.replicas"`](examples/desired/deployment.yaml#L8) is set -- so this change will not appear in the drift report:

```bash
kubectl scale deployment frontend --replicas=5
```

Then inject the drift the controller will catch. Run all changes at once:

```bash
./scripts/inject-drift.sh
```

Or apply them individually:

```bash
# frontend: image and resource limits
kubectl set image deployment/frontend frontend=nginx:1.19
kubectl patch deployment frontend --patch '{"spec":{"template":{"spec":{"containers":[{"name":"frontend","resources":{"limits":{"cpu":"500m","memory":"512Mi"}}}]}}}}'

# redis: image change (will be detected but not auto-remediated)
kubectl set image deployment/redis redis=redis:7.0

# api: image change (will not appear because the resource is skipped)
kubectl set image deployment/api api=nginx:1.19

# ConfigMap: two keys changed
kubectl patch configmap app-config --patch '{"data":{"LOG_LEVEL":"debug","MAX_CONNECTIONS":"200"}}'

# Service and Namespace: label changes
kubectl patch service frontend --patch '{"metadata":{"labels":{"app":"frontend-drift"}}}'
kubectl patch namespace demo --patch '{"metadata":{"labels":{"env":"staging"}}}'
```

Confirm the images are drifted:

```bash
kubectl get deployment frontend -o jsonpath='{.spec.template.spec.containers[0].image}'
# nginx:1.19

kubectl get deployment redis -o jsonpath='{.spec.template.spec.containers[0].image}'
# redis:7.0

kubectl get deployment api -o jsonpath='{.spec.template.spec.containers[0].image}'
# nginx:1.19
```

---

## 6. Dry-run with drift

```bash
python3 -m gitops_drift.main \
  --manifests ./examples/desired \
  --namespace default \
  --dry-run \
  --once
```

Five drifted resources appear in the report. Two things are absent:

- `spec.replicas` on `Deployment/frontend` -- listed in [`drift.gitops.io/ignore-fields`](examples/desired/deployment.yaml#L8).
- `Deployment/api` entirely -- [`drift.gitops.io/skip: "true"`](examples/desired/deployment-api.yaml#L8) tells the controller to skip it without fetching it.

`Deployment/redis` appears with `drift-detected (dry-run)`. When you run `--remediate` (section 7), its action becomes `drift-detected (remediation-blocked)` because [`drift.gitops.io/remediation-policy: "alert"`](examples/desired/deployment-redis.yaml#L9) blocks auto-apply.

```
Drift Report
  Git revision : <12-char SHA>
============================================================

ConfigMap/app-config (ns: default)
  Action : drift-detected (dry-run)
  Fields : 2 drifted
    data.LOG_LEVEL
      desired : info
      live    : debug
    data.MAX_CONNECTIONS
      desired : 100
      live    : 200

Deployment/frontend (ns: default)
  Action : drift-detected (dry-run)
  Fields : 3 drifted
    spec.template.spec.containers[name=frontend].image
      desired : nginx:1.25
      live    : nginx:1.19
    spec.template.spec.containers[name=frontend].resources.limits.cpu
      desired : 250m
      live    : 500m
    spec.template.spec.containers[name=frontend].resources.limits.memory
      desired : 256Mi
      live    : 512Mi

Deployment/redis (ns: default)
  Action : drift-detected (dry-run)
  Fields : 1 drifted
    spec.template.spec.containers[name=redis].image
      desired : redis:7.2
      live    : redis:7.0

Namespace/demo (ns: )
  Action : drift-detected (dry-run)
  Fields : 1 drifted
    metadata.labels.env
      desired : dev
      live    : staging

Service/frontend (ns: default)
  Action : drift-detected (dry-run)
  Fields : 1 drifted
    metadata.labels.app
      desired : frontend
      live    : frontend-drift

============================================================
Total: 5 resource(s) drifted, 8 field(s) changed
```

`Namespace/demo` shows `ns: ` (empty) because Namespaces are cluster-scoped.

Container paths use `[name=frontend]` instead of `[0]`. Containers are matched by name, so sidecar injection or reordering does not produce false positives.

---

## 7. Remediation

The controller uses a full replace (PUT) for Services. Kubernetes rejects a PUT body that omits `spec.clusterIP` (set at creation, immutable). Revert the Service label before running `--remediate` to avoid a `remediation-failed` action:

```bash
kubectl patch service frontend --patch '{"metadata":{"labels":{"app":"frontend"}}}'
```

Then run remediation:

```bash
python3 -m gitops_drift.main \
  --manifests ./examples/desired \
  --namespace default \
  --remediate \
  --once
```

```
WARNING  root  Remediation mode is ACTIVE -- drift will be corrected automatically
INFO     gitops_drift.reconciler  Reconciling against Git revision <sha>
INFO     gitops_drift.remediator  Remediating ConfigMap/app-config in namespace 'default' (2 field(s) drifted)
INFO     gitops_drift.kubernetes_client  Updated ConfigMap/app-config in namespace 'default'
INFO     gitops_drift.remediator  Remediating Deployment/frontend in namespace 'default' (3 field(s) drifted)
INFO     gitops_drift.kubernetes_client  Updated Deployment/frontend in namespace 'default'
INFO     gitops_drift.reconciler  Remediation blocked for Deployment/redis -- drift.gitops.io/remediation-policy: alert
INFO     gitops_drift.remediator  Remediating Namespace/demo in namespace '' (1 field(s) drifted)
INFO     gitops_drift.kubernetes_client  Updated Namespace/demo in namespace ''

Drift Report
  Git revision : <12-char SHA>
============================================================

ConfigMap/app-config (ns: default)
  Action : remediated
  Fields : 2 drifted
    data.LOG_LEVEL
      desired : info
      live    : debug
    data.MAX_CONNECTIONS
      desired : 100
      live    : 200

Deployment/frontend (ns: default)
  Action : remediated
  Fields : 3 drifted
    spec.template.spec.containers[name=frontend].image
      desired : nginx:1.25
      live    : nginx:1.19
    spec.template.spec.containers[name=frontend].resources.limits.cpu
      desired : 250m
      live    : 500m
    spec.template.spec.containers[name=frontend].resources.limits.memory
      desired : 256Mi
      live    : 512Mi

Deployment/redis (ns: default)
  Action : drift-detected (remediation-blocked)
  Fields : 1 drifted
    spec.template.spec.containers[name=redis].image
      desired : redis:7.2
      live    : redis:7.0

Namespace/demo (ns: )
  Action : remediated
  Fields : 1 drifted
    metadata.labels.env
      desired : dev
      live    : staging

============================================================
Total: 4 resource(s) drifted, 7 field(s) changed
```

`Deployment/redis` is detected and reported but never applied. The `drift.gitops.io/remediation-policy: "alert"` annotation requires an operator to review and approve the change before it is corrected.

Verify the frontend image is restored and replicas are unchanged:

```bash
kubectl get deployment frontend -o jsonpath='{.spec.replicas} {.spec.template.spec.containers[0].image}'
# 5 nginx:1.25
```

Replicas stay at 5. The controller reads the live value for any ignored field before issuing the replace, so HPA-managed values are never overwritten.

Verify redis is still on the drifted image:

```bash
kubectl get deployment redis -o jsonpath='{.spec.template.spec.containers[0].image}'
# redis:7.0
```

Re-run dry-run to confirm only redis remains drifted:

```bash
python3 -m gitops_drift.main \
  --manifests ./examples/desired \
  --namespace default \
  --dry-run \
  --once
```

---

## 8. Continuous loop

Drop `--once` and the controller keeps reconciling every `--interval` seconds (default: 60):

```bash
python3 -m gitops_drift.main \
  --manifests ./examples/desired \
  --namespace default \
  --dry-run \
  --interval 30
```

`Ctrl+C` to stop.

---

## 9. Demo scripts

### Full demo (all 5 core requirements in one run)

Runs through every requirement in order with a pause between each step:

```bash
./scripts/demo-full.sh
```

Press Enter at each pause to advance. To run straight through without stopping:

```bash
NO_PAUSE=1 ./scripts/demo-full.sh
```

Covers in sequence:
1. Apply desired manifests (frontend, api, redis deployments + service + configmap + namespace)
2. Dry-run with no drift
3. Show all three exclusion annotations in the manifests
4. Scale `frontend` replicas to 5 (HPA simulation) and inject drift across 5 resources
5. Dry-run detection -- structured report, `spec.replicas` absent, `api` absent, `redis` blocked
6. Remediation -- eligible resources fixed, `redis` blocked, replica count preserved
7. Final dry-run confirming only `redis` remains drifted

### Drift detection only

Injects drift and runs detection in one shot:

```bash
./scripts/demo-drift.sh
```

To catch drift live mid-run, start the controller in the background, inject drift while it's running, and watch it pick up on the next cycle:

```bash
LOOP=1 ./scripts/demo-drift.sh
```

Override the interval with `INTERVAL=<seconds>`:

```bash
LOOP=1 INTERVAL=30 ./scripts/demo-drift.sh
```

---

## 10. Tests

```bash
pytest -v
```

All tests should pass with no failures. With coverage:

```bash
pytest --cov=src/gitops_drift --cov-report=term-missing
```

---

## 11. Cleanup

```bash
./scripts/cleanup.sh
```

Deletes the kind cluster and cleans up the Docker network.

---

## Troubleshooting

**`ModuleNotFoundError: No module named 'kubernetes'`**
Venv isn't active. `source .venv/bin/activate`, then `pip install -e ".[dev]"` from the repo root.

**`command not found: python`**
macOS doesn't ship a bare `python` binary. Activate the venv or use `python3` directly.

**`Could not load Kubernetes config`**
Run `kubectl cluster-info`. If the cluster is gone, re-run `setup-kind.sh`. If you have multiple contexts, check `kubectl config current-context`.

**`Cannot connect to the Docker daemon`**
Docker Desktop isn't running. `open -a Docker` and give it a moment to start.

**`kind: command not found` after `brew install kind`**
Homebrew isn't on PATH. Source the right shellenv for your machine and retry:
- Apple Silicon: `eval "$(/opt/homebrew/bin/brew shellenv)"`
- Intel: `eval "$(/usr/local/bin/brew shellenv)"`

**Lots of unexpected fields in the drift report**
Don't paste directly from `kubectl get -o yaml` without stripping server-side fields first.

**`ApiException: (409) Conflict` during remediation**
Race between the fetch and replace. The error is logged and skipped; the next loop iteration picks up the fresh state.

**k3d: `kubectl` commands fail with `connection refused` after cluster creation**
k3d may take a few seconds to be ready. Run `kubectl wait --for=condition=Ready node --all --timeout=60s` and retry.

**k3d: context name is wrong**
k3d prefixes cluster names with `k3d-`. If you created `drift-demo`, the context is `k3d-drift-demo`. Check with `kubectl config get-contexts`.
