#!/bin/bash
# ============================================================================
# N8N Production - IP Sync Script
# ============================================================================
# This script detects the current External IP of the Ingress Controller and
# updates the .env file and Kubernetes ConfigMap if a mismatch is found.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env

INGRESS_NAMESPACE="ingress-nginx"
INGRESS_SERVICE="ingress-nginx-controller"
NAMESPACE="n8n"

log_step "Checking LoadBalancer IP Synchronization"

# 1. Get current External IP from Kubernetes
CURRENT_IP=$(kubectl get svc "$INGRESS_SERVICE" -n "$INGRESS_NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || echo "")

if [ -z "$CURRENT_IP" ]; then
    log_error "Could not retrieve External IP for service '$INGRESS_SERVICE' in namespace '$INGRESS_NAMESPACE'."
    log_info "Ensure the Ingress Controller is deployed and has been assigned an IP."
    exit 1
fi

log_info "Detected Cluster IP: $CURRENT_IP"

# 2. Get current N8N_HOST from .env (or environment)
# Remove .nip.io suffix if present to compare pure IPs
ENV_IP=$(echo "$N8N_HOST" | sed 's/\.nip\.io//')

if [ "$CURRENT_IP" == "$ENV_IP" ]; then
    log_success "IP is already synchronized ($CURRENT_IP). No changes needed."
    exit 0
fi

log_warn "IP Mismatch detected!"
log_info "  Current Cluster IP: $CURRENT_IP"
log_info "  Configured IP (.env): $ENV_IP"

# 3. Update .env file
NEW_HOST="${CURRENT_IP}.nip.io"
NEW_WEBHOOK="http://${CURRENT_IP}.nip.io"

log_info "Updating .env file..."
cp "$PROJECT_ROOT/.env" "$PROJECT_ROOT/.env.bak"

# Use sed to update N8N_HOST and N8N_WEBHOOK_URL
# Works for both quoted and unquoted values
sed -i "s|^N8N_HOST=.*|N8N_HOST=\"$NEW_HOST\"|" "$PROJECT_ROOT/.env"
sed -i "s|^N8N_WEBHOOK_URL=.*|N8N_WEBHOOK_URL=\"$NEW_WEBHOOK\"|" "$PROJECT_ROOT/.env"

log_success ".env updated (Backup created at .env.bak)"

# 4. Update Kubernetes ConfigMap
log_info "Updating Kubernetes ConfigMap 'n8n-config'..."
kubectl patch configmap n8n-config -n "$NAMESPACE" --type merge -p "{\"data\":{\"n8n-host\":\"$NEW_HOST\",\"webhook-url\":\"$NEW_WEBHOOK/webhook\"}}"

log_success "Kubernetes ConfigMap updated"

# 5. Optional: Restart n8n to apply changes
confirm "Do you want to restart n8n-app pods to apply the new configuration?"
kubectl rollout restart deployment n8n-app -n "$NAMESPACE"
log_success "Restart initiated"

log_banner "IP Synchronization Complete"
log_info "New Host: $NEW_HOST"
