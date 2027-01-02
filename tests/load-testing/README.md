# 🚀 Dhondoo To – Load Testing Suite (k6)

This directory contains the k6 load testing scripts and configurations for the **Dhondoo To** microservices platform.

## 📂 Directory Structure

```
tests/load-testing/
├── config/
│   └── thresholds.js          # Reusable SLA & Error thresholds
├── scenarios/
│   └── production-read-test.js # Safe, read-only production test suite
└── README.md
```

## 💻 How to Run Locally

1. **Install k6:**
   - Windows: `winget install k6`
   - Mac: `brew install k6`
   - Linux: `sudo apt-get install k6`

2. **Execute Test Script:**
   ```bash
   k6 run --env TARGET_URL=http://localhost:8079 --env VUS=50 --env DURATION=2m tests/load-testing/scenarios/production-read-test.js
   ```

## 🐙 How to Run via GitHub Actions

1. Go to your repository on GitHub.
2. Click on the **Actions** tab.
3. Select **"Production Load Testing (k6)"** from the left sidebar.
4. Click **"Run workflow"**.
5. Choose parameters:
   - **Target Base URL** (e.g., `https://api.dhondooto.com` or dev URL)
   - **Virtual Users (VUs)** (10, 20, 50, 100, 200, 500)
   - **Peak Duration** (1m, 2m, 3m, 5m)
6. Click **"Run workflow"**.

## 📊 Live Monitoring in Grafana

During the test execution:
1. Open Grafana: `http://grafana.103.91.187.79.sslip.io`
2. Go to **Explore** (or Dashboards -> Namespace: `platform`).
3. Query `up` or `container_cpu_usage_seconds_total` to watch real-time CPU, RAM, and Latency response spikes across microservices!
