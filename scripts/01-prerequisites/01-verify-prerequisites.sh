#!/bin/bash

################################################################################
# N8N Production - Pre-Deployment Verification Checklist
#
# This script performs a detailed verification of all 6 prerequisites
# before deployment is attempted.
#
# Returns:
#   0 = ALL PREREQUISITES VERIFIED ✓
#   1 = ONE OR MORE PREREQUISITES MISSING
#
################################################################################


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env


# === COLORS ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PASSED=0
FAILED=0
WARNINGS=0

# === HELPERS ===
check_pass() {
  echo -e "${GREEN}✓${NC} $*"
  ((PASSED++)) || true
}

check_fail() {
  echo -e "${RED}✗${NC} $*"
  ((FAILED++)) || true
}

check_warn() {
  echo -e "${YELLOW}⚠${NC} $*"
  ((WARNINGS++)) || true
}

section() {
  echo ""
  echo -e "${BLUE}━━━${NC} $* ${BLUE}━━━${NC}"
}

# === SETUP ===
section "N8N Production Pre-Deployment Verification"

NAMESPACE="n8n"
RESOURCE_GROUP="${AZURE_RESOURCE_GROUP:-n8n-production-rg}"
KEYVAULT_NAME="${KEY_VAULT_NAME:-n8n-prod-vault}"

# === CHECK 1: CONFIGMAP ===
section "1/6: Kubernetes ConfigMap (n8n-config)"

if kubectl get namespace "$NAMESPACE" > /dev/null 2>&1; then
  check_pass "Namespace '$NAMESPACE' exists"
else
  check_fail "Namespace '$NAMESPACE' does not exist"
fi

if kubectl get configmap n8n-config -n "$NAMESPACE" > /dev/null 2>&1; then
  check_pass "ConfigMap n8n-config exists"
  
  # Check required keys
  for key in n8n-host webhook-url s3-bucket-name s3-bucket-region; do
    value=$(kubectl get configmap n8n-config -n "$NAMESPACE" -o jsonpath="{.data.$key}" 2>/dev/null || echo "")
    if [ -n "$value" ]; then
      check_pass "  ✓ Key '$key' present: '$value'"
    else
      check_fail "  Key '$key' is empty or missing"
    fi
  done
else
  check_fail "ConfigMap n8n-config not found"
fi

# === CHECK 2: KEY VAULT ===
section "2/6: Azure Key Vault Secrets"

if ! command -v az &> /dev/null; then
  check_fail "Azure CLI not installed"
else
  if az keyvault show -g "$RESOURCE_GROUP" -n "$KEYVAULT_NAME" > /dev/null 2>&1; then
    check_pass "Key Vault '$KEYVAULT_NAME' exists"
    
    # Check all 11 secrets
    required_secrets=(
      "n8n-encryption-key"
      "postgres-admin-password"
      "postgres-host"
      "postgres-username"
      "postgres-database"
      "redis-password"
      "redis-host"
      "storage-account-name"
      "storage-account-key"
      "n8n-admin-email"
      "n8n-admin-password"
    )
    
    for secret in "${required_secrets[@]}"; do
      if az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "$secret" > /dev/null 2>&1; then
        check_pass "  ✓ Secret '$secret' exists"
      else
        check_fail "  Secret '$secret' missing"
      fi
    done
  else
    check_fail "Key Vault '$KEYVAULT_NAME' not found"
  fi
fi

# === CHECK 3: POSTGRESQL ===
section "3/6: Azure Database for PostgreSQL"

if ! command -v az &> /dev/null; then
  check_fail "Azure CLI not installed"
else
  # Try to find PostgreSQL server
  PG_SERVERS=$(az postgres flexible-server list -g "$RESOURCE_GROUP" --query "[].name" -o tsv 2>/dev/null || echo "")
  
  if [ -z "$PG_SERVERS" ]; then
    check_fail "No PostgreSQL servers found in resource group '$RESOURCE_GROUP'"
  else
    for server in $PG_SERVERS; do
      check_pass "PostgreSQL server found: $server"
      
      # Check databases
      DB_NAME=$(az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "postgres-database" --query "value" -o tsv 2>/dev/null || echo "n8n_production")
      
      if az postgres flexible-server db show -g "$RESOURCE_GROUP" -s "$server" -n "$DB_NAME" > /dev/null 2>&1; then
        check_pass "  ✓ Database '$DB_NAME' exists"
      else
        check_warn "  Database '$DB_NAME' not found (will be created by N8N)"
      fi
    done
  fi
