#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Dhondoo Platform — Script 2: New VPS Zero-to-Running Bootstrap & Restore
# ==============================================================================
# Run this script as root on a FRESH Ubuntu/Debian VPS.
# It performs:
#   1. Installs OS tools (helm, kubectl, k3s, kubeseal, yq, jq, awscli)
#   2. Decrypts DR bundle (from --bundle or Cloudflare R2 --from-r2)
#   3. Restores Bitnami Sealed Secrets master keys BEFORE Argo CD starts
#   4. Installs Argo CD (using infrastructure/argocd/values.yaml) & applies bootstrap/root-app.yaml
#   5. Waits for SealedSecrets decryption, MySQL (database-dev), and Kafka (messaging)
#   6. Restores full MySQL dump from Cloudflare R2 /Backup/ into database-dev
#   7. Runs/verifies Kafka SCRAM sync jobs and restarts/scales Prod & Dev pods per selected --mode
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

REPO_URL="https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git"
REPO_DIR="/opt/Dhondoo-To---gitops"
REPO_BRANCH="main"
GIT_TOKEN="${GITHUB_PAT:-${GIT_TOKEN:-}}"
MODE=""
BUNDLE_PATH=""
FROM_R2=false
SKIP_K3S=false
SKIP_DB_RESTORE=false
SKIP_PREFLIGHT=false
PREFLIGHT_ONLY=false
KUBESEAL_VERSION="${KUBESEAL_VERSION:-0.41.2}"
MIN_RAM_GB="${MIN_RAM_GB:-8}"
MIN_DISK_GB="${MIN_DISK_GB:-30}"
MIN_CPU_CORES="${MIN_CPU_CORES:-4}"
PASSPHRASE="${DR_BUNDLE_PASSPHRASE:-}"

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --mode <MODE>          Target environment mode: PROD-ONLY | DEV-ONLY | FULL-STACK | INFRA-ONLY
  --bundle <path>        Path to encrypted DR bundle (.tar.gz.enc) from Script 1
  --from-r2              Download latest DR bundle from Cloudflare R2 /DR-Bundles/
  --passphrase <secret>  Passphrase to decrypt DR bundle (or set DR_BUNDLE_PASSPHRASE env var)
  --repo <url>           GitOps repository URL (default: ${REPO_URL})
  --git-token <pat>      GitHub PAT for private GitOps repo clone & Argo CD (or set GITHUB_PAT env var)
  --dir <path>           Clone directory on VPS (default: ${REPO_DIR})
  --preflight-only       Run full hardware/CPU/OS/tool-version preflight validation and exit (read-only)
  --skip-preflight       Bypass hardware/OS compatibility preflight gate (not recommended)
  --skip-k3s             Skip K3s installation (if cluster already exists)
  --skip-db-restore      Skip restoring MySQL dump from R2
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --bundle) BUNDLE_PATH="$2"; shift 2 ;;
    --from-r2) FROM_R2=true; shift ;;
    --passphrase) PASSPHRASE="$2"; shift 2 ;;
    --repo) REPO_URL="$2"; shift 2 ;;
    --git-token) GIT_TOKEN="$2"; shift 2 ;;
    --dir) REPO_DIR="$2"; shift 2 ;;
    --preflight-only) PREFLIGHT_ONLY=true; shift ;;
    --skip-preflight) SKIP_PREFLIGHT=true; shift ;;
    --skip-k3s) SKIP_K3S=true; shift ;;
    --skip-db-restore) SKIP_DB_RESTORE=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) log_err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

