# N8N on Azure AKS: Architecture & Workflow Documentation

This document provides a comprehensive, high-level overview of the n8n application deployed on Microsoft Azure Kubernetes Service (AKS). It is designed to be presented to clients and stakeholders to explain the infrastructure design, internal components, and automated deployment workflows.

---

## 1. High-Level Architecture Diagram

The architecture is built on Azure's managed Platform-as-a-Service (PaaS) capabilities combined with a robust Kubernetes-based microservices architecture. This ensures high availability, security, and enterprise-grade scalability.

```mermaid
graph TD
    %% Base styling
    classDef azure fill:#0078D4,color:white,stroke:#005ba1,stroke-width:2px;
    classDef k8s fill:#326CE5,color:white,stroke:#2653b0,stroke-width:2px;
    classDef client fill:#5cb85c,color:white,stroke:#4cae4c,stroke-width:2px;
    classDef storage fill:#ffb900,color:black,stroke:#d19800,stroke-width:2px;
    classDef security fill:#e81123,color:white,stroke:#ba0e1c,stroke-width:2px;

    Client[Client Browser / API Client]:::client -->|HTTPS| PIP[Azure Public IP / Load Balancer]:::azure
    
    subgraph Azure Cloud Environment
        PIP --> IG[NGINX Ingress Controller]:::k8s
        
        subgraph Azure Kubernetes Service - AKS
            IG -->|UI / General Traffic| N8N[n8n Main Application Node]:::k8s
            IG -->|Webhook Triggers| WH[n8n Webhook Workers]:::k8s
            
            subgraph Workload Processing
                N8N -->|Offload execution| Q[(Redis Queue)]:::storage
                WH -->|Enqueue event| Q
                WK[n8n Background Workers]:::k8s -->|Dequeue & Execute| Q
            end
            
            subgraph Telemetry & Monitoring
                PROM[Prometheus]:::k8s -->|Scrape metrics| N8N
                GRAF[Grafana]:::k8s -->|Visualize| PROM
            end
        end

        subgraph Managed PaaS Services
            N8N -->|State, Logs & Workflows| PG[(Azure Database for PostgreSQL)]:::azure
            WK -->|Read/Write executions| PG
            WH -->|Read configurations| PG
            
            N8N -->|Binary Data & Backups| BLOB[(Azure Blob Storage)]:::storage
            WK -->|Process Binary Data| BLOB

            N8N -->|Fetch Secure Secrets| KV[Azure Key Vault]:::security
        end
    end
```

### Architecture Component Breakdown

| Component | Description |
| :--- | :--- |
| **Azure Kubernetes Service (AKS)** | The core orchestrator. Hosts the n8n main application, dedicated webhook processors, and background execution workers. |
| **Azure PostgreSQL (Flexible Server)** | The primary persistent database for n8n. It stores workflows, user configurations, execution histories, and credentials. |
| **Azure Cache for Redis** | Acts as the high-speed message broker. When a workflow is triggered, it is placed in Redis so that available background workers can pick it up. |
| **Azure Storage Account** | Uses Blob containers to store binary data (attachments, large files processed in workflows) and automated database backups. Utilizes lifecycle policies to automatically age-out old backups. |
| **Azure Key Vault** | The centralized security vault. It holds 11 critical secrets (database passwords, storage keys, n8n encryption keys) preventing them from being exposed in code or plain text. |
| **NGINX Ingress Controller** | Acts as the API gateway and load balancer inside Kubernetes. It routes incoming client traffic safely to the correct n8n pods. |
| **Prometheus & Grafana** | Complete observability stack deployed alongside n8n, ensuring deep insight into memory usage, webhook traffic, and workflow execution times. |

---

## 2. Deployment Workflow Overview

The system utilizes an automated, highly-orchestrated deployment methodology, reducing human error. The deployment is broken down into three logical phases: **Prerequisites Setup**, **Application Deployment**, and **Operational Configuration**.

