#!/bin/bash
set -euo pipefail

echo "========================================================="
echo " Dhondoo MySQL Credentials & Permissions Synchronization "
echo "========================================================="

# 1. Fetch current passwords from Kubernetes secrets
MYSQL_ROOT_PW=$(kubectl get secret mysql-secret -n database-dev -o jsonpath="{.data.MYSQL_ROOT_PASSWORD}" | base64 -d)
MYSQL_USER_PW=$(kubectl get secret mysql-secret -n database-dev -o jsonpath="{.data.MYSQL_PASSWORD}" | base64 -d)
MYSQL_DB_USER=$(kubectl get secret mysql-secret -n database-dev -o jsonpath="{.data.MYSQL_USER}" | base64 -d || echo "dhondoo")

if [ -z "$MYSQL_DB_USER" ]; then
  MYSQL_DB_USER="dhondoo"
fi

echo "Detected target user: ${MYSQL_DB_USER}"

# 2. Test root password inside MySQL container (local socket)
ROOT_AUTH=""
if kubectl exec -n database-dev deployment/mysql -- mysql -u root -p"${MYSQL_ROOT_PW}" -e "SELECT 1;" >/dev/null 2>&1; then
  echo "✅ Connected with secret MYSQL_ROOT_PASSWORD"
  ROOT_AUTH="-u root -p${MYSQL_ROOT_PW}"
elif kubectl exec -n database-dev deployment/mysql -- mysql -u root -proot123 -e "SELECT 1;" >/dev/null 2>&1; then
  echo "✅ Connected with fallback password (root123)"
  ROOT_AUTH="-u root -proot123"
else
  echo "❌ Could not authenticate as root inside MySQL container."
  exit 1
fi

# 3. Stream SQL to synchronize all users and grant wildcard network access
kubectl exec -i -n database-dev deployment/mysql -- mysql $ROOT_AUTH <<EOF
CREATE DATABASE IF NOT EXISTS \`dhondoo\`;
CREATE DATABASE IF NOT EXISTS \`user\`;
CREATE DATABASE IF NOT EXISTS \`shop\`;
CREATE DATABASE IF NOT EXISTS \`order\`;
CREATE DATABASE IF NOT EXISTS \`chat\`;
CREATE DATABASE IF NOT EXISTS \`notification\`;
CREATE DATABASE IF NOT EXISTS \`superuser\`;
CREATE DATABASE IF NOT EXISTS \`billing\`;
CREATE DATABASE IF NOT EXISTS \`business_operation\`;

-- 1. Synchronize root with network access (%) and localhost
CREATE USER IF NOT EXISTS 'root'@'%' IDENTIFIED BY '${MYSQL_ROOT_PW}';
ALTER USER 'root'@'%' IDENTIFIED BY '${MYSQL_ROOT_PW}';
ALTER USER 'root'@'localhost' IDENTIFIED BY '${MYSQL_ROOT_PW}';
GRANT ALL PRIVILEGES ON *.* TO 'root'@'%' WITH GRANT OPTION;
GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION;

-- 2. Synchronize application user with network access (%)
CREATE USER IF NOT EXISTS '${MYSQL_DB_USER}'@'%' IDENTIFIED BY '${MYSQL_USER_PW}';
ALTER USER '${MYSQL_DB_USER}'@'%' IDENTIFIED BY '${MYSQL_USER_PW}';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_DB_USER}'@'%' WITH GRANT OPTION;

CREATE USER IF NOT EXISTS 'dhondoo'@'%' IDENTIFIED BY '${MYSQL_USER_PW}';
ALTER USER 'dhondoo'@'%' IDENTIFIED BY '${MYSQL_USER_PW}';
GRANT ALL PRIVILEGES ON *.* TO 'dhondoo'@'%' WITH GRANT OPTION;

FLUSH PRIVILEGES;
EOF

echo "========================================================="
echo "✅ MySQL Credentials & Network Privileges Synchronized!"
echo "   - root@% synchronized with MYSQL_ROOT_PASSWORD"
echo "   - ${MYSQL_DB_USER}@% synchronized with MYSQL_PASSWORD"
echo "========================================================="
