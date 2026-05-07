#!/usr/bin/env bash
# Workload layer: CrashLoops, OOMKills, throttling, pending, image pull errors

run_workloads() {
  section "LAYER 3 — POD / WORKLOAD"

  local ns_arg
  ns_arg=$(ns_flag)

  if [ "$LIVE_MODE" = false ]; then
    warn "Guide-only mode. See runbooks/workloads.md for manual steps."
    echo ""
    echo "    \$ kubectl get pods $ns_arg"
    echo "    \$ kubectl get pods $ns_arg -o json | jq '[.items[] | select(.status.containerStatuses[]?.restartCount > 5)]'"
    echo "    \$ kubectl get pods $ns_arg -o json | jq '[.items[] | select(.status.containerStatuses[]?.lastState.terminated.reason==\"OOMKilled\")]'"
    echo "    \$ kubectl top pods $ns_arg"
    return
  fi

  local pod_json
  pod_json=$(kubectl get pods $ns_arg -o json 2>/dev/null)

  # --- CrashLoopBackOff & high restart counts ---
  info "CrashLoopBackOff / High Restarts (>5)"
  local crash_found=false
  echo "$pod_json" | python3 - <<'EOF'
import sys, json

RED    = '\033[0;31m'
YELLOW = '\033[1;33m'
GREEN  = '\033[0;32m'
CYAN   = '\033[0;36m'
RESET  = '\033[0m'

def crit(s): print(f"{RED}  [CRIT]{RESET} {s}")
def ok(s):   print(f"{GREEN}  [OK]  {RESET} {s}")

data = json.load(sys.stdin)
found = []
for pod in data.get("items", []):
  ns   = pod["metadata"].get("namespace","?")
  name = pod["metadata"]["name"]
  for cs in pod["status"].get("containerStatuses", []):
    restarts = cs.get("restartCount", 0)
    state    = cs.get("state", {})
    waiting  = state.get("waiting", {}).get("reason", "")
    if restarts > 5 or waiting == "CrashLoopBackOff":
      found.append((ns, name, cs["name"], restarts, waiting or "Running"))

if found:
  for ns, pod, container, r, reason in sorted(found, key=lambda x: -x[3]):
    crit(f"  {ns}/{pod}  container={container}  restarts={r}  state={reason}")
else:
  ok("  None found")
EOF

  echo ""
  # --- OOMKilled ---
  info "OOMKilled containers"
  echo "$pod_json" | python3 - <<'EOF'
import sys, json

RED   = '\033[0;31m'
GREEN = '\033[0;32m'
RESET = '\033[0m'

def crit(s): print(f"{RED}  [CRIT]{RESET} {s}")
def ok(s):   print(f"{GREEN}  [OK]  {RESET} {s}")

data = json.load(sys.stdin)
found = []
for pod in data.get("items", []):
  ns   = pod["metadata"].get("namespace","?")
  name = pod["metadata"]["name"]
  for cs in pod["status"].get("containerStatuses", []):
    last = cs.get("lastState", {}).get("terminated", {})
    if last.get("reason") == "OOMKilled":
      found.append((ns, name, cs["name"], last.get("finishedAt","?")))

if found:
  for ns, pod, container, ts in found:
    crit(f"  {ns}/{pod}  container={container}  OOMKilled at {ts}")
else:
  ok("  None found")
EOF

  echo ""
  # --- Pending pods ---
  info "Pods stuck in Pending"
  kubectl get pods $ns_arg \
    --field-selector=status.phase=Pending \
    --no-headers 2>/dev/null \
    | while read -r ns name ready status restarts age; do
        warn "  ${ns}/${name}  age=${age}"
        # Show the scheduling event for why
        kubectl describe pod -n "$ns" "$name" 2>/dev/null \
          | grep -A3 "Events:" \
          | tail -3 \
          | awk '{print "    " $0}'
      done
  local pending_count
  pending_count=$(kubectl get pods $ns_arg --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l | tr -d ' ')
  [ "$pending_count" -eq 0 ] 2>/dev/null && ok "  None"

  echo ""
  # --- Image pull errors ---
  info "Image pull errors (ErrImagePull / ImagePullBackOff)"
  echo "$pod_json" | python3 - <<'EOF'
import sys, json

RED   = '\033[0;31m'
GREEN = '\033[0;32m'
RESET = '\033[0m'

def crit(s): print(f"{RED}  [CRIT]{RESET} {s}")
def ok(s):   print(f"{GREEN}  [OK]  {RESET} {s}")

data = json.load(sys.stdin)
found = []
for pod in data.get("items", []):
  ns   = pod["metadata"].get("namespace","?")
  name = pod["metadata"]["name"]
  for cs in pod["status"].get("containerStatuses", []) + pod["status"].get("initContainerStatuses", []):
    reason = cs.get("state", {}).get("waiting", {}).get("reason", "")
    if reason in ("ErrImagePull", "ImagePullBackOff"):
      image = cs.get("image","?")
      found.append((ns, name, cs["name"], image, reason))

if found:
  for ns, pod, container, image, reason in found:
    crit(f"  {ns}/{pod}  container={container}  image={image}  reason={reason}")
else:
  ok("  None found")
EOF

  echo ""
  # --- CPU throttling (requires metrics-server) ---
  info "CPU / Memory usage (requires metrics-server)"
  if kubectl top pods $ns_arg --no-headers 2>/dev/null | head -1 | grep -q "."; then
    echo ""
    kubectl top pods $ns_arg --no-headers 2>/dev/null \
      | sort -k3 -rh \
      | head -10 \
      | awk '{printf "    %-40s cpu=%-8s mem=%s\n", $1"/"$2, $3, $4}'
  else
    info "  metrics-server not available. Install it or check Prometheus for throttle metrics."
    info "  Manual: kubectl get --raw /apis/metrics.k8s.io/v1beta1/pods"
  fi

  echo ""
  # --- Failed probes ---
  info "Recent probe failures (Readiness/Liveness)"
  kubectl get events $ns_arg \
    --field-selector='type=Warning' \
    --no-headers 2>/dev/null \
    | grep -i "probe\|unhealthy\|backoff" \
    | tail -10 \
    | awk '{printf "    %-20s %-30s %s\n", $1, $5, $6}' \
    || echo "    (none)"
}
