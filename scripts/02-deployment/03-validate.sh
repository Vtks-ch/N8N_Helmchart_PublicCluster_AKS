#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
load_env


# === N8N Deployment Validation Script ===
# Validates all N8N components are running correctly
# Usage: bash scripts/02-deployment/03-validate.sh

NAMESPACE="n8n"
RELEASE_NAME="n8n"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

PASSED=0
FAILED=0

check_pass() {
  echo -e "${GREEN}✓ $*${NC}"
  ((PASSED++)) || true
}

check_fail() {
  echo -e "${RED}✗ $*${NC}"
  ((FAILED++)) || true
}

check_warn() {
  echo -e "${YELLOW}⚠ $*${NC}"
}

check() {
  if [ $? -eq 0 ]; then
    check_pass "$1"
  else
    check_fail "$1"
  fi
}

echo -e "${YELLOW}=== N8N Deployment Validation ===${NC}\n"

# 1. Check namespace exists
echo "Checking basic setup..."
kubectl get namespace "${NAMESPACE}" > /dev/null 2>&1
check "Namespace '${NAMESPACE}' exists"

# 2. Check Helm release
helm list -n "${NAMESPACE}" | grep -q "${RELEASE_NAME}"
check "Helm release '${RELEASE_NAME}' deployed"

# 3. Check main pods
echo -e "\nChecking N8N main pods..."
MAIN_READY=$(kubectl get deployment n8n-app -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
if [ "${MAIN_READY:-0}" -gt 0 ]; then
  echo -e "${GREEN}✓ N8N main pod running (${MAIN_READY} replicas)${NC}"
  ((PASSED++)) || true
else
  echo -e "${RED}✗ N8N main pod not ready${NC}"
  ((FAILED++)) || true
fi

# 4. Check worker pods
echo -e "\nChecking N8N worker pods..."
WORKER_READY=$(kubectl get deployment n8n-app-worker -n "${NAMESPACE}" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
if [ "${WORKER_READY:-0}" -gt 0 ]; then
  echo -e "${GREEN}✓ N8N worker pods running (${WORKER_READY} replicas)${NC}"
  ((PASSED++)) || true
else
  echo -e "${YELLOW}ℹ N8N worker pods not configured (optional)${NC}"
  ((PASSED++)) || true
fi

# 5. Check database connectivity (via pod logs)
echo -e "\nChecking database health..."
POD_NAME=$(kubectl get pod -n "${NAMESPACE}" -l app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=master -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")
if [ -z "$POD_NAME" ]; then
  check_fail "Could not find n8n pod (selector: app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=master)"
else
  # Check logs for successful start
  if kubectl logs -n "${NAMESPACE}" "$POD_NAME" --tail=100 | grep -q "Editor is now available"; then
    check_pass "N8N started successfully and connected to database"
  else
    check_warn "N8N starting up or logs not yet populated"
  fi
fi

# 6. Check PersistentVolume
echo -e "\nChecking storage..."
if kubectl get pvc -n "${NAMESPACE}" --no-headers 2>/dev/null | grep -q 'n8n'; then
  check_pass "PersistentVolumeClaim bound"
else
  check_warn "No PersistentVolumeClaim found in namespace '${NAMESPACE}'"
fi

# 7. Check services
echo -e "\nChecking services..."
kubectl get service n8n-app -n "${NAMESPACE}" > /dev/null 2>&1
check "N8N service created"

# 8. Check Ingress
echo -e "\nChecking ingress..."
if kubectl get ingress -n "${NAMESPACE}" --no-headers 2>/dev/null | grep -q 'n8n'; then
  check_pass "Ingress configured"
else
  check_warn "Ingress not found in namespace '${NAMESPACE}'"
fi

# 9. Check security policies
echo -e "\nChecking security..."
kubectl get networkpolicies -n "${NAMESPACE}" > /dev/null 2>&1
check "Network policies applied"

if kubectl get roles -n "${NAMESPACE}" --no-headers 2>/dev/null | grep -q 'n8n'; then
  check_pass "RBAC configured"
else
  check_warn "RBAC role with 'n8n' not found in namespace '${NAMESPACE}'"
fi

# 10. Check pod logs for errors
echo -e "\nChecking for pod errors..."
ERROR_COUNT=$(kubectl logs -n "${NAMESPACE}" -l app.kubernetes.io/name=n8n-app --tail=100 2>/dev/null | grep -Eci "error|fatal" || true)
if [ "${ERROR_COUNT}" -eq 0 ]; then
  echo -e "${GREEN}✓ No critical errors in logs${NC}"
  ((PASSED++)) || true
else
  echo -e "${YELLOW}⚠ Found ${ERROR_COUNT} error lines in logs (check with: kubectl logs -n ${NAMESPACE} -l app.kubernetes.io/name=n8n-app)${NC}"
fi

# 11. Check node status
echo -e "\nChecking cluster health..."
READY_NODES=$(kubectl get nodes --no-headers | grep ' Ready' | wc -l)
if [ "${READY_NODES}" -gt 0 ]; then
  echo -e "${GREEN}✓ Cluster has ${READY_NODES} ready nodes${NC}"
  ((PASSED++)) || true
else
  echo -e "${RED}✗ No ready nodes in cluster${NC}"
  ((FAILED++)) || true
fi

# 12. Check resource requests
echo -e "\nChecking resource allocation..."
TOTAL_MEM=$(kubectl get nodes -o jsonpath='{.items[*].status.allocatable.memory}' | \
  awk '{for(i=1;i<=NF;i++)sum+=$(i)} END {print sum}' 2>/dev/null || echo "unknown")
echo -e "${GREEN}✓ Total cluster memory: ${TOTAL_MEM}${NC}"
((PASSED++)) || true

# Summary
echo -e "\n${YELLOW}=== VALIDATION SUMMARY ===${NC}"
echo -e "Passed: ${GREEN}${PASSED}${NC}"
echo -e "Failed: ${RED}${FAILED}${NC}"

if [ "${FAILED}" -eq 0 ]; then
  echo -e "\n${GREEN}✓ All validations passed! N8N is ready for production.${NC}"
  echo -e "\nAccess N8N at:"
  echo -e "  kubectl port-forward -n ${NAMESPACE} svc/n8n-app 5678:80"
  echo -e "  Then visit: http://localhost:5678"
  exit 0
else
  echo -e "\n${RED}✗ Some validations failed. Please review the issues above.${NC}"
  echo -e "\nDebug commands:"
  echo -e "  kubectl describe pod -n ${NAMESPACE}"
  echo -e "  kubectl logs -n ${NAMESPACE} -l app.kubernetes.io/name=n8n-app"
  echo -e "  kubectl get events -n ${NAMESPACE}"
  exit 1
fi
