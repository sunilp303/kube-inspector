#!/usr/bin/env bash
# k8s-triage — Kubernetes diagnostic framework
# Usage: ./triage.sh [--layer=all|control-plane|nodes|workloads|network]
#                    [--namespace=<ns>] [--output=text|json] [--no-color]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Defaults
LAYER="all"
NAMESPACE=""
OUTPUT_FORMAT="text"
USE_COLOR=true

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Options:
  --layer=LAYER        Which layer(s) to check: all, control-plane, nodes, workloads, network
                       (default: all)
  --namespace=NS       Scope workload/network checks to a specific namespace
                       (default: all namespaces)
  --output=FORMAT      Output format: text, json  (default: text)
  --no-color           Disable ANSI color output
  -h, --help           Show this help

Layers:
  control-plane   API server, etcd, scheduler, controller-manager
  nodes           Node conditions, kubelet, capacity vs allocatable, taints
  workloads       Pod health, CrashLoops, OOMKills, pending, image pull errors
  network         DNS, CNI, kube-proxy, empty service endpoints, ingress

Examples:
  ./triage.sh                              # Full diagnostic on all layers
  ./triage.sh --layer=workloads            # Workloads only, all namespaces
  ./triage.sh --layer=network --namespace=production
  ./triage.sh --no-color | tee report.txt  # Save to file
EOF
}

# --- Argument parsing ---
for arg in "$@"; do
  case "$arg" in
    --layer=*)     LAYER="${arg#--layer=}" ;;
    --namespace=*) NAMESPACE="${arg#--namespace=}" ;;
    --output=*)    OUTPUT_FORMAT="${arg#--output=}" ;;
    --no-color)    USE_COLOR=false ;;
    -h|--help)     usage; exit 0 ;;
    *)
      echo "Unknown option: $arg" >&2
      usage
      exit 1
      ;;
  esac
done

# Validate layer
case "$LAYER" in
  all|control-plane|nodes|workloads|network) ;;
  *)
    echo "Invalid --layer value: $LAYER" >&2
    echo "Valid values: all, control-plane, nodes, workloads, network" >&2
    exit 1
    ;;
esac

# --- Load libs ---
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/summary.sh"
source "$SCRIPT_DIR/lib/control_plane.sh"
source "$SCRIPT_DIR/lib/nodes.sh"
source "$SCRIPT_DIR/lib/workloads.sh"
source "$SCRIPT_DIR/lib/network.sh"

# Re-apply color setting after sourcing common.sh
if [ "$USE_COLOR" = false ] || [ ! -t 1 ]; then
  RED='' YELLOW='' GREEN='' CYAN='' BOLD='' RESET=''
fi

# JSON wrapper (simple: capture stdout and wrap)
if [ "$OUTPUT_FORMAT" = "json" ]; then
  USE_COLOR=false
  RED='' YELLOW='' GREEN='' CYAN='' BOLD='' RESET=''
  tmp=$(mktemp)
  exec > "$tmp"
fi

# --- Run ---
check_kubectl

run_summary

case "$LAYER" in
  all)
    run_control_plane
    run_nodes
    run_workloads
    run_network
    ;;
  control-plane) run_control_plane ;;
  nodes)         run_nodes ;;
  workloads)     run_workloads ;;
  network)       run_network ;;
esac

echo ""

# Wrap in JSON if requested
if [ "$OUTPUT_FORMAT" = "json" ]; then
  exec >/dev/tty 2>&1 || exec >/dev/stderr
  content=$(cat "$tmp")
  rm -f "$tmp"
  python3 -c "
import json, sys
content = sys.stdin.read()
print(json.dumps({'output': content}, indent=2))
" <<< "$content"
fi
