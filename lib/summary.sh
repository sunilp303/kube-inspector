#!/usr/bin/env bash
# High-altitude cluster snapshot — always runs first

run_summary() {
  section "CLUSTER HEALTH SNAPSHOT — $(date '+%Y-%m-%d %H:%M:%S')"

  if [ "$LIVE_MODE" = false ]; then
    warn "No cluster connection. Run the following commands manually for a quick overview:"
    echo ""
    echo "    \$ kubectl cluster-info"
    echo "    \$ kubectl get nodes"
    echo "    \$ kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded"
    echo "    \$ kubectl get events -A --field-selector=type=Warning --sort-by=.lastTimestamp | tail -20"
    return
  fi

  # --- Cluster endpoint ---
  local cluster_url
  cluster_url=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null || echo "unknown")
  info "Endpoint: $cluster_url"
  echo ""

  # --- Nodes ---
  local node_json
  node_json=$(kubectl get nodes -o json 2>/dev/null)
  local total_nodes ready_nodes not_ready pressured
  total_nodes=$(echo "$node_json" | grep -c '"kind": "Node"' || echo 0)
  ready_nodes=$(echo "$node_json" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(sum(1 for n in d.get('items',[]) if any(c['type']=='Ready' and c['status']=='True' for c in n['status'].get('conditions',[]))))
" 2>/dev/null || echo "?")
  not_ready=$((total_nodes - ready_nodes)) 2>/dev/null || not_ready="?"
  pressured=$(echo "$node_json" | python3 -c "
import sys, json
d = json.load(sys.stdin)
bad = [n['metadata']['name'] for n in d.get('items',[])
       if any(c['type'] in ('MemoryPressure','DiskPressure','PIDPressure') and c['status']=='True'
              for c in n['status'].get('conditions',[]))]
print(', '.join(bad) if bad else 'none')
" 2>/dev/null || echo "?")

  if [ "$not_ready" = "0" ] || [ "$not_ready" = "" ]; then
    ok   "Nodes          : ${ready_nodes}/${total_nodes} Ready"
  else
    crit "Nodes          : ${ready_nodes}/${total_nodes} Ready — ${not_ready} NotReady"
  fi

  if [ "$pressured" = "none" ] || [ -z "$pressured" ]; then
    ok   "Node Pressure  : none"
  else
    crit "Node Pressure  : $pressured"
  fi

  # --- Unhealthy pods ---
  local unhealthy_count ns_count
  unhealthy_count=$(kubectl get pods -A \
    --field-selector='status.phase!=Running,status.phase!=Succeeded' \
    --no-headers 2>/dev/null | grep -v "^$" | wc -l | tr -d ' ')
  ns_count=$(kubectl get pods -A \
    --field-selector='status.phase!=Running,status.phase!=Succeeded' \
    --no-headers 2>/dev/null | awk '{print $1}' | sort -u | wc -l | tr -d ' ')

  if [ "$unhealthy_count" -eq 0 ] 2>/dev/null; then
    ok   "Unhealthy Pods : 0"
  else
    crit "Unhealthy Pods : ${unhealthy_count} across ${ns_count} namespace(s)"
  fi

  # --- Warning events (last hour) ---
  local warn_count
  warn_count=$(kubectl get events -A \
    --field-selector=type=Warning \
    --no-headers 2>/dev/null | wc -l | tr -d ' ')

  if [ "$warn_count" -eq 0 ] 2>/dev/null; then
    ok   "Warning Events : 0"
  else
    warn "Warning Events : ${warn_count} total"
  fi

  echo ""
  info "Top recent warnings:"
  kubectl get events -A \
    --field-selector=type=Warning \
    --sort-by='.lastTimestamp' \
    --no-headers 2>/dev/null \
    | tail -5 \
    | awk '{printf "    %-20s %-30s %s\n", $1, $5, $6}' \
    || echo "    (none)"
}
