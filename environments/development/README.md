# 🛠️ Dhondoo Platform: Development Environment (`platform-dev`)

This directory contains the development-grade Argo CD application manifests, Helm values overrides, and sealed secrets for the **Dhondoo Platform** running in the `platform-dev` namespace.

---

## 🛠️ Development Architecture & Features

1. **Resource Optimization:** Replicas are set to `1` (or scale down when idle) to conserve cluster compute resources.
2. **Dynamic Debugging:** Development configurations enforce `DEBUG` logging (`logging.level.com.whoami=DEBUG`) and enable Hibernate SQL debugging (`spring.jpa.show-sql=true`) to assist developers in tracking queries and execution flows in real-time.
3. **Database Isolation:** Development microservices connect to isolated development database schemas (`dev_user`, `dev_shop`, `dev_order`, `dev_chat`, etc.).
4. **Git Integration & Branching:** Development Argo CD applications (both local `applications/` and root-level bootstrap apps like `platform-dev.yaml`, `development-platform-secrets.yaml`, and `development-mysql-secret.yaml`) explicitly target `targetRevision: development` to sync directly with the `development` branch.

---

## 📂 Directory Contents

- **`applications/`**: Argo CD Application custom resources pointing to `targetRevision: development` and deploying manifests into the `platform-dev` namespace.
- **`values/`**: Development Helm `values.yaml` override files specifying single replicas and debug environment variables.
- **`secrets/`**: Development sealed secrets and initialization sync jobs.
