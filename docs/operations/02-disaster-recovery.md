# N8N Disaster Recovery Runbook

## Document Purpose

This runbook provides step-by-step procedures for recovering N8N from various failure scenarios in a production Kubernetes environment.

**RTO (Recovery Time Objective):** 30-60 minutes  
**RPO (Recovery Point Objective):** 5 minutes (Azure PostgreSQL PITR) / 24 hours (manual pg_dump)  
**Last Test Date:** TBD  
**Next Test Date:** TBD

---

## 📊 Backup Strategy Overview

| Component           | Backup Method            | Frequency        | Retention | Storage       |
| ------------------- | ------------------------ | ---------------- | --------- | ------------- |
| PostgreSQL Database | pg_dump → gzip           | Daily @ 2 AM UTC | 30 days   | Azure Storage |
| Helm Configuration  | helm get values/manifest | Daily @ 3 AM UTC | 30 days   | Azure Storage |
| N8N Workflows       | PostgreSQL backup        | Daily            | 30 days   | Azure Storage |
| Application Secrets | Azure Key Vault          | N/A (managed)    | N/A       | Key Vault     |
| ConfigMaps/Secrets  | kubectl export           | Daily @ 3 AM UTC | 30 days   | Azure Storage |

---

## 🔴 CRITICAL: Database Backup & Restore

### Database Backup (Full)

**Routine Backup - Automated**

```bash
# Backup is executed automatically via CronJob
# Manual backup if needed:
bash scripts/03-operations/03-backup-database.sh

# Expected output:
# GREEN: Database backup created successfully
# Location: /backup/n8n_db_$(date +%Y%m%d_%H%M%S).sql.gz
```

**Verify Backup Integrity**

```bash
# Check backup file exists
ls -lh /backup/n8n_db_*.sql.gz

# Verify gzip integrity
gzip -t /backup/n8n_db_$(date +%Y%m%d_%H%M%S).sql.gz && echo "✓ Backup valid" || echo "✗ Backup corrupted"

# List backup contents (without extracting)
gzip -cd /backup/n8n_db_*.sql.gz | head -20
```

### Database Restore (Point-in-Time)

**Scenario 1: Full Database Corruption (Data Loss)**

```bash
# Step 1: Get list of available backups
az storage blob list --container-name n8n-backups --account-name <storage-account>

# Step 2: Download specific backup
BACKUP_FILE="n8n_db_20250101_020000.sql.gz"
az storage blob download \
  --container-name n8n-backups \
  --name "$BACKUP_FILE" \
  --account-name "<storage-account>" \
  --file "./$BACKUP_FILE"

# Step 3: Restore from backup (DESTRUCTIVE)
bash scripts/03-operations/04-restore-database.sh

# You will be prompted:
# > Enter backup file path: /path/to/n8n_db_20250101_020000.sql.gz
# > Target database (default: n8n_production): n8n_production
# > WARNING: This will DROP the existing database!
# > Continue? (yes/no): yes

# Step 4: Verify restore success
kubectl exec -it <n8n-pod> -- \
  psql -h <db-host> -U <db-user> -d n8n_production -c "SELECT COUNT(*) FROM workflows;"
```

**Scenario 2: Accidental Data Deletion**

```bash
# If workflows/credentials accidentally deleted:

# Step 1: Check backup available
gzip -cd n8n_db_20250101_020000.sql.gz | grep "INSERT INTO workflows"

# Step 2: Restore to separate database for validation
PGPASSWORD=<db-password> psql -h <db-host> -U <db-user> -d postgres \
  -c "CREATE DATABASE n8n_restore_check;"

gunzip -c n8n_db_20250101_020000.sql.gz | \
  PGPASSWORD=<db-password> psql -h <db-host> -U <db-user> -d n8n_restore_check

# Step 3: Verify data exists in restore database
PGPASSWORD=<db-password> psql -h <db-host> -U <db-user> -d n8n_restore_check \
  -c "SELECT count(*), max(updated_at) FROM workflows;"

# Step 4: If data is valid in restore DB, swap databases
# Option A: Use application timestamp-based recovery (if supported)
# Option B: Full restore only if absolutely necessary
```