### 2.1 The "6 Prerequisites" Workflow
Before any application code runs, the foundational environment is validated and configured:
1. **ConfigMap Creation**: Generates the non-sensitive configurations (like the host URL, Webhook URL structure).
2. **Key Vault Initialization**: Generates and stores the `N8N_ENCRYPTION_KEY` and stores database/redis credentials.
3. **Database Verification**: Connects to the Azure PostgreSQL Flexible server and ensures the `n8n_production` database exists.
4. **Cache Verification**: Ensures the Azure Redis instance is reachable and SSL is utilized.
5. **Storage Configuration**: Creates `n8n-backups` and `n8n-binary-data` blob containers, and applies a 35-day retention lifecycle policy.
6. **Ingress Controller Verification**: Ensures an NGINX Ingress controller is active with multiple replicas for high availability.

### 2.2 The Application Deployment Workflow
Once the prerequisites pass validation, the code performs the actual deployment:
1. **Dynamic Helm Value Injection**: Reads the securely generated environment variables and injects them into the standard `n8n` Helm chart.
2. **Workload Rollout**: Pushes the webhooks, workers, and main application pods to AKS.
3. **Synchronization**: Forces the NGINX Ingress and Azure Load Balancer to synchronize, ensuring external traffic correctly hits the newly spun-up webhooks.

### 2.3 Operations & Validation Workflow
Following deployment, operational mechanisms are invoked:
1. **Monitoring Setup**: Installs Prometheus to scrape n8n container metrics and Grafana to visualize them natively on the cluster.
2. **Automated Backups**: Creates a Kubernetes `CronJob` that takes a daily snapshot of the PostgreSQL database and safely ships it to the Azure Blob Storage container.
3. **Health Validation**: Executes a 12-point automated health check across all newly deployed infrastructure to confirm absolute readiness.

---

## 3. Code Explanations: The Core Engine Scripts

The deployment process is powered by advanced bash scripts. Below is an explanation of the two most critical orchestration scripts in the codebase:

### `02-configure-prerequisites.sh`
**Purpose**: Acts as the infrastructure safety-net. It guarantees that all external Azure dependencies are perfectly wired before n8n boots up.
* **Intelligent Auto-bootstrap**: It attempts to safely query Azure using the Azure CLI (`az`). If a core resource (like Redis or Key Vault) is completely missing, the script possesses the intelligence to pause and offer an auto-bootstrap (`offer_infra_bootstrap()`) to create it dynamically.
* **Role-Based Access Control (RBAC) Self-Healing**: Setting secure secrets in Key Vault requires strict IAM permissions. The script dynamically extracts the executor's Azure AD Object ID (`extract_token_claim()`) and forcibly grants "Key Vault Secrets Officer" bounds locally if it detects access denies, then retries the operation.
* **Safety First**: It never overwrites an existing secret if it detects one, preventing accidental corruption of the `N8N_ENCRYPTION_KEY` which would permanently lock users out of their connected app credentials.

### `01-deploy.sh` (Master Orchestrator)
**Purpose**: This is the unified control plane for the deployment, offering commands like `verify`, `setup`, `deploy`, `rollback`, and `all`.
* **Fail-Safe Orchestration**: When invoked with `deploy`, it inherently runs the prerequisite verifier first. If verification fails, it seamlessly wraps into "setup" mode to auto-correct the environment before finally attempting the Helm rollout.
* **Helm Value Manipulation**: It aggressively parses `.yaml` files utilizing `awk` (`normalize_ingress_host_for_values()`) to guarantee that Ingress hostname overrides are syntactically valid in Kubernetes before Helm attempts to render the YAML templates.
* **Network Security Group (NSG) Bridging**: Directly interfaces with the Azure Cloud Fabric to patch Azure NSG Rules (`Allow-n8n-HTTP-HTTPS-StaticIP`), ensuring that the deployed static LoadBalancer IP is permitted to route traffic cleanly unhindered by default-deny security schemas.
