#!/bin/bash
# ============================================================================
# N8N Production - Static IP Reservation & Assignment (Robust Version)
# ============================================================================
# This script reserves a Static Public IP in Azure and updates the Ingress
# Controller to use it. It also handles the necessary Azure annotations.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env

# --- CONFIGURATION ---
IP_NAME="n8n-production-static-ip"
RESOURCE_GROUP="${AZURE_RESOURCE_GROUP:-n8n-production-rg}"
LOCATION="${AZURE_REGION:-centralus}"
NAMESPACE="n8n"

log_banner "Static IP Configuration"

# 1. Check if IP already exists
log_info "Checking for existing Public IP: $IP_NAME..."
EXISTING_IP=$(az network public-ip show -g "$RESOURCE_GROUP" -n "$IP_NAME" --query ipAddress -o tsv 2>/dev/null || echo "")

if [ -n "$EXISTING_IP" ]; then
    log_success "Found existing Static IP: $EXISTING_IP"
    STATIC_IP="$EXISTING_IP"
else
    # 2. Reserve a new Static IP
    log_warn "Static IP not found. Reserving new Static IP in $LOCATION..."
    STATIC_IP=$(az network public-ip create \
        --resource-group "$RESOURCE_GROUP" \
        --name "$IP_NAME" \
        --sku Standard \
        --allocation-method Static \
        --location "$LOCATION" \
        --query publicIp.ipAddress -o tsv)
    
    if [ -z "$STATIC_IP" ]; then
        log_error "Failed to reserve Static IP."
        exit 1
    fi
    log_success "Reserved Static IP: $STATIC_IP"
fi

# 3. Apply the required Role Assignment (if user has permission)
log_info "Ensuring AKS Cluster Identity has access to the IP resource group..."
AKS_IDENTITY=$(az aks show -g "$RESOURCE_GROUP" -n "$AKS_CLUSTER_NAME" --query "identity.principalId" -o tsv 2>/dev/null || echo "")
if [ -n "$AKS_IDENTITY" ]; then
    log_info "AKS Principal ID: $AKS_IDENTITY"
    az role assignment create --assignee "$AKS_IDENTITY" --role "Network Contributor" --scope "/subscriptions/$AZURE_SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP" >/dev/null 2>&1 && log_success "Role assignment verified" || log_warn "Role assignment failed (ensure you have enough permissions)"
fi

# 4. Update the Ingress Service with Static IP and Resource Group annotation
log_info "Assigning IP $STATIC_IP to Ingress Controller..."
kubectl patch svc ingress-nginx-controller -n ingress-nginx -p "{\"metadata\":{\"annotations\":{\"service.beta.kubernetes.io/azure-load-balancer-resource-group\":\"$RESOURCE_GROUP\"}},\"spec\":{\"loadBalancerIP\":\"$STATIC_IP\"}}"

log_success "Ingress Controller patched with Static IP and Resource Group annotation"

# 5. Update .env for synchronization
log_info "Updating .env with new Static IP..."
NEW_HOST="${STATIC_IP}.nip.io"
NEW_WEBHOOK="http://${STATIC_IP}.nip.io"

sed -i "s|^N8N_HOST=.*|N8N_HOST=\"$NEW_HOST\"|" "$PROJECT_ROOT/.env"
sed -i "s|^N8N_WEBHOOK_URL=.*|N8N_WEBHOOK_URL=\"$NEW_WEBHOOK\"|" "$PROJECT_ROOT/.env"

log_success ".env updated with Static IP"

# 6. Update ConfigMap
kubectl patch configmap n8n-config -n "$NAMESPACE" --type merge -p "{\"data\":{\"n8n-host\":\"$NEW_HOST\",\"webhook-url\":\"$NEW_WEBHOOK/webhook\"}}"
log_success "ConfigMap updated"

log_banner "Process Complete"
log_info "Your n8n instance will now use: http://$NEW_HOST"
log_warn "Note: It may take 5-10 minutes for Azure to re-provision the LoadBalancer. Check status with: kubectl get svc -n ingress-nginx"
