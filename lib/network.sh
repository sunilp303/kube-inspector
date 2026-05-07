#!/usr/bin/env bash
# Network layer: DNS, CNI, kube-proxy, services with no endpoints, ingress

run_network() {
  section "LAYER 4 — NETWORK"

  local ns_arg
  ns_arg=$(ns_flag)

  if [ "$LIVE_MODE" = false ]; then
    warn "Guide-only mode. See runbooks/network.md for manual steps."
    echo ""
    echo "    # DNS test:"
    echo "    \$ kubectl run dns-test --image=busybox:1.28 --restart=Never --rm -it -- nslookup kubernetes"
    echo ""
    echo "    # CNI DaemonSet health:"
    echo "    \$ kubectl get ds -n kube-system"
    echo ""
    echo "    # kube-proxy:"
    echo "    \$ kubectl get pods -n kube-system -l k8s-app=kube-proxy"
    echo ""
    echo "    # Services with no endpoints:"
    echo "    \$ kubectl get endpoints $ns_arg | awk '\$2==\"<none>\"{print}'"
    echo ""
    echo "    # Ingress controller:"
    echo "    \$ kubectl get pods -n ingress-nginx"
    return
  fi

  # --- DNS ---
  info "DNS Resolution"
  local dns_result
  dns_result=$(kubectl run k8s-triage-dns-test \
    --image=busybox:1.28 \
    --restart=Never \
    --rm \
    --timeout=30s \
    -it \
    -- nslookup kubernetes.default.svc.cluster.local 2>/dev/null \
    | grep -E "Address|Name" | head -4)
  if echo "$dns_result" | grep -q "Address"; then
    ok "  DNS resolved kubernetes.default.svc.cluster.local"
    echo "$dns_result" | awk '{print "    " $0}'
  else
    crit "  DNS resolution failed for kubernetes.default.svc.cluster.local"
    warn "  Check CoreDNS: kubectl get pods -n kube-system -l k8s-app=kube-dns"
  fi
  # Clean up if pod lingered
  kubectl delete pod k8s-triage-dns-test --ignore-not-found &>/dev/null

  echo ""
  # --- CoreDNS pods ---
  info "CoreDNS / kube-dns pods"
  kubectl get pods -n kube-system -l 'k8s-app in (kube-dns,coredns)' --no-headers 2>/dev/null \
    | while read -r name ready status restarts _; do
        if [ "$status" = "Running" ]; then
          ok "  $name: $status (restarts: $restarts)"
        else
          crit "  $name: $status (restarts: $restarts)"
        fi
      done || info "  No CoreDNS pods found"

  echo ""
  # --- CNI DaemonSets ---
  info "CNI DaemonSets (kube-system)"
  kubectl get daemonsets -n kube-system --no-headers 2>/dev/null \
    | grep -Ei "calico|flannel|cilium|weave|canal|aws-node|azure|cni" \
    | while read -r name desired current ready _; do
        if [ "$desired" = "$ready" ]; then
          ok "  $name: $ready/$desired ready"
        else
          crit "  $name: $ready/$desired ready — some nodes without CNI agent"
        fi
      done
  # If no CNI DSes found:
  local cni_count
  cni_count=$(kubectl get daemonsets -n kube-system --no-headers 2>/dev/null \
    | grep -cEi "calico|flannel|cilium|weave|canal|aws-node|azure|cni" || echo 0)
  [ "$cni_count" -eq 0 ] && info "  No CNI DaemonSets identified (may be a managed cluster with hidden networking)"

  echo ""
  # --- kube-proxy ---
  info "kube-proxy"
  kubectl get pods -n kube-system -l k8s-app=kube-proxy --no-headers 2>/dev/null \
    | while read -r name ready status restarts _; do
        if [ "$status" = "Running" ]; then
          ok "  $name: $status (restarts: $restarts)"
        else
          crit "  $name: $status (restarts: $restarts)"
        fi
      done || info "  kube-proxy pods not found (eBPF/cilium cluster may not use kube-proxy)"

  echo ""
  # --- Services with empty endpoints ---
  info "Services with no endpoints (potential connectivity black holes)"
  kubectl get endpoints $ns_arg --no-headers 2>/dev/null \
    | awk '$2 == "<none>" {print $1 "/" $2}' \
    | while IFS='/' read -r ns svc; do
        warn "  ${ns}/${svc} has no endpoints — check selector labels and pod readiness"
      done
  local empty_ep
  empty_ep=$(kubectl get endpoints $ns_arg --no-headers 2>/dev/null | awk '$2 == "<none>"' | wc -l | tr -d ' ')
  [ "$empty_ep" -eq 0 ] 2>/dev/null && ok "  All services have endpoints"

  echo ""
  # --- Ingress controller ---
  info "Ingress controller"
  local ingress_ns ingress_pods
  for ingress_ns in ingress-nginx ingress nginx-ingress kube-system; do
    ingress_pods=$(kubectl get pods -n "$ingress_ns" 2>/dev/null \
      | grep -i ingress | head -5)
    if [ -n "$ingress_pods" ]; then
      echo "$ingress_pods" | while read -r name ready status restarts _; do
        if [ "$status" = "Running" ]; then
          ok "  [$ingress_ns] $name: $status"
        else
          crit "  [$ingress_ns] $name: $status (restarts: $restarts)"
        fi
      done
      break
    fi
  done
  [ -z "$ingress_pods" ] && info "  No ingress controller pods found"

  echo ""
  # --- Recent network Warning events ---
  info "Recent network Warning events"
  kubectl get events $ns_arg \
    --field-selector='type=Warning' \
    --no-headers 2>/dev/null \
    | grep -i "network\|dns\|endpoint\|service\|connect\|refused\|timeout" \
    | tail -10 \
    | awk '{printf "    %-20s %-30s %s\n", $1, $5, $6}' \
    || echo "    (none)"
}
