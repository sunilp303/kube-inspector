# k8s-triage

A Kubernetes diagnostic CLI that gives you a **60-second cluster health snapshot** and **layer-by-layer deep dives** — automatically running `kubectl` commands when cluster access is available, printing manual runbooks when it isn't.

The right first answer to "my cluster is slow" is never a tool name — it's:
> **"Slow where? For whom? Measured how?"**

This tool helps you work through every layer systematically.

---

## Quick Start

```bash
git clone https://github.com/sunilp303/kube-inspector.git
cd kube-inspector
chmod +x triage.sh
./triage.sh
```

No dependencies beyond `kubectl`, `bash`, and `python3` (standard on most systems).

---

## Usage

```bash
./triage.sh [OPTIONS]

Options:
  --layer=LAYER        Which layer(s) to check (default: all)
                       all | control-plane | nodes | workloads | network
  --namespace=NS       Scope workload/network checks to a namespace
  --output=FORMAT      text (default) | json
  --no-color           Disable ANSI colors (useful for log files)
  -h, --help
```

### Examples

```bash
# Full diagnostic on all layers
./triage.sh

# Check only workloads in the production namespace
./triage.sh --layer=workloads --namespace=production

# Control plane health check only
./triage.sh --layer=control-plane

# Save a plain-text report
./triage.sh --no-color | tee k8s-report-$(date +%Y%m%d).txt

# JSON output (pipeable to jq)
./triage.sh --output=json | jq .
```

---

## What It Checks

### Summary (always runs first)

A single-screen cluster health snapshot:

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  CLUSTER HEALTH SNAPSHOT — 2026-05-07 14:32:01
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  [INFO]  Endpoint: https://k8s.example.com
  [OK]    Nodes          : 8/8 Ready
  [OK]    Node Pressure  : none
  [CRIT]  Unhealthy Pods : 3 across 2 namespace(s)
  [WARN]  Warning Events : 12 total
```

### Layer 1 — Control Plane

| Check | What it looks for |
|---|---|
| API server `/healthz` | Server up and responding |
| API request latency p99 | >1s is a warning |
| etcd `/healthz/etcd` | etcd reachable and healthy |
| Component statuses | Scheduler, CM, etcd healthy |
| Scheduler pods | Running, low restarts |
| Long-pending pods | Scheduler backlog indicator |
| Controller manager pods | Running, low restarts |

### Layer 2 — Nodes / Infra

| Check | What it looks for |
|---|---|
| Node conditions | `MemoryPressure`, `DiskPressure`, `PIDPressure`, `Ready=False` |
| Allocatable vs capacity | CPU/memory headroom per node |
| NoSchedule taints | Taints blocking pod placement |
| Node Warning events | Kubelet errors, evictions |

### Layer 3 — Pod / Workload

| Check | What it looks for |
|---|---|
| CrashLoopBackOff | restartCount >5 or waiting=CrashLoopBackOff |
| OOMKilled | `lastState.terminated.reason=OOMKilled` |
| Pending pods | Pods stuck in Pending, with scheduling events |
| Image pull errors | `ErrImagePull`, `ImagePullBackOff` |
| CPU/memory usage | `kubectl top pods` (requires metrics-server) |
| Probe failures | Readiness/liveness Warning events |

### Layer 4 — Network

| Check | What it looks for |
|---|---|
| DNS resolution | Live `nslookup` inside cluster |
| CoreDNS pods | Running status and restart count |
| CNI DaemonSets | All nodes have a CNI agent |
| kube-proxy pods | Running, not crashing |
| Empty service endpoints | Services with no backing pods |
| Ingress controller | Pod status and recent error events |
| Network Warning events | Connection refused, timeout events |

---

## Guide-Only Mode

If `kubectl` isn't available or can't reach the cluster, `triage.sh` automatically switches to **guide-only mode**: it prints the exact manual commands to run, organized by layer.

Each layer also has a standalone runbook in `runbooks/`:

| Runbook | When to use |
|---|---|
| [runbooks/control-plane.md](runbooks/control-plane.md) | API slow, pods not scheduling, etcd issues |
| [runbooks/nodes.md](runbooks/nodes.md) | Node NotReady, disk/memory pressure, kubelet issues |
| [runbooks/workloads.md](runbooks/workloads.md) | CrashLoop, OOM, pending pods, image pull errors |
| [runbooks/network.md](runbooks/network.md) | DNS failures, service unreachable, ingress 502 |

Each runbook includes: symptoms → first questions → diagnostic commands → decision tree → fix patterns.

---

## Requirements

- `bash` 4+
- `kubectl` configured with valid kubeconfig
- `python3` (for JSON parsing — available on all major distros)
- `kubectl top` checks require [metrics-server](https://github.com/kubernetes-sigs/metrics-server)

---

## Project Structure

```
kube-inspector/
├── triage.sh              # Main entry point
├── lib/
│   ├── common.sh          # Shared utilities (colors, helpers, kubectl check)
│   ├── summary.sh         # High-altitude snapshot
│   ├── control_plane.sh   # Layer 1: control plane
│   ├── nodes.sh           # Layer 2: nodes / infra
│   ├── workloads.sh       # Layer 3: pod / workload
│   └── network.sh         # Layer 4: network
└── runbooks/
    ├── control-plane.md
    ├── nodes.md
    ├── workloads.md
    └── network.md
```

---

## Contributing

PRs welcome. Each layer is a self-contained `lib/*.sh` file — add new checks there.
New scenarios belong in the corresponding `runbooks/*.md` decision tree.
