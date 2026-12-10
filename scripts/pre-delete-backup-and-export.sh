#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Dhondoo Platform — Script 1: Pre-Delete Cluster Verification & DR Export
# ==============================================================================
# Run this script on the OLD VPS / cluster BEFORE deleting the VPS or cluster.
# It performs:
#   1. Pre-flight checks (kubectl, git status, active pods warning)
#   2. Fresh MySQL full dump + Cloudflare R2 /Backup/ upload & verification
#   3. Database schema/table inventory & Kafka topic/group snapshot
#   4. Export of cluster-only secrets (Sealed Secrets master keys + TLS + runtime)
#   5. AES-256-CBC encrypted DR bundle saved BOTH locally & uploaded to R2 (/DR-Bundles/)
# ==============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC} $*"; }
log_ok()    { echo -e "${GREEN}[OK]${NC}   $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_err()   { echo -e "${RED}[ERR]${NC}  $*" >&2; }

OUTPUT_DIR="/root/dhondoo-dr-bundles"
SKIP_BACKUP=false
FORCE=false
PASSPHRASE="${DR_BUNDLE_PASSPHRASE:-}"

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --output-dir <dir>     Local directory to store encrypted DR bundle (default: /root/dhondoo-dr-bundles)
  --passphrase <secret>  Passphrase to encrypt DR bundle (or set DR_BUNDLE_PASSPHRASE env var)
  --skip-backup          Skip triggering a fresh MySQL backup (still verifies latest backup on R2)
  --force                Proceed without interactive confirmation even if app pods are running
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    --passphrase) PASSPHRASE="$2"; shift 2 ;;
    --skip-backup) SKIP_BACKUP=true; shift ;;
    --force) FORCE=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) log_err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

WORK_DIR="$(mktemp -d /tmp/dhondoo-dr-export.XXXXXX)"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

TIMESTAMP="$(date -u +%Y%m%d_%H%M%S)"
BUNDLE_NAME="dhondoo-dr-bundle-${TIMESTAMP}.tar.gz.enc"
mkdir -p "$OUTPUT_DIR"
chmod 700 "$OUTPUT_DIR"

echo "=================================================================="
echo "  Dhondoo Pre-Delete Cluster Verification & DR Export (${TIMESTAMP})"
echo "=================================================================="

# ------------------------------------------------------------------------------
# 1. Pre-Flight Checks (Tools, K8s Connectivity, Git, Running Pods)
# ------------------------------------------------------------------------------
for cmd in kubectl openssl tar gzip base64; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log_err "Required command '$cmd' is not installed."
    exit 1
  fi
done

if ! kubectl cluster-info >/dev/null 2>&1; then
  log_err "Cannot connect to Kubernetes cluster via kubectl. Check KUBECONFIG."
  exit 1
fi
log_ok "Connected to Kubernetes cluster."

if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if [[ -n "$(git status --porcelain)" ]]; then
    log_warn "Local GitOps repository has uncommitted changes:"
    git status --short
    if [[ "$FORCE" != "true" ]]; then
      read -r -p "Continue anyway? [y/N]: " ans
      [[ "${ans,,}" == "y" ]] || exit 1
    fi
  else
    log_ok "GitOps working tree is clean."
  fi
fi

# Check if Prod or Dev app pods are actively serving writes
RUNNING_PROD=$(kubectl get pods -n platform --no-headers 2>/dev/null | grep -c "Running" || true)
RUNNING_DEV=$(kubectl get pods -n platform-dev --no-headers 2>/dev/null | grep -c "Running" || true)
if [[ "$RUNNING_PROD" -gt 0 || "$RUNNING_DEV" -gt 0 ]]; then
  log_warn "Active app pods detected (platform: $RUNNING_PROD, platform-dev: $RUNNING_DEV)."
  log_warn "Recommendation: Switch to INFRA-ONLY via .github/workflows/cluster-env-mode.yml first for a zero-write DB dump."
  if [[ "$FORCE" != "true" ]]; then
    read -r -p "Proceed with live backup while pods are running? [y/N]: " ans
    [[ "${ans,,}" == "y" ]] || exit 1
  fi
