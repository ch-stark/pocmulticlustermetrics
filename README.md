# ACM 2.17 Metrics Implementation - Quick Start Summary

## 📋 What's Included

This implementation package provides everything needed to expose MultiCluster-HUB and MultiCluster Engine metrics for external querying in ACM 2.17 using MCOA userworkload-monitoring.

### Documents Provided

1. **ACM-2.17-MCOA-Metrics-Implementation-Guide.md** (Main Guide)
   - Complete 6-phase implementation walkthrough
   - Detailed architecture overview
   - Step-by-step instructions with all YAML manifests
   - Troubleshooting section
   - Example queries

2. **acm-2.17-manifests.yaml** (Ready-to-Deploy)
   - All YAML manifests in one file
   - Can be deployed directly with kubectl apply

3. **deploy-acm-metrics.sh** (Automated Script)
   - Automated deployment with validation
   - Prerequisites checking
   - Phase-by-phase deployment
   - Progress feedback and verification

4. **METRICS-QUERY-REFERENCE.md** (Query Guide)
   - PromQL query examples
   - cURL commands for external access
   - Grafana integration examples
   - Query troubleshooting

5. **TESTING-VALIDATION-GUIDE.md** (Verification)
   - Complete validation checklist
   - Step-by-step testing procedures
   - Comprehensive validation script
   - Success criteria

---

## 🚀 Quick Start (5 Minutes)

### Option 1: Automated Deployment (Recommended)

```bash
# Make script executable
chmod +x deploy-acm-metrics.sh

# Run deployment
./deploy-acm-metrics.sh

# The script will:
# ✓ Check prerequisites
# ✓ Create namespace and RBAC
# ✓ Deploy exporter
# ✓ Create ServiceMonitor
# ✓ Create external route
# ✓ Create alerts
# ✓ Verify installation
```

### Option 2: Manual Deployment

```bash
# Apply all manifests at once
kubectl apply -f acm-2.17-manifests.yaml

# Verify installation
kubectl get deployment -n multicluster-metrics
kubectl get pods -n multicluster-metrics
```

---

## 📊 Architecture

```
┌─ ACM Hub Cluster ──────────────────────────────────────┐
│                                                         │
│  MultiCluster-HUB CR ──→ │                              │
│  MultiCluster Engine CR ─→ Custom Exporter Pod          │
│                            (Python + Prometheus)        │
│                            │                            │
│                            ↓                            │
│                        Metrics Endpoint                 │
│                        Port 8000 /metrics               │
│                            │                            │
│                            ↓                            │
│                        ServiceMonitor                   │
│                            │                            │
│                            ↓                            │
│                    Prometheus UserWorkload              │
│                    (openshift-user-workload-monitoring) │
│                            │                            │
│                            ↓                            │
│                    Route (External Access)              │
│                            │                            │
├────────────────────────────┼────────────────────────────┤
│ External Systems (curl, Grafana, etc.)                  │
│ Query: https://prometheus-url/api/v1/query?query=...   │
│ Auth: Bearer Token                                      │
└─────────────────────────────────────────────────────────┘
```

---

## 🔍 What Gets Monitored

### MultiCluster-HUB Metrics
- **Status**: Is the hub running? (1=healthy, 0=unhealthy)
- **Replicas**: How many pods are running vs. desired
- **Version**: Current version information
- **Distribution**: Image repository information

### MultiCluster Engine Metrics
- **Status**: Is the engine running?
- **Replicas**: Pod replica status
- **Version**: Current version information

### Exporter Health
- **Scrape Errors**: Count of failures to query CRs
- **Last Scrape Time**: Timestamp of last successful scrape

---

## 📈 Example Queries

### Check Hub Status
```promql
# From inside cluster (via port-forward):
acm_multicluster_hub_status

# From outside cluster (via route):
curl -H "Authorization: Bearer $TOKEN" -k \
  "https://$PROMETHEUS_URL/api/v1/query?query=acm_multicluster_hub_status"
```

### Check Replica Health
```promql
# Ready vs Desired replicas
(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100
```

### Alert on Problems
```promql
# Unhealthy hub
acm_multicluster_hub_status == 0

# Degraded replicas
acm_multicluster_hub_ready_replicas < acm_multicluster_hub_desired_replicas
```

