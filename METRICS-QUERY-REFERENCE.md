# ACM 2.17 Metrics - Query Reference Guide

## Quick Start

```bash
# Get Prometheus URL
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring \
  -o jsonpath='{.spec.host}')

# Get authentication token
TOKEN=$(oc whoami -t)

echo "Prometheus URL: https://${PROMETHEUS_URL}"
echo "Token: ${TOKEN:0:50}..."
```

---

## Querying from INSIDE the Cluster

### Using kubectl port-forward

```bash
# Forward Prometheus port
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Open browser to http://localhost:9090
# Use the Prometheus UI to query
```

### Using curl with port-forward

```bash
# Setup port-forward in background
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 > /dev/null 2>&1 &

# Query metrics
curl 'http://localhost:9090/api/v1/query?query=acm_multicluster_hub_status'

# Clean up
jobs -l
kill %1
```

---

## Querying from OUTSIDE the Cluster

### Method 1: Using curl with Bearer Token

```bash
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring \
  -o jsonpath='{.spec.host}')

TOKEN=$(oc whoami -t)

# Query instant metrics
curl -H "Authorization: Bearer ${TOKEN}" \
  -k https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status

# Query with jq for pretty output
curl -H "Authorization: Bearer ${TOKEN}" \
  -k "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | jq '.'
```

### Method 2: Using Python

```python
#!/usr/bin/env python3
import os
import subprocess
import requests
import json

# Get Prometheus URL
result = subprocess.run(
    ['kubectl', 'get', 'route', 'prometheus-user-workload',
     '-n', 'openshift-user-workload-monitoring',
     '-o', 'jsonpath={.spec.host}'],
    capture_output=True, text=True
)
prometheus_url = result.stdout.strip()

# Get token
token_result = subprocess.run(['oc', 'whoami', '-t'],
    capture_output=True, text=True
)
token = token_result.stdout.strip()

# Query Prometheus
headers = {'Authorization': f'Bearer {token}'}
response = requests.get(
    f'https://{prometheus_url}/api/v1/query',
    params={'query': 'acm_multicluster_hub_status'},
    headers=headers,
    verify=False  # Skip SSL verification
)

data = response.json()
print(json.dumps(data, indent=2))
```

### Method 3: Directly in OpenShift Console

1. Login to OpenShift Web Console
2. Switch to "Administrator" perspective
3. Navigate to "Observe" > "Targets"
4. Look for `openshift-user-workload-monitoring/multicluster-exporter/0`
5. Click on Prometheus UI link
6. Enter queries in the query box

---

## Common Queries

### 1. Overall Hub Health

```promql
# Hub phase status
acm_multicluster_hub_status

# Healthy hubs only
acm_multicluster_hub_status{phase="Running"}

# Detect stalled upgrades (currentVersion != desiredVersion)
acm_multicluster_hub_version_mismatch == 1

# Hub stuck in Installing or Updating
acm_multicluster_hub_status{phase=~"Installing|Updating"} == 0

# Replica readiness percentage
(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100
```

### 2. Status Conditions

```promql
# Failed condition is active (immediate problem)
acm_multicluster_hub_condition{type="Failed"} == 1

# Hub not yet complete
acm_multicluster_hub_condition{type="Complete"} == 0

# Hub currently progressing
acm_multicluster_hub_condition{type="Progressing"} == 1

# All conditions for a specific hub
acm_multicluster_hub_condition{name="multiclusterhub"}
```

### 3. Component Health

```promql
# Any degraded MCH component
acm_multicluster_hub_component_status == 0

# Specific component check
acm_multicluster_hub_component_status{component="console"}
acm_multicluster_hub_component_status{component="search"}
acm_multicluster_hub_component_status{component="grc"}

# Count of degraded components
count(acm_multicluster_hub_component_status == 0)
```

### 4. Operator Health

