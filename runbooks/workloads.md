# Runbook: Pod / Workload

## Symptoms

- Pod in `CrashLoopBackOff`
- Container keeps restarting
- Pod stuck in `Pending`
- Application is slow (CPU throttled)
- Pod exits with OOMKilled
- Image never pulls

## First Questions

> "Which workload? Which namespace? When did it start?"

- Is it one pod or a whole Deployment?
- Did a new version deploy recently? (`kubectl rollout history deployment/<name>`)
- Is it resource-related or application-level?

---

## Diagnostic Commands

### 1. Pod overview

```bash
# All pods, all namespaces
kubectl get pods -A

# Filter unhealthy
kubectl get pods -A | grep -Ev "Running|Completed"

# Specific namespace
kubectl get pods -n <namespace>
```

### 2. CrashLoopBackOff — what's the crash reason?

```bash
# Current logs
kubectl logs -n <namespace> <pod> [--container=<container>]

# Previous crash logs (most useful — shows what killed the process)
kubectl logs -n <namespace> <pod> --previous [--container=<container>]

# Restart count and last state
kubectl describe pod -n <namespace> <pod> | grep -A10 "Last State:"
```

### 3. OOMKilled diagnosis

```bash
# Show last terminated reason for all pods
kubectl get pods -A -o json \
  | jq -r '.items[] | .metadata.namespace + "/" + .metadata.name + " " +
    (.status.containerStatuses[]? | .name + " " +
    (.lastState.terminated.reason // "none"))' \
  | grep OOMKilled

# Check limits vs actual usage
kubectl describe pod -n <namespace> <pod> | grep -A5 "Limits:"
kubectl top pod -n <namespace> <pod>
```

### 4. Pod stuck in Pending — why?

```bash
kubectl describe pod -n <namespace> <pod>
# Look at "Events:" section at the bottom — the scheduler will explain exactly why

# Common messages:
# "Insufficient cpu" → add nodes or reduce requests
# "0/N nodes are available: N node(s) had taint..." → toleration missing
# "pod has unbound immediate PersistentVolumeClaims" → PVC not bound
```

### 5. Image pull failures

```bash
kubectl describe pod -n <namespace> <pod> | grep -A5 "Events:"
# Look for: ErrImagePull, ImagePullBackOff

# Diagnose:
# - Image name typo?
# - Private registry: is imagePullSecret set?
# - Registry rate limit? (Docker Hub: 100/6h unauthenticated)
kubectl get secret -n <namespace>  # look for registry credentials
```

### 6. CPU throttling

```bash
# Requires metrics-server
kubectl top pods -n <namespace>
kubectl top pods -A | sort -k3 -rh | head -20

# Check if limits are set too low:
kubectl describe pod -n <namespace> <pod> | grep -A5 "Limits:"
# If cpu limit << actual usage → throttling → use Prometheus:
# rate(container_cpu_cfs_throttled_seconds_total[5m]) / rate(container_cpu_cfs_periods_total[5m])
# >0.25 (25%) is a concern
```

### 7. Readiness / Liveness probe failures

```bash
kubectl describe pod -n <namespace> <pod>
# Events like: "Liveness probe failed: HTTP probe failed with statuscode: 503"

kubectl get events -n <namespace> \
  --field-selector="involvedObject.name=<pod>,type=Warning" \
  --sort-by=.lastTimestamp
```

### 8. Deployment rollout issues

```bash
kubectl rollout status deployment/<name> -n <namespace>
kubectl rollout history deployment/<name> -n <namespace>

# Roll back if broken version deployed:
kubectl rollout undo deployment/<name> -n <namespace>
```

---

## Decision Tree

```
Pod not healthy?
│
├─ CrashLoopBackOff ─────────────────► kubectl logs <pod> --previous
│   │                                   Read the crash reason — it's always in the logs
│   ├─ Exit code 137 (OOMKilled) ────► Increase memory limit or fix memory leak
│   ├─ Exit code 1 (app error) ──────► App bug — check logs
│   └─ Exit code 128+signal ─────────► Killed by OS signal — check liveness probe config
│
├─ OOMKilled ────────────────────────► Raise memory limit OR fix memory leak
│                                       Profile with: kubectl exec <pod> -- top
│
├─ Pending ──────────────────────────► kubectl describe pod → Events section
│   ├─ "Insufficient cpu/memory" ────► Scale cluster or lower requests
│   ├─ "taint" / "toleration" ──────► Add toleration or remove taint
│   ├─ "PVC not bound" ──────────────► Check PVC/PV status, StorageClass
│   └─ No events at all ─────────────► Scheduler not running → control-plane runbook
│
├─ ImagePullBackOff ─────────────────► Check image name, tag, imagePullSecret
│
├─ Running but slow ─────────────────► kubectl top pod — high CPU with low limit → throttling
│                                       Raise CPU limit or optimize code
│
└─ Running but traffic not reaching ─► Check readiness probe
                                        kubectl get endpoints -n <ns> <service>
                                        → if empty: pod not Ready → probe failing
```

---

## Fix Patterns

| Root Cause | Signal | Fix |
|---|---|---|
| OOMKilled | lastState.terminated.reason=OOMKilled | Raise `resources.limits.memory`, fix leak |
| CPU throttling | >25% throttle ratio in Prometheus | Raise `resources.limits.cpu` |
| Missing resource limits | No limits set | Always set `requests` and `limits` |
| Bad liveness probe | Kills healthy pod → crash loop | Increase `initialDelaySeconds`, tune thresholds |
| Bad readiness probe | Pod Running but no traffic | Fix probe path/port, endpoints = 0 |
| ImagePullBackOff | Wrong image name or no pull secret | Fix image ref, add `imagePullSecrets` |
| Pending forever | No schedulable nodes | Check node capacity, taints, node selectors |
| Init container crash | Pod stuck in Init | `kubectl logs <pod> -c <init-container-name>` |
