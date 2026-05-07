#!/usr/bin/env bash
# Node / infra layer: conditions, kubelet, capacity, taints

run_nodes() {
  section "LAYER 2 — NODES / INFRA"

  if [ "$LIVE_MODE" = false ]; then
    warn "Guide-only mode. See runbooks/nodes.md for manual steps."
    echo ""
    echo "    \$ kubectl get nodes -o wide"
    echo "    \$ kubectl describe nodes | grep -A8 'Conditions:'"
    echo "    \$ kubectl describe nodes | grep -A10 'Allocated resources'"
    echo "    \$ kubectl get nodes -o json | jq '.items[].spec.taints'"
    return
  fi

  local node_json
  node_json=$(kubectl get nodes -o json 2>/dev/null)

  echo "$node_json" | python3 - <<'EOF'
import sys, json, os

RED    = '\033[0;31m'
YELLOW = '\033[1;33m'
GREEN  = '\033[0;32m'
CYAN   = '\033[0;36m'
RESET  = '\033[0m'

def ok(s):   print(f"{GREEN}  [OK]  {RESET} {s}")
def warn(s): print(f"{YELLOW}  [WARN]{RESET} {s}")
def crit(s): print(f"{RED}  [CRIT]{RESET} {s}")
def info(s): print(f"{CYAN}  [INFO]{RESET} {s}")

data = json.load(sys.stdin)
nodes = data.get("items", [])

pressure_conditions = {"MemoryPressure", "DiskPressure", "PIDPressure"}

for node in nodes:
  name = node["metadata"]["name"]
  conditions = node["status"].get("conditions", [])
  cond_map = {c["type"]: c["status"] for c in conditions}

  ready = cond_map.get("Ready", "Unknown")
  pressured = [c for c in pressure_conditions if cond_map.get(c) == "True"]
  taints = node["spec"].get("taints", [])
  sched_taints = [t for t in taints if t.get("effect") == "NoSchedule"]

  print(f"\n  Node: {name}")

  if ready == "True":
    ok(f"  Ready: True")
  else:
    crit(f"  Ready: {ready}")

  if pressured:
    for p in pressured:
      crit(f"  {p}: True")
  else:
    ok(f"  Pressure: none")

  if sched_taints:
    for t in sched_taints:
      warn(f"  NoSchedule taint: {t.get('key')}={t.get('value','')} — blocks new pods")
  else:
    ok(f"  Taints: none blocking scheduling")

  # Capacity vs allocatable
  alloc = node["status"].get("allocatable", {})
  cap   = node["status"].get("capacity", {})
  cpu_alloc = alloc.get("cpu", "?")
  mem_alloc = alloc.get("memory", "?")
  cpu_cap   = cap.get("cpu", "?")
  mem_cap   = cap.get("memory", "?")
  info(f"  Allocatable: cpu={cpu_alloc}/{cpu_cap}  memory={mem_alloc}/{mem_cap}")
EOF

  echo ""
  # --- Kubelet issues via node events ---
  info "Recent node-level Warning events:"
  kubectl get events -A \
    --field-selector='type=Warning,involvedObject.kind=Node' \
    --sort-by='.lastTimestamp' \
    --no-headers 2>/dev/null \
    | tail -10 \
    | awk '{printf "    %-20s %-15s %s\n", $1, $5, $6}' \
    || echo "    (none)"
}