```promql
# CSV phase (should be Succeeded)
acm_operator_csv_status

# CSV not succeeded
acm_operator_csv_status == 0

# Operator pod status
acm_operator_pod_status

# Pod not running
acm_operator_pod_status == 0

# Operator pod restarts (high restarts = CrashLoopBackOff)
acm_operator_pod_restart_total

# Pods with >3 restarts
acm_operator_pod_restart_total > 3
```

### 5. MCE Health (Critical Dependency)

```promql
# MCE status
acm_multicluster_engine_status

# MCE unavailable (critical — breaks RHACM)
acm_multicluster_engine_status == 0

# MCE stalled upgrade
acm_multicluster_engine_version_mismatch == 1

# MCE degraded components
acm_multicluster_engine_component_status == 0

# MCE conditions
acm_multicluster_engine_condition{type="Available"} == 0
```

### Aggregate Health Overview

```promql
# Total unhealthy signals across MCH + MCE
count(acm_multicluster_hub_status == 0)
  + count(acm_multicluster_engine_status == 0)
  + count(acm_operator_csv_status == 0)

# All degraded components (MCH + MCE)
count(acm_multicluster_hub_component_status == 0)
  + count(acm_multicluster_engine_component_status == 0)
```

### Exporter Health

```promql
# Time since last successful scrape
time() - acm_exporter_last_scrape_timestamp_seconds

# Scrape error rate
rate(acm_exporter_scrape_errors_total[5m])
```

---

## Query Examples - cURL Commands

### Basic Hub Status

```bash
PROMETHEUS_URL="<your-url>"
TOKEN="<your-token>"

# Query: Get all hub statuses
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status"
```

### Hub Status with Filters

```bash
# Query: Get only running hubs
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status%7Bphase%3D%22Running%22%7D"

# Query: Get hubs in specific namespace
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status%7Bnamespace%3D%22open-cluster-management%22%7D"
```

### Time Range Query

```bash
# Query: Get hub status over the last 24 hours
START=$(date -d '24 hours ago' +%s)
END=$(date +%s)

curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query_range?query=acm_multicluster_hub_status&start=${START}&end=${END}&step=3600"
```

### Export to JSON

```bash
# Query and save to file
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" \
  | jq '.' > metrics.json
```

---

## Prometheus UI - Direct Access

### Port-Forward Method

```bash
# Open port forward
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Access UI
# Browser: http://localhost:9090

# Stop port forward
kill %1
```

### Features in Prometheus UI

1. **Graph Tab**: View metrics as graphs
2. **Table Tab**: View raw data
3. **Targets**: See monitoring targets
4. **Alerts**: View alert status
5. **Rules**: See Prometheus rules
6. **Status**: Server information

---

## Grafana Integration (Optional)

### Add Prometheus DataSource to Grafana

```
URL: https://<prometheus-url>
Auth: Bearer token
Token: <your-token>
Skip TLS verification: Yes (for self-signed certs)
```

### Sample Prometheus Queries for Grafana

```
# Status gauge
acm_multicluster_hub_status

# Replica count (show as gauge)
acm_multicluster_hub_ready_replicas

# Replica readiness (show as percentage)
(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100

# Status history (show as graph)
acm_multicluster_hub_status[24h]
```

---

## Troubleshooting Query Issues

### Issue: Query Returns Empty Results

```bash
# 1. Verify exporter is running
kubectl get pods -n multicluster-metrics

# 2. Check exporter logs
kubectl logs -n multicluster-metrics -l app=multicluster-exporter

# 3. Test metrics endpoint directly
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics | grep acm_

# 4. Verify ServiceMonitor is created
kubectl get servicemonitor -n multicluster-metrics

# 5. Check Prometheus targets
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &
# Visit http://localhost:9090/targets
```

### Issue: Authentication Fails

```bash
# 1. Verify token is valid
oc whoami
oc whoami -t

# 2. Check token expiration
oc auth can-i get pods --as=$(oc whoami)

# 3. Get new token
oc login
TOKEN=$(oc whoami -t)
echo $TOKEN
```

### Issue: Cannot Access Route

