#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === PostgreSQL Restore Script ===
# Restores database from backup file
# Usage: bash scripts/03-operations/04-restore-database.sh <backup-file>

if [ $# -eq 0 ]; then
  echo "Usage: $0 <backup-file-path>"
  echo "Example: $0 n8n_prod_20260216_120000.sql.gz"
  exit 1
fi

BACKUP_FILE="$1"
DB_HOST="${DB_HOST:-n8n-postgres.postgres.database.azure.com}"
DB_USER="${DB_USER:-azureadmin}"
DB_NAME="${DB_NAME:-n8n_prod}"

# Colors
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

if [ ! -f "${BACKUP_FILE}" ]; then
  echo -e "${RED}✗ Backup file not found: ${BACKUP_FILE}${NC}"
  exit 1
fi

echo -e "${YELLOW}=== PostgreSQL Restore Started ===${NC}"
echo "Backup File: ${BACKUP_FILE}"
echo "Database: ${DB_NAME}"
echo "Host: ${DB_HOST}"

# Confirmation
read -p "Are you sure? This will overwrite the database (yes/no): " CONFIRM
if [ "${CONFIRM}" != "yes" ]; then
  echo "Restore cancelled"
  exit 0
fi

echo -e "${YELLOW}[1/3] Dropping existing database${NC}"
PGPASSWORD="${DB_PASSWORD}" psql \
  -h "${DB_HOST}" \
  -U "${DB_USER}" \
  -tc "DROP DATABASE IF EXISTS ${DB_NAME};" || true

echo -e "${YELLOW}[2/3] Creating new database${NC}"
PGPASSWORD="${DB_PASSWORD}" psql \
  -h "${DB_HOST}" \
  -U "${DB_USER}" \
  -tc "CREATE DATABASE ${DB_NAME};"

echo -e "${YELLOW}[3/3] Restoring backup${NC}"
if [[ "${BACKUP_FILE}" == *.gz ]]; then
  gunzip -c "${BACKUP_FILE}" | PGPASSWORD="${DB_PASSWORD}" psql \
    -h "${DB_HOST}" \
    -U "${DB_USER}" \
    -d "${DB_NAME}"
else
  PGPASSWORD="${DB_PASSWORD}" psql \
    -h "${DB_HOST}" \
    -U "${DB_USER}" \
    -d "${DB_NAME}" \
    -f "${BACKUP_FILE}"
fi

echo -e "${GREEN}=== Restore Completed Successfully ===${NC}"
echo "Database is ready. Verify with: kubectl exec -it n8n-0 -- n8n start"
