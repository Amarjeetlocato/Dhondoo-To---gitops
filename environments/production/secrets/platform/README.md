# 🔐 `environments/production/secrets/platform` — Production Platform Secrets & Kafka Sync

> **Purpose:** This directory contains **all encrypted `SealedSecret` manifests** (plus two empty `Opaque` placeholder `Secret`s) for the microservices running in the **`platform`** namespace, alongside **`kafka-sync-job.yaml`**, an Argo CD `PostSync` Job that registers SCRAM-SHA-512 Kafka credentials and ACLs automatically.

If you read this document first and then open any YAML file inside `environments/production/secrets/platform/`, you will understand every secret, every key inside `encryptedData`, why two placeholder secrets exist, how `kustomization.yaml` aggregates them, and every single line of `kafka-sync-job.yaml`.

---

## 📑 Table of Contents
1. [Why This Folder Exists & GitOps Flow](#-1-why-this-folder-exists--gitops-flow)
2. [Complete File Inventory](#-2-complete-file-inventory)
3. [Line-by-Line Breakdown: `kustomization.yaml`](#-3-line-by-line-breakdown-kustomizationyaml)
4. [Anatomy of Platform `SealedSecret` & Placeholder `Secret` Files](#-4-anatomy-of-platform-sealedsecret--placeholder-secret-files)
5. [Secret-by-Secret Key Reference (All 19 Secrets)](#-5-secret-by-secret-key-reference-all-19-secrets)
   - [A. Shared, Gateway, Service & Firebase Secrets (11 Files)](#a-shared-gateway-service--firebase-secrets-11-files)
   - [B. Microservice Kafka SCRAM Secrets (8 Files)](#b-microservice-kafka-scram-secrets-8-files)
6. [Deep-Dive: `kafka-sync-job.yaml` (Every Property & Script Step)](#-6-deep-dive-kafka-sync-jobyaml-every-property--script-step)
7. [Production-Specific Gotchas & Architecture Notes](#-7-production-specific-gotchas--architecture-notes)
8. [Verification & Operations Commands](#-8-verification--operations-commands)

---

## 🧭 1. Why This Folder Exists & GitOps Flow

Every microservice in `platform` needs runtime credentials (MySQL DB credentials, JWT signing/verification secrets, SMTP mail credentials, Razorpay keys, Cloudflare R2 storage keys, Firebase service account JSON, and Kafka SCRAM-SHA-512 credentials).

This folder manages all of those secrets declaratively and **synchronizes Kafka users & ACLs automatically after Argo CD deploys them**:

```text
applications/production-platform-secrets.yaml (Argo CD App: production-platform-secrets)
   ├── repoURL:        https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git
   ├── targetRevision: main
   ├── path:           environments/production/secrets/platform   (THIS FOLDER)
   └── destination:    namespace: platform
          │
          ▼
1. Kustomize renders all 20 resources in kustomization.yaml into namespace: platform
          │
          ▼
2. Sealed Secrets Controller decrypts each `SealedSecret` ──► Kubernetes `Secret` objects
          │
          ▼  (Argo CD PostSync Hook runs after sync completes!)
3. Job `kafka-credentials-sync` (kafka-sync-job.yaml) starts in `platform`
   ├── Mounts all 8 `*-kafka-secret` Secrets (via optional volume mounts)
   ├── Connects to Kafka (`dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9094` / `9092`)
   └── Registers SCRAM-SHA-512 credentials + grants Topic/Group/Cluster ACLs
```

---

## 📂 2. Complete File Inventory

There are **21 YAML files** in this directory (`1` Kustomization + `17` SealedSecrets + `2` empty placeholder Secrets + `1` PostSync Job):

| Group | Files | Count |
| :--- | :--- | :---: |
| **Kustomize Index** | `kustomization.yaml` | 1 |
| **Shared / Gateway / Firebase SealedSecrets** | `common-secret.yaml`, `gateway-secret.yaml`, `notification-service-firebase-secret.yaml` | 3 |
| **Service-Specific SealedSecrets** | `billing-service-secret.yaml`, `business-operation-service-secret.yaml`, `order-service-secret.yaml`, `shop-service-secret.yaml`, `superuser-service-secret.yaml`, `user-service-secret.yaml` | 6 |
| **Empty `Opaque` Placeholder Secrets** | `chat-service-secret.yaml`, `notification-service-secret.yaml` | 2 |
| **Kafka SCRAM SealedSecrets** | `billing-service-kafka-secret.yaml`, `business-operation-service-kafka-secret.yaml`, `chat-kafka-secret.yaml`, `notification-kafka-secret.yaml`, `order-service-kafka-secret.yaml`, `shop-service-kafka-secret.yaml`, `superuser-service-kafka-secret.yaml`, `user-service-kafka-secret.yaml` | 8 |
| **Kafka Sync Hook Job** | `kafka-sync-job.yaml` | 1 |

---

## 🧩 3. Line-by-Line Breakdown: `kustomization.yaml`

File: `environments/production/secrets/platform/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: platform

resources:
  - billing-service-kafka-secret.yaml
  - billing-service-secret.yaml
  - business-operation-service-kafka-secret.yaml
  - business-operation-service-secret.yaml
  - chat-kafka-secret.yaml
  - chat-service-secret.yaml
  - common-secret.yaml
  - gateway-secret.yaml
  - notification-kafka-secret.yaml
  - notification-service-firebase-secret.yaml
  - notification-service-secret.yaml
  - order-service-kafka-secret.yaml
  - order-service-secret.yaml
  - shop-service-kafka-secret.yaml
  - shop-service-secret.yaml
  - superuser-service-kafka-secret.yaml
  - superuser-service-secret.yaml
  - user-service-kafka-secret.yaml
  - user-service-secret.yaml
  - kafka-sync-job.yaml
```

### Property Breakdown
* **`apiVersion: kustomize.config.k8s.io/v1beta1`** & **`kind: Kustomization`**: Standard Kustomize manifest telling Argo CD to run `kustomize build` on this directory.
* **`namespace: platform`**: Enforces `metadata.namespace: platform` across all 20 resources in the build.
* **`resources:`**: Explicit manifest list deployed by `production-platform-secrets`—covering all 17 `SealedSecret`s, both empty placeholder `Secret`s, and `kafka-sync-job.yaml`.

---

## 🔍 4. Anatomy of Platform `SealedSecret` & Placeholder `Secret` Files

### A. Encrypted `SealedSecret` Schema (17 files)

```yaml
---
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: <secret-name>
  namespace: platform
spec:
  encryptedData:
    <KEY_1>: <base64-kubeseal-ciphertext>
    <KEY_2>: <base64-kubeseal-ciphertext>
  template:
    metadata:
      name: <secret-name>
      namespace: platform
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `bitnami.com/v1alpha1` | Bitnami Sealed Secrets CRD API group & version. |
| **`kind`** | `SealedSecret` | Encrypted wrapper decrypted by the cluster's Sealed Secrets Controller. |
| **`metadata.name` / `namespace`** | `<secret-name>` / `platform` | Name & namespace of the `SealedSecret` (cryptographically bound to the ciphertext by `kubeseal`). |
| **`spec.encryptedData`** | Key → Ciphertext map | Each key becomes a `.data.<KEY>` entry in the decrypted Kubernetes `Secret`. |
| **`spec.template.metadata`** | `name: <secret-name>`, `namespace: platform` | Exact metadata of the final decrypted `v1/Secret` that Pods and `kafka-sync-job.yaml` consume. |

### B. Empty `Opaque` Placeholder `Secret` Schema (2 files)

Files: `chat-service-secret.yaml` and `notification-service-secret.yaml`

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: chat-service-secret
  namespace: platform
type: Opaque
stringData: {}
```

* **Why these exist without `SealedSecret`:** `environments/production/values/chat-service-values.yaml` and `notification-service-values.yaml` configure `secret.existingName: chat-service-secret` and `secret.existingName: notification-service-secret`. Helm charts mount `envFrom: secretRef: name: <existingName>` on the Pod, so Kubernetes **requires** those `Secret` objects to exist in `platform` even though neither service currently has service-specific secret keys (`stringData: {}` = empty map, zero sensitive values).

---

## 🗝️ 5. Secret-by-Secret Key Reference (All 19 Secrets)

### A. Shared, Gateway, Service & Firebase Secrets (11 Files)

| File (`Secret` Name) | Kind | Keys Inside `encryptedData` / `stringData` | Purpose & Consumers |
| :--- | :--- | :--- | :--- |
| **`common-secret.yaml`** (`common-secret`) | `SealedSecret` | • `DB_USERNAME`<br>• `DB_PASSWORD` *(from `MYSQL_PASSWORD`)*<br>• `CLOUDFLARE_R2_ACCESS_KEY_ID`<br>• `CLOUDFLARE_R2_SECRET_ACCESS_KEY`<br>• `CLOUDFLARE_R2_ACCOUNT_ID`<br>• `CLOUDFLARE_R2_BUCKET_NAME`<br>• `CLOUDFLARE_R2_PUBLIC_URL`<br>• `CLOUDFLARE_MEDIA_API_TOKEN`<br>• `CLOUDFLARE_MEDIA_API_URL` | Shared MySQL credentials + Cloudflare R2 object-storage / media API credentials injected into platform services (`secret.commonName: common-secret`). |
| **`gateway-secret.yaml`** (`gateway-secret`) | `SealedSecret` | • `JWT_ADMIN_SECRET`<br>• `JWT_USER_SECRET` | Dual JWT verification keys used by the API Gateway (`gateway`) to validate Admin/SuperUser and End-User tokens. |
| **`user-service-secret.yaml`** (`user-service-secret`) | `SealedSecret` | • `JWT_SECRET` *(from `USER_JWT_SECRET`)*<br>• `SPRING_MAIL_USERNAME`<br>• `SPRING_MAIL_PASSWORD`<br>• `SPRING_MAIL_SECONDARY_USERNAME`<br>• `SPRING_MAIL_SECONDARY_PASSWORD` | User JWT signing key plus primary and secondary Gmail/SMTP credentials for OTP & transactional emails in `user-service`. |
| **`superuser-service-secret.yaml`** (`superuser-service-secret`) | `SealedSecret` | • `JWT_SECRET` *(from `SUPERUSER_JWT_SECRET`)* | Admin JWT signing key used by `superuser-service`. |
| **`shop-service-secret.yaml`** (`shop-service-secret`) | `SealedSecret` | • `CLOUDFLARE_R2_ACCESS_KEY_ID`<br>• `CLOUDFLARE_R2_SECRET_ACCESS_KEY`<br>• `CLOUDFLARE_R2_ACCOUNT_ID`<br>• `CLOUDFLARE_R2_BUCKET_NAME`<br>• `CLOUDFLARE_R2_PUBLIC_URL`<br>• `CLOUDFLARE_MEDIA_API_TOKEN`<br>• `CLOUDFLARE_MEDIA_API_URL` | Cloudflare R2 & media upload credentials consumed by `shop-service`. |
| **`business-operation-service-secret.yaml`** (`business-operation-service-secret`) | `SealedSecret` | • `CLOUDFLARE_R2_*` (all 5 R2 keys)<br>• `CLOUDFLARE_MEDIA_API_TOKEN`, `CLOUDFLARE_MEDIA_API_URL`<br>• `KAFKA_USERNAME`, `KAFKA_PASSWORD` | Cloudflare R2/media keys plus Kafka credentials for `business-operation-service`. |
| **`billing-service-secret.yaml`** (`billing-service-secret`) | `SealedSecret` | • `RAZORPAY_KEY_ID`<br>• `RAZORPAY_KEY_SECRET`<br>• `KAFKA_USERNAME`<br>• `KAFKA_PASSWORD` | Razorpay payment gateway keys + Kafka credentials consumed by `billing-service`. |
| **`order-service-secret.yaml`** (`order-service-secret`) | `SealedSecret` | • `STATUS` *(set to `"active"`)* | Service-specific secret key (`STATUS`) mounted by `order-service`. |
| **`notification-service-firebase-secret.yaml`** (`notification-service-firebase-secret`) | `SealedSecret` | • `firebase-config.json` | Encrypted Firebase Admin SDK service-account JSON consumed by `notification-service` for FCM push notifications. |
| **`chat-service-secret.yaml`** (`chat-service-secret`) | `Secret` *(Empty)* | `{}` *(empty `stringData`)* | Placeholder `Opaque` Secret required by `chat-service-values.yaml` (`secret.existingName: chat-service-secret`). |
| **`notification-service-secret.yaml`** (`notification-service-secret`) | `Secret` *(Empty)* | `{}` *(empty `stringData`)* | Placeholder `Opaque` Secret required by `notification-service-values.yaml` (`secret.existingName: notification-service-secret`). |

### B. Microservice Kafka SCRAM Secrets (8 Files)

Every `*-kafka-secret.yaml` file decrypts into a Kubernetes `Secret` in `platform` containing the exact same **two keys**:
* **`KAFKA_USERNAME`**: SCRAM-SHA-512 Kafka client username.
* **`KAFKA_PASSWORD`**: SCRAM-SHA-512 Kafka client password.

| File (`Secret` Name) | Consuming Service | Listed in `kustomization.yaml`? | Mounted in `kafka-sync-job.yaml`? |
| :--- | :--- | :---: | :---: |
| `billing-service-kafka-secret.yaml` | `billing-service` | ✅ Yes | ✅ Yes |
| `business-operation-service-kafka-secret.yaml` | `business-operation-service` | ✅ Yes | ✅ Yes |
| `chat-kafka-secret.yaml` | `chat-service` | ✅ Yes | ✅ Yes |
| `notification-kafka-secret.yaml` | `notification-service` | ✅ Yes | ✅ Yes |
| `order-service-kafka-secret.yaml` | `order-service` | ✅ Yes | ✅ Yes |
| `shop-service-kafka-secret.yaml` | `shop-service` | ✅ Yes | ✅ Yes |
| `superuser-service-kafka-secret.yaml` | `superuser-service` | ✅ Yes | ✅ Yes |
| `user-service-kafka-secret.yaml` | `user-service` | ✅ Yes | ✅ Yes |

> **How Microservices Use These Keys:** In `environments/production/values/<service>-values.yaml`, each service injects `KAFKA_USERNAME` and `KAFKA_PASSWORD` via `valueFrom.secretKeyRef` and passes `SPRING_KAFKA_PROPERTIES_SASL_JAAS_CONFIG` with `ScramLoginModule` (`SASL_PLAINTEXT` + `SCRAM-SHA-512`).

---

## ⚙️ 6. Deep-Dive: `kafka-sync-job.yaml` (Every Property & Script Step)

File: `environments/production/secrets/platform/kafka-sync-job.yaml`

Microservices fail Kafka authentication on startup if their `KAFKA_USERNAME` / `KAFKA_PASSWORD` are not yet registered in Strimzi Kafka's SCRAM store or lack ACL permissions. `kafka-sync-job.yaml` automates this synchronization after every Argo CD sync.

### 6.1 Job Header & Argo CD Hook Annotations

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: kafka-credentials-sync
  namespace: platform
  annotations:
    argocd.argoproj.io/hook: PostSync
    argocd.argoproj.io/hook-delete-policy: HookSucceeded
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 5
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion` / `kind`** | `batch/v1` / `Job` | Standard Kubernetes one-shot Job running to completion. |
| **`metadata.name`** | `kafka-credentials-sync` | Unique Job name in `platform`. |
| **`argocd.argoproj.io/hook`** | `PostSync` | Ensures Argo CD runs this Job *after* all 19 secrets in `platform` have synced. |
| **`argocd.argoproj.io/hook-delete-policy`** | `HookSucceeded` | Deletes the Job upon completion so subsequent syncs can recreate it cleanly without hitting Kubernetes immutable-Job-spec errors. |
| **`ttlSecondsAfterFinished`** | `300` | Kubernetes TTL controller cleans up finished Job/pods after 300 seconds (5 min). |
| **`backoffLimit`** | `5` | Retries up to 5 times if Kafka isn't ready yet. |

### 6.2 Pod Spec, Image, Volumes & VolumeMounts

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`restartPolicy`** | `OnFailure` | Restarts the container on non-zero exit until `backoffLimit` is exhausted. |
| **`image`** | `quay.io/strimzi/kafka:0.45.0-kafka-3.9.0` | Official Strimzi Kafka image containing `/opt/kafka/bin/kafka-configs.sh`, `kafka-acls.sh`, and `kafka-broker-api-versions.sh`. |
| **`volumes[*].secret.optional`** | `true` | Allows the Job Pod to start even if an individual secret hasn't decrypted yet; missing folders are skipped cleanly. |
| **`volumeMounts[*].mountPath`** | `/etc/kafka-secrets/<secret-name>` | Mounts `KAFKA_USERNAME` and `KAFKA_PASSWORD` as read-only files inside `/etc/kafka-secrets/<secret-name>/`. |

### 6.3 What the Shell Script Does (Step-by-Step)

1. **Connectivity Probe (30 attempts, 2s sleep):**
   * Checks Strimzi admin listener `dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9094` first using `kafka-broker-api-versions.sh`.
   * Falls back to plain listener `dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9092` if `:9094` isn't reachable.
   * Exits `1` if neither responds within 60 seconds.
2. **Per-Secret SCRAM-SHA-512 Registration + Capturing `COMMON_PASS`:**
   * Loops over `/etc/kafka-secrets/*`, reads `KAFKA_USERNAME` and `KAFKA_PASSWORD`, and stores the first non-empty password in `COMMON_PASS`.
   * Registers/updates the user via `kafka-configs.sh --entity-type users --entity-name "$k_user" --alter --add-config "SCRAM-SHA-512=[password=$k_pass]"`.
   * Grants `Topic`, `Group`, and `Cluster` `All` ACLs for `User:$k_user`.
3. **Explicit Service-User Registration (`billing-service`, `business-operation-service`, `superuser-service`):**
   * Also explicitly loops `for svc_user in billing-service business-operation-service superuser-service` with `$COMMON_PASS` to register SCRAM-SHA-512 + ACLs for those service principals.
   * Deliberately avoids overwriting `'dhondoo-services'` (noted in the script comments, because `platform-dev` uses that username with dev credentials).
4. **Wildcard ACLs:**
   * Grants `--allow-principal "User:*" --operation All --topic "*" --group "*"` for authenticated principals.

---

## ⚠️ 7. Production-Specific Gotchas & Architecture Notes

1. **All 20 Resources Are Registered in `kustomization.yaml`:**
   Unlike Development (where 3 `*-kafka-secret.yaml` files are omitted from `kustomization.yaml`), Production's `kustomization.yaml` includes **all 8** `*-kafka-secret.yaml` files, all service secrets, both placeholder secrets, and `kafka-sync-job.yaml`.
2. **Shared Kafka Cluster Between Production & Development:**
   Both `platform` and `platform-dev` connect to `dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local`. Always keep Production's `KAFKA_USERNAME` in GitHub Environment Secrets (`environment: production`) distinct from Development's (`environment: development`) so neither environment's `kafka-sync-job` overwrites the other's SCRAM password.
3. **Strict `SealedSecret` Scope:**
   Every `SealedSecret` here is sealed for `namespace: platform` using `vars.SEALED_SECRETS_CERT`. Always use `.github/workflows/sealed-secrets.yml` to regenerate secrets—never edit `encryptedData` or `namespace` by hand.
4. **Branch Tracking (`main`):**
   `applications/production-platform-secrets.yaml` watches **`targetRevision: main`**. Commits here must be on `main` for Argo CD to sync them.

---

## 🛠️ 8. Verification & Operations Commands

```bash
# 1. Validate Kustomize build of platform secrets + kafka-sync-job locally
kubectl kustomize environments/production/secrets/platform/

# 2. Check all SealedSecrets in platform
kubectl get sealedsecrets -n platform

# 3. Check all decrypted Secrets in platform
kubectl get secrets -n platform

# 4. Inspect keys inside a decrypted secret (without revealing values)
kubectl get secret billing-service-secret -n platform -o jsonpath='{.data}' | jq 'keys'

# 5. Check logs of the Kafka sync hook job (within 300s TTL or while running)
kubectl logs -n platform job/kafka-credentials-sync
```
