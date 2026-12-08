# ⚡ N8N PRODUCTION - EXECUTION ORDER & WHAT TO RUN

**📍 START HERE - This tells you EXACTLY what to run and in what order**

---

## 🚀 FASTEST: One Command (20-30 minutes)

```bash
bash scripts/02-deployment/02-quick-start.sh
```

**That's it. Everything done automatically.**

Done! N8N is deployed, monitoring configured, backups scheduled, validated.

---

## ✅ SIMPLE OPERATOR MODE (No folder confusion)

Use root runner:

```bash
bash run.sh 1   # Verify
bash run.sh 2   # Configure
bash run.sh 3   # Deploy
bash run.sh 4   # Validate
```

---

## 🎯 SAFE PATH: Step-by-Step (Recommended First Time)

Follow this exact order:

### Step 0️⃣: Create Azure Infrastructure (one-time, 15-30 min)

```bash
bash scripts/01-prerequisites/00-create-azure-infrastructure.sh
```

**Creates:** Resource Group, AKS, PostgreSQL, Redis, Storage Account, Key Vault

---

### Step 1️⃣: Verify Prerequisites (1 minute)

```bash
bash scripts/01-prerequisites/01-verify-prerequisites.sh
```

**Output:** ✅ All checks pass OR ❌ Issues found

**If ❌:** Go to Step 2. If ✅: Go to Step 3.

---

### Step 2️⃣: Configure Prerequisites (5-10 minutes)

**ONLY if Step 1 failed**

```bash
bash scripts/01-prerequisites/02-configure-prerequisites.sh
```

**What it does:**

- ✓ Creates Kubernetes ConfigMap (n8n-config)
- ✓ Sets up Azure Key Vault (11 secrets)
- ✓ Creates/verifies PostgreSQL database
- ✓ Verifies Redis cache
- ✓ Creates Storage containers
- ✓ Checks Ingress controller

**Interactive prompts:**

- N8N hostname (e.g., n8n.example.com)
- Webhook URL
- S3 bucket name (AWS)
- Database password
- Redis password
- Admin email & password

---

### Step 3️⃣: Deploy N8N (10-15 minutes)

```bash
bash scripts/02-deployment/01-deploy.sh deploy
```

**What happens:**

- 🚀 Deploys N8N via Helm
- 📊 Sets up Prometheus + Grafana
- ⏰ Configures automated backups
- ✅ Validates deployment

---

### Step 4️⃣: Validate (2-3 minutes)

```bash
bash scripts/02-deployment/03-validate.sh
```

**Output:**

- ✅ 12-point health check PASSED - Ready for production
- ❌ Issues found - Fix and re-run

---

## 📊 Complete Command Sequence (Copy & Paste)

### For First Time Deployment

```bash
# 1. Verify
bash scripts/01-prerequisites/01-verify-prerequisites.sh

# 2. If verification failed, configure
bash scripts/01-prerequisites/02-configure-prerequisites.sh

# 3. Deploy (combines N8N + monitoring + backups)
bash scripts/02-deployment/01-deploy.sh deploy

# 4. Validate
bash scripts/02-deployment/03-validate.sh
```

**Total time: 20-30 minutes**

---

## 🔧 Master Orchestrator: One command with options

Instead of running each script separately, use the master:

```bash
# Check prerequisites only
bash scripts/02-deployment/01-deploy.sh verify

# Setup prerequisites only
bash scripts/02-deployment/01-deploy.sh setup

# Deploy N8N only
bash scripts/02-deployment/01-deploy.sh deploy

# Deploy everything (verify → setup → deploy → validate)
bash scripts/02-deployment/01-deploy.sh all

# Rollback to previous version
bash scripts/02-deployment/01-deploy.sh rollback

# Check current status
bash scripts/02-deployment/01-deploy.sh status
```

---

## 📚 FOLDER STRUCTURE - What's Where

