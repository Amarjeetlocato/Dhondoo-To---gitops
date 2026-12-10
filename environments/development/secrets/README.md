# 🔒 `environments/development/secrets` — Development Sealed Secrets Root

> **Purpose:** This directory is the **Encrypted Secrets Vault** for the **Development** environment. It stores **Bitnami `SealedSecret`** custom resources (never plaintext secrets) split cleanly by Kubernetes namespace: [`database/`](./database/README.md) (`database-dev`) and [`platform/`](./platform/README.md) (`platform-dev`).

If you read this document first and then inspect any file inside `secrets/`, `secrets/database/`, or `secrets/platform/`, you will understand why encrypted secrets live in Git, how every `SealedSecret` property works, and how Argo CD + Kubeseal turn them into live Kubernetes `Secret` objects.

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

In Kubernetes, standard `Secret` manifests (`apiVersion: v1`, `kind: Secret`) only use **Base64 encoding**, which is **not encryption**—anyone who can read the Git repository can decode Base64 in one second (`base64 -d`).

This repository solves that using **Bitnami Sealed Secrets**:
* Secrets are encrypted **before** touching Git using `kubeseal` and the cluster's **public certificate**.
* Only the **Bitnami Sealed Secrets Controller** running inside the Kubernetes cluster possesses the **private key** needed to decrypt `encryptedData`.
* Once Argo CD syncs a `SealedSecret` into `database-dev` or `platform-dev`, the controller automatically decrypts it and creates a standard Kubernetes `Secret` in that same namespace so Pods can consume it via `envFrom` / `secretKeyRef` / `volumeMounts`.

---

## 📂 2. Directory Structure & Argo CD Wiring

```text
environments/development/secrets/
├── README.md                  # This overview guide
├── kustomization.yaml         # Composite Kustomize entrypoint (aggregates platform + database)
├── database/                  # Secrets for namespace: database-dev
│   ├── README.md              # Detailed guide for database secrets
│   ├── kustomization.yaml
│   └── mysql-secret.yaml
└── platform/                  # Secrets & Kafka sync job for namespace: platform-dev
    ├── README.md              # Detailed guide for platform secrets & kafka-sync-job
    ├── kustomization.yaml
    ├── common-secret.yaml
    ├── gateway-secret.yaml
    ├── *-service-secret.yaml
    ├── *-kafka-secret.yaml
    ├── notification-service-firebase-secret.yaml
    └── kafka-sync-job.yaml
```

### How Argo CD Syncs These Folders
Argo CD does **not** point directly at `environments/development/secrets/`. Instead, it uses **two separate `Application` manifests** in `applications/` so database secrets and microservice secrets stay strictly isolated across namespaces:

| Subfolder | Managed By Argo CD App | Git Branch Tracked | Target Namespace |
| :--- | :--- | :--- | :--- |
| **`database/`** | `applications/development-mysql-secret.yaml` (`development-mysql-secret`) | `main` | `database-dev` |
| **`platform/`** | `applications/development-platform-secrets.yaml` (`development-platform-secrets`) | `main` | `platform-dev` |

Both parent Argo CD apps use `automated.prune: true`, `automated.selfHeal: true`, and `CreateNamespace=true`.

---

## 🧩 3. How `kustomization.yaml` Works Here

File: `environments/development/secrets/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - platform
  - database
```

### Property Breakdown
* **`apiVersion: kustomize.config.k8s.io/v1beta1`**: Standard Kustomize schema version.
* **`kind: Kustomization`**: Identifies this file as a Kustomize manifest.
* **`resources:`**: Points to the two subdirectories (`platform` and `database`). Because both subdirectories contain their own `kustomization.yaml`, running `kubectl kustomize environments/development/secrets/` builds and validates **every** development `SealedSecret` and job across both namespaces in a single command.

---

## 🔍 4. Complete Anatomy of a `SealedSecret` YAML

Every secret file inside `database/` and `platform/` follows this exact structure:

```yaml
---
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: my-secret
  namespace: platform-dev
spec:
  encryptedData:
    KEY_NAME: AgBsvM75A6Eh...   # RSA-OAEP + AES-GCM ciphertext
  template:
    metadata:
      name: my-secret
      namespace: platform-dev
```

