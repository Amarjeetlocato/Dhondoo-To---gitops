# 🏛️ Dhondoo Platform GitOps Architecture & Complete System Documentation

> **Document Version:** 1.0.0
> **Target Repository:** `Dhondoo-To---gitops`
> **Core Stack:** Argo CD, Helm, Kustomize, Strimzi Kafka, Bitnami Sealed Secrets, Prometheus & Alertmanager, MySQL, Cloudflare R2.

---

## 📑 Table of Contents
1. [Executive Summary & GitOps Philosophy](#1-executive-summary--gitops-philosophy)
2. [Complete Repository Directory Structure & File Inventory](#2-complete-repository-directory-structure--file-inventory)
3. [System Architecture & Component Interconnection Flow](#3-system-architecture--component-interconnection-flow)
4. [Environment Segregation (`development` vs `production`)](#4-environment-segregation-development-vs-production)
5. [Secrets Management Pipeline (Sealed Secrets)](#5-secrets-management-pipeline-sealed-secrets)
6. [Database Architecture, Isolation & Cloudflare R2 Backups](#6-database-architecture-isolation-&-cloudflare-r2-backups)
7. [Monitoring, Alerting (Gmail/Telegram) & Logging Standard](#7-monitoring-alerting-gmailtelegram--logging-standard)
8. [Quick-Reference Troubleshooting & Operations Runbook](#8-quick-reference-troubleshooting--operations-runbook)
9. [Deep-Dive: The `environments/` Folder Architecture, Tree Graph & File Analysis](#9-deep-dive-the-environments-folder-architecture-tree-graph--file-analysis)

---

## 1. Executive Summary & GitOps Philosophy

The **Dhondoo Platform GitOps** repository is the single source of truth for all infrastructure, microservices deployment, secrets, networking policies, and continuous delivery across the entire Dhondoo microservices ecosystem.

### Key Principles:
* **Declarative Infrastructure:** Everything (namespaces, deployments, ingress, databases, Kafka topics) is defined as code in Git.
* **Argo CD Continuous Delivery:** Argo CD continuously monitors this repository and synchronizes the live Kubernetes cluster state with the desired state in Git.
* **App-of-Apps Pattern:** The root application (`bootstrap/root-app.yaml`) automatically bootstraps and manages all downstream infrastructure and platform applications.
* **Environment Isolation:** Strict separation between `development` (`platform-dev`) and `production` (`platform`) environments with dedicated configuration values and database schemas.

---

## 2. Complete Repository Directory Structure & File Inventory

```
.
├── bootstrap/                        # Argo CD Root Application Bootstrap
│   └── root-app.yaml                 # App-of-Apps entrypoint pointing to environments/
├── applications/                     # Global Argo CD Application definitions
│   ├── platform.yaml
│   ├── infrastructure.yaml
│   ├── kafka-operator.yaml
│   ├── kafka-cluster.yaml
│   ├── monitoring.yaml
│   └── sealed-secrets.yaml
├── helm/                             # Reusable Helm Charts
│   ├── common/                       # Parent Reusable Helm Chart (v1.0.0)
│   │   ├── templates/                # Standardized templates (_deployment.tpl, _service.tpl, _ingress.tpl, etc.)
│   │   ├── Chart.yaml
│   │   └── values.yaml
│   ├── gateway/                      # API Gateway Chart
│   ├── user-service/                 # User & Auth Service Chart
│   ├── chat-service/                 # Chat Service Chart
│   ├── shop-service/                 # Shop Service Chart
│   ├── order-service/                # Order Service Chart
│   ├── billing-service/              # Billing Service Chart
│   ├── business-operation-service/   # Business Operation Service Chart
│   ├── notification-service/         # Notification Service Chart
│   ├── superuser-service/            # Admin Service Chart
│   ├── service-registry/             # Eureka Service Registry Chart
│   ├── mysql/                        # Centralized MySQL Database Chart
│   └── monitoring/                   # Prometheus Stack Chart
├── environments/                     # Environment Overrides & Argo CD Apps
│   ├── development/                  # Development Environment
│   │   ├── applications/             # Dev Argo CD app manifests (gateway.yaml, mysql.yaml, etc.)
│   │   ├── values/                   # Dev values overrides with DEBUG logging enabled
│   │   └── secrets/                  # Dev sealed secrets & Kafka sync jobs
│   └── production/                   # Production Environment (3 Replicas, HPA, PDB)
│       ├── applications/             # Prod Argo CD app manifests
│       └── values/                   # Prod values overrides with INFO logging & show-sql=false
├── infrastructure/                   # Core Cluster-Level Infrastructure
│   ├── kafka/                        # Strimzi Kafka cluster, NodePools, Users & Topics (Chat, Order, Shop, User, Billing, etc.)
│   ├── monitoring/                   # PrometheusRules, Grafana dashboards, Alertmanager Gmail/Telegram configs
│   └── namespaces/                   # Cluster Namespaces, NetworkPolicies, ResourceQuotas, Storage Backups
└── .github/workflows/                # Automated CI/CD Pipelines
    ├── gitops-sync.yml               # Auto-sync image tags on release
    ├── sealed-secrets.yml            # Encrypt raw secrets using kubeseal
    └── production-validation.yml     # Helm template & manifest dry-run validation
```

---

## 3. System Architecture & Component Interconnection Flow

```
                               ┌─────────────────────────┐
                               │ GitHub Repository (Git) │
                               └────────────┬────────────┘
                                            │ GitOps Sync
                                            ▼
                               ┌─────────────────────────┐
                               │   Argo CD Controller    │
                               │  (bootstrap/root-app)   │
                               └────────────┬────────────┘
                                            │
         ┌──────────────────────────────────┼──────────────────────────────────┐
         ▼                                  ▼                                  ▼
┌──────────────────┐               ┌──────────────────┐               ┌──────────────────┐
│  Infrastructure  │               │ Strimzi Kafka    │               │  Platform Apps   │
│ Namespaces/Quota │               │ Message Broker   │               │ (10 Microservices)│
└──────────────────┘               └──────────────────┘               └────────┬─────────┘
                                                                               │
                                                                               ▼
                                                                      ┌──────────────────┐
                                                                      │ Centralized MySQL│
                                                                      │ (Isolated Schemas)│
                                                                      └──────────────────┘
```

### Connection Details:
1. **Service Discovery:** All microservices register themselves with **Eureka Service Registry (`service-registry`)** on startup.
2. **API Routing:** **Gateway** acts as the single entrypoint (`api.dhondooto.com`), routing incoming requests to respective microservices using Spring Cloud Gateway dynamic load balancing (`lb://SHOP-SERVICE`, `lb://ORDERSERVICE`, etc.).
3. **Event-Driven Messaging:** Microservices communicate asynchronously via **Strimzi Kafka Cluster** using SCRAM-SHA-512 authentication.
4. **Database Storage:** All services connect to a centralized MySQL instance (`mysql.database-dev.svc.cluster.local:3306`), maintaining 100% schema isolation between Production (`platform`) and Development (`platform-dev`).

---

## 4. Environment Segregation & Git Branching Strategy (`development` vs `production`)

| Feature | Development (`platform-dev`) | Production (`platform`) |
| :--- | :--- | :--- |
| **Git Branch / Revision** | `targetRevision: development` | `targetRevision: main` |
| **Target Namespace** | `platform-dev` | `platform` |
| **Replica Count** | 1 (Scales down when idle) | 3 Replicas (High Availability) |
| **Autoscaling (HPA)** | Disabled | Enabled (CPU > 80%, Memory > 85%) |
| **Pod Disruption Budget** | None | Enabled (`minAvailable: 2`) |
| **Logging Level (`root`)** | `INFO` | `INFO` |
| **Component Logging** | `DEBUG` (`logging.level.com.whoami=DEBUG`) | `INFO` (`logging.level.com.whoami=INFO`) |
| **Hibernate SQL Debug** | Enabled (`spring.jpa.show-sql=true`) | Disabled (`spring.jpa.show-sql=false`) |
| **Databases** | `dev_user`, `dev_shop`, `dev_order`, etc. | `user`, `shop`, `order`, etc. |

---

## 5. Secrets Management Pipeline (Sealed Secrets)

Sensitive configurations (database passwords, JWT secrets, Firebase keys, Kafka credentials) are securely stored in Git using **Bitnami Sealed Secrets**:
1. Raw secrets are encrypted into `SealedSecret` custom resources using `kubeseal` and the cluster's public certificate (`sealed-secrets-public-cert.pem`).
2. Sealed secrets are safely committed into `infrastructure/namespaces/secrets/` or `environments/development/secrets/`.
3. Argo CD deploys the encrypted `SealedSecret` to Kubernetes.
4. The **Sealed Secrets Controller** inside the cluster decrypts them into standard Kubernetes `Secret` objects at runtime.

---

## 6. Database Architecture, Isolation & Cloudflare R2 Backups

* **Schema Isolation:** Production and development share the same MySQL pod but use completely separate schemas (e.g., `user` vs `dev_user`, `shop` vs `dev_shop`).
* **Automated Daily Backups:** A Kubernetes CronJob (`mysql-daily-backup`) runs every day at **02:00 AM UTC (07:30 AM IST)**.
  * Takes a full compressed SQL dump (`.sql.gz`).
  * Retains 7-day rolling backups locally (`mysql-backup-pvc`).
  * Uploads an offsite copy to the **Cloudflare R2** bucket (`development/Backup/`).
* **Disaster Recovery Sandbox:** Backups can be safely restored into an isolated test sandbox (`test_restore_sandbox`) without touching live production databases.

---

## 7. Monitoring, Alerting (Gmail/Telegram) & Logging Standard

### Monitoring Stack:
* **Prometheus Operator & Grafana:** Collects container metrics, JVM heap usage, and resource consumption.
* **Alertmanager:** Sends critical alerts to **Telegram (`@dhondooto_bot`)** and **Gmail (`dhondooto@gmail.com`)** for:
  * Pod crash loops (`DhondooPodCrashLooping`)
  * High CPU / Memory usage (>85%)
  * Database or backup failures (`DhondooMySQLBackupFailed`)

### Safe Live Logging Standard (`watch` Method):
To prevent `too many open files` (`fsnotify watcher`) errors during continuous streaming, use the safe polling method:
```bash
watch -n 5 "kubectl logs -n platform-dev deployment/notification-service-dev-notification-service --tail=50"
```

---

## 8. Quick-Reference Troubleshooting & Operations Runbook

| Issue / Scenario | Command / Resolution |
| :--- | :--- |
| **Check Dev Pods** | `kubectl get pods -n platform-dev` |
| **Check Prod Pods** | `kubectl get pods -n platform` |
| **Stream Dev Service Logs** | `watch -n 5 "kubectl logs -n platform-dev deployment/<service-name> --tail=50"` |
| **Check MySQL Connection** | `kubectl exec -it -n database-dev pod/mysql-... -- mysql -u root -p` |
| **Trigger Manual Backup** | `kubectl create job --from=cronjob/mysql-daily-backup manual-backup -n database-dev` |

---

## 9. Deep-Dive: The `environments/` Folder Architecture, Tree Graph & File Analysis

The `environments/` directory is the core of multi-environment management in GitOps. It contains separate manifests and values for **Development (`platform-dev`)** and **Production (`platform`)**.

### 🌲 `environments/` Directory Tree Graph
```
environments/
├── development/                      # Development Environment Configuration
│   ├── kustomization.yaml            # Kustomize manifest aggregating all dev applications
│   ├── applications/                 # Argo CD Application manifests for dev services
│   │   ├── kustomization.yaml
│   │   ├── gateway.yaml              # Argo CD app for API Gateway (dev namespace)
│   │   ├── mysql.yaml                # Argo CD app for MySQL (database-dev namespace)
│   │   ├── kafka.yaml                # Argo CD app for Kafka (messaging namespace)
│   │   ├── chat-service.yaml         # Argo CD app for Chat Service
│   │   ├── shop-service.yaml         # Argo CD app for Shop Service
│   │   ├── user-service.yaml         # Argo CD app for User Service
│   │   ├── order-service.yaml        # Argo CD app for Order Service
│   │   ├── billing-service.yaml      # Argo CD app for Billing Service
│   │   ├── business-operation-service.yaml # Argo CD app for Business Operation Service
│   │   ├── notification-service.yaml # Argo CD app for Notification Service
│   │   ├── superuser-service.yaml    # Argo CD app for SuperUser Service
│   │   ├── service-registry.yaml     # Argo CD app for Eureka Service Registry
│   │   └── monitoring.yaml           # Argo CD app for Prometheus Monitoring
│   ├── values/                       # Helm chart values overrides for dev services
│   │   ├── gateway-values.yaml       # Dev configuration with DEBUG logs & 1 replica
│   │   ├── mysql-values.yaml         # Dev PVC (10Gi) & credentials configuration
│   │   ├── kafka-values.yaml         # Dev Strimzi Kafka cluster values
│   │   ├── chat-service-values.yaml
│   │   ├── shop-service-values.yaml
│   │   ├── user-service-values.yaml
│   │   ├── order-service-values.yaml
│   │   ├── billing-service-values.yaml
│   │   ├── business-operation-service-values.yaml
│   │   ├── notification-service-values.yaml
│   │   ├── superuser-service-values.yaml
│   │   ├── service-registry-values.yaml
│   │   └── monitoring-values.yaml
│   └── secrets/                      # Development sealed secrets & sync jobs
│       ├── kustomization.yaml
│       ├── database/                 # MySQL sealed secrets (`mysql-secret.yaml`)
│       └── platform/                 # Microservice secrets, Kafka secrets, Firebase keys, sync jobs
└── production/                       # Production Environment Configuration
    ├── kustomization.yaml            # Kustomize manifest aggregating all prod applications
    ├── applications/                 # Argo CD Application manifests for prod services
    │   ├── kustomization.yaml
    │   ├── gateway.yaml              # Argo CD app targeting `platform` namespace
    │   ├── mysql.yaml
    │   ├── chat-service.yaml         # Prod app (3 replicas, HPA, PDB)
    │   ├── shop-service.yaml
    │   ├── user-service.yaml
    │   ├── order-service.yaml
    │   ├── billing-service.yaml
    │   ├── business-operation-service.yaml
    │   ├── notification-service.yaml
    │   ├── superuser-service.yaml
    │   ├── service-registry.yaml
    │   └── monitoring.yaml
    └── values/                       # Helm chart values overrides for production
        ├── gateway-values.yaml       # Prod configuration (3 replicas, HPA, PDB, INFO logs)
        ├── mysql-values.yaml         # Prod persistent volume & backup policy
        ├── chat-service-values.yaml
        ├── shop-service-values.yaml
        ├── user-service-values.yaml
        ├── order-service-values.yaml
        ├── billing-service-values.yaml
        ├── business-operation-service-values.yaml
        ├── notification-service-values.yaml
        ├── superuser-service-values.yaml
        ├── service-registry-values.yaml
        └── monitoring-values.yaml
```

---

### 🔍 Detailed File-by-File Breakdown & Purpose

#### 1. `environments/development/applications/` & `environments/production/applications/`
* **Purpose & How It Works:** These files define individual Argo CD `Application` custom resources (CRDs). Instead of managing deployments manually via `kubectl apply`, Argo CD reads these YAML manifests and acts as the continuous delivery engine.
* **Key Annotations & Configuration Inside App Manifests:**
  * **`source.path`**: Points to the local Helm chart directory in the repository (e.g., `helm/shop-service`).
  * **`source.helm.valueFiles`**: Specifies which environment-specific values override file to feed into the Helm chart (e.g., `../../environments/development/values/shop-service-values.yaml`).
  * **`destination.namespace`**: Tells Argo CD where to deploy the resources (`platform-dev` for development, `platform` for production).
  * **`syncPolicy.automated`**: Ensures zero manual intervention. When a new image tag or git commit is pushed, Argo CD automatically applies it (`prune: true` deletes resources removed from git, `selfHeal: true` reverts manual cluster changes made outside of Git).

#### 2. `environments/development/values/` & `environments/production/values/`
* **Purpose & How It Works:** These Helm `values.yaml` files provide environment-specific parameters to the parent Helm chart (`helm/common`). They customize resource sizing, environment variables, and behavior without duplicating Helm templates.
* **Deep-Dive into Configuration Differences:**
  * **Replicas & High Availability:** Development sets `replicaCount: 1` (or 0 when idle to save cluster compute), while Production enforces `replicaCount: 3` across multiple worker nodes.
  * **Autoscaling (HPA) & PDB:** Production enables Horizontal Pod Autoscalers (scaling up when CPU > 80%) and Pod Disruption Budgets (`minAvailable: 2`) to guarantee zero downtime during cluster maintenance.
  * **Dynamic Logging & SQL Injection:** Development injects environment variables (`LOGGING_LEVEL_COM_WHOAMI=DEBUG`, `SPRING_JPA_SHOW_SQL=true`) so developers can trace every execution and Hibernate SQL query in real-time. Production sets them to `INFO` and `false` to maintain high performance and clean logs.

#### 3. `environments/development/secrets/` (The Core Secrets Pipeline)
* **Purpose & Why It Exists:** Storing plain-text database passwords, JWT tokens, Firebase service account keys, and Kafka credentials in Git is a major security risk. This folder solves that problem using **Bitnami Sealed Secrets**.
* **How the Secrets Pipeline Works (Step-by-Step):**
  1. **Encryption (`kubeseal`):** A developer takes a standard Kubernetes `Secret` YAML, encrypts it locally using the cluster's public certificate (`sealed-secrets-public-cert.pem`), and generates a `SealedSecret` custom resource.
  2. **Safe Commit to Git:** Only the encrypted `SealedSecret` YAML is committed into `environments/development/secrets/` (e.g., `database/mysql-secret.yaml` and `platform/shop-service-secret.yaml`). Anyone can read the Git repo safely because the data is ciphertext.
  3. **Cluster Decryption:** Argo CD deploys the encrypted `SealedSecret` into the Kubernetes cluster. The **Bitnami Sealed Secrets Controller** running inside the cluster holds the private key and automatically decrypts it into a standard Kubernetes `Secret` object.
* **Breakdown of Initialization & Sync Jobs (`kafka-sync-job.yaml`, `sync-mysql.sh`):**
  * **Why They Exist:** Microservices require Kafka topics, user credentials, and database schemas to exist *before* they start up, otherwise they crash on boot due to connection refused errors.
  * **`kafka-sync-job.yaml` & `sync-mysql.sh`**: These Kubernetes `Job` resources execute initialization scripts immediately after secrets and configs are deployed. They automatically register Kafka ACLs, synchronize database secrets, and verify connectivity before Argo CD unleashes the main microservice deployments.