**Scenario 3: Ransomware/Encryption Attack**

```bash
# Immediate actions:
# 1. ISOLATE: Apply network policy to block access
kubectl apply -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: isolate-n8n
  namespace: n8n
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: n8n-app
  policyTypes:
  - Ingress
  ingress: []
EOF

# 2. VERIFY: Check if backup is still accessible in storage
az storage blob exists --container-name n8n-backups --name "n8n_db_*.sql.gz"

# 3. DELETE: Corrupted deployment
helm uninstall n8n -n n8n

# 4. RESTORE: Fresh deployment with clean backup
# Follow "Restore Full Deployment" section below

# 5. ANALYZE: Check logs for breach indicators
kubectl logs deployment/n8n-app -n n8n --tail=1000 | grep -i "unauthorized\|error\|failed"
```

---

## 🟠 Helm & Configuration Recovery

### Helm Values Backup

**Routine Backup - Automated**

```bash
# Backup is automated via CronJob
# Manual backup if needed:
bash scripts/03-operations/05-backup-helm-values.sh

# Contents backed up:
# - Helm release values
# - Helm manifest
# - Helm hooks
# - ConfigMaps
# - Secret metadata (not secrets content)
```

### Helm Values Restore

**Scenario: Incorrect Helm Values Deployment**

```bash
# Step 1: Get previous Helm release history
helm history n8n -n n8n

# Expected output:
# REVISION  UPDATED                 STATUS              CHART         APP VERSION
# 1         Thu Jan 1 00:00:00 2025 superseded          n8n-1.0.0     2.8.2
# 2         Thu Jan 2 00:00:00 2025 deployed            n8n-1.0.0     2.8.2

# Step 2: Rollback to previous working revision
helm rollback n8n 1 -n n8n

# Step 3: Verify rollback
kubectl get deployment -n n8n -o wide
helm list -n n8n

# Step 4: Restore values from backup if needed
BACKUP_DIR="/backup/helm/n8n_20250101_020000"
cp "$BACKUP_DIR/values.yaml" helm-values/production-values-secure.yaml.backup

# Step 5: Apply corrected values
helm dependency build charts/n8n
helm upgrade n8n charts/n8n -n n8n \
  -f helm-values/production-values-secure.yaml \
  --wait
```

---

## 🟡 Application Recovery Scenarios

### Scenario 1: Pod Crash Loop

**Symptoms:**

- Pods status: CrashLoopBackOff
- `kubectl logs <pod>` shows startup errors

**Recovery Steps:**

```bash
# Step 1: Check pod logs
kubectl logs deployment/n8n-app -n n8n --tail=100

# Step 2: Check events
kubectl describe pod <pod-name> -n n8n

# Step 3: If app error (not infrastructure):
# Option A: Rollback previous Helm release
helm rollback n8n -n n8n

# Option B: Check environment variables
kubectl exec <pod> -n n8n -- env | grep -i "n8n_\|db_\|redis_" | head -20

# Option C: Restart deployment
kubectl rollout restart deployment/n8n-app -n n8n --namespace=n8n

# Step 4: Monitor recovery
kubectl get pods -n n8n -w
```

### Scenario 2: Memory Leak / OOM Kill

**Symptoms:**

- Pod terminated with code 137 (OOM)
- Memory usage continuously climbing in Prometheus

**Recovery Steps:**

```bash
# Step 1: Identify memory usage
kubectl top pod <pod> -n n8n

# Step 2: Increase memory limits
kubectl set resources deployment n8n-app \
  --limits=memory=4Gi \
  --requests=memory=1Gi \
  -n n8n

# Step 3: Monitor memory trend
kubectl top pod -n n8n --containers

# Step 4: If issue persists, restart deployment
kubectl delete pod -l app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=master -n n8n

# Step 5: Investigate root cause
kubectl logs deployment/n8n-app -n n8n --since=30m | grep -i "memory\|heap\|gc"
```

### Scenario 3: Worker Queue Backup

**Symptoms:**

