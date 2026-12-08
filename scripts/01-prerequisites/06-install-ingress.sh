#!/bin/bash
# ============================================================================
# N8N Production — Ingress Controller Setup
# ============================================================================
# Installs NGINX Ingress Controller via Helm and waits for External IP.
# ============================================================================

source "$(dirname "$0")/../00-common.sh"

log_banner "INGRESS CONTROLLER SETUP"

require_cmd helm kubectl

# Add Helm repo
log_info "Adding ingress-nginx Helm repository..."
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update

# Install Ingress Controller
log_info "Installing NGINX Ingress Controller..."
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.replicaCount=2 \
  --set controller.nodeSelector.workload=n8n 2>/dev/null || \
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.replicaCount=2

# Wait for External IP
log_info "Waiting for External IP (this may take 1-2 minutes)..."
EXTERNAL_IP=""
while [ -z "$EXTERNAL_IP" ]; do
  EXTERNAL_IP=$(kubectl get svc -n ingress-nginx ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || echo "")
  [ -z "$EXTERNAL_IP" ] && sleep 10
done

log_success "Ingress Controller installed!"
echo ""
echo "  External IP: $EXTERNAL_IP"
echo ""
echo "Next step:"
echo "  Use this IP when prompted by: bash scripts/01-prerequisites/02-configure-prerequisites.sh"
echo ""
