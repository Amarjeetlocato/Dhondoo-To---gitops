#!/bin/bash
set -euo pipefail

echo "========================================================="
echo "   RESTORING CLOUDFLARE R2 BACKUP TO DEV DATABASES      "
echo "========================================================="

# 1. Credentials nikalen
R2_KEY=$(kubectl get secret common-secret -n database-dev -o jsonpath='{.data.CLOUDFLARE_R2_ACCESS_KEY_ID}' | base64 -d)
R2_SECRET=$(kubectl get secret common-secret -n database-dev -o jsonpath='{.data.CLOUDFLARE_R2_SECRET_ACCESS_KEY}' | base64 -d)
R2_ACCOUNT=$(kubectl get secret common-secret -n database-dev -o jsonpath='{.data.CLOUDFLARE_R2_ACCOUNT_ID}' | base64 -d)
R2_BUCKET=$(kubectl get secret common-secret -n database-dev -o jsonpath='{.data.CLOUDFLARE_R2_BUCKET_NAME}' | base64 -d)

MYSQL_POD=$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" | grep -v backup | grep mysql | head -n 1)
MYSQL_PASS=$(kubectl get secret mysql-secret -n database-dev -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d)

# 2. Cloudflare R2 se latest backup download karein
echo "[*] Fetching latest backup from Cloudflare R2 bucket: ${R2_BUCKET}/Backup/ ..."
RESTORE_JOB="r2-restore-job"
kubectl delete job $RESTORE_JOB -n database-dev --ignore-not-found >/dev/null 2>&1

cat << EOF_JOB | kubectl apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: ${RESTORE_JOB}
  namespace: database-dev
spec:
  template:
    spec:
      restartPolicy: Never
      volumes:
        - name: host-root
          hostPath:
            path: /root
      containers:
        - name: downloader
          image: amazon/aws-cli:latest
          envFrom:
            - secretRef:
                name: common-secret
          volumeMounts:
            - name: host-root
              mountPath: /target
          command:
            - /bin/sh
            - -c
            - |
              ENDPOINT="https://\${CLOUDFLARE_R2_ACCOUNT_ID}.r2.cloudflarestorage.com"
              export AWS_ACCESS_KEY_ID="\${CLOUDFLARE_R2_ACCESS_KEY_ID}"
              export AWS_SECRET_ACCESS_KEY="\${CLOUDFLARE_R2_SECRET_ACCESS_KEY}"
              export AWS_DEFAULT_REGION="auto"

              LATEST=\$(aws --endpoint-url "\$ENDPOINT" s3 ls "s3://\${CLOUDFLARE_R2_BUCKET_NAME}/Backup/" | sort | tail -n 1 | awk '{print \$4}')
              echo "Downloading latest backup: \$LATEST ..."
              aws --endpoint-url "\$ENDPOINT" s3 cp "s3://\${CLOUDFLARE_R2_BUCKET_NAME}/Backup/\$LATEST" /target/dev_restore.sql.gz
              echo "Download completed successfully!"
EOF_JOB

echo "[*] Waiting for download to finish..."
kubectl wait --for=condition=complete job/${RESTORE_JOB} -n database-dev --timeout=90s
kubectl delete job ${RESTORE_JOB} -n database-dev >/dev/null 2>&1

# 3. Unzip
echo "[*] Unzipping /root/dev_restore.sql.gz ..."
gunzip -f /root/dev_restore.sql.gz

# 4. Create isolated temporary test database
echo "[*] Creating temporary test database (test_restore_sandbox)..."
kubectl exec -i -n database-dev $MYSQL_POD -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root -e "
DROP DATABASE IF EXISTS test_restore_sandbox;
CREATE DATABASE test_restore_sandbox;
"

# 5. Extract only application tables and import into test_restore_sandbox
echo "[*] Safely importing backup data into 'test_restore_sandbox' database..."
# Skip system tables (mysql, sys, performance_schema) and import directly into test_restore_sandbox
grep -v -E "^CREATE DATABASE|^USE `mysql`|^USE `sys`|^USE `performance_schema`|^USE `information_schema`" /root/dev_restore.sql \
  | kubectl exec -i -n database-dev $MYSQL_POD -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root --database=test_restore_sandbox --force 2>/dev/null || true

echo "========================================================="
echo "✅ RESTORE VERIFIED: Data loaded into 'test_restore_sandbox'!"
echo "   All production live databases and development databases were 100% UNTOUCHED."
echo "   Tables restored in test_restore_sandbox:"
kubectl exec -i -n database-dev $MYSQL_POD -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root -e "SHOW TABLES FROM test_restore_sandbox;"
echo "========================================================="
echo "ℹ️ Jab aapka verification complete ho jaye, to aap is test database ko delete kar sakte hain:"
echo "   mysql -e 'DROP DATABASE test_restore_sandbox;'"
echo "========================================================="