fi

# Passphrase setup (required so secrets are never stored plaintext in R2 or disk)
if [[ -z "$PASSPHRASE" ]]; then
  read -r -s -p "Enter encryption passphrase for DR bundle (save this safely!): " PASSPHRASE
  echo ""
  read -r -s -p "Confirm passphrase: " PASSPHRASE_CONFIRM
  echo ""
  if [[ -z "$PASSPHRASE" || "$PASSPHRASE" != "$PASSPHRASE_CONFIRM" ]]; then
    log_err "Passphrases were empty or did not match."
    exit 1
  fi
fi

# ------------------------------------------------------------------------------
# 2. Discover Cloudflare R2 & MySQL Credentials From Cluster
# ------------------------------------------------------------------------------
get_secret_key() {
  local ns="$1" sec="$2" key="$3"
  kubectl get secret "$sec" -n "$ns" -o "jsonpath={.data.${key}}" 2>/dev/null | base64 -d 2>/dev/null || true
}

R2_NS=""
for candidate_ns in database-dev platform platform-dev; do
  if kubectl get secret common-secret -n "$candidate_ns" >/dev/null 2>&1; then
    if [[ -n "$(get_secret_key "$candidate_ns" common-secret CLOUDFLARE_R2_BUCKET_NAME)" ]]; then
      R2_NS="$candidate_ns"
      break
    fi
  fi
done

if [[ -z "$R2_NS" ]]; then
  log_err "Could not find common-secret with CLOUDFLARE_R2_* keys in database-dev, platform, or platform-dev."
  exit 1
fi
log_ok "Found Cloudflare R2 credentials in ${R2_NS}/common-secret."

R2_KEY="$(get_secret_key "$R2_NS" common-secret CLOUDFLARE_R2_ACCESS_KEY_ID)"
R2_SECRET="$(get_secret_key "$R2_NS" common-secret CLOUDFLARE_R2_SECRET_ACCESS_KEY)"
R2_ACCOUNT="$(get_secret_key "$R2_NS" common-secret CLOUDFLARE_R2_ACCOUNT_ID)"
R2_BUCKET="$(get_secret_key "$R2_NS" common-secret CLOUDFLARE_R2_BUCKET_NAME)"
R2_ENDPOINT="https://${R2_ACCOUNT}.r2.cloudflarestorage.com"

if [[ -z "$R2_KEY" || -z "$R2_SECRET" || -z "$R2_ACCOUNT" || -z "$R2_BUCKET" ]]; then
  log_err "One or more CLOUDFLARE_R2_* keys in ${R2_NS}/common-secret are empty."
  exit 1
fi

MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" 2>/dev/null | grep -E '^mysql' | grep -v backup | head -n 1 || true)
MYSQL_ROOT_PASS=$(get_secret_key database-dev mysql-secret MYSQL_ROOT_PASSWORD)

if [[ -z "$MYSQL_POD" || -z "$MYSQL_ROOT_PASS" ]]; then
  log_err "MySQL pod or mysql-secret/MYSQL_ROOT_PASSWORD not found in database-dev."
  exit 1
fi
log_ok "MySQL pod located: database-dev/${MYSQL_POD}"

# Helper to run aws-cli against Cloudflare R2 inside an ephemeral cluster pod
run_r2_cli_pod() {
  local pod_name="dr-r2-check-${RANDOM}"
  local cmd_script="$1"
  kubectl run "$pod_name" -n "$R2_NS" --rm -i --restart=Never --image=amazon/aws-cli:latest --command -- /bin/sh -c "
    set -euo pipefail
    export AWS_ACCESS_KEY_ID='${R2_KEY}'
    export AWS_SECRET_ACCESS_KEY='${R2_SECRET}'
    export AWS_DEFAULT_REGION='auto'
    export R2_ENDPOINT='${R2_ENDPOINT}'
    export R2_BUCKET='${R2_BUCKET}'
    ${cmd_script}
  "
}

