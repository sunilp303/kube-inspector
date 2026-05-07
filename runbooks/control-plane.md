# Runbook: Control Plane

## Symptoms

- API calls are slow or timing out
- `kubectl` commands hang or return 504
- New pods are not being scheduled
- Resources aren't being reconciled (Deployments stuck, HPA not scaling)

## First Questions

> "Slow where? For whom? Measured how?"

- Is it all API calls or specific resources? (`kubectl get nodes` vs `kubectl get pods -A`)
- Is it a single user or cluster-wide?
- When did it start? (`kubectl get events -A --sort-by=.lastTimestamp | tail -30`)

---

## Diagnostic Commands

### 1. API Server health

```bash
kubectl get --raw /healthz
# Expected: ok

kubectl get --raw /livez
# Expected: ok

kubectl get --raw /readyz
# Expected: ok
```

### 2. API Server latency (needs cluster-admin)

```bash
kubectl get --raw /metrics \
  | grep 'apiserver_request_duration_seconds_bucket' \
  | grep 'quantile="0.99"' \
  | head -5
# >1s = warning, >3s = critical
```

### 3. etcd health

```bash
kubectl get --raw /healthz/etcd
# Expected: ok

# If you have direct etcd access:
etcdctl endpoint health --endpoints=<etcd-endpoint>:2379
```

### 4. Component statuses

```bash
kubectl get componentstatuses
# All components should show "Healthy"
```

### 5. Scheduler

```bash
# Check scheduler pod
kubectl get pods -n kube-system -l component=kube-scheduler

# Check for pending pods (scheduler backlog)
kubectl get pods -A --field-selector=status.phase=Pending

# Events from scheduler
kubectl get events -A \
  --field-selector='reportingComponent=default-scheduler,type=Warning' \
  --sort-by=.lastTimestamp | tail -20
```

### 6. Controller Manager

```bash
kubectl get pods -n kube-system -l component=kube-controller-manager

# Check logs for errors
kubectl logs -n kube-system -l component=kube-controller-manager --tail=50
```

### 7. API server logs (if running in kube-system)

```bash
kubectl logs -n kube-system -l component=kube-apiserver --tail=100 \
  | grep -i "error\|slow\|timeout\|panic"
```

---

## Decision Tree

```
API calls slow or failing?
│
├─ /healthz != "ok" ──────────────► API server down or degraded
│                                    Check pod, logs, disk on control-plane node
│
├─ /healthz/etcd != "ok" ─────────► etcd issue
│                                    Check etcd fsync latency, disk I/O
│                                    etcdctl endpoint health
│
├─ componentstatuses unhealthy ───► Scheduler or CM down
│                                    Check pod status, logs
│
├─ Pending pods, scheduler ok ───► Resource exhaustion or taints
│                                    → go to nodes runbook
│
└─ All healthy but still slow ───► Check API server request latency metrics
                                    Look for large list queries, watch storms
                                    kubectl get --raw /metrics | grep apiserver_request_duration
```

---

## Fix Patterns

| Root Cause | Signal | Fix |
|---|---|---|
| etcd disk pressure | etcd fsync p99 > 10ms | Move etcd to SSD, separate disk |
| etcd leader election | frequent leader changes in logs | Check network between control-plane nodes |
| API server overload | high request duration, list storms | Add pagination (`--limit`), reduce watch clients |
| Scheduler not running | pods stuck Pending with no events | Restart scheduler pod |
| Controller manager not running | Deployments not reconciling | Restart CM pod |
| Control plane node resource starved | high CPU/mem on control-plane node | Scale up control-plane or restrict load |
