#!/bin/bash

################################################################################
# ACM 2.17 MultiCluster-HUB & Engine Metrics Deployment Script
# Automates the complete setup of metrics collection and external access
################################################################################

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
NAMESPACE="multicluster-metrics"
EXPORTER_IMAGE="python:3.11-slim"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

################################################################################
# Helper Functions
################################################################################

log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_header() {
    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║  $1"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""
}

check_prerequisites() {
    print_header "Checking Prerequisites"
    
    local missing_tools=0
    
    # Check kubectl
    if ! command -v kubectl &> /dev/null; then
        log_error "kubectl not found"
        missing_tools=1
    else
        log_success "kubectl found: $(kubectl version --client --short)"
    fi
    
    # Check oc
    if ! command -v oc &> /dev/null; then
        log_warning "oc CLI not found (optional, but recommended for OpenShift)"
    else
        log_success "oc found: $(oc version --client --short)"
    fi
    
    # Check cluster connectivity
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot connect to Kubernetes cluster"
        missing_tools=1
    else
        log_success "Connected to cluster"
    fi
    
    # Check ACM
    if kubectl get mch -n open-cluster-management &> /dev/null; then
        local version=$(kubectl get mch -n open-cluster-management -o jsonpath='{.items[0].status.currentVersion}' 2>/dev/null || echo "unknown")
        log_success "ACM found (version: $version)"
    else
        log_error "MultiCluster-HUB CR not found. Is ACM installed?"
        missing_tools=1
    fi
    
    # Check MultiCluster Engine
    if kubectl get mce -n multicluster-engine &> /dev/null; then
        log_success "MultiCluster Engine found"
    else
        log_warning "MultiCluster Engine CR not found"
    fi
    
    # Check UserWorkload Monitoring
    if kubectl get namespace openshift-user-workload-monitoring &> /dev/null; then
        log_success "UserWorkload Monitoring namespace found"
    else
        log_error "openshift-user-workload-monitoring namespace not found. Enable UserWorkload Monitoring first."
        missing_tools=1
    fi
    
    if [ $missing_tools -eq 1 ]; then
        log_error "Some prerequisites are missing. Please resolve them before continuing."
        exit 1
    fi
    
    echo ""
}

verify_rbac() {
    print_header "Verifying RBAC Permissions"
    
    local sa="multicluster-exporter"
    local ns="multicluster-metrics"
    
    log_info "Checking MultiCluster-HUB access..."
    if kubectl auth can-i get multiclusterhub \
        --as=system:serviceaccount:${ns}:${sa} &> /dev/null; then
        log_success "ServiceAccount can access MultiCluster-HUB"
    else
        log_warning "ServiceAccount cannot access MultiCluster-HUB (expected before RBAC is created)"
    fi
    
    log_info "Checking MultiCluster Engine access..."
    if kubectl auth can-i get multiclusterengine \
        --as=system:serviceaccount:${ns}:${sa} &> /dev/null; then
        log_success "ServiceAccount can access MultiCluster Engine"
    else
        log_warning "ServiceAccount cannot access MultiCluster Engine (expected before RBAC is created)"
    fi
    
    echo ""
}