```
scripts/
├── 01-prerequisites/          🔧 Run FIRST (prerequisites setup)
│   ├── 00-create-azure-infrastructure.sh  ← Optional full infra bootstrap
│   ├── 01-verify-prerequisites.sh  ← Check if ready
│   ├── 02-configure-prerequisites.sh  ← Setup if needed
│   ├── 03-setup-keyvault.sh  ← Initialize secrets
│   ├── 04-apply-security-policies.sh  ← Deploy security
│   └── 05-setup-s3-storage.sh  ← Configure S3 binary storage
│
├── 02-deployment/            🚀 Run SECOND (N8N deployment)
│   ├── 01-deploy.sh  ← MAIN SCRIPT (all options)
│   ├── 02-quick-start.sh  ← Full pipeline
│   └── 03-validate.sh  ← Health check
│
└── 03-operations/            📊 Run THIRD (monitoring & backups)
    ├── 01-setup-monitoring.sh
    ├── 02-setup-automated-backups.sh
    ├── 03-backup-database.sh
    ├── 04-restore-database.sh
    └── 05-backup-helm-values.sh

kubernetes/
├── manifests/                ☸️  Deploy configurations (in order)
│   ├── 01-keyvault-secret-provider.yaml
│   ├── 02-rbac.yaml
│   ├── 03-pod-disruption-budget.yaml
│   ├── 04-servicemonitor.yaml
│   ├── 05-prometheus-rules.yaml
│   ├── 06-grafana-dashboard.yaml
│   └── 07-alertmanager-config.yaml
│
└── policies/                 🔒 Security policies (deploy first)
    ├── 01-kyverno-policies.yaml
    ├── 02-network-deny-all.yaml
    ├── 03-network-main-pod.yaml
    └── 04-network-worker-pod.yaml

docs/
├── deployment/               📋 READ before deployment
│   └── 01-pre-deployment-checklist.md
│
├── operations/               📚 READ during operations
│   ├── 02-disaster-recovery.md
│   ├── 03-monitoring-operations.md
│   └── 04-incident-response.md
│
└── reference/                🔍 READ when troubleshooting
    └── 01-troubleshooting-guide.md
```

---

## ✅ BEFORE YOU START

Checklist (must have these):

- [ ] Azure CLI installed & authenticated: `az account show`
- [ ] kubectl configured: `kubectl cluster-info`
- [ ] Helm installed: `helm version`
- [ ] PostgreSQL server exists in Azure
- [ ] Redis cache exists in Azure
- [ ] Storage account exists in Azure
- [ ] Decide resource group name
- [ ] Decide Key Vault name
- [ ] Decide N8N hostname (e.g., n8n.example.com)
- [ ] Have admin email & password ready
- [ ] (Optional) Slack webhook for alerts

---

## 🎯 THE 3 EXECUTION PATHS

### PATH A: FASTEST (One Command)

```bash
bash scripts/02-deployment/02-quick-start.sh
```

**Time:** 20-30 min | **Automation:** High | **Control:** Low

### PATH B: SAFE (Step by Step) - RECOMMENDED FIRST TIME

```bash
bash scripts/01-prerequisites/01-verify-prerequisites.sh      # 1 min
bash scripts/01-prerequisites/02-configure-prerequisites.sh   # 5-10 min (if needed)
bash scripts/02-deployment/01-deploy.sh deploy               # 10-15 min
bash scripts/02-deployment/03-validate.sh                    # 2-3 min
```

**Time:** 20-30 min | **Automation:** Medium | **Control:** HIGH ✅

### PATH C: MASTER ORCHESTRATOR (Flexible)

```bash
bash scripts/02-deployment/01-deploy.sh all
```

**Time:** 20-30 min | **Automation:** High | **Control:** Medium

---

## 📖 WHAT TO READ & WHEN

### Before Deployment

1. This file (EXECUTION-ORDER.md) - 5 minutes
2. README.md - 10 minutes
3. docs/deployment/01-pre-deployment-checklist.md - 15 minutes

### During Deployment

Just run the scripts - they handle everything

### After Deployment

1. docs/operations/03-monitoring-operations.md - Dashboard guide
2. docs/operations/04-incident-response.md - How to handle issues
3. docs/operations/02-disaster-recovery.md - Backup & recovery

### When Issues Occur

1. docs/reference/01-troubleshooting-guide.md - 40+ solutions
2. Run: `bash scripts/02-deployment/03-validate.sh` - Health check

---

## 🔄 Expected Phases & Duration

