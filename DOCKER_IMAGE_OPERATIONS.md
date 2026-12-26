# GitOps Docker Image Management & Inspection Guide

This guide documents how to inspect Docker images across Docker Hub, Development (`platform-dev`), and Production (`platform`), as well as how to promote images safely in the GitOps pipeline.

---

## 1. Summary Matrix (Docker Hub vs Dev vs Production)

| Service Name | Docker Hub Latest Tag | Latest Pushed Date | Dev (`platform-dev`) Tag | Prod (`platform`) Tag |
| :--- | :--- | :--- | :--- | :--- |
| **billing-service** | `75ff3358b6b1f01affad8093742f3949ab685704` | 2026-12-25 11:32:26 | `75ff3358b6b1f01affad8093742f3949ab685704` | `c37cefcc552f3f7b796d53af758b83958c9d697f` |
| **business-operation-service** | `cf3cec364fa74233e4ca9c364de360166973f2cc` | 2026-12-22 14:49:21 | `cf3cec364fa74233e4ca9c364de360166973f2cc` | `276b405082d9b2ed2ba7e39cfb0465038cd726f0` |
| **chat-service** | `50f1491f4e36c2f98d3ed6ad3e98e71efb0e5931` | 2026-12-24 12:35:25 | `50f1491f4e36c2f98d3ed6ad3e98e71efb0e5931` | `276b405082d9b2ed2ba7e39cfb0465038cd726f0` |
| **gateway** | `c37cefcc552f3f7b796d53af758b83958c9d697f` | 2026-12-22 07:58:25 | `c37cefcc552f3f7b796d53af758b83958c9d697f` | `658539f9bbc2e7b9a6ad8a4dac460c4947395cfa` |
| **notification-service** | `ae9a404deb2c0829ab6a1ea08baefb6ae9b4c7ca` | 2026-12-24 11:57:59 | `ae9a404deb2c0829ab6a1ea08baefb6ae9b4c7ca` | `276b405082d9b2ed2ba7e39cfb0465038cd726f0` |
| **order-service** | `c25d2fbf0b8e3cd41703e6f5c6bf75e35c839b2a` | 2026-12-24 15:52:26 | `c25d2fbf0b8e3cd41703e6f5c6bf75e35c839b2a` | `276b405082d9b2ed2ba7e39cfb0465038cd726f0` |
| **service-registry** | `c37cefcc552f3f7b796d53af758b83958c9d697f` | 2026-12-22 07:58:13 | `c37cefcc552f3f7b796d53af758b83958c9d697f` | `d3777b0d0242d1ffe0972bc44bd15bf888099aad` |
| **shop-service** | `0ccc3debea35ef51c68bea050b400a15b031b5cd` | 2026-12-24 15:45:25 | `0ccc3debea35ef51c68bea050b400a15b031b5cd` | `25a07dade67a0c7d6a337e7c6264ae285b0d3bbb` |
| **superuser-service** | `c37cefcc552f3f7b796d53af758b83958c9d697f` | 2026-12-22 07:58:02 | `c37cefcc552f3f7b796d53af758b83958c9d697f` | `25a07dade67a0c7d6a337e7c6264ae285b0d3bbb` |
| **user-service** | `c37cefcc552f3f7b796d53af758b83958c9d697f` | 2026-12-22 07:58:17 | `c37cefcc552f3f7b796d53af758b83958c9d697f` | `25a07dade67a0c7d6a337e7c6264ae285b0d3bbb` |

---

## 2. Checking Docker Hub Images (Terminal Commands)

### 2.1 Fetch Absolute Latest Tags & Push Timestamps for ALL 10 Services

Run this Python 3 script directly on the server CLI:

