# N8N Production Deployment - Pre-Flight Checklist

## 📋 Pre-Deployment Verification (RUN BEFORE DEPLOY)

### 1. Environment Prerequisites

- [ ] Azure subscription active and billing enabled
- [ ] Azure AKS cluster exists and is accessible (`kubectl cluster-info`)
- [ ] kubectl configured correctly (`kubectl get nodes` returns ready nodes)
- [ ] Helm 3.10+ installed (`helm version`)
- [ ] jq installed (`jq --version`) for JSON parsing in automation scripts
- [ ] Azure CLI authenticated (`az account show`)
- [ ] Docker/container registry access verified

#### Windows Git Bash PATH Note (Helm/jq)

If Helm or jq is installed via winget but not found in Git Bash, export PATH before running scripts:

```bash
export PATH="$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"
export PATH="$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/jqlang.jq_Microsoft.Winget.Source_8wekyb3d8bbwe"
hash -r
helm version
jq --version
```

Persist for next Bash sessions:

```bash
echo 'export PATH="$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/Helm.Helm_Microsoft.Winget.Source_8wekyb3d8bbwe/windows-amd64"' >> ~/.bashrc
echo 'export PATH="$PATH:/c/Users/SelvaDuraiM/AppData/Local/Microsoft/WinGet/Packages/jqlang.jq_Microsoft.Winget.Source_8wekyb3d8bbwe"' >> ~/.bashrc
source ~/.bashrc
```

### 2. Azure Infrastructure

- [ ] Resource Group created: `n8n-prod-rg`
- [ ] AKS cluster deployed: `n8n-prod-aks` (private, with proper egress)
- [ ] Azure Database for PostgreSQL created and accessible
  - Host: `n8n-db-prod.postgres.database.azure.com`
  - Database: `n8n_production`
  - Admin user created and password secured in Key Vault
- [ ] Azure Cache for Redis created and accessible
  - Host: `n8n-redis-prod.redis.cache.windows.net`
  - SSL/TLS enabled
- [ ] Azure Storage Account created for backups and binary data
  - Container: `n8n-backups`
  - Container: `n8n-binary-data`
  - Blob access tier set to Hot
- [ ] Azure Key Vault created: `n8n-prod-vault`
- [ ] Managed Identity assigned to AKS cluster with Key Vault access

### 3. Kubernetes Cluster Preparation

- [ ] Kyverno installed for policy enforcement
- [ ] cert-manager installed for TLS certificates
- [ ] nginx-ingress controller installed
- [ ] Prometheus Operator installed (for monitoring)
- [ ] Storage class 'azurefile' available (`kubectl get sc`)
- [ ] Persistent Volume Claims can be created

### 4. Security Configuration

