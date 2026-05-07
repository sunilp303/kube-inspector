# Runbook: Nodes / Infra

## Symptoms

- Pods stuck in `Pending` with "Insufficient cpu/memory" events
- Pods being evicted
- Node shows `NotReady`
- Kubelet restarting repeatedly
- New pods not scheduling to a specific node

## First Questions

> "Which node? Since when? What changed?"

- Is it one node or multiple?
- Did node count change recently? (scale-down, spot interruption?)
- Did a deployment spike resource consumption?

---

## Diagnostic Commands

### 1. Node overview

```bash
kubectl get nodes -o wide
# Check STATUS, ROLES, AGE, VERSION

kubectl get nodes
# Look for NotReady, SchedulingDisabled
```

### 2. Node conditions (the ground truth)

```bash
kubectl describe nodes | grep -A8 "Conditions:"
# Healthy node: MemoryPressure=False, DiskPressure=False, PIDPressure=False, Ready=True

# For a single node:
kubectl describe node <node-name> | grep -A8 "Conditions:"
```

### 3. Capacity vs allocated resources

```bash
kubectl describe node <node-name> | grep -A10 "Allocated resources:"
# Watch for: cpu/memory requests near 100% — new pods won't schedule
```

### 4. Taints blocking scheduling

```bash
kubectl get nodes -o json | jq -r '.items[] | "\(.metadata.name): \(.spec.taints // [] | map("\(.key)=\(.value // ""):\(.effect)") | join(", "))"'

# Or for a specific node:
kubectl describe node <node-name> | grep -A5 "Taints:"
```

### 5. Events for a node

```bash
kubectl get events -A \
  --field-selector="involvedObject.kind=Node,involvedObject.name=<node-name>" \
  --sort-by=.lastTimestamp | tail -20
```

### 6. Kubelet logs (on the node or via journald)

```bash
# If you have SSH access:
journalctl -u kubelet -n 100 --no-pager

# Or from a debug pod:
kubectl debug node/<node-name> -it --image=ubuntu -- journalctl -u kubelet -n 50
```

### 7. Disk usage on node

```bash
kubectl debug node/<node-name> -it --image=ubuntu -- df -h
# /var/lib/docker or /var/lib/containerd near full → image GC issues
```

---

## Decision Tree

```
Node NotReady or pods can't schedule?
│
├─ MemoryPressure=True ──────────────► Node OOM
│                                       Check which pods consume most: kubectl top pods -A
│                                       Look for missing limits, evict low-priority pods
│
├─ DiskPressure=True ───────────────► Disk full
│                                       df -h on node — likely /var/lib/containerd
│                                       kubelet will evict pods to free space
│                                       Fix: image GC, PV issues, log rotation
│
├─ PIDPressure=True ────────────────► Too many processes
│                                       Check for fork bombs, pods with many threads
│
├─ Ready=False ─────────────────────► Kubelet not reporting
│                                       SSH in, check kubelet service
│                                       journalctl -u kubelet -n 50
│                                       Network partition between node and API server?
│
├─ NoSchedule taint present ────────► Intentional (cordoned) or forgotten taint
│                                       kubectl cordon/uncordon, check taint reason
│
└─ Capacity nearly full ────────────► Over-committed cluster
                                        Add nodes or reduce pod resource requests
                                        Check for pods with no requests set (they cost 0 but use real CPU/mem)
```

---

## Fix Patterns

| Root Cause | Signal | Fix |
|---|---|---|
| OOM on node | MemoryPressure=True, eviction events | Set memory limits on all pods, add nodes |
| Disk pressure | DiskPressure=True | `crictl rmi --prune`, check PVs, fix log rotation |
| Kubelet crash loop | Node NotReady, kubelet restarts | Check kubelet config, TLS certs expiry |
| Spot/preemptible interruption | Node suddenly NotReady + new node joining | Normal — ensure PodDisruptionBudgets are set |
| Forgotten cordon | NoSchedule taint, no reason | `kubectl uncordon <node>` |
| Resource fragmentation | Lots of small pods, no room for big pod | Check pod bin-packing, use Vertical Pod Autoscaler |