---

## ⚡ Key Features

✅ **Prometheus-Native**: Uses standard Prometheus metrics format
✅ **External Access**: Query metrics from outside the cluster
✅ **RBAC Compliant**: Secure ServiceAccount with minimal permissions
✅ **Self-Healing**: Pod health checks and automatic restart
✅ **Alerting**: Built-in PrometheusRule for alerting
✅ **Low Overhead**: <100m CPU, <128Mi memory
✅ **Non-Intrusive**: No modifications to ACM components

---

## 🔐 Security Considerations

- **ServiceAccount**: Minimal RBAC, only reads CR status
- **Network**: Route uses TLS encryption (reencrypt)
- **Authentication**: OpenShift OAuth token required for external access
- **Pod Security**: Non-root user, read-only filesystem, no capabilities
- **Resource Limits**: CPU and memory limits applied

---

## 🧪 Validation Steps

### 1. Verify Exporter
```bash
kubectl get pods -n multicluster-metrics
# Should show: multicluster-exporter-xxx Running
```

### 2. Check Metrics
```bash
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics | grep acm_
# Should show ACM metrics
```

### 3. Verify Prometheus Scraping
```bash
kubectl port-forward -n openshift-user-workload-monitoring svc/prometheus-user-workload 9090:9090 &
# Visit http://localhost:9090/targets
# Look for "multicluster-metrics/multicluster-exporter/0" with "Up" status
```

### 4. Query Metrics
```bash
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
TOKEN=$(oc whoami -t)

curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status"
# Should return metric data
```

---

## 📝 Deployment Checklist

### Pre-Deployment
- [ ] ACM 2.17 is installed
- [ ] kubectl is configured
- [ ] User has cluster-admin role
- [ ] UserWorkload Monitoring is enabled
- [ ] Network connectivity to container registry

### Deployment
- [ ] Choose deployment method (automated or manual)
- [ ] Run deployment script or apply YAML
- [ ] Wait for pod to start (1-2 minutes)
- [ ] Verify exporter is running

### Post-Deployment
- [ ] Check metrics endpoint responds (5 minutes)
- [ ] Verify Prometheus is scraping (2-5 minutes)
- [ ] Verify external route is accessible
- [ ] Test metric queries
- [ ] Verify alerts are configured

---

## 🔧 Customization

### Change Scrape Interval
Edit the ServiceMonitor:
```yaml
endpoints:
  - port: metrics
    interval: 30s  # Change this value
```

### Change Resource Limits
Edit the Deployment:
```yaml
resources:
  requests:
    cpu: 100m      # Adjust as needed
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi
```

### Add Custom Metrics
Edit the Python exporter script in the ConfigMap and add new Gauge/Counter metrics.

### Change Alert Sensitivity
Edit the PrometheusRule thresholds:
```yaml
for: 5m  # Change alert trigger duration
expr: acm_multicluster_hub_status == 0  # Change condition
```

---

## 📞 Support & Troubleshooting

### Common Issues

**Issue**: Pod not starting
- Check pod logs: `kubectl logs -n multicluster-metrics -l app=multicluster-exporter`
- Verify RBAC: `kubectl auth can-i get multiclusterhub --as=system:serviceaccount:multicluster-metrics:multicluster-exporter`

**Issue**: Metrics not appearing in Prometheus
- Wait 2-5 minutes for initial scrape
- Verify ServiceMonitor: `kubectl describe servicemonitor -n multicluster-metrics`
- Check Prometheus targets: Port-forward and visit `/targets`

**Issue**: Cannot query from outside
- Verify route exists: `kubectl get route -n openshift-user-workload-monitoring`
- Verify token is valid: `oc whoami -t`
- Check network connectivity to route URL

**Issue**: Alerts not triggering
- Verify PrometheusRule: `kubectl get prometheusrule -n multicluster-metrics`
- Wait for alert evaluation (1-2 minutes)
- Check Prometheus UI at `/alerts`

### Full Troubleshooting Guide
See **TESTING-VALIDATION-GUIDE.md** for comprehensive troubleshooting steps.

---

## 📚 Additional Resources

