# 🗄️ `environments/production/secrets/database` — Production MySQL Secrets

> **Purpose:** This directory stores the encrypted database credentials for the **Production MySQL instance** running in the **`database`** namespace. Isolating `mysql-secret.yaml` here ensures microservice pods in `platform` cannot read MySQL's `root` credentials.

If you read this guide first and then open `kustomization.yaml` or `mysql-secret.yaml`, every property, key, namespace constraint, and downstream consumer will be completely clear.

---

## 📑 Table of Contents
1. [Why This Folder Exists & GitOps Flow](#-1-why-this-folder-exists--gitops-flow)
2. [File Inventory](#-2-file-inventory)
3. [Line-by-Line Breakdown: `kustomization.yaml`](#-3-line-by-line-breakdown-kustomizationyaml)
4. [Line-by-Line Breakdown: `mysql-secret.yaml`](#-4-line-by-line-breakdown-mysql-secretyaml)
5. [Who Consumes `mysql-secret` in the Cluster?](#-5-who-consumes-mysql-secret-in-the-cluster)
6. [How to Update / Rotate MySQL Secrets](#-6-how-to-update--rotate-mysql-secrets)
7. [Verification & Troubleshooting Commands](#-7-verification--troubleshooting-commands)

---

## 🧭 1. Why This Folder Exists & GitOps Flow

Production MySQL runs in its own namespace (`database`), separate from application workloads (`platform`). Storing `mysql-secret.yaml` in `environments/production/secrets/database/` keeps its lifecycle and RBAC boundary isolated from microservice secrets.

```text
applications/production-mysql-secret.yaml (Argo CD App: production-mysql-secret)
   ├── repoURL:        https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git
   ├── targetRevision: main
   ├── path:           environments/production/secrets/database   (THIS FOLDER)
   └── destination:    namespace: database
          │
          ▼
environments/production/secrets/database/kustomization.yaml
   └── Loads: mysql-secret.yaml (SealedSecret)
          │
          ▼
Bitnami Sealed Secrets Controller (in cluster)
   └── Decrypts SealedSecret ──► Creates Kubernetes Secret: `mysql-secret` in `database`
```

---

## 📂 2. File Inventory

| File | Kind | Purpose |
| :--- | :--- | :--- |
| **`kustomization.yaml`** | `Kustomization` | Registers `mysql-secret.yaml` and enforces `namespace: database`. |
| **`mysql-secret.yaml`** | `SealedSecret` | Encrypted MySQL root password, application user, password, and default database name. |

---

## 🧩 3. Line-by-Line Breakdown: `kustomization.yaml`

File: `environments/production/secrets/database/kustomization.yaml`

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: database
resources:
  - mysql-secret.yaml
```

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `kustomize.config.k8s.io/v1beta1` | Kustomize schema version. Argo CD detects `kustomization.yaml` and runs `kustomize build` on this folder. |
| **`kind`** | `Kustomization` | Identifies this file as a Kustomize configuration. |
| **`namespace`** | `database` | **Namespace transformer:** Forces `metadata.namespace: database` on every manifest listed under `resources:`, ensuring secrets never deploy to `default` or `argocd`. |
| **`resources`** | `- mysql-secret.yaml` | Explicit list of YAML files rendered by Kustomize (`README.md` is ignored). |

---

## 🔍 4. Line-by-Line Breakdown: `mysql-secret.yaml`

File: `environments/production/secrets/database/mysql-secret.yaml`

```yaml
---
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: mysql-secret
  namespace: database
spec:
  encryptedData:
    MYSQL_DATABASE: AgCV8Jsf5LKW...
    MYSQL_PASSWORD: AgCwrTU0xR7B...
    MYSQL_ROOT_PASSWORD: AgCEmPx5Nxzy...
    MYSQL_USER: AgAXoURu5fM5...
  template:
    metadata:
      name: mysql-secret
      namespace: database
```

### Property Breakdown

| Property | Value | Meaning & Purpose |
| :--- | :--- | :--- |
| **`apiVersion`** | `bitnami.com/v1alpha1` | Bitnami Sealed Secrets CRD API group & version. |
| **`kind`** | `SealedSecret` | Tells Kubernetes and the Sealed Secrets Controller that this contains `kubeseal`-encrypted ciphertext. |
| **`metadata.name`** | `mysql-secret` | Name of the `SealedSecret` resource in `database`. |
| **`metadata.namespace`** | `database` | Namespace of the `SealedSecret` (cryptographically bound to the encrypted values). |
| **`spec.encryptedData`** | 4 encrypted keys | Each key is encrypted with `vars.SEALED_SECRETS_CERT` and decrypted into the resulting Kubernetes `Secret`'s `.data` map. |
| **`spec.template.metadata`** | `name: mysql-secret`, `namespace: database` | Metadata applied to the decrypted `v1/Secret` created inside `database`. |

### Exact Keys Inside `encryptedData`

| Key | Source in `.github/workflows/sealed-secrets.yml` | Purpose & Behavior |
| :--- | :--- | :--- |
| **`MYSQL_DATABASE`** | Literal `"dhondoo"` | Default schema created by MySQL on initial data-directory initialization (when the PVC is empty). |
| **`MYSQL_USER`** | `${DB_USERNAME:-dhondoo}` | Non-root application MySQL user created on initial startup. |
| **`MYSQL_PASSWORD`** | `$MYSQL_PASSWORD` | Password assigned to `MYSQL_USER`. |
| **`MYSQL_ROOT_PASSWORD`** | `$MYSQL_ROOT_PASSWORD` | Superuser (`root`) password used for MySQL administration, schema creation, and maintenance. |

---

## 🔗 5. Who Consumes `mysql-secret` in the Cluster?

Once decrypted into `Secret/mysql-secret` in `database`, it is consumed by:
1. **Production MySQL Pod (`helm/mysql`):**
   * `environments/production/values/mysql-values.yaml` specifies `existingSecret: mysql-secret`.
   * `helm/mysql/templates/deployment.yaml` injects `MYSQL_ROOT_PASSWORD`, `MYSQL_DATABASE`, `MYSQL_USER`, and `MYSQL_PASSWORD` from `mysql-secret`.

> **Important Cross-Namespace & Values Note:**
> * Kubernetes `Secret`s cannot be mounted across namespaces—microservices in `platform` receive `DB_USERNAME` and `DB_PASSWORD` (populated from `$DB_USERNAME` and `$MYSQL_PASSWORD` in `.github/workflows/sealed-secrets.yml`) via **`common-secret`** inside `platform`.
> * **Operational check:** Inspect `DB_URL` in `environments/production/values/*-values.yaml` before cutting over traffic—if `DB_URL` points to `mysql.database-dev.svc.cluster.local:3306/...`, pods in `platform` are connecting to the Dev MySQL service (`database-dev`) rather than Production MySQL (`mysql.database.svc.cluster.local:3306/...`).

---

## 🔄 6. How to Update / Rotate MySQL Secrets

Never edit `encryptedData` by hand. To rotate Production MySQL credentials:
1. Update `MYSQL_ROOT_PASSWORD`, `MYSQL_PASSWORD`, and/or `DB_USERNAME` in **GitHub Repository Settings → Environments → `production` → Secrets**.
2. Manually run the **Sealed Secrets** GitHub Actions workflow (`.github/workflows/sealed-secrets.yml`).
3. The workflow validates inputs, seals both `mysql-secret.yaml` (`database`) and `common-secret.yaml` (`platform`), verifies no plaintext remains, and commits to **`main`**.
4. Argo CD (`production-mysql-secret`) syncs the updated `SealedSecret` into `database`.
5. Note that MySQL's official container entrypoint only applies `MYSQL_USER`/`MYSQL_PASSWORD`/`MYSQL_ROOT_PASSWORD` when initializing an empty PVC—for an existing PVC, run `ALTER USER` inside MySQL to align the database password with the rotated secret, then restart pods (`kubectl rollout restart deployment -n database`).

---

## 🛠️ 7. Verification & Troubleshooting Commands

```bash
# 1. Validate Kustomize build locally
kubectl kustomize environments/production/secrets/database/

# 2. Check SealedSecret sync/decryption status in cluster
kubectl describe sealedsecret mysql-secret -n database

# 3. Verify decrypted Kubernetes Secret exists and check key names (without revealing values)
kubectl get secret mysql-secret -n database -o jsonpath='{.data}' | jq 'keys'

# 4. Inspect Sealed Secrets Controller logs if decryption fails
kubectl logs -n kube-system -l app.kubernetes.io/name=sealed-secrets --tail=50
```