# ------------------------------------------------------------------------------
# 3. Trigger Fresh MySQL Backup & Verify R2 /Backup/
# ------------------------------------------------------------------------------
if [[ "$SKIP_BACKUP" == "false" ]]; then
  log_info "Triggering fresh MySQL dump + Cloudflare R2 upload..."

  if kubectl get secret common-secret -n database-dev >/dev/null 2>&1 && kubectl get cronjob mysql-daily-backup -n database-dev >/dev/null 2>&1; then
    BACKUP_JOB="pre-delete-backup-${TIMESTAMP//_/}"
    kubectl delete job "$BACKUP_JOB" -n database-dev --ignore-not-found >/dev/null 2>&1 || true
    kubectl create job --from=cronjob/mysql-daily-backup "$BACKUP_JOB" -n database-dev
    log_info "Waiting up to 10m for CronJob-derived job database-dev/${BACKUP_JOB}..."
    kubectl wait --for=condition=complete "job/${BACKUP_JOB}" -n database-dev --timeout=600s
    kubectl logs -n database-dev "job/${BACKUP_JOB}" --tail=25 || true
    kubectl delete job "$BACKUP_JOB" -n database-dev --ignore-not-found >/dev/null 2>&1 || true
  else
    log_warn "database-dev/common-secret or CronJob missing; running direct pre-delete mysqldump + R2 upload..."
    DUMP_LOCAL="${WORK_DIR}/dhondoo_db_backup_${TIMESTAMP}.sql.gz"
    kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$MYSQL_ROOT_PASS" \
      mysqldump -u root --all-databases --single-transaction --quick | gzip > "$DUMP_LOCAL"
    gzip -t "$DUMP_LOCAL"
    log_ok "Local gzip backup verified ($(du -h "$DUMP_LOCAL" | awk '{print $1}'))."

    # Upload dump to R2 via temporary pod using stdin stream
    POD_UPLOAD="dr-dump-upload-${RANDOM}"
    kubectl run "$POD_UPLOAD" -n "$R2_NS" --rm -i --restart=Never --image=amazon/aws-cli:latest --command -- /bin/sh -c "
      set -euo pipefail
      export AWS_ACCESS_KEY_ID='${R2_KEY}'
      export AWS_SECRET_ACCESS_KEY='${R2_SECRET}'
      export AWS_DEFAULT_REGION='auto'
      cat > /tmp/backup.sql.gz
      aws --endpoint-url '${R2_ENDPOINT}' s3 cp /tmp/backup.sql.gz 's3://${R2_BUCKET}/Backup/dhondoo_db_backup_${TIMESTAMP}.sql.gz'
    " < "$DUMP_LOCAL"
    rm -f "$DUMP_LOCAL"
  fi
fi

log_info "Verifying latest MySQL backup exists in Cloudflare R2 (s3://${R2_BUCKET}/Backup/)..."
LATEST_R2_BACKUP=$(run_r2_cli_pod "aws --endpoint-url \"\$R2_ENDPOINT\" s3 ls \"s3://\$R2_BUCKET/Backup/\" | grep 'dhondoo_db_backup_' | sort | tail -n 1" || true)
if [[ -z "$LATEST_R2_BACKUP" ]]; then
  log_err "No backup found in Cloudflare R2 s3://${R2_BUCKET}/Backup/! DO NOT DELETE OLD CLUSTER."
  exit 1
fi
log_ok "Verified latest R2 backup: ${LATEST_R2_BACKUP}"

# ------------------------------------------------------------------------------
# 4. Capture Database & Kafka Verification Snapshots
# ------------------------------------------------------------------------------
log_info "Capturing database schema & table count inventory..."
kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$MYSQL_ROOT_PASS" mysql -u root -e "
  SELECT table_schema AS db_name, COUNT(*) AS table_count, COALESCE(SUM(table_rows),0) AS approx_rows
  FROM information_schema.tables
  WHERE table_schema NOT IN ('information_schema','mysql','performance_schema','sys')
  GROUP BY table_schema
  ORDER BY table_schema;
