#!/bin/bash
# ============================================================================
# N8N Production — Shared Functions Library
# ============================================================================
# Source this in every script: source "$(dirname "$0")/../00-common.sh"
# ============================================================================

set -euo pipefail

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m'

# --- Logging ---
log_info()    { echo -e "${BLUE}ℹ${NC}  [INFO]  $(date +%H:%M:%S) $*"; }
log_success() { echo -e "${GREEN}✓${NC}  [OK]    $(date +%H:%M:%S) $*"; }
log_warn()    { echo -e "${YELLOW}⚠${NC}  [WARN]  $(date +%H:%M:%S) $*"; }
log_error()   { echo -e "${RED}✗${NC}  [ERROR] $(date +%H:%M:%S) $*"; }
log_step()    { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }
log_banner()  { echo -e "\n${MAGENTA}╔══════════════════════════════════════════════════╗${NC}"; echo -e "${MAGENTA}║${NC} $* ${MAGENTA}║${NC}"; echo -e "${MAGENTA}╚══════════════════════════════════════════════════╝${NC}\n"; }

# --- Error trap ---
on_error() {
  local exit_code=$?
  local line_no=$1
  log_error "Script failed at line $line_no with exit code $exit_code"
  log_error "Command: ${BASH_COMMAND}"
  log_error "Check output above for details."
  exit $exit_code
}
trap 'on_error $LINENO' ERR

# --- Retry with exponential backoff ---
retry() {
  local max_attempts="${1:-3}"
  local delay="${2:-5}"
  shift 2
  local cmd=("$@")
  local attempt=1

  while [ $attempt -le $max_attempts ]; do
    if "${cmd[@]}"; then
      return 0
    fi
    log_warn "Attempt $attempt/$max_attempts failed. Retrying in ${delay}s..."
    sleep "$delay"
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done

  log_error "All $max_attempts attempts failed for: $(printf '%q ' "${cmd[@]}")"
  return 1
}

# --- Check required commands ---
require_cmd() {
  for cmd in "$@"; do
    if ! command -v "$cmd" &> /dev/null; then
      log_error "$cmd not found. Please install it first."
      exit 1
    fi
  done
}

# --- Check Azure authentication ---
require_azure_auth() {
  require_cmd az
  if ! az account show &> /dev/null; then
    log_error "Not authenticated to Azure. Run: az login"
    exit 1
  fi
  log_success "Azure CLI authenticated"
}

# --- Check kubectl access ---
require_k8s_access() {
  require_cmd kubectl
  if ! kubectl cluster-info &> /dev/null; then
    log_error "kubectl not configured. Run: az aks get-credentials -g <rg> -n <cluster>"
    exit 1
  fi
  log_success "Kubernetes cluster accessible"
}

# --- Load .env ---
load_env() {
  local env_file="${1:-.env}"
  if [ -f "$env_file" ]; then
    set -a
    source "$env_file"
    set +a
    log_info "Loaded config from $env_file"
  else
    log_warn "No $env_file found — using defaults/environment variables"
  fi
}

# --- Confirm action ---
confirm() {
  local msg="${1:-Continue?}"
  read -p "$(echo -e "${YELLOW}?${NC}") $msg (yes/no): " -r response
  if [[ ! "$response" =~ ^yes$ ]]; then
    log_warn "Cancelled by user"
    exit 0
  fi
}
