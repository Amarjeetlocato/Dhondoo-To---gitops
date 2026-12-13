# 🔐 Employee Database Access & Privilege Management Guide

This guide provides step-by-step SQL commands for administrators to create, manage, and restrict database access for employees and developers on the central MySQL database server.

---

## 🗄️ Standardized Database Naming Convention

All microservices use a strict environment prefix for isolation:

| Microservice | Development Database (`dev_*`) | Production Database (`prod_*`) |
| :--- | :--- | :--- |
| **BusinessOperationService** | `dev_business_operation` | `prod_business_operation` |
| **BillingService** | `dev_billing` | `prod_billing` |
| **shop-service** | `dev_shop` | `prod_shop` |
| **userRegistry (User)** | `dev_user` | `prod_user` |
| **OrderService** | `dev_order` | `prod_order` |
| **Servicechat (Chat)** | `dev_chat` | `prod_chat` |
| **Notification-Service** | `dev_notification` | `prod_notification` |
| **SuperUSer** | `dev_superuser` | `prod_superuser` |

---

## 🛠️ How to Connect to Central MySQL

1. **SSH to VPS Server:**
   ```bash
   ssh root@103.91.187.79 -p 2244
   ```

2. **Execute MySQL Terminal Session inside Pod:**
   ```bash
   MYSQL_PASS=$(kubectl get secret mysql-secret -n database-dev -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 --decode)
   kubectl exec -it -n database-dev pod/$(kubectl get pods -n database-dev --no-headers -o custom-columns=":metadata.name" | grep -v backup | grep mysql) -- mysql -u root -p"${MYSQL_PASS}"
   ```

---

## 👤 1. Creating a Read-Only User for an Employee

Use this for QA testers, data analysts, or audit staff who need to view database records but **must not insert, edit, or delete any data**.

```sql
-- 1. Create user account
CREATE USER 'employee_john'@'%' IDENTIFIED BY 'StrongPassword123!';

-- 2. Grant SELECT (Read-Only) permission on ALL development databases
GRANT SELECT ON `dev_%`.* TO 'employee_john'@'%';

-- 3. Apply privileges immediately
FLUSH PRIVILEGES;
```

---

## 🛠️ 2. Creating a Developer User (Read + Write, No Table Dropping)

Use this for backend developers who need to test API features by reading and inserting data, but **cannot execute DROP TABLE or ALTER TABLE**.

```sql
-- 1. Create developer user account
CREATE USER 'dev_alex'@'%' IDENTIFIED BY 'DevStrongPass123!';

-- 2. Grant SELECT, INSERT, UPDATE on dev_* databases
GRANT SELECT, INSERT, UPDATE ON `dev_%`.* TO 'dev_alex'@'%';

-- 3. Apply privileges
FLUSH PRIVILEGES;
```

---

## 🎯 3. Granting Specific Database Access Only

If an employee should only have access to a specific microservice database (e.g. `dev_shop` only):

```sql
-- Grant access ONLY to dev_shop
GRANT SELECT, INSERT, UPDATE ON `dev_shop`.* TO 'shop_dev_user'@'%';

-- Apply changes
FLUSH PRIVILEGES;
```

---

## 🔍 4. Auditing, Revoking & Removing Users

### View All Privileges Granted to a User:
```sql
SHOW GRANTS FOR 'employee_john'@'%';
```

### Revoke Write Privileges:
```sql
REVOKE INSERT, UPDATE ON `dev_%`.* FROM 'dev_alex'@'%';
FLUSH PRIVILEGES;
```

### Delete Employee Account Completely:
```sql
DROP USER 'employee_john'@'%';
FLUSH PRIVILEGES;
```