run_preflight_gate() {
  local errexit_was_set=false
  [[ $- == *e* ]] && { errexit_was_set=true; set +e; }

  local PASS=0 FAIL=0 WARN=0
  pf_pass() { echo "[PASS] $1"; ((PASS+=1)); }
  pf_fail() { echo "[FAIL] $1"; ((FAIL+=1)); }
  pf_warn() { echo "[WARN] $1"; ((WARN+=1)); }

  echo "=========================================="
  echo " DHONDOO TO SERVER PREFLIGHT VALIDATION"
  echo "=========================================="
  echo

  # 1. CPU architecture & model
  local ARCH CPU_MODEL
  ARCH=$(uname -m)
  CPU_MODEL=$(awk -F: '/model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "unknown")
  echo "[INFO] CPU Model: $CPU_MODEL"
  if [[ "$ARCH" == "x86_64" ]]; then
    pf_pass "CPU architecture: $ARCH"
  else
    pf_fail "Unsupported CPU architecture: $ARCH (expected x86_64)"
  fi

  # 2. CPU instruction compatibility (x86-64-v2 + AVX/AVX2)
  if [[ "$ARCH" == "x86_64" ]]; then
    if command -v python3 >/dev/null 2>&1; then
      python3 - <<'PY'
import sys

v2_required = {"cx16", "lahf_lm", "popcnt", "pni", "ssse3", "sse4_1", "sse4_2"}
v3_bonus = {"avx", "avx2"}
cpu_sets = []

try:
    with open("/proc/cpuinfo") as f:
        for block in f.read().strip().split("\n\n"):
            flags = None
            for line in block.splitlines():
                if line.startswith("flags"):
                    flags = set(line.split(":", 1)[1].split())
                    break
            if flags is not None:
                cpu_sets.append(flags)

    if not cpu_sets:
        raise RuntimeError("Cannot read CPU flags")

    available = set.intersection(*cpu_sets)
    missing_v2 = sorted(v2_required - available)
    missing_v3 = sorted(v3_bonus - available)

    if missing_v2:
        print("[FAIL] x86-64-v2 missing flags: " + ", ".join(missing_v2))
        sys.exit(1)

    print(f"[PASS] x86-64-v2 supported by all {len(cpu_sets)} CPU(s)")
    if missing_v3:
        print("[INFO] Optional AVX/AVX2 flags absent (ok for MySQL/Kafka, x86-64-v2 satisfied): " + ", ".join(missing_v3))
    else:
        print("[INFO] AVX/AVX2 flags also supported")
except Exception as e:
    print(f"[FAIL] CPU validation error: {e}")
    sys.exit(1)
PY
      if [ $? -eq 0 ]; then ((PASS+=1)); else ((FAIL+=1)); fi
    else
      local FLAGS_LINE MISSING=""
      FLAGS_LINE=$(awk -F: '/^flags/ {print $2; exit}' /proc/cpuinfo)
      for req in cx16 lahf_lm popcnt pni ssse3 sse4_1 sse4_2; do
        echo "$FLAGS_LINE" | grep -qw "$req" || MISSING="$MISSING $req"
      done
      if [ -z "$MISSING" ]; then
        pf_pass "x86-64-v2 flags supported (bash check)"
      else
        pf_fail "x86-64-v2 missing flags:$MISSING"
      fi
    fi
  fi

  # 3. CPU cores
  local CORES
  CORES=$(nproc)
  if (( CORES >= MIN_CPU_CORES )); then
    pf_pass "CPU cores: $CORES"
  else
    pf_fail "Insufficient CPU cores: $CORES (minimum $MIN_CPU_CORES)"
  fi

  # 4. RAM (MiB check with 90% tolerance for KVM kernel-reserved memory)
  local RAM_KB RAM_MB RAM_GIB MIN_RAM_MB
  RAM_KB=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
  RAM_MB=$((RAM_KB / 1024))
  RAM_GIB=$(awk "BEGIN {printf \"%.2f\", $RAM_KB/1024/1024}")
  MIN_RAM_MB=$(( (MIN_RAM_GB * 1024 * 90) / 100 ))
  if (( RAM_MB >= MIN_RAM_MB )); then
    pf_pass "RAM: ${RAM_GIB}GiB (${RAM_MB}MiB, minimum ~${MIN_RAM_GB}GB)"
  else
    pf_fail "Insufficient RAM: ${RAM_GIB}GiB (${RAM_MB}MiB, minimum ${MIN_RAM_GB}GB)"
  fi

  # 5. Disk space
  local DISK_KB DISK_GB
  DISK_KB=$(df -Pk / | awk 'NR==2 {print $4}')
  DISK_GB=$((DISK_KB / 1024 / 1024))
  if (( DISK_GB >= MIN_DISK_GB )); then
    pf_pass "Root disk free: ${DISK_GB}GB"
  else
    pf_fail "Insufficient root disk space: ${DISK_GB}GB (minimum ${MIN_DISK_GB}GB)"
  fi

  # 6. Operating system
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    if [[ "${ID:-}" == "ubuntu" ]]; then
      pf_pass "Operating system: $PRETTY_NAME"
    else
      pf_fail "Expected Ubuntu, detected: ${PRETTY_NAME:-unknown}"
    fi
  else
    pf_fail "Cannot identify operating system"
  fi

  # 7. Systemd & cgroup v2
  if command -v systemctl >/dev/null 2>&1 && [[ "$(ps -p 1 -o comm= | tr -d ' ')" == "systemd" ]]; then
    pf_pass "Systemd available (PID 1)"
  else
    pf_fail "Systemd is unavailable or not PID 1"
  fi
  if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    pf_pass "cgroup v2 enabled"
  else
    pf_warn "cgroup v2 not detected (older cgroup v1 in use)"
  fi

  # 8. Time synchronization
  if command -v timedatectl >/dev/null 2>&1 && timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -qx "yes"; then
    pf_pass "System clock synchronized (NTP)"
  else
    pf_warn "NTP synchronization not confirmed"
  fi

  # 9. DNS resolution
  for domain in github.com quay.io registry-1.docker.io get.k3s.io; do
    if getent hosts "$domain" >/dev/null 2>&1; then
      pf_pass "DNS resolution: $domain"
    else
      pf_fail "DNS resolution failed: $domain"
    fi
  done

  # 10. Required base tools & installed versions
  for tool in curl tar ip awk grep openssl; do
    if command -v "$tool" >/dev/null 2>&1; then
      pf_pass "Required tool available: $tool"
    else
      pf_fail "Missing required tool: $tool"
    fi
  done

  for tool in python3 jq yq helm kubeseal; do
    if command -v "$tool" >/dev/null 2>&1; then
      local ver=""
      case "$tool" in
        python3)  ver=$(python3 --version 2>&1 | head -n 1) ;;
        jq)       ver=$(jq --version 2>&1 | head -n 1) ;;
        yq)       ver=$(yq --version 2>&1 | head -n 1) ;;
        helm)     ver=$(helm version --short 2>&1 | head -n 1) ;;
        kubeseal) ver=$(kubeseal --version 2>&1 | head -n 1) ;;
      esac
      pf_pass "Bootstrap tool available: $tool (${ver})"
    else
      pf_warn "Tool not installed yet (bootstrap will install): $tool"
    fi
  done

  # 11. Kernel modules & inotify limits
  for module in overlay br_netfilter; do
    if grep -qw "$module" /proc/modules; then
      pf_pass "Kernel module loaded: $module"
    elif [ -d "/sys/module/$module" ]; then
      pf_pass "Kernel module available: $module"
    else
      pf_warn "Kernel module not currently loaded: $module (bootstrap will load via modprobe)"
    fi
  done

  local INOTIFY_WATCHES INOTIFY_INSTANCES
  INOTIFY_WATCHES=$(sysctl -n fs.inotify.max_user_watches 2>/dev/null || echo 0)
  INOTIFY_INSTANCES=$(sysctl -n fs.inotify.max_user_instances 2>/dev/null || echo 0)
  echo "[INFO] Kernel inotify: max_user_watches=${INOTIFY_WATCHES}, max_user_instances=${INOTIFY_INSTANCES}"
  if (( INOTIFY_INSTANCES < 512 )); then
    pf_warn "fs.inotify.max_user_instances=${INOTIFY_INSTANCES} is low (bootstrap will raise to 8192)"
  else
    pf_pass "fs.inotify.max_user_instances=${INOTIFY_INSTANCES}"
  fi

  # 12. Swap (informational)
  if [[ "$(swapon --noheadings 2>/dev/null | wc -l)" -eq 0 ]]; then
    pf_pass "Swap is disabled"
  else
    echo "[INFO] Swap is enabled (k3s supports swap by default)"
  fi

  # 13. Container runtime & ports
  if command -v k3s >/dev/null 2>&1; then
    pf_pass "k3s installed ($(k3s --version | head -n 1))"
  else
    pf_warn "k3s not installed yet (expected on fresh VPS)"
  fi
  if command -v containerd >/dev/null 2>&1; then
    pf_pass "containerd executable available"
  elif command -v k3s >/dev/null 2>&1; then
    echo "[INFO] Using embedded k3s containerd runtime"
  else
    pf_warn "Standalone containerd not found; k3s supplies its own runtime"
  fi
  if command -v ss >/dev/null 2>&1; then
    local USED_PORTS
    USED_PORTS=$(ss -tuln | awk '{print $5}' | grep -E ':(80|443|6443)$' | tr '\n' ' ' || true)
    if [ -n "$USED_PORTS" ]; then
      echo "[INFO] Ports currently bound (normal if K3s already running): $USED_PORTS"
    else
      pf_pass "Ports 80, 443, 6443 are free"
    fi
  fi

  echo
  echo "=========================================="
  echo " VALIDATION SUMMARY"
  echo "=========================================="
  echo "PASS: $PASS"
  echo "FAIL: $FAIL"
  echo "WARN: $WARN"
  echo

  local rc=0
  if (( FAIL > 0 )); then
    echo "RESULT: BLOCKED - Fix critical failures first."
    rc=1
  else
    echo "RESULT: PREFLIGHT PASSED"
    echo "Review warnings before installation."
  fi

  [[ "$errexit_was_set" == "true" ]] && set -e
  return $rc
}

