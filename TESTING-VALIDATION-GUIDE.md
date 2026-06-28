# ACM 2.17 Metrics - Testing & Validation Guide

## Pre-Deployment Checklist

### [ ] Prerequisites Verified

```bash
# 1. Check kubectl access
kubectl cluster-info

# Expected output: Shows cluster info, no errors

# 2. Check ACM installation
kubectl get mch -n open-cluster-management

# Expected output: multiclusterhub resource listed

# 3. Check OpenShift version
oc version

# Expected: OpenShift 4.x with proper permissions

# 4. Check userworkload monitoring
kubectl get namespace openshift-user-workload-monitoring

# Expected: Namespace exists

# 5. Verify Prometheus operator
kubectl get crd servicemonitors.monitoring.coreos.com

# Expected: CRD exists
```

### [ ] Network & Permissions

```bash
# 1. Verify cluster admin or appropriate RBAC
kubectl auth can-i '*' '*' --as=$(oc whoami)

# Expected: yes

# 2. Check network connectivity
ping -c 1 8.8.8.8

# Expected: Responds (for pulling container images)

# 3. Verify container image pull capability
docker pull python:3.11-slim 2>/dev/null || \
  kubectl run test --image=python:3.11-slim --rm -it -- python --version

# Expected: Image pulls successfully
```

---

## Step-by-Step Validation

### Phase 1: Namespace & RBAC Validation

#### Step 1.1: Verify Namespace Creation

```bash
echo "=== Testing Namespace Creation ==="

# Check if namespace was created
kubectl get namespace multicluster-metrics

# Expected output:
# NAME                    STATUS   AGE
# multicluster-metrics    Active   <time>

# Verify it's active
NAMESPACE_STATUS=$(kubectl get namespace multicluster-metrics -o jsonpath='{.status.phase}')
if [ "$NAMESPACE_STATUS" == "Active" ]; then
    echo "✓ Namespace is active"
else
    echo "✗ Namespace is not active. Status: $NAMESPACE_STATUS"
    exit 1
fi
```

#### Step 1.2: Verify ServiceAccount

```bash
echo "=== Testing ServiceAccount ==="

# Check ServiceAccount exists
kubectl get serviceaccount multicluster-exporter -n multicluster-metrics

# Expected output shows the service account

# Verify it has secrets
kubectl get secrets -n multicluster-metrics -l serviceaccount=multicluster-exporter

# Expected: Shows token secret
```

#### Step 1.3: Verify RBAC

```bash
echo "=== Testing RBAC Permissions ==="

# Check ClusterRole
kubectl get clusterrole multicluster-cr-reader

# Expected: Role listed

# Check ClusterRoleBinding
kubectl get clusterrolebinding multicluster-exporter-binding

# Expected: Binding listed

# Test MultiCluster-HUB access
kubectl auth can-i get multiclusterhub \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter

# Expected: yes

# Test MultiCluster Engine access
kubectl auth can-i get multiclusterengine \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter

# Expected: yes
```

### Phase 2: ConfigMap Validation

#### Step 2.1: Verify ConfigMap Creation

```bash
echo "=== Testing ConfigMap ==="

# Check ConfigMap exists
kubectl get configmap multicluster-exporter-script -n multicluster-metrics

# Expected: ConfigMap listed

# Verify Python script is in ConfigMap
kubectl get configmap multicluster-exporter-script -n multicluster-metrics \
  -o jsonpath='{.data.exporter\.py}' | head -20

# Expected: Shows Python script content
```

### Phase 3: Deployment Validation

#### Step 3.1: Verify Deployment Creation

```bash
echo "=== Testing Deployment ==="

# Check deployment exists
kubectl get deployment multicluster-exporter -n multicluster-metrics

# Expected output:
# NAME                    READY   UP-TO-DATE   AVAILABLE   AGE
# multicluster-exporter   1/1     1            1           <time>

# Get more details
kubectl describe deployment multicluster-exporter -n multicluster-metrics
```

#### Step 3.2: Verify Pod Status

```bash
echo "=== Testing Pod Status ==="

# Get pod name
POD=$(kubectl get pods -n multicluster-metrics -l app=multicluster-exporter \
  -o jsonpath='{.items[0].metadata.name}')

echo "Pod: $POD"

# Check pod is running
kubectl get pod $POD -n multicluster-metrics

# Expected:
# NAME                                  READY   STATUS    RESTARTS   AGE
# multicluster-exporter-<hash>          1/1     Running   0          <time>

# Check pod events
kubectl describe pod $POD -n multicluster-metrics

# Expected: No errors in events section
```

#### Step 3.3: Verify Pod Logs