```bash
python3 -c "
import urllib.request, json

services = [
    ('billing-service', 'whomaiamar/billing-service'),
    ('business-operation-service', 'whomaiamar/business-operation-service'),
    ('chat-service', 'whomaiamar/chat-service'),
    ('gateway', 'whomaiamar/gateway'),
    ('notification-service', 'whomaiamar/notification-service'),
    ('order-service', 'whomaiamar/order-service'),
    ('service-registry', 'whomaiamar/service-registry'),
    ('shop-service', 'whomaiamar/shop-service'),
    ('superuser-service', 'whomaiamar/superuser-service'),
    ('user-service', 'whomaiamar/user-registry')
]

print(f'{\"SERVICE NAME\":<28} | {\"DOCKER HUB LATEST TAG\":<42} | {\"PUSHED DATE (UTC)\":<20}')
print('='*96)

for svc, repo in services:
    try:
        url = f'https://hub.docker.com/v2/repositories/{repo}/tags?page_size=1'
        req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
        res = urllib.request.urlopen(req)
        data = json.loads(res.read())
        results = data.get('results', [])
        if results:
            tag = results[0]['name']
            pushed = results[0]['last_updated'][:19].replace('T', ' ')
            print(f'{svc:<28} | {tag:<42} | {pushed:<20}')
        else:
            print(f'{svc:<28} | {\"No tags found\":<42} | {\"-\":<20}')
    except Exception as e:
        print(f'{svc:<28} | ERROR: {e}')
"
```

### 2.2 List Recent Tags for a Specific Service

To list the 10 most recent tags for a single service (e.g., `billing-service`):

```bash
python3 -c "import urllib.request, json; data = json.loads(urllib.request.urlopen('https://hub.docker.com/v2/repositories/whomaiamar/billing-service/tags?page_size=10').read()); print('\n'.join([f\"{t['name']}  -->  (Pushed: {t['last_updated']})\" for t in data.get('results', [])]))"
```

---

## 3. Checking Live Running Pod Images in Kubernetes

### 3.1 Production (`platform` Namespace)

Run on server CLI:

```bash
kubectl get pods -n platform -o custom-columns=POD:.metadata.name,IMAGE:.spec.containers[*].image
```

Or for a specific service (e.g., `billing-service`):

```bash
kubectl get pods -n platform -l app.kubernetes.io/name=billing-service -o jsonpath="{range .items[*]}{.metadata.name}{'\t'}{.spec.containers[*].image}{'\n'}{end}"
```

### 3.2 Development (`platform-dev` Namespace)

Run on server CLI:

```bash
kubectl get pods -n platform-dev -o custom-columns=POD:.metadata.name,IMAGE:.spec.containers[*].image
```

---

## 4. Comparing Local Git Manifests vs Production

To check if Production files in Git repository are behind Development files:

```bash
for file in environments/production/values/*-values.yaml; do
  svc=$(basename "$file" -values.yaml)
  prod_tag=$(grep "tag:" "$file" | head -n1 | awk '{print $2}')
  dev_tag=$(grep "tag:" "environments/development/values/${svc}-values.yaml" | head -n1 | awk '{print $2}')
  if [ "$prod_tag" != "$dev_tag" ]; then
    echo "❌ $svc is OUTDATED (Prod: $prod_tag | Dev: $dev_tag)"
  else
    echo "✅ $svc is UP-TO-DATE ($prod_tag)"
  fi
done
```

---

## 5. How GitOps Image Deployment & Promotion Works

### 5.1 Development Auto-Deployment Flow
1. Developer pushes code to microservice repository.
2. GitHub CI builds Docker image and pushes tag `<commit-sha>` to Docker Hub.
3. Microservice CI calls `gitops-sync.yml` on `Dhondoo-To---gitops` repository for environment `development`.
4. GitOps bot updates `environments/development/values/<service>-values.yaml` on `development` branch.
5. ArgoCD detects change and updates pods in `platform-dev`.

### 5.2 Production Promotion Flow

#### Option A: Bulk Release (Promote ALL Services)
1. Go to GitHub Actions tab.
2. Select **`Promote ALL Services from Dev to Production (1-Click Bulk Release)`**.
3. Click **Run workflow**.
4. Workflow verifies image existence on Docker Hub and updates `environments/production/values/*.yaml` on `main` branch.
5. ArgoCD triggers zero-downtime rolling update in `platform` namespace.

#### Option B: Single Service Release (Promote Specific Service / Custom Tag)
1. Go to GitHub Actions tab.
2. Select **`Promote Service from Dev to Production`**.
3. Select microservice (e.g. `billing-service`).
4. (Optional) Provide `custom_tag` if deploying a specific tag from Docker Hub.
5. Click **Run workflow**.

### 5.3 Force Immediate ArgoCD Sync / Refresh

To skip ArgoCD's 3-minute polling interval after pushing a commit:

```bash
# Production hard refresh
kubectl annotate app platform -n argocd argocd.argoproj.io/refresh=hard --overwrite

# Development hard refresh
kubectl annotate app platform-dev -n argocd argocd.argoproj.io/refresh=hard --overwrite
```
