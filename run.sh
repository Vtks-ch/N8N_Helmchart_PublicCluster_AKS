#!/bin/bash
set -e

# Simple entrypoint to avoid folder/script confusion.
# Usage:
#   bash run.sh verify|configure|deploy|validate|all|quick|sync
#   bash run.sh 1|2|3|4|5

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

verify() {
  bash "$ROOT_DIR/scripts/01-prerequisites/01-verify-prerequisites.sh"
}

configure() {
  bash "$ROOT_DIR/scripts/01-prerequisites/02-configure-prerequisites.sh" --yes
}

deploy() {
  bash "$ROOT_DIR/scripts/02-deployment/01-deploy.sh" deploy
}

validate() {
  bash "$ROOT_DIR/scripts/02-deployment/03-validate.sh"
}

sync_ip() {
  bash "$ROOT_DIR/scripts/03-operations/sync-ip.sh"
}

all_flow() {
  if ! verify; then
    echo "[WARN] Verification reported issues; continuing to configure/deploy flow..."
  fi
  configure
  deploy
  validate
}

quick() {
  bash "$ROOT_DIR/scripts/02-deployment/02-quick-start.sh"
}

usage() {
  echo "Simple flow (recommended):"
  echo "  bash run.sh 1          # Verify"
  echo "  bash run.sh 2          # Configure"
  echo "  bash run.sh 3          # Deploy"
  echo "  bash run.sh 4          # Validate"
  echo "  bash run.sh 5          # Sync IP (Useful if IP changes)"
  echo ""
  echo "Named commands:"
  echo "  bash run.sh verify"
  echo "  bash run.sh configure"
  echo "  bash run.sh deploy"
  echo "  bash run.sh validate"
  echo "  bash run.sh sync"
  echo "  bash run.sh all"
  echo "  bash run.sh quick"
}

case "${1:-}" in
  1|verify) verify ;;
  2|configure) configure ;;
  3|deploy) deploy ;;
  4|validate) validate ;;
  5|sync|sync-ip) sync_ip ;;
  all) all_flow ;;
  quick) quick ;;
  *) usage ;;
esac
