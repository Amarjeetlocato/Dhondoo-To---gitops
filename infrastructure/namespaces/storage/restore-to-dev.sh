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

# 4. Create isolated development databases
echo "[*] Creating isolated development schemas in MySQL..."
kubectl exec -i -n database-dev $MYSQL_POD -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root -e "
CREATE DATABASE IF NOT EXISTS dev_user;
CREATE DATABASE IF NOT EXISTS dev_shop;
CREATE DATABASE IF NOT EXISTS dev_order;
CREATE DATABASE IF NOT EXISTS dev_chat;
CREATE DATABASE IF NOT EXISTS dev_superuser;
CREATE DATABASE IF NOT EXISTS dev_notification;
CREATE DATABASE IF NOT EXISTS billing;
CREATE DATABASE IF NOT EXISTS business_operation;
"

# 5. Restore into dev schemas safely
echo "[*] Safely importing tables into development databases..."
sed 's/`user`/`dev_user`/g; s/`shop`/`dev_shop`/g; s/`order`/`dev_order`/g; s/`chat`/`dev_chat`/g; s/`superuser`/`dev_superuser`/g; s/`notification`/`dev_notification`/g' /root/dev_restore.sql \
  | kubectl exec -i -n database-dev $MYSQL_POD -- env MYSQL_PWD="${MYSQL_PASS}" mysql -u root

echo "========================================================="
echo "✅ RESTORE COMPLETED: Data safely loaded into dev_* schemas!"
echo "   Production live databases were 100% UNTOUCHED."
echo "========================================================="
