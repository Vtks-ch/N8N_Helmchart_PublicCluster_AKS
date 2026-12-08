#!/bin/bash
# ============================================================================
# N8N Production — Azure Infrastructure Setup
# ============================================================================
# Creates ALL Azure resources needed for N8N production deployment:
#   1. Resource Group
#   2. AKS Cluster
#   3. Azure Database for PostgreSQL (Flexible Server)
#   4. Azure Cache for Redis
#   5. Azure Storage Account (for backups)
#   6. Azure Key Vault
#
# Prerequisites: Azure CLI authenticated (az login)
# Usage: bash scripts/01-prerequisites/00-create-azure-infrastructure.sh
# ============================================================================

source "$(dirname "$0")/../00-common.sh"
load_env

extract_token_claim() {
  local claim="$1"
  local access_token payload normalized padded json

  access_token=$(az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv 2>/dev/null || echo "")
  if [ -z "$access_token" ]; then
    return 0
  fi

  payload=$(echo "$access_token" | cut -d'.' -f2 | tr '_-' '/+' | tr -d '\r\n')
  normalized="$payload"
  case $(( ${#normalized} % 4 )) in
    2) padded="${normalized}==" ;;
    3) padded="${normalized}=" ;;
    *) padded="${normalized}" ;;
  esac

  json=$(echo "$padded" | base64 -d 2>/dev/null || echo "")
  echo "$json" | sed -n "s/.*\"${claim}\":\"\([^\"]*\)\".*/\1/p" | head -n 1
}

# --- Args ---
AUTO_CONFIRM=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|--auto-confirm)
      AUTO_CONFIRM=true
      shift
      ;;
    *)
      log_error "Unknown option: $1"
      log_error "Usage: bash scripts/01-prerequisites/00-create-azure-infrastructure.sh [--yes]"
      exit 1
      ;;
  esac
done

# --- Unique ID Generation ---
# Generate a random suffix for resources requiring global uniqueness
UNIQUE_SUFFIX=$(head /dev/urandom | tr -dc 'a-z0-9' | head -c 5 ; echo '')

# --- Config (from .env or defaults) ---
RESOURCE_GROUP="${AZURE_RESOURCE_GROUP:-n8n-production-rg}"
LOCATION="${AZURE_REGION:-centralus}"
AKS_CLUSTER="${AKS_CLUSTER_NAME:-n8n-production-aks}"
AKS_NODE_COUNT="${AKS_NODE_COUNT:-3}"
AKS_NODE_VM="${AKS_NODE_VM_SIZE:-Standard_D4s_v3}"
DB_SERVER="${DB_SERVER_NAME:-n8n-db-$UNIQUE_SUFFIX}"
DB_ADMIN="${DB_ADMIN_USER:-n8nadmin}"
DB_PASSWORD="${DB_PASSWORD:-${DB_ADMIN_PASSWORD:-}}"
DB_SKU="${DB_SKU:-Burstable}"
DB_TIER="${DB_TIER:-Standard_B2s}"
DB_VERSION="${DB_VERSION:-15}"
DB_STORAGE="${DB_STORAGE_GB:-32}"
REDIS_NAME="${REDIS_NAME:-n8n-redis-$UNIQUE_SUFFIX}"
REDIS_SKU="${REDIS_SKU:-Basic}"
REDIS_SIZE="${REDIS_SIZE:-C0}"
STORAGE_ACCOUNT="${STORAGE_ACCOUNT_NAME:-n8nstorage$UNIQUE_SUFFIX}"
KEYVAULT="${KEY_VAULT_NAME:-n8n-prod-vault}"

ENV_FILE=".env"
DB_SERVER_ORIGINAL="$DB_SERVER"
REDIS_NAME_ORIGINAL="$REDIS_NAME"
STORAGE_ACCOUNT_ORIGINAL="$STORAGE_ACCOUNT"
KEYVAULT_ORIGINAL="$KEYVAULT"

