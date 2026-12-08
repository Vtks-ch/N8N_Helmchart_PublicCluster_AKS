#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../00-common.sh"


# === Setup Automated Backup Cron Jobs ===
# Creates Kubernetes CronJobs for automated backups
# Usage: bash scripts/03-operations/02-setup-automated-backups.sh

NAMESPACE="n8n"

echo "=== Setting up Automated Backups ==="

# 1. Create ConfigMap with backup scripts
echo "[1/3] Creating ConfigMap with backup scripts"
kubectl create configmap backup-scripts \
  --from-file=scripts/03-operations/03-backup-database.sh \
  --from-file=scripts/03-operations/04-restore-database.sh \
  -n "${NAMESPACE}" \
  --dry-run=client \
  -o yaml | kubectl apply -f -

# 2. Create CronJob for daily backup
echo "[2/3] Creating PostgreSQL daily backup CronJob"
cat << 'EOF' | kubectl apply -f -
apiVersion: batch/v1
kind: CronJob
metadata:
  name: n8n-postgres-backup
  namespace: n8n
spec:
  schedule: "0 2 * * *"  # 2 AM daily
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: n8n
          containers:
          - name: backup
            image: mcr.microsoft.com/azure-cli:latest
            command:
            - /bin/sh
            - -c
            - |
              apk add --no-cache postgresql15-client
              export DB_PASSWORD=$(cat /mnt/secrets/postgres-password)
              export STORAGE_ACCOUNT=$(cat /mnt/secrets/storage-account)
              export STORAGE_KEY=$(cat /mnt/secrets/storage-key)
              /scripts/03-backup-database.sh
            volumeMounts:
            - name: scripts
              mountPath: /scripts
              readOnly: true
            - name: secrets
              mountPath: /mnt/secrets
              readOnly: true
            resources:
              requests:
                memory: "512Mi"
                cpu: "500m"
              limits:
                memory: "1Gi"
                cpu: "1000m"
          volumes:
          - name: scripts
            configMap:
              name: backup-scripts
              defaultMode: 0755
          - name: secrets
            csi:
              driver: secrets-store.csi.k8s.io
              readOnly: true
              volumeAttributes:
                secretProviderClass: azure-keyvault
          restartPolicy: OnFailure
      backoffLimit: 3
EOF

# 3. Create CronJob for Helm config backup
echo "[3/3] Creating Helm config backup CronJob"
cat << 'EOF' | kubectl apply -f -
apiVersion: batch/v1
kind: CronJob
metadata:
  name: n8n-helm-backup
  namespace: n8n
spec:
  schedule: "0 3 * * *"  # 3 AM daily
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: n8n
          containers:
          - name: backup
            image: alpine/helm:latest
            command:
            - /bin/sh
            - -c
            - |
              helm repo add 8gears https://8gears.container-registry.com/helm
              helm repo update
              helm get values n8n -n n8n > /tmp/values-backup.yaml
              helm get manifest n8n -n n8n > /tmp/manifest-backup.yaml
              echo "Helm backup completed at $(date)"
            resources:
              requests:
                memory: "128Mi"
                cpu: "100m"
              limits:
                memory: "256Mi"
                cpu: "500m"
          restartPolicy: OnFailure
      backoffLimit: 2
EOF

echo "=== Automated Backups Configured ==="
echo "Schedule:"
echo "  - PostgreSQL: Daily at 2 AM UTC"
echo "  - Helm Config: Daily at 3 AM UTC"
echo ""
echo "Monitor with:"
echo "  kubectl get cronjobs -n n8n"
echo "  kubectl get jobs -n n8n"