```bash
echo "=== Testing Pod Logs ==="

# Get pod name
POD=$(kubectl get pods -n multicluster-metrics -l app=multicluster-exporter \
  -o jsonpath='{.items[0].metadata.name}')

# Check logs
kubectl logs $POD -n multicluster-metrics

# Expected output example:
# Starting MultiCluster Exporter
# Listening on port 8000
# Querying MultiCluster-HUB CRs...
# MCH: multiclusterhub | Phase: Running | Ready: 3/3

# Follow logs for 30 seconds
timeout 30 kubectl logs -f $POD -n multicluster-metrics || true
```

#### Step 3.4: Check Resource Usage

```bash
echo "=== Testing Resource Usage ==="

# Get pod resources
kubectl top pod -n multicluster-metrics -l app=multicluster-exporter

# Expected: Shows CPU and Memory usage
# Typical: <100m CPU, <128Mi Memory
```

### Phase 4: Service Validation

#### Step 4.1: Verify Service Creation

```bash
echo "=== Testing Service ==="

# Check service exists
kubectl get svc multicluster-exporter -n multicluster-metrics

# Expected:
# NAME                    TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)
# multicluster-exporter   ClusterIP   <IP>            <none>        8000/TCP

# Get service details
kubectl describe svc multicluster-exporter -n multicluster-metrics
```

#### Step 4.2: Test Service Connectivity

```bash
echo "=== Testing Service Connectivity ==="

# Start port-forward
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &

# Give it 2 seconds to start
sleep 2

# Test endpoint
curl -s http://localhost:8000/

# Expected: Page showing metrics or "Prometheus metrics"

# Test /metrics endpoint
curl -s http://localhost:8000/metrics | head -20

# Expected: Shows Prometheus format metrics

# Stop port-forward
kill %1

# Wait for background job to finish
sleep 1
```

### Phase 5: Metrics Endpoint Validation

#### Step 5.1: Verify Metrics Are Generated

```bash
echo "=== Testing Metrics Generation ==="

# Start port-forward
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
sleep 2

# Check for ACM metrics
echo "Checking MultiCluster-HUB metrics..."
curl -s http://localhost:8000/metrics | grep "acm_multicluster_hub"

# Expected: Shows metrics like:
# acm_multicluster_hub_status{...} 1
# acm_multicluster_hub_desired_replicas{...} 3

echo ""
echo "Checking MultiCluster Engine metrics..."
curl -s http://localhost:8000/metrics | grep "acm_multicluster_engine"

# Expected: Shows engine metrics

# Stop port-forward
kill %1
sleep 1
```

#### Step 5.2: Verify Metrics Format

```bash
echo "=== Testing Metrics Format ==="

# Start port-forward
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
sleep 2

# Validate Prometheus format
curl -s http://localhost:8000/metrics | \
  grep -E '^acm_' | head -5

# Expected: Valid Prometheus format:
# metric_name{label="value"} value

# Validate no errors
curl -s http://localhost:8000/metrics | grep -i "error" || \
  echo "✓ No error lines in metrics"

# Stop port-forward
kill %1
sleep 1
```

### Phase 6: ServiceMonitor Validation

#### Step 6.1: Verify ServiceMonitor Creation

```bash
echo "=== Testing ServiceMonitor ==="

# Check ServiceMonitor exists
kubectl get servicemonitor multicluster-metrics -n multicluster-metrics

# Expected: ServiceMonitor listed

# Describe ServiceMonitor
kubectl describe servicemonitor multicluster-metrics -n multicluster-metrics

# Expected: Shows selector and endpoint configuration
```

#### Step 6.2: Verify ServiceMonitor Labels

```bash
echo "=== Testing ServiceMonitor Selector Match ==="

# Get ServiceMonitor selector
SELECTOR=$(kubectl get servicemonitor multicluster-metrics -n multicluster-metrics \
  -o jsonpath='{.spec.selector.matchLabels}')

echo "ServiceMonitor selector: $SELECTOR"

# Get Service labels
LABELS=$(kubectl get svc multicluster-exporter -n multicluster-metrics \
  -o jsonpath='{.metadata.labels}')

echo "Service labels: $LABELS"

# Check if they match
if [[ "$LABELS" == *"app=multicluster-exporter"* ]]; then
    echo "✓ ServiceMonitor selector matches Service labels"
else
    echo "✗ ServiceMonitor selector doesn't match Service labels"
    exit 1
fi
```

### Phase 7: Prometheus Scraping Validation

#### Step 7.1: Wait for Initial Scrapes

```bash
echo "=== Waiting for Prometheus Scraping ==="

# Prometheus typically takes 1-2 minutes to discover new ServiceMonitors
# and start scraping

echo "Waiting 2 minutes for initial scrapes..."
for i in {120..1}; do
    printf "\rTime remaining: %d seconds" $i
    sleep 1
done
echo ""
echo "✓ Wait complete"
```

