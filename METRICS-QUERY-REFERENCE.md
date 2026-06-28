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

### Status Queries

#### MultiCluster-HUB Status

```promql
# All hubs and their current phase
acm_multicluster_hub_status

# Only healthy hubs
acm_multicluster_hub_status{phase="Running"}

# Only unhealthy hubs
acm_multicluster_hub_status{phase!="Running"}

# Hub status in specific namespace
acm_multicluster_hub_status{namespace="open-cluster-management"}
```

#### MultiCluster Engine Status

```promql
# All engines and their current phase
acm_multicluster_engine_status

# Only healthy engines
acm_multicluster_engine_status{phase="Running"}

# Only unhealthy engines
acm_multicluster_engine_status{phase!="Running"}

# Engine status in specific namespace
acm_multicluster_engine_status{namespace="multicluster-engine"}
```

### Replica Queries

#### MultiCluster-HUB Replicas

```promql
# Ready replicas
acm_multicluster_hub_ready_replicas

# Desired replicas
acm_multicluster_hub_desired_replicas

# Replica readiness percentage
(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100

# Degraded replicas (ready < desired)
acm_multicluster_hub_ready_replicas{job="multicluster-exporter"} < 
acm_multicluster_hub_desired_replicas{job="multicluster-exporter"}
```

#### MultiCluster Engine Replicas

```promql
# Ready replicas
acm_multicluster_engine_ready_replicas

# Desired replicas
acm_multicluster_engine_desired_replicas

# Replica readiness percentage
(acm_multicluster_engine_ready_replicas / acm_multicluster_engine_desired_replicas) * 100

# Degraded replicas (ready < desired)
acm_multicluster_engine_ready_replicas < 
acm_multicluster_engine_desired_replicas
```

### Aggregation Queries

```promql
# Total number of hub instances
count(acm_multicluster_hub_status)

# Total number of engine instances
count(acm_multicluster_engine_status)

# Total ready replicas across all hubs
sum(acm_multicluster_hub_ready_replicas)

# Total desired replicas across all hubs
sum(acm_multicluster_hub_desired_replicas)

# Average replica readiness
avg(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100

# Count of unhealthy components
count(acm_multicluster_hub_status == 0) + count(acm_multicluster_engine_status == 0)
```

### Time-Series Queries (Range)

```promql
# Hub status over last hour
acm_multicluster_hub_status[1h]

# Replica count trend over 24 hours
acm_multicluster_hub_ready_replicas[24h]

# Rate of change in replicas
rate(acm_multicluster_hub_ready_replicas[5m])

# Increase in ready replicas over 1 hour
increase(acm_multicluster_hub_ready_replicas[1h])
```

### Error & Health Queries

```promql
# Exporter scrape errors
acm_exporter_scrape_errors_total

# Error rate per resource type
rate(acm_exporter_scrape_errors_total[5m])

# Last successful scrape timestamp
acm_exporter_last_scrape_timestamp_seconds

# Time since last scrape
time() - acm_exporter_last_scrape_timestamp_seconds
```

### Complex Queries

#### Multi-condition Alert

```promql
# Hubs with degraded replicas AND Running phase
(acm_multicluster_hub_ready_replicas < acm_multicluster_hub_desired_replicas)
and
(acm_multicluster_hub_status{phase="Running"} == 1)
```

#### Percentage-based Query

```promql
# Percentage of ready replicas per hub
acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas * 100
```

#### Join Query

```promql
# Join hub status with replica info
acm_multicluster_hub_status * on (name, namespace) acm_multicluster_hub_desired_replicas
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

### MultiCluster-HUB Metrics

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_hub_status` | Gauge | name, namespace, phase | Hub status (1=healthy, 0=unhealthy) |
| `acm_multicluster_hub_desired_replicas` | Gauge | name, namespace | Desired replica count |
| `acm_multicluster_hub_ready_replicas` | Gauge | name, namespace | Ready replica count |
| `acm_multicluster_hub_info` | Gauge | name, namespace, version, distribution | Hub metadata |

### MultiCluster Engine Metrics

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_multicluster_engine_status` | Gauge | name, namespace, phase | Engine status (1=healthy, 0=unhealthy) |
| `acm_multicluster_engine_desired_replicas` | Gauge | name, namespace | Desired replica count |
| `acm_multicluster_engine_ready_replicas` | Gauge | name, namespace | Ready replica count |
| `acm_multicluster_engine_info` | Gauge | name, namespace, version | Engine metadata |

### Exporter Metrics

| Metric | Type | Labels | Description |
|--------|------|--------|-------------|
| `acm_exporter_scrape_errors_total` | Counter | resource_type | Total scrape errors |
| `acm_exporter_last_scrape_timestamp_seconds` | Gauge | resource_type | Last successful scrape |

---

**Document Version:** 1.0  
**Last Updated:** 2024  
**For:** ACM 2.17 MCOA UserWorkload-Monitoring