set_env_value() {
  local key="$1"
  local value="$2"

  if [ -f "$ENV_FILE" ]; then
    if grep -qE "^[[:space:]]*${key}=" "$ENV_FILE"; then
      sed -i "s|^[[:space:]]*${key}=.*|${key}=\"${value}\"|" "$ENV_FILE"
    else
      echo "${key}=\"${value}\"" >> "$ENV_FILE"
    fi
  fi
}

ensure_postgres_name_available() {
  if az postgres flexible-server show --resource-group "$RESOURCE_GROUP" --name "$DB_SERVER" > /dev/null 2>&1; then
    return 0
  fi

  local available
  available=$(az postgres flexible-server check-name-availability --name "$DB_SERVER" --query "nameAvailable" -o tsv 2>/dev/null || echo "true")
  if [ "$available" = "true" ]; then
    return 0
  fi

  local fallback="n8n-db-${UNIQUE_SUFFIX}"
  log_warn "PostgreSQL server name '$DB_SERVER' is already used globally"
  log_warn "Switching to available fallback name: $fallback"
  DB_SERVER="$fallback"
}

create_postgres_server_with_fallback() {
  local admin_password="$1"
  local create_output=""
  local candidate_name="$DB_SERVER"

  for _ in 1 2 3; do
    if create_output=$(az postgres flexible-server create \
      --resource-group "$RESOURCE_GROUP" \
      --name "$candidate_name" \
      --location "$LOCATION" \
      --admin-user "$DB_ADMIN" \
      --admin-password "$admin_password" \
      --sku-name "$DB_TIER" \
      --tier "$DB_SKU" \
      --version "$DB_VERSION" \
      --storage-size "$DB_STORAGE" \
      --public-access 0.0.0.0 \
      --yes \
      --output none 2>&1); then
      DB_SERVER="$candidate_name"
      return 0
    fi

    # Sometimes Azure returns an error even when the server is eventually created.
    if az postgres flexible-server show --resource-group "$RESOURCE_GROUP" --name "$candidate_name" > /dev/null 2>&1; then
      log_warn "PostgreSQL create returned error, but server exists now: $candidate_name"
      DB_SERVER="$candidate_name"
      return 0
    fi

    if echo "$create_output" | grep -qiE "specified server name is already used|name.*not available|already taken"; then
      local extra_suffix
      extra_suffix=$(head /dev/urandom | tr -dc 'a-z0-9' | head -c 4 ; echo '')
      candidate_name="n8n-db-${UNIQUE_SUFFIX}${extra_suffix}"
      log_warn "PostgreSQL name is globally used. Retrying with: $candidate_name"
      continue
    fi

    if echo "$create_output" | grep -qiE "InternalServerError|unexpected error occured|unexpected error occurred"; then
      log_warn "Azure returned transient PostgreSQL InternalServerError. Retrying..."
      sleep 15
      continue
    fi

    echo "$create_output"
    return 1
  done

  echo "$create_output"
  return 1
}

create_storage_account_with_fallback() {
  local create_output=""
  local candidate_name="$STORAGE_ACCOUNT"

  for _ in 1 2 3; do
    if create_output=$(az storage account create \
      --resource-group "$RESOURCE_GROUP" \
      --name "$candidate_name" \
      --location "$LOCATION" \
      --sku Standard_LRS \
      --kind StorageV2 \
      --https-only true \
      --output none 2>&1); then
      STORAGE_ACCOUNT="$candidate_name"
      return 0
    fi

    if echo "$create_output" | grep -qiE "StorageAccountAlreadyTaken|already taken|name is not available"; then
      local extra_suffix
      extra_suffix=$(head /dev/urandom | tr -dc 'a-z0-9' | head -c 4 ; echo '')
      candidate_name="n8nstorage${UNIQUE_SUFFIX}${extra_suffix}"
      candidate_name=$(echo "$candidate_name" | tr -cd 'a-z0-9' | cut -c1-24)
      log_warn "Storage account name is globally used. Retrying with: $candidate_name"
      continue
    fi

    echo "$create_output"
    return 1
  done

  echo "$create_output"
  return 1
}

