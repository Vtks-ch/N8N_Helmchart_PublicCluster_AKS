---
modified: 2026-02-17T18:39:18.334Z
title: N8N Deployment Repo — High-Level Explanation
---

# N8N Deployment Repo — High-Level Explanation

## What this repo is (in one line)

This repo is an **automation kit** to deploy n8n to Kubernetes using Helm, with production settings, security, monitoring, and operations scripts.

---

## Why the `charts/` folder exists

Think of `charts/` as the **deployment engine parts**.

- Helm needs a chart (template package) to generate Kubernetes YAML.
- The chart defines things like Deployments, Services, Secrets, Ingress, etc.
- Your environment-specific values are then injected from `helm-values/production-values-secure.yaml`.

Without `charts/`, Helm has no templates to deploy.

---

## Why there are many files in `charts/`

Because each Kubernetes object is separate.

Examples inside chart templates:

- Deployment files (how pods run)
- Service files (how traffic reaches pods)
- Secret/ConfigMap files (settings)
- Ingress files (external access)
- Worker/Webhook variants

It looks large, but this is normal for production-grade Helm charts.

---

## What is inside your `charts/` folder specifically

### `charts/n8n/`

This is the **actual n8n chart source** used for render/lint/deploy.

### `charts/n8n-1.0.14.tgz`

This is a **packaged chart archive** (a zipped chart). It is basically the same chart in bundle form.

High-level rule:

- `charts/n8n/` → editable/readable source chart
- `charts/n8n-1.0.14.tgz` → packaged artifact/cache

---

## Super simple deployment flow

1. Scripts check prerequisites (`scripts/01-prerequisites/...`).
2. Helm reads chart templates from `charts/n8n/`.
3. Helm applies overrides from `helm-values/production-values-secure.yaml`.
4. Kubernetes resources are created/updated.
5. Validation script checks health (`scripts/02-deployment/03-validate.sh`).

---

## Folder map (very high level)

- `charts/` → Helm chart templates (deployment engine)
- `helm-values/` → environment values for the chart
- `kubernetes/manifests/` → additional direct manifests (monitoring, rbac, pdb, etc.)
- `kubernetes/policies/` → network/security policies
- `scripts/` → automation for setup/deploy/ops/backup/restore
- `docs/` → runbooks and troubleshooting
- `azure-pipelines.yml` → CI/CD pipeline definition

---

## If you want to reduce confusion

A practical approach is:

- Treat `charts/n8n/` as the primary chart location.
- Treat `.tgz` files as build/cache artifacts unless your release process explicitly needs them in Git.

(Only remove packaged artifacts if your team process confirms they are not required in source control.)
