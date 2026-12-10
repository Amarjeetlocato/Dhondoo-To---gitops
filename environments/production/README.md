# 🚀 Dhondoo Platform: Production Environment (`platform`)

This directory contains the production-grade Argo CD application manifests and Helm values overrides for the **Dhondoo Platform** running in the `platform` namespace.

---

## 🏛️ Production Architecture & Guarantees

1. **High Availability (HA):** All microservices enforce `replicaCount: 3` distributed across multiple cluster worker nodes.
2. **Autoscaling (HPA):** Horizontal Pod Autoscalers dynamically scale pods based on CPU (>80%) and Memory (>85%) utilization.
3. **Disruption Budgets (PDB):** Pod Disruption Budgets (`minAvailable: 2`) ensure zero downtime during node upgrades or cluster maintenance.
4. **Clean Production Logging:** Production configurations enforce `INFO` logging (`logging.level.com.whoami=INFO`) and disable Hibernate SQL debugging (`spring.jpa.show-sql=false`) to optimize performance and prevent log bloat.
5. **Database Isolation:** Production microservices connect to isolated production database schemas (`user`, `shop`, `order`, `chat`, `superuser`, `notification`, `dhondoo_billing`, `business_operation_db`).

---

## 📂 Directory Contents

- **`applications/`**: Argo CD Application custom resources pointing to `targetRevision: main` and deploying manifests into the `platform` namespace.
- **`values/`**: Production Helm `values.yaml` override files specifying 3 replicas, resource limits, HPA rules, and production environment variables.
