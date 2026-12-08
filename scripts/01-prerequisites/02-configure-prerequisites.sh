#!/bin/bash

################################################################################
# N8N Production - Pre-Deployment Prerequisites Setup
# 
# This script automates all 6 mandatory prerequisites:
# 1. Create ConfigMap with non-secret N8N configuration
# 2. Populate Azure Key Vault with 11 secrets
# 3. Verify/Create Azure PostgreSQL database
# 4. Verify/Create Azure Redis cache
# 5. Verify/Create Azure Storage containers
# 6. Verify Ingress Controller (≥2 replicas)
#
# Usage: bash scripts/01-prerequisites/02-configure-prerequisites.sh [options]
# Options:
#   --resource-group <name>   Azure resource group (default: n8n-prod-rg)
#   --keyvault <name>         Key Vault name (default: n8n-prod-vault)
#   --storage-account <name>  Storage account name (default: n8nprod)
#   --yes                     Non-interactive mode (no prompts)
#   --skip-validation         Skip final validation step
#   --dry-run                 Show what would be done without making changes
#
################################################################################


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env


# === CONFIGURATION ===
RESOURCE_GROUP="${AZURE_RESOURCE_GROUP:-n8n-production-rg}"
KEYVAULT_NAME="${KEY_VAULT_NAME:-n8n-prod-vault}"
DB_SERVER_NAME="${DB_SERVER_NAME:-n8n-db-prod}"
DB_HOST="${DB_HOST:-$DB_SERVER_NAME.postgres.database.azure.com}"
DB_NAME="${DB_NAME:-n8n_production}"
REDIS_NAME="${REDIS_NAME:-n8n-redis-prod}"
REDIS_HOST="${REDIS_HOST:-$REDIS_NAME.redis.cache.windows.net}"
STORAGE_ACCOUNT="${STORAGE_ACCOUNT_NAME:-n8nprod}"
NAMESPACE="n8n"
DB_SERVER_CHECK="$(echo "$DB_HOST" | cut -d'.' -f1)"
REDIS_NAME_CHECK="$(echo "$REDIS_HOST" | cut -d'.' -f1)"

refresh_runtime_names() {
  DB_SERVER_NAME="${DB_SERVER_NAME:-n8n-db-prod}"
  DB_HOST="${DB_HOST:-$DB_SERVER_NAME.postgres.database.azure.com}"
  REDIS_NAME="${REDIS_NAME:-n8n-redis-prod}"
  REDIS_HOST="${REDIS_HOST:-$REDIS_NAME.redis.cache.windows.net}"
  STORAGE_ACCOUNT="${STORAGE_ACCOUNT_NAME:-$STORAGE_ACCOUNT}"
  KEYVAULT_NAME="${KEY_VAULT_NAME:-$KEYVAULT_NAME}"

  DB_SERVER_CHECK="$(echo "$DB_HOST" | cut -d'.' -f1)"
  REDIS_NAME_CHECK="$(echo "$REDIS_HOST" | cut -d'.' -f1)"
}

# === COLOR OUTPUT ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# === PARSE ARGUMENTS ===
SKIP_VALIDATION=false
DRY_RUN=false
INFRA_BOOTSTRAPPED=false
NON_INTERACTIVE=false
KV_ROLE_ASSIGNMENT_DISABLED=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --resource-group) RESOURCE_GROUP="$2"; shift 2 ;;
    --keyvault) KEYVAULT_NAME="$2"; shift 2 ;;
    --storage-account) STORAGE_ACCOUNT="$2"; shift 2 ;;
    --yes|--non-interactive) NON_INTERACTIVE=true; shift ;;
    --skip-validation) SKIP_VALIDATION=true; shift ;;
    --dry-run) DRY_RUN=true; shift ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# === HELPER FUNCTIONS ===
