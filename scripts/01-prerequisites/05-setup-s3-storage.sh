#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"

set -euo pipefail

# ============================================================================
# N8N Production — S3 Binary Data Storage Setup
# ============================================================================
# Creates an AWS S3 bucket for N8N binary data (file attachments, images).
# All other infrastructure (AKS, PostgreSQL, Redis, Key Vault) remains Azure.
#
# Prerequisites: AWS CLI installed and authenticated (aws configure)
# Usage: bash scripts/01-prerequisites/05-setup-s3-storage.sh
# ============================================================================

# --- Colors ---
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;36m'; NC='\033[0m'
log_info()    { echo -e "${BLUE}ℹ${NC} $1"; }
log_success() { echo -e "${GREEN}✓${NC} $1"; }
log_warn()    { echo -e "${YELLOW}⚠${NC} $1"; }
log_error()   { echo -e "${RED}✗${NC} $1"; }

# --- Trap for cleanup on error ---
cleanup() {
  local exit_code=$?
  if [ $exit_code -ne 0 ]; then
    log_error "Script failed with exit code $exit_code"
    log_error "Check the output above for details."
  fi
}
trap cleanup EXIT

# --- Load config ---
if [ -f .env ]; then
  set -a; source .env; set +a
  log_info "Loaded configuration from .env"
fi

S3_BUCKET_NAME="${S3_BUCKET_NAME:-n8n-binary-data-prod}"
S3_BUCKET_REGION="${S3_BUCKET_REGION:-us-east-1}"
KEYVAULT_NAME="${KEY_VAULT_NAME:-n8n-prod-vault}"

# --- Pre-checks ---
log_info "Starting S3 binary data storage setup..."

if ! command -v aws &> /dev/null; then
  log_error "AWS CLI not found. Install: https://aws.amazon.com/cli/"
  exit 1
fi

if ! aws sts get-caller-identity &> /dev/null; then
  log_error "Not authenticated with AWS. Run: aws configure"
  exit 1
fi
log_success "AWS CLI authenticated"

# --- Create S3 bucket ---
log_info "Creating S3 bucket: $S3_BUCKET_NAME in $S3_BUCKET_REGION"

if aws s3api head-bucket --bucket "$S3_BUCKET_NAME" 2>/dev/null; then
  log_warn "Bucket already exists"
else
  if [ "$S3_BUCKET_REGION" = "us-east-1" ]; then
    aws s3api create-bucket --bucket "$S3_BUCKET_NAME" --region "$S3_BUCKET_REGION"
  else
    aws s3api create-bucket --bucket "$S3_BUCKET_NAME" --region "$S3_BUCKET_REGION" \
      --create-bucket-configuration LocationConstraint="$S3_BUCKET_REGION"
  fi
  log_success "S3 bucket created"
fi

# --- Enable versioning ---
log_info "Enabling bucket versioning..."
aws s3api put-bucket-versioning --bucket "$S3_BUCKET_NAME" \
  --versioning-configuration Status=Enabled
log_success "Versioning enabled"

# --- Enable encryption ---
log_info "Enabling AES-256 encryption..."
aws s3api put-bucket-encryption --bucket "$S3_BUCKET_NAME" \
  --server-side-encryption-configuration '{
    "Rules": [{"ApplyServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]
  }'
log_success "Encryption enabled"

# --- Block public access ---
log_info "Blocking public access..."
aws s3api put-public-access-block --bucket "$S3_BUCKET_NAME" \
  --public-access-block-configuration \
  "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
log_success "Public access blocked"

# --- Store credentials in Azure Key Vault ---
log_info "Storing S3 credentials in Azure Key Vault: $KEYVAULT_NAME"

AWS_ACCESS_KEY_ID=$(aws configure get aws_access_key_id)
AWS_SECRET_ACCESS_KEY=$(aws configure get aws_secret_access_key)

if command -v az &> /dev/null; then
  az keyvault secret set --vault-name "$KEYVAULT_NAME" --name "s3-access-key" \
    --value "$AWS_ACCESS_KEY_ID" > /dev/null 2>&1 && \
    log_success "S3 access key stored in Key Vault" || \
    log_warn "Could not store S3 access key in Key Vault — store manually"

  az keyvault secret set --vault-name "$KEYVAULT_NAME" --name "s3-secret-key" \
    --value "$AWS_SECRET_ACCESS_KEY" > /dev/null 2>&1 && \
    log_success "S3 secret key stored in Key Vault" || \
    log_warn "Could not store S3 secret key in Key Vault — store manually"
else
  log_warn "Azure CLI not found — store S3 credentials in Key Vault manually:"
  log_warn "  az keyvault secret set --vault-name $KEYVAULT_NAME --name s3-access-key --value <key>"
  log_warn "  az keyvault secret set --vault-name $KEYVAULT_NAME --name s3-secret-key --value <secret>"
fi

# --- Summary ---
echo ""
log_success "S3 Binary Data Storage setup complete!"
echo ""
echo "  Bucket:     $S3_BUCKET_NAME"
echo "  Region:     $S3_BUCKET_REGION"
echo "  Encryption: AES-256"
echo "  Versioning: Enabled"
echo "  Public:     Blocked"
echo ""
echo "Next steps:"
echo "  1. Verify Key Vault secrets: az keyvault secret list --vault-name $KEYVAULT_NAME"
echo "  2. Deploy N8N: bash scripts/02-deployment/01-deploy.sh deploy"