### Property-by-Property Meaning

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `bitnami.com/v1alpha1` | Kubernetes CRD API group (`bitnami.com`) and version (`v1alpha1`) provided by the Bitnami Sealed Secrets Controller. |
| **`kind`** | `SealedSecret` | Declares an encrypted secret wrapper. Kubernetes stores it as a `SealedSecret` object, and the controller emits a matching `v1/Secret` object. |
| **`metadata.name`** | e.g., `mysql-secret`, `gateway-secret` | Name of the `SealedSecret` resource itself inside the cluster. |
| **`metadata.namespace`** | `database-dev` or `platform-dev` | Namespace where the `SealedSecret` resides—and where the decrypted `Secret` will be created. |
| **`spec.encryptedData`** | Key → Base64 ciphertext map | Holds encrypted key-value pairs. Each key becomes a key in the final Kubernetes `Secret`'s `.data` map after decryption. **Never put `data:` or `stringData:` here.** |
| **`spec.template.metadata`** | `name` & `namespace` | Defines the exact `metadata` (name, namespace, optional labels/annotations/type) that the controller applies when generating the decrypted `v1/Secret`. |

---

## 🔄 5. End-to-End Secret Lifecycle (GitHub Actions → Cluster)

Secrets in this directory are generated automatically by the **Development Sealed Secrets workflow** (`.github/workflows/sealed-secrets-dev.yml`):

```text
1. GitHub Environment Secrets (Raw values stored securely in GitHub Actions)
        │
        ▼  (.github/workflows/sealed-secrets-dev.yml)
2. Temporary Kubernetes Secret YAMLs created in runner memory (.tmp-secrets-dev/)
        │
        ▼  kubeseal --format yaml --cert sealed-secrets-cert.pem
3. Encrypted SealedSecret YAMLs written to:
   ├── environments/development/secrets/database/mysql-secret.yaml
   └── environments/development/secrets/platform/*-secret.yaml
        │
        ▼  (Temporary plaintext deleted + verified no plaintext remains)
4. Committed & pushed to Git (safe ciphertext only!)
        │
        ▼  (Argo CD: development-mysql-secret & development-platform-secrets)
5. Applied to Kubernetes namespaces: database-dev & platform-dev
        │
        ▼  (Bitnami Sealed Secrets Controller decrypts using cluster private key)
6. Standard Kubernetes `Secret` objects created & mounted by MySQL, Kafka Sync Job & Microservices
```

---

## ⚠️ 6. Important Security Rules & Scope Gotchas

1. **Strict Scope Binding (`name` + `namespace`):**
   By default, `kubeseal` uses **strict scope**. Each encrypted value in `spec.encryptedData` is cryptographically bound to the exact `metadata.name` and `metadata.namespace` it was sealed with.
   * **You cannot** rename `metadata.name` or change `namespace: platform` to `namespace: platform-dev` manually in YAML—the controller will fail to decrypt it with `no key could decrypt secret`.
   * Always re-run `.github/workflows/sealed-secrets-dev.yml` (or `kubeseal`) targeting the exact `name` and `namespace`.
2. **No Plaintext Ever:**
   Never add `data:` or `stringData:` blocks to any file in `secrets/`. Automated CI checks reject plaintext secrets.
3. **Branch Awareness (`main`):**
   Both `applications/development-mysql-secret.yaml` and `applications/development-platform-secrets.yaml` track **`targetRevision: main`**. Changes to `environments/development/secrets/` must be on `main` for Argo CD to sync them into the dev cluster.

---

## 📚 7. Subfolder Guides & Verification Commands

* 👉 **[Database Secrets Guide (`database/README.md`)](./database/README.md)** — Covers `mysql-secret.yaml`, `database-dev` isolation, and MySQL backup/init consumption.
* 👉 **[Platform Secrets & Kafka Sync Guide (`platform/README.md`)](./platform/README.md)** — Covers all microservice secrets, Cloudflare/Razorpay/Firebase/JWT keys, Kafka SCRAM secrets, and `kafka-sync-job.yaml`.

### Quick Verification Commands
```bash
# Validate all Kustomize manifests across both database & platform secrets
kubectl kustomize environments/development/secrets/

# Check SealedSecrets status & controller decryption events in cluster
kubectl get sealedsecrets -n database-dev
kubectl get sealedsecrets -n platform-dev

# Verify decrypted Kubernetes Secrets exist
kubectl get secrets -n database-dev
kubectl get secrets -n platform-dev
```
