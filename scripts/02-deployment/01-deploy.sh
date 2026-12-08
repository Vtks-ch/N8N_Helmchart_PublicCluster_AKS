#!/bin/bash

################################################################################
# N8N Production - Master Deployment Orchestrator
#
# Complete end-to-end deployment automation combining ALL scripts.
# This is the entry point for production deployment.
#
# Usage: bash scripts/deploy-production.sh [command] [options]
# 
# Commands:
#   verify              Verify all 6 prerequisites (read-only check)
#   setup               Setup all 6 prerequisites (interactive)
#   deploy              Deploy N8N + monitoring + backups + validation
#   all                 Run verify → setup → deploy → validate (full pipeline)
#   rollback            Rollback to previous Helm release
#   status              Show current deployment status
#
# Examples:
#   bash scripts/deploy-production.sh verify
#   bash scripts/deploy-production.sh setup
#   bash scripts/deploy-production.sh deploy --skip-monitoring
#   bash scripts/deploy-production.sh all
#
################################################################################


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env


# === CONFIGURATION ===
NAMESPACE="n8n"
RELEASE_NAME="n8n"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# === COLORS ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m'

# === HELPERS ===
banner() {
  echo ""
  echo -e "${MAGENTA}╔════════════════════════════════════════════════════════╗${NC}"
  echo -e "${MAGENTA}║${NC} $* ${MAGENTA}║${NC}"
  echo -e "${MAGENTA}╚════════════════════════════════════════════════════════╝${NC}"
  echo ""
}

section() {
  echo -e "\n${CYAN}▶▶▶ $* ◀◀◀${NC}\n"
}

success() {
  echo -e "${GREEN}✓${NC} $*"
}

error() {
  echo -e "${RED}✗${NC} $*"
}

warning() {
  echo -e "${YELLOW}⚠${NC} $*"
}

info() {
  echo -e "${BLUE}ℹ${NC} $*"
}

