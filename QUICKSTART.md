# N8N Production Deployment - Quick Reference

**TL;DR: Complete production N8N deployment in 20-30 minutes**

---

## 🚀 ONE COMMAND TO DEPLOY

```bash
bash scripts/02-deployment/02-quick-start.sh
```

Done! N8N is deployed with:

- ✅ All 6 prerequisites configured
- ✅ Security policies applied
- ✅ Monitoring stack running
- ✅ Automated backups configured
- ✅ Validation passed

---

## ⚡ Or Use the Master Orchestrator for More Control

```bash
# 1. Verify prerequisites (1 min, read-only)
bash scripts/02-deployment/01-deploy.sh verify

# 2. Setup if needed (5-10 min, interactive)
bash scripts/02-deployment/01-deploy.sh setup

# 3. Deploy (10-15 min, automated)
bash scripts/02-deployment/01-deploy.sh deploy

# 4. Check status
bash scripts/02-deployment/01-deploy.sh status

# 5. Or do everything at once
bash scripts/02-deployment/01-deploy.sh all
```

---

## 📋 Prerequisites (Must Already Exist in Azure)

- ✓ PostgreSQL server
- ✓ Redis cache
- ✓ Storage account
- ✓ AKS cluster
- ✓ Azure CLI authenticated
- ✓ kubectl configured

---

## 📊 The 6 Mandatory Prerequisites (AUTO-CONFIGURED)

| #   | Item                             | Automated            |
| --- | -------------------------------- | -------------------- |
| 1   | ConfigMap (n8n-config)           | ✅ 100%              |
| 2   | Key Vault (11 secrets)           | ✅ 100%              |
| 3   | PostgreSQL database              | ✅ Create if missing |
| 4   | Redis cache                      | ✅ Verify exists     |
| 5   | Storage containers               | ✅ 100%              |
| 6   | Ingress controller (≥2 replicas) | ✅ Verify & suggest  |

---

## 🎯 Choose Your Path

### Path 1: SAFE (Recommended First Time)

```bash
bash scripts/02-deployment/01-deploy.sh verify    # 1 min
bash scripts/02-deployment/01-deploy.sh setup     # 5-10 min (if needed)
bash scripts/02-deployment/01-deploy.sh deploy    # 10-15 min
bash scripts/02-deployment/03-validate.sh         # 2-3 min
```

**Total:** 20-30 min | **Risk:** Low | **Control:** HIGH

### Path 2: FAST (After First Deployment)

```bash
bash scripts/02-deployment/01-deploy.sh all
```

**Total:** 20-30 min | **Risk:** Low | **Control:** Medium

### Path 3: FASTEST (Infrastructure Exists)

```bash
bash scripts/02-deployment/02-quick-start.sh --skip-prerequisites
```

**Total:** 10-15 min | **Risk:** Medium | **Control:** Low

---

## 📝 Before You Start

```bash
# 1. Authenticate to Azure
az account show

# 2. Configure kubectl
kubectl cluster-info

# 3. Verify Helm
helm version

# 4. Set environment variables (optional - scripts will prompt)
export RESOURCE_GROUP="n8n-prod-rg"
export KEYVAULT_NAME="n8n-prod-vault"
export N8N_HOST="n8n.example.com"
```

---

## 📚 Documentation Map

| Need                     | File                                                                                             | Time   |
| ------------------------ | ------------------------------------------------------------------------------------------------ | ------ |
| Overview                 | [README.md](README.md)                                                                           | 5 min  |
| Folder structure         | [00-START-HERE.md](00-START-HERE.md)                                                             | 10 min |
| Pre-deployment checklist | [docs/deployment/01-pre-deployment-checklist.md](docs/deployment/01-pre-deployment-checklist.md) | 10 min |
| Disaster recovery        | [docs/operations/02-disaster-recovery.md](docs/operations/02-disaster-recovery.md)               | 15 min |
| Monitoring operations    | [docs/operations/03-monitoring-operations.md](docs/operations/03-monitoring-operations.md)       | 15 min |
| Incident response        | [docs/operations/04-incident-response.md](docs/operations/04-incident-response.md)               | 10 min |
| Troubleshooting          | [docs/reference/01-troubleshooting-guide.md](docs/reference/01-troubleshooting-guide.md)         | 20 min |

---

## 🔑 Access After Deployment

