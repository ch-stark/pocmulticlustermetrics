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
# MultiCluster-HUB CR permissions (including status subresource)
- apiGroups: ["operator.open-cluster-management.io"]
  resources: ["multiclusterhubs", "multiclusterhubs/status"]
  verbs: ["get", "list", "watch"]
# MultiCluster Engine CR permissions
- apiGroups: ["multicluster.openshift.io"]
  resources: ["multiclusterengines", "multiclusterengines/status"]
  verbs: ["get", "list", "watch"]
# Pod monitoring for operator health
- apiGroups: [""]
  resources: ["pods", "services"]
  verbs: ["get", "list", "watch"]
# CSV monitoring for operator health
- apiGroups: ["operators.coreos.com"]
  resources: ["clusterserviceversions"]
  verbs: ["get", "list", "watch"]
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
    import subprocess, json, logging, time, signal, sys
    from prometheus_client import start_http_server, Gauge, Counter, CollectorRegistry

    logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s')
    logger = logging.getLogger(__name__)
    registry = CollectorRegistry()

    # 1. Overall MCH Health
    mch_status = Gauge('acm_multicluster_hub_status', 'MCH status (1=Running)', ['name', 'namespace', 'phase'], registry=registry)
    mch_info = Gauge('acm_multicluster_hub_info', 'MCH version metadata', ['name', 'namespace', 'current_version', 'desired_version'], registry=registry)
    mch_version_mismatch = Gauge('acm_multicluster_hub_version_mismatch', 'MCH version mismatch (1=stalled)', ['name', 'namespace', 'current_version', 'desired_version'], registry=registry)
    mch_desired_replicas = Gauge('acm_multicluster_hub_desired_replicas', 'MCH desired replicas', ['name', 'namespace'], registry=registry)
    mch_ready_replicas = Gauge('acm_multicluster_hub_ready_replicas', 'MCH ready replicas', ['name', 'namespace'], registry=registry)
    # 2. Status Conditions
    mch_condition = Gauge('acm_multicluster_hub_condition', 'MCH condition (1=True, 0=False)', ['name', 'namespace', 'type', 'reason', 'message'], registry=registry)
    # 3. Component Health
    mch_component_status = Gauge('acm_multicluster_hub_component_status', 'MCH component health (1=ok, 0=degraded)', ['name', 'namespace', 'component', 'type', 'reason', 'message'], registry=registry)
    # 4. Operator Health
    acm_csv_status = Gauge('acm_operator_csv_status', 'ACM CSV phase (1=Succeeded)', ['name', 'namespace', 'phase', 'version'], registry=registry)
    acm_operator_pod_status = Gauge('acm_operator_pod_status', 'Operator pod status (1=Running)', ['pod', 'namespace', 'phase'], registry=registry)
    acm_operator_pod_restarts = Gauge('acm_operator_pod_restart_total', 'Operator pod restarts', ['pod', 'namespace', 'container'], registry=registry)
    # 5. MCE Health
    mce_status = Gauge('acm_multicluster_engine_status', 'MCE status (1=Available)', ['name', 'namespace', 'phase'], registry=registry)
    mce_info = Gauge('acm_multicluster_engine_info', 'MCE version metadata', ['name', 'namespace', 'current_version', 'desired_version'], registry=registry)
    mce_version_mismatch = Gauge('acm_multicluster_engine_version_mismatch', 'MCE version mismatch', ['name', 'namespace', 'current_version', 'desired_version'], registry=registry)
    mce_condition = Gauge('acm_multicluster_engine_condition', 'MCE condition (1=True)', ['name', 'namespace', 'type', 'reason', 'message'], registry=registry)
    mce_desired_replicas = Gauge('acm_multicluster_engine_desired_replicas', 'MCE desired replicas', ['name', 'namespace'], registry=registry)
    mce_ready_replicas = Gauge('acm_multicluster_engine_ready_replicas', 'MCE ready replicas', ['name', 'namespace'], registry=registry)
    mce_component_status = Gauge('acm_multicluster_engine_component_status', 'MCE component health', ['name', 'namespace', 'component', 'type', 'reason', 'message'], registry=registry)
    # Exporter health
    scrape_errors = Counter('acm_exporter_scrape_errors_total', 'Scrape errors', ['resource_type'], registry=registry)
    last_scrape_timestamp = Gauge('acm_exporter_last_scrape_timestamp_seconds', 'Last scrape timestamp', ['resource_type'], registry=registry)

    def kubectl_json(args):
        r = subprocess.run(['kubectl'] + args + ['-o', 'json'], capture_output=True, text=True, timeout=30)
        if r.returncode != 0: raise RuntimeError(r.stderr.strip())
        return json.loads(r.stdout)

    def parse_conditions(conditions):
        return [{'type': c.get('type','Unknown'), 'status': c.get('status','Unknown'),
                 'reason': c.get('reason',''), 'message': (c.get('message','') or '')[:64]}
                for c in (conditions or [])]

    def parse_components(status_dict):
        comps = status_dict.get('components', {})
        if isinstance(comps, list): return comps
        results = []
        for k, v in comps.items():
            if isinstance(v, dict):
                results.append({'name': k, 'type': v.get('type','Available'),
                    'status': v.get('status','Unknown'), 'reason': v.get('reason',''),
                    'message': (v.get('message','') or '')[:64]})
            elif isinstance(v, str):
                results.append({'name': k, 'type': 'Available', 'status': v, 'reason': '', 'message': ''})
        return results

    def query_multicluster_hub():
        try:
            data = kubectl_json(['get', 'multiclusterhub', '-A'])
            for item in data.get('items', []):
                name, ns = item['metadata']['name'], item['metadata']['namespace']
                s = item.get('status', {})
                phase = s.get('phase', 'Unknown')
                cv, dv = s.get('currentVersion', 'unknown'), s.get('desiredVersion', s.get('currentVersion', 'unknown'))
                mch_status.labels(name=name, namespace=ns, phase=phase).set(1 if phase == 'Running' else 0)
                mch_info.labels(name=name, namespace=ns, current_version=cv, desired_version=dv).set(1)
                mch_version_mismatch.labels(name=name, namespace=ns, current_version=cv, desired_version=dv).set(0 if cv == dv else 1)
                mch_desired_replicas.labels(name=name, namespace=ns).set(s.get('desiredReplicas', 0))
                mch_ready_replicas.labels(name=name, namespace=ns).set(s.get('readyReplicas', 0))
                for c in parse_conditions(s.get('conditions')):
                    mch_condition.labels(name=name, namespace=ns, type=c['type'], reason=c['reason'], message=c['message']).set(1 if c['status'] == 'True' else 0)
                for comp in parse_components(s):
                    mch_component_status.labels(name=name, namespace=ns, component=comp['name'], type=comp['type'], reason=comp.get('reason',''), message=comp.get('message','')).set(1 if comp['status'] in ('True','Running') else 0)
                logger.info(f"MCH: {name} | Phase: {phase} | Version: {cv}/{dv}")
            last_scrape_timestamp.labels(resource_type='multiclusterhub').set(time.time())
        except Exception as e:
            logger.error(f"Error querying MCH: {e}")
            scrape_errors.labels(resource_type='multiclusterhub').inc()

    def query_multicluster_engine():
        try:
            data = kubectl_json(['get', 'multiclusterengine', '-A'])
            for item in data.get('items', []):
                name, ns = item['metadata']['name'], item['metadata']['namespace']
                s = item.get('status', {})
                phase = s.get('phase', 'Unknown')
                cv, dv = s.get('currentVersion', 'unknown'), s.get('desiredVersion', s.get('currentVersion', 'unknown'))
                mce_status.labels(name=name, namespace=ns, phase=phase).set(1 if phase in ('Available','Running') else 0)
                mce_info.labels(name=name, namespace=ns, current_version=cv, desired_version=dv).set(1)
                mce_version_mismatch.labels(name=name, namespace=ns, current_version=cv, desired_version=dv).set(0 if cv == dv else 1)
                mce_desired_replicas.labels(name=name, namespace=ns).set(s.get('desiredReplicas', 0))
                mce_ready_replicas.labels(name=name, namespace=ns).set(s.get('readyReplicas', 0))
                for c in parse_conditions(s.get('conditions')):
                    mce_condition.labels(name=name, namespace=ns, type=c['type'], reason=c['reason'], message=c['message']).set(1 if c['status'] == 'True' else 0)
                for comp in parse_components(s):
                    mce_component_status.labels(name=name, namespace=ns, component=comp['name'], type=comp['type'], reason=comp.get('reason',''), message=comp.get('message','')).set(1 if comp['status'] in ('True','Running','Available') else 0)
                logger.info(f"MCE: {name} | Phase: {phase} | Version: {cv}/{dv}")
            last_scrape_timestamp.labels(resource_type='multiclusterengine').set(time.time())
        except Exception as e:
            logger.error(f"Error querying MCE: {e}")
            scrape_errors.labels(resource_type='multiclusterengine').inc()

    def query_operator_csv():
        try:
            data = kubectl_json(['get', 'csv', '-n', 'open-cluster-management', '-l',
                'operators.coreos.com/advanced-cluster-management.open-cluster-management='])
            if not data.get('items'):
                data = kubectl_json(['get', 'csv', '-n', 'open-cluster-management'])
            for item in data.get('items', []):
                cn = item['metadata']['name']
                if 'advanced-cluster-management' not in cn: continue
                ns = item['metadata']['namespace']
                phase = item.get('status',{}).get('phase','Unknown')
                ver = item.get('spec',{}).get('version','unknown')
                acm_csv_status.labels(name=cn, namespace=ns, phase=phase, version=ver).set(1 if phase == 'Succeeded' else 0)
            last_scrape_timestamp.labels(resource_type='csv').set(time.time())
        except Exception as e:
            logger.error(f"Error querying CSV: {e}")
            scrape_errors.labels(resource_type='csv').inc()

    def query_operator_pods():
        try:
            data = kubectl_json(['get', 'pods', '-n', 'open-cluster-management', '-l', 'name=multiclusterhub-operator'])
            for item in data.get('items', []):
                pn, ns = item['metadata']['name'], item['metadata']['namespace']
                phase = item.get('status',{}).get('phase','Unknown')
                acm_operator_pod_status.labels(pod=pn, namespace=ns, phase=phase).set(1 if phase == 'Running' else 0)
                for cs in item.get('status',{}).get('containerStatuses', []):
                    acm_operator_pod_restarts.labels(pod=pn, namespace=ns, container=cs['name']).set(cs.get('restartCount', 0))
            last_scrape_timestamp.labels(resource_type='operator_pod').set(time.time())
        except Exception as e:
            logger.error(f"Error querying operator pods: {e}")
            scrape_errors.labels(resource_type='operator_pod').inc()

    def scrape_loop(interval=30):
        logger.info(f"Starting scrape loop (interval: {interval}s)")
        while True:
            try:
                query_multicluster_hub()
                query_multicluster_engine()
                query_operator_csv()
                query_operator_pods()
                time.sleep(interval)
            except KeyboardInterrupt: break
            except Exception as e:
                logger.error(f"Scrape loop error: {e}")
                time.sleep(interval)

    if __name__ == '__main__':
        signal.signal(signal.SIGINT, lambda s, f: sys.exit(0))
        signal.signal(signal.SIGTERM, lambda s, f: sys.exit(0))
        logger.info("Starting MultiCluster Exporter on port 8000")
        start_http_server(8000, registry=registry)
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
  - name: multicluster-hub.rules
    interval: 30s
    rules:
    # 1. Overall MCH Health
    - alert: ACMMultiClusterHubDown
      expr: acm_multicluster_hub_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MCH is not Running"
        description: "MCH {{ $labels.name }} phase={{ $labels.phase }}"

    - alert: ACMMultiClusterHubStalledUpgrade
      expr: acm_multicluster_hub_version_mismatch == 1
      for: 15m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCH upgrade stalled"
        description: "currentVersion={{ $labels.current_version }} != desiredVersion={{ $labels.desired_version }} for >15m"

    - alert: ACMMultiClusterHubInstallingTooLong
      expr: acm_multicluster_hub_status{phase=~"Installing|Updating"} == 0
      for: 15m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCH stuck in {{ $labels.phase }}"
        description: "MCH {{ $labels.name }} in {{ $labels.phase }} for >15 minutes"

    - alert: ACMMultiClusterHubDegradedReplicas
      expr: acm_multicluster_hub_ready_replicas < acm_multicluster_hub_desired_replicas
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCH has degraded replicas"
        description: "MCH {{ $labels.name }} ready replicas below desired"

    # 2. Status Conditions
    - alert: ACMMultiClusterHubConditionFailed
      expr: acm_multicluster_hub_condition{type="Failed"} == 1
      for: 1m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MCH Failed condition is True"
        description: "MCH {{ $labels.name }} reason={{ $labels.reason }} message={{ $labels.message }}"

    - alert: ACMMultiClusterHubNotComplete
      expr: acm_multicluster_hub_condition{type="Complete"} == 0
      for: 15m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCH Complete condition is False"
        description: "MCH {{ $labels.name }} not complete after 15m"

    # 3. Component Health
    - alert: ACMMultiClusterHubComponentDegraded
      expr: acm_multicluster_hub_component_status == 0
      for: 5m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCH component {{ $labels.component }} degraded"
        description: "MCH {{ $labels.name }} component={{ $labels.component }} reason={{ $labels.reason }}"

    # 4. Operator Health
    - alert: ACMOperatorCSVNotSucceeded
      expr: acm_operator_csv_status == 0
      for: 10m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "ACM CSV not in Succeeded phase"
        description: "CSV {{ $labels.name }} phase={{ $labels.phase }}"

    - alert: ACMOperatorPodNotRunning
      expr: acm_operator_pod_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "ACM operator pod not Running"
        description: "Pod {{ $labels.pod }} phase={{ $labels.phase }}"

    - alert: ACMOperatorPodRestarting
      expr: acm_operator_pod_restart_total > 3
      for: 5m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM operator pod restarting"
        description: "Pod {{ $labels.pod }} container={{ $labels.container }} restarts={{ $value }}"

  - name: multicluster-engine.rules
    interval: 30s
    rules:
    # 5. MCE Health (critical dependency)
    - alert: ACMMultiClusterEngineDown
      expr: acm_multicluster_engine_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MCE is not Available (critical ACM dependency)"
        description: "MCE {{ $labels.name }} phase={{ $labels.phase }}. RHACM depends on MCE."

    - alert: ACMMultiClusterEngineStalledUpgrade
      expr: acm_multicluster_engine_version_mismatch == 1
      for: 15m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCE upgrade stalled"
        description: "MCE {{ $labels.name }} currentVersion={{ $labels.current_version }} != desiredVersion={{ $labels.desired_version }}"

    - alert: ACMMultiClusterEngineDegradedReplicas
      expr: acm_multicluster_engine_ready_replicas < acm_multicluster_engine_desired_replicas
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCE has degraded replicas"
        description: "MCE {{ $labels.name }} ready replicas below desired"

    - alert: ACMMultiClusterEngineComponentDegraded
      expr: acm_multicluster_engine_component_status == 0
      for: 5m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "MCE component {{ $labels.component }} degraded"
        description: "MCE {{ $labels.name }} component={{ $labels.component }}"

  - name: multicluster-exporter.rules
    interval: 30s
    rules:
    - alert: ACMExporterNotScrapingSuccessfully
      expr: time() - acm_exporter_last_scrape_timestamp_seconds > 300
      for: 5m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM exporter scraping delayed"
        description: "No successful scrape for resource_type={{ $labels.resource_type }} in >5 minutes"

    - alert: ACMExporterScrapeErrors
      expr: increase(acm_exporter_scrape_errors_total[5m]) > 0
      for: 10m
      labels:
        severity: warning
        service: acm
      annotations:
        summary: "ACM exporter scrape errors"
        description: "Persistent scrape errors for resource_type={{ $labels.resource_type }}"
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

