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

## 0️⃣ Step 0 — Validate New Server Hardware First (Read-Only)

Run the all-in-one script with `--preflight-only` (nothing is installed or changed):

```bash
curl -fsSL https://raw.githubusercontent.com/Amarjeetlocato/Dhondoo-To---gitops/main/scripts/new-vps-bootstrap-and-restore.sh -o new-vps-bootstrap-and-restore.sh
bash new-vps-bootstrap-and-restore.sh --preflight-only
```

---

## 1️⃣ Step 1 — Before Deleting Old Cluster (`pre-delete-backup-and-export.sh`)

> **Recommended:** First switch workloads to `INFRA-ONLY` via `.github/workflows/cluster-env-mode.yml` so no active writes occur during the final MySQL dump.

```bash
cd /opt/Dhondoo-To---gitops
bash scripts/pre-delete-backup-and-export.sh
```

* Prompts for an **AES-256 encryption passphrase** (or pass `--passphrase <secret>` / `DR_BUNDLE_PASSPHRASE`).
* Saves the encrypted bundle to `/root/dhondoo-dr-bundles/dhondoo-dr-bundle-<TIMESTAMP>.tar.gz.enc` **and** uploads a copy to `s3://<R2_BUCKET>/DR-Bundles/`.
* Exits cleanly with `SAFE TO DELETE OLD CLUSTER / VPS` **only after** both the fresh MySQL R2 backup and Sealed Secrets master key export are verified.

---

## 2️⃣ Step 2 — On the Brand-New VPS (`new-vps-bootstrap-and-restore.sh`)

Download and run this **single all-in-one script** on the new VPS as `root` (it automatically runs the preflight gate first):

### Option A: Download Encrypted DR Bundle Directly From Cloudflare R2
```bash
curl -fsSL https://raw.githubusercontent.com/Amarjeetlocato/Dhondoo-To---gitops/main/scripts/new-vps-bootstrap-and-restore.sh -o new-vps-bootstrap-and-restore.sh
bash new-vps-bootstrap-and-restore.sh --mode PROD-ONLY --from-r2
```

### Option B: Restore Using Local Bundle Copied via `scp`
```bash
# Restore Both Production & Development:
bash new-vps-bootstrap-and-restore.sh --mode FULL-STACK --bundle /root/dhondoo-dr-bundle-YYYYMMDD_HHMMSS.tar.gz.enc
```

### Supported `--mode` Options
* `PROD-ONLY` — Production pods (`platform`) active, Development (`platform-dev`) scaled to `0`.
* `DEV-ONLY` — Development pods (`platform-dev`) active, Production (`platform`) scaled to `0`.
* `FULL-STACK` — Both Production and Development active.
* `INFRA-ONLY` — Only K3s, Argo CD, MySQL, Kafka, Sealed Secrets, and Monitoring running.

> **Additional Flags:** `--preflight-only`, `--skip-preflight` (bypass hardware gate), `--skip-k3s`, `--skip-db-restore`.
>
> **Important Post-Recovery Step:** Because `applications/platform.yaml` and `applications/platform-dev.yaml` enable Argo CD `selfHeal: true`, run `.github/workflows/cluster-env-mode.yml` matching your chosen `--mode` so Git values (`replicaCount`) stay permanently aligned, and update DNS (`api.dhondooto.com` and `dev-api.dhondooto.com`) to the new VPS public IP.