```bash
# Access N8N UI
kubectl port-forward -n n8n svc/n8n-app 5678:80
# Then visit: http://localhost:5678

# Access Grafana dashboards
kubectl port-forward -n monitoring svc/prometheus-grafana 3000:80
# Then visit: http://localhost:3000
# Default credentials in Helm values or investigate

# Check pod status
kubectl get pods -n n8n -w

# View application logs
kubectl logs -f deployment/n8n-app -n n8n

# Check deployment status
kubectl get deployment -n n8n

# Check services
kubectl get svc -n n8n
```

---

## 🆘 Common Issues

| Issue                  | Solution                                             |
| ---------------------- | ---------------------------------------------------- |
| "Namespace not found"  | Scripts create automatically                         |
| "Key Vault not found"  | Create first: `az keyvault create -g <rg> -n <name>` |
| "PostgreSQL not found" | Create first: `az postgres server create ...`        |
| "Redis not found"      | Create first: `az redis create ...`                  |
| "Pods pending"         | Check: `kubectl describe pod <pod-name> -n n8n`      |
| "Helm install failed"  | Run: `bash scripts/02-deployment/03-validate.sh`     |

---

## 📈 Expected Timeline

| Phase                   | Duration      | Status         |
| ----------------------- | ------------- | -------------- |
| Verify Prerequisites    | 1 min         | ✅ Fast        |
| Configure Prerequisites | 5-10 min      | ⏳ Interactive |
| Deploy N8N              | 5-10 min      | ⏳ Automated   |
| Deploy Monitoring       | 3-5 min       | 🔄 Background  |
| Setup Backups           | 2-3 min       | 🔄 Background  |
| Validation              | 2-3 min       | ✅ Quick       |
| **TOTAL**               | **20-30 min** | **✅ DONE**    |

---

## ✅ Success Indicators

After deployment, you should see:

```bash
# 1. N8N pod running
kubectl get pods -n n8n
# STATUS: Running, READY: 1/1

# 2. Service available
kubectl get svc -n n8n
# N8N-service should have CLUSTER-IP and external endpoint

# 3. N8N UI accessible
curl http://localhost:5678/status
# Should return 200 OK

# 4. Monitoring stack running
kubectl get pods -n monitoring
# Prometheus, Grafana, AlertManager pods should be Running

# 5. Backups configured
kubectl get cronjob -n n8n
# n8n-backup-database, n8n-backup-helm should exist

# 6. All validation checks pass
bash scripts/02-deployment/03-validate.sh
# Should output: ✓ ALL 12 CHECKS PASSED
```

---

## 🔒 Security Checklist

```
✓ Network policies enforced (zero-trust model)
✓ RBAC configured (least-privilege roles)
✓ Secrets in Key Vault (encrypted at rest)
✓ Kyverno policies applied (7 policies)
✓ Non-root containers enforced
✓ Resource limits set (CPU, memory)
✓ Pod affinity enabled (spreads across nodes)
✓ PDB configured (minimum replicas guaranteed)
✓ TLS/SSL enabled (Ingress with Let's Encrypt)
✓ Pod security standards enforced
```

---

## 📞 Need Help?

1. **Before Deployment:**
   - [Check pre-deployment checklist](docs/deployment/01-pre-deployment-checklist.md)

2. **During Deployment:**
   - Run: `bash scripts/02-deployment/03-validate.sh`
   - Check logs: `kubectl logs -f deployment/n8n-app -n n8n`

3. **After Deployment:**
   - [Monitor dashboard](docs/operations/03-monitoring-operations.md)
   - [Check incident procedures](docs/operations/04-incident-response.md)

4. **Troubleshooting:**
   - [Read troubleshooting guide](docs/reference/01-troubleshooting-guide.md)
   - [Review disaster recovery](docs/operations/02-disaster-recovery.md)

---

## 🎯 Next Steps

1. ✅ **Now:** Run deployment
2. ⏳ **5-10 min:** Interactive prompts for secrets
3. ✅ **15-20 min:** Deployment completes
4. 📊 **Check status:** `kubectl get pods -n n8n`
5. 🌐 **Access N8N:** Port-forward and browse
6. 📈 **Monitor:** Check Grafana dashboards
7. 📚 **Read:** Review operational runbooks

---

**Ready? Let's go:**

```bash
bash scripts/02-deployment/02-quick-start.sh
```

Questions? Read [README.md](README.md) or [00-START-HERE.md](00-START-HERE.md)