- Execution queue growing
- Workers not processing jobs
- Redis memory usage high

**Recovery Steps:**

```bash
# Step 1: Check Redis queue status
kubectl exec <redis-pod> -n n8n -- redis-cli INFO

# Step 2: Check worker logs
kubectl logs deployment/n8n-app-worker -n n8n --tail=100

# Step 3: Verify Redis connectivity
kubectl exec <n8n-pod> -n n8n -- curl -s redis:6379

# Step 4: Scale up workers temporarily
kubectl scale deployment n8n-app-worker --replicas=5 -n n8n

# Step 5: Monitor queue drain
kubectl exec <redis-pod> -n n8n -- redis-cli DBSIZE

# Step 6: Once queue clears, scale back
kubectl scale deployment n8n-app-worker --replicas=3 -n n8n
```

---

## 🟢 Full Deployment Recovery

### Complete N8N Redeployment from Backups

**When to use:** Total cluster corruption, security breach, or major version migration

```bash
# Step 1: Backup current state (if accessible)
bash scripts/03-operations/03-backup-database.sh
bash scripts/03-operations/05-backup-helm-values.sh

# Step 2: Delete existing deployment
helm uninstall n8n -n n8n || true
kubectl delete namespace n8n
kubectl create namespace n8n

# Step 3: Recreate secrets in new namespace
# (Secrets are in Azure Key Vault, not backed up)
kubectl create secret generic keyvault-n8n-secrets \
  --from-literal=DB_POSTGRESDB_HOST=<host> \
  --from-literal=DB_POSTGRESDB_PASSWORD=<pwd> \
  --from-literal=REDIS_PASSWORD=<pwd> \
  -n n8n

# Step 4: Apply security policies
kubectl apply -f kubernetes/policies/01-kyverno-policies.yaml
kubectl apply -f kubernetes/policies/02-network-deny-all.yaml
kubectl apply -f kubernetes/policies/03-network-main-pod.yaml
kubectl apply -f kubernetes/policies/04-network-worker-pod.yaml
kubectl apply -f kubernetes/manifests/02-rbac.yaml
kubectl apply -f kubernetes/manifests/01-keyvault-secret-provider.yaml

# Step 5: Fresh Helm deployment
helm dependency build charts/n8n
helm install n8n charts/n8n -n n8n \
  -f helm-values/production-values-secure.yaml \
  --wait \
  --timeout 10m

# Step 6: Restore database from backup
bash scripts/03-operations/04-restore-database.sh

# Step 7: Deploy monitoring
kubectl apply -f kubernetes/manifests/05-prometheus-rules.yaml
kubectl apply -f kubernetes/manifests/04-servicemonitor.yaml

# Step 8: Final validation
bash scripts/02-deployment/03-validate.sh
```

---

## 📋 Post-Recovery Checklist

After any recovery operation:

- [ ] Run `03-validate.sh` and confirm all checks pass
- [ ] Verify N8N UI is accessible and responsive
- [ ] Check top 10 workflows execute successfully
- [ ] Verify external integrations are functional
- [ ] Confirm backups resumed on schedule
- [ ] Check AlertManager has no active alerts
- [ ] Document incident in INCIDENT_LOG.txt
- [ ] Schedule blameless post-mortem if needed
- [ ] Update runbook with lessons learned

---

## 🆘 Emergency Contacts & Escalation

| Role                    | Name | Contact | Response Time |
| ----------------------- | ---- | ------- | ------------- |
| On-Call Engineer        | TBD  | TBD     | 15 min        |
| Database Administrator  | TBD  | TBD     | 30 min        |
| Platform Lead           | TBD  | TBD     | 1 hour        |
| Director of Engineering | TBD  | TBD     | 2 hours       |

---

## 📅 Recovery Testing Schedule

- **Monthly:** Database backup integrity test
- **Quarterly:** Full deployment recovery dry-run
- **Semi-Annually:** Multi-region failover test
- **Annually:** Disaster recovery training exercise

---

**Document Version:** 1.0  
**Last Updated:** $(date)  
**Next Review:** Quarterly  
**Owner:** Platform Engineering Team
