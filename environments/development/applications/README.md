# 📦 `environments/development/applications` — Development Argo CD Applications

> **Purpose:** This directory is the **Control Plane Registry** for the **Development (`platform-dev`)** ecosystem. Every file here defines an **Argo CD `Application`** (or aggregates them via Kustomize) so Argo CD knows **what** to deploy, **which Git branch & Helm chart** to pull from, **which values file** to inject, **which namespace** to target, and **how** to synchronize and self-heal the cluster.

If you read this document first and then open any `.yaml` file in this directory, every single key, value, path, and sync flag will be 100% clear.

---

## 📑 Table of Contents
1. [Why This Folder Exists & How It Fits in GitOps](#-1-why-this-folder-exists--how-it-fits-in-gitops)
2. [Complete File Inventory & Archetypes](#-2-complete-file-inventory--archetypes)
3. [How `kustomization.yaml` Works Here](#-3-how-kustomizationyaml-works-here)
4. [Complete Anatomy of an Argo CD `Application` YAML](#-4-complete-anatomy-of-an-argo-cd-application-yaml)
   - [`apiVersion` & `kind`](#41-apiversion--kind)
   - [`metadata` (`name`, `namespace`, `finalizers`)](#42-metadata-name-namespace-finalizers)
   - [`spec.project`](#43-specproject)
   - [`spec.source` (`repoURL`, `targetRevision`, `path`, `helm`)](#44-specsource-repourl-targetrevision-path-helm)
   - [`spec.destination` (`server`, `namespace`)](#45-specdestination-server-namespace)
   - [`spec.syncPolicy` (`automated`, `retry`, `syncOptions`)](#46-specsyncpolicy-automated-retry-syncoptions)
   - [`spec.revisionHistoryLimit`](#47-specrevisionhistorylimit)
5. [Service-by-Service Configuration Matrix](#-5-service-by-service-configuration-matrix)
6. [How Each Archetype Differs (`microservices` vs `mysql` vs `kafka` vs `monitoring`)](#-6-how-each-archetype-differs)
7. [Important Architectural Notes & Gotchas in This Repo](#-7-important-architectural-notes--gotchas-in-this-repo)
8. [Common Developer Workflows & Commands](#-8-common-developer-workflows--commands)

---

## 🧭 1. Why This Folder Exists & How It Fits in GitOps

In a GitOps architecture using the **App-of-Apps pattern**, you do **not** run `helm install` or `kubectl apply` manually for each microservice. Instead, you declare **Argo CD `Application` manifests** in Git, and Argo CD continuously reconciles the Kubernetes cluster to match them.

### End-to-End Flow

```text
1. Bootstrap Root App
   bootstrap/root-app.yaml (name: dhondoo-root)
   └── Watches: applications/ (on HEAD)
          │
          ▼
2. Environment Parent App
   applications/platform-dev.yaml (name: platform-dev)
   └── Watches: environments/development/applications (on branch: main)
          │
          ▼
3. Kustomize Aggregator (THIS FOLDER)
   environments/development/applications/kustomization.yaml
   └── Loads all 13 child Argo CD Application YAMLs into namespace: argocd
          │
          ▼
4. Child Argo CD Applications (13 Files in THIS FOLDER)
   Each *.yaml watches branch: development and deploys:
   ├── 10 Microservices ──► helm/<service> + dev values ──► namespace: platform-dev
   ├── MySQL            ──► helm/mysql + dev values     ──► namespace: database-dev
   ├── Kafka            ──► infrastructure/kafka        ──► namespace: messaging
   └── Monitoring       ──► helm/monitoring + dev values──► namespace: monitoring-dev
```

### Why Separate `applications/` From `values/`?
* **`environments/development/applications/` (This folder):** Defines *where* the Helm chart lives, *which* Git branch to track, *where* in Kubernetes to deploy, and *how* Argo CD should sync/prune/heal.
* **`environments/development/values/`:** Defines *runtime configuration* for each service (replica count, JDBC URLs, Kafka bootstrap servers, debug logging flags, resource limits).
* **`helm/<service>/`:** Defines the reusable Kubernetes resource templates (`Deployment`, `Service`, `Ingress`, `HPA`, etc.) shared across environments.

---

## 📂 2. Complete File Inventory & Archetypes

There are **14 operational YAML files** in this directory (plus this `README.md`):

| Category | File(s) | Count | Source Type | Target Namespace |
| :--- | :--- | :---: | :--- | :--- |
| **Kustomize Index** | `kustomization.yaml` | 1 | Kustomize `Kustomization` | `argocd` |
| **Platform Microservices** | `billing-service.yaml`, `business-operation-service.yaml`, `chat-service.yaml`, `gateway.yaml`, `notification-service.yaml`, `order-service.yaml`, `service-registry.yaml`, `shop-service.yaml`, `superuser-service.yaml`, `user-service.yaml` | 10 | Helm Chart (`helm/<name>`) + Dev `values` | `platform-dev` |
| **Database** | `mysql.yaml` | 1 | Helm Chart (`helm/mysql`) + Dev `values` | `database-dev` |
| **Messaging** | `kafka.yaml` | 1 | Raw / Kustomize Manifests (`infrastructure/kafka`) | `messaging` |
| **Observability** | `monitoring.yaml` | 1 | Helm Chart (`helm/monitoring`) + Advanced Sync Options | `monitoring-dev` |

---

## 🧩 3. How `kustomization.yaml` Works Here

File: `environments/development/applications/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - billing-service.yaml
  - business-operation-service.yaml
  - chat-service.yaml
  - gateway.yaml
  - kafka.yaml
  - monitoring.yaml
  - mysql.yaml
  - notification-service.yaml
  - order-service.yaml
  - service-registry.yaml
  - shop-service.yaml
  - superuser-service.yaml
  - user-service.yaml
```

### Property Breakdown
* **`apiVersion: kustomize.config.k8s.io/v1beta1`**: Specifies the Kustomize configuration schema version. When `applications/platform-dev.yaml` points Argo CD to `path: environments/development/applications`, Argo CD automatically detects `kustomization.yaml` and runs `kustomize build` on this folder instead of naively reading arbitrary files.
* **`kind: Kustomization`**: Identifies this file as a Kustomize build manifest.
* **`resources:`**: An explicit allow-list of YAML files to render and apply into the `argocd` namespace.
  * **Important:** Simply creating a new `<service>.yaml` file in this folder does **nothing** until you add `- <service>.yaml` under `resources:`.
  * **Safe Documentation:** Files like `README.md` are ignored by Kustomize unless explicitly listed in `resources:`.
  * **Auto-Deletion:** Because the parent `platform-dev` app has `prune: true`, removing a line from `resources:` tells Argo CD to delete that child `Application` from the `argocd` namespace.

---

## 🔍 4. Complete Anatomy of an Argo CD `Application` YAML

Below is a full explanation of **every single property** you will encounter inside the `.yaml` files in this folder.

### 4.1 `apiVersion` & `kind`

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `argoproj.io/v1alpha1` | Tells Kubernetes which API group (`argoproj.io`) and schema version (`v1alpha1`) defines this resource. These are Custom Resource Definitions (CRDs) installed by Argo CD—not built-in Kubernetes `apps/v1` or `v1` objects. |
| **`kind`** | `Application` | Declares an **Argo CD Application** resource. One `Application` = one logical deployment unit (one microservice, database, or stack) managed by Argo CD. |

---

### 4.2 `metadata` (`name`, `namespace`, `finalizers`)

```yaml
metadata:
  name: billing-service-dev
  namespace: argocd
  finalizers:                                  # Present in monitoring.yaml
    - resources-finalizer.argocd.argoproj.io
```

| Property | Value(s) in This Folder | Meaning & Purpose |
| :--- | :--- | :--- |
| **`metadata.name`** | `<service>-dev`, `mysql`, `kafka`, `monitoring-dev` | The unique name of the Argo CD `Application` object (what you see in the Argo CD UI and `kubectl get applications -n argocd`). Platform apps and monitoring append `-dev` so they do **not** collide with Production `Application` names in the shared `argocd` namespace. |
| **`metadata.namespace`** | `argocd` | **Why `argocd` and not `platform-dev`?** Argo CD `Application` CRDs live in the Argo CD control-plane namespace (`argocd`), where the Argo CD controller watches them. The *actual pods and services* are deployed to `spec.destination.namespace` (e.g., `platform-dev`). |
| **`metadata.finalizers`** | `resources-finalizer.argocd.argoproj.io` *(used in `monitoring.yaml`)* | Enables **cascade deletion**. Without this finalizer, deleting an Argo CD `Application` deletes only the Argo CD tracker object, leaving Kubernetes workloads running as orphans. With this finalizer, Argo CD deletes all managed child Kubernetes resources first before removing the `Application`. |

---

### 4.3 `spec.project`

```yaml
spec:
  project: default
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`spec.project`** | `default` | Assigns this application to an Argo CD **`AppProject`**. Projects act as multi-tenant security boundaries controlling which Git `repoURL`s, destination clusters/namespaces, and Kubernetes resource kinds an app is allowed to deploy. `default` is Argo CD's built-in project permitting all repositories and cluster resources. |

---

### 4.4 `spec.source` (`repoURL`, `targetRevision`, `path`, `helm`)

```yaml
  source:
    repoURL: https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git
    targetRevision: development
    path: helm/billing-service

    helm:
      releaseName: monitoring-dev              # Present in monitoring.yaml
      skipCrds: true                           # Present in monitoring.yaml
      valueFiles:
        - ../../environments/development/values/billing-service-values.yaml
```

| Property | Value(s) | Meaning & Purpose |
| :--- | :--- | :--- |
| **`repoURL`** | `https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git` | The Git repository URL containing the Helm charts, Kustomize/raw manifests, and environment values files. |
| **`targetRevision`** | `development` | The Git branch, tag, or commit SHA Argo CD polls for changes. **All 13 apps in this folder track the `development` branch**, so pushing Helm or values updates to `development` triggers automatic dev deployments without touching `main`/production. |
| **`path`** | `helm/<service>` or `infrastructure/kafka` | The directory inside `repoURL` that Argo CD renders and deploys. If the directory has a `Chart.yaml`, Argo CD uses **Helm**; if it has `kustomization.yaml`, it uses **Kustomize**; otherwise it applies plain YAML manifests. |
| **`helm.valueFiles`** | `../../environments/development/values/<name>-values.yaml` | Environment-specific Helm values overrides passed on top of `helm/<service>/values.yaml`. **Why `../../`?** Argo CD resolves `valueFiles` **relative to `source.path`** (`helm/<service>` is 2 folders deep from the repo root, so `../../` navigates back to the repository root before entering `environments/development/values/`). |
| **`helm.releaseName`** | `monitoring-dev` *(used in `monitoring.yaml`)* | Explicitly sets Helm's `{{ .Release.Name }}`. Useful for charts like Prometheus/Grafana where service names, secret names, and selector labels derive from the release name. |
| **`helm.skipCrds`** | `true` *(used in `monitoring.yaml`)* | Tells Helm **not** to install `crds/` bundled inside the chart (`helm/monitoring`). Prevents conflicts or failures when CRDs (like `ServiceMonitor`, `PrometheusRule`, `Alertmanager`) are already installed cluster-wide or managed by a separate operator. |

---

### 4.5 `spec.destination` (`server`, `namespace`)

```yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: platform-dev
```

| Property | Value(s) | Meaning & Purpose |
| :--- | :--- | :--- |
| **`server`** | `https://kubernetes.default.svc` | The Kubernetes API server endpoint of the target cluster. `https://kubernetes.default.svc` is the standard internal DNS address meaning *"deploy into the same cluster where Argo CD is running"*. |
| **`namespace`** | `platform-dev` / `database-dev` / `messaging` / `monitoring-dev` | The target Kubernetes namespace where the rendered Pods, Deployments, Services, ConfigMaps, and Secrets will be created. |

---

### 4.6 `spec.syncPolicy` (`automated`, `retry`, `syncOptions`)

```yaml
  syncPolicy:
    automated:
      prune: true
      selfHeal: true

    retry:                                     # Present in monitoring.yaml
      limit: 5
      backoff:
        duration: 30s
        factor: 2
        maxDuration: 10m

    syncOptions:
      - CreateNamespace=true
      - PruneLast=true                         # Present in monitoring.yaml
      - ServerSideApply=true                   # Present in monitoring.yaml
      - DisableClientSideApplyMigration=true   # Present in monitoring.yaml
      - ApplyOutOfSyncOnly=true                # Present in monitoring.yaml
```

#### `automated` (Continuous GitOps Reconciliation)
| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`prune`** | `true` | If a Kubernetes resource (e.g., an old Service, Deployment, or ConfigMap) is removed from Git/Helm templates, Argo CD automatically **deletes** it from the live cluster so stale resources don't linger. |
| **`selfHeal`** | `true` | If someone manually modifies or deletes a live resource using `kubectl edit`, `kubectl scale`, or `kubectl delete`, Argo CD detects the drift and automatically **reverts** the cluster back to Git's state. |

#### `retry` (Automatic Failure Recovery — used in `monitoring.yaml`)
| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`limit`** | `5` | Maximum number of automatic retry attempts if a sync operation fails (e.g., transient webhook error or API timeout). |
| **`backoff.duration`** | `30s` | Wait time before the **first** retry. |
| **`backoff.factor`** | `2` | Multiplier applied on each subsequent retry (`30s` → `60s` → `120s` → `240s` → `480s`). |
| **`backoff.maxDuration`** | `10m` | Upper cap on the wait interval between retries. |

#### `syncOptions` (Fine-Grained Apply Behavior)
| Option | Used In | Meaning & Purpose |
| :--- | :--- | :--- |
| **`CreateNamespace=true`** | All 13 apps | Automatically creates the `destination.namespace` (e.g., `platform-dev`, `database-dev`) if it does not already exist in the cluster. |
| **`PruneLast=true`** | `monitoring.yaml` | Delays deleting old/removed resources until **after** all new/updated resources in the sync wave have been applied and become healthy. Prevents downtime during upgrades. |
| **`ServerSideApply=true`** | `monitoring.yaml` | Uses Kubernetes **Server-Side Apply (SSA)** instead of client-side `kubectl apply`. Critical for large Prometheus/Grafana CRDs and ConfigMaps that exceed Kubernetes' 262,144-byte `last-applied-configuration` annotation limit. |
| **`DisableClientSideApplyMigration=true`** | `monitoring.yaml` | Prevents Argo CD from automatically migrating legacy client-side field ownership annotations when switching to Server-Side Apply, avoiding unnecessary field conflicts on large charts. |
| **`ApplyOutOfSyncOnly=true`** | `monitoring.yaml` | Tells Argo CD to apply **only** the manifests detected as `OutOfSync`, rather than re-applying every unchanged resource in the monitoring stack. Reduces Kubernetes API server load and speeds up syncs. |

---

### 4.7 `spec.revisionHistoryLimit`

```yaml
  revisionHistoryLimit: 10                     # Present in monitoring.yaml
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`revisionHistoryLimit`** | `10` | Number of historical deployment revisions Argo CD retains in the Application's `.status.history` for rollbacks and audit trails (default in Argo CD is `10`; explicitly pinned in `monitoring.yaml`). |

---

## 📊 5. Service-by-Service Configuration Matrix

| File | `metadata.name` | `source.path` | `helm.valueFiles` | `destination.namespace` | Special Flags |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `billing-service.yaml` | `billing-service-dev` | `helm/billing-service` | `../../environments/development/values/billing-service-values.yaml` | `platform-dev` | Standard |
| `business-operation-service.yaml` | `business-operation-service-dev` | `helm/business-operation-service` | `../../environments/development/values/business-operation-service-values.yaml` | `platform-dev` | Standard |
| `chat-service.yaml` | `chat-service-dev` | `helm/chat-service` | `../../environments/development/values/chat-service-values.yaml` | `platform-dev` | Standard |
| `gateway.yaml` | `gateway-dev` | `helm/gateway` | `../../environments/development/values/gateway-values.yaml` | `platform-dev` | Standard |
| `notification-service.yaml` | `notification-service-dev` | `helm/notification-service` | `../../environments/development/values/notification-service-values.yaml` | `platform-dev` | Standard |
| `order-service.yaml` | `order-service-dev` | `helm/order-service` | `../../environments/development/values/order-service-values.yaml` | `platform-dev` | Standard |
| `service-registry.yaml` | `service-registry-dev` | `helm/service-registry` | `../../environments/development/values/service-registry-values.yaml` | `platform-dev` | Standard |
| `shop-service.yaml` | `shop-service-dev` | `helm/shop-service` | `../../environments/development/values/shop-service-values.yaml` | `platform-dev` | Standard |
| `superuser-service.yaml` | `superuser-service-dev` | `helm/superuser-service` | `../../environments/development/values/superuser-service-values.yaml` | `platform-dev` | Standard |
| `user-service.yaml` | `user-service-dev` | `helm/user-service` | `../../environments/development/values/user-service-values.yaml` | `platform-dev` | Standard |
| `mysql.yaml` | `mysql` | `helm/mysql` | `../../environments/development/values/mysql-values.yaml` | `database-dev` | Dedicated DB namespace |
| `kafka.yaml` | `kafka` | `infrastructure/kafka` | *(None — non-Helm)* | `messaging` | Plain/Kustomize manifests |
| `monitoring.yaml` | `monitoring-dev` | `helm/monitoring` | `../../environments/development/values/monitoring-values.yaml` | `monitoring-dev` | Finalizer, `releaseName`, `skipCrds`, `retry`, SSA `syncOptions`, `revisionHistoryLimit` |

---

## 🔍 6. How Each Archetype Differs

1. **Standard Microservices (10 files):**
   All 10 Spring Boot microservices share an identical structure. Their charts (`helm/<service>`) depend on the shared parent chart `helm/common` (`dhondoo-common-1.0.0.tgz`), and only their `values` file changes (`../../environments/development/values/<service>-values.yaml`).
2. **MySQL (`mysql.yaml`):**
   Uses Helm (`helm/mysql`), but deploys into **`database-dev`** instead of `platform-dev` to keep database storage, PVCs, and network policies isolated from application pods.
3. **Kafka (`kafka.yaml`):**
   Has **no `helm:` block** because `infrastructure/kafka` contains Strimzi CRDs (`Kafka`, `KafkaNodePool`, `KafkaTopic`, `KafkaUser`) managed as Kubernetes manifests rather than a Helm chart. Deploys into **`messaging`**.
4. **Monitoring (`monitoring.yaml`):**
   Uses advanced Argo CD lifecycle settings because `kube-prometheus-stack` / Prometheus Operator charts ship very large manifests and CRDs:
   * `skipCrds: true` avoids CRD bloat/conflicts.
   * `ServerSideApply=true` + `DisableClientSideApplyMigration=true` prevents annotation-size errors on huge templates.
   * `ApplyOutOfSyncOnly=true` + `PruneLast=true` keeps upgrades fast and safe.
   * `retry` handles transient startup/webhook timing issues automatically.
   * `resources-finalizer.argocd.argoproj.io` ensures clean full teardown if `monitoring-dev` is deleted.

---

## ⚠️ 7. Important Architectural Notes & Gotchas in This Repo

1. **Two-Branch Lookup (`main` vs `development`):**
   * The parent App-of-Apps manifest (`applications/platform-dev.yaml`) tracks **`targetRevision: main`** for `path: environments/development/applications`.
   * Each individual file *inside* this directory tracks **`targetRevision: development`** for its Helm chart & values.
   * **What this means in practice:**
     * Updating runtime config in `environments/development/values/*.yaml` or `helm/*` takes effect immediately when pushed to the **`development`** branch.
     * Adding, removing, or editing an Argo CD `Application` file in **this folder** (`environments/development/applications/`) must be present on **`main`** for `platform-dev` to pick it up.
2. **Active `kustomization.yaml` vs Parent `environments/development/kustomization.yaml`:**
   * `applications/platform-dev.yaml` points directly to **`environments/development/applications`**, so **`environments/development/applications/kustomization.yaml`** (which includes all **13** apps) is the active entrypoint.
   * Note that `environments/development/kustomization.yaml` only lists 10 apps (it currently omits `billing-service.yaml`, `business-operation-service.yaml`, and `monitoring.yaml`). Always register new dev apps in `environments/development/applications/kustomization.yaml`.
3. **Naming Consistency (`mysql` & `kafka`):**
   * Platform services and monitoring use the `-dev` suffix (`<service>-dev`, `monitoring-dev`) in `metadata.name`, whereas `mysql.yaml` uses `mysql` and `kafka.yaml` uses `kafka`. Keep this in mind when running `argocd app` or `kubectl` commands, and ensure Production doesn't collide with `mysql` or `kafka` in the `argocd` namespace.

---

## 🛠️ 8. Common Developer Workflows & Commands

### Inspecting Registered Dev Applications in Kubernetes
```bash
# List all Argo CD Application objects in the control-plane namespace
kubectl get applications -n argocd

# Check detailed sync & health status of a specific dev app
kubectl describe application billing-service-dev -n argocd
```

### Testing Kustomize Build Locally Before Pushing
```bash
# Verify that kustomization.yaml renders cleanly with no YAML syntax errors
kubectl kustomize environments/development/applications/
```

### Testing Helm Chart Rendering Locally (Exactly How Argo CD Renders It)
```bash
# Simulate how billing-service.yaml renders helm/billing-service with dev values
helm template billing-service-dev helm/billing-service \
  -n platform-dev \
  -f environments/development/values/billing-service-values.yaml
```

### Adding a New Development Microservice
1. Create `<new-service>.yaml` in this folder (`environments/development/applications/<new-service>.yaml`) using `billing-service.yaml` as a template.
2. Set `metadata.name: <new-service>-dev`, `source.path: helm/<new-service>`, and `helm.valueFiles: [../../environments/development/values/<new-service>-values.yaml]`.
3. Add `- <new-service>.yaml` under `resources:` in `environments/development/applications/kustomization.yaml`.
4. Ensure `helm/<new-service>/` and `environments/development/values/<new-service>-values.yaml` exist on the `development` branch, and merge this folder's changes to `main`.

### Temporarily Removing / Disabling a Service
1. Remove `- <service>.yaml` from `environments/development/applications/kustomization.yaml` (and optionally delete the file).
2. Because `platform-dev` and child apps have `prune: true`, Argo CD will automatically remove the child `Application` and clean up its pods/services from `platform-dev`. *(Note: `replicaCount: 0` in `environments/development/values/<service>-values.yaml` is preferred if you only want to scale pods down while keeping the Ingress/Service intact.)*
