# N8N Monitoring & Operations Guide

## Dashboard Navigation & Metrics

### Grafana Access

```bash
# Port-forward to Grafana
kubectl port-forward -n monitoring svc/grafana 3000:80

# Access: http://localhost:3000
# Default credentials: admin / prom-operator
```

### Key Dashboards

#### 1. N8N Execution Metrics

**Path:** Home > Dashboards > N8N Automation Platform

| Metric                | Target                                                                                          | Alert Threshold | Action             |
| --------------------- | ----------------------------------------------------------------------------------------------- | --------------- | ------------------ |
| Total Executions/min  | `rate(n8n_execution_total[5m])`                                                                 | > 1000/min      | Scale workers      |
| Failed Executions/min | `increase(n8n_execution_failed_total[5m])`                                                      | > 10/min        | Check logs         |
| Avg Execution Time    | `rate(n8n_execution_duration_seconds_sum[5m]) / rate(n8n_execution_duration_seconds_count[5m])` | > 30s           | Optimize workflows |
| Queue Depth           | `n8n_queue_length`                                                                              | > 500           | Scale workers      |
| Memory Usage          | `container_memory_usage_bytes / container_spec_memory_limit_bytes`                              | > 90%           | Increase limits    |

#### 2. Infrastructure Metrics

**Path:** Home > Dashboards > Kubernetes Cluster

| Metric       | Normal Range | Warning   | Critical   |
| ------------ | ------------ | --------- | ---------- |
| Node CPU     | 20-50%       | > 75%     | > 90%      |
| Node Memory  | 40-60%       | > 85%     | > 95%      |
| Pod Restarts | 0/24h        | > 5       | > 20       |
| Network I/O  | < 10 MB/s    | > 50 MB/s | > 100 MB/s |

#### 3. Database Metrics

**Path:** Home > Dashboards > PostgreSQL

| Metric             | Target | Critical |
| ------------------ | ------ | -------- |
| Active Connections | < 50   | > 200    |
| Cache Hit Rate     | > 99%  | < 95%    |
| Replication Lag    | 0s     | > 5s     |
| Disk Usage         | < 70%  | > 90%    |

---

## Alert Response Procedures

### Critical Alerts (P1 - Respond within 5 minutes)

#### Alert: N8NPodDown

**Condition:** Pod unreachable for 5+ minutes

```bash
# Step 1: Check pod status
kubectl get pods -n n8n -o wide
kubectl describe pod <pod-name> -n n8n

# Step 2: Check logs for errors
kubectl logs <pod-name> -n n8n --tail=50

# Step 3: Common fixes
# If Error: ImagePullBackOff
kubectl delete pod <pod-name> -n n8n

# If Error: CrashLoopBackOff
helm rollback n8n -n n8n
# OR
kubectl set env deployment/n8n-app -n n8n DEBUG=true
kubectl logs -f deployment/n8n-app -n n8n

# Step 4: If pod doesn't recover after 2 minutes
kubectl delete deployment n8n-app -n n8n
kubectl wait --for=condition=Established crd/deployments.apps --timeout=20s
kubectl apply -f <values-file>
```

#### Alert: PostgreSQLDown

**Condition:** Database unreachable for 2+ minutes

```bash
# Step 1: Verify database connectivity
PGPASSWORD=$(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_PASSWORD}' | base64 -d)
psql -h $(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_HOST}' | base64 -d) \
     -U $(kubectl get secret keyvault-n8n-secrets -o jsonpath='{.data.DB_POSTGRESDB_USER}' | base64 -d) \
     -d n8n_production -c "SELECT 1;"

# Step 2: Check Azure Portal for database status
az postgres server show -g n8n-prod-rg -n n8n-db-prod

# Step 3: If database is down, initiate restore from backup
bash scripts/03-operations/04-restore-database.sh

# Step 4: Escalate to Database Administrator if restore fails
```

#### Alert: RedisDown

**Condition:** Redis unreachable for 2+ minutes

```bash
# Step 1: Check Redis pod
kubectl get pods -l app=redis -n n8n

# Step 2: Check connectivity
kubectl exec <n8n-pod> -n n8n -- redis-cli -h redis-host ping

# Step 3: Restart Redis
kubectl delete pod -l app=redis -n n8n

# Step 4: If Redis still down, check Azure portal
az redis show --resource-group n8n-prod-rg --name n8n-redis-prod
```

#### Alert: DiskSpaceLow

**Condition:** < 10% free disk space

```bash
# Step 1: Identify which node has low disk
kubectl describe nodes | grep -A 5 "AllocatableSpace"

# Step 2: Check what's consuming space
kubectl exec <pod> -n n8n -- du -sh /home/node/.n8n/*

# Step 3: If backup storage: cleanup old backups
az storage blob delete-batch --max-connections 4 \
  --account-name <storage> \
  --source n8n-backups \
  --daysback 30 \
  --pattern "*.sql.gz"

# Step 4: If node disk full: add more nodes or increase storage class size
kubectl patch pvc <pvc-name> -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
```

### Warning Alerts (P2 - Respond within 30 minutes)

#### Alert: N8NHighMemory

**Condition:** Memory usage > 90% for 5+ minutes