fi

# === CHECK 4: REDIS ===
section "4/6: Azure Cache for Redis"

if ! command -v az &> /dev/null; then
  check_fail "Azure CLI not installed"
else
  REDIS_SERVERS=$(az redis list -g "$RESOURCE_GROUP" --query "[].name" -o tsv 2>/dev/null || echo "")
  
  if [ -z "$REDIS_SERVERS" ]; then
    check_fail "No Redis caches found in resource group '$RESOURCE_GROUP'"
  else
    for redis in $REDIS_SERVERS; do
      check_pass "Redis cache found: $redis"
      
      # Check SSL
      SSL_ENABLED=$(az redis show -g "$RESOURCE_GROUP" -n "$redis" --query "sslPort" -o tsv)
      if [ "$SSL_ENABLED" != "null" ]; then
        check_pass "  ✓ SSL/TLS enabled"
      else
        check_warn "  SSL/TLS may not be configured"
      fi
    done
  fi
fi

# === CHECK 5: STORAGE ===
section "5/6: Azure Storage Account"

if ! command -v az &> /dev/null; then
  check_fail "Azure CLI not installed"
else
  STORAGE_ACCOUNT=$(az keyvault secret show --vault-name "$KEYVAULT_NAME" --name "storage-account-name" --query "value" -o tsv 2>/dev/null || echo "")
  
  if [ -z "$STORAGE_ACCOUNT" ]; then
    check_warn "Storage account name not found in Key Vault"
  else
    if az storage account show -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" > /dev/null 2>&1; then
      check_pass "Storage account '$STORAGE_ACCOUNT' exists"
      
      # Check containers
      STORAGE_KEY=$(az storage account keys list -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT" --query '[0].value' -o tsv)
      
      for container in "n8n-backups" "n8n-binary-data"; do
        if az storage container exists --account-name "$STORAGE_ACCOUNT" --name "$container" --auth-mode key --account-key "$STORAGE_KEY" --query exists -o tsv | grep -q true; then
          check_pass "  ✓ Container '$container' exists"
        else
          check_warn "  Container '$container' missing (will be created)"
        fi
      done
    else
      check_fail "Storage account '$STORAGE_ACCOUNT' not found"
    fi
  fi
fi

# === CHECK 6: INGRESS ===
section "6/6: Kubernetes Ingress Controller"

if ! command -v kubectl &> /dev/null; then
  check_fail "kubectl not installed"
else
  INGRESS_NS="ingress-nginx"
  
  if kubectl get namespace "$INGRESS_NS" > /dev/null 2>&1; then
    check_pass "Ingress namespace exists: $INGRESS_NS"
    
    # Check replicas
    REPLICAS=$(kubectl get deployment -n "$INGRESS_NS" -o jsonpath='{.items[0].spec.replicas}' 2>/dev/null || echo 0)
    READY=$(kubectl get deployment -n "$INGRESS_NS" -o jsonpath='{.items[0].status.readyReplicas}' 2>/dev/null || echo 0)
    
    if [ "$REPLICAS" -ge 2 ]; then
      check_pass "Ingress controller has $REPLICAS replicas (ready: $READY)"
    else
      check_warn "Ingress controller has only $REPLICAS replica (recommended: ≥2)"
    fi
  else
    check_fail "Ingress namespace '$INGRESS_NS' not found"
    check_warn "Install: helm install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace"
  fi
fi

# === SUMMARY ===
echo ""
echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo "Verification Summary:"
echo -e "  ${GREEN}Passed:${NC}   $PASSED"
echo -e "  ${RED}Failed:${NC}   $FAILED"
echo -e "  ${YELLOW}Warnings:${NC} $WARNINGS"
echo ""

if [ $FAILED -eq 0 ]; then
  echo -e "${GREEN}✓ ALL PREREQUISITES VERIFIED - READY FOR DEPLOYMENT${NC}"
  exit 0
else
  echo -e "${RED}✗ ONE OR MORE PREREQUISITES MISSING - FIX ISSUES BEFORE DEPLOYMENT${NC}"
  exit 1
fi
