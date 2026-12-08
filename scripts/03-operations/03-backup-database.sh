#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === PostgreSQL Automated Backup Script ===
# Creates full backup of PostgreSQL database to Azure Storage
# Usage: bash scripts/03-operations/03-backup-database.sh [frequency]

DB_HOST="${DB_HOST:-n8n-postgres.postgres.database.azure.com}"
DB_USER="${DB_USER:-azureadmin}"
DB_NAME="${DB_NAME:-n8n_prod}"
BACKUP_CONTAINER="${BACKUP_CONTAINER:-n8n-backups}"
STORAGE_ACCOUNT="${STORAGE_ACCOUNT:-}"
STORAGE_KEY="${STORAGE_KEY:-}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
BACKUP_DIR="/tmp/n8n-backups"

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

mkdir -p "${BACKUP_DIR}"

echo -e "${YELLOW}=== PostgreSQL Backup Started ===${NC}"
echo "Database: ${DB_NAME}"
echo "Host: ${DB_HOST}"

# 1. Create backup
BACKUP_FILE="${BACKUP_DIR}/${DB_NAME}_$(date +%Y%m%d_%H%M%S).sql.gz"
echo -e "${YELLOW}[1/4] Creating database backup: ${BACKUP_FILE}${NC}"

PGPASSWORD="${DB_PASSWORD}" pg_dump \
  -h "${DB_HOST}" \
  -U "${DB_USER}" \
  -d "${DB_NAME}" \
  --no-owner \
  --no-privileges \
  --verbose \
  2>&1 | gzip > "${BACKUP_FILE}"

if [ -f "${BACKUP_FILE}" ]; then
  SIZE=$(du -h "${BACKUP_FILE}" | cut -f1)
  echo -e "${GREEN}✓ Backup created: ${SIZE}${NC}"
else
  echo -e "${RED}✗ Backup failed${NC}"
  exit 1
fi

# 2. Upload to Azure Storage
echo -e "${YELLOW}[2/4] Uploading to Azure Storage${NC}"
az storage blob upload \
  --account-name "${STORAGE_ACCOUNT}" \
  --account-key "${STORAGE_KEY}" \
  --container-name "${BACKUP_CONTAINER}" \
  --name "$(basename ${BACKUP_FILE})" \
  --file "${BACKUP_FILE}" \
  --no-progress

echo -e "${GREEN}✓ Uploaded to Azure Storage${NC}"

# 3. Verify upload
echo -e "${YELLOW}[3/4] Verifying backup integrity${NC}"
if gzip -t "${BACKUP_FILE}"; then
  echo -e "${GREEN}✓ Backup integrity verified${NC}"
else
  echo -e "${RED}✗ Backup corrupted${NC}"
  exit 1
fi

# 4. Cleanup old backups
echo -e "${YELLOW}[4/4] Cleaning up old backups (retention: ${RETENTION_DAYS} days)${NC}"
CUTOFF_DATE=$(date -d "${RETENTION_DAYS} days ago" +%Y-%m-%d)
# List and delete blobs older than retention period
CUTOFF=$(date -u -d "${RETENTION_DAYS} days ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || \
         date -u -v-${RETENTION_DAYS}d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)

az storage blob list \
  --account-name "${STORAGE_ACCOUNT}" \
  --account-key "${STORAGE_KEY}" \
  --container-name "${BACKUP_CONTAINER}" \
  --query "[?properties.lastModified<'${CUTOFF}'].name" -o tsv | \
while read -r blob; do
  echo "Deleting old backup: $blob"
  az storage blob delete \
    --account-name "${STORAGE_ACCOUNT}" \
    --account-key "${STORAGE_KEY}" \
    --container-name "${BACKUP_CONTAINER}" \
    --name "$blob" || true
done

echo -e "${GREEN}✓ Old backups cleaned${NC}"

# Remove local backup
rm -f "${BACKUP_FILE}"

echo -e "${GREEN}=== Backup Completed Successfully ===${NC}"
echo "Next restore with: bash scripts/03-operations/04-restore-database.sh <backup-file>"