```bash
# Step 1: Check current memory usage
kubectl top pod -n n8n

# Step 2: Check if memory leak
kubectl top pod -n n8n && sleep 60 && kubectl top pod -n n8n

# Step 3: If steadily increasing:
# Restart pod to clear memory
kubectl delete pod -l app.kubernetes.io/name=n8n-app,app.kubernetes.io/type=master -n n8n

# Step 4: If issue persists, increase memory limits
kubectl patch deployment n8n-app -p \
  '{"spec":{"template":{"spec":{"containers":[{"name":"n8n","resources":{"limits":{"memory":"4Gi"}}}]}}}' \
  -n n8n

# Step 5: Monitor memory trend
kubectl top pod -n n8n -w
```

#### Alert: N8NHighCPU

**Condition:** CPU > 80% for 10+ minutes

```bash
# Step 1: Check which pods consuming CPU
kubectl top pod -n n8n --containers

# Step 2: Check for long-running executions
kubectl exec <n8n-pod> -n n8n -- ps aux | grep -i node

# Step 3: Scale up workers to distribute load
kubectl scale deployment n8n-app-worker --replicas=5 -n n8n

# Step 4: Monitor if CPU normalizes
kubectl top pod -n n8n -w

# Step 5: Check if HPA is triggered
kubectl get hpa -n n8n
```

#### Alert: N8NExecutionErrors

**Condition:** > 10 failed executions in 5 minutes

```bash
# Step 1: Check N8N logs for error patterns
kubectl logs deployment/n8n-app -n n8n --since=10m | grep -i "error\|failed" | head -20

# Step 2: Identify which workflow is failing
# View in N8N UI: https://n8n.example.com
# Go to: Executions > Failed

# Step 3: Common causes:
# - External API timeouts: check network policies
# - Missing credentials: verify Key Vault access
# - Database connection issues: check PostgreSQL
# - Out of memory: scale up resources

# Step 4: Temporarily disable problematic workflow if critical
# (Via N8N UI: Workflow > Deactivate)

# Step 5: Investigate root cause and fix
```

#### Alert: PostgreSQLHighConnections

**Condition:** > 180 active connections

```bash
# Step 1: Check active connections
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT pid, usename, application_name, state, query FROM pg_stat_activity;"

# Step 2: Identify long-running queries
  -c "SELECT query, query_start, state_change FROM pg_stat_activity
       WHERE state != 'idle' ORDER BY query_start;"

# Step 3: Kill long-running connections if safe
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
       WHERE pid <> pg_backend_pid() AND query_start < now() - interval '30 min';"

# Step 4: If high connections persist, scale database up
az postgres server update -g n8n-prod-rg -n n8n-db-prod --sku-name GP_Gen5_8
```

---

## Operational Procedures

### Daily Checks (9 AM UTC)

```bash
#!/bin/bash
echo "=== N8N Production Daily Health Check ==="

# 1. Pod status
echo "Pod Status:"
kubectl get pods -n n8n -o wide | grep -v Running && echo "✓ All running"

# 2. Recent errors
echo "Error Log Check:"
kubectl logs deployment/n8n-app -n n8n --since=24h | grep -ic "error"

# 3. Execution stats
echo "Execution Stats (past 24h):"
TOTAL=$(kubectl exec <n8n-pod> -c n8n psql -h $DB_HOST -d n8n_production \
  -c "SELECT COUNT(*) FROM execution WHERE startedAt > now() - interval '24 hours';" | tail -1)
echo "Total: $TOTAL"

# 4. Database size
echo "Database Size:"
PGPASSWORD=$DB_PSWD psql -h $DB_HOST -U $DB_USER -d n8n_production \
  -c "SELECT pg_size_pretty(pg_database_size('n8n_production'));"

# 5. Backup verification
echo "Latest Backup:"
ls -lh /backup/n8n_db_*.sql.gz | tail -1
```

### Weekly Tasks (Every Monday 10 AM UTC)

- [ ] Verify backup integrity: `gzip -t /backup/*.gz`
- [ ] Review AlertManager alert history
- [ ] Check for Node.js security updates
- [ ] Review N8N plugin compatibility
- [ ] Update Helm chart index: `helm repo update`

### Monthly Tasks (First Monday 10 AM UTC)

- [ ] Test disaster recovery procedures
- [ ] Review and update runbooks
- [ ] Capacity planning analysis
- [ ] Security audit & compliance check
- [ ] Performance optimization review

---

## Common Issues & Quick Fixes

| Issue              | Symptom                               | Quick Fix                                    |
| ------------------ | ------------------------------------- | -------------------------------------------- |
| Webhook not firing | Executions show "Waiting for webhook" | Check ingress IP, verify N8N_HOST env var    |
| Slow execution     | Executions take > 2 minutes           | Scale workers, check external API latency    |
| Database bloat     | High memory, slow queries             | `VACUUM ANALYZE` on n8n_production DB        |
| Queue growing      | Worker pods not consuming             | Check Redis, restart workers                 |
| Memory leak        | Memory increasing, not freed          | Restart pod, check for open file descriptors |
| Connection refused | N8N not accessible                    | Check NetworkPolicy, verify Service port     |

---

## Metrics Retention

| Source            | Retention  | Query Window                 |
| ----------------- | ---------- | ---------------------------- |
| Prometheus        | 30 days    | Last 7 days recommended      |
| Logs (Container)  | 2 weeks    | Use `kubectl logs --since`   |
| Logs (Aggregated) | 90 days    | Use ELK/AKS Monitor Insights |
| Database          | Indefinite | Archive old data quarterly   |

---

**Document Version:** 1.0  
**Last Updated:** $(date)  
**Next Review:** Monthly  
**Owner:** Platform Operations Team
