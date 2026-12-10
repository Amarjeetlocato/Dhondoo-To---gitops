# 🔐 `environments/development/secrets/platform` — Development Platform Secrets & Kafka Sync

> **Purpose:** This directory contains **all encrypted `SealedSecret` manifests** for the microservices in the **`platform-dev`** namespace, plus the **`kafka-sync-job.yaml` Argo CD `PostSync` Job** that registers those Kafka credentials and ACLs on the Strimzi Kafka cluster automatically.

If you read this document first and then open any YAML file in `environments/development/secrets/platform/`, you will understand every secret, every key inside `encryptedData`, how `kustomization.yaml` aggregates them, and every single line of `kafka-sync-job.yaml`.

---

## 📑 Table of Contents
1. [Why This Folder Exists & GitOps Flow](#-1-why-this-folder-exists--gitops-flow)
2. [Complete File Inventory](#-2-complete-file-inventory)
3. [Line-by-Line Breakdown: `kustomization.yaml`](#-3-line-by-line-breakdown-kustomizationyaml)
4. [Anatomy of Platform `SealedSecret` Files](#-4-anatomy-of-platform-sealedsecret-files)
5. [Secret-by-Secret Key Reference (All 17 Secrets)](#-5-secret-by-secret-key-reference-all-17-secrets)
   - [A. Shared, Gateway, Service & Firebase Secrets (9 Files)](#a-shared-gateway-service--firebase-secrets-9-files)
   - [B. Microservice Kafka SCRAM Secrets (8 Files)](#b-microservice-kafka-scram-secrets-8-files)
6. [Deep-Dive: `kafka-sync-job.yaml` (Every Property & Script Step)](#-6-deep-dive-kafka-sync-jobyaml-every-property--script-step)
7. [Important Observations & Gotchas in This Folder](#-7-important-observations--gotchas-in-this-folder)
8. [Verification & Operations Commands](#-8-verification--operations-commands)

---

## 🧭 1. Why This Folder Exists & GitOps Flow

Every microservice in `platform-dev` needs runtime secrets (database credentials, JWT signing keys, SMTP passwords, Razorpay API keys, Cloudflare R2 storage keys, Firebase credentials, and Kafka SCRAM-SHA-512 credentials).

This folder manages all of those secrets declaratively in one place, and **synchronizes Kafka users/ACLs immediately after Argo CD deploys them**:

```text
applications/development-platform-secrets.yaml (Argo CD App: development-platform-secrets)
   ├── repoURL:        https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git
   ├── targetRevision: main
   ├── path:           environments/development/secrets/platform   (THIS FOLDER)
   └── destination:    namespace: platform-dev
          │
          ▼
1. Kustomize renders all resources in kustomization.yaml into namespace: platform-dev
          │
          ▼
2. Sealed Secrets Controller decrypts each `SealedSecret` ──► Kubernetes `Secret` objects
          │
          ▼  (Argo CD PostSync Hook fires after sync finishes!)
3. Job `kafka-credentials-sync-dev` (kafka-sync-job.yaml) starts in `platform-dev`
   ├── Mounts all *-kafka-secret Secrets
   ├── Connects to Kafka (`dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9094` / `9092`)
   └── Registers SCRAM-SHA-512 users + grants Topic/Group/Cluster ACLs
```

---

## 📂 2. Complete File Inventory

There are **19 YAML files** in this folder (`1` Kustomization + `17` SealedSecrets + `1` PostSync Job):

| Group | Files | Count |
| :--- | :--- | :---: |
| **Kustomize Index** | `kustomization.yaml` | 1 |
| **Shared / Gateway / Firebase Secrets** | `common-secret.yaml`, `gateway-secret.yaml`, `notification-service-firebase-secret.yaml` | 3 |
| **Service-Specific Secrets** | `billing-service-secret.yaml`, `business-operation-service-secret.yaml`, `order-service-secret.yaml`, `shop-service-secret.yaml`, `superuser-service-secret.yaml`, `user-service-secret.yaml` | 6 |
| **Kafka SCRAM Secrets** | `billing-service-kafka-secret.yaml`, `business-operation-service-kafka-secret.yaml`, `chat-kafka-secret.yaml`, `notification-kafka-secret.yaml`, `order-service-kafka-secret.yaml`, `shop-service-kafka-secret.yaml`, `superuser-service-kafka-secret.yaml`, `user-service-kafka-secret.yaml` | 8 |
| **Kafka Sync Hook Job** | `kafka-sync-job.yaml` | 1 |

---

## 🧩 3. Line-by-Line Breakdown: `kustomization.yaml`

File: `environments/development/secrets/platform/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: platform-dev

resources:
  - billing-service-kafka-secret.yaml
  - billing-service-secret.yaml
  - business-operation-service-kafka-secret.yaml
  - business-operation-service-secret.yaml
  - chat-kafka-secret.yaml
  - common-secret.yaml
  - gateway-secret.yaml
  - notification-kafka-secret.yaml
  - notification-service-firebase-secret.yaml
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
* **`apiVersion: kustomize.config.k8s.io/v1beta1`** & **`kind: Kustomization`**: Standard Kustomize manifest telling Argo CD to run `kustomize build` on this folder.
* **`namespace: platform-dev`**: Forces `metadata.namespace: platform-dev` across every resource in the build.
* **`resources:`**: Explicit list of all 17 `SealedSecret` manifests and `kafka-sync-job.yaml` deployed by `development-platform-secrets`.

---

## 🔍 4. Anatomy of Platform `SealedSecret` Files

Every `*-secret.yaml` file in this directory shares this exact schema:

```yaml
---
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: <secret-name>
  namespace: platform-dev
spec:
  encryptedData:
    <KEY_1>: <base64-kubeseal-ciphertext>
    <KEY_2>: <base64-kubeseal-ciphertext>
  template:
    metadata:
      name: <secret-name>
      namespace: platform-dev
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `bitnami.com/v1alpha1` | Bitnami Sealed Secrets CRD API group & version. |
| **`kind`** | `SealedSecret` | Encrypted wrapper decrypted by the cluster's Sealed Secrets Controller. |
| **`metadata.name` / `namespace`** | `<secret-name>` / `platform-dev` | Name & namespace of the `SealedSecret` (cryptographically bound to the ciphertext by `kubeseal`). |
| **`spec.encryptedData`** | Key → Ciphertext map | Each key becomes a `.data.<KEY>` entry in the decrypted Kubernetes `Secret`. |
| **`spec.template.metadata`** | `name: <secret-name>`, `namespace: platform-dev` | Exact name and namespace of the resulting decrypted `v1/Secret` that Pods and `kafka-sync-job.yaml` mount. |

---

## 🗝️ 5. Secret-by-Secret Key Reference (All 17 Secrets)

### A. Shared, Gateway, Service & Firebase Secrets (9 Files)

| File (`Secret` Name) | Keys Inside `spec.encryptedData` | Purpose & Consumers |
| :--- | :--- | :--- |
| **`common-secret.yaml`** (`common-secret`) | • `DB_USERNAME`<br>• `DB_PASSWORD`<br>• `CLOUDFLARE_R2_ACCESS_KEY_ID`<br>• `CLOUDFLARE_R2_SECRET_ACCESS_KEY`<br>• `CLOUDFLARE_R2_ACCOUNT_ID`<br>• `CLOUDFLARE_R2_BUCKET_NAME`<br>• `CLOUDFLARE_R2_PUBLIC_URL`<br>• `CLOUDFLARE_MEDIA_API_TOKEN`<br>• `CLOUDFLARE_MEDIA_API_URL` | Shared MySQL credentials and Cloudflare R2 object-storage / media API credentials used across platform services. |
| **`gateway-secret.yaml`** (`gateway-secret`) | • `JWT_ADMIN_SECRET`<br>• `JWT_USER_SECRET` | Dual JWT verification secrets used by the API Gateway (`gateway`) to validate both Admin/SuperUser and End-User tokens. |
| **`user-service-secret.yaml`** (`user-service-secret`) | • `JWT_SECRET`<br>• `SPRING_MAIL_USERNAME`<br>• `SPRING_MAIL_PASSWORD`<br>• `SPRING_MAIL_SECONDARY_USERNAME`<br>• `SPRING_MAIL_SECONDARY_PASSWORD` | User JWT signing secret plus primary and secondary Gmail/SMTP credentials for OTP & transactional emails in `user-service`. |
| **`superuser-service-secret.yaml`** (`superuser-service-secret`) | • `JWT_SECRET` | Admin JWT signing secret used by `superuser-service`. |
| **`shop-service-secret.yaml`** (`shop-service-secret`) | • `CLOUDFLARE_R2_ACCESS_KEY_ID`<br>• `CLOUDFLARE_R2_SECRET_ACCESS_KEY`<br>• `CLOUDFLARE_R2_ACCOUNT_ID`<br>• `CLOUDFLARE_R2_BUCKET_NAME`<br>• `CLOUDFLARE_R2_PUBLIC_URL`<br>• `CLOUDFLARE_MEDIA_API_TOKEN`<br>• `CLOUDFLARE_MEDIA_API_URL` | Cloudflare R2 & media upload credentials consumed by `shop-service`. |
| **`business-operation-service-secret.yaml`** (`business-operation-service-secret`) | • `CLOUDFLARE_R2_*` (all 5 R2 keys)<br>• `CLOUDFLARE_MEDIA_API_TOKEN`, `CLOUDFLARE_MEDIA_API_URL`<br>• `KAFKA_USERNAME`, `KAFKA_PASSWORD` | Cloudflare R2/media keys plus Kafka credentials for `business-operation-service`. |
| **`billing-service-secret.yaml`** (`billing-service-secret`) | • `RAZORPAY_KEY_ID`<br>• `RAZORPAY_KEY_SECRET`<br>• `KAFKA_USERNAME`<br>• `KAFKA_PASSWORD` | Razorpay payment gateway keys + Kafka credentials consumed by `billing-service`. |
| **`order-service-secret.yaml`** (`order-service-secret`) | • `STATUS` | Service-specific secret key (`STATUS`) for `order-service`. |
| **`notification-service-firebase-secret.yaml`** (`notification-service-firebase-secret`) | • `firebase-config.json` | Encrypted Firebase Admin SDK JSON configuration used by `notification-service` for push notifications (FCM). |

### B. Microservice Kafka SCRAM Secrets (8 Files)

Every `*-kafka-secret.yaml` file decrypts into a Kubernetes `Secret` in `platform-dev` containing the exact same **two keys**:
* **`KAFKA_USERNAME`**: SCRAM-SHA-512 Kafka client username.
* **`KAFKA_PASSWORD`**: SCRAM-SHA-512 Kafka client password.

| File (`Secret` Name) | Consuming Service | Listed in `kustomization.yaml`? | Mounted in `kafka-sync-job.yaml`? |
| :--- | :--- | :---: | :---: |
| `chat-kafka-secret.yaml` | `chat-service` | ✅ Yes | ✅ Yes |
| `notification-kafka-secret.yaml` | `notification-service` | ✅ Yes | ✅ Yes |
| `order-service-kafka-secret.yaml` | `order-service` | ✅ Yes | ✅ Yes |
| `shop-service-kafka-secret.yaml` | `shop-service` | ✅ Yes | ✅ Yes |
| `user-service-kafka-secret.yaml` | `user-service` | ✅ Yes | ✅ Yes |
| `billing-service-kafka-secret.yaml` | `billing-service` | ✅ Yes | ✅ Yes |
| `business-operation-service-kafka-secret.yaml` | `business-operation-service` | ✅ Yes | ✅ Yes |
| `superuser-service-kafka-secret.yaml` | `superuser-service` | ✅ Yes | ✅ Yes |

> **How Microservices Use These Keys:** In `environments/development/values/<service>-values.yaml`, each service injects `KAFKA_USERNAME` and `KAFKA_PASSWORD` via `valueFrom.secretKeyRef` and constructs `SPRING_KAFKA_PROPERTIES_SASL_JAAS_CONFIG` with `ScramLoginModule` (`SASL_PLAINTEXT` + `SCRAM-SHA-512`).

---

## ⚙️ 6. Deep-Dive: `kafka-sync-job.yaml` (Every Property & Script Step)

File: `environments/development/secrets/platform/kafka-sync-job.yaml`

Microservices crash on startup if they try to authenticate to Kafka before their `KAFKA_USERNAME` and `KAFKA_PASSWORD` exist in Kafka's SCRAM store or before ACLs are granted. `kafka-sync-job.yaml` automates this registration after every Argo CD sync.

### 6.1 Job Header & Argo CD Hook Annotations

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: kafka-credentials-sync-dev
  namespace: platform-dev
  annotations:
    argocd.argoproj.io/hook: PostSync
    argocd.argoproj.io/hook-delete-policy: HookSucceeded
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 5
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion` / `kind`** | `batch/v1` / `Job` | Standard Kubernetes one-shot Job that runs to completion. |
| **`metadata.name`** | `kafka-credentials-sync-dev` | Unique Job name in `platform-dev`. |
| **`argocd.argoproj.io/hook`** | `PostSync` | Tells Argo CD **not** to run this Job until *after* all `SealedSecret`s in this folder have synced cleanly. |
| **`argocd.argoproj.io/hook-delete-policy`** | `HookSucceeded` | Automatically deletes the Job once it succeeds, preventing immutable-Job errors on future syncs (since Kubernetes does not allow modifying an existing Job's spec). |
| **`ttlSecondsAfterFinished`** | `300` | Kubernetes TTL controller deletes finished Job/pods after 300 seconds (5 min) as a fallback cleanup. |
| **`backoffLimit`** | `5` | Retries the Job pod up to 5 times if it fails (e.g., if Kafka is still booting). |

### 6.2 Pod Spec, Image, Volumes & VolumeMounts

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`restartPolicy`** | `OnFailure` | Required for `Job` pods; restarts the container in-place if the script exits non-zero. |
| **`image`** | `quay.io/strimzi/kafka:0.45.0-kafka-3.9.0` | Official Strimzi Kafka image shipping `/opt/kafka/bin/kafka-configs.sh`, `kafka-acls.sh`, and `kafka-broker-api-versions.sh`. |
| **`volumes[*].secret.optional`** | `true` | **Crucial safety flag!** If one of the 8 Kafka secrets is missing or hasn't decrypted yet, the Pod will **still start** instead of getting stuck in `CreateContainerConfigError`, and the script simply skips missing directories. |
| **`volumeMounts[*].mountPath`** | `/etc/kafka-secrets/<secret-name>` | Kubernetes projects each secret's keys as files inside that directory (i.e., `/etc/kafka-secrets/<name>/KAFKA_USERNAME` and `.../KAFKA_PASSWORD`), mounted `readOnly: true`. |

### 6.3 What the Shell Script Does (Step-by-Step)

1. **Connectivity Probe (30 attempts, 2s sleep):**
   * Checks admin listener `dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9094` first via `kafka-broker-api-versions.sh`.
   * Falls back to plain listener `dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9092` if `:9094` isn't reachable.
   * Exits with code `1` (triggering retry) if neither responds after 60 seconds.
2. **Per-Secret SCRAM-SHA-512 Registration:**
   * Loops through `/etc/kafka-secrets/*`, reads `KAFKA_USERNAME` and `KAFKA_PASSWORD`.
   * Runs `kafka-configs.sh --entity-type users --entity-name "$k_user" --alter --add-config "SCRAM-SHA-512=[password=$k_pass]"` to create or update the user's SCRAM password in Kafka.
3. **Per-User & Wildcard ACL Grant:**
   * Runs `kafka-acls.sh --add --allow-principal "User:$k_user" --operation All --topic "*" --group "*" --cluster` for each service user.
   * Also grants `--allow-principal "User:*" --operation All --topic "*" --group "*"` for smooth dev experimentation.

---

## ⚠️ 7. Important Observations & Gotchas in This Folder

1. **All 18 Resources Registered in `kustomization.yaml`:**
   All 17 `SealedSecret`s (including all 8 `*-kafka-secret.yaml` files) and `kafka-sync-job.yaml` are listed in `environments/development/secrets/platform/kustomization.yaml` so Argo CD (`development-platform-secrets`) deploys the full set into `platform-dev`.
2. **Why `Secret`s Use `SealedSecret` Scope:**
   All 17 secrets are scoped to `namespace: platform-dev`. You cannot copy them to `platform` (Production) without re-sealing via `.github/workflows/sealed-secrets.yml`.
3. **Branch Tracking (`main`):**
   `applications/development-platform-secrets.yaml` watches **`targetRevision: main`**, so updates here must be on `main` for Argo CD to sync them.

---

## 🛠️ 8. Verification & Operations Commands

```bash
# 1. Validate Kustomize build of platform secrets + kafka-sync-job locally
kubectl kustomize environments/development/secrets/platform/

# 2. Check all SealedSecrets in platform-dev
kubectl get sealedsecrets -n platform-dev

# 3. Check all decrypted Secrets in platform-dev
kubectl get secrets -n platform-dev

# 4. Inspect keys inside a specific decrypted secret (without exposing values)
kubectl get secret billing-service-secret -n platform-dev -o jsonpath='{.data}' | jq 'keys'

# 5. Check logs of the Kafka sync hook job (if still within 300s TTL or currently running)
kubectl logs -n platform-dev job/kafka-credentials-sync-dev
```
