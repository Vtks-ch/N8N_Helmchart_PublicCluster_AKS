# N8N Production Troubleshooting Guide

## Table of Contents

1. [Pod & Deployment Issues](#pod--deployment-issues)
2. [Database Issues](#database-issues)
3. [Redis & Queue Issues](#redis--queue-issues)
4. [Network & Connectivity Issues](#network--connectivity-issues)
5. [Performance Issues](#performance-issues)
6. [Security & Access Issues](#security--access-issues)
7. [Backup & Recovery Issues](#backup--recovery-issues)
8. [External Integration Issues](#external-integration-issues)

---

## Pod & Deployment Issues

### Issue: Pod Status is "Pending"

**Symptoms:**

```bash
kubectl get pods -n n8n
# NAME                  READY  STATUS     RESTARTS  AGE
# n8n-xxx               0/1    Pending    0         5m
```

**Diagnosis:**

```bash
# Check why pod is pending
kubectl describe pod <pod-name> -n n8n | grep -A 10 "Events:"

# Common causes:
# - Insufficient resources on nodes
# - PVC not bound to storage class
# - Node affinity constraints blocking scheduling
# - Taints/tolerations mismatch
```

**Solution:**

```bash
# Option 1: Check node resources
kubectl top nodes
kubectl describe nodes

# If nodes are full, add more nodes
az aks nodepool add -g n8n-prod-rg --cluster-name n8n-prod-aks \
  --name nodepool2 --node-count 2

# Option 2: Check storage class availability
kubectl get sc
kubectl describe pvc -n n8n

# Option 3: Remove pod affinity constraints temporarily
kubectl patch deployment n8n-app -p '{"spec":{"template":{"spec":{"affinity":null}}}}' -n n8n

# Reapply after pod starts
kubectl apply -f kubernetes/manifests/03-pod-disruption-budget.yaml
```

---

### Issue: Pod Status is "CrashLoopBackOff"

**Symptoms:**

```bash
# Pod crashes immediately after starting
kubectl logs pod/<pod-name> -n n8n
# Error: ECONNREFUSED PostgreSQL
```

**Diagnosis:**

```bash
# Check logs for startup errors
kubectl logs deployment/n8n-app -n n8n --tail=100

# Check pod events
kubectl describe pod <pod-name> -n n8n

# Common patterns:
# - Database connection refused
# - Missing environment variables
# - Out of memory (kernel OOM kill)
# - Invalid configuration
```

**Solutions:**

**If Database Connection Error:**

```bash
# Verify database is running
az postgres server show -g n8n-prod-rg -n n8n-db-prod

# Test connection from pod
kubectl exec <pod-name> -n n8n -- \
  psql -h <db-host> -U <db-user> -d n8n_production -c "SELECT 1;"

# If connection fails:
# 1. Check firewall rules allow AKS subnet
# 2. Verify credentials in Key Vault
# 3. Check connection string format
```

**If Missing Env Variables:**

```bash
# Check what env vars are set
kubectl exec <pod-name> -n n8n -- env | grep -i "n8n_\|db_\|redis_"

# If empty, verify Secret is mounted
kubectl get secrets -n n8n

# Verify SecretProviderClass
kubectl describe secretproviderclass azure-keyvault -n n8n

# Restart pod to remount secrets
kubectl delete pod <pod-name> -n n8n
```

**If Out of Memory:**

```bash
# Check memory limits
kubectl describe pod <pod-name> -n n8n | grep -A 5 "Limits:"

# Increase memory limit
kubectl set resources deployment n8n-app --limits=memory=4Gi -n n8n

# Restart pod
kubectl delete pod -l app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=master -n n8n
```

---

### Issue: Pod Status is "ImagePullBackOff"

**Symptoms:**

```bash
kubectl describe pod <pod-name> -n n8n
# Failed to pull image: rpc error: code = Unknown
# desc = failed to resolve reference...
```

**Solution:**

```bash
# Check image name in deployment
kubectl describe deployment n8n-app -n n8n | grep -i image:

# Option 1: Wrong image registry/tag
# Update image in values
helm dependency build charts/n8n
helm upgrade n8n charts/n8n -n n8n \
  --set image.tag="2.8.2" \
  --reuse-values

# Option 2: Registry authentication missing
# Verify ACR credentials
az acr login --name <registry-name>

# Create image pull secret
kubectl create secret docker-registry regcred \
  --docker-server=<registry>.azurecr.io \
  --docker-username=<username> \
  --docker-password=<password> \
  -n n8n

# Patch service account to use secret
kubectl patch serviceaccount n8n -p \
  '{"imagePullSecrets": [{"name": "regcred"}]}' -n n8n

# Option 3: Image doesn't exist
# Verify image exists
docker pull n8nio/n8n:2.8.2 || echo "Image not found"
```

---

## Database Issues

### Issue: "Database connection refused"

**Symptoms:**

```bash
kubectl logs deployment/n8n-app -n n8n | tail -20
# Error: Failed to connect to database
# ECONNREFUSED 10.0.0.10:5432
```

**Diagnosis:**

```bash
# Step 1: Verify database is running
az postgres server show -g n8n-prod-rg -n n8n-db-prod --query "state"

# Step 2: Get correct database host
DB_HOST=$(az postgres server show -g n8n-prod-rg -n n8n-db-prod \
  --query "fullyQualifiedDomainName" -o tsv)
echo $DB_HOST

# Step 3: Check network connectivity
kubectl run -it --rm debug --image=alpine --restart=Never -n n8n \
  -- sh -c "apk add --no-cache postgresql-client && \
            psql -h $DB_HOST -U admin -d postgres -c 'SELECT 1;'"

# Step 4: If connection times out, check firewall
az postgres server firewall-rule list -g n8n-prod-rg -n n8n-db-prod
```

**Solution:**

```bash
# If firewall rule missing, add AKS subnet
AKS_SUBNET_ID=$(az aks show -g n8n-prod-rg -n n8n-prod-aks \
  --query "networkProfile.networkPlugin" -o tsv)

az postgres server firewall-rule create \
  -g n8n-prod-rg \
  -s n8n-db-prod \
  -n AllowAKS \
  --start-ip-address 10.0.0.0 \
  --end-ip-address 10.255.255.255

# Or use correct host in environment
kubectl set env deployment/n8n-app \
  DB_POSTGRESDB_HOST="n8n-db-prod.postgres.database.azure.com" \
  -n n8n
```

---

### Issue: "Database running out of connections"

**Symptoms:**

```bash
kubectl logs deployment/n8n-app -n n8n
# Error: too many connections for role...
```

**Diagnosis:**

```bash
# Check connection count
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT count(*), state FROM pg_stat_activity GROUP BY state;"

# Typical output:
#  count |     state
# -------+---------------
#    195 | idle
#     15 | active
#    250 | (total)
```

**Solution:**

```bash
# Option 1: Kill idle connections longer than 30 minutes
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
       WHERE state = 'idle' AND query_start < now() - interval '30 min'
       AND pid <> pg_backend_pid();"

# Option 2: Increase max connections in database
az postgres server configuration set \
  -g n8n-prod-rg \
  -s n8n-db-prod \
  -n max_connections \
  --value 300

# Restart database for config to take effect
az postgres server restart -g n8n-prod-rg -s n8n-db-prod

# Option 3: Enable connection pooling (PgBouncer)
# Install pgbouncer on separate VM or container
```

---

### Issue: "Database disk usage is high"

**Symptoms:**

```bash
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT pg_size_pretty(pg_database_size('n8n_production'));"
# 45 GB
```

**Solution:**

```bash
# Option 1: Run VACUUM ANALYZE
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "VACUUM ANALYZE;"

# Option 2: Check table sizes
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT schemaname, tablename, pg_size_pretty(pg_total_relation_size(schemaname||'.'||tablename))
       FROM pg_tables ORDER BY pg_total_relation_size(schemaname||'.'||tablename) DESC LIMIT 10;"

# Option 3: Archive old execution records
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "DELETE FROM execution WHERE startedAt < now() - interval '90 days';"

# Option 4: Increase database storage
az postgres server update -g n8n-prod-rg -s n8n-db-prod --storage-size 51200
```

---

## Redis & Queue Issues

### Issue: "Redis connection refused"

**Symptoms:**

```bash
kubectl logs deployment/n8n-app-worker -n n8n | tail -10
# Error: ECONNREFUSED 127.0.0.1:6379
```

**Diagnosis:**

```bash
# Check Redis pod status
kubectl get pods -l app=redis -n n8n

# Test Redis connectivity from pod
kubectl exec <n8n-pod> -n n8n -- \
  redis-cli -h redis-host -a password ping
```

**Solution:**

```bash
# Option 1: Restart Redis pod
kubectl delete pod -l app=redis -n n8n

# Option 2: Check Redis configuration
kubectl describe configmap redis-config -n n8n

# Option 3: If using Azure Cache for Redis, verify:
az redis show -g n8n-prod-rg -n n8n-redis-prod

# Enable diagnostics if down
az redis update -g n8n-prod-rg -n n8n-redis-prod \
  --minimum-tls-version 1.2
```

---

### Issue: "Queue not processing jobs"

**Symptoms:**

```bash
# Executions stuck as "In Progress"
# Queue keeps growing
kubectl exec <redis-pod> -n n8n -- redis-cli DBSIZE
# db0:keys=50000
```

**Diagnosis:**

```bash
# Check worker pod logs
kubectl logs deployment/n8n-app-worker -n n8n --tail=50

# Check queue depth
kubectl exec <redis-pod> -n n8n -- \
  redis-cli KEYS "bull:n8n:*" | wc -l

# Check worker process status
kubectl exec <worker-pod> -n n8n -- ps aux | grep -i worker
```

**Solution:**

```bash
# Option 1: Scale up workers
kubectl scale deployment n8n-app-worker --replicas=5 -n n8n

# Option 2: Clear stuck jobs from queue
kubectl exec <redis-pod> -n n8n -- \
  redis-cli FLUSHDB

# Option 3: Restart workers
kubectl delete pod -l app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=worker -n n8n

# Option 4: Check Redis memory limit
kubectl exec <redis-pod> -n n8n -- redis-cli INFO memory
# Check: used_memory vs maxmemory
```

---

## Network & Connectivity Issues

### Issue: "N8N not accessible from outside cluster"

**Symptoms:**

```bash
# Cannot reach https://n8n.example.com
# Connection timeout or refused
```

**Diagnosis:**

```bash
# Check Ingress status
kubectl get ingress -n n8n
kubectl describe ingress n8n -n n8n

# Check if Ingress has IP assigned
kubectl get ingress -n n8n -o wide

# Check ingress controller status
kubectl get pods -n ingress-nginx

# Test from inside cluster
kubectl run -it --rm debug --image=alpine --restart=Never -n n8n \
  -- sh -c "apk add curl && curl https://n8n-service:5678"
```

**Solution:**

```bash
# Option 1: Missing Ingress Controller
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace

# Option 2: TLS certificate missing
kubectl get certificates -n n8n
kubectl describe certificate n8n-tls -n n8n

# Install cert-manager if missing
helm repo add jetstack https://charts.jetstack.io
helm install cert-manager jetstack/cert-manager -n cert-manager --create-namespace \
  --set installCRDs=true

# Option 3: Ingress rule incorrect
kubectl get ingress n8n -n n8n -o yaml

# Check if hostname matches DNS record
nslookup n8n.example.com

# Option 4: NetworkPolicy blocking ingress
kubectl get networkpolicy -n n8n
kubectl delete networkpolicy network-policy-deny-all -n n8n
```

---

### Issue: "Workflows cannot reach external APIs"

**Symptoms:**

```bash
# Webhook nodes show "Connection timeout"
# HTTP calls return ENOTFOUND or ECONNREFUSED
```

**Solution:**

```bash
# Check NetworkPolicy allows egress
kubectl get networkpolicy -n n8n

# Verify DNS works from pod
kubectl exec <pod> -n n8n -- nslookup google.com

# Check if external IP is allowed
kubectl exec <pod> -n n8n -- curl -v https://example.com | head -20

# If blocked, update NetworkPolicy to allow egress:
kubectl edit networkpolicy network-policy-n8n-main -n n8n
# Add:
# egress:
# - to:
#   - namespaceSelector: {}
#   ports:
#   - protocol: TCP
#     port: 443
```

---

## Performance Issues

### Issue: "Executions are slow"

**Symptoms:**

```bash
# Average execution time: 5-10 minutes (normal: 30-60 seconds)
# In Prometheus: n8n_execution_duration_seconds is high
```

**Diagnosis:**

```bash
# Check execution logs
kubectl exec <n8n-pod> -n n8n -- \
  psql -h $DB_HOST -d n8n_production -c \
  "SELECT workflow_id, started_at, finished_at,
           (EXTRACT(EPOCH FROM (finished_at - started_at))) as duration_seconds
    FROM execution ORDER BY finished_at DESC LIMIT 10;"

# Check resource utilization
kubectl top pod -n n8n --containers

# Check database slow queries
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT calls, mean_time, max_time, query FROM pg_stat_statements
       ORDER BY mean_time DESC LIMIT 10;"
```

**Solution:**

```bash
# Option 1: Increase pod resources
kubectl set resources deployment n8n-app \
  --requests=cpu=1000m,memory=1Gi \
  --limits=cpu=2000m,memory=2Gi \
  -n n8n

# Option 2: Scale workers to reduce queue wait time
kubectl scale deployment n8n-app-worker --replicas=5 -n n8n

# Option 3: Optimize database
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "CREATE INDEX CONCURRENTLY ON execution(workflow_id, created_at DESC);"

# Option 4: Check workflow complexity
# Review workflow in N8N UI - may have nested loops
```

---

## Security & Access Issues

### Issue: "Cannot login to N8N (401 Unauthorized)"

**Symptoms:**

```
# N8N UI appears but login fails
# Browser console: 401 Unauthorized
```

**Solution:**

```bash
# Option 1: Verify credentials
kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.N8N_BASIC_AUTH_USER}' -n n8n | base64 -d
kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.N8N_BASIC_AUTH_PASSWORD}' -n n8n | base64 -d

# Option 2: Reset admin password
kubectl set env deployment/n8n-app \
  N8N_BASIC_AUTH_USER=admin \
  N8N_BASIC_AUTH_PASSWORD="newpassword123!" \
  -n n8n

# Option 3: Check HTTPS/SSL issues
# Verify certificate is valid
kubectl get certificate n8n-tls -o yaml -n n8n

# Test certificate
openssl s_client -connect n8n.example.com:443
```

---

### Issue: "Cannot access external integrations (403 Forbidden)"

**Symptoms:**

```
# Credentials work locally but fail in workflows
# 403 error when calling external APIs
```

**Solution:**

```bash
# Option 1: Check IP whitelisting
# External API may require N8N cluster IP
kubectl get nodes -o wide
# Check if AKS egress IP is whitelisted in external service

# Option 2: Verify credentials in N8N
# Via N8N UI: Settings > Credentials > select credential > Edit
# Verify API key, tokens, passwords are correct

# Option 3: Check NetworkPolicy allows egress
kubectl describe networkpolicy network-policy-n8n-main -n n8n | grep -A 20 "egress:"

# If port 443 not listed, add it
kubectl patch networkpolicy network-policy-n8n-main -n n8n \
  -p '[{"op":"add","path":"/spec/egress/-","value":{"to":[{"namespaceSelector":{}}],"ports":[{"protocol":"TCP","port":443}]}}]' \
  --type=json

# Option 4: Check outbound firewall/NSG rules
az network nsg rule list -g n8n-prod-rg -n <nsg-name> -o table
```

---

## Backup & Recovery Issues

### Issue: "Backup fails or incomplete"

**Symptoms:**

```bash
# Backup CronJob shows status: Failed
# Backup file missing or corrupted
```

**Diagnosis:**

```bash
# Check backup CronJob status
kubectl describe cronjob n8n-backup -n n8n

# Check backup job logs
kubectl logs job/n8n-backup-xxx -n n8n

# Verify storage account access
az storage blob list -c n8n-backups --account-name <storage>
```

**Solution:**

```bash
# Option 1: Verify storage credentials
kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.AZURE_STORAGE_KEY}' -n n8n | base64 -d

# Option 2: Manually run backup
bash scripts/03-operations/03-backup-database.sh

# Option 3: Check storage account permissions
az storage account show -g n8n-prod-rg -n <storage> --query "accessTier"

# Option 4: Increase backup CronJob timeout
kubectl edit cronjob n8n-backup -n n8n
# Change:  activeDeadlineSeconds: 3600 (increase to 7200)
```

---

## External Integration Issues

### Issue: "Slack/Email notifications not sending"

**Symptoms:**

```bash
# Workflows execute successfully but notifications don't arrive
# No errors in execution logs
```

**Solution:**

```bash
# Verify credentials are correct in N8N UI
# Settings > Credentials > [Integration] > Edit

# Check integration configuration
kubectl exec <workflow-pod> -n n8n -- \
  psql -h $DB_HOST -d n8n_production \
  -c "SELECT name, type FROM credentials_entity LIMIT 20;"

# Test from pod directly
kubectl exec <pod> -n n8n -- \
  curl -X POST https://hooks.slack.com/services/XXX/YYY/ZZZ \
  -d '{"text":"Test"}'

# Check logs for specific error
kubectl logs deployment/n8n-app -n n8n --grep="Slack\|Email"
```

---

## Emergency Debug Mode

**Enable debug logging for troubleshooting:**

```bash
# Set debug environment variable
kubectl set env deployment/n8n-app DEBUG=* -n n8n

# Watch logs
kubectl logs -f deployment/n8n-app -n n8n | grep -i error

# Disable when done
kubectl set env deployment/n8n-app DEBUG- -n n8n
```

---

**Document Version:** 1.0  
**Last Updated:** $(date)  
**Next Review:** Quarterly  
**Owner:** Production Support Team