" > "${WORK_DIR}/db-inventory.txt"
cat "${WORK_DIR}/db-inventory.txt"

log_info "Capturing Kafka topics & cluster status..."
KAFKA_POD=$(kubectl get pods -n messaging -l strimzi.io/cluster=dhondoo-kafka,strimzi.io/kind=Kafka --no-headers -o custom-columns=":metadata.name" 2>/dev/null | head -n 1 || true)
if [[ -n "$KAFKA_POD" ]]; then
  kubectl exec -i -n messaging "$KAFKA_POD" -- /opt/kafka/bin/kafka-topics.sh \
    --bootstrap-server localhost:9094 --list > "${WORK_DIR}/kafka-topics.txt" 2>/dev/null || true
  kubectl exec -i -n messaging "$KAFKA_POD" -- /opt/kafka/bin/kafka-configs.sh \
    --bootstrap-server localhost:9094 --entity-type users --describe > "${WORK_DIR}/kafka-users.txt" 2>/dev/null || true
  log_ok "Captured Kafka topics & SCRAM user list."
else
  log_warn "Kafka pod not found in messaging namespace; skipping Kafka snapshot."
fi

# ------------------------------------------------------------------------------
# 5. Export Cluster-Only Valuable Secrets (Sealed Secrets Master Keys + TLS)
# ------------------------------------------------------------------------------
log_info "Exporting Bitnami Sealed Secrets master private keys..."
SS_NS="sealed-secrets"
if ! kubectl get secret -n "$SS_NS" -l sealedsecrets.bitnami.com/sealed-secrets-key --no-headers 2>/dev/null | grep -q .; then
  if kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key --no-headers 2>/dev/null | grep -q .; then
    SS_NS="kube-system"
  else
    log_err "No Sealed Secrets master key found in 'sealed-secrets' or 'kube-system'!"
    exit 1
  fi
fi

kubectl get secret -n "$SS_NS" -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > "${WORK_DIR}/sealed-secrets-keys.yaml"
if ! grep -q "tls.key:" "${WORK_DIR}/sealed-secrets-keys.yaml"; then
  log_err "Exported sealed-secrets-keys.yaml does not contain tls.key!"
  exit 1
fi
log_ok "Exported Sealed Secrets master keys from namespace '${SS_NS}'."

log_info "Exporting cert-manager / ingress TLS certificates (if present)..."
kubectl get secret -n platform --field-selector type=kubernetes.io/tls -o yaml > "${WORK_DIR}/tls-platform.yaml" 2>/dev/null || true
kubectl get secret -n platform-dev --field-selector type=kubernetes.io/tls -o yaml > "${WORK_DIR}/tls-platform-dev.yaml" 2>/dev/null || true

log_info "Exporting Argo CD repository credential secrets (for private GitOps repo)..."
kubectl get secret -n argocd -l 'argocd.argoproj.io/secret-type in (repository,repo-creds)' -o yaml > "${WORK_DIR}/argocd-repo-secrets.yaml" 2>/dev/null || true

log_info "Exporting emergency runtime secret backup (mysql-secret & common-secret)..."
{
  kubectl get secret mysql-secret -n database-dev -o yaml 2>/dev/null || true
  echo "---"
  kubectl get secret common-secret -n "$R2_NS" -o yaml 2>/dev/null || true
} > "${WORK_DIR}/emergency-runtime-secrets.yaml"

cat > "${WORK_DIR}/METADATA.txt" <<EOF
export_timestamp_utc=${TIMESTAMP}
sealed_secrets_namespace=${SS_NS}
r2_bucket=${R2_BUCKET}
latest_r2_backup=${LATEST_R2_BACKUP}
git_commit=$(git rev-parse HEAD 2>/dev/null || echo "unknown")
EOF