| Phase            | Script                        | Time          | What Happens             |
| ---------------- | ----------------------------- | ------------- | ------------------------ |
| **1️⃣ Verify**    | 01-verify-prerequisites.sh    | 1 min         | Check if ready to deploy |
| **2️⃣ Configure** | 02-configure-prerequisites.sh | 5-10 min      | Setup 6 prerequisites    |
| **3️⃣ Deploy**    | 01-deploy.sh deploy           | 10-15 min     | Install N8N + monitoring |
| **4️⃣ Validate**  | 03-validate.sh                | 2-3 min       | 12-point health check    |
| **TOTAL**        |                               | **20-30 min** | **✅ DONE**              |

---

## 💡 QUICK REFERENCE

| What You Need       | Run This                                                      |
| ------------------- | ------------------------------------------------------------- |
| Check if ready      | `bash scripts/01-prerequisites/01-verify-prerequisites.sh`    |
| Setup prerequisites | `bash scripts/01-prerequisites/02-configure-prerequisites.sh` |
| Deploy everything   | `bash scripts/02-deployment/02-quick-start.sh`                |
| Deploy with control | `bash scripts/02-deployment/01-deploy.sh all`                 |
| Just deploy N8N     | `bash scripts/02-deployment/01-deploy.sh deploy`              |
| Setup monitoring    | `bash scripts/03-operations/01-setup-monitoring.sh`           |
| Setup backups       | `bash scripts/03-operations/02-setup-automated-backups.sh`    |
| Backup now          | `bash scripts/03-operations/03-backup-database.sh`            |
| Restore from backup | `bash scripts/03-operations/04-restore-database.sh`           |
| Check health        | `bash scripts/02-deployment/03-validate.sh`                   |
| Check status        | `bash scripts/02-deployment/01-deploy.sh status`              |
| Rollback version    | `bash scripts/02-deployment/01-deploy.sh rollback`            |

---

## 🎓 Understanding the 6 Prerequisites

These are automatically configured by scripts. Here's what they do:

| #   | Name           | Purpose                        | Auto-Setup         |
| --- | -------------- | ------------------------------ | ------------------ |
| 1   | **ConfigMap**  | N8N configuration values       | ✅ Full            |
| 2   | **Key Vault**  | 11 encrypted secrets           | ✅ Full            |
| 3   | **PostgreSQL** | Database for execution history | ✅ Verify + create |
| 4   | **Redis**      | Queue backend for jobs         | ✅ Verify          |
| 5   | **Storage**    | Backups + binary data          | ✅ Full            |
| 6   | **Ingress**    | Load balancer (≥2 replicas)    | ✅ Verify          |

---

## 📊 File Organization - CLEAN & CLEAR

```
✅ CLEAR NAMING
  Before: setup-azure-keyvault.sh
  After:  01-setup-keyvault.sh (in 01-prerequisites/)

✅ CLEAR ORDER
  Before: Random file names
  After:  01-verify, 02-configure, 03-setup, 04-apply

✅ CLEAR FOLDERS
  Before: All scripts in scripts/
  After:  scripts/01-prerequisites/, 02-deployment/, 03-operations/

✅ CLEAR KUBERNETES
  Before: All YAMLs flat in kubernetes/
  After:  kubernetes/manifests/ (7 numbered files)
          kubernetes/policies/ (4 numbered files)

✅ CLEAR DOCUMENTATION
  Before: Random filenames (00-PRODUCTION, 08-disaster, 09-monitoring, 11-incident, 12-troubleshooting)
  After:  docs/deployment/, docs/operations/, docs/reference/ (with sequential numbering)
```

---

## 🎯 START NOW

Choose your path:

### Fastest

```bash
bash scripts/02-deployment/02-quick-start.sh
```

### Safe (Recommended)

```bash
bash scripts/01-prerequisites/01-verify-prerequisites.sh
bash scripts/01-prerequisites/02-configure-prerequisites.sh  # if needed
bash scripts/02-deployment/01-deploy.sh deploy
bash scripts/02-deployment/03-validate.sh
```

### Master Orchestrator

```bash
bash scripts/02-deployment/01-deploy.sh all
```

---

**Questions?** Read [README.md](README.md)

**Need reference?** Read [QUICKSTART.md](QUICKSTART.md)

**Want details?** Read [00-START-HERE.md](00-START-HERE.md)