if [[ "$PREFLIGHT_ONLY" == "true" ]]; then
  run_preflight_gate
  exit $?
fi

if [[ "$(id -u)" -ne 0 ]]; then
  log_err "Please run this script as root (sudo bash $0 ...)."
  exit 1
fi

if [[ "$SKIP_PREFLIGHT" == "false" ]]; then
  run_preflight_gate || {
    log_err "Preflight validation FAILED. Fix hardware/OS issues above or pass --skip-preflight to override."
    exit 1
  }
else
  log_warn "Preflight hardware/OS gate skipped (--skip-preflight)."
fi

# Interactive mode menu if --mode was not provided
if [[ -z "$MODE" ]]; then
  echo "Select Target Environment Mode for New VPS:"
  echo "  1) PROD-ONLY   (Production active, Dev sleeping)"
  echo "  2) DEV-ONLY    (Development active, Prod sleeping)"
  echo "  3) FULL-STACK  (Both Production & Development active)"
  echo "  4) INFRA-ONLY  (Only MySQL, Kafka, Argo CD, Monitoring)"
  read -r -p "Enter choice [1-4] (default 1): " choice
  case "${choice:-1}" in
    1) MODE="PROD-ONLY" ;;
    2) MODE="DEV-ONLY" ;;
    3) MODE="FULL-STACK" ;;
    4) MODE="INFRA-ONLY" ;;
    *) log_err "Invalid choice: $choice"; exit 1 ;;
  esac
fi

case "$MODE" in
  PROD-ONLY|DEV-ONLY|FULL-STACK|INFRA-ONLY) ;;
  *) log_err "Invalid --mode '$MODE'. Allowed: PROD-ONLY, DEV-ONLY, FULL-STACK, INFRA-ONLY"; exit 1 ;;
esac

WORK_DIR="$(mktemp -d /tmp/dhondoo-dr-restore.XXXXXX)"
PAUSED_APPS=()
APPS_PAUSED=false

