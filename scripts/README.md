# 🛠️ `scripts/` — Disaster Recovery & VPS Migration Automation

> **Purpose:** Two complementary scripts for safely migrating or rebuilding the entire **Dhondoo Platform** Kubernetes cluster across VPS instances without losing **Bitnami Sealed Secrets private keys** or **MySQL production/development data**.

---

## 📋 Overview

| Script | Where to Run | What It Does |
| :--- | :--- | :--- |
| **[`new-vps-bootstrap-and-restore.sh`](./new-vps-bootstrap-and-restore.sh)** *(All-in-One)* | **New Ubuntu VPS** | **Single self-contained script**: runs full hardware/CPU (`x86-64-v2`)/OS/tool-version preflight validation (also supports `--preflight-only`), tunes kernel `inotify` (`8192`) & `overlay`/`br_netfilter`, installs K3s/Helm/`kubeseal v0.41.2`/`yq`/`jq`, persists `KUBECONFIG`, restores Sealed Secrets master keys *before* Argo CD starts, installs Argo CD, applies `bootstrap/root-app.yaml`, restores the full MySQL dump from R2 into `database-dev`, syncs Kafka SCRAM credentials, checks Traefik/Cert-Manager, and brings up `PROD-ONLY`, `DEV-ONLY`, `FULL-STACK`, or `INFRA-ONLY`. |
| **[`pre-delete-backup-and-export.sh`](./pre-delete-backup-and-export.sh)** | **Old VPS** (before deletion) | Triggers a fresh MySQL backup to Cloudflare R2, captures DB/Kafka snapshots, exports Sealed Secrets master keys + TLS/runtime secrets, AES-256 encrypts the DR bundle, saves it locally (`/root/dhondoo-dr-bundles/`), **and** uploads it to Cloudflare R2 (`/DR-Bundles/`). |
| **[`preflight-check.sh`](./preflight-check.sh)** *(Optional standalone)* | **Any Ubuntu VPS** (read-only) | Standalone copy of the hardware/CPU/OS preflight check (the exact same checks are already built into `new-vps-bootstrap-and-restore.sh --preflight-only`). |

---

## 0️⃣ Step 0 — Copy Script & Validate New Server Hardware First (Read-Only)

> **Private Repo Note:** Because `Amarjeetlocato/Dhondoo-To---gitops` is a **private** GitHub repository, unauthenticated `raw.githubusercontent.com` URLs return `404`. Copy the script from your old VPS/local machine via `scp`, or download with a GitHub PAT:

```bash
# Option 1: Copy from old VPS or local machine via scp
scp scripts/new-vps-bootstrap-and-restore.sh root@<NEW_VPS_IP>:/root/

# Option 2: Download directly on new VPS using a GitHub Personal Access Token (cache-busted, read-only)
curl -fsSL -H "Authorization: Bearer <GITHUB_PAT>" -H "Cache-Control: no-cache" \
  "https://raw.githubusercontent.com/Amarjeetlocato/Dhondoo-To---gitops/main/scripts/new-vps-bootstrap-and-restore.sh?nocache=$(date +%s)" \
  -o /root/new-vps-bootstrap-and-restore.sh

# Run read-only hardware/CPU/OS/tool-version validation:
bash /root/new-vps-bootstrap-and-restore.sh --preflight-only
```

---

## 1️⃣ Step 1 — Before Deleting Old Cluster (`pre-delete-backup-and-export.sh`)

> **Recommended:** First switch workloads to `INFRA-ONLY` via `.github/workflows/cluster-env-mode.yml` so no active writes occur during the final MySQL dump.

```bash
cd /opt/Dhondoo-To---gitops
git fetch origin
git show origin/main:scripts/pre-delete-backup-and-export.sh > /root/pre-delete-backup-and-export.sh
bash /root/pre-delete-backup-and-export.sh
```

* Prompts for an **AES-256 encryption passphrase** (typing is hidden — save this password safely, you will need the exact same passphrase on the new VPS!). Or pass `--passphrase <secret>` / `DR_BUNDLE_PASSPHRASE`.
* Saves the encrypted bundle to `/root/dhondoo-dr-bundles/dhondoo-dr-bundle-<TIMESTAMP>.tar.gz.enc` **and** uploads a copy to `s3://<R2_BUCKET>/DR-Bundles/`.
* Exits cleanly with `SAFE TO DELETE OLD CLUSTER / VPS` **only after** both the fresh MySQL R2 backup and Sealed Secrets master key export are verified.

---

## 2️⃣ Step 2 — On the Brand-New VPS (`new-vps-bootstrap-and-restore.sh`)

Run this **single all-in-one script** on the new VPS as `root` (it automatically runs the preflight gate first). Because the GitOps repo is private, pass `--git-token <GITHUB_PAT>` (used for both `git clone` and Argo CD private repo access) or `--repo git@github.com:...` if SSH keys are configured:

