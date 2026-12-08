#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === Helm Configuration Backup ===
# Backs up Helm release values and current state
# Usage: bash scripts/03-operations/05-backup-helm-values.sh

RELEASE_NAME="${RELEASE_NAME:-n8n}"
NAMESPACE="${NAMESPACE:-n8n}"
BACKUP_DIR="./helm-backups/$(date +%Y%m%d_%H%M%S)"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

mkdir -p "${BACKUP_DIR}"

echo -e "${YELLOW}=== Helm Configuration Backup ===${NC}"

# 1. Get helm values
echo -e "${YELLOW}[1/4] Backing up Helm values${NC}"
helm get values "${RELEASE_NAME}" -n "${NAMESPACE}" > "${BACKUP_DIR}/values.yaml"
echo -e "${GREEN}✓ Values saved${NC}"

# 2. Get helm manifest
echo -e "${YELLOW}[2/4] Backing up Helm manifest${NC}"
helm get manifest "${RELEASE_NAME}" -n "${NAMESPACE}" > "${BACKUP_DIR}/manifest.yaml"
echo -e "${GREEN}✓ Manifest saved${NC}"

# 3. Get helm hooks
echo -e "${YELLOW}[3/4] Backing up Helm hooks${NC}"
helm get hooks "${RELEASE_NAME}" -n "${NAMESPACE}" > "${BACKUP_DIR}/hooks.yaml" || true
echo -e "${GREEN}✓ Hooks saved${NC}"

# 4. Get current ConfigMaps and Secrets metadata
echo -e "${YELLOW}[4/4] Backing up ConfigMaps and Secrets${NC}"
kubectl get configmap -n "${NAMESPACE}" -o yaml > "${BACKUP_DIR}/configmaps.yaml" || true
kubectl get secret -n "${NAMESPACE}" -o yaml > "${BACKUP_DIR}/secrets-metadata.yaml" || true
echo -e "${GREEN}✓ Metadata saved${NC}"

# Create summary
cat > "${BACKUP_DIR}/README.md" << EOF
# Helm Backup - $(date)

## Contents
- values.yaml: Current Helm values
- manifest.yaml: Full manifest
- hooks.yaml: Helm hooks
- configmaps.yaml: Kubernetes ConfigMaps
- secrets-metadata.yaml: Kubernetes Secrets metadata

## Restore
\`\`\`bash
helm upgrade ${RELEASE_NAME} ./n8n-helm-chart \
  -f ${BACKUP_DIR}/values.yaml \
  -n ${NAMESPACE}
\`\`\`

Release: ${RELEASE_NAME}
Namespace: ${NAMESPACE}
Timestamp: $(date)
EOF

echo -e "${GREEN}=== Backup Complete ===${NC}"
echo -e "${GREEN}Location: ${BACKUP_DIR}${NC}"
echo "Restore: helm upgrade ${RELEASE_NAME} ./n8n-helm-chart -f ${BACKUP_DIR}/values.yaml"