# ------------------------------------------------------------------------------
# 6. Create Encrypted DR Bundle (Local + Cloudflare R2 /DR-Bundles/)
# ------------------------------------------------------------------------------
log_info "Packing & AES-256 encrypting DR bundle..."
BUNDLE_FILES=(
  "sealed-secrets-keys.yaml"
  "db-inventory.txt"
  "emergency-runtime-secrets.yaml"
  "METADATA.txt"
)
for opt_file in kafka-topics.txt kafka-users.txt tls-platform.yaml tls-platform-dev.yaml argocd-repo-secrets.yaml; do
  if [[ -f "${WORK_DIR}/${opt_file}" ]]; then
    BUNDLE_FILES+=("${opt_file}")
  fi
done
tar -czf "${WORK_DIR}/bundle.tar.gz" -C "$WORK_DIR" "${BUNDLE_FILES[@]}"

LOCAL_BUNDLE="${OUTPUT_DIR}/${BUNDLE_NAME}"
PASSPHRASE="$PASSPHRASE" openssl enc -aes-256-cbc -salt -pbkdf2 -iter 100000 \
  -in "${WORK_DIR}/bundle.tar.gz" \
  -out "$LOCAL_BUNDLE" \
  -pass env:PASSPHRASE
chmod 600 "$LOCAL_BUNDLE"
log_ok "Encrypted DR bundle saved locally: ${LOCAL_BUNDLE}"

log_info "Uploading encrypted DR bundle to Cloudflare R2 (s3://${R2_BUCKET}/DR-Bundles/${BUNDLE_NAME})..."
POD_BUNDLE="dr-bundle-upload-${RANDOM}"
kubectl run "$POD_BUNDLE" -n "$R2_NS" --rm -i --restart=Never --image=amazon/aws-cli:latest --command -- /bin/sh -c "
  set -euo pipefail
  export AWS_ACCESS_KEY_ID='${R2_KEY}'
  export AWS_SECRET_ACCESS_KEY='${R2_SECRET}'
  export AWS_DEFAULT_REGION='auto'
  cat > /tmp/${BUNDLE_NAME}
  aws --endpoint-url '${R2_ENDPOINT}' s3 cp /tmp/${BUNDLE_NAME} 's3://${R2_BUCKET}/DR-Bundles/${BUNDLE_NAME}'
" < "$LOCAL_BUNDLE"

VERIFY_BUNDLE=$(run_r2_cli_pod "aws --endpoint-url \"\$R2_ENDPOINT\" s3 ls \"s3://\$R2_BUCKET/DR-Bundles/${BUNDLE_NAME}\"" || true)
if [[ -z "$VERIFY_BUNDLE" ]]; then
  log_err "Failed to verify DR bundle in Cloudflare R2!"
  exit 1
fi
log_ok "Verified DR bundle in Cloudflare R2: ${VERIFY_BUNDLE}"

echo ""
echo "=================================================================="
echo -e "${GREEN}✅ SAFE TO DELETE OLD CLUSTER / VPS${NC}"
echo "=================================================================="
echo "  1. Fresh MySQL Backup (R2): ${LATEST_R2_BACKUP}"
echo "  2. Encrypted DR Bundle (Local): ${LOCAL_BUNDLE}"
echo "  3. Encrypted DR Bundle (R2):    s3://${R2_BUCKET}/DR-Bundles/${BUNDLE_NAME}"
echo ""
echo "  Copy bundle to your local PC (optional extra safety):"
echo "    scp root@<OLD_VPS_IP>:${LOCAL_BUNDLE} ."
echo ""
echo "  On your NEW VPS, run:"
echo "    bash scripts/new-vps-bootstrap-and-restore.sh --mode PROD-ONLY --from-r2"
echo "    # OR with local bundle:"
echo "    bash scripts/new-vps-bootstrap-and-restore.sh --mode FULL-STACK --bundle /root/${BUNDLE_NAME}"
echo "=================================================================="