```bash
# 1. Verify route exists
kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring

# 2. Check route status
kubectl describe route prometheus-user-workload -n openshift-user-workload-monitoring

# 3. Test route connectivity
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
echo $PROMETHEUS_URL
# Try to ping or curl the URL

# 4. Check network policies
kubectl get networkpolicy -n openshift-user-workload-monitoring
```

---

## Useful Scripts

### Query Generator Script

```bash
#!/bin/bash

PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
TOKEN=$(oc whoami -t)

query="${1:-acm_multicluster_hub_status}"

echo "Querying: $query"
echo "URL: https://${PROMETHEUS_URL}"
echo ""

curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=${query}" | jq '.'
```

Usage:
```bash
chmod +x query.sh
./query.sh "acm_multicluster_hub_status"
./query.sh "acm_multicluster_engine_ready_replicas"
```

### Health Check Script

```bash
#!/bin/bash

echo "ACM Metrics Health Check"
echo "========================"
echo ""

PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
TOKEN=$(oc whoami -t)

# Check Hub
echo "✓ MultiCluster-HUB Status:"
curl -s -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | \
  jq '.data.result[0] | {name: .metric.name, phase: .metric.phase, status: .value[1]}'

echo ""
echo "✓ MultiCluster Engine Status:"
curl -s -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_engine_status" | \
  jq '.data.result[0] | {name: .metric.name, phase: .metric.phase, status: .value[1]}'

echo ""
```

---

## Reference: Available Metrics

### 1. Overall MultiCluster-HUB Health

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_hub_status` | Gauge | name, namespace, phase | 1=Running, 0=otherwise |
| `acm_multicluster_hub_info` | Gauge | name, namespace, current_version, desired_version | Version metadata (always 1) |
| `acm_multicluster_hub_version_mismatch` | Gauge | name, namespace, current_version, desired_version | 1=upgrade stalled, 0=versions match |
| `acm_multicluster_hub_desired_replicas` | Gauge | name, namespace | Desired replica count |
| `acm_multicluster_hub_ready_replicas` | Gauge | name, namespace | Ready replica count |

### 2. Status Conditions

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_hub_condition` | Gauge | name, namespace, type, reason, message | 1=True, 0=False for each condition (Complete, Progressing, Failed) |

### 3. Component Health

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_hub_component_status` | Gauge | name, namespace, component, type, reason, message | 1=healthy, 0=degraded per component |

### 4. Operator Health

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_operator_csv_status` | Gauge | name, namespace, phase, version | 1=Succeeded, 0=otherwise |
| `acm_operator_pod_status` | Gauge | pod, namespace, phase | 1=Running, 0=otherwise |
| `acm_operator_pod_restart_total` | Gauge | pod, namespace, container | Container restart count |

### 5. MultiCluster Engine Health

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_engine_status` | Gauge | name, namespace, phase | 1=Available/Running, 0=otherwise |
| `acm_multicluster_engine_info` | Gauge | name, namespace, current_version, desired_version | Version metadata (always 1) |
| `acm_multicluster_engine_version_mismatch` | Gauge | name, namespace, current_version, desired_version | 1=upgrade stalled, 0=match |
| `acm_multicluster_engine_condition` | Gauge | name, namespace, type, reason, message | 1=True, 0=False per condition |
| `acm_multicluster_engine_desired_replicas` | Gauge | name, namespace | Desired replica count |
| `acm_multicluster_engine_ready_replicas` | Gauge | name, namespace | Ready replica count |
| `acm_multicluster_engine_component_status` | Gauge | name, namespace, component, type, reason, message | 1=healthy, 0=degraded per component |

### Exporter Health

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_exporter_scrape_errors_total` | Counter | resource_type | Total scrape errors |
| `acm_exporter_last_scrape_timestamp_seconds` | Gauge | resource_type | Last successful scrape (multiclusterhub, multiclusterengine, csv, operator_pod) |

---

**Document Version:** 1.0  
**Last Updated:** 2024  
**For:** ACM 2.17 MCOA UserWorkload-Monitoring