### Option A: Download Encrypted DR Bundle Directly From Cloudflare R2
```bash
# Using GitHub PAT (recommended — clones private repo & configures Argo CD automatically):
bash /root/new-vps-bootstrap-and-restore.sh \
  --mode PROD-ONLY \
  --from-r2 \
  --git-token <GITHUB_PAT>

# Or using SSH key (if /root/.ssh is already authorized on GitHub & Argo CD secret is in DR bundle):
bash /root/new-vps-bootstrap-and-restore.sh \
  --mode PROD-ONLY \
  --from-r2 \
  --repo git@github.com:Amarjeetlocato/Dhondoo-To---gitops.git
```

### Option B: Restore Using Local Bundle Copied via `scp`
```bash
# Copy bundle from old VPS to new VPS:
scp /root/dhondoo-dr-bundles/dhondoo-dr-bundle-YYYYMMDD_HHMMSS.tar.gz.enc root@<NEW_VPS_IP>:/root/

# Restore Both Production & Development:
bash /root/new-vps-bootstrap-and-restore.sh \
  --mode FULL-STACK \
  --bundle /root/dhondoo-dr-bundle-YYYYMMDD_HHMMSS.tar.gz.enc \
  --git-token <GITHUB_PAT>
```

### Option C: Fresh Rebuild Without Any DR Bundle (New Sealed Secrets Keypair)
> **Note:** If you only lost the local `.tar.gz.enc` file but still have Cloudflare R2 credentials + your passphrase, use **Option A (`--from-r2`)** instead — the bundle is already stored in R2 `/DR-Bundles/`.

If you have **neither** a local DR bundle **nor** an R2 bundle, the script can still bootstrap the cluster, but because GitOps `SealedSecret` manifests are encrypted with the old cluster's private key, you must re-seal them for the new cluster in 2 runs:

1. **Run 1 — Bootstrap K3s, Argo CD & Generate New Sealed Secrets Cert:**
   ```bash
   bash /root/new-vps-bootstrap-and-restore.sh \
     --mode PROD-ONLY \
     --git-token <GITHUB_PAT>
   ```
   *(The script installs K3s, Argo CD, `dhondoo-root`, and Sealed Secrets, prints the **new public certificate** via `kubeseal --fetch-cert`, and stops because old `SealedSecret`s cannot auto-decrypt.)*

2. **Update GitHub Secrets & Re-Seal via GitHub Actions:**
   * Copy the printed certificate (`-----BEGIN CERTIFICATE----- ... -----END CERTIFICATE-----`) into GitHub Repository Settings → Secrets and variables → Actions:
     * `SEALED_SECRETS_CERT` (Production / `main`)
     * `DEV_SEALED_SECRETS_CERT` (Development / `development`)
   * Run `.github/workflows/sealed-secrets.yml` (`main`) and `.github/workflows/sealed-secrets-dev.yml` (`development`), and wait ~1–3 minutes for Argo CD to sync the newly re-sealed secrets (`mysql-secret`, `common-secret`) into the cluster.

3. **Run 2 — Complete MySQL Restore & Start Services:**
   ```bash
   # Restore latest MySQL backup from R2 + sync Kafka + start apps:
   bash /root/new-vps-bootstrap-and-restore.sh \
     --mode PROD-ONLY \
     --git-token <GITHUB_PAT> \
     --skip-k3s

   # Or add --skip-db-restore if starting with a completely empty database:
   bash /root/new-vps-bootstrap-and-restore.sh \
     --mode PROD-ONLY \
     --git-token <GITHUB_PAT> \
     --skip-k3s \
     --skip-db-restore
   ```

### Supported `--mode` Options
* `PROD-ONLY` — Production pods (`platform`) active, Development (`platform-dev`) scaled to `0`.
* `DEV-ONLY` — Development pods (`platform-dev`) active, Production (`platform`) scaled to `0`.
* `FULL-STACK` — Both Production and Development active.
* `INFRA-ONLY` — Only K3s, Argo CD, MySQL, Kafka, Sealed Secrets, and Monitoring running.

> **Additional Flags:** `--preflight-only`, `--skip-preflight` (bypass hardware gate), `--skip-k3s`, `--skip-db-restore`, `--repo <url>`, `--git-token <pat>`.
>
> **Important Post-Recovery Step:** Because `applications/platform.yaml` and `applications/platform-dev.yaml` enable Argo CD `selfHeal: true`, run `.github/workflows/cluster-env-mode.yml` matching your chosen `--mode` so Git values (`replicaCount`) stay permanently aligned, and update DNS (`api.dhondooto.com` and `dev-api.dhondooto.com`) to the new VPS public IP.
