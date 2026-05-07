#!/usr/bin/env bash
# Shared utilities for k8s-triage

LIVE_MODE=false
NAMESPACE=""
OUTPUT_FORMAT="text"
USE_COLOR=true

# Colors
if [ "$USE_COLOR" = true ] && [ -t 1 ]; then
  RED='\033[0;31m'
  YELLOW='\033[1;33m'
  GREEN='\033[0;32m'
  CYAN='\033[0;36m'
  BOLD='\033[1m'
  RESET='\033[0m'
else
  RED='' YELLOW='' GREEN='' CYAN='' BOLD='' RESET=''
fi

ok()   { echo -e "${GREEN}  [OK]${RESET}   $*"; }
warn() { echo -e "${YELLOW}  [WARN]${RESET} $*"; }
crit() { echo -e "${RED}  [CRIT]${RESET} $*"; }
info() { echo -e "${CYAN}  [INFO]${RESET} $*"; }

section() {
  echo ""
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
  echo -e "${BOLD}  $*${RESET}"
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"
}

# Check kubectl connectivity; sets LIVE_MODE=true/false
check_kubectl() {
  if ! command -v kubectl &>/dev/null; then
    warn "kubectl not found in PATH — running in guide-only mode"
    LIVE_MODE=false
    return
  fi

  if kubectl cluster-info --request-timeout=5s &>/dev/null 2>&1; then
    LIVE_MODE=true
    local ctx
    ctx=$(kubectl config current-context 2>/dev/null || echo "unknown")
    info "Connected to cluster (context: ${BOLD}${ctx}${RESET})"
  else
    warn "Cannot reach cluster — running in guide-only mode"
    LIVE_MODE=false
  fi
}

# Run a command if LIVE_MODE=true, otherwise print it as a manual step
# Usage: run_or_guide "Description" "kubectl command..."
run_or_guide() {
  local desc="$1"
  shift
  if [ "$LIVE_MODE" = true ]; then
    "$@" 2>&1
  else
    echo -e "  ${CYAN}Manual step — ${desc}:${RESET}"
    echo -e "    \$ $*"
  fi
}

# Namespace flag for kubectl commands
ns_flag() {
  if [ -n "$NAMESPACE" ]; then
    echo "-n $NAMESPACE"
  else
    echo "-A"
  fi
}