restore_paused_apps() {
  if [[ "$APPS_PAUSED" != "true" ]]; then
    return 0
  fi
  APPS_PAUSED=false
  if (( ${#PAUSED_APPS[@]} > 0 )) && command -v kubectl >/dev/null 2>&1; then
    log_info "Restoring Argo CD automated sync on paused applications..."
    for app in "${PAUSED_APPS[@]}"; do
      if kubectl get application "$app" -n argocd >/dev/null 2>&1; then
        kubectl patch application "$app" -n argocd --type merge -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}' >/dev/null 2>&1 || true
      fi
    done
  fi
}

cleanup() {
  restore_paused_apps || true
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "=================================================================="
echo "  Dhondoo New VPS Bootstrap & Full Recovery (Mode: ${MODE})"
echo "=================================================================="

# ------------------------------------------------------------------------------
# 1. Kernel Tuning (inotify & bridge), Base Tools, yq, Helm, Kubeseal, K3s
# ------------------------------------------------------------------------------
log_info "Applying Kubernetes kernel modules & sysctl tuning (inotify & bridge)..."
cat <<EOF > /etc/modules-load.d/dhondoo-k8s.conf
overlay
br_netfilter
EOF
modprobe overlay >/dev/null 2>&1 || true
modprobe br_netfilter >/dev/null 2>&1 || true

cat <<EOF > /etc/sysctl.d/99-dhondoo-k8s.conf
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 8192
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward = 1
EOF
sysctl --system >/dev/null 2>&1 || sysctl -p /etc/sysctl.d/99-dhondoo-k8s.conf >/dev/null 2>&1 || true
log_ok "Kernel tuning applied (fs.inotify.max_user_instances=8192, max_user_watches=524288)."

log_info "Installing base OS dependencies..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq curl wget git jq openssl tar gzip ca-certificates gnupg unzip python3 >/dev/null

if ! command -v yq >/dev/null 2>&1; then
  log_info "Installing yq v4..."
  curl -fsSL "https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_amd64" -o /usr/local/bin/yq
  chmod +x /usr/local/bin/yq
fi

if ! command -v helm >/dev/null 2>&1; then
  log_info "Installing Helm..."
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

if ! command -v kubeseal >/dev/null 2>&1; then
  log_info "Installing kubeseal v${KUBESEAL_VERSION}..."
  curl -fsSL "https://github.com/bitnami-labs/sealed-secrets/releases/download/v${KUBESEAL_VERSION}/kubeseal-${KUBESEAL_VERSION}-linux-amd64.tar.gz" -o "${WORK_DIR}/kubeseal.tar.gz"
  tar -xzf "${WORK_DIR}/kubeseal.tar.gz" -C "${WORK_DIR}"
  install "${WORK_DIR}/kubeseal" /usr/local/bin/kubeseal
fi

if [[ "$SKIP_K3S" == "false" ]] && ! command -v k3s >/dev/null 2>&1; then
  log_info "Installing K3s Kubernetes cluster (with Traefik ingress)..."
  curl -sfL https://get.k3s.io | sh -
fi

mkdir -p /root/.kube
if [[ -f /etc/rancher/k3s/k3s.yaml ]]; then
  cp /etc/rancher/k3s/k3s.yaml /root/.kube/config
  chmod 600 /root/.kube/config
  export KUBECONFIG=/root/.kube/config
  if ! grep -q 'KUBECONFIG=/root/.kube/config' /root/.bashrc 2>/dev/null; then
    echo 'export KUBECONFIG=/root/.kube/config' >> /root/.bashrc
  fi
fi

log_info "Waiting for Kubernetes node to register and become Ready..."
for _ in $(seq 1 30); do
  if kubectl get nodes --no-headers 2>/dev/null | grep -q .; then
    break
  fi
  sleep 2
done
kubectl wait --for=condition=Ready node --all --timeout=180s
log_ok "Kubernetes cluster & tools ready (KUBECONFIG persisted in /root/.bashrc)."

# ------------------------------------------------------------------------------
# 2. Clone or Update GitOps Repository
# ------------------------------------------------------------------------------
CLONE_URL="$REPO_URL"
if [[ -n "$GIT_TOKEN" && "$REPO_URL" == https://* && "$REPO_URL" != *@* ]]; then
  CLONE_URL="${REPO_URL/https:\/\//https:\/\/x-access-token:${GIT_TOKEN}@}"
fi

if [[ -d "${REPO_DIR}/.git" ]]; then
  log_info "Updating existing GitOps repository in ${REPO_DIR}..."
  git -C "$REPO_DIR" fetch origin
  git -C "$REPO_DIR" checkout "$REPO_BRANCH"
  git -C "$REPO_DIR" pull --ff-only origin "$REPO_BRANCH"
else
  log_info "Cloning GitOps repository into ${REPO_DIR}..."
  if ! GIT_TERMINAL_PROMPT=0 git clone --branch "$REPO_BRANCH" "$CLONE_URL" "$REPO_DIR" 2>/dev/null; then
    if [[ -z "$GIT_TOKEN" && "$REPO_URL" == https://* ]]; then
      log_warn "Private repo clone requires authentication (or pass --repo git@github.com:... / --git-token <PAT>)."
      read -r -s -p "Enter GitHub Personal Access Token (repo read): " GIT_TOKEN
      echo ""
      CLONE_URL="${REPO_URL/https:\/\//https:\/\/x-access-token:${GIT_TOKEN}@}"
      GIT_TERMINAL_PROMPT=0 git clone --branch "$REPO_BRANCH" "$CLONE_URL" "$REPO_DIR"
    else
      log_err "Failed to clone ${REPO_URL}."
      exit 1
    fi
  fi
fi
cd "$REPO_DIR"
log_ok "GitOps repo ready at ${REPO_DIR}"

# ------------------------------------------------------------------------------
# 3. Fetch & Decrypt DR Bundle + Restore Sealed Secrets Master Key FIRST
# ------------------------------------------------------------------------------
if [[ "$FROM_R2" == "true" && -z "$BUNDLE_PATH" ]]; then
  if ! command -v aws >/dev/null 2>&1; then
    log_info "Installing AWS CLI v2 to fetch DR bundle from Cloudflare R2..."
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "${WORK_DIR}/awscliv2.zip"
    unzip -q "${WORK_DIR}/awscliv2.zip" -d "${WORK_DIR}"
    "${WORK_DIR}/aws/install" --update >/dev/null
  fi

  R2_ACCOUNT="${CLOUDFLARE_R2_ACCOUNT_ID:-}"
  R2_BUCKET="${CLOUDFLARE_R2_BUCKET_NAME:-}"
  R2_KEY="${CLOUDFLARE_R2_ACCESS_KEY_ID:-}"
  R2_SECRET="${CLOUDFLARE_R2_SECRET_ACCESS_KEY:-}"

  [[ -n "$R2_ACCOUNT" ]] || read -r -p "Cloudflare R2 Account ID: " R2_ACCOUNT
  [[ -n "$R2_BUCKET" ]]  || read -r -p "Cloudflare R2 Bucket Name: " R2_BUCKET
  [[ -n "$R2_KEY" ]]     || read -r -p "Cloudflare R2 Access Key ID: " R2_KEY
  if [[ -z "$R2_SECRET" ]]; then
    read -r -s -p "Cloudflare R2 Secret Access Key: " R2_SECRET
    echo ""
  fi

  export AWS_ACCESS_KEY_ID="$R2_KEY"
  export AWS_SECRET_ACCESS_KEY="$R2_SECRET"
  export AWS_DEFAULT_REGION="auto"
  R2_ENDPOINT="https://${R2_ACCOUNT}.r2.cloudflarestorage.com"

  LATEST_BUNDLE=$(aws --endpoint-url "$R2_ENDPOINT" s3 ls "s3://${R2_BUCKET}/DR-Bundles/" | grep 'dhondoo-dr-bundle-' | sort | tail -n 1 | awk '{print $4}')
  if [[ -z "$LATEST_BUNDLE" ]]; then
    log_err "No DR bundle found in s3://${R2_BUCKET}/DR-Bundles/."
    exit 1
  fi
  BUNDLE_PATH="${WORK_DIR}/${LATEST_BUNDLE}"
  log_info "Downloading ${LATEST_BUNDLE} from Cloudflare R2..."
  aws --endpoint-url "$R2_ENDPOINT" s3 cp "s3://${R2_BUCKET}/DR-Bundles/${LATEST_BUNDLE}" "$BUNDLE_PATH"
  log_ok "Downloaded DR bundle from R2."
fi

RESTORE_SEALED_KEY=false
if [[ -n "$BUNDLE_PATH" ]]; then
  if [[ ! -f "$BUNDLE_PATH" ]]; then
    log_err "Bundle file not found: $BUNDLE_PATH"
    exit 1
  fi
  if [[ -z "$PASSPHRASE" ]]; then
    read -r -s -p "Enter DR bundle decryption passphrase: " PASSPHRASE
    echo ""
  fi

  mkdir -p "${WORK_DIR}/extracted"
  PASSPHRASE="$PASSPHRASE" openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 \
    -in "$BUNDLE_PATH" \
    -out "${WORK_DIR}/bundle.tar.gz" \
    -pass env:PASSPHRASE
  tar -xzf "${WORK_DIR}/bundle.tar.gz" -C "${WORK_DIR}/extracted"
  RESTORE_SEALED_KEY=true

  apply_sanitized_k8s_yaml() {
    local yaml_file="$1"
    yq 'del(.metadata.resourceVersion, .metadata.uid, .metadata.creationTimestamp, .metadata.managedFields, .metadata.selfLink, .metadata.annotations."kubectl.kubernetes.io/last-applied-configuration") | del(.items[].metadata.resourceVersion, .items[].metadata.uid, .items[].metadata.creationTimestamp, .items[].metadata.managedFields, .items[].metadata.selfLink, .items[].metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")' "$yaml_file" \
      | kubectl apply -f -
  }

  if [[ -f "${WORK_DIR}/extracted/sealed-secrets-keys.yaml" ]]; then
    log_info "Pre-restoring Sealed Secrets master keys into namespace 'sealed-secrets'..."
    kubectl create namespace sealed-secrets --dry-run=client -o yaml | kubectl apply -f -
    apply_sanitized_k8s_yaml "${WORK_DIR}/extracted/sealed-secrets-keys.yaml"
    log_ok "Sealed Secrets master keys restored BEFORE Argo CD controller boot!"
  else
    log_err "sealed-secrets-keys.yaml missing inside DR bundle!"
    exit 1
  fi

  # Optional: pre-restore TLS secrets if present
  for tls_file in tls-platform.yaml tls-platform-dev.yaml; do
    if [[ -s "${WORK_DIR}/extracted/${tls_file}" ]] && grep -q "kind: Secret" "${WORK_DIR}/extracted/${tls_file}"; then
      ns="${tls_file#tls-}"
      ns="${ns%.yaml}"
      kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
      apply_sanitized_k8s_yaml "${WORK_DIR}/extracted/${tls_file}" || true
    fi
  done
else
  log_warn "No DR bundle supplied (--bundle / --from-r2). SealedSecrets controller will generate a NEW keypair."
  log_warn "You will need to update GitHub SEALED_SECRETS_CERT & DEV_SEALED_SECRETS_CERT and re-run sealed-secrets workflows."
fi

# ------------------------------------------------------------------------------
# 4. Install Argo CD & Bootstrap Root App-of-Apps
# ------------------------------------------------------------------------------
log_info "Installing / upgrading Argo CD using infrastructure/argocd/values.yaml..."
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install argocd argo/argo-cd \
  --namespace argocd \
  -f "${REPO_DIR}/infrastructure/argocd/values.yaml" \
  --wait --timeout 10m
log_ok "Argo CD is up and healthy."

if [[ -s "${WORK_DIR}/extracted/argocd-repo-secrets.yaml" ]] && grep -q "kind: Secret" "${WORK_DIR}/extracted/argocd-repo-secrets.yaml"; then
  log_info "Restoring Argo CD repository credentials from DR bundle..."
  apply_sanitized_k8s_yaml "${WORK_DIR}/extracted/argocd-repo-secrets.yaml"
  log_ok "Argo CD repository credentials restored."
elif [[ -n "$GIT_TOKEN" ]]; then
  log_info "Creating Argo CD private repository credential secret using provided GitHub token..."
  kubectl create secret generic argocd-repo-dhondoo-gitops \
    -n argocd \
    --from-literal=type=git \
    --from-literal=url="https://github.com/Amarjeetlocato/Dhondoo-To---gitops.git" \
    --from-literal=username=x-access-token \
    --from-literal=password="$GIT_TOKEN" \
    --dry-run=client -o yaml \
    | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
    | kubectl apply -f -
  log_ok "Argo CD private repository secret configured."
fi

log_info "Applying bootstrap/root-app.yaml..."
kubectl apply -f "${REPO_DIR}/bootstrap/root-app.yaml"
log_ok "Argo CD Root App applied. Waiting for SealedSecrets, MySQL, and Kafka..."

# ------------------------------------------------------------------------------
# 5. Wait for Secrets, MySQL, and Strimzi Kafka
# ------------------------------------------------------------------------------
wait_for_secret() {
  local ns="$1" name="$2" tries=90
  log_info "Waiting for decrypted Secret ${ns}/${name}..."
  for ((i=1; i<=tries; i++)); do
    if kubectl get secret "$name" -n "$ns" >/dev/null 2>&1; then
      log_ok "Secret ${ns}/${name} is ready."
      return 0
    fi
    sleep 5
  done
  log_err "Timed out waiting for Secret ${ns}/${name}."
  return 1
}

if [[ "$RESTORE_SEALED_KEY" == "true" ]]; then
  wait_for_secret database-dev mysql-secret
  if [[ "$MODE" == "PROD-ONLY" || "$MODE" == "FULL-STACK" ]]; then
    wait_for_secret platform common-secret
  fi
  if [[ "$MODE" == "DEV-ONLY" || "$MODE" == "FULL-STACK" ]]; then
    wait_for_secret platform-dev common-secret
  fi
else
  kubectl rollout status deployment -n sealed-secrets --timeout=300s || true
  if kubectl get secret mysql-secret -n database-dev >/dev/null 2>&1 && {
    kubectl get secret common-secret -n database-dev >/dev/null 2>&1 ||
    kubectl get secret common-secret -n platform >/dev/null 2>&1 ||
    kubectl get secret common-secret -n platform-dev >/dev/null 2>&1
  }; then
    log_ok "Re-sealed secrets are already decrypted in cluster; proceeding with DB restore & startup."
  else
    log_warn "Printing new Sealed Secrets public certificate (copy this to GitHub Secrets):"
    kubeseal --controller-name=sealed-secrets --controller-namespace=sealed-secrets --fetch-cert || true
    if [[ "$SKIP_DB_RESTORE" == "false" ]]; then
      log_err "Cannot auto-decrypt secrets without restored key. Update SEALED_SECRETS_CERT / DEV_SEALED_SECRETS_CERT in GitHub, run sealed-secrets workflows, wait for Argo CD to sync, then re-run with --skip-k3s."
      exit 1
    fi
  fi
fi

# Wait for MySQL pod in database-dev
log_info "Waiting for MySQL pod in database-dev..."
for i in $(seq 1 60); do
  MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" 2>/dev/null | grep -E '^mysql' | grep -v backup | head -n 1 || true)
  if [[ -n "$MYSQL_POD" ]] && kubectl wait --for=condition=Ready "pod/${MYSQL_POD}" -n database-dev --timeout=10s >/dev/null 2>&1; then
    break
  fi
  sleep 5
done
MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" 2>/dev/null | grep -E '^mysql' | grep -v backup | head -n 1 || true)
if [[ -z "$MYSQL_POD" ]]; then
  log_err "MySQL pod did not become Ready in database-dev."
  exit 1
fi
log_ok "MySQL pod Ready: database-dev/${MYSQL_POD}"

# Wait for Strimzi Kafka cluster
log_info "Waiting for Strimzi Kafka cluster (dhondoo-kafka) in messaging..."
for _ in $(seq 1 30); do
  if kubectl get kafka/dhondoo-kafka -n messaging >/dev/null 2>&1; then
    break
  fi
  sleep 5
done
kubectl wait kafka/dhondoo-kafka --for=condition=Ready -n messaging --timeout=600s || log_warn "Kafka Ready wait timed out; continuing to check broker..."
log_ok "Strimzi Kafka cluster checked."

# ------------------------------------------------------------------------------
# 6. Restore Full MySQL Databases From Cloudflare R2 /Backup/
# ------------------------------------------------------------------------------
get_secret_key() {
  kubectl get secret "$2" -n "$1" -o "jsonpath={.data.${3}}" 2>/dev/null | base64 -d 2>/dev/null || true
}

if [[ "$SKIP_DB_RESTORE" == "false" ]]; then
  log_info "Temporarily pausing app deployments during MySQL restore to prevent DDL race..."
  mapfile -t PAUSED_APPS < <(
    {
      echo "dhondoo-root"
      echo "platform"
      echo "platform-dev"
      kubectl get applications -n argocd -o jsonpath='{range .items[?(@.spec.destination.namespace=="platform")]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true
      kubectl get applications -n argocd -o jsonpath='{range .items[?(@.spec.destination.namespace=="platform-dev")]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true
    } | awk 'NF && !seen[$0]++'
  )
  APPS_PAUSED=true
  for app in "${PAUSED_APPS[@]}"; do
    if kubectl get application "$app" -n argocd >/dev/null 2>&1; then
      kubectl patch application "$app" -n argocd --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}' >/dev/null 2>&1 || true
    fi
  done
  kubectl scale deployment --all --replicas=0 -n platform 2>/dev/null || true
  kubectl scale deployment --all --replicas=0 -n platform-dev 2>/dev/null || true
  kubectl wait --for=delete pod --all -n platform --timeout=60s >/dev/null 2>&1 || true
  kubectl wait --for=delete pod --all -n platform-dev --timeout=60s >/dev/null 2>&1 || true

  R2_SECRET_NS=""
  for ns in database-dev platform platform-dev; do
    if [[ -n "$(get_secret_key "$ns" common-secret CLOUDFLARE_R2_BUCKET_NAME)" ]]; then
      R2_SECRET_NS="$ns"
      break
    fi
  done
  if [[ -z "$R2_SECRET_NS" ]]; then
    log_err "Could not locate decrypted common-secret with R2 credentials in cluster."
    exit 1
  fi

  R2_KEY="$(get_secret_key "$R2_SECRET_NS" common-secret CLOUDFLARE_R2_ACCESS_KEY_ID)"
  R2_SECRET="$(get_secret_key "$R2_SECRET_NS" common-secret CLOUDFLARE_R2_SECRET_ACCESS_KEY)"
  R2_ACCOUNT="$(get_secret_key "$R2_SECRET_NS" common-secret CLOUDFLARE_R2_ACCOUNT_ID)"
  R2_BUCKET="$(get_secret_key "$R2_SECRET_NS" common-secret CLOUDFLARE_R2_BUCKET_NAME)"
  MYSQL_ROOT_PASS="$(get_secret_key database-dev mysql-secret MYSQL_ROOT_PASSWORD)"

  if ! command -v aws >/dev/null 2>&1; then
    log_info "Installing AWS CLI v2 to download MySQL backup from Cloudflare R2..."
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "${WORK_DIR}/awscliv2.zip"
    unzip -q "${WORK_DIR}/awscliv2.zip" -d "${WORK_DIR}"
    "${WORK_DIR}/aws/install" --update >/dev/null
  fi

  log_info "Downloading latest MySQL backup from Cloudflare R2 (s3://${R2_BUCKET}/Backup/)..."
  DUMP_GZ="${WORK_DIR}/latest_restore.sql.gz"
  R2_ENDPOINT="https://${R2_ACCOUNT}.r2.cloudflarestorage.com"
  LATEST_BACKUP=$(AWS_ACCESS_KEY_ID="$R2_KEY" AWS_SECRET_ACCESS_KEY="$R2_SECRET" AWS_DEFAULT_REGION="auto" \
    aws --endpoint-url "$R2_ENDPOINT" s3 ls "s3://${R2_BUCKET}/Backup/" | grep 'dhondoo_db_backup_' | sort | tail -n 1 | awk '{print $4}')
  if [[ -z "$LATEST_BACKUP" ]]; then
    log_err "No backup found in Cloudflare R2 s3://${R2_BUCKET}/Backup/!"
    exit 1
  fi
  log_info "Fetching: ${LATEST_BACKUP}"
  AWS_ACCESS_KEY_ID="$R2_KEY" AWS_SECRET_ACCESS_KEY="$R2_SECRET" AWS_DEFAULT_REGION="auto" \
    aws --endpoint-url "$R2_ENDPOINT" s3 cp "s3://${R2_BUCKET}/Backup/${LATEST_BACKUP}" "$DUMP_GZ"

  gzip -t "$DUMP_GZ"
  log_ok "Downloaded & verified R2 MySQL backup ($(du -h "$DUMP_GZ" | awk '{print $1}'))."

  log_info "Restoring application databases into database-dev/${MYSQL_POD} (preserving mysql system grant tables)..."
  gunzip -c "$DUMP_GZ" \
    | awk '
      /^(-- Current Database: `?(mysql|sys|performance_schema|information_schema)`?`?$|CREATE DATABASE .*`?(mysql|sys|performance_schema|information_schema)`?([ ;]|$)|USE `?(mysql|sys|performance_schema|information_schema)`?;)/ { skip=1; next }
      /^(-- Current Database: |CREATE DATABASE |USE )/ { skip=0 }
      !skip { print }
    ' \
    | kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$MYSQL_ROOT_PASS" mysql -u root --force

  kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$MYSQL_ROOT_PASS" mysql -u root -e "FLUSH PRIVILEGES;"
  log_ok "Full MySQL restore completed!"

  log_info "Restored databases:"
  kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$MYSQL_ROOT_PASS" mysql -u root -e "SHOW DATABASES;"
  if [[ -f "${WORK_DIR}/extracted/db-inventory.txt" ]]; then
    echo "--- Expected inventory from old cluster ---"
    cat "${WORK_DIR}/extracted/db-inventory.txt"
  fi
fi

# ------------------------------------------------------------------------------
# 7. Ensure Kafka SCRAM Sync & Re-Enable Argo CD / Start Pods According to Mode
# ------------------------------------------------------------------------------
run_kafka_sync_job() {
  local ns="$1"
  local yaml_path="$2"
  local label="$3"
  local job_name="dr-kafka-sync-$(date +%s)-${RANDOM}"

  if [[ ! -f "$yaml_path" ]]; then
    log_warn "${label} Kafka sync manifest not found: ${yaml_path}"
    return 0
  fi

  log_info "Running one-off ${label} Kafka SCRAM sync job (${ns}/${job_name})..."
  yq eval "
    .metadata.name = \"${job_name}\" |
    del(.metadata.annotations.\"argocd.argoproj.io/hook\") |
    del(.metadata.annotations.\"argocd.argoproj.io/hook-delete-policy\") |
    del(.metadata.resourceVersion, .metadata.uid, .metadata.creationTimestamp)
  " "$yaml_path" | kubectl apply -f - >/dev/null

  if kubectl wait --for=condition=complete "job/${job_name}" -n "$ns" --timeout=180s; then
    log_ok "${label} Kafka SCRAM sync completed."
    kubectl delete job "$job_name" -n "$ns" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  else
    log_warn "${label} Kafka SCRAM sync (${ns}/${job_name}) did not finish within 180s; recent logs:"
    kubectl logs -n "$ns" "job/${job_name}" --tail=20 2>/dev/null || true
  fi
}

sync_mysql_users() {
  local root_pass mysql_user mysql_pass sql=""
  root_pass="$(get_secret_key database-dev mysql-secret MYSQL_ROOT_PASSWORD)"
  if [[ -z "$root_pass" ]]; then
    log_warn "MYSQL_ROOT_PASSWORD missing; skipping MySQL user grant sync."
    return 0
  fi

  append_mysql_user_sql() {
    local raw_user="$1" raw_pass="$2"
    [[ -n "$raw_user" && -n "$raw_pass" ]] || return 0
    local u_esc="${raw_user//\'/\'\'}"
    local p_esc="${raw_pass//\'/\'\'}"
    sql+="CREATE USER IF NOT EXISTS '${u_esc}'@'%' IDENTIFIED BY '${p_esc}';"$'\n'
    sql+="ALTER USER '${u_esc}'@'%' IDENTIFIED BY '${p_esc}';"$'\n'
    sql+="GRANT ALL PRIVILEGES ON *.* TO '${u_esc}'@'%' WITH GRANT OPTION;"$'\n'
  }

  mysql_user="$(get_secret_key database-dev mysql-secret MYSQL_USER)"
  mysql_pass="$(get_secret_key database-dev mysql-secret MYSQL_PASSWORD)"
  append_mysql_user_sql "$mysql_user" "$mysql_pass"
  append_mysql_user_sql "whoami" "$mysql_pass"
  append_mysql_user_sql "dhondoo" "$mysql_pass"
  append_mysql_user_sql "Dhondoo" "$mysql_pass"

  for ns in platform platform-dev; do
    local u p
    u="$(get_secret_key "$ns" common-secret DB_USERNAME)"
    p="$(get_secret_key "$ns" common-secret DB_PASSWORD)"
    append_mysql_user_sql "$u" "$p"
  done

  if [[ -n "$sql" ]]; then
    sql+="FLUSH PRIVILEGES;"$'\n'
    log_info "Synchronizing MySQL application user grants (Prod & Dev, case-sensitive)..."
    printf '%s' "$sql" | kubectl exec -i -n database-dev "$MYSQL_POD" -- env MYSQL_PWD="$root_pass" mysql -u root
    log_ok "MySQL user grants synchronized."
  fi
}

sync_mysql_users

ensure_database_common_secret() {
  if kubectl get secret common-secret -n database-dev >/dev/null 2>&1; then
    return 0
  fi
  for src_ns in platform-dev platform; do
    if [[ -n "$(get_secret_key "$src_ns" common-secret CLOUDFLARE_R2_BUCKET_NAME)" ]]; then
      log_info "Copying ${src_ns}/common-secret to database-dev for mysql-daily-backup CronJob..."
      kubectl get secret common-secret -n "$src_ns" -o json \
        | jq 'del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.ownerReferences, .metadata.annotations["kubectl.kubernetes.io/last-applied-configuration"]) | .metadata.namespace = "database-dev"' \
        | kubectl apply -f - >/dev/null
      log_ok "database-dev/common-secret ready."
      return 0
    fi
  done
  log_warn "common-secret with R2 keys not found in platform/platform-dev; mysql-daily-backup CronJob will need it."
}

ensure_database_common_secret

log_info "Ensuring Kafka SCRAM credentials & ACLs are synchronized..."
if [[ "$MODE" == "PROD-ONLY" || "$MODE" == "FULL-STACK" ]]; then
  run_kafka_sync_job "platform" "${REPO_DIR}/environments/production/secrets/platform/kafka-sync-job.yaml" "Prod"
fi
if [[ "$MODE" == "DEV-ONLY" || "$MODE" == "FULL-STACK" ]]; then
  run_kafka_sync_job "platform-dev" "${REPO_DIR}/environments/development/secrets/platform/kafka-sync-job.yaml" "Dev"
fi

# Re-enable Argo CD automated sync on paused applications
restore_paused_apps

# Scale active environments cleanly (avoid RollingUpdate double-pod CPU surge on 4-vCPU nodes)
start_env_deployments() {
  local ns="$1"
  local label="$2"
  log_info "Starting ${label} pods in namespace '${ns}'..."
  kubectl scale deployment --all --replicas=1 -n "$ns" 2>/dev/null || true
  if [[ "$SKIP_DB_RESTORE" == "true" ]]; then
    local bad_pods
    bad_pods=$(kubectl get pods -n "$ns" --no-headers 2>/dev/null \
      | awk '$2 !~ /^1\/1$/ || $3 != "Running" {print $1}')
    if [[ -n "$bad_pods" ]]; then
      echo "$bad_pods" | xargs -r kubectl delete pod -n "$ns" --wait=false >/dev/null 2>&1 || true
    fi
  fi
}

if [[ "$MODE" == "PROD-ONLY" || "$MODE" == "FULL-STACK" ]]; then
  start_env_deployments "platform" "Production"
fi
if [[ "$MODE" == "DEV-ONLY" || "$MODE" == "FULL-STACK" ]]; then
  start_env_deployments "platform-dev" "Development"
fi
if [[ "$MODE" == "INFRA-ONLY" || "$MODE" == "DEV-ONLY" ]]; then
  kubectl scale deployment --all --replicas=0 -n platform 2>/dev/null || true
fi
if [[ "$MODE" == "INFRA-ONLY" || "$MODE" == "PROD-ONLY" ]]; then
  kubectl scale deployment --all --replicas=0 -n platform-dev 2>/dev/null || true
fi

log_info "Verifying Traefik LoadBalancer & Cert-Manager readiness..."
kubectl rollout status deployment/traefik -n kube-system --timeout=180s >/dev/null 2>&1 || log_warn "Traefik deployment still stabilizing."
kubectl rollout status deployment/cert-manager -n cert-manager --timeout=180s >/dev/null 2>&1 || log_warn "Cert-Manager still stabilizing."

ARGOCD_PASS=$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" 2>/dev/null | base64 -d || echo "<check argocd-initial-admin-secret>")
PUBLIC_IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')

echo ""
echo "=================================================================="
echo -e "${GREEN}🚀 NEW VPS BOOTSTRAP & RECOVERY COMPLETED (Mode: ${MODE})${NC}"
echo "=================================================================="
echo "  VPS Public IP:            ${PUBLIC_IP}"
echo "  Argo CD Admin Password:   ${ARGOCD_PASS}"
echo ""
echo "  IMPORTANT NEXT STEPS:"
echo "  1. Update DNS (Cloudflare) -> ${PUBLIC_IP}:"
echo "     - api.dhondooto.com     (Production Gateway)"
echo "     - dev-api.dhondooto.com (Development Gateway, if ingress.enabled=true)"
echo "  2. If Git branch replicaCount differs from '${MODE}', run GitHub workflow"
echo "     '.github/workflows/cluster-env-mode.yml' with Mode='${MODE}' so Argo CD selfHeal keeps it permanent."
echo "  3. Verify cluster health, ingress & TLS certificates:"
echo "     kubectl get applications -n argocd"
echo "     kubectl get svc -n kube-system traefik && kubectl get ingress,certificate,clusterissuer -A"
echo "     for ns in database-dev messaging platform platform-dev; do kubectl get pods -n \"\$ns\"; done"
echo "=================================================================="
