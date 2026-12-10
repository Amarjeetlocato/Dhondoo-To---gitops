# 🔒 `environments/production/secrets` — Production Sealed Secrets Root

> **Purpose:** This directory is the **Encrypted Secrets Vault** for the **Production** environment. It stores **Bitnami `SealedSecret`** custom resources (plus two empty `Opaque` service placeholder `Secret`s) split cleanly by Kubernetes namespace: [`database/`](./database/README.md) (`database`) and [`platform/`](./platform/README.md) (`platform`).

If you read this document first and then inspect any file inside `secrets/`, `secrets/database/`, or `secrets/platform/`, you will understand why encrypted secrets live in Git, how every `SealedSecret` and `kustomization.yaml` property works, and how GitHub Actions + Kubeseal + Argo CD turn them into live Kubernetes `Secret` objects.

---

## 📑 Table of Contents
1. [Why This Folder Exists & How Sealed Secrets Work](#-1-why-this-folder-exists--how-sealed-secrets-work)
2. [Directory Structure & Argo CD Wiring](#-2-directory-structure--argo-cd-wiring)
3. [How `kustomization.yaml` Works Here](#-3-how-kustomizationyaml-works-here)
4. [Complete Anatomy of a `SealedSecret` YAML](#-4-complete-anatomy-of-a-sealedsecret-yaml)
5. [End-to-End Secret Lifecycle (GitHub Actions → Cluster)](#-5-end-to-end-secret-lifecycle-github-actions--cluster)
6. [Important Security Rules & Scope Gotchas](#-6-important-security-rules--scope-gotchas)
7. [Subfolder Guides & Verification Commands](#-7-subfolder-guides--verification-commands)

---

## 🧭 1. Why This Folder Exists & How Sealed Secrets Work

In Kubernetes, standard `Secret` manifests (`apiVersion: v1`, `kind: Secret`) only use **Base64 encoding**, which is **not encryption**—anyone with repository access can decode Base64 immediately (`base64 -d`).

This repository secures Production credentials using **Bitnami Sealed Secrets**:
* Sensitive values are encrypted **before** entering Git using `kubeseal` and the cluster's **public sealing certificate** (`vars.SEALED_SECRETS_CERT`).
* Only the **Bitnami Sealed Secrets Controller** running inside the Kubernetes cluster possesses the **private key** required to decrypt `encryptedData`.
* Once Argo CD syncs a `SealedSecret` into `database` or `platform`, the controller automatically decrypts it and creates a standard Kubernetes `Secret` in that same namespace so Pods can consume it via `envFrom`, `secretKeyRef`, or `volumeMounts`.

---

## 📂 2. Directory Structure & Argo CD Wiring

```text
environments/production/secrets/
├── README.md                  # This overview guide
├── kustomization.yaml         # Composite Kustomize entrypoint (aggregates platform + database)
├── database/                  # Secrets for namespace: database
│   ├── README.md              # Detailed guide for production MySQL secrets
│   ├── kustomization.yaml
│   └── mysql-secret.yaml
└── platform/                  # Secrets & Kafka sync job for namespace: platform
    ├── README.md              # Detailed guide for all 19 platform secrets & kafka-sync-job
    ├── kustomization.yaml
    ├── common-secret.yaml
    ├── gateway-secret.yaml
    ├── *-service-secret.yaml
    ├── *-kafka-secret.yaml
    ├── notification-service-firebase-secret.yaml
    └── kafka-sync-job.yaml
```

### How Argo CD Syncs These Folders
Argo CD does **not** point directly at `environments/production/secrets/`. Instead, it uses **two separate `Application` manifests** in `applications/` so database credentials and microservice credentials remain isolated by namespace:

| Subfolder | Managed By Argo CD App | Git Branch Tracked | Target Namespace |
| :--- | :--- | :--- | :--- |
| **`database/`** | `applications/production-mysql-secret.yaml` (`production-mysql-secret`) | `main` | `database` |
| **`platform/`** | `applications/production-platform-secrets.yaml` (`production-platform-secrets`) | `main` | `platform` |

Both parent Argo CD `Application` resources use `automated.prune: true`, `automated.selfHeal: true`, and `CreateNamespace=true`.

---

## 🧩 3. How `kustomization.yaml` Works Here

File: `environments/production/secrets/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - platform
  - database
```

### Property Breakdown
* **`apiVersion: kustomize.config.k8s.io/v1beta1`**: Standard Kustomize schema version.
* **`kind: Kustomization`**: Declares this file as a Kustomize manifest.
* **`resources:`**: Points to the two subdirectories (`platform` and `database`). Because each subdirectory has its own `kustomization.yaml`, running `kubectl kustomize environments/production/secrets/` builds and validates **every** Production `SealedSecret`, placeholder `Secret`, and `kafka-sync-job` across both namespaces at once.

---

## 🔍 4. Complete Anatomy of a `SealedSecret` YAML

Every encrypted secret file inside `database/` and `platform/` follows this exact structure:

```yaml
---
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: my-secret
  namespace: platform
spec:
  encryptedData:
    KEY_NAME: AgCV8Jsf5LKW...   # RSA-OAEP + AES-GCM ciphertext
  template:
    metadata:
      name: my-secret
      namespace: platform
```

### Property-by-Property Meaning

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `bitnami.com/v1alpha1` | Kubernetes CRD API group (`bitnami.com`) and version (`v1alpha1`) registered by the Bitnami Sealed Secrets Controller. |
| **`kind`** | `SealedSecret` | Declares an encrypted secret wrapper. Kubernetes stores the `SealedSecret`, and the controller generates a matching `v1/Secret` object. |
| **`metadata.name`** | e.g., `mysql-secret`, `gateway-secret` | Name of the `SealedSecret` resource inside the cluster. |
| **`metadata.namespace`** | `database` or `platform` | Namespace where the `SealedSecret` lives—and where the decrypted `Secret` will be emitted. |
| **`spec.encryptedData`** | Key → Base64 ciphertext map | Holds encrypted key-value pairs. Each key becomes a key in the final Kubernetes `Secret`'s `.data` map after decryption. **Never put `data:` or `stringData:` here.** |
| **`spec.template.metadata`** | `name` & `namespace` | Defines the exact `metadata` (`name`, `namespace`, optional labels/annotations/type) applied to the decrypted `v1/Secret`. |

*(Exception: `platform/chat-service-secret.yaml` and `platform/notification-service-secret.yaml` are intentionally empty `v1/Secret` manifests with `stringData: {}`—explained in [`platform/README.md`](./platform/README.md).)*

---

## 🔄 5. End-to-End Secret Lifecycle (GitHub Actions → Cluster)

Secrets in this directory are generated automatically by the **Production Sealed Secrets workflow** (`.github/workflows/sealed-secrets.yml`):

```text
1. GitHub Environment Secrets (`environment: production`)
        │
        ▼  (.github/workflows/sealed-secrets.yml)
2. Pre-flight Checks (SMTP auth, Firebase JSON schema, Telegram bot/chat reachability)
        │
        ▼  (Temporary Kubernetes Secret YAMLs created in .tmp-secrets/)
3. Encrypted via `kubeseal --format yaml --cert sealed-secrets-cert.pem`
   ├── environments/production/secrets/database/mysql-secret.yaml
   ├── environments/production/secrets/platform/*-secret.yaml
   └── helm/monitoring/templates/alertmanager-{gmail,telegram}-secret.yaml
        │
        ▼  (Temporary plaintext removed + `Verify Sealed Secrets` syntax check)
4. Committed & pushed to `main` (ciphertext only!)
        │
        ▼  (Argo CD: production-mysql-secret & production-platform-secrets)
5. Synced into Kubernetes namespaces: `database` & `platform`
        │
        ▼  (Bitnami Sealed Secrets Controller decrypts using cluster private key)
6. Standard Kubernetes `Secret` objects created & mounted by MySQL, Kafka Sync Job & Microservices
```

---

## ⚠️ 6. Important Security Rules & Scope Gotchas

1. **Strict Scope Binding (`name` + `namespace`):**
   `kubeseal` defaults to **strict scope**, cryptographically binding every value in `spec.encryptedData` to the exact `metadata.name` and `metadata.namespace`.
   * **Never** manually change `namespace: platform-dev` to `namespace: platform` or rename `metadata.name`—decryption will fail with `no key could decrypt secret`.
   * Always re-run `.github/workflows/sealed-secrets.yml` (or `kubeseal`) with the target `name` and `namespace`.
2. **No Plaintext Secrets:**
   Never commit non-empty `data:` or `stringData:` blocks. The CI `Verify Sealed Secrets` step rejects any `SealedSecret` containing plaintext keys.
3. **Branch Awareness (`main`):**
   Both `applications/production-mysql-secret.yaml` and `applications/production-platform-secrets.yaml` track **`targetRevision: main`**. Changes must land on `main` for Argo CD to sync them.
4. **Shared Kafka Cluster Awareness:**
   Production (`platform`) and Development (`platform-dev`) currently point to the same Strimzi Kafka cluster (`dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local`). Ensure Production's GitHub Environment `KAFKA_USERNAME` does not collide with Development's user if they use different passwords.

---

## 📚 7. Subfolder Guides & Verification Commands

* 👉 **[Database Secrets Guide (`database/README.md`)](./database/README.md)** — Covers `mysql-secret.yaml`, `database` namespace isolation, consumers, and rotation.
* 👉 **[Platform Secrets & Kafka Sync Guide (`platform/README.md`)](./platform/README.md)** — Covers all 19 platform secrets, placeholder secrets, Kafka SCRAM secrets, and `kafka-sync-job.yaml`.

### Quick Verification Commands
```bash
# Validate all Kustomize manifests across both database & platform secrets
kubectl kustomize environments/production/secrets/

# Check SealedSecrets status & controller decryption events in cluster
kubectl get sealedsecrets -n database
kubectl get sealedsecrets -n platform

# Verify decrypted Kubernetes Secrets exist
kubectl get secrets -n database
kubectl get secrets -n platform
```
