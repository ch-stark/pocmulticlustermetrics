# ACM 2.17 MCOA UserWorkload-Monitoring: MultiCluster-HUB & Engine Metrics
## Step-by-Step Implementation Guide

---

## Table of Contents
1. [Prerequisites](#prerequisites)
2. [Architecture Overview](#architecture-overview)
3. [Phase 1: Preparation](#phase-1-preparation)
4. [Phase 2: Exporter Deployment](#phase-2-exporter-deployment)
5. [Phase 3: ServiceMonitor Configuration](#phase-3-servicemonitor-configuration)
6. [Phase 4: External Access](#phase-4-external-access)
7. [Phase 5: Verification & Testing](#phase-5-verification--testing)
8. [Phase 6: PrometheusRule (Alerts)](#phase-6-prometheusrule-alerts)
9. [Troubleshooting](#troubleshooting)
10. [Query Examples](#query-examples)

---

## Prerequisites

### Required Components
- ACM 2.17 running on an OpenShift cluster
- MCOA (Multi-Cluster Observability Administration) enabled
- `userworkload-monitoring` enabled in OpenShift
- `kubectl` CLI tool configured
- `jq` installed (for JSON processing)
- Prometheus Operator installed (included with userworkload-monitoring)

### Verify Prerequisites

```bash
# Check ACM version
kubectl get mch -n open-cluster-management -o jsonpath='{.items[0].status.currentVersion}'

# Verify MultiCluster-HUB exists
kubectl get multiclusterhub -n open-cluster-management

# Verify MultiCluster Engine exists
kubectl get multiclusterengine -n multicluster-engine

# Check if userworkload-monitoring is enabled
kubectl get cm -n openshift-monitoring cluster-monitoring-config -o yaml | grep -i userworkload

# Verify Prometheus Operator
kubectl get deployment -n openshift-monitoring prometheus-operator
```

If any of these checks fail, enable the required components first.

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────┐
│                    ACM Hub Cluster                           │
├─────────────────────────────────────────────────────────────┤
│                                                               │
│  ┌─────────────────────────────────────────────────────────┐ │
│  │  open-cluster-management (System Namespace)             │ │
│  │  ├─ MultiCluster-HUB CR                                  │ │
│  │  ├─ ACM Components                                       │ │
│  │  └─ Custom Exporter Pod                                  │ │
│  └─────────────────────────────────────────────────────────┘ │
│                                                               │
│  ┌─────────────────────────────────────────────────────────┐ │
│  │  multicluster-engine (System Namespace)                  │ │
│  │  ├─ MultiCluster Engine CR                               │ │
│  │  └─ Engine Components                                    │ │
│  └─────────────────────────────────────────────────────────┘ │
│                                                               │
│  ┌─────────────────────────────────────────────────────────┐ │
│  │  openshift-user-workload-monitoring                      │ │
│  │  ├─ Prometheus (User Workload)                            │ │
│  │  ├─ Thanos Ruler                                          │ │
│  │  └─ ServiceMonitor Resources                              │ │
│  └─────────────────────────────────────────────────────────┘ │
│                                                               │
│  ┌─────────────────────────────────────────────────────────┐ │
│  │  External Access Layer (Route/Ingress)                   │ │
│  │  └─ Prometheus Query Endpoint                             │ │
│  └─────────────────────────────────────────────────────────┘ │
│                                                               │
└─────────────────────────────────────────────────────────────┘
```

**Flow:**
1. Custom exporter queries MultiCluster-HUB and MultiCluster Engine CRs
2. Exporter exposes metrics on port 8000 (`/metrics` endpoint)
3. Prometheus UserWorkload scrapes metrics via ServiceMonitor
4. Metrics stored in Prometheus UserWorkload time-series database
5. External clients query via Prometheus Route/Ingress

---

## Phase 1: Preparation

### Step 1.1: Create Namespaces and ServiceAccount

```bash
# Create the namespace for the exporter
kubectl create namespace multicluster-metrics

# Create ServiceAccount
kubectl create serviceaccount multicluster-exporter -n multicluster-metrics
```

### Step 1.2: Create ClusterRole for CR Access

Save as `cluster-role.yaml`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: multicluster-cr-reader
rules:
# MultiCluster-HUB CR permissions
- apiGroups: ["operator.open-cluster-management.io"]
  resources: ["multiclusterhubs"]
  verbs: ["get", "list", "watch"]
# MultiCluster Engine CR permissions
- apiGroups: ["engine.cluster.open-cluster-management.io"]
  resources: ["multiclusterengines"]
  verbs: ["get", "list", "watch"]
# Pod monitoring for advanced metrics
- apiGroups: [""]
  resources: ["pods", "services"]
  verbs: ["get", "list", "watch"]
# Status subresource access
- apiGroups: ["operator.open-cluster-management.io"]
  resources: ["multiclusterhubs/status"]
  verbs: ["get"]
- apiGroups: ["engine.cluster.open-cluster-management.io"]
  resources: ["multiclusterengines/status"]
  verbs: ["get"]
```

Apply it:

```bash
kubectl apply -f cluster-role.yaml
```

### Step 1.3: Create ClusterRoleBinding

Save as `cluster-role-binding.yaml`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: multicluster-exporter-binding
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: multicluster-cr-reader
subjects:
- kind: ServiceAccount
  name: multicluster-exporter
  namespace: multicluster-metrics
```

Apply it:

```bash
kubectl apply -f cluster-role-binding.yaml
```

### Step 1.4: Verify RBAC

```bash
# Test ServiceAccount permissions
kubectl auth can-i get multiclusterhub \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter

kubectl auth can-i get multiclusterengine \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter
```

Both should return: `yes`

---

## Phase 2: Exporter Deployment

### Step 2.1: Create ConfigMap with Exporter Script

Save as `exporter-script-configmap.yaml`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: multicluster-exporter-script
  namespace: multicluster-metrics
data:
  exporter.py: |
    #!/usr/bin/env python3
    """
    MultiCluster-HUB and Engine Exporter for Prometheus
    Queries ACM CRs and exposes metrics
    """
    import subprocess
    import json
    import logging
    import time
    from datetime import datetime
    from prometheus_client import start_http_server, Gauge, Counter, CollectorRegistry
    import signal
    import sys

    # Setup logging
    logging.basicConfig(
        level=logging.INFO,
        format='%(asctime)s - %(levelname)s - %(message)s'
    )
    logger = logging.getLogger(__name__)

    # Create registry
    registry = CollectorRegistry()

    # Define Metrics - MultiCluster-HUB
    mch_status = Gauge(
        'acm_multicluster_hub_status',
        'MultiCluster-HUB status (1=healthy, 0=unhealthy)',
        ['name', 'namespace', 'phase'],
        registry=registry
    )
    mch_desired_replicas = Gauge(
        'acm_multicluster_hub_desired_replicas',
        'MultiCluster-HUB desired replica count',
        ['name', 'namespace'],
        registry=registry
    )
    mch_ready_replicas = Gauge(
        'acm_multicluster_hub_ready_replicas',
        'MultiCluster-HUB ready replica count',
        ['name', 'namespace'],
        registry=registry
    )
    mch_info = Gauge(
        'acm_multicluster_hub_info',
        'MultiCluster-HUB info',
        ['name', 'namespace', 'version', 'distribution'],
        registry=registry
    )

    # Define Metrics - MultiCluster Engine
    mce_status = Gauge(
        'acm_multicluster_engine_status',
        'MultiCluster Engine status (1=healthy, 0=unhealthy)',
        ['name', 'namespace', 'phase'],
        registry=registry
    )
    mce_desired_replicas = Gauge(
        'acm_multicluster_engine_desired_replicas',
        'MultiCluster Engine desired replica count',
        ['name', 'namespace'],
        registry=registry
    )
    mce_ready_replicas = Gauge(
        'acm_multicluster_engine_ready_replicas',
        'MultiCluster Engine ready replica count',
        ['name', 'namespace'],
        registry=registry
    )
    mce_info = Gauge(
        'acm_multicluster_engine_info',
        'MultiCluster Engine info',
        ['name', 'namespace', 'version'],
        registry=registry
    )

    # Scrape errors counter
    scrape_errors = Counter(
        'acm_exporter_scrape_errors_total',
        'Total number of scrape errors',
        ['resource_type'],
        registry=registry
    )

    # Last scrape timestamp
    last_scrape_timestamp = Gauge(
        'acm_exporter_last_scrape_timestamp_seconds',
        'Last successful scrape timestamp',
        ['resource_type'],
        registry=registry
    )

    def query_multicluster_hub():
        """Query MultiCluster-HUB CRs and update metrics"""
        try:
            logger.info("Querying MultiCluster-HUB CRs...")
            result = subprocess.run(
                ['kubectl', 'get', 'multiclusterhub', '-A', '-o', 'json'],
                capture_output=True,
                text=True,
                timeout=30
            )
            
            if result.returncode != 0:
                logger.error(f"kubectl error: {result.stderr}")
                scrape_errors.labels(resource_type='multiclusterhub').inc()
                return

            data = json.loads(result.stdout)
            
            if not data['items']:
                logger.warning("No MultiCluster-HUB CRs found")
                return

            for item in data['items']:
                name = item['metadata']['name']
                namespace = item['metadata']['namespace']
                status = item.get('status', {})
                
                phase = status.get('phase', 'Unknown')
                desired_replicas = status.get('desiredReplicas', 0)
                ready_replicas = status.get('readyReplicas', 0)
                version = status.get('version', 'unknown')
                distribution = item['spec'].get('imageRepository', 'unknown')
                
                # Status metric (1 if running, 0 otherwise)
                status_value = 1 if phase == 'Running' else 0
                mch_status.labels(name=name, namespace=namespace, phase=phase).set(status_value)
                
                # Replica metrics
                mch_desired_replicas.labels(name=name, namespace=namespace).set(desired_replicas)
                mch_ready_replicas.labels(name=name, namespace=namespace).set(ready_replicas)
                
                # Info metric
                mch_info.labels(
                    name=name,
                    namespace=namespace,
                    version=version,
                    distribution=distribution
                ).set(1)
                
                logger.info(
                    f"MCH: {name} | Phase: {phase} | "
                    f"Ready: {ready_replicas}/{desired_replicas}"
                )
            
            last_scrape_timestamp.labels(resource_type='multiclusterhub').set(time.time())
            
        except json.JSONDecodeError as e:
            logger.error(f"JSON decode error for MultiCluster-HUB: {e}")
            scrape_errors.labels(resource_type='multiclusterhub').inc()
        except subprocess.TimeoutExpired:
            logger.error("kubectl command timed out for MultiCluster-HUB")
            scrape_errors.labels(resource_type='multiclusterhub').inc()
        except Exception as e:
            logger.error(f"Error querying MultiCluster-HUB: {e}")
            scrape_errors.labels(resource_type='multiclusterhub').inc()

    def query_multicluster_engine():
        """Query MultiCluster Engine CRs and update metrics"""
        try:
            logger.info("Querying MultiCluster Engine CRs...")
            result = subprocess.run(
                ['kubectl', 'get', 'multiclusterengine', '-A', '-o', 'json'],
                capture_output=True,
                text=True,
                timeout=30
            )
            
            if result.returncode != 0:
                logger.error(f"kubectl error: {result.stderr}")
                scrape_errors.labels(resource_type='multiclusterengine').inc()
                return

            data = json.loads(result.stdout)
            
            if not data['items']:
                logger.warning("No MultiCluster Engine CRs found")
                return

            for item in data['items']:
                name = item['metadata']['name']
                namespace = item['metadata']['namespace']
                status = item.get('status', {})
                
                phase = status.get('phase', 'Unknown')
                desired_replicas = status.get('desiredReplicas', 0)
                ready_replicas = status.get('readyReplicas', 0)
                version = status.get('version', 'unknown')
                
                # Status metric (1 if running, 0 otherwise)
                status_value = 1 if phase == 'Running' else 0
                mce_status.labels(name=name, namespace=namespace, phase=phase).set(status_value)
                
                # Replica metrics
                mce_desired_replicas.labels(name=name, namespace=namespace).set(desired_replicas)
                mce_ready_replicas.labels(name=name, namespace=namespace).set(ready_replicas)
                
                # Info metric
                mce_info.labels(
                    name=name,
                    namespace=namespace,
                    version=version
                ).set(1)
                
                logger.info(
                    f"MCE: {name} | Phase: {phase} | "
                    f"Ready: {ready_replicas}/{desired_replicas}"
                )
            
            last_scrape_timestamp.labels(resource_type='multiclusterengine').set(time.time())
            
        except json.JSONDecodeError as e:
            logger.error(f"JSON decode error for MultiCluster Engine: {e}")
            scrape_errors.labels(resource_type='multiclusterengine').inc()
        except subprocess.TimeoutExpired:
            logger.error("kubectl command timed out for MultiCluster Engine")
            scrape_errors.labels(resource_type='multiclusterengine').inc()
        except Exception as e:
            logger.error(f"Error querying MultiCluster Engine: {e}")
            scrape_errors.labels(resource_type='multiclusterengine').inc()

    def scrape_loop(interval=30):
        """Main scraping loop"""
        logger.info(f"Starting scrape loop (interval: {interval}s)")
        while True:
            try:
                query_multicluster_hub()
                query_multicluster_engine()
                time.sleep(interval)
            except KeyboardInterrupt:
                logger.info("Scrape loop interrupted")
                break
            except Exception as e:
                logger.error(f"Unexpected error in scrape loop: {e}")
                time.sleep(interval)

    def signal_handler(sig, frame):
        """Handle graceful shutdown"""
        logger.info("Received shutdown signal")
        sys.exit(0)

    if __name__ == '__main__':
        signal.signal(signal.SIGINT, signal_handler)
        signal.signal(signal.SIGTERM, signal_handler)
        
        logger.info("Starting MultiCluster Exporter")
        logger.info("Listening on port 8000 (/metrics endpoint)")
        
        # Start Prometheus HTTP server
        start_http_server(8000, registry=registry)
        
        # Run scrape loop
        scrape_loop(interval=30)
```

Apply it:

```bash
kubectl apply -f exporter-script-configmap.yaml
```

### Step 2.2: Create Deployment for Exporter

Save as `exporter-deployment.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: multicluster-exporter
  namespace: multicluster-metrics
  labels:
    app: multicluster-exporter
    version: v1
spec:
  replicas: 1
  selector:
    matchLabels:
      app: multicluster-exporter
  template:
    metadata:
      labels:
        app: multicluster-exporter
      annotations:
        prometheus.io/scrape: "true"
        prometheus.io/port: "8000"
        prometheus.io/path: "/metrics"
    spec:
      serviceAccountName: multicluster-exporter
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        fsGroup: 1000
      containers:
      - name: exporter
        image: python:3.11-slim
        imagePullPolicy: IfNotPresent
        command:
        - sh
        - -c
        - |
          pip install --no-cache-dir prometheus-client &&
          python /app/exporter.py
        ports:
        - name: metrics
          containerPort: 8000
          protocol: TCP
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 512Mi
        volumeMounts:
        - name: exporter-script
          mountPath: /app
          readOnly: true
        livenessProbe:
          httpGet:
            path: /metrics
            port: metrics
          initialDelaySeconds: 30
          periodSeconds: 30
          timeoutSeconds: 5
          failureThreshold: 3
        readinessProbe:
          httpGet:
            path: /metrics
            port: metrics
          initialDelaySeconds: 10
          periodSeconds: 15
          timeoutSeconds: 5
          failureThreshold: 2
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop:
            - ALL
          readOnlyRootFilesystem: true
      volumes:
      - name: exporter-script
        configMap:
          name: multicluster-exporter-script
          defaultMode: 0555
      restartPolicy: Always
      terminationGracePeriodSeconds: 30
```

Apply it:

```bash
kubectl apply -f exporter-deployment.yaml
```

### Step 2.3: Create Service for Exporter

Save as `exporter-service.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: multicluster-exporter
  namespace: multicluster-metrics
  labels:
    app: multicluster-exporter
spec:
  type: ClusterIP
  ports:
  - name: metrics
    port: 8000
    targetPort: metrics
    protocol: TCP
  selector:
    app: multicluster-exporter
```

Apply it:

```bash
kubectl apply -f exporter-service.yaml
```

### Step 2.4: Verify Deployment

```bash
# Check deployment status
kubectl get deployment -n multicluster-metrics multicluster-exporter

# Check pod status
kubectl get pods -n multicluster-metrics

# Check logs
kubectl logs -n multicluster-metrics -l app=multicluster-exporter -f

# Verify metrics endpoint (port-forward)
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics

# Stop port-forward
jobs -l
kill %1
```

---

## Phase 3: ServiceMonitor Configuration

### Step 3.1: Create ServiceMonitor for UserWorkload Monitoring

**Important:** The ServiceMonitor must be in a namespace that has monitoring enabled.

Save as `servicemonitor.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: multicluster-metrics
  namespace: multicluster-metrics
  labels:
    app: multicluster-exporter
    release: prometheus-operator
spec:
  selector:
    matchLabels:
      app: multicluster-exporter
  endpoints:
  - port: metrics
    interval: 30s
    scrapeTimeout: 10s
    path: /metrics
    relabelings:
    # Add namespace label
    - sourceLabels: [__meta_kubernetes_namespace]
      targetLabel: namespace
    # Add pod name label
    - sourceLabels: [__meta_kubernetes_pod_name]
      targetLabel: pod
    # Add service name label
    - sourceLabels: [__meta_kubernetes_service_name]
      targetLabel: service
```

Apply it:

```bash
kubectl apply -f servicemonitor.yaml
```

### Step 3.2: Enable UserWorkload Monitoring (if not enabled)

Save as `user-workload-monitoring-config.yaml`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: user-workload-monitoring-config
  namespace: openshift-user-workload-monitoring
data:
  config.yaml: |
    prometheus:
      logLevel: info
      retention: 24h
      resources:
        requests:
          cpu: 100m
          memory: 128Mi
        limits:
          cpu: 500m
          memory: 512Mi
    thanos:
      retention: 24h
```

Apply it:

```bash
kubectl apply -f user-workload-monitoring-config.yaml
```

### Step 3.3: Verify ServiceMonitor

```bash
# List ServiceMonitors in the namespace
kubectl get servicemonitor -n multicluster-metrics

# Verify the ServiceMonitor configuration
kubectl describe servicemonitor multicluster-metrics -n multicluster-metrics

# Check if Prometheus is scraping the targets
# Port-forward to Prometheus UserWorkload
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Visit http://localhost:9090/targets to see targets
# Look for "multicluster-exporter" in the targets list

# Stop port-forward
kill %1
```

---

## Phase 4: External Access

### Step 4.1: Create Route for External Prometheus Access

Save as `prometheus-route.yaml`:

```yaml
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: prometheus-user-workload
  namespace: openshift-user-workload-monitoring
spec:
  to:
    kind: Service
    name: prometheus-user-workload
    weight: 100
  port:
    targetPort: web
  tls:
    termination: reencrypt
    insecureEdgeTerminationPolicy: Redirect
  wildcardPolicy: None
```

Apply it:

```bash
kubectl apply -f prometheus-route.yaml
```

### Step 4.2: Get the Prometheus Route URL

```bash
# Get the route hostname
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring \
  -o jsonpath='{.spec.host}')

echo "Prometheus URL: https://${PROMETHEUS_URL}"
```

### Step 4.3: Configure Authentication (Optional but Recommended)

Save as `prometheus-oauth-proxy.yaml`:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: prometheus-proxy
  namespace: openshift-user-workload-monitoring
---
apiVersion: v1
kind: Service
metadata:
  name: prometheus-oauth-proxy
  namespace: openshift-user-workload-monitoring
  annotations:
    service.beta.openshift.io/serving-cert-secret-name: prometheus-proxy-tls
spec:
  ports:
  - name: https
    port: 443
    targetPort: 8443
    protocol: TCP
  selector:
    app: prometheus-oauth-proxy
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: prometheus-oauth-proxy
  namespace: openshift-user-workload-monitoring
spec:
  replicas: 1
  selector:
    matchLabels:
      app: prometheus-oauth-proxy
  template:
    metadata:
      labels:
        app: prometheus-oauth-proxy
    spec:
      serviceAccountName: prometheus-proxy
      containers:
      - name: oauth-proxy
        image: quay.io/oauth2-proxy/oauth2-proxy:v7.4.0
        args:
        - --provider=openshift
        - --https-address=:8443
        - --http-address=:8080
        - --upstream=http://prometheus-user-workload:9090
        - --tls-cert=/etc/tls/private/tls.crt
        - --tls-key=/etc/tls/private/tls.key
        - --email-domain=*
        - --cookie-secure=true
        - --cookie-httponly=true
        - --openshift-sar={"resource":"namespaces","verb":"get"}
        ports:
        - name: https
          containerPort: 8443
          protocol: TCP
        volumeMounts:
        - name: tls
          mountPath: /etc/tls/private
      volumes:
      - name: tls
        secret:
          secretName: prometheus-proxy-tls
---
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: prometheus-user-workload-secure
  namespace: openshift-user-workload-monitoring
spec:
  to:
    kind: Service
    name: prometheus-oauth-proxy
    weight: 100
  port:
    targetPort: https
  tls:
    termination: reencrypt
    insecureEdgeTerminationPolicy: Redirect
  wildcardPolicy: None
```

Apply it (optional):

```bash
kubectl apply -f prometheus-oauth-proxy.yaml
```

### Step 4.4: Query from Outside the Cluster

```bash
# Get route URL
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring \
  -o jsonpath='{.spec.host}')

# Get authentication token
TOKEN=$(oc whoami -t)

# Query metrics from outside
curl -H "Authorization: Bearer ${TOKEN}" \
  -k https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status

# Query with specific labels
curl -H "Authorization: Bearer ${TOKEN}" \
  -k "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status{namespace=\"open-cluster-management\"}"
```

---

## Phase 5: Verification & Testing

### Step 5.1: Verify Exporter is Running

```bash
# Check pod
kubectl get pods -n multicluster-metrics -l app=multicluster-exporter

# Check logs
kubectl logs -n multicluster-metrics -l app=multicluster-exporter -f

# Port-forward and test metrics endpoint
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &

# Verify metrics are being generated
curl http://localhost:8000/metrics | grep acm_

# Sample output should show:
# acm_multicluster_hub_status{...} 1
# acm_multicluster_hub_desired_replicas{...} 3
# acm_multicluster_hub_ready_replicas{...} 3
# etc.

kill %1
```

### Step 5.2: Verify ServiceMonitor is Discovered

```bash
# Check ServiceMonitor creation
kubectl get servicemonitor -n multicluster-metrics

# Check if targets are being scraped
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Visit http://localhost:9090/service-discovery
# and look for multicluster-exporter

# Verify in Prometheus UI
# Visit http://localhost:9090
# Go to Status > Targets
# Look for "multicluster-metrics/multicluster-exporter/0"

kill %1
```

### Step 5.3: Verify Metrics in Prometheus

```bash
# Port-forward to Prometheus
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Query metrics using curl
curl 'http://localhost:9090/api/v1/query?query=acm_multicluster_hub_status'

# Response example:
# {
#   "status": "success",
#   "data": {
#     "resultType": "instant",
#     "result": [
#       {
#         "metric": {
#           "__name__": "acm_multicluster_hub_status",
#           "name": "multiclusterhub",
#           "namespace": "open-cluster-management",
#           "phase": "Running"
#         },
#         "value": [1719601234, "1"]
#       }
#     ]
#   }
# }

kill %1
```

### Step 5.4: Test External Query

```bash
# Get route URL
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring \
  -o jsonpath='{.spec.host}')

# Get token
TOKEN=$(oc whoami -t)

# Query from outside (must be on network with access to OpenShift)
curl -H "Authorization: Bearer ${TOKEN}" \
  -k https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status

# Query all MultiCluster-HUB related metrics
curl -H "Authorization: Bearer ${TOKEN}" \
  -k "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | jq .

# Query range (last 1 hour)
curl -H "Authorization: Bearer ${TOKEN}" \
  -k "https://${PROMETHEUS_URL}/api/v1/query_range?query=acm_multicluster_hub_status&start=$(date -d '1 hour ago' +%s)&end=$(date +%s)&step=60"
```

---

## Phase 6: PrometheusRule (Alerts)

### Step 6.1: Create PrometheusRule for Alerting

Save as `prometheus-rule.yaml`:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: multicluster-alerts
  namespace: multicluster-metrics
  labels:
    prometheus: kube-prometheus
    role: alert-rules
spec:
  groups:
  - name: multicluster.rules
    interval: 30s
    rules:
    # MultiCluster-HUB Alerts
    - alert: ACMMultiClusterHubDown
      expr: acm_multicluster_hub_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MultiCluster-HUB is down"
        description: "MultiCluster-HUB {{ $labels.name }} in namespace {{ $labels.namespace }} is not in Running state (current phase: {{ $labels.phase }})"

    - alert: ACMMultiClusterHubDegradedReplicas
      expr: |
        acm_multicluster_hub_ready_replicas < acm_multicluster_hub_desired_replicas
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MultiCluster-HUB has degraded replicas"
        description: "MultiCluster-HUB {{ $labels.name }} has {{ $value | humanize }} ready replicas out of {{ $value | humanize }} desired"

    - alert: ACMMultiClusterHubScrapeError
      expr: increase(acm_exporter_scrape_errors_total{resource_type="multiclusterhub"}[5m]) > 0
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM exporter unable to scrape MultiCluster-HUB"
        description: "The ACM exporter is experiencing errors scraping MultiCluster-HUB CRs"

    # MultiCluster Engine Alerts
    - alert: ACMMultiClusterEngineDown
      expr: acm_multicluster_engine_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MultiCluster Engine is down"
        description: "MultiCluster Engine {{ $labels.name }} in namespace {{ $labels.namespace }} is not in Running state (current phase: {{ $labels.phase }})"

    - alert: ACMMultiClusterEngineDegradedReplicas
      expr: |
        acm_multicluster_engine_ready_replicas < acm_multicluster_engine_desired_replicas
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MultiCluster Engine has degraded replicas"
        description: "MultiCluster Engine {{ $labels.name }} has {{ $value | humanize }} ready replicas out of {{ $value | humanize }} desired"

    - alert: ACMMultiClusterEngineScrapeError
      expr: increase(acm_exporter_scrape_errors_total{resource_type="multiclusterengine"}[5m]) > 0
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM exporter unable to scrape MultiCluster Engine"
        description: "The ACM exporter is experiencing errors scraping MultiCluster Engine CRs"

    # Exporter Health
    - alert: ACMExporterNotScrapingSuccessfully
      expr: |
        time() - acm_exporter_last_scrape_timestamp_seconds > 300
      for: 5m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM exporter scraping delayed"
        description: "ACM exporter has not successfully scraped for more than 5 minutes (resource_type: {{ $labels.resource_type }})"
```

Apply it:

```bash
kubectl apply -f prometheus-rule.yaml
```

### Step 6.2: Verify PrometheusRule

```bash
# Check PrometheusRule creation
kubectl get prometheusrule -n multicluster-metrics

# Verify rules are loaded in Prometheus
kubectl port-forward -n openshift-user-workload-monitoring \
  svc/prometheus-user-workload 9090:9090 &

# Visit http://localhost:9090/alerts
# Look for multicluster-alerts

kill %1
```

---

## Troubleshooting

### Issue: Exporter Pod Not Running

```bash
# Check pod status
kubectl describe pod -n multicluster-metrics -l app=multicluster-exporter

# Check logs for errors
kubectl logs -n multicluster-metrics -l app=multicluster-exporter

# Common issues:
# 1. Image pull errors - ensure docker.io access
# 2. RBAC issues - verify ServiceAccount permissions
# 3. Resource issues - check cluster resources
```

### Issue: Metrics Not Appearing in Prometheus

```bash
# 1. Verify ServiceMonitor is created
kubectl get servicemonitor -n multicluster-metrics

# 2. Check if metrics endpoint is accessible
kubectl port-forward -n multicluster-metrics svc/multicluster-exporter 8000:8000 &
curl http://localhost:8000/metrics

# 3. Verify Prometheus is scraping
kubectl port-forward -n openshift-user-workload-monitoring svc/prometheus-user-workload 9090:9090 &
# Visit http://localhost:9090/targets

# 4. Check Prometheus logs
kubectl logs -n openshift-user-workload-monitoring -l app.kubernetes.io/name=prometheus
```

### Issue: Cannot Query from Outside

```bash
# 1. Verify route exists
kubectl get route -n openshift-user-workload-monitoring prometheus-user-workload

# 2. Test route accessibility
PROMETHEUS_URL=$(kubectl get route prometheus-user-workload \
  -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}')
curl -k https://${PROMETHEUS_URL}

# 3. Verify authentication
TOKEN=$(oc whoami -t)
curl -H "Authorization: Bearer ${TOKEN}" -k https://${PROMETHEUS_URL}

# 4. Check network policies
kubectl get networkpolicy -n openshift-user-workload-monitoring
```

### Issue: RBAC Permissions Error

```bash
# Verify permissions
kubectl auth can-i get multiclusterhub \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter

kubectl auth can-i get multiclusterengine \
  --as=system:serviceaccount:multicluster-metrics:multicluster-exporter

# Recreate ClusterRoleBinding if needed
kubectl delete clusterrolebinding multicluster-exporter-binding
kubectl apply -f cluster-role-binding.yaml
```

### Issue: High Memory Usage

```bash
# Check pod resource usage
kubectl top pod -n multicluster-metrics

# Adjust resource limits in deployment
kubectl patch deployment multicluster-exporter -n multicluster-metrics \
  -p '{"spec":{"template":{"spec":{"containers":[{"name":"exporter","resources":{"limits":{"memory":"1Gi"}}}]}}}}'
```

---

## Query Examples

### Basic Queries

```promql
# MultiCluster-HUB Status
acm_multicluster_hub_status

# MultiCluster Engine Status
acm_multicluster_engine_status

# Hub Replica Count
acm_multicluster_hub_ready_replicas

# Engine Replica Count
acm_multicluster_engine_ready_replicas
```

### Filtered Queries

```promql
# Only unhealthy hubs
acm_multicluster_hub_status{phase!="Running"}

# Only degraded engines
count(acm_multicluster_engine_ready_replicas < acm_multicluster_engine_desired_replicas)

# Hubs in specific namespace
acm_multicluster_hub_status{namespace="open-cluster-management"}
```

### Time-Series Queries

```promql
# Hub status over last hour
acm_multicluster_hub_status[1h]

# Rate of replica changes
rate(acm_multicluster_hub_ready_replicas[5m])

# Ready vs Desired replicas
acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas
```

### Aggregation Queries

```promql
# Total ready replicas across all hubs
sum(acm_multicluster_hub_ready_replicas)

# Average replica readiness percentage
avg(acm_multicluster_hub_ready_replicas / acm_multicluster_hub_desired_replicas) * 100

# Count of unhealthy components
count(acm_multicluster_hub_status == 0) + count(acm_multicluster_engine_status == 0)
```

### External Queries (from outside cluster)

```bash
PROMETHEUS_URL="<your-prometheus-url>"
TOKEN=$(oc whoami -t)

# Query instant metric
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status"

# Query range (last 24 hours)
START=$(date -d '24 hours ago' +%s)
END=$(date +%s)
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query_range?query=acm_multicluster_hub_status&start=${START}&end=${END}&step=3600"

# Export as JSON
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status" | jq '.'
```

---

## Summary Checklist

- [ ] Prerequisites verified (ACM 2.17, userworkload-monitoring enabled)
- [ ] Namespace created: `multicluster-metrics`
- [ ] ServiceAccount and RBAC configured
- [ ] Exporter ConfigMap created
- [ ] Exporter Deployment running
- [ ] Exporter Service created
- [ ] ServiceMonitor created
- [ ] Metrics visible in Prometheus
- [ ] Route created for external access
- [ ] External queries working
- [ ] PrometheusRule alerts configured
- [ ] Monitoring and alerting tested

---

## Support & References

- **ACM Documentation**: https://access.redhat.com/documentation/en-us/red_hat_advanced_cluster_management_for_kubernetes/2.17
- **Prometheus Operator**: https://prometheus-operator.dev/
- **OpenShift Monitoring**: https://docs.openshift.com/container-platform/latest/monitoring/

---

**Document Version:** 1.0  
**Last Updated:** 2024  
**For:** ACM 2.17 MCOA UserWorkload-Monitoring