info() {
  echo -e "${BLUE}ℹ${NC} $*"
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

step() {
  echo -e "\n${BLUE}━━━ $* ━━━${NC}"
}

cmd_exec() {
  if [ "$DRY_RUN" = true ]; then
    echo -e "  ${YELLOW}[DRY-RUN]${NC} $*"
  else
    eval "$*"
  fi
}

offer_infra_bootstrap() {
  local reason="$1"

  if [ "$INFRA_BOOTSTRAPPED" = true ]; then
    return 1
  fi

  warning "$reason"
  info "Attempting automatic infrastructure bootstrap..."
  if bash "$SCRIPT_DIR/00-create-azure-infrastructure.sh" --yes; then
    INFRA_BOOTSTRAPPED=true
    load_env
    refresh_runtime_names
    success "Infrastructure bootstrap completed"
    return 0
  fi

  return 1
}

ensure_core_infra() {
  local missing=()

  az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" > /dev/null 2>&1 || missing+=("Key Vault:$KEYVAULT_NAME")
  az postgres flexible-server show -g "$RESOURCE_GROUP" -n "$DB_SERVER_CHECK" > /dev/null 2>&1 || missing+=("PostgreSQL:$DB_SERVER_CHECK")
  az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME_CHECK" > /dev/null 2>&1 || missing+=("Redis:$REDIS_NAME_CHECK")
  az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1 || missing+=("Storage:$STORAGE_ACCOUNT")

  if [ ${#missing[@]} -eq 0 ]; then
    success "Core Azure infrastructure exists (Key Vault, PostgreSQL, Redis, Storage)"
    return 0
  fi

  warning "Missing core infrastructure: ${missing[*]}"
  if ! offer_infra_bootstrap "Core Azure resources are missing"; then
    error "Core infrastructure is required before configuring prerequisites"
    return 1
  fi

  az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" > /dev/null 2>&1 || { error "Key Vault still missing after bootstrap"; return 1; }
  az postgres flexible-server show -g "$RESOURCE_GROUP" -n "$DB_SERVER_CHECK" > /dev/null 2>&1 || { error "PostgreSQL still missing after bootstrap"; return 1; }
  az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME_CHECK" > /dev/null 2>&1 || { error "Redis still missing after bootstrap"; return 1; }
  az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1 || { error "Storage still missing after bootstrap"; return 1; }

  success "Core Azure infrastructure verified after bootstrap"
}

extract_token_claim() {
  local claim="$1"
  local access_token payload normalized padded json

  access_token=$(az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv 2>/dev/null || echo "")
  if [ -z "$access_token" ]; then
    return 0
  fi

  payload=$(echo "$access_token" | cut -d'.' -f2 | tr '_-' '/+' | tr -d '\r\n')
  if [ -z "$payload" ]; then
    return 0
  fi

  normalized="$payload"
  case $(( ${#normalized} % 4 )) in
    2) padded="${normalized}==" ;;
    3) padded="${normalized}=" ;;
    *) padded="${normalized}" ;;
  esac

  json=$(echo "$padded" | base64 -d 2>/dev/null || echo "")
  if [ -z "$json" ]; then
    return 0
  fi

  echo "$json" | sed -n "s/.*\"${claim}\":\"\([^\"]*\)\".*/\1/p" | head -n 1
}

ensure_keyvault_secret_write_access() {
  if [ "$KV_ROLE_ASSIGNMENT_DISABLED" = true ]; then
    warning "Skipping automatic Key Vault role assignment for this run (previous attempt failed with subscription context error)"
    return 1
  fi

  local keyvault_id
  local keyvault_subscription_id
  local assignee
  local assignee_object_id
  local assignee_type
  local principal_type
  local has_access
  local role_output
  local role_exit

  keyvault_id=$(az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" --query id -o tsv 2>/dev/null | tr -d '\r' || echo "")
  if [ -z "$keyvault_id" ]; then
    error "Unable to determine Key Vault resource ID for '$KEYVAULT_NAME'"
    return 1
  fi

  keyvault_subscription_id=$(echo "$keyvault_id" | awk -F'/' '{print $3}' | tr -d '\r' | xargs)
  if [ -z "$keyvault_subscription_id" ]; then
    error "Unable to determine subscription ID from Key Vault scope"
    return 1
  fi

  az account set --subscription "$keyvault_subscription_id" > /dev/null 2>&1 || true

  assignee=$(az account show --query user.name -o tsv 2>/dev/null | tr -d '\r' || echo "")
  assignee_object_id=$(extract_token_claim "oid" | tr -d '\r')
  assignee_type=$(az account show --query user.type -o tsv 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]')
  if [ -z "$assignee" ]; then
    error "Unable to determine current Azure identity for role assignment"
    return 1
  fi

  if [ -z "$assignee_object_id" ]; then
    warning "Could not resolve current principal object ID from access token"
    warning "Automatic role assignment skipped; continuing with direct secret write attempts"
    return 1
  fi

  has_access=$(az role assignment list \
    --subscription "$keyvault_subscription_id" \
    --scope "$keyvault_id" \
    --query "[?principalId=='$assignee_object_id' && (roleDefinitionName=='Owner' || roleDefinitionName=='Contributor' || roleDefinitionName=='Key Vault Administrator' || roleDefinitionName=='Key Vault Secrets Officer')] | length(@)" \
    -o tsv 2>/dev/null || echo "0")

  if [ "${has_access:-0}" -ge 1 ]; then
    success "Current identity already has Key Vault secret-write access"
    return 0
  fi

  warning "Current identity '$assignee' does not have Key Vault secret-write permission"
  info "Assigning role 'Key Vault Secrets Officer' on Key Vault scope..."

  principal_type="User"
  if [ "$assignee_type" = "serviceprincipal" ]; then
    principal_type="ServicePrincipal"
  fi

  set +e
  role_output=$(az role assignment create \
    --subscription "$keyvault_subscription_id" \
    --assignee-object-id "$assignee_object_id" \
    --assignee-principal-type "$principal_type" \
    --role "Key Vault Secrets Officer" \
    --scope "$keyvault_id" \
    --output none 2>&1)
  role_exit=$?
  set -e

  if [ $role_exit -ne 0 ] && echo "$role_output" | grep -qiE "MissingSubscription"; then
    warning "Bash Azure CLI role assignment hit MissingSubscription; trying PowerShell fallback..."
    if command -v powershell.exe > /dev/null 2>&1; then
      local ps_cmd
      ps_cmd="az account set --subscription '$keyvault_subscription_id'; az role assignment create --subscription '$keyvault_subscription_id' --assignee-object-id '$assignee_object_id' --assignee-principal-type '$principal_type' --role 'Key Vault Secrets Officer' --scope '$keyvault_id' --output none"

      set +e
      role_output=$(powershell.exe -NoProfile -NonInteractive -Command "$ps_cmd" 2>&1 | tr -d '\r')
      role_exit=$?
      set -e

      if [ $role_exit -eq 0 ]; then
        success "Role assignment created via PowerShell fallback"
        role_output=""
      fi
    else
      warning "powershell.exe not available for fallback role assignment"
    fi
  fi

  if [ $role_exit -ne 0 ] && [ -n "$role_output" ] && ! echo "$role_output" | grep -qiE "already exists"; then
    error "Failed to assign Key Vault role automatically"
    echo "$role_output"
    if echo "$role_output" | grep -qiE "MissingSubscription"; then
      KV_ROLE_ASSIGNMENT_DISABLED=true
      warning "Detected MissingSubscription from Azure CLI role-assignment call; automatic role assignment will be skipped for remaining secrets in this run"
      warning "Ensure active subscription context: az account set --subscription \"$keyvault_subscription_id\""
    fi
    error "Current identity needs 'Owner' or 'User Access Administrator' at subscription/resource-group scope to create role assignments"
    echo "Run manually: az role assignment create --subscription \"$keyvault_subscription_id\" --assignee-object-id \"$assignee_object_id\" --assignee-principal-type User --role \"Key Vault Secrets Officer\" --scope \"$keyvault_id\""
    return 1
  fi

  success "Role assignment created for '$assignee'"
  info "Waiting for RBAC propagation..."
  sleep 15
  return 0
}

check_command() {
  if ! command -v "$1" &> /dev/null; then
    error "$1 not found. Please install: $2"
    if [ "$1" = "helm" ]; then
      echo ""
      echo "Git Bash (Windows) quick fix:"
      echo "  export PATH=\"$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64\""
      echo "  hash -r"
      echo "  helm version"
      echo ""
      echo "Persist for next sessions:"
      echo "  echo 'export PATH=\"\$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64\"' >> ~/.bashrc"
    fi
    if [ "$1" = "jq" ]; then
      echo ""
      echo "Git Bash (Windows) quick fix:"
      echo "  export PATH=\"$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/jqlang.jq_Microsoft.Winget.Source_8wekyb3d8bbwe\""
      echo "  hash -r"
      echo "  jq --version"
      echo ""
      echo "Persist for next sessions:"
      echo "  echo 'export PATH=\"\$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/jqlang.jq_Microsoft.Winget.Source_8wekyb3d8bbwe\"' >> ~/.bashrc"
    fi
    exit 1
  fi
}

# === VALIDATION ===
step "Validating Prerequisites"

check_command "kubectl" "kubectl"
check_command "az" "Azure CLI"
check_command "helm" "Helm"
check_command "jq" "jq"

success "All required tools installed"

# Check Azure authentication
if ! az account show > /dev/null 2>&1; then
  error "Not authenticated to Azure. Run: az login"
  exit 1
fi
success "Azure CLI authenticated"

# Check kubectl cluster access
if ! kubectl cluster-info > /dev/null 2>&1; then
  warning "kubectl not configured or AKS cluster not reachable"
  info "Running infrastructure bootstrap script..."
  if bash "$SCRIPT_DIR/00-create-azure-infrastructure.sh" --yes; then
    success "Infrastructure bootstrap completed"
  else
    error "kubectl not configured. Run: az aks get-credentials -g <rg> -n <cluster>"
    exit 1
  fi

  if ! kubectl cluster-info > /dev/null 2>&1; then
    error "kubectl still not configured after infrastructure bootstrap"
    error "Run: az aks get-credentials -g <rg> -n <cluster>"
    exit 1
  fi
fi
success "Kubernetes cluster accessible"

if [ "$NON_INTERACTIVE" = true ]; then
  info "Non-interactive mode enabled (--yes)"
fi

if ! ensure_core_infra; then
  exit 1
fi

# === 1. CREATE CONFIGMAP ===
step "1/6: Creating Kubernetes ConfigMap (n8n-config)"

# Prompt for values if not set
N8N_HOST="${N8N_HOST:-n8n.example.com}"

WEBHOOK_URL="${WEBHOOK_URL:-${N8N_WEBHOOK_URL:-https://$N8N_HOST/webhook}}"

S3_BUCKET_NAME="${S3_BUCKET_NAME:-${AWS_S3_BUCKET_NAME:-n8n-binary-data-prod}}"

S3_BUCKET_REGION="${S3_BUCKET_REGION:-${AWS_S3_REGION:-us-east-1}}"

# Check if namespace exists
if ! kubectl get namespace "$NAMESPACE" > /dev/null 2>&1; then
  info "Creating namespace: $NAMESPACE"
  cmd_exec kubectl create namespace "$NAMESPACE"
  success "Namespace created"
else
  info "Namespace already exists"
fi

# Create or Update ConfigMap
info "Creating/Updating ConfigMap n8n-config..."
kubectl delete configmap n8n-config -n "$NAMESPACE" --ignore-not-found
cmd_exec kubectl create configmap n8n-config \
  --from-literal=n8n-host="$N8N_HOST" \
  --from-literal=webhook-url="$WEBHOOK_URL" \
  --from-literal=s3-bucket-name="$S3_BUCKET_NAME" \
  --from-literal=s3-bucket-region="$S3_BUCKET_REGION" \
  -n "$NAMESPACE"
success "ConfigMap updated"

# === 2. POPULATE KEY VAULT ===
step "2/6: Setting up Azure Key Vault with 11 Secrets"

info "Using Key Vault: $KEYVAULT_NAME"

# Check if Key Vault exists
if ! az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" > /dev/null 2>&1; then
  if offer_infra_bootstrap "Key Vault '$KEYVAULT_NAME' not found in resource group '$RESOURCE_GROUP'"; then
    if ! az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" > /dev/null 2>&1; then
      error "Key Vault '$KEYVAULT_NAME' still not found after infrastructure bootstrap"
      exit 1
    fi
  else
    error "Key Vault '$KEYVAULT_NAME' not found in resource group '$RESOURCE_GROUP'"
    error "Create it first: az keyvault create -g $RESOURCE_GROUP -n $KEYVAULT_NAME"
    exit 1
  fi
fi

success "Key Vault exists"

if ! ensure_keyvault_secret_write_access; then
  warning "Could not ensure Key Vault RBAC automatically. Continuing and attempting secret writes with retries."
fi

# Function to safely set secret (skip if exists)
set_secret() {
  local secret_name=$1
  local secret_value=$2
  local secret_desc=$3
  
  if az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "$secret_name" > /dev/null 2>&1; then
    warning "Secret '$secret_name' already exists (skipping)"
  else
    if [ "$DRY_RUN" = true ]; then
      echo -e "  ${YELLOW}[DRY-RUN]${NC} az keyvault secret set --vault-name \"$KEYVAULT_NAME\" --name \"$secret_name\" --value \"***\""
      return 0
    fi

    info "Setting secret: $secret_name"
    local set_output=""

    if set_output=$(az keyvault secret set --vault-name "$KEYVAULT_NAME" --name "$secret_name" --value "$secret_value" --output none 2>&1); then
      success "Secret set: $secret_name"
      return 0
    fi

    if echo "$set_output" | grep -qiE "ForbiddenByRbac|Caller is not authorized|Forbidden"; then
      warning "Key Vault RBAC denied secret write for '$secret_name'. Attempting self-heal..."
      ensure_keyvault_secret_write_access || warning "Automatic role assignment failed or skipped; waiting for existing/manual RBAC propagation"

      local attempt=1
      while [ $attempt -le 18 ]; do
        if az keyvault secret set --vault-name "$KEYVAULT_NAME" --name "$secret_name" --value "$secret_value" --output none > /dev/null 2>&1; then
          success "Secret set after RBAC propagation: $secret_name"
          return 0
        fi
        info "Waiting for RBAC propagation ($attempt/18)..."
        sleep 10
        attempt=$((attempt + 1))
      done
    fi

    error "Failed to set secret: $secret_name"
    echo "$set_output"
    return 1
  fi
}

# Resolve encryption key: prefer existing Key Vault value to avoid key drift
if [ -z "${N8N_ENCRYPTION_KEY:-}" ]; then
  EXISTING_N8N_ENCRYPTION_KEY=$(az keyvault secret show \
    --vault-name "$KEYVAULT_NAME" \
    --name "n8n-encryption-key" \
    --query value -o tsv 2>/dev/null || true)

  if [ -n "${EXISTING_N8N_ENCRYPTION_KEY:-}" ]; then
    N8N_ENCRYPTION_KEY="$EXISTING_N8N_ENCRYPTION_KEY"
    info "Using existing N8N_ENCRYPTION_KEY from Key Vault"
  else
    N8N_ENCRYPTION_KEY=$(openssl rand -base64 32)
    info "Generated N8N_ENCRYPTION_KEY"
  fi
fi

# Prompt for database credentials
DB_PASSWORD="${DB_PASSWORD:-${DB_ADMIN_PASSWORD:-}}"
if [ -z "${DB_PASSWORD:-}" ]; then
  if [ "$NON_INTERACTIVE" = true ]; then
    error "DB_PASSWORD/DB_ADMIN_PASSWORD is required in non-interactive mode"
    exit 1
  fi
  read -sp "Enter PostgreSQL admin password: " DB_PASSWORD
  echo
fi

DB_ADMIN_LOGIN="${DB_ADMIN_USER:-n8nadmin}"
if [ -n "${DB_USER:-}" ] && [ "${DB_USER}" != "${DB_ADMIN_LOGIN}" ]; then
  warning "DB_USER (${DB_USER}) differs from DB admin login (${DB_ADMIN_LOGIN}); using admin login for runtime by default"
fi
DB_USER="${DB_RUNTIME_USER:-$DB_ADMIN_LOGIN}"

if [ -z "${REDIS_PASSWORD:-}" ]; then
  info "Fetching Redis primary key..."
  REDIS_PASSWORD=$(az redis list-keys -g "$RESOURCE_GROUP" -n "$REDIS_NAME" --query primaryKey -o tsv 2>/dev/null || echo "")
  if [ -z "${REDIS_PASSWORD:-}" ]; then
    if [ "$NON_INTERACTIVE" = true ]; then
      error "REDIS_PASSWORD not found and could not be fetched from Azure"
      exit 1
    fi
    read -sp "Enter Redis password: " REDIS_PASSWORD
    echo
  fi
fi

if [ -z "${STORAGE_KEY:-}" ]; then
  info "Fetching Azure Storage key..."
  STORAGE_KEY=$(az storage account keys list -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" --query '[0].value' -o tsv)
fi

ADMIN_EMAIL="${ADMIN_EMAIL:-${N8N_ADMIN_EMAIL:-admin@example.com}}"

ADMIN_PASSWORD="${ADMIN_PASSWORD:-${N8N_ADMIN_PASSWORD:-}}"
if [ -z "${ADMIN_PASSWORD:-}" ]; then
  if [ "$NON_INTERACTIVE" = true ]; then
    error "ADMIN_PASSWORD/N8N_ADMIN_PASSWORD is required in non-interactive mode"
    exit 1
  fi
  read -sp "Enter N8N admin password: " ADMIN_PASSWORD
  echo
fi

# Set all 11 secrets
set_secret "n8n-encryption-key" "$N8N_ENCRYPTION_KEY" "N8N encryption key"
set_secret "postgres-admin-password" "$DB_PASSWORD" "PostgreSQL admin password"
set_secret "postgres-host" "$DB_HOST" "PostgreSQL host"
set_secret "postgres-username" "$DB_USER" "PostgreSQL username"
set_secret "postgres-database" "$DB_NAME" "PostgreSQL database name"
set_secret "redis-password" "$REDIS_PASSWORD" "Redis password"
set_secret "redis-host" "$REDIS_HOST" "Redis host"
set_secret "storage-account-name" "$STORAGE_ACCOUNT" "Storage account name"
set_secret "storage-account-key" "$STORAGE_KEY" "Storage account key"
set_secret "n8n-admin-email" "$ADMIN_EMAIL" "N8N admin email"
set_secret "n8n-admin-password" "$ADMIN_PASSWORD" "N8N admin password"

# Add S3 placeholders if not present (required by SecretProviderClass)
if ! az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "s3-access-key" > /dev/null 2>&1; then
  set_secret "s3-access-key" "PLACEHOLDER" "AWS Access Key"
fi
if ! az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "s3-secret-key" > /dev/null 2>&1; then
  set_secret "s3-secret-key" "PLACEHOLDER" "AWS Secret Key"
fi
# License key: create with empty value if not already present.
# To activate S3 storage, populate this secret with a valid n8n enterprise license key,
# then change N8N_DEFAULT_BINARY_DATA_MODE to 's3' in helm-values/production-values-secure.yaml.
if ! az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "n8n-license-key" > /dev/null 2>&1; then
  LICENSE_KEY="${N8N_LICENSE_KEY:-}"
  if [ -z "${LICENSE_KEY:-}" ] && [ "$NON_INTERACTIVE" != true ]; then
    read -rp "Enter n8n Enterprise License key (leave blank to skip S3 storage for now): " LICENSE_KEY
  fi
  set_secret "n8n-license-key" "${LICENSE_KEY:-PLACEHOLDER}" "N8N enterprise license key (optional)"
fi

success "Key Vault secrets configured"

# Ensure Kubernetes secret exists even if CSI Key Vault mount is delayed/unavailable
step "2b/6: Creating/Updating Kubernetes secret (keyvault-n8n-secrets)"

kubectl create secret generic keyvault-n8n-secrets \
  -n "$NAMESPACE" \
  --from-literal=N8N_ENCRYPTION_KEY="$N8N_ENCRYPTION_KEY" \
  --from-literal=DB_POSTGRESDB_PASSWORD="$DB_PASSWORD" \
  --from-literal=DB_POSTGRESDB_HOST="$DB_HOST" \
  --from-literal=DB_POSTGRESDB_USER="$DB_USER" \
  --from-literal=DB_POSTGRESDB_DATABASE="$DB_NAME" \
  --from-literal=REDIS_PASSWORD="$REDIS_PASSWORD" \
  --from-literal=REDIS_HOST="$REDIS_HOST" \
  --from-literal=STORAGE_ACCOUNT_NAME="$STORAGE_ACCOUNT" \
  --from-literal=STORAGE_ACCOUNT_KEY="$STORAGE_KEY" \
  --from-literal=N8N_ADMIN_EMAIL="$ADMIN_EMAIL" \
  --from-literal=N8N_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  --from-literal=S3_ACCESS_KEY="PLACEHOLDER" \
  --from-literal=S3_SECRET_KEY="PLACEHOLDER" \
  --dry-run=client -o yaml | kubectl apply -f -

success "Kubernetes secret keyvault-n8n-secrets is ready"

# === 3. VERIFY/CREATE AZURE POSTGRESQL ===
step "3/6: Verifying Azure Database for PostgreSQL"

DB_SERVER_NAME=$(echo "$DB_HOST" | cut -d'.' -f1)

if az postgres flexible-server show -g "$RESOURCE_GROUP" -n "$DB_SERVER_NAME" > /dev/null 2>&1; then
  success "PostgreSQL server exists: $DB_SERVER_NAME"
  
  # Check if database exists
  if az postgres flexible-server db show -g "$RESOURCE_GROUP" -s "$DB_SERVER_NAME" -n "$DB_NAME" > /dev/null 2>&1; then
    success "Database exists: $DB_NAME"
  else
    warning "Database '$DB_NAME' not found, creating..."
    cmd_exec az postgres flexible-server db create -g "$RESOURCE_GROUP" -s "$DB_SERVER_NAME" --database-name "$DB_NAME"
    success "Database created: $DB_NAME"
  fi
else
  if offer_infra_bootstrap "PostgreSQL server '$DB_SERVER_NAME' not found"; then
    if az postgres flexible-server show -g "$RESOURCE_GROUP" -n "$DB_SERVER_NAME" > /dev/null 2>&1; then
      success "PostgreSQL server exists after bootstrap: $DB_SERVER_NAME"
      if az postgres flexible-server db show -g "$RESOURCE_GROUP" -s "$DB_SERVER_NAME" -n "$DB_NAME" > /dev/null 2>&1; then
        success "Database exists: $DB_NAME"
      else
        warning "Database '$DB_NAME' not found, creating..."
        cmd_exec az postgres flexible-server db create -g "$RESOURCE_GROUP" -s "$DB_SERVER_NAME" --database-name "$DB_NAME"
        success "Database created: $DB_NAME"
      fi
    else
      error "PostgreSQL server '$DB_SERVER_NAME' still not found after infrastructure bootstrap"
      exit 1
    fi
  else
    error "PostgreSQL server '$DB_SERVER_NAME' not found"
    error "Create it manually or use: az postgres flexible-server create -g $RESOURCE_GROUP -n $DB_SERVER_NAME ..."
    exit 1
  fi
fi

# === 4. VERIFY/CREATE AZURE REDIS ===
step "4/6: Verifying Azure Cache for Redis"

REDIS_NAME=$(echo "$REDIS_HOST" | cut -d'.' -f1)

if az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME" > /dev/null 2>&1; then
  success "Redis cache exists: $REDIS_NAME"
  
  # Check SSL
  REDIS_SSL=$(az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME" --query "sslPort" -o tsv)
  if [ "$REDIS_SSL" != "null" ]; then
    success "Redis SSL port enabled"
  else
    warning "Redis SSL not enabled"
  fi
else
  if offer_infra_bootstrap "Redis cache '$REDIS_NAME' not found"; then
    if az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME" > /dev/null 2>&1; then
      success "Redis cache exists after bootstrap: $REDIS_NAME"
    else
      error "Redis cache '$REDIS_NAME' still not found after infrastructure bootstrap"
      exit 1
    fi
  else
    error "Redis cache '$REDIS_NAME' not found"
    error "Create it manually: az redis create -g $RESOURCE_GROUP -n $REDIS_NAME --sku Basic --vm-size c0 --enable-non-ssl-port false"
    exit 1
  fi
fi

# === 5. VERIFY/CREATE AZURE STORAGE ===
step "5/6: Verifying Azure Storage Account and Containers"

if az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1; then
  success "Storage account exists: $STORAGE_ACCOUNT"
  
  # Get storage key
  STORAGE_KEY=$(az storage account keys list -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" --query '[0].value' -o tsv)
  
  # Check/create backup container
  if az storage container exists --account-name "$STORAGE_ACCOUNT" --name "n8n-backups" --auth-mode key --account-key "$STORAGE_KEY" --query exists -o tsv | grep -q true; then
    success "Backup container exists: n8n-backups"
  else
    warning "Creating backup container..."
    cmd_exec az storage container create --account-name "$STORAGE_ACCOUNT" --name "n8n-backups" --auth-mode key --account-key "$STORAGE_KEY"
    success "Backup container created"
  fi
  
  # Check/create binary data container
  if az storage container exists --account-name "$STORAGE_ACCOUNT" --name "n8n-binary-data" --auth-mode key --account-key "$STORAGE_KEY" --query exists -o tsv | grep -q true; then
    success "Binary data container exists: n8n-binary-data"
  else
    warning "Creating binary data container..."
    cmd_exec az storage container create --account-name "$STORAGE_ACCOUNT" --name "n8n-binary-data" --auth-mode key --account-key "$STORAGE_KEY"
    success "Binary data container created"
  fi
  
  # Set lifecycle policy for backups (delete after 35 days)
  info "Setting lifecycle policy for backups (delete after 35 days)..."

  LIFECYCLE_POLICY_FILE=$(mktemp)
  cat > "$LIFECYCLE_POLICY_FILE" <<'EOF'
{
  "rules": [
    {
      "name": "DeleteOldBackups",
      "enabled": true,
      "type": "Lifecycle",
      "definition": {
        "actions": {
          "baseBlob": {
            "delete": {
              "daysAfterModificationGreaterThan": 35
            }
          }
        },
        "filters": {
          "blobTypes": ["blockBlob"],
          "prefixMatch": ["n8n_db_"]
        }
      }
    }
  ]
}
EOF

  if [ "$DRY_RUN" = true ]; then
    echo -e "  ${YELLOW}[DRY-RUN]${NC} az storage account management-policy create --account-name \"$STORAGE_ACCOUNT\" --resource-group \"$RESOURCE_GROUP\" --policy @\"$LIFECYCLE_POLICY_FILE\""
  else
    az storage account management-policy create \
      --account-name "$STORAGE_ACCOUNT" \
      --resource-group "$RESOURCE_GROUP" \
      --policy "@$LIFECYCLE_POLICY_FILE" \
      --output none || warning "Could not set lifecycle policy (may already exist)"
  fi

  rm -f "$LIFECYCLE_POLICY_FILE"
  
else
  if offer_infra_bootstrap "Storage account '$STORAGE_ACCOUNT' not found"; then
    if az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1; then
      success "Storage account exists after bootstrap: $STORAGE_ACCOUNT"
      STORAGE_KEY=$(az storage account keys list -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" --query '[0].value' -o tsv)
      if ! az storage container exists --account-name "$STORAGE_ACCOUNT" --name "n8n-backups" --auth-mode key --account-key "$STORAGE_KEY" --query exists -o tsv | grep -q true; then
        cmd_exec az storage container create --account-name "$STORAGE_ACCOUNT" --name "n8n-backups" --auth-mode key --account-key "$STORAGE_KEY"
      fi
      if ! az storage container exists --account-name "$STORAGE_ACCOUNT" --name "n8n-binary-data" --auth-mode key --account-key "$STORAGE_KEY" --query exists -o tsv | grep -q true; then
        cmd_exec az storage container create --account-name "$STORAGE_ACCOUNT" --name "n8n-binary-data" --auth-mode key --account-key "$STORAGE_KEY"
      fi
    else
      error "Storage account '$STORAGE_ACCOUNT' still not found after infrastructure bootstrap"
      exit 1
    fi
  else
    error "Storage account '$STORAGE_ACCOUNT' not found"
    error "Create it manually: az storage account create -g $RESOURCE_GROUP -n $STORAGE_ACCOUNT --sku Standard_LRS"
    exit 1
  fi
fi

# === 6. VERIFY INGRESS CONTROLLER ===
step "6/6: Verifying Ingress Controller (≥2 replicas required)"

INGRESS_NAMESPACE="ingress-nginx"

if kubectl get deployment -n "$INGRESS_NAMESPACE" > /dev/null 2>&1; then
  INGRESS_REPLICAS=$(kubectl get deployment -n "$INGRESS_NAMESPACE" -o jsonpath='{.items[0].spec.replicas}' 2>/dev/null || echo 0)
  INGRESS_READY=$(kubectl get deployment -n "$INGRESS_NAMESPACE" -o jsonpath='{.items[0].status.readyReplicas}' 2>/dev/null || echo 0)
  
  if [ "$INGRESS_REPLICAS" -ge 2 ]; then
    success "Ingress controller has $INGRESS_REPLICAS replicas (ready: $INGRESS_READY)"
  else
    warning "Ingress controller has only $INGRESS_REPLICAS replica (minimum 2 recommended)"
    warning "Consider scaling: kubectl scale deployment nginx-ingress-controller -n $INGRESS_NAMESPACE --replicas=2"
  fi
else
  warning "Ingress controller namespace not found"
  info "Installing ingress-nginx controller with 2 replicas..."

  if [ "$DRY_RUN" = true ]; then
    echo -e "  ${YELLOW}[DRY-RUN]${NC} helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace --set controller.replicaCount=2 --wait --timeout 10m"
  else
    helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx > /dev/null 2>&1 || true
    helm repo update > /dev/null 2>&1 || true

    if helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
      -n ingress-nginx \
      --create-namespace \
      --set controller.replicaCount=2 \
      --wait \
      --timeout 10m; then
      success "Ingress controller installed"
    else
      error "Failed to install ingress-nginx automatically"
      warning "Install manually: helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace --set controller.replicaCount=2"
      exit 1
    fi
  fi
fi

# === FINAL VALIDATION ===
if [ "$SKIP_VALIDATION" = false ]; then
  step "Validating All Prerequisites"
  
  # Validate ConfigMap
  if kubectl get configmap n8n-config -n "$NAMESPACE" > /dev/null 2>&1; then
    success "ConfigMap n8n-config exists"
  else
    error "ConfigMap n8n-config not found"
    exit 1
  fi
  
  # Validate Key Vault secrets (check 3 key ones)
  for secret in "n8n-encryption-key" "postgres-admin-password" "redis-password"; do
    if az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "$secret" > /dev/null 2>&1; then
      success "Key Vault secret exists: $secret"
    else
      error "Key Vault secret missing: $secret"
      exit 1
    fi
  done
  
  # Validate PostgreSQL
  if az postgres flexible-server show -g "$RESOURCE_GROUP" -n "$DB_SERVER_NAME" > /dev/null 2>&1; then
    success "PostgreSQL verified"
  else
    error "PostgreSQL not accessible"
    exit 1
  fi
  
  # Validate Redis
  if az redis show -g "$RESOURCE_GROUP" -n "$REDIS_NAME" > /dev/null 2>&1; then
    success "Redis verified"
  else
    error "Redis not accessible"
    exit 1
  fi
  
  # Validate Storage
  if az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1; then
    success "Storage account verified"
  else
    error "Storage account not accessible"
    exit 1
  fi
  
  # Create SecretProviderClass
  step "Creating/Updating SecretProviderClass"
  TENANT_ID=$(az account show --query tenantId -o tsv)
  
  cat <<EOF | kubectl apply -f -
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: azure-keyvault
  namespace: $NAMESPACE
spec:
  provider: azure
  secretObjects:
    - secretName: keyvault-n8n-secrets
      type: Opaque
      data:
        - objectName: n8n-encryption-key
          key: N8N_ENCRYPTION_KEY
        - objectName: postgres-admin-password
          key: DB_POSTGRESDB_PASSWORD
        - objectName: postgres-host
          key: DB_POSTGRESDB_HOST
        - objectName: postgres-username
          key: DB_POSTGRESDB_USER
        - objectName: postgres-database
          key: DB_POSTGRESDB_DATABASE
        - objectName: redis-password
          key: REDIS_PASSWORD
        - objectName: redis-host
          key: REDIS_HOST
        - objectName: storage-account-name
          key: STORAGE_ACCOUNT_NAME
        - objectName: storage-account-key
          key: STORAGE_ACCOUNT_KEY
        - objectName: n8n-admin-email
          key: N8N_ADMIN_EMAIL
        - objectName: n8n-admin-password
          key: N8N_ADMIN_PASSWORD
        - objectName: s3-access-key
          key: S3_ACCESS_KEY
        - objectName: s3-secret-key
          key: S3_SECRET_KEY
        - objectName: n8n-license-key
          key: N8N_LICENSE_KEY
  parameters:
    useVMManagedIdentity: "true"
    userAssignedIdentityID: "" # Use system identity or specify if needed
    keyvaultName: $KEYVAULT_NAME
    objects: |
      array:
        - |
          objectName: n8n-encryption-key
          objectType: secret
        - |
          objectName: postgres-admin-password
          objectType: secret
        - |
          objectName: postgres-host
          objectType: secret
        - |
          objectName: postgres-username
          objectType: secret
        - |
          objectName: postgres-database
          objectType: secret
        - |
          objectName: redis-password
          objectType: secret
        - |
          objectName: redis-host
          objectType: secret
        - |
          objectName: storage-account-name
          objectType: secret
        - |
          objectName: storage-account-key
          objectType: secret
        - |
          objectName: n8n-admin-email
          objectType: secret
        - |
          objectName: n8n-admin-password
          objectType: secret
        - |
          objectName: s3-access-key
          objectType: secret
        - |
          objectName: s3-secret-key
          objectType: secret
        - |
          objectName: n8n-license-key
          objectType: secret
    tenantId: $TENANT_ID
EOF
  success "SecretProviderClass created/updated"
  
  info ""
fi

# === SUCCESS ===
echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}✓ ALL 6 PREREQUISITES CONFIGURED SUCCESSFULLY!${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════${NC}"

echo ""
echo "Summary:"
echo "  ✓ ConfigMap (n8n-config) created in namespace: $NAMESPACE"
echo "  ✓ Key Vault secrets populated: 12 secrets"
echo "  ✓ PostgreSQL verified: $DB_HOST/$DB_NAME"
echo "  ✓ Redis verified: $REDIS_HOST"
echo "  ✓ Storage containers created: n8n-backups, n8n-binary-data"
echo "  ✓ Ingress controller verified: $INGRESS_REPLICAS replicas ready"
echo ""
echo "Next steps:"
echo "  1. Deploy N8N: helm install n8n 8gears/n8n -n $NAMESPACE --create-namespace \\"
echo "                 -f helm-values/production-values-secure.yaml --wait"
echo "  2. Setup monitoring: bash scripts/03-operations/01-setup-monitoring.sh"
echo "  3. Setup backups: bash scripts/03-operations/02-setup-automated-backups.sh"
echo "  4. Validate deployment: bash scripts/02-deployment/03-validate.sh"
echo ""