log_banner "N8N AZURE INFRASTRUCTURE SETUP"

echo "This will create the following Azure resources:"
echo "  Resource Group:  $RESOURCE_GROUP ($LOCATION)"
echo "  AKS Cluster:     $AKS_CLUSTER ($AKS_NODE_COUNT x $AKS_NODE_VM)"
echo "  PostgreSQL:      $DB_SERVER (Flexible, v$DB_VERSION, ${DB_STORAGE}GB)"
echo "  Redis:           $REDIS_NAME ($REDIS_SKU $REDIS_SIZE)"
echo "  Storage Account: $STORAGE_ACCOUNT"
echo "  Key Vault:       $KEYVAULT"
echo ""
if [ "$AUTO_CONFIRM" = true ]; then
  log_info "Auto-confirm enabled (--yes). Proceeding without prompt."
else
  confirm "Create all resources?"
fi

require_azure_auth
ensure_postgres_name_available

# --- 1. Resource Group ---
log_step "1/6: Creating Resource Group"
if az group show --name "$RESOURCE_GROUP" &> /dev/null; then
  log_warn "Resource group already exists: $RESOURCE_GROUP"
else
  retry 3 5 az group create --name "$RESOURCE_GROUP" --location "$LOCATION" --output none
  log_success "Resource group created: $RESOURCE_GROUP"
fi

# --- 2. AKS Cluster ---
log_step "2/6: Creating AKS Cluster"
if az aks show --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER" &> /dev/null; then
  log_warn "AKS cluster already exists: $AKS_CLUSTER"
else
  log_info "Creating AKS cluster (this takes 5-10 minutes)..."
  retry 2 10 az aks create \
    --resource-group "$RESOURCE_GROUP" \
    --name "$AKS_CLUSTER" \
    --location "$LOCATION" \
    --node-count "$AKS_NODE_COUNT" \
    --node-vm-size "$AKS_NODE_VM" \
    --network-plugin azure \
    --enable-managed-identity \
    --enable-addons monitoring,azure-keyvault-secrets-provider \
    --generate-ssh-keys \
    --output none
  log_success "AKS cluster created: $AKS_CLUSTER"
fi

log_info "Getting AKS credentials..."
az aks get-credentials --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER" --overwrite-existing
log_success "kubectl configured for $AKS_CLUSTER"

# --- 3. PostgreSQL Flexible Server ---
log_step "3/6: Creating Azure Database for PostgreSQL (Flexible Server)"
if az postgres flexible-server show --resource-group "$RESOURCE_GROUP" --name "$DB_SERVER" &> /dev/null; then
  log_warn "PostgreSQL server already exists: $DB_SERVER"
else
  if [ -z "${DB_PASSWORD:-}" ]; then
    log_info "Enter a password for the PostgreSQL admin user ($DB_ADMIN):"
    read -sp "Password: " DB_PASSWORD
    echo ""
  else
    log_info "Using DB_PASSWORD from environment"
  fi

  if ! create_postgres_server_with_fallback "$DB_PASSWORD"; then
    log_error "Failed to create PostgreSQL Flexible Server"
    exit 1
  fi
  log_success "PostgreSQL created: $DB_SERVER"

  # Create n8n database
  log_info "Creating database: n8n_production"
  az postgres flexible-server db create \
    --resource-group "$RESOURCE_GROUP" \
    --server-name "$DB_SERVER" \
    --database-name "n8n_production" \
    --output none
  log_success "Database created: n8n_production"

  # Enable PostgreSQL extensions
  log_info "Enabling required extensions..."
  az postgres flexible-server parameter set \
    --resource-group "$RESOURCE_GROUP" \
    --server-name "$DB_SERVER" \
    --name azure.extensions \
    --value "UUID-OSSP" \
    --output none || log_warn "Could not enable extensions"
