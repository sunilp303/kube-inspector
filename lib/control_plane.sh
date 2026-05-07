#!/usr/bin/env bash
# Control plane layer: API server, etcd, scheduler, controller-manager

run_control_plane() {
  section "LAYER 1 — CONTROL PLANE"

  if [ "$LIVE_MODE" = false ]; then
    warn "Guide-only mode. See runbooks/control-plane.md for manual steps."
    echo ""
    echo "    \$ kubectl get --raw /healthz"
    echo "    \$ kubectl get --raw /healthz/etcd"
    echo "    \$ kubectl get componentstatuses"
    echo "    \$ kubectl get pods -n kube-system -l component=kube-scheduler"
    echo "    \$ kubectl get pods -n kube-system -l component=kube-controller-manager"
    return
  fi

  # --- API server health ---
  info "API Server"
  local api_health
  api_health=$(kubectl get --raw /healthz 2>/dev/null)
  if [ "$api_health" = "ok" ]; then
    ok "  /healthz: ok"
  else
    crit "  /healthz: ${api_health:-unreachable}"
  fi

  # API server latency (p99 from metrics if accessible)
  local latency
  latency=$(kubectl get --raw /metrics 2>/dev/null \
    | grep 'apiserver_request_duration_seconds_bucket' \
    | grep 'quantile="0.99"' \
    | head -1 \
    | awk '{print $2}' 2>/dev/null)
  if [ -n "$latency" ]; then
    if (( $(echo "$latency > 1.0" | bc -l 2>/dev/null) )); then
      warn "  Request latency p99: ${latency}s (>1s threshold)"
    else
      ok "  Request latency p99: ${latency}s"
    fi
  else
    info "  Request latency: metrics not accessible (needs cluster-admin)"
    info "  Manual: kubectl get --raw /metrics | grep apiserver_request_duration_seconds"
  fi

  echo ""
  # --- etcd health ---
  info "etcd"
  local etcd_health
  etcd_health=$(kubectl get --raw /healthz/etcd 2>/dev/null)
  if [ "$etcd_health" = "ok" ]; then
    ok "  /healthz/etcd: ok"
  else
    crit "  /healthz/etcd: ${etcd_health:-unreachable}"
    warn "  Check etcd pod logs: kubectl logs -n kube-system <etcd-pod>"
  fi

  echo ""
  # --- Component statuses (deprecated but informative) ---
  info "Component Statuses"
  kubectl get componentstatuses 2>/dev/null \
    | tail -n +2 \
    | while read -r name status msg _; do
        if [ "$status" = "Healthy" ]; then
          ok "  $name: $status"
        else
          crit "  $name: $status — $msg"
        fi
      done || info "  componentstatuses not available (kubeadm clusters may omit this)"

  echo ""
  # --- Scheduler ---
  info "Scheduler"
  local sched_pods
  sched_pods=$(kubectl get pods -n kube-system -l component=kube-scheduler --no-headers 2>/dev/null)
  if [ -z "$sched_pods" ]; then
    # managed clusters may run scheduler outside kube-system
    info "  No scheduler pods found in kube-system (managed cluster?)"
  else
    echo "$sched_pods" | while read -r name ready status restarts _; do
      if [ "$status" = "Running" ]; then
        ok "  $name: Running (restarts: $restarts)"
      else
        crit "  $name: $status (restarts: $restarts)"
      fi
    done
  fi

  # Pending pods older than 5 min indicate scheduler issues
  local long_pending
  long_pending=$(kubectl get pods -A --field-selector=status.phase=Pending \
    --no-headers 2>/dev/null \
    | awk '{age=$6; if (age ~ /[0-9]+m/ && substr(age,1,length(age)-1)+0 > 5) print}')
  if [ -n "$long_pending" ]; then
    warn "  Pods stuck in Pending >5min (possible scheduler issue):"
    echo "$long_pending" | awk '{printf "    %s/%s\n", $1, $2}'
  fi

  echo ""
  # --- Controller manager ---
  info "Controller Manager"
  local cm_pods
  cm_pods=$(kubectl get pods -n kube-system -l component=kube-controller-manager --no-headers 2>/dev/null)
  if [ -z "$cm_pods" ]; then
    info "  No controller-manager pods found in kube-system (managed cluster?)"
  else
    echo "$cm_pods" | while read -r name ready status restarts _; do
      if [ "$status" = "Running" ]; then
        ok "  $name: Running (restarts: $restarts)"
      else
        crit "  $name: $status (restarts: $restarts)"
      fi
    done
  fi
}
