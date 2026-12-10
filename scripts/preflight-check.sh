#!/usr/bin/env bash
#
# Dhondoo To - Server Preflight Validator (Read-Only)
# Run before installing k3s, Strimzi, Kafka, MySQL & Argo CD.
#

set -uo pipefail

PASS=0
FAIL=0
WARN=0

MIN_RAM_GB="${MIN_RAM_GB:-8}"
MIN_DISK_GB="${MIN_DISK_GB:-30}"
MIN_CPU_CORES="${MIN_CPU_CORES:-4}"

pass() { echo "[PASS] $1"; ((PASS+=1)); }
fail() { echo "[FAIL] $1"; ((FAIL+=1)); }
warn() { echo "[WARN] $1"; ((WARN+=1)); }

echo "=========================================="
echo " DHONDOO TO SERVER PREFLIGHT VALIDATION"
echo "=========================================="
echo

# 1. CPU architecture & model
ARCH=$(uname -m)
CPU_MODEL=$(awk -F: '/model name/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo "unknown")
echo "[INFO] CPU Model: $CPU_MODEL"

if [[ "$ARCH" == "x86_64" ]]; then
    pass "CPU architecture: $ARCH"
else
    fail "Unsupported CPU architecture: $ARCH (expected x86_64)"
fi

# 2. CPU instruction compatibility (x86-64-v2 + AVX info)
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
        FLAGS_LINE=$(awk -F: '/^flags/ {print $2; exit}' /proc/cpuinfo)
        MISSING=""
        for req in cx16 lahf_lm popcnt pni ssse3 sse4_1 sse4_2; do
            echo "$FLAGS_LINE" | grep -qw "$req" || MISSING="$MISSING $req"
        done
        if [ -z "$MISSING" ]; then
            pass "x86-64-v2 flags supported (bash check)"
        else
            fail "x86-64-v2 missing flags:$MISSING"
        fi
    fi
fi

# 3. CPU cores
CORES=$(nproc)
if (( CORES >= MIN_CPU_CORES )); then
    pass "CPU cores: $CORES"
else
    fail "Insufficient CPU cores: $CORES (minimum $MIN_CPU_CORES)"
fi

# 4. RAM (using MiB with realistic KVM kernel-reserved tolerance: 90% of target GB)
RAM_KB=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
RAM_MB=$((RAM_KB / 1024))
RAM_GIB=$(awk "BEGIN {printf \"%.2f\", $RAM_KB/1024/1024}")
MIN_RAM_MB=$(( (MIN_RAM_GB * 1024 * 90) / 100 ))

if (( RAM_MB >= MIN_RAM_MB )); then
    pass "RAM: ${RAM_GIB}GiB (${RAM_MB}MiB, minimum ~${MIN_RAM_GB}GB)"
else
    fail "Insufficient RAM: ${RAM_GIB}GiB (${RAM_MB}MiB, minimum ${MIN_RAM_GB}GB)"
fi

# 5. Disk space
DISK_KB=$(df -Pk / | awk 'NR==2 {print $4}')
DISK_GB=$((DISK_KB / 1024 / 1024))
if (( DISK_GB >= MIN_DISK_GB )); then
    pass "Root disk free: ${DISK_GB}GB"
else
    fail "Insufficient root disk space: ${DISK_GB}GB (minimum ${MIN_DISK_GB}GB)"
fi

# 6. Operating system
if [ -f /etc/os-release ]; then
    . /etc/os-release
    if [[ "${ID:-}" == "ubuntu" ]]; then
        pass "Operating system: $PRETTY_NAME"
    else
        fail "Expected Ubuntu, detected: ${PRETTY_NAME:-unknown}"
    fi
else
    fail "Cannot identify operating system"
fi

# 7. Systemd & cgroup v2
if command -v systemctl >/dev/null 2>&1 && [[ "$(ps -p 1 -o comm= | tr -d ' ')" == "systemd" ]]; then
    pass "Systemd available (PID 1)"
else
    fail "Systemd is unavailable or not PID 1"
fi

if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    pass "cgroup v2 enabled"
else
    warn "cgroup v2 not detected (older cgroup v1 in use)"
fi

# 8. Time synchronization
if command -v timedatectl >/dev/null 2>&1 && timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -qx "yes"; then
    pass "System clock synchronized (NTP)"
else
    warn "NTP synchronization not confirmed"
fi

# 9. DNS resolution
for domain in github.com quay.io registry-1.docker.io get.k3s.io; do
    if getent hosts "$domain" >/dev/null 2>&1; then
        pass "DNS resolution: $domain"
    else
        fail "DNS resolution failed: $domain"
    fi
done

# 10. Required & bootstrap tools
for tool in curl tar ip awk grep openssl; do
    if command -v "$tool" >/dev/null 2>&1; then
        pass "Required tool available: $tool"
    else
        fail "Missing required tool: $tool"
    fi
done

for tool in python3 jq yq helm kubeseal; do
    if command -v "$tool" >/dev/null 2>&1; then
        pass "Bootstrap tool available: $tool"
    else
        warn "Tool not installed yet (bootstrap will install): $tool"
    fi
done

# 11. Kernel modules & inotify limits
for module in overlay br_netfilter; do
    if grep -qw "$module" /proc/modules; then
        pass "Kernel module loaded: $module"
    elif [ -d "/sys/module/$module" ]; then
        pass "Kernel module available: $module"
    else
        warn "Kernel module not currently loaded: $module (bootstrap will load via modprobe)"
    fi
done

INOTIFY_WATCHES=$(sysctl -n fs.inotify.max_user_watches 2>/dev/null || echo 0)
INOTIFY_INSTANCES=$(sysctl -n fs.inotify.max_user_instances 2>/dev/null || echo 0)
echo "[INFO] Kernel inotify: max_user_watches=${INOTIFY_WATCHES}, max_user_instances=${INOTIFY_INSTANCES}"
if (( INOTIFY_INSTANCES < 512 )); then
    warn "fs.inotify.max_user_instances=${INOTIFY_INSTANCES} is low (bootstrap will raise to 8192)"
else
    pass "fs.inotify.max_user_instances=${INOTIFY_INSTANCES}"
fi

# 12. Swap (informational only)
if [[ "$(swapon --noheadings 2>/dev/null | wc -l)" -eq 0 ]]; then
    pass "Swap is disabled"
else
    echo "[INFO] Swap is enabled (k3s supports swap by default)"
fi

# 13. Container runtime & ports
if command -v k3s >/dev/null 2>&1; then
    pass "k3s installed ($(k3s --version | head -n 1))"
else
    warn "k3s not installed yet (expected on fresh VPS)"
fi

if command -v containerd >/dev/null 2>&1; then
    pass "containerd executable available"
elif command -v k3s >/dev/null 2>&1; then
    echo "[INFO] Using embedded k3s containerd runtime"
else
    warn "Standalone containerd not found; k3s supplies its own runtime"
fi

if command -v ss >/dev/null 2>&1; then
    USED_PORTS=$(ss -tuln | awk '{print $5}' | grep -E ':(80|443|6443)$' | tr '\n' ' ' || true)
    if [ -n "$USED_PORTS" ]; then
        echo "[INFO] Ports currently bound (normal if K3s already running): $USED_PORTS"
    else
        pass "Ports 80, 443, 6443 are free"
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

if (( FAIL > 0 )); then
    echo "RESULT: BLOCKED - Fix critical failures first."
    exit 1
else
    echo "RESULT: PREFLIGHT PASSED"
    echo "Review warnings before installation."
    exit 0
fi