### Kubernetes / OpenShift
- [Kubernetes ServiceMonitor](https://prometheus-operator.dev/docs/api-types/servicemonitor/)
- [OpenShift User Workload Monitoring](https://docs.openshift.com/container-platform/latest/monitoring/monitoring-your-own-services/monitoring-your-own-services.html)

### Prometheus
- [Prometheus PromQL Documentation](https://prometheus.io/docs/prometheus/latest/querying/basics/)
- [Prometheus Operator](https://prometheus-operator.dev/)

### ACM Documentation
- [ACM 2.17 Release Notes](https://access.redhat.com/documentation/en-us/red_hat_advanced_cluster_management_for_kubernetes/2.17)
- [MultiCluster-HUB API](https://access.redhat.com/documentation/en-us/red_hat_advanced_cluster_management_for_kubernetes/2.17/html/apis/api-reference)

---

## 📊 Expected Metrics

### Hub Metrics
```
acm_multicluster_hub_status{name="multiclusterhub", namespace="open-cluster-management", phase="Running"} 1
acm_multicluster_hub_desired_replicas{name="multiclusterhub", namespace="open-cluster-management"} 3
acm_multicluster_hub_ready_replicas{name="multiclusterhub", namespace="open-cluster-management"} 3
```

### Engine Metrics
```
acm_multicluster_engine_status{name="multiclusterengine", namespace="multicluster-engine", phase="Running"} 1
acm_multicluster_engine_desired_replicas{name="multiclusterengine", namespace="multicluster-engine"} 2
acm_multicluster_engine_ready_replicas{name="multiclusterengine", namespace="multicluster-engine"} 2
```

### Exporter Metrics
```
acm_exporter_scrape_errors_total{resource_type="multiclusterhub"} 0
acm_exporter_last_scrape_timestamp_seconds{resource_type="multiclusterhub"} 1234567890
```

---

## 🎯 Success Indicators

You'll know it's working when you see:

✅ Pod running in `multicluster-metrics` namespace
✅ Metrics endpoint responds with ACM metrics
✅ Prometheus shows target as "Up"
✅ Can query metrics via Prometheus UI
✅ Can query metrics via external route
✅ Alerts are configured and monitoring

---

## 🚦 Support Escalation

If you encounter issues:

1. **First Check**: Review TESTING-VALIDATION-GUIDE.md for your issue
2. **Second Check**: Verify prerequisites and RBAC permissions
3. **Third Check**: Check pod logs for error messages
4. **Documentation**: Review full implementation guide
5. **Escalation**: Contact support with:
   - Pod logs: `kubectl logs -n multicluster-metrics -l app=multicluster-exporter`
   - Deployment status: `kubectl describe deployment -n multicluster-metrics`
   - ServiceMonitor status: `kubectl describe servicemonitor -n multicluster-metrics`

---

## 📋 File Directory

```
├── ACM-2.17-MCOA-Metrics-Implementation-Guide.md  (Main guide)
├── acm-2.17-manifests.yaml                        (All YAML)
├── deploy-acm-metrics.sh                          (Deployment script)
├── METRICS-QUERY-REFERENCE.md                     (Query examples)
├── TESTING-VALIDATION-GUIDE.md                    (Testing procedures)
└── README.md                                       (This file)
```

---

## 📝 Version Information

- **Guide Version**: 1.0
- **ACM Version**: 2.17
- **OpenShift Version**: 4.x
- **Prometheus Operator**: Standard (included with userworkload-monitoring)
- **Python Exporter**: 3.11-slim
- **Last Updated**: 2024

---

## ✨ Next Steps

1. **Start**: Run the deployment script or apply YAML manifests
2. **Verify**: Wait 2-5 minutes, then run validation checks
3. **Query**: Test metric queries using the reference guide
4. **Integrate**: Connect Grafana or other monitoring tools
5. **Alert**: Configure alerting based on your requirements

---

**Ready to deploy? Start with:**
```bash
chmod +x deploy-acm-metrics.sh
./deploy-acm-metrics.sh
```

---

For detailed implementation steps, refer to **ACM-2.17-MCOA-Metrics-Implementation-Guide.md**

For query examples, refer to **METRICS-QUERY-REFERENCE.md**

For validation procedures, refer to **TESTING-VALIDATION-GUIDE.md**