#### Step 7.2: Check Prometheus Targets

```bash
echo "=== Testing Prometheus Target Discovery ==="

# Port-forward to Prometheus
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 > /dev/null 2>&1 &

sleep 3

# Query targets API
TARGETS=$(curl -s http://localhost:9090/api/v1/targets)

# Check if our target is discovered
if echo "$TARGETS" | grep -q "multicluster-exporter"; then
    echo "✓ Exporter target discovered by Prometheus"
else
    echo "⚠ Exporter target not yet discovered (it may take a few minutes)"
fi

# Check active targets
echo ""
echo "Active Prometheus targets:"
curl -s http://localhost:9090/api/v1/targets | \
  jq '.data.activeTargets[] | select(.labels.job == "multicluster-metrics") | 
  {job: .labels.job, instance: .labels.instance, state: .health}' || true

# Stop port-forward
kill %1 2>/dev/null || true
sleep 1
```

#### Step 7.3: Query Metrics from Prometheus

```bash
echo "=== Testing Prometheus Metric Query ==="

# Port-forward to Prometheus
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 > /dev/null 2>&1 &

sleep 2

# Query for MultiCluster-HUB metrics
echo "Querying: acm_multicluster_hub_status"
curl -s 'http://localhost:9090/api/v1/query?query=acm_multicluster_hub_status' | \
  jq '.data.result[] | {name: .metric.name, phase: .metric.phase, status: .value[1]}'

# Stop port-forward
kill %1 2>/dev/null || true
sleep 1
```

### Phase 8: Route & External Access Validation

#### Step 8.1: Verify Route Creation

```bash
echo "=== Testing Route Creation ==="

# Check route exists
kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring

# Expected:
# NAME                              HOST/PORT                                    PATH   SERVICES                          PORT   TERMINATION   WILDCARD
# prometheus-user-workload          prom-url.cluster.com                              prometheus-user-workload          web    reencrypt

# Get route details
ROUTE=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')

echo "Prometheus Route: https://${ROUTE}"
```

#### Step 8.2: Test External Access

```bash
echo "=== Testing External Access ==="

# Get route
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')

# Get token
TOKEN=$(oc whoami -t)

echo "Testing HTTPS connection to: https://${PROMETHEUS_URL}"

# Test endpoint
curl -v -H "Authorization: Bearer ${TOKEN}" \
  -k https://${PROMETHEUS_URL} 2>&1 | grep -E "^< HTTP"

# Expected: HTTP 200 or 302 (redirect)

# Query metrics
echo ""
echo "Testing metric query..."
curl -s -H "Authorization: Bearer ${TOKEN}" \
  -k "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | \
  jq '.data.result[] | {name: .metric.name, status: .value[1]}' || \
  echo "Could not parse response"
```

### Phase 9: Alert Rules Validation

#### Step 9.1: Verify PrometheusRule Creation

```bash
echo "=== Testing PrometheusRule ==="

# Check PrometheusRule exists
kubectl get prometheusrule multicluster-alerts -n multicluster-metrics

# Expected: PrometheusRule listed

# Describe PrometheusRule
kubectl describe prometheusrule multicluster-alerts -n multicluster-metrics

# Expected: Shows alert rules
```

#### Step 9.2: Verify Alerts are Loaded

```bash
echo "=== Testing Alert Rules Loading ==="

# Port-forward to Prometheus
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 > /dev/null 2>&1 &

sleep 2

# Query alerts
echo "Loaded alerts:"
curl -s http://localhost:9090/api/v1/rules | \
  jq '.data.groups[] | select(.name == "multicluster.rules") | .rules[] | {name: .name, state: .state}' || \
  echo "No multicluster.rules found yet"

# Stop port-forward
kill %1 2>/dev/null || true
sleep 1
```

---

## Complete Validation Script

Save and run this for comprehensive testing:

```bash
#!/bin/bash

echo "================================================"
echo "ACM 2.17 Metrics - Complete Validation"
echo "================================================"
echo ""

NAMESPACE="multicluster-metrics"
FAILED=0

run_test() {
    local name="$1"
    local cmd="$2"
    
    echo -n "Testing: $name... "
    if eval "$cmd" > /dev/null 2>&1; then
        echo "✓"
    else
        echo "✗"
        FAILED=$((FAILED + 1))
    fi
}

echo "=== Prerequisites ==="
run_test "kubectl access" "kubectl cluster-info"
run_test "ACM installed" "kubectl get mch -n open-cluster-management"
run_test "UserWorkload monitoring" "kubectl get namespace openshift-user-workload-monitoring"

echo ""
echo "=== RBAC ==="
run_test "Namespace exists" "kubectl get namespace $NAMESPACE"
run_test "ServiceAccount exists" "kubectl get sa multicluster-exporter -n $NAMESPACE"
run_test "ClusterRole exists" "kubectl get clusterrole multicluster-cr-reader"
run_test "ClusterRoleBinding exists" "kubectl get clusterrolebinding multicluster-exporter-binding"

echo ""
echo "=== ConfigMap ==="
run_test "ConfigMap exists" "kubectl get configmap multicluster-exporter-script -n $NAMESPACE"

echo ""
echo "=== Deployment ==="
run_test "Deployment exists" "kubectl get deployment multicluster-exporter -n $NAMESPACE"
run_test "Pod running" "kubectl get pod -n $NAMESPACE -l app=multicluster-exporter | grep Running"

echo ""
echo "=== Service ==="
run_test "Service exists" "kubectl get svc multicluster-exporter -n $NAMESPACE"

echo ""
echo "=== Monitoring ==="
run_test "ServiceMonitor exists" "kubectl get servicemonitor multicluster-metrics -n $NAMESPACE"
run_test "PrometheusRule exists" "kubectl get prometheusrule multicluster-alerts -n $NAMESPACE"

echo ""
echo "=== Route ==="
run_test "Prometheus route exists" "kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring"

echo ""
echo "================================================"
if [ $FAILED -eq 0 ]; then
    echo "✓ All tests passed!"
    exit 0
else
    echo "✗ $FAILED test(s) failed"
    exit 1
fi
```

---

## Troubleshooting During Validation

### Issue: Namespace Not Creating

```bash
# Check if user has permissions
kubectl auth can-i create namespaces

# Create manually if needed
kubectl create namespace multicluster-metrics

# Verify
kubectl get namespace multicluster-metrics
```

### Issue: Pod Not Starting

```bash
# Check pod status
kubectl describe pod -n multicluster-metrics \
  -l app=multicluster-exporter

# Common issues:
# 1. Image pull errors
#    - Check network connectivity
#    - Check container registry access
#
# 2. Resource issues
#    - Check cluster resources: kubectl top nodes
#    - Increase resource limits in deployment
#
# 3. RBAC errors
#    - Check ServiceAccount token is mounted
#    - Verify ClusterRoleBinding

# View logs
kubectl logs -n multicluster-metrics \
  -l app=multicluster-exporter --tail=50
```

### Issue: Metrics Not Appearing

```bash
# 1. Verify exporter is running
kubectl get pods -n multicluster-metrics

# 2. Check metrics endpoint
kubectl port-forward -n multicluster-metrics \
  svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics | grep acm_
kill %1

# 3. Check ServiceMonitor is correct
kubectl get servicemonitor -n multicluster-metrics -o yaml

# 4. Wait for Prometheus discovery (1-2 minutes)

# 5. Verify Prometheus is scraping
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &
# Visit http://localhost:9090/targets
kill %1
```

### Issue: External Access Not Working

```bash
# 1. Verify route exists
kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring

# 2. Test connectivity from outside cluster
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')

# From within cluster network:
curl -k https://${PROMETHEUS_URL}

# 3. Check network policies
kubectl get networkpolicy -n openshift-user-workload-monitoring

# 4. Verify token is valid
oc whoami -t
oc auth can-i get pods

# 5. Check route TLS configuration
kubectl describe route prometheus-user-workload \
  -n openshift-user-workload-monitoring
```

---

## Success Criteria

You'll know the implementation is successful when:

✓ **Exporter Pod Running**
```bash
kubectl get pod -n multicluster-metrics -l app=multicluster-exporter
# STATUS: Running, READY: 1/1
```

✓ **Metrics Endpoint Responding**
```bash
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics | grep "acm_multicluster"
# Returns ACM metrics
```

✓ **ServiceMonitor Active**
```bash
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &
# Visit http://localhost:9090/targets
# See multicluster-exporter in the list with "Up" status
```

✓ **Metrics in Prometheus**
```bash
curl -s http://localhost:9090/api/v1/query?query=acm_multicluster_hub_status | \
  jq '.data.result'
# Returns metric values
```

✓ **External Query Working**
```bash
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
TOKEN=$(oc whoami -t)

curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | \
  jq '.data.result'
# Returns metric values
```

✓ **Alerts Configured**
```bash
kubectl get prometheusrule -n multicluster-metrics
# multicluster-alerts should be listed
```

---

**Document Version:** 1.0  
**Last Updated:** 2024  
**For:** ACM 2.17 MCOA UserWorkload-Monitoring