fi

# --- 4. Azure Cache for Redis ---
log_step "4/6: Creating Azure Cache for Redis"
if az redis show --resource-group "$RESOURCE_GROUP" --name "$REDIS_NAME" &> /dev/null; then
  log_warn "Redis already exists: $REDIS_NAME"
else
  log_info "Creating Redis cache (this takes 10-20 minutes)..."
  retry 2 10 az redis create \
    --resource-group "$RESOURCE_GROUP" \
    --name "$REDIS_NAME" \
    --location "$LOCATION" \
    --sku "$REDIS_SKU" \
    --vm-size "$REDIS_SIZE" \
    --minimum-tls-version "1.2" \
    --output none
  log_success "Redis created: $REDIS_NAME"
fi

# --- 5. Storage Account (for backups) ---
log_step "5/6: Creating Azure Storage Account (for backups)"
if az storage account show --resource-group "$RESOURCE_GROUP" --name "$STORAGE_ACCOUNT" &> /dev/null; then
  log_warn "Storage account already exists: $STORAGE_ACCOUNT"
else
  if ! create_storage_account_with_fallback; then
    log_error "Failed to create Storage Account"
    exit 1
  fi
  log_success "Storage account created: $STORAGE_ACCOUNT"
fi

# Create backup container
STORAGE_KEY=$(az storage account keys list \
  --resource-group "$RESOURCE_GROUP" \
  --account-name "$STORAGE_ACCOUNT" \
  --query '[0].value' -o tsv)

az storage container create \
  --account-name "$STORAGE_ACCOUNT" \
  --account-key "$STORAGE_KEY" \
  --name "n8n-backups" \
  --public-access off \
  --output none 2>/dev/null || true
log_success "Backup container ready: n8n-backups"

# --- 6. Azure Key Vault ---
log_step "6/6: Creating Azure Key Vault"
if az keyvault show --resource-group "$RESOURCE_GROUP" --name "$KEYVAULT" &> /dev/null; then
  log_warn "Key Vault already exists: $KEYVAULT"
else
  retry 3 5 az keyvault create \
    --resource-group "$RESOURCE_GROUP" \
    --name "$KEYVAULT" \
    --location "$LOCATION" \
    --enable-purge-protection \
    --enable-rbac-authorization \
    --output none
  log_success "Key Vault created: $KEYVAULT"
fi

# Grant AKS managed identity access to Key Vault
log_info "Granting AKS identity access to Key Vault..."
KEYVAULT_ID=$(az keyvault show --name "$KEYVAULT" --query "id" -o tsv | tr -d '\r')
KEYVAULT_SUBSCRIPTION_ID=$(echo "$KEYVAULT_ID" | awk -F'/' '{print $3}' | tr -d '\r' | xargs)
if [ -n "$KEYVAULT_SUBSCRIPTION_ID" ]; then
  az account set --subscription "$KEYVAULT_SUBSCRIPTION_ID" > /dev/null 2>&1 || true
fi
AKS_IDENTITY=$(az aks show \
  --resource-group "$RESOURCE_GROUP" \
  --name "$AKS_CLUSTER" \
  --query "identityProfile.kubeletidentity.objectId" -o tsv 2>/dev/null || echo "")

if [ -n "$AKS_IDENTITY" ]; then
  az role assignment create \
    --subscription "$KEYVAULT_SUBSCRIPTION_ID" \
    --role "Key Vault Secrets User" \
    --assignee "$AKS_IDENTITY" \
    --scope "$KEYVAULT_ID" \
    --output none 2>/dev/null || log_warn "Role assignment may already exist"
  log_success "AKS identity granted Key Vault access"
else
  log_warn "Could not get AKS identity — grant Key Vault access manually"
fi

