# 📖 Dhondoo Platform: Operations, Disaster Recovery & Troubleshooting Runbook

> **Purpose:** Yeh document Dhondoo production cluster ke architecture, backup flows, disaster recovery, alert management, aur troubleshooting commands ki complete single-source-of-truth guide hai. Future me kisi bhi issue ya maintenance ke waqt is runbook ko follow karein.

---

## 📑 Table of Contents
1. [Architecture Overview & Namespace Mapping](#1-architecture-overview--namespace-mapping)
2. [Database Architecture & Separation (Prod vs Dev)](#2-database-architecture--separation-prod-vs-dev)
3. [Automated Daily Backup to Cloudflare R2](#3-automated-daily-backup-to-cloudflare-r2)
4. [Disaster Recovery & Test Sandbox Restore](#4-disaster-recovery--test-sandbox-restore)
5. [Monitoring & Alerting Matrix (Telegram & Gmail)](#5-monitoring--alerting-matrix-telegram--gmail)
6. [Emergency Runbooks & Troubleshooting Commands](#6-emergency-runbooks--troubleshooting-commands)
   - [A. Pod CrashLooping / StartupProbe 503](#a-pod-crashlooping--startupprobe-503)
   - [B. Database Connection / MySQL Failure](#b-database-connection--mysql-failure)
   - [C. Backup Failure / Cloudflare R2 Alert](#c-backup-failure--cloudflare-r2-alert)
   - [D. Kafka Authentication / Broker Disconnection](#d-kafka-authentication--broker-disconnection)
   - [E. Ingress & CORS Failure (Web/App OFFLINE)](#e-ingress--cors-failure-webapp-offline)
   - [F. MySQL Workbench SSH Tunnel Connection](#f-mysql-workbench-ssh-tunnel-connection)

---

## 1. Architecture Overview & Namespace Mapping

| Namespace | Components / Workloads | Ingress / Port |
| :--- | :--- | :--- |
| **`platform`** | 10 Production Microservices (`gateway`, `user-service`, `shop-service`, `order-service`, `chat-service`, `billing-service`, `business-operation-service`, `notification-service`, `superuser-service`, `service-registry`) | Traefik Ingress: `api.dhondooto.com` (Port 443/8079) |
| **`platform-dev`** | Development Microservices (Scale: 0 when idle) | Internal / Isolated |
| **`database-dev`** | Centralized MySQL Instance (`mysql-pvc` 10Gi, `mysql-backup-pvc` 20Gi) | Port 3306 (`mysql.database-dev.svc.cluster.local`) |
| **`messaging`** | Kafka Cluster (Strimzi) | Plaintext 9094 (Internal), SCRAM 9092 |
| **`monitoring`** | Prometheus Operator, Alertmanager, Grafana, Node Exporter | Alertmanager Port 9093 |
| **`argocd`** | GitOps Continuous Delivery Controller | Port 80/443 |

---

## 2. Database Architecture & Separation (Prod vs Dev)

Cluster me ek centralized MySQL pod (`database-dev`) chal raha hai jisme Production aur Development ke databases **100% separate (isolated)** hain:

| Microservice | Production Schema (`platform`) | Development Schema (`platform-dev`) | Status |
| :--- | :--- | :--- | :--- |
| **User Service** | `user` | `dev_user` | 🛡️ Isolated |
| **Shop Service** | `shop` | `dev_shop` | 🛡️ Isolated |
| **Order Service** | `order` | `dev_order` | 🛡️ Isolated |
| **Chat Service** | `chat` | `dev_chat` | 🛡️ Isolated |
| **SuperUser Service** | `superuser` | `dev_superuser` | 🛡️ Isolated |
| **Notification Service** | `notification` | `dev_notification` | 🛡️ Isolated |
| **Billing Service** | `dhondoo_billing` | `billing` | 🛡️ Isolated |
| **Business Operation** | `business_operation_db` | `business_operation` | 🛡️ Isolated |

> ⚠️ **Data Safety Rule:** Microservices me `SPRING_JPA_HIBERNATE_DDL_AUTO: update` set hai. Kabhi bhi ise `create` ya `create-drop` na karein, warna existing tables drop ho jayengi.

---

## 3. Automated Daily Backup to Cloudflare R2

- **Cron Schedule:** Rozana **02:00 AM UTC (07:30 AM IST)** (`0 2 * * *`).
- **Cloudflare Bucket:** `development` | **Folder:** `/Backup/`
- **Dual Retention:**
  - **Local Disk (`mysql-backup-pvc`):** Last 7 days rolling backups (`/backups/dhondoo_db_backup_*.sql.gz`).
  - **Cloudflare R2 (Offsite):** Permanent offsite copies.
- **Workflow / Script:**
  - File: `infrastructure/namespaces/storage/mysql-backup-cronjob.yaml`
  - GitHub Workflow: `.github/workflows/mysql-backup-to-r2.yml`

### Manual Backup Trigger Command:
```bash
# Agar kisi deployment se pehle manual backup lena ho:
kubectl delete job manual-backup -n database-dev --ignore-not-found
kubectl create job --from=cronjob/mysql-daily-backup manual-backup -n database-dev
kubectl logs -f -n database-dev -l job-name=manual-backup
```

---

## 4. Disaster Recovery & Test Sandbox Restore

Backup file ko bina live databases ko chhue ek temporary sandbox me test karne ya data read karne ka process:

### A. Restore to Isolated Test Sandbox (`test_restore_sandbox`)
```bash
# 1. Server par restore script execute karein:
cd /opt/Dhondoo-To---gitops
git pull origin main
bash infrastructure/namespaces/storage/restore-to-dev.sh

# Script internally:
# 1. Cloudflare R2 se latest .sql.gz download karta hai
# 2. test_restore_sandbox database create karta hai
# 3. Pura data test_restore_sandbox me load kar deta hai
# 4. Production databases (user, shop, etc.) 100% untouched rehte hain!
```

### B. Verification & Data Copying:
```sql
-- MySQL Workbench me test database ka data check karein:
SELECT COUNT(*) FROM test_restore_sandbox.users;

-- Agar test data ko dev database me copy karna ho:
INSERT INTO dev_user.users SELECT * FROM test_restore_sandbox.users;
```

### C. Clean-up (Test Database Delete Karna):
```bash
MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" | grep -v backup | grep mysql)
MYSQL_PASS=$(kubectl get secret mysql-secret -n database-dev -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d)

kubectl exec -i -n database-dev ${MYSQL_POD} -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root -e "DROP DATABASE test_restore_sandbox;"
```

---

## 5. Monitoring & Alerting Matrix (Telegram & Gmail)

Alerts dispatch via **Alertmanager** (`monitoring` namespace):
- **Telegram Bot:** `@dhondooto_bot` (Chat ID: `5854272148`)
- **Gmail Alerts:** `dhondooto@gmail.com`

| Alert Name | Condition | Severity | Notification Channel |
| :--- | :--- | :--- | :--- |
| **`DhondooMySQLBackupFailed`** | Daily backup dump ya Cloudflare R2 upload fail hone par | 🚨 CRITICAL | Telegram + Email |
| **`DhondooMySQLPodFailed`** | MySQL Database Pod down / crash hone par | 🚨 CRITICAL | Telegram + Email |
| **`DhondooGatewayHigh5xxErrors`** | API Gateway user requests par 500/502/503 throw karne par | 🚨 CRITICAL | Telegram + Email |
| **`DhondooPodCrashLooping`** | Koi bhi service container 15 min me >3 baar restart hone par | 🚨 CRITICAL | Telegram + Email |
| **`DhondooHostHighCPU`** | VPS Host CPU > 85% for 10 minutes | ⚠️ WARNING | Telegram + Email |
| **`DhondooRootDiskLowSpace`** | VPS Root Disk Space < 15% | ⚠️ WARNING | Telegram + Email |
| **`DhondooKafkaAuthFailed`** | Kafka broker disconnect hone par | 🚨 CRITICAL | Telegram + Email |

---

## 6. Emergency Runbooks & Troubleshooting Commands

### A. Pod CrashLooping / StartupProbe 503
```bash
# 1. Crash hone wale pod ka status aur logs check karein:
kubectl get pods -n platform
kubectl describe pod -n platform <POD_NAME>
kubectl logs -n platform <POD_NAME> --tail=50

# 2. Agar pod restart karna ho:
kubectl delete pod -n platform <POD_NAME> --force --grace-period=0
```

---

### B. Database Connection / MySQL Failure
```bash
# 1. MySQL pod status check karein:
kubectl get pods -n database-dev
kubectl logs -n database-dev -l app.kubernetes.io/name=mysql --tail=50

# 2. Database connectivity test karein:
MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" | grep -v backup | grep mysql)
MYSQL_PASS=$(kubectl get secret mysql-secret -n database-dev -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d)
kubectl exec -it -n database-dev ${MYSQL_POD} -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root -e "SHOW DATABASES;"
```

---

### C. Backup Failure / Cloudflare R2 Alert
```bash
# 1. Failed backup job ke logs dekhein:
kubectl get jobs -n database-dev
kubectl logs -n database-dev -l job-name=mysql-daily-backup --tail=50

# 2. Cloudflare R2 credentials secret verify karein:
kubectl get secret common-secret -n database-dev -o jsonpath='{.data.CLOUDFLARE_R2_BUCKET_NAME}' | base64 -d && echo ""
```

---

### D. Kafka Authentication / Broker Disconnection
```bash
# 1. Kafka pod aur bootstrap service check karein:
kubectl get pods,svc -n messaging

# 2. Common ConfigMap me listener port check karein (Must be port 9094 internal plaintext):
kubectl get cm common-config -n platform -o yaml | grep KAFKA_SERVERS
# Output must be: dhondoo-kafka-kafka-bootstrap.messaging.svc.cluster.local:9094
```

---

### E. Ingress & CORS Failure (Web/App OFFLINE)
```bash
# 1. Ingress status check karein:
kubectl get ingress -A

# 2. SSL Certificate check karein:
kubectl get cert -n platform

# 3. Public health & CORS check karein:
curl -i -H "Origin: https://www.dhondooto.com" https://api.dhondooto.com/public/health
```

---

### F. MySQL Workbench SSH Tunnel Connection
Agar MySQL Workbench se VPS connect karna ho:
```bash
# VPS par port-forward background me start karein:
MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" | grep -v backup | grep mysql)
nohup kubectl port-forward -n database-dev pod/${MYSQL_POD} 3306:3306 --address 127.0.0.1 > /dev/null 2>&1 &

# Port verify karein:
nc -zv 127.0.0.1 3306
# Output: Connection to 127.0.0.1 3306 port succeeded!
```
**Workbench Configuration:**
- **Connection Method:** `Standard TCP/IP over SSH`
- **SSH Hostname:** VPS IP | **Username:** `root`
- **MySQL Hostname:** `127.0.0.1` | **Port:** `3306` | **Username:** `root`
- **Password:** `MYSQL_ROOT_PASSWORD` from `mysql-secret`

---

### G. Real-time Log Monitoring & Error Scanning (All Services & Notification Service)

#### 1. Scan All Platform Services for Errors / Exceptions:
```bash
kubectl get pods -n platform --no-headers -o custom-columns=":metadata.name" | while read pod; do
  echo "--- Checking $pod ---"
  kubectl logs -n platform "$pod" --tail=100 | grep -i -E "error|exception|fail|fatal|stacktrace"
done
```

#### 2. Notification Service Live Streaming Logs:
```bash
kubectl logs -n platform -l app.kubernetes.io/name=notification-service --tail=50 -f --prefix=true
```

---

### H. Platform-Dev Safe Live Monitoring (Using `watch` to Avoid "Too Many Open Files")

To avoid `too many open files` (`fsnotify watcher`) errors caused by continuous `kubectl logs -f`, use the `watch` polling method below for each microservice in `platform-dev`:

- **1. Gateway Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/gateway-dev-gateway --tail=50"
  ```
- **2. User Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/user-service-dev-user-service --tail=50"
  ```
- **3. Shop Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/shop-service-dev-shop-service --tail=50"
  ```
- **4. Order Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/order-service-dev-order-service --tail=50"
  ```
- **5. Chat Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/chat-service-dev-chat-service --tail=50"
  ```
- **6. Billing Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/billing-service-dev-billing-service --tail=50"
  ```
- **7. Business Operation Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/business-operation-service-dev-business-operation-service --tail=50"
  ```
- **8. Notification Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/notification-service-dev-notification-service --tail=50"
  ```
- **9. SuperUser Service Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/superuser-service-dev-superuser-service --tail=50"
  ```
- **10. Service Registry Dev:**
  ```bash
  watch -n 5 "kubectl logs -n platform-dev deployment/service-registry-dev-service-registry --tail=50"
  ```

---

### I. Troubleshooting: "too many open files" / fsnotify watcher Error

Agar live logs stream karte waqt yeh error aaye:
`failed to create fsnotify watcher: too many open files`

Iska matlab hai ki Linux server par file watchers (inotify) ya open file descriptor limit exceed ho gayi hai.

#### Solution:
VPS par yeh commands run karke limits increase karein:

```bash
# 1. Increase inotify watches limit permanently
echo "fs.inotify.max_user_watches=524288" | sudo tee -a /etc/sysctl.conf
sudo sysctl -p

# 2. Increase open file descriptors limit for current session
ulimit -n 65535
```
