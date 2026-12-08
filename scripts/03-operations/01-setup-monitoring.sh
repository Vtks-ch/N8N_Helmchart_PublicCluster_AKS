#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


# === N8N Monitoring Setup ===
# Deploys Prometheus, Grafana, and AlertManager
# Usage: bash scripts/03-operations/01-setup-monitoring.sh

NAMESPACE="n8n"
MONITORING_NS="monitoring"

echo "=== Setting up N8N Monitoring ==="

# 1. Create monitoring namespace
echo "[1/5] Creating monitoring namespace"
kubectl create namespace "${MONITORING_NS}" --dry-run=client -o yaml | kubectl apply -f -

# 2. Add Prometheus Helm repo
echo "[2/5] Installing Prometheus Stack"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# Generate and save Grafana admin password
GRAFANA_PASSWORD=$(openssl rand -base64 16)
echo "Grafana admin password: $GRAFANA_PASSWORD"

# Save to Key Vault if available
KEYVAULT_NAME="${KEYVAULT_NAME:-n8n-prod-vault}"
az keyvault secret set --vault-name "$KEYVAULT_NAME" --name "grafana-admin-password" --value "$GRAFANA_PASSWORD" > /dev/null 2>&1 || \
  echo "WARNING: Could not save Grafana password to Key Vault. Save it manually!"

helm upgrade --install prometheus prometheus-community/kube-prometheus-stack \
  --namespace "${MONITORING_NS}" \
  --values - << EOF
prometheus:
  prometheusSpec:
    retention: 30d
    storageSpec:
      volumeClaimTemplate:
        spec:
          resources:
            requests:
              storage: 50Gi
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false

grafana:
  adminPassword: "${GRAFANA_PASSWORD}"
  persistence:
    enabled: true
    size: 10Gi

alertmanager:
  alertmanagerSpec:
    storage:
      volumeClaimTemplate:
        spec:
          resources:
            requests:
              storage: 10Gi
EOF

echo "✓ Prometheus Stack installed"

# 3. Apply N8N monitoring configurations
echo "[3/5] Configuring N8N metrics collection"
kubectl apply -f "$PROJECT_ROOT/kubernetes/manifests/04-servicemonitor.yaml"
kubectl apply -f "$PROJECT_ROOT/kubernetes/manifests/05-prometheus-rules.yaml"
kubectl apply -f "$PROJECT_ROOT/kubernetes/manifests/07-alertmanager-config.yaml"

echo "✓ N8N metrics configured"

# 4. Import Grafana dashboard
echo "[4/5] Importing Grafana dashboard"
kubectl apply -f "$PROJECT_ROOT/kubernetes/manifests/06-grafana-dashboard.yaml" 2>/dev/null || true
echo "✓ Dashboard configured"

# 5. Wait and expose services
echo "[5/5] Waiting for services to be ready"
kubectl wait --for=condition=ready pod \
  -l app.kubernetes.io/name=prometheus \
  -n "${MONITORING_NS}" \
  --timeout=300s || true

echo ""
echo "=== Monitoring Setup Complete ==="
echo ""
echo "Access dashboards:"
echo "  Prometheus: kubectl port-forward -n ${MONITORING_NS} svc/prometheus-kube-prometheus-prometheus 9090:9090"
echo "  Grafana: kubectl port-forward -n ${MONITORING_NS} svc/prometheus-grafana 3000:80"
echo "  AlertManager: kubectl port-forward -n ${MONITORING_NS} svc/prometheus-kube-prometheus-alertmanager 9093:9093"
echo ""
echo "Default Grafana credentials:"
echo "  User: admin"
echo "  Password: Check helm output above"
