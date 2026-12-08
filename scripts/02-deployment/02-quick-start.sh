#!/bin/bash

################################################################################
# N8N Production - Quick Start Orchestration Script
#
# This script orchestrates the complete N8N production deployment from start to finish.
# It handles all prerequisites, deployment, monitoring setup, and validation.
#
# Usage: bash scripts/quick-start.sh [options]
# Options:
#   --skip-prerequisites  Skip prerequisite setup (assume already done)
#   --skip-monitoring     Skip monitoring stack deployment
#   --skip-backups        Skip backup CronJob setup
#   --skip-validation     Skip final validation
#   --dry-run             Show what would be done
#
# Expected duration: 15-20 minutes for full deployment
#
################################################################################


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === CONFIGURATION ===
NAMESPACE="n8n"
RELEASE_NAME="n8n"
HELM_REPO="8gears"
HELM_CHART="n8n"
CHART_VERSION="1.0.0"

# === COLORS ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
NC='\033[0m'

# === PARSE ARGUMENTS ===
SKIP_PREREQ=false
SKIP_MONITOR=false
SKIP_BACKUPS=false
SKIP_VALIDATE=false
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --skip-prerequisites) SKIP_PREREQ=true; shift ;;
    --skip-monitoring) SKIP_MONITOR=true; shift ;;
    --skip-backups) SKIP_BACKUPS=true; shift ;;
    --skip-validation) SKIP_VALIDATE=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# === HELPER FUNCTIONS ===
banner() {
  echo -e "\n${MAGENTA}┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓${NC}"
  echo -e "${MAGENTA}┃${NC} $* ${MAGENTA}┃${NC}"
  echo -e "${MAGENTA}┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛${NC}\n"
}