create_namespace_and_rbac() {
    print_header "Phase 1: Creating Namespace and RBAC"
    
    log_info "Creating namespace: $NAMESPACE"
    kubectl create namespace $NAMESPACE --dry-run=client -o yaml | kubectl apply -f -
    log_success "Namespace created/updated"
    
    log_info "Creating ServiceAccount"
    kubectl create serviceaccount multicluster-exporter -n $NAMESPACE --dry-run=client -o yaml | kubectl apply -f -
    log_success "ServiceAccount created/updated"
    
    log_info "Creating ClusterRole"
    cat <<EOF | kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: multicluster-cr-reader
rules:
- apiGroups: ["operator.open-cluster-management.io"]
  resources: ["multiclusterhubs"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["engine.cluster.open-cluster-management.io"]
  resources: ["multiclusterengines"]
  verbs: ["get", "list", "watch"]
- apiGroups: [""]
  resources: ["pods", "services"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["operator.open-cluster-management.io"]
  resources: ["multiclusterhubs/status"]
  verbs: ["get"]
- apiGroups: ["engine.cluster.open-cluster-management.io"]
  resources: ["multiclusterengines/status"]
  verbs: ["get"]
EOF
    log_success "ClusterRole created/updated"
    
    log_info "Creating ClusterRoleBinding"
    cat <<EOF | kubectl apply -f -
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
  namespace: $NAMESPACE
EOF
    log_success "ClusterRoleBinding created/updated"
    
    # Verify RBAC
    sleep 2
    verify_rbac
    
    echo ""
}

create_exporter() {
    print_header "Phase 2: Deploying Exporter"
    
    log_info "Creating ConfigMap with exporter script..."
    kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: multicluster-exporter-script
  namespace: multicluster-metrics
data:
  exporter.py: |
    #!/usr/bin/env python3
    import subprocess
    import json
    import logging
    import time
    from prometheus_client import start_http_server, Gauge, Counter, CollectorRegistry
    import signal
    import sys

    logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s')
    logger = logging.getLogger(__name__)
    registry = CollectorRegistry()

    mch_status = Gauge('acm_multicluster_hub_status', 'MultiCluster-HUB status', ['name', 'namespace', 'phase'], registry=registry)
    mch_desired_replicas = Gauge('acm_multicluster_hub_desired_replicas', 'MultiCluster-HUB desired replicas', ['name', 'namespace'], registry=registry)
    mch_ready_replicas = Gauge('acm_multicluster_hub_ready_replicas', 'MultiCluster-HUB ready replicas', ['name', 'namespace'], registry=registry)
    mce_status = Gauge('acm_multicluster_engine_status', 'MultiCluster Engine status', ['name', 'namespace', 'phase'], registry=registry)
    mce_desired_replicas = Gauge('acm_multicluster_engine_desired_replicas', 'MultiCluster Engine desired replicas', ['name', 'namespace'], registry=registry)
    mce_ready_replicas = Gauge('acm_multicluster_engine_ready_replicas', 'MultiCluster Engine ready replicas', ['name', 'namespace'], registry=registry)
    scrape_errors = Counter('acm_exporter_scrape_errors_total', 'Scrape errors', ['resource_type'], registry=registry)
    last_scrape_timestamp = Gauge('acm_exporter_last_scrape_timestamp_seconds', 'Last scrape timestamp', ['resource_type'], registry=registry)

    def query_multicluster_hub():
        try:
            result = subprocess.run(['kubectl', 'get', 'multiclusterhub', '-A', '-o', 'json'], capture_output=True, text=True, timeout=30)
            if result.returncode != 0:
                scrape_errors.labels(resource_type='multiclusterhub').inc()
                return
            data = json.loads(result.stdout)
            for item in data['items']:
                name = item['metadata']['name']
                namespace = item['metadata']['namespace']
                status = item.get('status', {})
                phase = status.get('phase', 'Unknown')
                status_value = 1 if phase == 'Running' else 0
                mch_status.labels(name=name, namespace=namespace, phase=phase).set(status_value)
                mch_desired_replicas.labels(name=name, namespace=namespace).set(status.get('desiredReplicas', 0))
                mch_ready_replicas.labels(name=name, namespace=namespace).set(status.get('readyReplicas', 0))
                logger.info(f"MCH: {name} | Phase: {phase} | Ready: {status.get('readyReplicas', 0)}/{status.get('desiredReplicas', 0)}")
            last_scrape_timestamp.labels(resource_type='multiclusterhub').set(time.time())
        except Exception as e:
            logger.error(f"Error querying MultiCluster-HUB: {e}")
            scrape_errors.labels(resource_type='multiclusterhub').inc()

    def query_multicluster_engine():
        try:
            result = subprocess.run(['kubectl', 'get', 'multiclusterengine', '-A', '-o', 'json'], capture_output=True, text=True, timeout=30)
            if result.returncode != 0:
                scrape_errors.labels(resource_type='multiclusterengine').inc()
                return
            data = json.loads(result.stdout)
            for item in data['items']:
                name = item['metadata']['name']
                namespace = item['metadata']['namespace']
                status = item.get('status', {})
                phase = status.get('phase', 'Unknown')
                status_value = 1 if phase == 'Running' else 0
                mce_status.labels(name=name, namespace=namespace, phase=phase).set(status_value)
                mce_desired_replicas.labels(name=name, namespace=namespace).set(status.get('desiredReplicas', 0))
                mce_ready_replicas.labels(name=name, namespace=namespace).set(status.get('readyReplicas', 0))
                logger.info(f"MCE: {name} | Phase: {phase} | Ready: {status.get('readyReplicas', 0)}/{status.get('desiredReplicas', 0)}")
            last_scrape_timestamp.labels(resource_type='multiclusterengine').set(time.time())
        except Exception as e:
            logger.error(f"Error querying MultiCluster Engine: {e}")
            scrape_errors.labels(resource_type='multiclusterengine').inc()

    def scrape_loop(interval=30):
        logger.info(f"Starting scrape loop (interval: {interval}s)")
        while True:
            try:
                query_multicluster_hub()
                query_multicluster_engine()
                time.sleep(interval)
            except Exception as e:
                logger.error(f"Error in scrape loop: {e}")
                time.sleep(interval)

    if __name__ == '__main__':
        signal.signal(signal.SIGINT, lambda s, f: sys.exit(0))
        signal.signal(signal.SIGTERM, lambda s, f: sys.exit(0))
        logger.info("Starting MultiCluster Exporter")
        start_http_server(8000, registry=registry)
        scrape_loop(interval=30)
EOF
    log_success "ConfigMap created"
    
    log_info "Creating Deployment..."
    kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: multicluster-exporter
  namespace: multicluster-metrics
  labels:
    app: multicluster-exporter
spec:
  replicas: 1
  selector:
    matchLabels:
      app: multicluster-exporter
  template:
    metadata:
      labels:
        app: multicluster-exporter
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
        readinessProbe:
          httpGet:
            path: /metrics
            port: metrics
          initialDelaySeconds: 10
          periodSeconds: 15
      volumes:
      - name: exporter-script
        configMap:
          name: multicluster-exporter-script
          defaultMode: 0555
EOF
    log_success "Deployment created"
    
    log_info "Creating Service..."
    kubectl apply -f - <<'EOF'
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
  selector:
    app: multicluster-exporter
EOF
    log_success "Service created"
    
    log_info "Waiting for pod to be ready..."
    kubectl wait --for=condition=Ready pod -l app=multicluster-exporter -n $NAMESPACE --timeout=300s || true
    
    log_success "Exporter deployed"
    echo ""
}

create_servicemonitor() {
    print_header "Phase 3: Creating ServiceMonitor"
    
    log_info "Creating ServiceMonitor for Prometheus..."
    kubectl apply -f - <<'EOF'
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
EOF
    log_success "ServiceMonitor created"
    
    echo ""
}

create_route() {
    print_header "Phase 4: Creating External Route"
    
    log_info "Creating Route for Prometheus access..."
    kubectl apply -f - <<'EOF'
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
EOF
    log_success "Route created"
    
    echo ""
}

create_alerts() {
    print_header "Phase 5: Creating PrometheusRule (Alerts)"
    
    log_info "Creating alert rules..."
    kubectl apply -f - <<'EOF'
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: multicluster-alerts
  namespace: multicluster-metrics
  labels:
    prometheus: kube-prometheus
spec:
  groups:
  - name: multicluster.rules
    interval: 30s
    rules:
    - alert: ACMMultiClusterHubDown
      expr: acm_multicluster_hub_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MultiCluster-HUB is down"
        description: "MultiCluster-HUB {{ $labels.name }} in {{ $labels.namespace }} is not Running"

    - alert: ACMMultiClusterEngineDown
      expr: acm_multicluster_engine_status == 0
      for: 5m
      labels:
        severity: critical
        service: acm
      annotations:
        summary: "MultiCluster Engine is down"
        description: "MultiCluster Engine {{ $labels.name }} in {{ $labels.namespace }} is not Running"
EOF
    log_success "PrometheusRule created"
    
    echo ""
}

verify_deployment() {
    print_header "Verifying Deployment"
    
    log_info "Checking exporter pod..."
    kubectl get pods -n $NAMESPACE -l app=multicluster-exporter
    
    log_info "Checking metrics endpoint..."
    local pod=$(kubectl get pods -n $NAMESPACE -l app=multicluster-exporter -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
    if [ ! -z "$pod" ]; then
        kubectl port-forward -n $NAMESPACE pod/$pod 8000:8000 > /dev/null 2>&1 &
        sleep 2
        if curl -s http://localhost:8000/metrics | grep -q "acm_multicluster"; then
            log_success "Metrics endpoint is working"
        else
            log_warning "Metrics endpoint is not responding with ACM metrics yet"
        fi
        kill %1 2>/dev/null || true
    fi
    
    log_info "Checking ServiceMonitor..."
    kubectl get servicemonitor -n $NAMESPACE
    
    log_info "Checking Route..."
    local route=$(kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}' 2>/dev/null)
    if [ ! -z "$route" ]; then
        log_success "Prometheus Route: https://$route"
    fi
    
    echo ""
}

print_summary() {
    print_header "Deployment Complete!"
    
    echo -e "${GREEN}✓ Namespace created: $NAMESPACE${NC}"
    echo -e "${GREEN}✓ RBAC configured${NC}"
    echo -e "${GREEN}✓ Exporter deployed${NC}"
    echo -e "${GREEN}✓ ServiceMonitor created${NC}"
    echo -e "${GREEN}✓ Route configured${NC}"
    echo -e "${GREEN}✓ Alert rules created${NC}"
    
    echo ""
    echo "═══════════════════════════════════════════════════════════════════"
    echo ""
    echo -e "${BLUE}Next Steps:${NC}"
    echo ""
    echo "1. Verify metrics are being scraped (wait ~2 minutes):"
    echo "   kubectl port-forward -n openshift-user-workload-monitoring \\"
    echo "     svc/prometheus-user-workload 9090:9090 &"
    echo "   # Visit http://localhost:9090/targets"
    echo ""
    echo "2. Query metrics from inside the cluster:"
    echo "   kubectl port-forward -n openshift-user-workload-monitoring \\"
    echo "     svc/prometheus-user-workload 9090:9090 &"
    echo "   # Visit http://localhost:9090"
    echo "   # Query: acm_multicluster_hub_status"
    echo ""
    echo "3. Query metrics from outside the cluster:"
    echo ""
    local route=$(kubectl get route prometheus-user-workload -n openshift-user-workload-monitoring -o jsonpath='{.spec.host}' 2>/dev/null)
    if [ ! -z "$route" ]; then
        echo "   PROMETHEUS_URL=\"https://$route\""
        echo "   TOKEN=\$(oc whoami -t)"
        echo "   curl -H \"Authorization: Bearer \$TOKEN\" -k \\"
        echo "     \"\$PROMETHEUS_URL/api/v1/query?query=acm_multicluster_hub_status\""
    else
        echo "   # Route URL will be available shortly"
    fi
    echo ""
    echo "═══════════════════════════════════════════════════════════════════"
    echo ""
}

################################################################################
# Main Execution
################################################################################

main() {
    clear
    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║                                                                    ║"
    echo "║    ACM 2.17 MultiCluster-HUB & Engine Metrics Deployment          ║"
    echo "║                                                                    ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""
    
    check_prerequisites
    create_namespace_and_rbac
    create_exporter
    create_servicemonitor
    create_route
    create_alerts
    verify_deployment
    print_summary
}

# Run main function
main
