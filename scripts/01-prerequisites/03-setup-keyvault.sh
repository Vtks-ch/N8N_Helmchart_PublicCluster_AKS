#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === N8N Production Azure Key Vault Setup ===
# Creates and populates Azure Key Vault with N8N secrets
# Usage: ./setup-azure-keyvault.sh

RESOURCE_GROUP="${AZURE_RESOURCE_GROUP:-n8n-prod-rg}"
KEY_VAULT_NAME="${AZURE_KEYVAULT_NAME:-n8n-prod-vault}"
LOCATION="${AZURE_LOCATION:-eastus}"
NAMESPACE="n8n"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}=== N8N Azure Key Vault Setup ===${NC}"

# 1. Create Resource Group
echo -e "${YELLOW}[1/8] Creating Resource Group: ${RESOURCE_GROUP}${NC}"
az group create --name "${RESOURCE_GROUP}" --location "${LOCATION}" 2>/dev/null || echo "Resource group already exists"

# 2. Create Key Vault
echo -e "${YELLOW}[2/8] Creating Key Vault: ${KEY_VAULT_NAME}${NC}"
az keyvault create \
  --resource-group "${RESOURCE_GROUP}" \
  --name "${KEY_VAULT_NAME}" \
  --location "${LOCATION}" \
  --enable-purge-protection \
  --enable-soft-delete \
  --soft-delete-retention "90" 2>/dev/null || echo "Key Vault already exists"

# 3. Generate N8N Encryption Key
echo -e "${YELLOW}[3/8] Generating N8N Encryption Key${NC}"
N8N_ENCRYPTION_KEY=$(openssl rand -hex 32)
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "n8n-encryption-key" \
  --value "${N8N_ENCRYPTION_KEY}" > /dev/null
echo -e "${GREEN}✓ N8N Encryption Key stored${NC}"

# 4. PostgreSQL Credentials
echo -e "${YELLOW}[4/8] Setting PostgreSQL Credentials${NC}"
read -sp "Enter PostgreSQL Admin Password: " DB_PASSWORD
echo
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "postgres-admin-password" \
  --value "${DB_PASSWORD}" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "postgres-host" \
  --value "n8n-postgres.postgres.database.azure.com" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "postgres-username" \
  --value "azureadmin" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "postgres-database" \
  --value "n8n_prod" > /dev/null
echo -e "${GREEN}✓ PostgreSQL secrets stored${NC}"

# 5. Redis Credentials
echo -e "${YELLOW}[5/8] Setting Redis Credentials${NC}"
read -sp "Enter Redis Password: " REDIS_PASSWORD
echo
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "redis-password" \
  --value "${REDIS_PASSWORD}" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "redis-host" \
  --value "n8n-redis:6379" > /dev/null
echo -e "${GREEN}✓ Redis secrets stored${NC}"

# 6. Azure Storage Account Credentials
echo -e "${YELLOW}[6/8] Creating Azure Storage Account${NC}"
STORAGE_ACCOUNT="n8nprod$(date +%s | tail -c 5)"
az storage account create \
  --name "${STORAGE_ACCOUNT}" \
  --resource-group "${RESOURCE_GROUP}" \
  --location "${LOCATION}" \
  --sku "Standard_LRS" \
  --kind "StorageV2" 2>/dev/null || echo "Storage account already exists"

STORAGE_KEY=$(az storage account keys list \
  --account-name "${STORAGE_ACCOUNT}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query "[0].value" -o tsv)

az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "storage-account-name" \
  --value "${STORAGE_ACCOUNT}" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "storage-account-key" \
  --value "${STORAGE_KEY}" > /dev/null
echo -e "${GREEN}✓ Storage account secrets stored${NC}"

# 7. N8N Admin Credentials
echo -e "${YELLOW}[7/8] Setting N8N Admin Credentials${NC}"
read -p "Enter N8N Admin Email: " ADMIN_EMAIL
read -sp "Enter N8N Admin Password: " ADMIN_PASSWORD
echo
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "n8n-admin-email" \
  --value "${ADMIN_EMAIL}" > /dev/null
az keyvault secret set \
  --vault-name "${KEY_VAULT_NAME}" \
  --name "n8n-admin-password" \
  --value "${ADMIN_PASSWORD}" > /dev/null
echo -e "${GREEN}✓ N8N credentials stored${NC}"

# 8. Create Kubernetes Secret Provider Class
echo -e "${YELLOW}[8/8] Creating Kubernetes Secret Provider Class${NC}"
cat > /tmp/secret-provider.yaml << 'EOF'
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: azure-keyvault
  namespace: n8n
spec:
  provider: azure
  parameters:
    useVMManagedIdentity: "true"
    userAssignedIdentityID: ""
    keyvaultName: ${KEYVAULT_NAME}
    cloudName: "AzurePublicCloud"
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
    tenantId: ${TENANT_ID}
  secretObjects:
  - secretKey: n8n-encryption-key
    objectName: n8n-encryption-key
    data: true
  - secretKey: postgres-password
    objectName: postgres-admin-password
    data: true
  - secretKey: storage-key
    objectName: storage-account-key
    data: true
EOF

TENANT_ID=$(az account show --query tenantId -o tsv)
sed -i "s|\${KEYVAULT_NAME}|${KEY_VAULT_NAME}|g" /tmp/secret-provider.yaml
sed -i "s|\${TENANT_ID}|${TENANT_ID}|g" /tmp/secret-provider.yaml

echo -e "${GREEN}✓ Secret Provider Class generated${NC}"

# Summary
echo -e "\n${GREEN}=== Setup Complete ===${NC}"
echo -e "${GREEN}Key Vault Name: ${KEY_VAULT_NAME}${NC}"
echo -e "${GREEN}Storage Account: ${STORAGE_ACCOUNT}${NC}"
echo -e "${GREEN}All secrets stored in Azure Key Vault${NC}"
echo -e "${YELLOW}Next step: Apply secret-provider.yaml to your cluster${NC}"