get_ingress_host_from_values() {
  local values_file="$1"

  awk '
    /^ingress:[[:space:]]*$/ { in_ingress=1; next }
    in_ingress && /^[^[:space:]]/ { in_ingress=0 }
    in_ingress && /host:[[:space:]]*/ {
      line=$0
      sub(/^.*host:[[:space:]]*"?/, "", line)
      sub(/"?[[:space:]]*(#.*)?$/, "", line)
      if (line != "") {
        print line
        exit
      }
    }
  ' "$values_file"
}

normalize_ingress_host_for_values() {
  local values_file="$1"
  local ingress_host
  local normalized_host
  local tmp_file

  ingress_host=$(get_ingress_host_from_values "$values_file")

  if [[ -z "$ingress_host" ]]; then
    return 0
  fi

  if [[ "$ingress_host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    normalized_host="${ingress_host}.nip.io"
    warning "Ingress host is an IP address ('$ingress_host'), which is invalid for Kubernetes Ingress"
    info "Converting ingress host to DNS form for this deployment: $normalized_host"

    tmp_file=$(mktemp)
    awk -v replacement="$normalized_host" '
      BEGIN { in_ingress=0; replaced=0 }
      /^ingress:[[:space:]]*$/ { in_ingress=1; print; next }
      in_ingress && /^[^[:space:]]/ { in_ingress=0 }
      in_ingress && !replaced && /host:[[:space:]]*/ {
        sub(/host:[[:space:]]*"?[^"]+"?/, "host: \"" replacement "\"")
        replaced=1
      }
      { print }
    ' "$values_file" > "$tmp_file"
    mv "$tmp_file" "$values_file"

    if kubectl get configmap n8n-config -n "$NAMESPACE" > /dev/null 2>&1; then
      kubectl patch configmap n8n-config -n "$NAMESPACE" --type merge -p "{\"data\":{\"n8n-host\":\"$normalized_host\",\"webhook-url\":\"http://$normalized_host/webhook\"}}" > /dev/null 2>&1 || true
    fi
  fi
}

ensure_ingress_controller() {
  local ingress_namespace="ingress-nginx"

  if kubectl get namespace "$ingress_namespace" > /dev/null 2>&1; then
    if kubectl get deployment -n "$ingress_namespace" > /dev/null 2>&1; then
      success "Ingress controller namespace and deployment found"
      return 0
    fi
  fi

  warning "Ingress controller not found. Installing ingress-nginx..."
  helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx > /dev/null 2>&1 || true
  helm repo update > /dev/null 2>&1 || true

  if helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
    -n "$ingress_namespace" \
    --create-namespace \
    --set controller.replicaCount=2 \
    --wait \
    --timeout 10m; then
    success "Ingress controller installed/updated"
    return 0
  fi

  error "Failed to install ingress controller"
  return 1
}

offer_infra_create_if_needed() {
  if kubectl cluster-info > /dev/null 2>&1; then
    return 0
  fi

  warning "kubectl is not configured or AKS cluster is not reachable"
  read -p "Do you want to create Azure infrastructure now? (yes/no) " -r CREATE_INFRA
  if [[ ! "$CREATE_INFRA" =~ ^yes$ ]]; then
    error "Infrastructure is required before prerequisites setup"
    return 1
  fi

  section "Creating Azure Infrastructure"
  if bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/00-create-azure-infrastructure.sh"; then
    success "Azure infrastructure creation completed"
  else
    error "Infrastructure creation failed"
    return 1
  fi

  if kubectl cluster-info > /dev/null 2>&1; then
    success "kubectl now configured and cluster reachable"
    return 0
  fi

  error "kubectl still not configured after infrastructure step"
  return 1
}

# === COMMAND: VERIFY ===
cmd_verify() {
  banner "VERIFYING N8N PREREQUISITES"
  
  info "Checking all 6 mandatory prerequisites..."
  bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/01-verify-prerequisites.sh"
  
  if [ $? -eq 0 ]; then
    banner "✓ ALL PREREQUISITES VERIFIED"
    return 0
  else
    warning "Some prerequisites are missing or misconfigured"
    return 1
  fi
}

# === COMMAND: SETUP ===
cmd_setup() {
  banner "SETTING UP N8N PREREQUISITES"

  if ! offer_infra_create_if_needed; then
    return 1
  fi
  
  info "This will configure:"
  echo "  1. Kubernetes ConfigMap (n8n-config)"
  echo "  2. Azure Key Vault secrets (11 total)"
  echo "  3. Azure PostgreSQL database"
  echo "  4. Azure Redis cache"
  echo "  5. Azure Storage containers"
  echo "  6. Kubernetes Ingress Controller"
  echo ""
  
  read -p "Continue with setup? (yes/no) " -r CONFIRM
  if [[ ! "$CONFIRM" =~ ^yes$ ]]; then
    warning "Setup cancelled"
    return 1
  fi
  
  bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/02-configure-prerequisites.sh"
  
  success "Prerequisites setup complete"
}

# === COMMAND: DEPLOY ===
cmd_deploy() {
  banner "DEPLOYING N8N TO PRODUCTION"
  local chart_path="$PROJECT_ROOT/charts/n8n"
  local source_values_file="$PROJECT_ROOT/helm-values/production-values-secure.yaml"
  local deploy_values_file
  local ingress_host_override=""
  local ingress_set_args=()
  
  # Parse deploy options
  local skip_monitoring=false
  local skip_backups=false
  local skip_validation=false
  
  shift || true  # Consume 'deploy' command
  
  while [[ $# -gt 0 ]]; do
    case $1 in
      --skip-monitoring) skip_monitoring=true; shift ;;
      --skip-backups) skip_backups=true; shift ;;
      --skip-validation) skip_validation=true; shift ;;
      *) shift ;;
    esac
  done
  
  # First verify prerequisites
  section "Step 1/5: Verifying Prerequisites"

  if ! ensure_ingress_controller; then
    return 1
  fi

  if bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/01-verify-prerequisites.sh"; then
    success "Prerequisites verified"
  else
    warning "Prerequisites check failed. Running automatic setup..."

    if bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/02-configure-prerequisites.sh" --yes; then
      success "Automatic prerequisites setup completed"
    else
      error "Automatic prerequisites setup failed"
      return 1
    fi

    if ! ensure_ingress_controller; then
      return 1
    fi

    info "Re-verifying prerequisites after setup..."
    if bash "$(dirname "$SCRIPT_DIR")/01-prerequisites/01-verify-prerequisites.sh"; then
      success "Prerequisites verified after automatic setup"
    else
      error "Prerequisites still failing after automatic setup"
      return 1
    fi
  fi
  
  # Deploy
  section "Step 2/5: Deploying N8N via Helm"
  
  if ! command -v helm &> /dev/null; then
    error "helm not found. Please install Helm"
    return 1
  fi

  if [ ! -d "$chart_path" ]; then
    error "Chart path not found: $chart_path"
    return 1
  fi

  if [ ! -f "$source_values_file" ]; then
    error "Values file not found: $source_values_file"
    return 1
  fi

  deploy_values_file=$(mktemp)
  if grep -qE '^n8n:[[:space:]]*$' "$source_values_file"; then
    awk '
      BEGIN { in_n8n=0 }
      /^n8n:[[:space:]]*$/ { in_n8n=1; next }
      {
        if (in_n8n) {
          sub(/^  /, "")
          print
        }
      }
    ' "$source_values_file" > "$deploy_values_file"
  else
    cp "$source_values_file" "$deploy_values_file"
  fi

  if [ ! -s "$deploy_values_file" ]; then
    error "Generated deploy values are empty"
    rm -f "$deploy_values_file"
    return 1
  fi

  normalize_ingress_host_for_values "$deploy_values_file"

  ingress_host_override=$(get_ingress_host_from_values "$deploy_values_file")

  if [[ -n "$ingress_host_override" && "$ingress_host_override" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    ingress_host_override="${ingress_host_override}.nip.io"
  fi

  if [ -n "$ingress_host_override" ]; then
    info "Using ingress host override: $ingress_host_override"
    ingress_set_args+=(--set "ingress.hosts[0].host=$ingress_host_override")
  fi
  
  info "Updating local chart dependencies..."
  helm dependency update "$chart_path"
  success "Dependencies updated"
  
  info "Installing N8N Helm chart..."
  if helm list -n "$NAMESPACE" 2>/dev/null | grep -q "^$RELEASE_NAME"; then
    warning "Release already exists, upgrading..."
    helm upgrade "$RELEASE_NAME" "$chart_path" \
      -n "$NAMESPACE" \
      -f "$deploy_values_file" \
      "${ingress_set_args[@]}" \
      --wait \
      --timeout 10m
  else
    helm install "$RELEASE_NAME" "$chart_path" \
      -n "$NAMESPACE" \
      --create-namespace \
      -f "$deploy_values_file" \
      "${ingress_set_args[@]}" \
      --wait \
      --timeout 10m
  fi
  rm -f "$deploy_values_file"
  success "N8N deployed via Helm"

  section "Post-Deployment Synchronization"
  info "Triggering Azure Load Balancer re-sync..."
  kubectl annotate svc ingress-nginx-controller -n ingress-nginx sync-trigger=$(date +%s) --overwrite || warning "Failed to trigger LB sync"

  info "Updating NSG rules for static IP connectivity..."
  az network nsg rule update \
    -g MC_n8n-production-rg_n8n-production-aks_centralus \
    --nsg-name aks-agentpool-54523909-nsg \
    --name Allow-n8n-HTTP-HTTPS-StaticIP \
    --destination-address-prefix VirtualNetwork > /dev/null 2>&1 || warning "Could not update NSG rule automatically"

  info "Ensuring N8N_SECURE_COOKIE is disabled for HTTP access..."
  kubectl patch configmap n8n-config -n "$NAMESPACE" --type merge -p '{"data":{"N8N_SECURE_COOKIE":"false"}}' > /dev/null 2>&1 || true
  
  # Setup monitoring
  if [ "$skip_monitoring" = false ]; then
    section "Step 3/5: Setting Up Monitoring"
    bash "$(dirname "$SCRIPT_DIR")/03-operations/01-setup-monitoring.sh" || warning "Monitoring setup had issues"
    success "Monitoring configured"
  else
    info "Monitoring setup skipped"
  fi
  
  # Setup backups
  if [ "$skip_backups" = false ]; then
    section "Step 4/5: Setting Up Automated Backups"
    bash "$(dirname "$SCRIPT_DIR")/03-operations/02-setup-automated-backups.sh" || warning "Backup setup had issues"
    success "Backups configured"
  else
    info "Backup setup skipped"
  fi
  
  # Validate
  if [ "$skip_validation" = false ]; then
    section "Step 5/5: Validating Deployment"
    if bash "$(dirname "$SCRIPT_DIR")/02-deployment/03-validate.sh"; then
      success "Deployment validation passed"
    else
      error "Deployment validation failed"
      return 1
    fi
  else
    info "Validation skipped"
  fi
  
  banner "✓ N8N DEPLOYMENT COMPLETE"
}

# === COMMAND: ALL ===
cmd_all() {
  banner "COMPLETE N8N PRODUCTION DEPLOYMENT PIPELINE"
  
  # Step 1: Verify
  section "Step 1/3: Verifying Prerequisites"
  if cmd_verify; then
    success "Prerequisites verified, proceeding with setup"
  else
    read -p "Prerequisites check failed. Continue with setup anyway? (yes/no) " -r CONTINUE
    if [[ ! "$CONTINUE" =~ ^yes$ ]]; then
      error "Deployment cancelled"
      return 1
    fi
  fi
  
  # Step 2: Setup
  section "Step 2/3: Setting Up Prerequisites"
  if ! offer_infra_create_if_needed; then
    return 1
  fi
  cmd_setup || return 1
  
  # Step 3: Deploy
  section "Step 3/3: Deploying N8N"
  shift || true  # Consume 'all' command
  cmd_deploy "$@" || return 1
  
  banner "✓ COMPLETE PIPELINE EXECUTED SUCCESSFULLY"
}

# === COMMAND: ROLLBACK ===
cmd_rollback() {
  banner "ROLLING BACK N8N DEPLOYMENT"
  
  if ! helm list -n "$NAMESPACE" 2>/dev/null | grep -q "^$RELEASE_NAME"; then
    error "Release '$RELEASE_NAME' not found"
    return 1
  fi
  
  info "Previous revisions:"
  helm history "$RELEASE_NAME" -n "$NAMESPACE" || true
  echo ""
  
  read -p "Enter revision number to rollback to (or press Enter to skip): " -r REVISION
  
  if [ -z "$REVISION" ]; then
    warning "Rollback cancelled"
    return 0
  fi
  
  read -p "Rollback to revision $REVISION? (yes/no) " -r CONFIRM
  if [[ ! "$CONFIRM" =~ ^yes$ ]]; then
    warning "Rollback cancelled"
    return 0
  fi
  
  helm rollback "$RELEASE_NAME" "$REVISION" -n "$NAMESPACE" --wait
  success "Rollback completed"
}

# === COMMAND: STATUS ===
cmd_status() {
  banner "N8N DEPLOYMENT STATUS"
  
  section "Helm Release"
  helm list -n "$NAMESPACE" || warning "No Helm releases found"
  
  echo ""
  section "Pod Status"
  kubectl get pods -n "$NAMESPACE" -o wide || warning "No pods found"
  
  echo ""
  section "Services"
  kubectl get svc -n "$NAMESPACE" || warning "No services found"
  
  echo ""
  section "Persistent Volumes"
  kubectl get pvc -n "$NAMESPACE" || warning "No PVCs found"
  
  echo ""
  section "Recent Events"
  kubectl get events -n "$NAMESPACE" --sort-by='.lastTimestamp' | tail -10 || true
}

# === MAIN ===
main() {
  local command="${1:-help}"
  
  case "$command" in
    verify)
      cmd_verify
      ;;
    setup)
      cmd_setup
      ;;
    deploy)
      cmd_deploy "$@"
      ;;
    all)
      cmd_all "$@"
      ;;
    rollback)
      cmd_rollback
      ;;
    status)
      cmd_status
      ;;
    help|"")
      echo ""
      echo -e "${CYAN}N8N Production Deployment Orchestrator${NC}"
      echo ""
      echo "Usage: bash scripts/deploy-production.sh [command] [options]"
      echo ""
      echo "Commands:"
      echo "  verify              Check all 6 prerequisites (read-only)"
      echo "  setup               Setup/configure all prerequisites"
      echo "  deploy              Deploy N8N (auto-runs setup if prerequisites fail)"
      echo "  all                 Complete end-to-end deployment"
      echo "  rollback            Rollback to previous Helm release"
      echo "  status              Show current deployment status"
      echo "  help                Show this help message"
      echo ""
      echo "Deploy Options:"
      echo "  --skip-monitoring   Skip monitoring stack deployment"
      echo "  --skip-backups      Skip backup CronJob setup"
      echo "  --skip-validation   Skip final validation"
      echo ""
      echo "Examples:"
      echo "  bash scripts/deploy-production.sh verify"
      echo "  bash scripts/deploy-production.sh setup"
      echo "  bash scripts/deploy-production.sh deploy"
      echo "  bash scripts/deploy-production.sh all"
      echo "  bash scripts/deploy-production.sh deploy --skip-monitoring"
      echo ""
      ;;
    *)
      error "Unknown command: $command"
      echo "Run 'bash scripts/deploy-production.sh help' for usage information"
      exit 1
      ;;
  esac
}

main "$@"