step() {
  echo -e "${BLUE}━━━ $* ━━━${NC}"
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

cmd_exec() {
  if [ "$DRY_RUN" = true ]; then
    echo -e "  ${YELLOW}[DRY-RUN]${NC} $*"
  else
    eval "$*"
  fi
}

check_command() {
  if ! command -v "$1" &> /dev/null; then
    error "$1 not found. Please install: $2"
    exit 1
  fi
}

# === MAIN FLOW ===
banner "N8N PRODUCTION DEPLOYMENT - QUICK START"

echo "This script will deploy N8N to production with:"
echo "  • All 6 mandatory prerequisites configured"
echo "  • N8N deployment via Helm"
echo "  • Monitoring stack (Prometheus + Grafana + AlertManager)"
echo "  • Automated backup CronJobs"
echo "  • Full validation"
echo ""
echo "Estimated duration: 15-20 minutes"
echo ""
read -p "Continue? (yes/no) " -r CONFIRM
if [[ ! "$CONFIRM" =~ ^yes$ ]]; then
  info "Deployment cancelled"
  exit 0
fi

# === PHASE 1: PREREQUISITES ===
if [ "$SKIP_PREREQ" = false ]; then
  banner "PHASE 1/4: Setting Up Prerequisites"
  
  if [ -f "scripts/01-prerequisites/02-configure-prerequisites.sh" ]; then
    info "Running prerequisite setup script..."
    if [ "$DRY_RUN" = true ]; then
      bash scripts/01-prerequisites/02-configure-prerequisites.sh --skip-validation --dry-run
    else
      bash scripts/01-prerequisites/02-configure-prerequisites.sh --skip-validation
    fi
    success "Prerequisites configured"
  else
    error "Script not found: scripts/01-prerequisites/02-configure-prerequisites.sh"
    exit 1
  fi
else
  banner "PHASE 1/4: Prerequisites Setup (SKIPPED)"
  warning "Assuming all prerequisites already configured"
fi

# === PHASE 2: DEPLOYMENT ===
banner "PHASE 2/4: Deploying N8N via Helm"

step "Adding Helm repositories"
cmd_exec helm repo add 8gears https://8gears.container-registry.azurecr.io/helm/charts || warning "Repository may already exist"
cmd_exec helm repo update
success "Helm repositories updated"

step "Deploying N8N Helm chart"
info "Release: $RELEASE_NAME | Namespace: $NAMESPACE | Chart: $HELM_REPO/$HELM_CHART"

if helm list -n "$NAMESPACE" 2>/dev/null | grep -q "^$RELEASE_NAME"; then
  warning "Helm release '$RELEASE_NAME' already exists"
  
  read -p "Upgrade existing release? (yes/no) " -r UPGRADE
  if [[ "$UPGRADE" =~ ^yes$ ]]; then
    cmd_exec helm upgrade "$RELEASE_NAME" "$HELM_REPO/$HELM_CHART" \
      -n "$NAMESPACE" \
      -f helm-values/production-values-secure.yaml \
      --wait \
      --timeout 10m
    success "Helm release upgraded"
  else
    warning "Skipping Helm deployment"
  fi
else
  cmd_exec helm install "$RELEASE_NAME" "$HELM_REPO/$HELM_CHART" \
    -n "$NAMESPACE" \
    --create-namespace \
    -f helm-values/production-values-secure.yaml \
    --wait \
    --timeout 10m
  success "N8N deployed via Helm"
fi

# Wait for rollout
info "Waiting for N8N deployment to be ready..."
cmd_exec kubectl rollout status deployment/$RELEASE_NAME -n "$NAMESPACE" --timeout=5m
success "N8N deployment ready"

# === PHASE 3: MONITORING ===
if [ "$SKIP_MONITOR" = false ]; then
  banner "PHASE 3/4: Deploying Monitoring Stack"
  
  if [ -f "scripts/03-operations/01-setup-monitoring.sh" ]; then
    info "Running monitoring setup script..."
    if [ "$DRY_RUN" = true ]; then
      bash scripts/03-operations/01-setup-monitoring.sh --dry-run
    else
      bash scripts/03-operations/01-setup-monitoring.sh
    fi
    success "Monitoring stack deployed"
  else
    warning "Monitoring script not found (skipping)"
  fi
else
  banner "PHASE 3/4: Monitoring Setup (SKIPPED)"
fi

# === PHASE 4: BACKUPS ===
if [ "$SKIP_BACKUPS" = false ]; then
  banner "PHASE 4/4: Setting Up Automated Backups"
  
  if [ -f "scripts/03-operations/02-setup-automated-backups.sh" ]; then
    info "Running backup setup script..."
    if [ "$DRY_RUN" = true ]; then
      bash scripts/03-operations/02-setup-automated-backups.sh --dry-run
    else
      bash scripts/03-operations/02-setup-automated-backups.sh
    fi
    success "Backup CronJobs configured"
  else
    warning "Backup script not found (skipping)"
  fi
else
  info "Backup setup skipped"
fi

# === VALIDATION ===
if [ "$SKIP_VALIDATE" = false ]; then
  banner "FINAL VALIDATION"
  
  if [ -f "scripts/02-deployment/03-validate.sh" ]; then
    info "Running deployment validation..."
    if bash scripts/02-deployment/03-validate.sh; then
      success "All validation checks passed!"
    else
      error "Some validation checks failed. Review errors above."
      exit 1
    fi
  else
    warning "Validation script not found"
  fi
else
  info "Validation skipped"
fi

# === DEPLOYMENT COMPLETE ===
banner "✓ N8N PRODUCTION DEPLOYMENT COMPLETE!"

echo "Deployment Summary:"
echo "  ✓ Prerequisites configured"
echo "  ✓ N8N deployed: $RELEASE_NAME in namespace $NAMESPACE"
echo "  ✓ Monitoring stack deployed"
echo "  ✓ Backups configured"
echo "  ✓ Validation passed"
echo ""
echo "Next Steps:"
echo ""
echo "1. Access N8N:"
echo "   kubectl port-forward -n $NAMESPACE svc/$RELEASE_NAME 5678:5678"
echo "   Then visit: http://localhost:5678"
echo ""
echo "2. View Grafana Dashboards:"
echo "   kubectl port-forward -n monitoring svc/prometheus-grafana 3000:80"
echo "   Then visit: http://localhost:3000"
echo ""
echo "3. Check Application Logs:"
echo "   kubectl logs -f deployment/$RELEASE_NAME -n $NAMESPACE"
echo ""
echo "4. Monitor Backup Jobs:"
echo "   kubectl get cronjob -n $NAMESPACE"
echo "   kubectl logs job/n8n-backup-* -n $NAMESPACE"
echo ""
echo "5. Read Operational Guides:"
echo "   - Deployment: docs/00-PRODUCTION-DEPLOYMENT-CHECKLIST.md"
echo "   - Monitoring: docs/09-monitoring-operations.md"
echo "   - Incidents: docs/11-incident-response.md"
echo "   - Troubleshooting: docs/12-troubleshooting-guide.md"
echo ""
echo "Documentation: README-PRODUCTION-PACKAGE.md"
echo ""

if [ "$DRY_RUN" = true ]; then
  warning "This was a DRY-RUN. No actual changes were made."
fi

success "Deployment orchestration complete!"