# Grant current Azure caller access to set secrets during prerequisite configuration
CURRENT_ASSIGNEE=$(az account show --query user.name -o tsv 2>/dev/null | tr -d '\r' || echo "")
CURRENT_ASSIGNEE_OBJECT_ID=$(extract_token_claim "oid" | tr -d '\r')
CURRENT_ASSIGNEE_TYPE=$(az account show --query user.type -o tsv 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]')
if [ -n "$CURRENT_ASSIGNEE" ]; then
  if [ -n "$CURRENT_ASSIGNEE_OBJECT_ID" ]; then
    if [ "$CURRENT_ASSIGNEE_TYPE" = "serviceprincipal" ]; then
      az role assignment create \
        --subscription "$KEYVAULT_SUBSCRIPTION_ID" \
        --role "Key Vault Secrets Officer" \
        --assignee-object-id "$CURRENT_ASSIGNEE_OBJECT_ID" \
        --assignee-principal-type ServicePrincipal \
        --scope "$KEYVAULT_ID" \
        --output none 2>/dev/null || log_warn "Current caller role assignment may already exist or caller cannot assign roles"
    else
      az role assignment create \
        --subscription "$KEYVAULT_SUBSCRIPTION_ID" \
        --role "Key Vault Secrets Officer" \
        --assignee-object-id "$CURRENT_ASSIGNEE_OBJECT_ID" \
        --assignee-principal-type User \
        --scope "$KEYVAULT_ID" \
        --output none 2>/dev/null || log_warn "Current caller role assignment may already exist or caller cannot assign roles"
    fi
  else
    log_warn "Could not resolve current caller object ID from token; skipping automatic caller role assignment"
  fi
  log_success "Current caller granted Key Vault secret management access (if RBAC permissions allow)"
else
  log_warn "Could not determine current Azure caller for Key Vault role assignment"
fi

# Persist effective resource names for next scripts/runs (stabilize .env values)
set_env_value "DB_SERVER_NAME" "$DB_SERVER"
set_env_value "REDIS_NAME" "$REDIS_NAME"
set_env_value "STORAGE_ACCOUNT_NAME" "$STORAGE_ACCOUNT"
set_env_value "KEY_VAULT_NAME" "$KEYVAULT"

if [ "$DB_SERVER" != "$DB_SERVER_ORIGINAL" ]; then
  log_warn "Updated .env: DB_SERVER_NAME=$DB_SERVER"
fi
if [ "$REDIS_NAME" != "$REDIS_NAME_ORIGINAL" ]; then
  log_warn "Updated .env: REDIS_NAME=$REDIS_NAME"
fi
if [ "$STORAGE_ACCOUNT" != "$STORAGE_ACCOUNT_ORIGINAL" ]; then
  log_warn "Updated .env: STORAGE_ACCOUNT_NAME=$STORAGE_ACCOUNT"
fi
if [ "$KEYVAULT" != "$KEYVAULT_ORIGINAL" ]; then
  log_warn "Updated .env: KEY_VAULT_NAME=$KEYVAULT"
fi

# --- Summary ---
log_banner "INFRASTRUCTURE SETUP COMPLETE"
echo "Resources created in: $RESOURCE_GROUP ($LOCATION)"
echo ""
echo "  AKS Cluster:     $AKS_CLUSTER"
echo "  PostgreSQL:      $DB_SERVER.postgres.database.azure.com"
echo "  Redis:           $REDIS_NAME.redis.cache.windows.net"
echo "  Storage Account: $STORAGE_ACCOUNT"
echo "  Key Vault:       $KEYVAULT"
echo ""
echo "Next steps:"
echo "  1. Setup S3 bucket:    bash scripts/01-prerequisites/05-setup-s3-storage.sh"
echo "  2. Configure secrets:  bash scripts/01-prerequisites/02-configure-prerequisites.sh"
echo "  3. Deploy N8N:         bash scripts/02-deployment/01-deploy.sh deploy"