- [ ] SSH keys generated and stored securely
- [ ] SSL/TLS certificates provisioned (or auto-provisioned via Let's Encrypt)
- [ ] Network policies deployed:
  - `02-network-deny-all.yaml`
  - `03-network-main-pod.yaml`
  - `04-network-worker-pod.yaml`
- [ ] RBAC ServiceAccount and roles created (`02-rbac.yaml`)
- [ ] Pod Security Policies enforced
- [ ] Azure Key Vault Provider installed and configured

### 5. Secrets & Configuration

- [ ] All 11 critical secrets added to Azure Key Vault:
  1. `n8n-encryption-key` (N8N_ENCRYPTION_KEY)
  2. `postgres-admin-password` (DB_POSTGRESDB_PASSWORD)
  3. `postgres-host` (DB_POSTGRESDB_HOST)
  4. `postgres-username` (DB_POSTGRESDB_USER)
  5. `postgres-database` (DB_POSTGRESDB_DATABASE)
  6. `redis-password` (REDIS_PASSWORD)
  7. `redis-host` (REDIS_HOST)
  8. `storage-account-name` (AZURE_STORAGE_ACCOUNT)
  9. `storage-account-key` (AZURE_STORAGE_KEY)
  10. `n8n-admin-email` (N8N_BASIC_AUTH_USER)
  11. `n8n-admin-password` (N8N_BASIC_AUTH_PASSWORD)
- [ ] SecretProviderClass deployed (`01-keyvault-secret-provider.yaml`)
- [ ] All environment variables in `production-values-secure.yaml` match Key Vault names

### 6. Database Preparation

- [ ] PostgreSQL database created and empty
- [ ] PostgreSQL backup user created with proper grants
- [ ] PostgreSQL connection string verified with SSL/TLS
- [ ] Database connection test successful:
  ```bash
  PGPASSWORD=$(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_PASSWORD}' | base64 -d) \
  psql -h $(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_HOST}' | base64 -d) \
  -U $(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_USER}' | base64 -d) \
  -d n8n_production -c "SELECT 1;"
  ```

### 7. Redis Preparation

- [ ] Redis instance healthy (`redis-cli ping` returns PONG)
- [ ] Redis password authentication working
- [ ] Redis maxmemory policy set to evict LRU
- [ ] Redis snapshot/persistence enabled

### 8. Storage Configuration

- [ ] Azure Storage Account accessible
- [ ] AWS S3 bucket created for N8N binary data (scripts/01-prerequisites/05-setup-s3-storage.sh)
- [ ] Azure CLI can write to backup container:
  ```bash
  az storage blob upload -c n8n-backups -n test.txt -f test.txt
  ```
- [ ] Backup container has lifecycle policy (auto-delete >30 days)

### 9. Monitoring & Logging Setup

- [ ] Prometheus deployment verified
- [ ] Grafana deployed and accessible
- [ ] AlertManager deployed with Slack/PagerDuty integration
- [ ] Log aggregation setup (AKS Monitor Insights or ELK)
- [ ] ServiceMonitor resources created for scraping

### 10. Backup & Disaster Recovery

- [ ] Backup storage account created and accessible
- [ ] PostgreSQL backup scheduled via CronJob
- [ ] Helm configuration backup scheduled via CronJob
- [ ] Restore script tested with sample backup
- [ ] Recovery Time Objective (RTO) verified: 30-60 minutes
- [ ] Recovery Point Objective (RPO) verified: 5 min (Azure PITR) / 24 hr (pg_dump)

### 11. Documentation & Runbooks

- [ ] Deployment runbook reviewed and understood
- [ ] Incident response procedures documented
- [ ] Escalation contacts documented and shared
- [ ] On-call schedule configured
- [ ] Disaster recovery procedure tested (dry-run)

### 12. High Availability

- [ ] Minimum 3 worker nodes in cluster
- [ ] Pod Disruption Budgets configured (minAvailable: 1)
- [ ] HPA autoscaling rules configured
- [ ] Ingress controller replicas >= 2
- [ ] DNS failover configured (if multi-region)

### 13. Helm Chart Validation (Required)

- [ ] Build chart dependencies and run strict lint against the deployable chart path:
  ```bash
  helm dependency build charts/n8n
  helm lint charts/n8n -f helm-values/production-values-secure.yaml --strict
  helm template n8n charts/n8n -f helm-values/production-values-secure.yaml > /tmp/n8n-rendered.yaml
  ```
- [ ] Review rendered output for expected labels, env vars, and resources before cluster deploy

## 🚀 Deployment Execution Order

Follow this exact sequence:

```bash
# 1. Create namespaces and secrets
kubectl create namespace n8n
kubectl create secret generic keyvault-n8n-secrets --from-file=/path/to/secrets.env -n n8n

# 2. Apply security policies FIRST
kubectl apply -f kubernetes/policies/01-kyverno-policies.yaml
kubectl apply -f kubernetes/policies/02-network-deny-all.yaml
kubectl apply -f kubernetes/policies/03-network-main-pod.yaml
kubectl apply -f kubernetes/policies/04-network-worker-pod.yaml

# 3. Apply RBAC and Key Vault access
kubectl apply -f kubernetes/manifests/02-rbac.yaml
kubectl apply -f kubernetes/manifests/01-keyvault-secret-provider.yaml

# 4. Apply pod disruption budgets and HPA
kubectl apply -f kubernetes/manifests/03-pod-disruption-budget.yaml

# 5. Deploy N8N via Helm
helm dependency build charts/n8n
helm install n8n charts/n8n -n n8n \
  -f helm-values/production-values-secure.yaml \
  --wait \
  --timeout 5m

# 6. Deploy monitoring stack
kubectl apply -f kubernetes/manifests/05-prometheus-rules.yaml
kubectl apply -f kubernetes/manifests/04-servicemonitor.yaml
kubectl apply -f kubernetes/manifests/06-grafana-dashboard.yaml
kubectl apply -f kubernetes/manifests/07-alertmanager-config.yaml

# 7. Setup automated backups
bash scripts/03-operations/02-setup-automated-backups.sh

# 8. Final validation
bash scripts/02-deployment/03-validate.sh
```

## ✅ Go/No-Go Criteria

**GO CONDITIONS (ALL must be true):**

- [ ] `03-validate.sh` returns exit code 0
- [ ] N8N UI accessible at `https://n8n.example.com`
- [ ] Admin login successful
- [ ] PostgreSQL health check passed
- [ ] Redis connectivity verified
- [ ] Storage access confirmed
- [ ] All pods running in Ready state
- [ ] No CRITICAL alerts in AlertManager
- [ ] Backup CronJob scheduled and 0 errors
- [ ] 5-minute smoke test execution passed

**NO-GO CONDITIONS (stop deployment if ANY occur):**

- [ ] Network policies blocking N8N components
- [ ] Key Vault secrets not accessible
- [ ] PostgreSQL connection fails
- [ ] Redis authentication fails
- [ ] Storage account write fails
- [ ] TLS certificates not installed
- [ ] Kyverno policies rejecting pods
- [ ] Resource limits insufficient
- [ ] Ingress IP not assigned
- [ ] Pod pending for > 5 minutes

## 🔧 Troubleshooting Quick Reference

| Symptom                  | Quick Fix                                           |
| ------------------------ | --------------------------------------------------- |
| Pod stuck in Pending     | `kubectl describe pod <pod>` → check node resources |
| ImagePullBackOff         | Verify container registry credentials               |
| CrashLoopBackOff         | `kubectl logs <pod>` → check app startup errors     |
| Connection Refused       | `kubectl exec <pod> -- curl localhost:5678`         |
| No metrics in Prometheus | Check ServiceMonitor labels match pod labels        |
| Alerts not firing        | Verify AlertManager config and Slack webhook        |
| Backup fails             | Check storage account SAS token expiration          |

---

**Created By:** N8N Production Setup
**Last Updated:** $(date)
**Next Review:** Before each new version upgrade