### Overall Health

```promql
# MCH phase status
acm_multicluster_hub_status

# Stalled upgrade detection
acm_multicluster_hub_version_mismatch == 1

# MCE dependency status
acm_multicluster_engine_status
```

### Status Conditions

```promql
# Failed condition active
acm_multicluster_hub_condition{type="Failed"} == 1

# Hub not complete
acm_multicluster_hub_condition{type="Complete"} == 0

# All conditions for a hub
acm_multicluster_hub_condition{name="multiclusterhub"}
```

### Component & Operator Health

```promql
# Any degraded MCH component
acm_multicluster_hub_component_status == 0

# CSV not succeeded
acm_operator_csv_status == 0

# Operator pod restarts
acm_operator_pod_restart_total > 3
```

### Aggregate Health

```promql
# Total unhealthy signals
count(acm_multicluster_hub_status == 0)
  + count(acm_multicluster_engine_status == 0)
  + count(acm_operator_csv_status == 0)

# All degraded components
count(acm_multicluster_hub_component_status == 0)
  + count(acm_multicluster_engine_component_status == 0)
```

### External Queries (from outside cluster)

```bash
PROMETHEUS_URL="<your-prometheus-url>"
TOKEN=$(oc whoami -t)

# Overall hub health
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_status"

# Degraded components
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_multicluster_hub_component_status==0"

# Operator health
curl -H "Authorization: Bearer ${TOKEN}" -k \
  "https://${PROMETHEUS_URL}/api/v1/query?query=acm_operator_csv_status"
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
